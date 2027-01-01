<#
Finds which modbus registers hold the control panel's settings.

For each setting, the script asks you to change it at the panel, compares the registers, then asks you to change it back.
A register that changes and then goes back again is listed as a match.
The script only listens. It does not send any commands to the panel or units, apart from turning the message capture on and off.

The system must be off to start. Each setting takes about 2 minutes. At any prompt press Enter when done, or s to skip.
Settings with a red lock at the panel are not included, leave those alone.
TargetTemp asks you to turn the cooler on. This also fills the tank, which PadFlush and ManualDrain need.

Examples:
.\Test-Settings.ps1 -Address 192.168.20.112
.\Test-Settings.ps1 -Address 192.168.20.112 -Only CoolerMax,HeaterMax
.\Test-Settings.ps1 -Address 192.168.20.112 -Only TargetTemp,PadFlush,ManualDrain
#>
param(
    [string]$Address = 'esp32-aircon.local',
    [string]$Password,          # Only needed if a login password is set on the module.
    [string]$LogFile = (Join-Path (Get-Location).Path ("settings-test-{0:yyyyMMdd-HHmmss}.jsonl" -f (Get-Date))),
    [ValidateSet('CoolerMax', 'HeaterMax', 'AutoClean', 'HeaterFanSpeed', 'CoolerQuiet', 'HeaterQuiet', 'TargetTemp', 'PadFlush', 'ManualDrain')]
    [string[]]$Only,
    [int]$BaselineSeconds = 60,
    [int]$SettleSeconds = 45,   # Longest wait for every register to be sent again after a change.
    [int]$CoolerSeconds = 120,
    [int]$FlushSeconds = 420,   # Longest wait for a 2 minute pad flush, the tank may need to fill first.
    [int]$DrainSeconds = 300
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$base = "http://$Address"
if ($Password) {
    $login = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$Password")) }
    $PSDefaultParameterValues = @{ 'Invoke-RestMethod:Headers' = $login; 'Invoke-WebRequest:Headers' = $login }
}

$tests = @(
    @{ name = 'CoolerMax'; change = 'Settings > Cooler > Min/Max Set Temperature: lower the maximum by 1 (28 to 27) and save.'; expect = '1C to 1B in EB 06DA, 06ED and 06EF' }
    @{ name = 'HeaterMax'; change = 'Settings > Heater > Min/Max Set Temperature: lower the maximum by 1 (37 to 36) and save.'; expect = '0025 to 0024 in EB 06EA' }
    @{ name = 'AutoClean'; change = 'Settings > Cooler > Automatic Clean Function: change 200 hours to 100 hours and save.'; expect = 'No match, the hours were not sent on the first system tested' }
    @{ name = 'HeaterFanSpeed'; change = 'Settings > Heater > Set Fan Speed: change 10 to 9 and save. The heater fan may run while this is open.'; expect = 'No match, the speed was not sent on the first system tested' }
    @{ name = 'CoolerQuiet'; change = 'Settings > Cooler > Quiet Mode: change OFF to 24H and save.'; expect = '3000 to 3100 in 02 0031, and the 10 flag in EB 08E8' }
    @{ name = 'HeaterQuiet'; change = 'Settings > Heater > Quiet Mode: change OFF to 24H and save.'; expect = 'No match with the heater off' }
    @{ name = 'TargetTemp'; cooler = $true; change = 'Raise the target temperature by 1.'; expect = 'EB 08F8 goes up by 1. FE 031F goes up by 000A if it is the target x 10' }
)

# Blocks that contain serial numbers are not logged in full: address and first register, then the registers to leave out.
$private = @{ '02 0000' = 'all'; '8D 0064' = 'all' }
$privateRegisters = 'EB 064C', 'EB 064D', 'EB 065A', 'EB 065B', 'EB 0668', 'EB 0669', 'EB 0676', 'EB 0677', 'EB 06E4', 'EB 06E5'
# Clocks and the panel's change counter.
$clocks = '97 00C7', '97 00C8', '8D 009B', '8D 009C', 'EB 08E5'
# Always change by themselves: temperatures, water readings and the evap counters.
$alwaysNoisy = 'W EB 08E7', 'W FE 0321', 'W EB 08F9', 'W EB 090E', 'W EB 090F', 'R 97 00E5', 'R 02 001C', 'W EB 08F1', 'R 02 0036', 'R 02 0037', 'W EB 08EC'

$script:step = 'Setup'
$script:nextSeq = 0
$script:missed = 0
$script:port = 0
$script:requests = @{}          # Last read request to each unit.
$script:values = @{}            # Register = current value.
$script:seen = @{}              # Register = all values seen since the last Reset-Seen.
$script:blocks = @{}            # Block = time last received.
$script:known = @{}             # Every message type seen before the current change.
$script:newMessages = New-Object System.Collections.ArrayList
$results = New-Object System.Collections.ArrayList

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

# Save the registers from a message. Kind is W for written by the panel, R for a reply from a unit.
function Save-Registers([string]$Unit, [int]$First, [string]$Data, [string]$Kind) {
    $block = '{0} {1:X4}' -f $Unit, $First
    $script:blocks["$Kind $block"] = Get-Date
    if ($private[$block] -eq 'all') { return }
    for ($i = 0; $i -lt $Data.Length; $i += 4) {
        $register = '{0} {1:X4}' -f $Unit, ($First + $i / 4)
        if ($privateRegisters -contains $register -or $clocks -contains $register) { continue }
        $key = "$Kind $register"
        $value = $Data.Substring($i, 4)
        if ($script:values[$key] -ne $value) {
            Write-Log 'register' ([ordered]@{ register = $key; before = $script:values[$key]; value = $value })
            $script:values[$key] = $value
        }
        if (-not $script:seen.ContainsKey($key)) { $script:seen[$key] = @{} }
        $script:seen[$key][$value] = $true
    }
}

function Read-Frame($Frame) {
    $hex = [string]$Frame.hex
    if ($hex.Length -lt 16 -and $Frame.s -eq $script:port) { return }
    $unit = $hex.Substring(0, 2)
    $function = $hex.Substring(2, 2)

    if ($Frame.s -eq $script:port) {
        # Requests from the panel.
        $first = [Convert]::ToInt32($hex.Substring(4, 4), 16)
        $type = '{0} {1} {2:X4} x{3}' -f $unit, $function, $first, [Convert]::ToInt32($hex.Substring(8, 4), 16)
        if (-not $script:known.ContainsKey($type)) {
            $script:known[$type] = $true
            [void]$script:newMessages.Add($type)
            Write-Log 'new_message' ([ordered]@{ message = $type; hex = $(if ($hex -match '^EB10(064C|06D8)') { 'REMOVED' } else { $hex }) })
        }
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

function Listen([int]$Seconds) {
    $until = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $until) { Invoke-Retry { Read-Capture }; Start-Sleep -Milliseconds 500 }
}

# Wait until every regular block has been received again, so all values are newer than the change.
function Wait-Blocks([string[]]$Names) {
    # Messages from before the change may still be waiting in the capture, read those first. Also gives the panel time to apply it.
    Listen 3
    $since = Get-Date
    $until = $since.AddSeconds($SettleSeconds)
    while ((Get-Date) -lt $until) {
        Invoke-Retry { Read-Capture }
        $waiting = @($Names | Where-Object { $script:blocks[$_] -le $since })
        if ($waiting.Count -eq 0) { return }
        Start-Sleep -Milliseconds 500
    }
    Write-Log 'note' "Not received again: $($waiting -join ', ')"
    Write-Host "  Not received again in $SettleSeconds seconds: $($waiting -join ', ')"
}

# Keeps recording while waiting, some messages may only be sent once when a setting is saved.
function Wait-Answer([string]$Message) {
    Write-Host "$Message  [Enter = done, s = skip]"
    if ([Console]::IsInputRedirected) { return [Console]::In.ReadLine() }
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }  # Ignore keys pressed before the question.
    while ($true) {
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq 'Enter') { return '' }
            if ($key.Key -eq 'S') { Write-Host '  Skipped.'; return 's' }
        }
        Invoke-Retry { Read-Capture }
        Start-Sleep -Milliseconds 300
    }
}

