<#
Checks the pump and drain flags from the evap unit against the control panel's info screen.

Compares register 02 0035 (02 = pump running, 01 = drain open) with what you read from the panel, with the cooler off,
running, turned off again, and after a manual drain. The flags are not shown until the end, so they cannot affect your answers.
The command sent to the unit (02 0031) is logged too, to tell if the panel shows the unit's status or just the command.

The script only reads from the module, it does not send any commands. You operate the panel when asked.
The system must be off to start. Takes about 10 minutes, and uses the pump and water. The tank is drained at the end.

Example: .\Test-PanelInfo.ps1 -Address 192.168.20.112
#>
param(
    [string]$Address = 'esp32-aircon.local',
    [string]$Password,          # Only needed if a login password is set on the module.
    [string]$LogFile = (Join-Path (Get-Location).Path ("panel-info-test-{0:yyyyMMdd-HHmmss}.jsonl" -f (Get-Date))),
    [int]$StableSeconds = 12,   # The panel reads the status about every 10 seconds. A reading only counts if the flag has not changed for this long.
    [int]$PumpSeconds = 300,    # Longest wait for the pump to start, the tank may need to fill first.
    [int]$StopSeconds = 120,
    [int]$DrainSeconds = 180,
    [int]$MatchSeconds = 5      # Longest time between the pump flag and the panel changing.
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$base = "http://$Address"
if ($Password) {
    $login = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$Password")) }
    $PSDefaultParameterValues = @{ 'Invoke-RestMethod:Headers' = $login; 'Invoke-WebRequest:Headers' = $login }
}
$bits = @{ Pump = 2; Drain = 1 }

$script:step = 'Setup'
$script:unit = $null            # Latest values from the module.
$script:last = @{}              # Last value of each flag, State or Command and then the name.
$script:changed = @{}           # Time each flag last changed.
$results = New-Object System.Collections.ArrayList

function Write-Log([string]$Type, $Data) {
    $entry = [ordered]@{ time = (Get-Date).ToString('HH:mm:ss.fff'); step = $script:step; type = $Type; data = $Data }
    Add-Content -LiteralPath $LogFile -Value ($entry | ConvertTo-Json -Compress -Depth 6) -Encoding UTF8
}

# Connections can drop now and then, mostly on WiFi. Only give up after 30 seconds without an answer.
function Get-Module-Json([string]$Path) {
    $until = (Get-Date).AddSeconds(30)
    while ($true) {
        try { return Invoke-RestMethod -Uri "$base$Path" -TimeoutSec 5 -UseBasicParsing }
        catch {
            if ((Get-Date) -gt $until) { throw }
            Start-Sleep -Milliseconds 700
        }
    }
}

function Read-Unit {
    $raw = Get-Module-Json '/raw'
    $now = Get-Date
    if ($null -eq $raw.unit_operating_state -or $null -eq $raw.unit_normal_command) { $script:unit = $null; return }
    $script:unit = [pscustomobject]@{
        State = [int]$raw.unit_operating_state
        Command = [int]$raw.unit_normal_command
        StateAge = [double]$raw.unit_operating_state_age_ms / 1000
    }
    foreach ($source in 'State', 'Command') {
        $value = $script:unit.$source
        if ($script:last[$source] -ne $value) {
            Write-Log 'register' ([ordered]@{ register = $(if ($source -eq 'State') { '02 0035' } else { '02 0031' }); value = '{0:X4}' -f $value })
            $script:last[$source] = $value
        }
        $age = if ($source -eq 'State') { $raw.unit_operating_state_age_ms } else { $raw.unit_normal_command_age_ms }
        foreach ($name in $bits.Keys) {
            $on = [bool]($value -band $bits[$name])
            $key = "$source $name"
            if ($script:last[$key] -ne $on) {
                $script:last[$key] = $on
                $script:changed[$key] = $now.AddMilliseconds(-[double]$age)
            }
        }
    }
}

function Listen([int]$Seconds) {
    $until = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $until) { Read-Unit; Start-Sleep -Milliseconds 500 }
}

# Waits for the unit, then long enough for the panel to show it. The panel is still read if the time runs out, as the flag may be what is wrong.
function Wait-Unit([int]$Seconds, [scriptblock]$Done) {
    Write-Host "  Waiting for the unit, up to $Seconds seconds..."
    $until = (Get-Date).AddSeconds($Seconds)
    $found = $false
    while (-not $found -and (Get-Date) -lt $until) {
        Read-Unit
        if ($script:unit -and (& $Done)) { $found = $true } else { Start-Sleep -Milliseconds 500 }
    }
    if (-not $found) { Write-Log 'note' "Expected status not seen in $Seconds seconds" }
    Listen ($StableSeconds + 1)
}

