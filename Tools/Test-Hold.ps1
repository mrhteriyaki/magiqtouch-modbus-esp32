<#
Tests the maintenance hold on the ESP32 module and logs the results.

Default test: runs the fan from the panel, changes its speed with a hold, releases it,
then runs the fan with a hold while the panel is off. Takes about 6 minutes.
-IncludeWater also runs the pump and then opens the drain using a hold, about 6 minutes more.

The system must be off to start. The hold is released and the system switched off at the end.
Someone should be able to see the panel and the cooler while this runs.

Example: .\Test-Hold.ps1 -Address 192.168.20.112
#>
param(
    [string]$Address = 'esp32-aircon.local',
    [string]$Password,          # Only needed if a login password is set on the module.
    [string]$LogFile = (Join-Path (Get-Location).Path ("hold-test-{0:yyyyMMdd-HHmmss}.jsonl" -f (Get-Date))),
    [switch]$IncludeWater,
    [switch]$Force,             # Do not ask questions.
    [double]$TimeScale = 1      # Shortens the steps, for testing the script.
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$base = "http://$Address"
if ($Password) {
    $login = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$Password")) }
    $PSDefaultParameterValues = @{ 'Invoke-RestMethod:Headers' = $login; 'Invoke-WebRequest:Headers' = $login }
}
$script:step = 'Setup'
$script:nextSeq = 0
$script:lastFrame = @{}
$results = New-Object System.Collections.ArrayList

function Write-Log([string]$Type, $Data) {
    $entry = [ordered]@{ time = (Get-Date).ToString('HH:mm:ss.fff'); step = $script:step; type = $Type; data = $Data }
    Add-Content -LiteralPath $LogFile -Value ($entry | ConvertTo-Json -Compress -Depth 6) -Encoding UTF8
}

function Invoke-Module([string]$Path, [string]$Command) {
    for ($try = 1; ; $try++) {
        try {
            if ($Command) {
                Invoke-RestMethod -Uri "$base/command" -Method Post -Body $Command -ContentType 'text/plain' -TimeoutSec 8 -UseBasicParsing | Out-Null
                Write-Log 'command' $Command
                return
            }
            return Invoke-RestMethod -Uri "$base$Path" -TimeoutSec 8 -UseBasicParsing
        }
        catch {
            if ($try -ge 3) { throw }
            Start-Sleep -Milliseconds 700
        }
    }
}

function Send-Command([string]$Command) { Invoke-Module -Command $Command }

# Logs all cooler messages, and other messages when they change.
function Save-Capture {
    $capture = Invoke-Module '/capture'
    if ($capture.total -lt $script:nextSeq) {
        Write-Log 'note' 'Capture restarted, module may have rebooted.'
        $script:nextSeq = 0
        Send-Command 'capture=on'
        return
    }
    foreach ($frame in $capture.frames) {
        if ($frame.seq -lt $script:nextSeq) { continue }
        $script:nextSeq = $frame.seq + 1
        $hex = $frame.hex
        # Remove WiFi name, MAC address and serial numbers.
        if ($hex -match '^(EB0324|EB030[AC]|020324|8D03[67])') { $hex = $hex.Substring(0, 6) + '-REMOVED' }
        $key = '{0} {1}' -f $frame.s, $hex.Substring(0, [Math]::Min(12, $hex.Length))
        if ($hex.StartsWith('02') -or $script:lastFrame[$key] -ne $hex) {
            Write-Log 'frame' ([ordered]@{ seq = $frame.seq; t = $frame.t; s = $frame.s; hex = $hex })
        }
        $script:lastFrame[$key] = $hex
    }
}

function Get-Sample {
    $status = Invoke-Module '/api'
    $raw = Invoke-Module '/raw'
    Write-Log 'status' $status
    Write-Log 'raw' $raw
    Save-Capture
    # The panel shows this when the cooler is cleaning, has a fault or is not detected.
    if ($status.automatic_clean_running -ne 0) { throw "Panel reports the cooler is cleaning or unavailable (code $($status.automatic_clean_running))." }
    if ($status.heater_mode -ne 0) { throw 'The panel changed to heater mode.' }
    $state = [int]$raw.unit_operating_state
    [pscustomobject]@{
        Power = $status.system_power; Mode = $status.system_mode; PanelFan = $status.evap_fanspeed
        Command = [int]$raw.unit_normal_command; State = $state; ActualFan = ($state -shr 8) -band 0x0F
        Hold = [bool]$raw.maintenance_hold; HoldCount = [int]$raw.maintenance_hold_count
    }
}

function Show-Sample($Sample) {
    Write-Host ("{0:HH:mm:ss}  {1,-28} panel: power={2} fan={3}  cooler: command={4:X4} state={5:X4} fan={6}  hold={7} count={8}" -f (Get-Date), $script:step,
        $Sample.Power, $Sample.PanelFan, $Sample.Command, $Sample.State, $Sample.ActualFan, $Sample.Hold, $Sample.HoldCount)
}

# Samples until the test passes or time runs out, records the result.
function Confirm-Result([string]$Name, [scriptblock]$Test, [int]$Seconds) {
    $began = Get-Date
    $limit = $began.AddSeconds([Math]::Max(4, $Seconds * $TimeScale))
    do {
        Start-Sleep -Milliseconds 1500
        $sample = Get-Sample
        $passed = [bool](& $Test $sample)
    } while (-not $passed -and (Get-Date) -lt $limit)
    Show-Sample $sample
    $result = [ordered]@{ result = $(if ($passed) { 'PASS' } else { 'FAIL' }); step = $script:step; check = $Name; seconds = [Math]::Round(((Get-Date) - $began).TotalSeconds) }
    [void]$results.Add([pscustomobject]$result)
    Write-Log 'result' $result
    Write-Host "          $($result.result): $Name ($($result.seconds)s)"
    return $passed
}

function Watch-System([int]$Seconds) {
    $end = (Get-Date).AddSeconds($Seconds * $TimeScale)
    do {
        Show-Sample (Get-Sample)
        Start-Sleep -Seconds ([Math]::Max(1, 5 * $TimeScale))
    } while ((Get-Date) -lt $end)
}

function Set-Step([string]$Name) {
    $script:step = $Name
    Write-Host ''
    Write-Host "== $Name"
    Write-Log 'note' 'Step started'
}

function Stop-Everything {
    foreach ($try in 1..4) {
        try {
            Send-Command 'hold=off'
            Send-Command 'power=off'
            $end = (Get-Date).AddSeconds(30)
            do {
                Start-Sleep -Milliseconds 1500
                $status = Invoke-Module '/api'
                $raw = Invoke-Module '/raw'
                # Low byte 0 = fan, pump and drain all off.
                if ($status.system_power -eq 0 -and -not $raw.maintenance_hold -and ([int]$raw.unit_normal_command -band 0xFF) -eq 0) { return $true }
            } while ((Get-Date) -lt $end)
        }
        catch { Start-Sleep -Seconds 2 }
    }
    return $false
}

# --- Checks before starting ---
$start = Invoke-Module '/api'
$startRaw = Invoke-Module '/raw'
if ($null -eq $startRaw.maintenance_hold -or $null -eq $startRaw.unit_normal_command_age_ms) {
    Write-Error 'The module needs the latest firmware, or has only just started. Flash it, wait a minute and run this again.'
}
if ($startRaw.panel_port -eq 0) { Write-Error 'The module has not detected the panel yet.' }
if ($start.system_power -ne 0) { Write-Error 'The system is on. Turn it off at the panel and run this again.' }
if ($start.heater_mode -ne 0) { Write-Error 'The panel is in heater mode. Change it to fan or cooler and run this again.' }
if ($start.automatic_clean_running -ne 0) { Write-Error 'The cooler is cleaning or not available. Try again when it has finished.' }

Write-Host "This runs the fan using the maintenance hold, about $(if ($IncludeWater) { 12 } else { 6 }) minutes."
if ($IncludeWater) { Write-Host 'It also runs the pump, then opens the drain. Check water can drain away safely.' }
Write-Host 'Make sure nobody is working on the cooler. Watch the panel for faults, and leave the controls alone.'
Write-Host 'Ctrl+C stops the test. If the module loses its connection, a hold ends by itself after 5 minutes.'
if (-not $Force -and (Read-Host 'Type yes to start') -ne 'yes') { Write-Host 'Cancelled.'; return }

$failed = $null
try {
    Send-Command 'capture=on'

    Set-Step 'Panel fan speed 2'
    foreach ($command in 'mode=0', 'fanspeed=2', 'power=on') { Send-Command $command; Start-Sleep -Milliseconds 300 }
    if (-not (Confirm-Result 'Cooler runs at speed 2 from the panel' { param($s) $s.Power -eq 1 -and $s.Mode -eq 0 -and $s.Command -band 0x20 -and $s.ActualFan -eq 2 } 60)) {
        throw 'The normal fan command did not work, hold not tested.'
    }

    Set-Step 'Hold speed 4, panel on 2'
    Send-Command 'hold=4'
    if (-not (Confirm-Result 'Hold changes the command' { param($s) $s.HoldCount -gt 0 -and ($s.Command -band 0xFF) -eq 0x40 } 40)) {
        throw 'The hold was not applied.'
    }
    [void](Confirm-Result 'Cooler runs at the held speed 4' { param($s) $s.ActualFan -eq 4 } 45)
    Watch-System 45

    Set-Step 'Hold released, panel on 2'
    Send-Command 'hold=off'
    [void](Confirm-Result 'Command returns to the panel speed 2' { param($s) -not $s.Hold -and ($s.Command -band 0xFF) -eq 0x20 } 40)
    [void](Confirm-Result 'Cooler returns to speed 2' { param($s) $s.ActualFan -eq 2 } 45)

    Set-Step 'Panel off'
    Send-Command 'power=off'
    [void](Confirm-Result 'Cooler stops' { param($s) $s.Power -eq 0 -and ($s.Command -band 0xFF) -eq 0 -and $s.ActualFan -eq 0 } 60)

    Set-Step 'Hold speed 2, panel off'
    Send-Command 'hold=2'
    [void](Confirm-Result 'Cooler runs at speed 2 with the panel off' { param($s) $s.HoldCount -gt 0 -and $s.ActualFan -eq 2 } 60)
    Watch-System 45

    if ($IncludeWater) {
        Set-Step 'Hold speed 2 with pump'
        Send-Command 'hold=2,pump'
        [void](Confirm-Result 'Pump runs' { param($s) ($s.Command -band 0xFF) -eq 0x22 -and ($s.State -band 0x02) } 120)
        Watch-System 60

        Set-Step 'Hold drain open'
        Send-Command 'hold=0,drain'
        [void](Confirm-Result 'Drain command sent, fan and pump stop' { param($s) ($s.Command -band 0xFF) -eq 0x01 -and -not ($s.State -band 0x06) } 60)
        Watch-System 120
    }

    Set-Step 'Hold released, panel off'
    Send-Command 'hold=off'
    [void](Confirm-Result 'Cooler returns to off' { param($s) -not $s.Hold -and ($s.Command -band 0xFF) -eq 0 -and $s.ActualFan -eq 0 } 60)
    Watch-System 30
}
catch {
    $failed = $_.Exception.Message
    Write-Log 'error' $failed
}
finally {
    $script:step = 'Finish'
    Write-Host ''
    Write-Host 'Releasing the hold and turning the system off...'
    if (Stop-Everything) { Write-Host 'Confirmed off.' }
    else { Write-Warning 'COULD NOT CONFIRM THE COOLER IS OFF. Turn it off at the panel. A hold ends by itself within 5 minutes.' }
    try {
        Send-Command "mode=$($start.system_mode)"
        Send-Command 'capture=off'
    }
    catch { Write-Warning 'Could not restore the original mode or stop the capture.' }
    Write-Log 'summary' @($results)
}

$results | Format-Table result, step, check, seconds -AutoSize | Out-String | Write-Host
if ($failed) { Write-Warning "Test did not complete: $failed" }
if (-not $Force) {
    Write-Log 'observation' (Read-Host 'Describe anything the panel or cooler did (faults, sounds, water), or press Enter')
}
Write-Host "Log file: $LogFile"
