<#
Checks if register 08 E7 is the temperature sensor in the primary control panel, in tenths of a degree.

1. Records a baseline while nothing is touched.
2. Asks you to warm the panel with a small heater, and records the rise.
3. Asks you to turn the heater off, and records the fall.

The register passes if it rises and falls with the heat while the other temperature sensors do not.
All registers are recorded, so any others that changed during the heating are listed at the end.
The script only listens. It does not send any commands to the panel or units, apart from turning the message capture on and off.

The system must be off, so the cooler or heater does not change the room temperature. Takes about 11 minutes.
Keep the heater at least 50 cm away and stay with it. Move it back if the panel gets hot to touch.

Example: .\Test-PanelTemp.ps1 -Address 192.168.20.112
#>
param(
    [string]$Address = 'esp32-aircon.local',
    [string]$Password,          # Only needed if a login password is set on the module.
    [string]$LogFile = (Join-Path $PSScriptRoot ("panel-temp-test-{0:yyyyMMdd-HHmmss}.jsonl" -f (Get-Date))),
    [int]$BaselineSeconds = 60,
    [int]$HeatSeconds = 300,    # Longest time to heat the panel.
    [int]$CoolSeconds = 300,
    [double]$MaxTemp = 35,      # Heating stops when the sensor reads this.
    [double]$MinRise = 3        # Rise needed to pass, normal movement is about 0.3.
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$base = "http://$Address"
if ($Password) {
    $login = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$Password")) }
    $PSDefaultParameterValues = @{ 'Invoke-RestMethod:Headers' = $login; 'Invoke-WebRequest:Headers' = $login }
}

# Temperature registers to show. Part is the byte used, or all for both. W = written by the panel, R = reply from a unit.
$sensors = @(
    @{ name = 'panel_08E7'; register = 'W EB 08E7'; part = 'all'; scale = 10 }
    @{ name = 'panel_0321'; register = 'W FE 0321'; part = 'all'; scale = 10 }
    @{ name = 'zone1'; register = 'W EB 090E'; part = 'high'; scale = 1 }
    @{ name = 'zone2'; register = 'R 97 00E5'; part = 'high'; scale = 1 }
    @{ name = 'thermistor'; register = 'W EB 08F9'; part = 'low'; scale = 1 }
)

# Blocks that contain serial numbers are not logged: address and first register.
$private = '02 0000', '8D 0064'
$privateRegisters = 'EB 064C', 'EB 064D', 'EB 065A', 'EB 065B', 'EB 0668', 'EB 0669', 'EB 0676', 'EB 0677', 'EB 06E4', 'EB 06E5'
# Clocks and the panel's change counter.
$clocks = '97 00C7', '97 00C8', '8D 009B', '8D 009C', 'EB 08E5'

$script:step = 'Setup'
$script:nextSeq = 0
$script:missed = 0
$script:port = 0
$script:requests = @{}    # Last read request to each unit.
$script:values = @{}      # Register = current value.
$script:range = @{}       # Step = (register = lowest, highest and last value).

function Write-Log([string]$Type, $Data) {
    $entry = [ordered]@{ time = (Get-Date).ToString('HH:mm:ss.fff'); step = $script:step; type = $Type; data = $Data }
    Add-Content -LiteralPath $LogFile -Value ($entry | ConvertTo-Json -Compress -Depth 6) -Encoding UTF8
}

function Get-Module-Json([string]$Path) { Invoke-RestMethod -Uri "$base$Path" -TimeoutSec 5 -UseBasicParsing }

function Send-Command([string]$Command) {
    Invoke-RestMethod -Uri "$base/command" -Method Post -Body $Command -ContentType 'text/plain' -TimeoutSec 5 -UseBasicParsing | Out-Null
}

# Connections can drop now and then, mostly on WiFi. Only give up after 30 seconds without an answer.
function Invoke-Retry([scriptblock]$Action) {
    $until = (Get-Date).AddSeconds(30)
    while ($true) {
        try { return & $Action }
        catch {
            if ((Get-Date) -gt $until) { throw }
            Start-Sleep -Milliseconds 700
        }
    }
}

function Save-Registers([string]$Unit, [int]$First, [string]$Data, [string]$Kind) {
    if ($private -contains ('{0} {1:X4}' -f $Unit, $First)) { return }
    if (-not $script:range.ContainsKey($script:step)) { $script:range[$script:step] = @{} }
    $range = $script:range[$script:step]
    for ($i = 0; $i -lt $Data.Length; $i += 4) {
        $register = '{0} {1:X4}' -f $Unit, ($First + $i / 4)
        if ($privateRegisters -contains $register -or $clocks -contains $register) { continue }
        $key = "$Kind $register"
        $value = $Data.Substring($i, 4)
        if ($script:values[$key] -ne $value) {
            Write-Log 'register' ([ordered]@{ register = $key; before = $script:values[$key]; value = $value })
            $script:values[$key] = $value
        }
        # Hex values of the same length sort in number order.
        if (-not $range.ContainsKey($key)) { $range[$key] = @{ low = $value; high = $value } }
        if ($value -lt $range[$key].low) { $range[$key].low = $value }
        if ($value -gt $range[$key].high) { $range[$key].high = $value }
        $range[$key].last = $value
    }
}

function Read-Frame($Frame) {
    $hex = [string]$Frame.hex
    if ($hex.Length -lt 10) { return }
    $unit = $hex.Substring(0, 2)
    $function = $hex.Substring(2, 2)

    if ($Frame.s -eq $script:port) {
        # Requests from the panel.
        if ($hex.Length -lt 16) { return }
        $first = [Convert]::ToInt32($hex.Substring(4, 4), 16)
        if ($function -eq '03' -and $hex.Length -eq 16) { $script:requests[$unit] = $first }
        elseif ($function -eq '10' -and $hex.Length -gt 18) {
            $length = [Convert]::ToInt32($hex.Substring(12, 2), 16) * 2
            if ($hex.Length -eq 14 + $length + 4) { Save-Registers $unit $first $hex.Substring(14, $length) 'W' }
        }
    }
    elseif ($Frame.s -ne 0 -and $function -eq '03' -and $script:requests.ContainsKey($unit)) {
        # Reply from a unit, these do not include the register.
        $length = [Convert]::ToInt32($hex.Substring(4, 2), 16) * 2
        if ($hex.Length -eq 6 + $length + 4) { Save-Registers $unit $script:requests[$unit] $hex.Substring(6, $length) 'R' }
        $script:requests.Remove($unit)
    }
}

function Read-Capture {
    $capture = Get-Module-Json "/capture?since=$($script:nextSeq)"
    if (-not $capture.enabled -or $capture.total -lt $script:nextSeq) {
        # Capture is off or the module restarted.
        Send-Command 'capture=on'
        $script:nextSeq = 0; $script:requests = @{}
        Write-Log 'note' 'Capture started'
        return
    }
    foreach ($frame in $capture.frames) {
        if ($frame.seq -lt $script:nextSeq) { continue }
        if ($frame.seq -gt $script:nextSeq) { $script:missed += $frame.seq - $script:nextSeq; $script:requests = @{} }
        $script:nextSeq = $frame.seq + 1
        Read-Frame $frame
    }
}

function ConvertTo-Reading($Sensor, [string]$Value) {
    if ($Value.Length -ne 4) { return $null }
    $part = switch ($Sensor.part) { 'high' { $Value.Substring(0, 2) } 'low' { $Value.Substring(2, 2) } default { $Value } }
    return [Convert]::ToInt32($part, 16) / $Sensor.scale
}

function Show-Readings([int]$Elapsed) {
    $readings = [ordered]@{ seconds = $Elapsed }
    foreach ($sensor in $sensors) { $readings[$sensor.name] = ConvertTo-Reading $sensor $script:values[$sensor.register] }
    Write-Log 'readings' $readings
    Write-Host ('  {0,4} s   08E7: {1,5}   0321: {2,5}   zone 1: {3,3}   zone 2: {4,3}   thermistor: {5,3}' -f @($readings.Values))
}

function Test-EnterPressed {
    if ([Console]::IsInputRedirected) { return $false }
    while ([Console]::KeyAvailable) { if ([Console]::ReadKey($true).Key -eq 'Enter') { return $true } }
    return $false
}

# Keeps recording while waiting.
function Wait-Enter([string]$Message) {
    Write-Host "$Message  [Enter]"
    if ([Console]::IsInputRedirected) { [void][Console]::In.ReadLine(); return }
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }  # Ignore keys pressed before the question.
    while (-not (Test-EnterPressed)) { Invoke-Retry { Read-Capture }; Start-Sleep -Milliseconds 300 }
}

