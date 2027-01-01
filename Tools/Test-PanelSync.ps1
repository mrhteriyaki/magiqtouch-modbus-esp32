<#
Checks that the ESP32 module stays in sync with the control panel after each one is restarted.

1. Listens to normal traffic, checks acknowledgements and how often the panel sends each message.
2. Restarts the module and checks its values come back.
3. Asks you to restart the control panel and checks its updates resume.
4. Asks you to change the target temperature at the panel and checks the module follows.

The system must be off. The panel loses contact with the unit for a few seconds while the module restarts.
Takes about 10 minutes.

Example: .\Test-PanelSync.ps1 -Address 192.168.20.112
#>
param(
    [string]$Address = 'esp32-aircon.local',
    [string]$Password,          # Only needed if a login password is set on the module.
    [string]$LogFile = (Join-Path (Get-Location).Path ("panel-sync-test-{0:yyyyMMdd-HHmmss}.jsonl" -f (Get-Date))),
    [int]$ListenSeconds = 180,
    [int]$TimeoutSeconds = 300,
    [switch]$Force              # Do not ask questions.
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$base = "http://$Address"
if ($Password) {
    $login = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$Password")) }
    $PSDefaultParameterValues = @{ 'Invoke-RestMethod:Headers' = $login; 'Invoke-WebRequest:Headers' = $login }
}

# Messages the panel writes to the WiFi module, with the average seconds between each before the acknowledgement fix.
$writes = [ordered]@{
    'EB1005D80023' = @('Zone names 1-3', 20.0);     'EB1005FB0021' = @('Zone names 4-6', 21.8)
    'EB10061C002C' = @('Zone names 7-10', 21.8);    'EB1006480004' = @('Unknown 06 48', 18.5)
    'EB10064C0038' = @('Cooler information', 13.3); 'EB100684002A' = @('Unknown 06 84', 14.1)
    'EB1006AE002A' = @('Unknown 06 AE', 14.1);      'EB1006D80019' = @('Heater information', 13.3)
    'EB1008E50001' = @('Power state', 7.7);         'EB1008E60032' = @('Main status', 7.5)
    'EB1008E60034' = @('Main status (older panel)', 7.5)
}
# Values that should be the same after a restart. Temperatures can move by up to 2 degrees.
$fields = 'system_mode', 'target_temp', 'target_temp_zone2', 'evap_mode', 'heater_mode', 'zone1_name', 'zone2_name', 'heater_therm_temp', 'zone1_temp_sensor', 'zone2_temp_sensor', 'panel_command_count'
$temperatures = 'heater_therm_temp', 'zone1_temp_sensor', 'zone2_temp_sensor'

$script:step = 'Setup'
$script:nextSeq = 0
$script:pending = $null
$script:lastPanelTime = Get-Date
$script:counts = @{}; $script:acks = 0; $script:badAcks = 0; $script:missed = 0
$script:lastFrame = @{}
$script:drops = 0
$results = New-Object System.Collections.ArrayList

function Write-Log([string]$Type, $Data) {
    $entry = [ordered]@{ time = (Get-Date).ToString('HH:mm:ss.fff'); step = $script:step; type = $Type; data = $Data }
    Add-Content -LiteralPath $LogFile -Value ($entry | ConvertTo-Json -Compress -Depth 6) -Encoding UTF8
}

function Get-Module-Json([string]$Path) { Invoke-RestMethod -Uri "$base$Path" -TimeoutSec 4 -UseBasicParsing }

# Status with the zone names added, these are in /systeminfo.
function Get-Status {
    $status = Get-Module-Json '/api'
    $info = Get-Module-Json '/systeminfo'
    foreach ($name in 'zone1_name', 'zone2_name') { $status | Add-Member -NotePropertyName $name -NotePropertyValue $info.$name -Force }
    return $status
}

function Send-Command([string]$Command) {
    Invoke-RestMethod -Uri "$base/command" -Method Post -Body $Command -ContentType 'text/plain' -TimeoutSec 4 -UseBasicParsing | Out-Null
}

# Connections can drop now and then, mostly on WiFi. Only give up after 30 seconds without an answer.
function Invoke-Retry([scriptblock]$Action) {
    $until = (Get-Date).AddSeconds(30)
    while ($true) {
        try { return & $Action }
        catch {
            $script:drops++
            if ((Get-Date) -gt $until) { throw }
            Start-Sleep -Milliseconds 700
        }
    }
}

function Get-Uptime($Status) {
    if ($Status.uptime -match '^(\d+)d (\d+):(\d+):(\d+)$') { return [int]$Matches[1] * 86400 + [int]$Matches[2] * 3600 + [int]$Matches[3] * 60 + [int]$Matches[4] }
    return 0
}

function Test-Crc([string]$Hex) {
    $crc = 0xFFFF
    for ($i = 0; $i -lt $Hex.Length - 4; $i += 2) {
        $crc = $crc -bxor [Convert]::ToInt32($Hex.Substring($i, 2), 16)
        foreach ($bit in 1..8) { if ($crc -band 1) { $crc = ($crc -shr 1) -bxor 0xA001 } else { $crc = $crc -shr 1 } }
    }
    return $Hex.Substring($Hex.Length - 4) -eq ('{0:X2}{1:X2}' -f ($crc -band 0xFF), ($crc -shr 8))
}

function Reset-Counts { $script:counts = @{}; $script:acks = 0; $script:badAcks = 0; $script:missed = 0 }

function Read-Capture([int]$PanelPort) {
    $capture = Invoke-RestMethod -Uri "$base/capture" -TimeoutSec 8 -UseBasicParsing  # Can take a few seconds on WiFi.
    if (-not $capture.enabled -or $capture.total -lt $script:nextSeq) {
        Send-Command 'capture=on'
        $script:nextSeq = 0; $script:pending = $null
        Write-Log 'note' 'Capture started'
        return
    }
    foreach ($frame in $capture.frames) {
        if ($frame.seq -lt $script:nextSeq) { continue }
        $script:missed += $frame.seq - $script:nextSeq
        $script:nextSeq = $frame.seq + 1
        $hex = $frame.hex
        if ($frame.s -eq $PanelPort) { $script:lastPanelTime = Get-Date }

        # The acknowledgement is always the very next message.
        if ($null -ne $script:pending) {
            if ($frame.seq -eq $script:pending.seq + 1) {
                if ($frame.s -eq 0 -and $hex.Length -eq 16 -and $hex.StartsWith($script:pending.head) -and (Test-Crc $hex)) { $script:acks++ }
                else { $script:badAcks++ }
            }
            $script:pending = $null
        }
        $head = $hex.Substring(0, [Math]::Min(12, $hex.Length))
        if ($frame.s -ne 0 -and $hex.Length -gt 16 -and $writes.Contains($head)) {
            $script:counts[$head] = 1 + $script:counts[$head]
            $script:pending = @{ seq = $frame.seq; head = $head }
        }

        # Remove WiFi name, MAC address and serial numbers from the log.
        if ($hex -match '^(EB0324|EB030[AC]|020324|8D03[67])') { $hex = $hex.Substring(0, 6) + '-REMOVED' }
        $key = "$($frame.s) $head"
        if ($script:lastFrame[$key] -ne $hex) { Write-Log 'frame' ([ordered]@{ seq = $frame.seq; t = $frame.t; s = $frame.s; hex = $hex }) }
        $script:lastFrame[$key] = $hex
    }
}

function Add-Result([string]$Name, [bool]$Passed, [string]$Detail) {
    $result = [pscustomobject][ordered]@{ result = $(if ($Passed) { 'PASS' } else { 'FAIL' }); step = $script:step; check = $Name; detail = $Detail }
    [void]$results.Add($result)
    Write-Log 'result' $result
    Write-Host "  $($result.result): $Name. $Detail"
}

function Set-Step([string]$Name) {
    $script:step = $Name
    Write-Host ''
    Write-Host "== $Name"
    Write-Log 'note' 'Step started'
}

function Get-Differences($Before, $Now, [string[]]$Names) {
    foreach ($name in $Names) {
        # The command count can go up by itself, so only check it has been received.
        $same = if ($name -eq 'panel_command_count') { [bool]$Before.$name -eq [bool]$Now.$name }
        elseif ($temperatures -contains $name) { [Math]::Abs([int]$Before.$name - [int]$Now.$name) -le 2 } else { $Before.$name -eq $Now.$name }
        if (-not $same) { "$name was '$($Before.$name)' now '$($Now.$name)'" }
    }
}

# --- Checks before starting ---
$before = Invoke-Retry { Get-Status }
$port = (Invoke-Retry { Get-Module-Json '/raw' }).panel_port
if ($before.system_power -ne 0) { Write-Error 'The system is on. Turn it off at the panel and run this again.' }
if (-not $port) { Write-Error 'The module has not detected the panel yet. Wait a minute and run this again.' }
if (-not $before.zone1_name) { Write-Error 'The module has no zone names yet. Wait a minute and run this again. If they are still missing, the panel is not resending them after a module restart: note this, then restart the panel and run this again.' }
Write-Log 'status' $before

$failed = $null
try {
    # 1. Normal traffic.
    Set-Step 'Normal traffic'
    Write-Host "Listening for $ListenSeconds seconds."
    Invoke-Retry { Read-Capture $port }
    Reset-Counts
    $began = Get-Date
    while (((Get-Date) - $began).TotalSeconds -lt $ListenSeconds) { Start-Sleep -Milliseconds 700; Invoke-Retry { Read-Capture $port } }
    $elapsed = ((Get-Date) - $began).TotalSeconds
    $rates = foreach ($head in $writes.Keys) {
        $count = [int]$script:counts[$head]
        if ($head -eq 'EB1008E60034' -and $count -eq 0) { continue }
        [pscustomobject][ordered]@{ message = $writes[$head][0]; count = $count; seconds = $(if ($count) { [Math]::Round($elapsed / $count, 1) } else { 'none' }); before = $writes[$head][1] }
    }
    Write-Log 'rates' @($rates)
    $rates | Format-Table @{ n = 'Message'; e = { $_.message } }, @{ n = 'Count'; e = { $_.count } }, @{ n = 'Every (s)'; e = { $_.seconds } }, @{ n = 'Before fix (s)'; e = { $_.before } } -AutoSize | Out-String | Write-Host
    if ($script:acks + $script:badAcks -eq 0) { Write-Host '  No panel updates seen, the panel may only send changes now.' }
    else { Add-Result 'Acknowledgements are valid' ($script:badAcks -eq 0) "$($script:acks) valid, $($script:badAcks) invalid, $($script:missed) messages missed." }

    # 2. Restart the module.
    Set-Step 'Module restart'
    $before = Invoke-Retry { Get-Status }
    Write-Log 'status' $before
    $oldUptime = Get-Uptime $before
    try { [void](Get-Module-Json '/restart') } catch { }
    $began = Get-Date; $sent = $began
    $now = $null; $online = $false; $differences = @('no reply from module'); $nextNote = 15
    while (((Get-Date) - $began).TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Milliseconds 700
        try {
            $now = Get-Status
            if (-not $online) {
                if ((Get-Uptime $now) -ge $oldUptime -and ((Get-Date) - $began).TotalSeconds -lt $oldUptime) {
                    # Still running, send the restart again if the first one was lost.
                    if (((Get-Date) - $sent).TotalSeconds -gt 10) { $sent = Get-Date; Write-Log 'note' 'Restart sent again'; [void](Get-Module-Json '/restart') }
                    continue
                }
                $online = $true
                Write-Host "  Module back after $([Math]::Round(((Get-Date) - $began).TotalSeconds)) seconds."
                Write-Log 'status' $now
            }
            Read-Capture $port
        }
        catch { continue }
        $differences = @(Get-Differences $before $now $fields)
        if ($differences.Count -eq 0) { break }
        if (((Get-Date) - $began).TotalSeconds -gt $nextNote) { $nextNote += 15; Write-Host "  Waiting for: $($differences -join ', ')" }
    }
    Write-Log 'status' $now
    Add-Result 'All values came back' ($online -and $differences.Count -eq 0) $(if ($differences.Count) { "Not matching: $($differences -join ', ')" } else { "After $([Math]::Round(((Get-Date) - $began).TotalSeconds)) seconds." })

    # 3. Restart the control panel.
    # Still compared with the values from before the module restart.
    Set-Step 'Control panel restart'
    Write-Host 'Restart the control panel now (power off, wait 10 seconds, power on).'
    Write-Host 'It does not matter if this restarts the module as well.'
    $began = Get-Date
    $script:lastPanelTime = Get-Date
    $oldUptime = Get-Uptime (Invoke-Retry { Get-Status })
    $stopped = $false; $synced = $false; $moduleRestarted = $false; $backAt = $null
    while (((Get-Date) - $began).TotalSeconds -lt $TimeoutSeconds) {
        Start-Sleep -Milliseconds 700
        $silent = ((Get-Date) - $script:lastPanelTime).TotalSeconds
        try {
            $now = Get-Status
            if ((Get-Uptime $now) -lt $oldUptime) { $moduleRestarted = $true; Write-Host '  The module restarted too.' }
            $oldUptime = Get-Uptime $now
            Read-Capture $port
            $quiet = ((Get-Date) - $script:lastPanelTime).TotalSeconds
        }
        catch { continue }
        if (-not $stopped -and ($quiet -ge 5 -or $moduleRestarted)) {
            $stopped = $true
            Reset-Counts
            Write-Host '  Panel is off.'
            Write-Log 'note' 'Panel stopped'
        }
        if ($stopped -and $null -eq $backAt -and $quiet -lt 2) {
            $backAt = Get-Date
            Write-Host '  Panel is back.'
            Write-Log 'note' 'Panel messages resumed'
        }
        # Needs new updates from the panel, as the module still has the old values if it stayed on.
        $mainUpdates = [int]$script:counts['EB1008E60032'] + [int]$script:counts['EB1008E60034']
        if ($null -ne $backAt -and $mainUpdates -gt 0 -and $script:counts['EB1005D80023'] -and $script:counts['EB1008E50001'] -and
            @(Get-Differences $before $now ($fields | Where-Object { $_ -ne 'panel_command_count' })).Count -eq 0) { $synced = $true; break }
    }
    Write-Log 'status' $now
    $differences = @(Get-Differences $before $now ($fields | Where-Object { $_ -ne 'panel_command_count' }))
    if (-not $stopped) { Add-Result 'Panel restart detected' $false 'The panel did not stop sending messages.' }
    elseif ($synced) { Add-Result 'Panel updates resumed and values match' $true "$([Math]::Round(((Get-Date) - $backAt).TotalSeconds)) seconds after the panel came back." }
    else {
        $received = @($script:counts.Keys | ForEach-Object { $writes[$_][0] }) -join ', '
        Add-Result 'Panel updates resumed and values match' $false "Received: $(if ($received) { $received } else { 'nothing' }). Not matching: $(if ($differences.Count) { $differences -join ', ' } else { 'none' })"
    }

    # 4. Change at the panel.
    Set-Step 'Change at the panel'
    $before = Invoke-Retry { Get-Status }
    Write-Host "Change the target temperature at the panel. It is now $($before.target_temp). You may need to turn the system on to do this."
    $began = Get-Date
    $changed = $false
    while (((Get-Date) - $began).TotalSeconds -lt [Math]::Min(180, $TimeoutSeconds)) {
        Start-Sleep -Milliseconds 700
        try { $now = Get-Status; Read-Capture $port } catch { continue }
        if ($now.target_temp -ne $before.target_temp) { $changed = $true; break }
    }
    Write-Log 'status' $now
    Add-Result 'Module followed the change' $changed "Target temperature was $($before.target_temp), now $($now.target_temp)."
}
catch {
    $failed = $_.Exception.Message
    Write-Log 'error' $failed
}
finally {
    try { Invoke-Retry { Send-Command 'capture=off' } } catch { Write-Warning 'Could not stop the capture.' }
    $script:step = 'Finish'
    Write-Log 'summary' @($results)
    Write-Log 'dropped_connections' $script:drops
}

Write-Host ''
$results | Format-Table result, step, check -AutoSize | Out-String | Write-Host
if ($script:drops) { Write-Host "Dropped connections retried: $($script:drops)" }
if ($failed) { Write-Warning "Test did not complete: $failed" }
if (-not $Force) {
    Write-Log 'observation' (Read-Host 'Does the panel match the module, and were there any faults or prompts? Type what you saw, or press Enter')
}
Write-Host 'Change the temperature back and turn the system off if you turned it on.'
Write-Host "Log file: $LogFile"
