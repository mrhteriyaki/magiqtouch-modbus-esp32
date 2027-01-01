<#
Runs the evaporative cooler through a set of fan and cooler steps using the ESP32 module,
and logs the status and modbus messages at each step.

The system must be off to start, and is switched off again at the end (also when stopped with Ctrl+C).
Takes about 15 minutes. Maintenance hold is not used.

Example: .\Test-CoolerStatus.ps1 -Address 192.168.20.112
#>
param(
    [string]$Address = 'esp32-aircon.local',
    [string]$Password,          # Only needed if a login password is set on the module.
    [string]$LogFile = (Join-Path (Get-Location).Path ("cooler-test-{0:yyyyMMdd-HHmmss}.jsonl" -f (Get-Date))),
    [switch]$FanOnly,           # Skip the cooler steps (no pump or water).
    [switch]$Force,             # Do not ask before starting.
    [double]$TimeScale = 1      # Shortens the steps, for testing the script.
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$base = "http://$Address"
if ($Password) {
    $login = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$Password")) }
    $PSDefaultParameterValues = @{ 'Invoke-RestMethod:Headers' = $login; 'Invoke-WebRequest:Headers' = $login }
}

# Mode 0 = external fan, 2 = cooler manual. The first cooler step is longer as the tank has to fill.
$steps = @(
    @{ Name = 'Off before test'; Seconds = 70 }
    @{ Name = 'Fan speed 2'; Mode = 0; Speed = 2; Seconds = 75 }
    @{ Name = 'Fan speed 6'; Mode = 0; Speed = 6; Seconds = 75 }
)
if (-not $FanOnly) {
    $steps += @(
        @{ Name = 'Cooler speed 2'; Mode = 2; Speed = 2; Seconds = 240 }
        @{ Name = 'Cooler speed 6'; Mode = 2; Speed = 6; Seconds = 100 }
        @{ Name = 'Cooler speed 9'; Mode = 2; Speed = 9; Seconds = 100 }
    )
}
$offStep = @{ Name = 'Off after test'; Seconds = 150 }

$script:step = 'Setup'
$script:nextSeq = 0
$script:lastFrame = @{}
$script:stats = @{}
$script:missed = 0
$script:commandSent = $false

function Write-Log([string]$Type, $Data) {
    $entry = [ordered]@{ time = (Get-Date).ToString('HH:mm:ss.fff'); step = $script:step; type = $Type; data = $Data }
    Add-Content -LiteralPath $LogFile -Value ($entry | ConvertTo-Json -Compress -Depth 6) -Encoding UTF8
}

function Get-Module-Json([string]$Path) {
    for ($try = 1; ; $try++) {
        try { return Invoke-RestMethod -Uri "$base$Path" -TimeoutSec 8 -UseBasicParsing }
        catch {
            if ($try -ge 3) { throw }
            Start-Sleep -Milliseconds 700
        }
    }
}

function Send-Command([string]$Command) {
    for ($try = 1; ; $try++) {
        try {
            Invoke-RestMethod -Uri "$base/command" -Method Post -Body $Command -ContentType 'text/plain' -TimeoutSec 8 -UseBasicParsing | Out-Null
            break
        }
        catch {
            if ($try -ge 3) { throw }
            Start-Sleep -Milliseconds 700
        }
    }
    Write-Log 'command' $Command
}

# Logs messages that changed, and every read/write of the cooler status and command registers.
function Save-Capture {
    $capture = Get-Module-Json '/capture'
    if ($capture.total -lt $script:nextSeq) {
        Write-Log 'note' 'Capture restarted, module may have rebooted.'
        $script:nextSeq = 0
        Send-Command 'capture=on'
        return
    }
    foreach ($frame in $capture.frames) {
        if ($frame.seq -lt $script:nextSeq) { continue }
        $script:missed += $frame.seq - $script:nextSeq
        $script:nextSeq = $frame.seq + 1

        $hex = $frame.hex
        # Remove WiFi name, MAC address and serial numbers.
        if ($hex -match '^(EB0324|EB030A|020324|8D03[67])') { $hex = $hex.Substring(0, 6) + '-REMOVED' }

        $key = '{0} {1}' -f $frame.s, $hex.Substring(0, [Math]::Min(12, $hex.Length))
        $stat = $script:stats[$key]
        if ($null -eq $stat) {
            $stat = [pscustomobject]@{ message = $key; count = 0; first = $frame.t; last = $frame.t; minGap = $null; maxGap = 0 }
            $script:stats[$key] = $stat
        }
        else {
            $gap = $frame.t - $stat.last
            if ($null -eq $stat.minGap -or $gap -lt $stat.minGap) { $stat.minGap = $gap }
            if ($gap -gt $stat.maxGap) { $stat.maxGap = $gap }
        }
        $stat.count++
        $stat.last = $frame.t

        if ($script:lastFrame[$key] -ne $hex -or $hex -match '^(0210|020300180020)') {
            Write-Log 'frame' ([ordered]@{ seq = $frame.seq; t = $frame.t; s = $frame.s; hex = $hex })
        }
        $script:lastFrame[$key] = $hex
    }
}

function Save-Status {
    $status = Get-Module-Json '/api'
    $raw = Get-Module-Json '/raw'
    Write-Log 'status' $status
    Write-Log 'raw' $raw
    # The unit values are in /raw, or in the main status on the first build.
    $unit = if ($null -ne $raw.unit_status_seq) { $raw } else { $status }
    $command = if ($null -ne $unit.unit_normal_command) { '{0:X4}' -f [int]$unit.unit_normal_command } else { '----' }
    $state = if ($null -ne $unit.unit_operating_state) { '{0:X4}' -f [int]$unit.unit_operating_state } else { '----' }
    Write-Host ("{0:HH:mm:ss}  {1,-16} power={2} mode={3} fan={4}  command={5} state={6}  replies={7} age={8}s" -f (Get-Date), $script:step,
        $status.system_power, $status.system_mode, $status.evap_fanspeed, $command, $state, $unit.unit_status_seq, [Math]::Round([double]$unit.unit_status_age_ms / 1000))
}

function Watch-Step([int]$Seconds) {
    $end = (Get-Date).AddSeconds($Seconds * $TimeScale)
    $nextStatus = Get-Date
    do {
        try {
            if ((Get-Date) -ge $nextStatus) {
                $nextStatus = (Get-Date).AddSeconds(5)
                Save-Status
            }
            Save-Capture
        }
        catch {
            Write-Log 'error' $_.Exception.Message
            Write-Warning "No reply from module: $($_.Exception.Message)"
        }
        Start-Sleep -Milliseconds 1000
    } while ((Get-Date) -lt $end)
}

function Wait-Status([scriptblock]$Test, [int]$Seconds) {
    $end = (Get-Date).AddSeconds($Seconds)
    do {
        Start-Sleep -Milliseconds 1000
        try { if (& $Test (Get-Module-Json '/api')) { return $true } } catch { }
    } while ((Get-Date) -lt $end)
    return $false
}

function Set-System($Step) {
    foreach ($try in 1..2) {
        $script:commandSent = $true
        # Mode and speed first so the system never starts in the previous mode.
        foreach ($command in "mode=$($Step.Mode)", "fanspeed=$($Step.Speed)", 'power=on') {
            Send-Command $command
            Start-Sleep -Milliseconds 300
        }
        $ok = Wait-Status { param($s) $s.system_power -eq 1 -and $s.system_mode -eq $Step.Mode -and $s.evap_fanspeed -eq $Step.Speed } 25
        if ($ok) { return }
        Write-Log 'note' "Panel did not report the requested state, attempt $try."
    }
    $now = Get-Module-Json '/api'
    if ($now.system_power -ne 1 -or $now.system_mode -ne $Step.Mode) {
        throw "Panel did not change to '$($Step.Name)' (power=$($now.system_power) mode=$($now.system_mode)). Test stopped."
    }
    Write-Warning "Fan speed reads $($now.evap_fanspeed), expected $($Step.Speed). Continuing."
}

function Stop-System {
    foreach ($try in 1..4) {
        try {
            Send-Command 'power=off'
            if (Wait-Status { param($s) $s.system_power -eq 0 } 15) { return $true }
        }
        catch { Start-Sleep -Seconds 2 }
    }
    return $false
}

# --- Checks before starting ---
$start = Get-Module-Json '/api'
if ($start.system_power -ne 0) { Write-Error 'The system is on. Turn it off at the panel and run this again.' }
if ($start.heater_mode -ne 0) { Write-Error 'The panel is in heater mode. Change it to fan or cooler and run this again.' }
if ($start.automatic_clean_running -ne 0) { Write-Error 'The cooler is cleaning or not available. Try again when it has finished.' }

$total = [Math]::Ceiling((($steps + $offStep | ForEach-Object { $_.Seconds } | Measure-Object -Sum).Sum + 60) * $TimeScale / 60)
Write-Host "This will run the system for about $total minutes: $(($steps | ForEach-Object { $_.Name }) -join ', ')."
if (-not $FanOnly) { Write-Host 'The cooler steps use the pump and water. Use -FanOnly to skip them.' }
Write-Host 'Leave the panel and Home Assistant controls alone while it runs. Ctrl+C stops the test and turns the system off.'
if (-not $Force -and (Read-Host 'Type yes to start') -ne 'yes') { Write-Host 'Cancelled.'; return }

$failed = $null
try {
    Send-Command 'capture=on'
    foreach ($item in $steps) {
        $script:step = $item.Name
        Write-Log 'note' 'Step started'
        if ($item.ContainsKey('Mode')) { Set-System $item }
        Watch-Step $item.Seconds
    }
    $script:step = $offStep.Name
    if (-not (Stop-System)) { throw 'The system did not turn off.' }
    $script:commandSent = $false
    Watch-Step $offStep.Seconds
}
catch {
    $failed = $_.Exception.Message
    Write-Log 'error' $failed
}
finally {
    if ($script:commandSent) {
        Write-Host 'Turning the system off...'
        if (-not (Stop-System)) { Write-Warning 'COULD NOT CONFIRM THE SYSTEM IS OFF. Turn it off at the panel.' }
    }
    try {
        Send-Command "mode=$($start.system_mode)"
        Send-Command 'capture=off'
    }
    catch { Write-Warning 'Could not restore the original mode or stop the capture.' }

    $script:step = 'Summary'
    Write-Log 'summary' ([ordered]@{ missedMessages = $script:missed; messages = @($script:stats.Values | Sort-Object message) })
    if ($failed) { Write-Warning "Test did not complete: $failed" } else { Write-Host 'Test finished.' }
    Write-Host "Log file: $LogFile"
}