# Records until the time is up, Enter is pressed (with -CanStop) or the sensor reaches $Limit.
function Watch-Panel([int]$Seconds, [switch]$CanStop, [double]$Limit = 0) {
    $began = Get-Date
    $nextShow = 0
    while ($true) {
        Invoke-Retry { Read-Capture }
        $elapsed = [int]((Get-Date) - $began).TotalSeconds
        if ($elapsed -ge $nextShow) { Show-Readings $elapsed; $nextShow = $elapsed + 10 }
        if ($elapsed -ge $Seconds) { return }
        if ($CanStop -and (Test-EnterPressed)) { Write-Log 'note' 'Stopped by user'; return }
        if ($Limit -and (ConvertTo-Reading $sensors[0] $script:values[$sensors[0].register]) -ge $Limit) {
            Write-Host "  Reached $Limit degrees."
            Write-Log 'note' "Reached $Limit"
            return
        }
        Start-Sleep -Milliseconds 500
    }
}

function Set-Step([string]$Name) {
    $script:step = $Name
    Write-Host ''
    Write-Host "== $Name"
    Write-Log 'note' 'Step started'
}

# --- Checks before starting ---
if ((Invoke-Retry { Get-Module-Json '/api' }).system_power -ne 0) { Write-Error 'The system is on. Turn it off at the panel and run this again.' }
$script:port = [int](Invoke-Retry { Get-Module-Json '/raw' }).panel_port
if (-not $script:port) { Write-Error 'The module has not detected the panel yet. Wait a minute and run this again.' }