# Returns the key pressed as one of $Keys. Keeps reading the unit while waiting.
function Wait-Key([string]$Message, [string[]]$Keys) {
    Write-Host $Message
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }  # Ignore keys pressed before the question.
    while ($true) {
        while ([Console]::KeyAvailable) {
            $key = [string][Console]::ReadKey($true).Key
            if ($Keys -contains $key) { return $key }
        }
        Read-Unit
        Start-Sleep -Milliseconds 200
    }
}

function Add-Result([string]$Item, [string]$Panel, [string]$Flag, [string]$Command, [string]$Result) {
    $entry = [pscustomobject][ordered]@{ step = $script:step; item = $Item; panel = $Panel; flag = $Flag; command = $Command; result = $Result }
    [void]$results.Add($entry)
    Write-Log 'result' $entry
}

function Get-Text([bool]$On) { if ($On) { 'on' } else { 'off' } }

# Asks what the panel shows, and compares it with the flags at the time of the answer.
function Compare-Panel {
    Write-Host 'Look at the info screen on the panel.'
    foreach ($item in 'Pump', 'Drain') {
        $question = if ($item -eq 'Pump') { '  Is the pump shown as on/running?' } else { '  Is the drain shown as open/draining?' }
        for ($try = 1; $try -le 3; $try++) {
            $key = Wait-Key "$question  [Y = yes, N = no, X = not shown]" 'Y', 'N', 'X'
            $answered = Get-Date
            Write-Host "    $key"
            Read-Unit
            if ($key -eq 'X') { break }
            $steady = $script:unit -and $script:unit.StateAge -lt 30 -and ($answered - $script:changed["State $item"]).TotalSeconds -ge $StableSeconds
            if ($steady) { break }
            Write-Log 'note' "$item changed or was not up to date, answer $key not used"
            if ($try -lt 3) {
                Write-Host '    The unit was still changing, check the panel again in a moment.'
                Listen ($StableSeconds + 1)
            }
        }
        $flag = if ($script:unit) { Get-Text $script:last["State $item"] } else { '-' }
        $command = if ($script:unit) { Get-Text $script:last["Command $item"] } else { '-' }
        $panel = switch ($key) { 'Y' { 'on' } 'N' { 'off' } default { 'not shown' } }
        $result = if ($key -eq 'X') { 'Not shown' } elseif (-not $steady) { 'Unclear' } elseif ($panel -eq $flag) { 'Match' } else { 'No match' }
        Add-Result $item $panel $flag $command $result
    }
    # May help to identify the 10 flag, possibly water level or inlet.
    $flag10 = if ($script:unit) { Get-Text ([bool]($script:unit.State -band 0x10)) } else { '-' }
    $other = Read-Host '  Type any other cooler values shown, such as water level or inlet (Enter = none)'
    if ($other) {
        Write-Log 'other' ([ordered]@{ shown = $other; flag_10 = $flag10 })
        [void]$others.Add([pscustomobject][ordered]@{ step = $script:step; flag_10 = $flag10; shown = $other })
    }
}

function Set-Step([string]$Name) {
    $script:step = $Name
    Write-Host ''
    Write-Host "== $Name"
    Write-Log 'note' 'Step started'
}

# A flag is only confirmed if it was correct both on and off, with no wrong readings.
function Get-Verdict([string]$Item) {
    $rows = @($results | Where-Object { $_.item -eq $Item })
    $matched = @($rows | Where-Object { $_.result -eq 'Match' })
    if ($rows | Where-Object { $_.result -eq 'No match' }) { return 'NOT CONFIRMED, the panel and the flag were different' }
    if (-not ($matched | Where-Object { $_.flag -eq 'on' }) -or -not ($matched | Where-Object { $_.flag -eq 'off' })) { return 'NOT CONFIRMED, needs a match both on and off' }
    if ($Item -eq 'Pump' -and $script:pumpTiming -eq 'Matches the command') { return 'NOT CONFIRMED, the panel changed with the command instead of the flag' }
    $separate = @($matched | Where-Object { $_.flag -ne $_.command }).Count -or ($Item -eq 'Pump' -and $script:pumpTiming -eq 'Match')
    if ($separate) { return 'Confirmed, the panel shows the status and not just the command' }
    return 'Confirmed, but the command was the same each time so the panel could be showing that instead'
}