function Get-Low([string]$Value) { if ($Value.Length -eq 4) { [Convert]::ToInt32($Value.Substring(2, 2), 16) } else { 0 } }

# Shows changes in the evap unit as they happen, until $Done or the time limit. Returns the seconds each one was first seen.
function Watch-Unit([int]$Seconds, [scriptblock]$Done) {
    $names = [ordered]@{ 'W 02 0031' = 'command'; 'R 02 0035' = 'state'; 'R 02 0036' = 'water'; 'W EB 08E8' = 'evap mode' }
    $last = @{}
    foreach ($key in $names.Keys) { $last[$key] = $script:values[$key] }
    $times = [ordered]@{ pump_on = $null; pump_off = $null; drain_open = $null; empty = $null }
    $began = Get-Date
    Write-Host "  Watching for up to $Seconds seconds..."
    while (((Get-Date) - $began).TotalSeconds -lt $Seconds) {
        Invoke-Retry { Read-Capture }
        $elapsed = [string][Math]::Round(((Get-Date) - $began).TotalSeconds)
        foreach ($key in $names.Keys) {
            if ($script:values[$key] -ne $last[$key]) {
                Write-Host "  $elapsed s: $($names[$key]) ($key) $($last[$key]) to $($script:values[$key])"
                $last[$key] = $script:values[$key]
            }
        }
        $state = Get-Low $last['R 02 0035']
        if (-not $times.pump_on -and ($state -band 2)) { $times.pump_on = $elapsed }
        if ($times.pump_on -and -not $times.pump_off -and -not ($state -band 2)) { $times.pump_off = $elapsed }
        if (-not $times.drain_open -and ($state -band 1)) { $times.drain_open = $elapsed }
        if (-not $times.empty -and ([string]$last['R 02 0036']).StartsWith('00')) { $times.empty = $elapsed }
        if (& $Done $times) { break }
        Start-Sleep -Milliseconds 500
    }
    Write-Log 'watch' $times
    return $times
}