$failed = $null
$results = @()
try {
    Set-Step 'Baseline'
    Write-Host "Recording for $BaselineSeconds seconds. Keep the heater off, and do not touch or stand close to the panel."
    Invoke-Retry { Send-Command 'capture=on' }
    Watch-Panel $BaselineSeconds
    if (-not $script:values.ContainsKey($sensors[0].register)) { throw 'Register 08 E7 was not received from the panel.' }

    Set-Step 'Heating'
    Wait-Enter 'Point the heater at the primary panel from at least 50 cm away and turn it on.'
    Write-Host "Heating for up to $HeatSeconds seconds, or until $MaxTemp degrees. Press Enter to stop early."
    Watch-Panel $HeatSeconds -CanStop -Limit $MaxTemp

    Set-Step 'Cooling'
    Write-Host 'TURN THE HEATER OFF NOW and move it away from the panel.' -ForegroundColor Yellow
    Write-Host "Recording for $CoolSeconds seconds. Press Enter to stop early."
    Watch-Panel $CoolSeconds -CanStop

    # The sensor can keep rising for a while after the heater is off, so the peak is from both steps.
    $results = @(foreach ($sensor in $sensors) {
        $before = $script:range['Baseline'][$sensor.register]
        if (-not $before) { continue }
        # A high byte shares its register with another value, but still sorts first so the range is correct. Low bytes here have a high byte of 00.
        $after = @('Heating', 'Cooling' | ForEach-Object { $script:range[$_][$sensor.register] } | Where-Object { $_ })
        $start = ConvertTo-Reading $sensor $before.high
        $peak = ($after | ForEach-Object { ConvertTo-Reading $sensor $_.high } | Measure-Object -Maximum).Maximum
        $end = ConvertTo-Reading $sensor $script:values[$sensor.register]
        [pscustomobject][ordered]@{
            sensor = $sensor.name; register = $sensor.register
            baseline = '{0} - {1}' -f (ConvertTo-Reading $sensor $before.low), $start
            peak = $peak; end = $end
            rise = [Math]::Round($peak - $start, 1); fall = [Math]::Round($peak - $end, 1)
        }
    })

    # Every other register that left its baseline range while heating.
    $others = @(foreach ($key in ($script:range['Heating'].Keys | Sort-Object)) {
        if ($sensors.register -contains $key) { continue }
        $before = $script:range['Baseline'][$key]
        $heat = $script:range['Heating'][$key]
        if ($before -and $heat.low -ge $before.low -and $heat.high -le $before.high) { continue }
        [pscustomobject][ordered]@{
            register = $key; baseline = $(if ($before) { "$($before.low) - $($before.high)" } else { 'Not seen' })
            heating = "$($heat.low) - $($heat.high)"; end = $script:values[$key]
        }
    })
}
catch {
    $failed = $_.Exception.Message
    Write-Log 'error' $failed
}
finally {
    try { Invoke-Retry { Send-Command 'capture=off' } } catch { Write-Warning 'Could not stop the capture.' }
}

if ($failed) {
    Write-Warning "Test did not complete: $failed. Make sure the heater is off."
    Write-Host "Log file: $LogFile"
    exit 1
}

$script:step = 'Finish'
$panel = $results | Where-Object { $_.sensor -eq 'panel_08E7' }
# Zone 1 may be the same sensor, so only zone 2 and the thermistor are expected to stay the same.
$moved = @($results | Where-Object { 'zone2', 'thermistor' -contains $_.sensor -and $_.rise -ge $MinRise })
$conclusion = if ($panel.rise -lt $MinRise) { "NOT CONFIRMED: 08 E7 rose by $($panel.rise), at least $MinRise is needed." }
elseif ($moved) { "UNCLEAR: 08 E7 rose by $($panel.rise), but so did $($moved.sensor -join ' and ')." }
elseif ($panel.fall -lt $MinRise / 3) { "UNCLEAR: 08 E7 rose by $($panel.rise) but has only fallen by $($panel.fall) since. Try a longer -CoolSeconds." }
else { "CONFIRMED: 08 E7 rose by $($panel.rise) with the heater and fell by $($panel.fall) after. The other sensors did not follow it." }
Write-Log 'summary' ([ordered]@{ conclusion = $conclusion; sensors = $results; others = $others; missed = $script:missed })

Write-Host ''
Write-Host '== Results (W = written by the panel, R = read from a unit)'
$results | Format-Table -AutoSize | Out-String | Write-Host
if ($others.Count) {
    Write-Host 'Other registers that changed while heating, in hex:'
    $others | Format-Table -AutoSize | Out-String | Write-Host
}
else { Write-Host 'No other registers changed while heating.' }
if ($script:missed) { Write-Host "Messages missed: $($script:missed)" }
Write-Host $conclusion
Write-Host "Log file: $LogFile"