$others = New-Object System.Collections.ArrayList
$script:pumpTiming = 'Skipped'

# --- Checks before starting ---
if ((Get-Module-Json '/api').system_power -ne 0) { Write-Error 'The system is on. Turn it off at the panel and run this again.' }
if ((Get-Module-Json '/raw').maintenance_hold) { Write-Error 'A maintenance hold is active. Use hold=off and run this again.' }
Read-Unit
if (-not $script:unit) { Write-Error 'The module has not seen the evap unit status yet. Wait a minute and run this again.' }

Write-Host 'This uses the pump and water, then drains the tank. Check water can drain away safely.'
Write-Host 'Only use the panel when asked, and leave Home Assistant controls alone.'

$failed = $null
$completed = $false
try {
    Set-Step 'Off'
    Listen ($StableSeconds + 1)
    Compare-Panel

    Set-Step 'Pump start'
    $began = Get-Date
    $key = Wait-Key ("Turn the system on in Cool mode, then go straight to the info screen and watch the pump.`n" +
        '  Press Enter the moment it changes to on. Press S if it was already on, or cannot be seen.') 'Enter', 'S'
    $pressed = Get-Date
    if ($key -eq 'S') { Write-Host '  Skipped.'; Write-Log 'note' 'Skipped' }
    else {
        Write-Host '  Checking...'
        Listen ($StableSeconds + 1)
        # Seconds from each change to the key press, only if it changed during this step.
        $delay = @{}
        foreach ($source in 'State', 'Command') {
            if ($script:last["$source Pump"] -and $script:changed["$source Pump"] -gt $began) {
                $delay[$source] = [Math]::Round(($pressed - $script:changed["$source Pump"]).TotalSeconds, 1)
            }
        }
        $nearFlag = $delay.ContainsKey('State') -and [Math]::Abs($delay.State) -le $MatchSeconds
        $nearCommand = $delay.ContainsKey('Command') -and [Math]::Abs($delay.Command) -le $MatchSeconds
        $script:pumpTiming = if ($nearFlag -and -not $nearCommand) { 'Match' } elseif ($nearCommand -and -not $nearFlag) { 'Matches the command' } else { 'Unclear' }
        Write-Log 'pump_timing' ([ordered]@{ seconds_after_flag = $delay.State; seconds_after_command = $delay.Command; result = $script:pumpTiming })
    }

    Set-Step 'Cooler running'
    Wait-Unit $PumpSeconds { $script:last['State Pump'] }
    Compare-Panel

    Set-Step 'Cooler off'
    [void](Wait-Key 'Turn the system off.  [Enter = done]' 'Enter')
    Wait-Unit $StopSeconds { -not $script:last['State Pump'] }
    Compare-Panel

    Set-Step 'Manual drain'
    if ((Wait-Key 'Start Settings > Cooler > Manual Drain, if water can drain away safely.  [Enter = done, S = skip]' 'Enter', 'S') -eq 'S') {
        Write-Host '  Skipped.'
        Write-Log 'note' 'Skipped'
    }
    else {
        # The command ends after about 40 seconds but the valve stays open, so this shows which one the panel uses.
        Wait-Unit $DrainSeconds { $script:last['State Drain'] -and -not $script:last['Command Drain'] }
        Compare-Panel
    }
    $completed = $true
}
catch {
    $failed = $_.Exception.Message
    Write-Log 'error' $failed
}
finally {
    if (-not $completed) { Write-Warning 'The test did not complete. Check that the system is off at the panel.' }
}

$verdicts = [ordered]@{ Pump = Get-Verdict 'Pump'; Drain = Get-Verdict 'Drain' }
$script:step = 'Finish'
Write-Log 'summary' ([ordered]@{ results = @($results); pump_timing = $script:pumpTiming; other = @($others); verdict = $verdicts })

Write-Host ''
Write-Host '== Results (panel = your answer, flag = 02 0035, command = 02 0031)'
$results | Format-Table step, item, panel, flag, command, result -AutoSize | Out-String | Write-Host
if ($others.Count) { $others | Format-Table step, flag_10, shown -AutoSize -Wrap | Out-String | Write-Host }
Write-Host "Pump start timing: $($script:pumpTiming)"
foreach ($item in $verdicts.Keys) { Write-Host "${item}: $($verdicts[$item])" }
if ($failed) { Write-Warning "Error: $failed" }
Write-Host "Log file: $LogFile"