function Add-UnitResult([string]$Name, [bool]$Passed, $Times) {
    $text = @($Times.Keys | Where-Object { $Times[$_] } | ForEach-Object { "$_ $($Times[$_]) s" }) -join ', '
    [void]$results.Add([pscustomobject][ordered]@{ setting = $Name; register = 'R 02 0035, 0036'; before = ''; changed = $text; after = ''; result = $(if ($Passed) { 'Match' } else { 'No match' }) })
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
try {
    Set-Step 'Baseline'
    Write-Host "Listening for $BaselineSeconds seconds, do not touch the panel."
    Invoke-Retry { Send-Command 'capture=on' }
    Listen $BaselineSeconds
    $regular = @($script:blocks.Keys)
    if ($script:values.Count -eq 0) { throw 'No messages from the panel were received.' }
    # Registers that change by themselves, such as temperatures and counters.
    $noisy = @{}
    foreach ($key in $alwaysNoisy) { $noisy[$key] = $true }
    foreach ($key in $script:seen.Keys) { if ($script:seen[$key].Count -gt 1) { $noisy[$key] = $true } }
    Write-Log 'baseline' ([ordered]@{ registers = $script:values; changing = @($noisy.Keys | Sort-Object); missed = $script:missed })
    Write-Host "Found $($script:values.Count) registers, $($noisy.Count) change by themselves."

    foreach ($test in $tests) {
        if ($Only -and $Only -notcontains $test.name) { continue }
        Set-Step $test.name
        Write-Host "Expected: $($test.expect)"
        if ($test.cooler) {
            if ((Wait-Answer 'Turn the system on in Cool mode, using a target temperature instead of a fan speed.') -eq 's') { Write-Log 'note' 'Skipped'; continue }
            Write-Host '  Waiting 2 minutes for the pump to start and the fan to settle...'
            Listen $CoolerSeconds
            Wait-Blocks $regular
        }
        $before = $script:values.Clone()
        $script:newMessages.Clear()
        if ((Wait-Answer $test.change) -eq 's') {
            Write-Log 'note' 'Skipped'
            if ($test.cooler) { [void](Wait-Answer 'Turn the system off.') }
            continue
        }
        Write-Host '  Checking...'
        Wait-Blocks $regular
        $during = $script:values.Clone()
        $messages = @($script:newMessages)

        [void](Wait-Answer 'Now change the setting back to what it was and save.')
        Write-Host '  Checking...'
        Wait-Blocks $regular
        $after = $script:values.Clone()
        if ($test.cooler) { [void](Wait-Answer 'Turn the system off.') }

        $changes = foreach ($key in ($during.Keys | Sort-Object)) {
            if ($before[$key] -eq $during[$key]) { continue }
            $match = if ($null -eq $before[$key]) { 'New' }
            elseif ($noisy[$key]) { 'Changes by itself' }
            elseif ($after[$key] -eq $before[$key]) { 'Match' }
            else { 'Did not go back' }
            [pscustomobject][ordered]@{ setting = $test.name; register = $key; before = $before[$key]; changed = $during[$key]; after = $after[$key]; result = $match }
        }
        $changes = @($changes)
        Write-Log 'changes' ([ordered]@{ expect = $test.expect; changes = $changes; new_messages = $messages; missed = $script:missed })
        if ($changes.Count) { $changes | Format-Table register, before, changed, after, result -AutoSize | Out-String | Write-Host }
        else { Write-Host '  No registers changed.' }
        if ($messages.Count) { Write-Host "  New messages: $($messages -join ', ')" }
        foreach ($change in $changes) { [void]$results.Add($change) }
        if (-not @($changes | Where-Object { $_.result -eq 'Match' })) {
            [void]$results.Add([pscustomobject][ordered]@{ setting = $test.name; register = '-'; before = ''; changed = ''; after = ''; result = 'No match' })
        }
    }

    # Pad flush needs water, and the drain is last as it empties the tank. These cannot be changed back.
    if (-not $Only -or $Only -contains 'PadFlush') {
        Set-Step 'PadFlush'
        Write-Host 'Expected: a pump command in 02 0031, and the 02 flag in 02 0035 while the pump runs.'
        if ((Wait-Answer 'Start Settings > Cooler > Pad Flush for 2 minutes.') -eq 's') { Write-Log 'note' 'Skipped' }
        else {
            $times = Watch-Unit $FlushSeconds { param($t) $t.pump_on -and $t.pump_off }
            Add-UnitResult 'PadFlush' ($times.pump_on -and $times.pump_off) $times
        }
    }
    if (-not $Only -or $Only -contains 'ManualDrain') {
        Set-Step 'ManualDrain'
        $water = [string]$script:values['R 02 0036']
        Write-Host "Expected: 02 0035 gets the 01 flag first, then 02 0036 goes to 00. Now $($script:values['R 02 0035']) and $water."
        if ($water.StartsWith('00')) { Write-Host 'The tank looks empty already. Run the cooler for 5 minutes, turn it off, then use -Only ManualDrain.'; Write-Log 'note' 'Tank empty' }
        elseif ((Wait-Answer 'Start Settings > Cooler > Manual Drain, if water can drain away safely.') -eq 's') { Write-Log 'note' 'Skipped' }
        else {
            $times = Watch-Unit $DrainSeconds { param($t) $t.drain_open -and $t.empty }
            Add-UnitResult 'ManualDrain' ($times.drain_open -and $times.empty) $times
        }
    }
}
catch {
    $failed = $_.Exception.Message
    Write-Log 'error' $failed
}
finally {
    try { Invoke-Retry { Send-Command 'capture=off' } } catch { Write-Warning 'Could not stop the capture.' }
    $script:step = 'Finish'
    Write-Log 'summary' @($results)
}

Write-Host ''
Write-Host '== Results (W = written by the panel, R = read from a unit)'
$results | Where-Object { $_.result -ne 'Changes by itself' } | Format-Table setting, register, before, changed, after, result -AutoSize | Out-String | Write-Host
if ($script:missed) { Write-Host "Messages missed: $($script:missed)" }
if ($failed) { Write-Warning "Test did not complete: $failed. Check that the last setting is back to its normal value." }
Write-Host "Log file: $LogFile"
