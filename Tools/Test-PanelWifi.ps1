<#
Tests setting the module's WiFi from the control panel. Asks you to do each step at the panel, about 15 minutes.

1. Monitor mode: control commands are refused, and nothing is sent to the panel when it is turned off.
2. WiFi setup screen: every request is answered and the network list is shown.
3. Wrong password: does not connect, and the previous network is kept.
4. Disconnect: the network is cleared, the module restarts. Skipped if the module was not connected to WiFi.
5. Correct password: connects.
6. Module restart: connects again by itself, so the settings were saved.
7. Panel restart: the 6 register request is answered, and "System modification detected" is not shown.

Use the Ethernet address if the module has one, the connection is lost when the WiFi network changes otherwise.
The system must be off. Steps 3 to 5 change the module's WiFi network.

Use -Original to record the same steps at the panel (all except 1 and 6) with the original WiFi module connected instead. The
ESP32 is put in monitor mode and only listens. The results are shown as
yes or no instead of pass or fail, they are to compare with. THIS LOG WILL CONTAIN
THE WIFI PASSWORD. Logs from both can contain network names, account email, serial numbers and MAC addresses.

Example: .\Test-PanelWifi.ps1 -Address 192.168.20.112
#>
param(
    [string]$Address = 'esp32-aircon.local',
    [string]$Password,          # Only needed if a login password is set on the module.
    [switch]$Original,
    [string]$LogFile = (Join-Path $PSScriptRoot ("panel-wifi-{0}-{1:yyyyMMdd-HHmmss}.jsonl" -f $(if ($Original) { 'original' } else { 'test' }), (Get-Date))),
    [int]$MonitorSeconds = 25,
    [int]$WrongSeconds = 80,     # The module tries for 25 seconds, then reports disconnected for 2 more minutes.
    [int]$JoinSeconds = 60,      # Longest time to wait for a connection.
    [int]$RestartSeconds = 180   # Recorded after the panel restart.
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
$script:missed = 0
$script:restarts = 0
$script:started = $false
$script:pending = $null       # Request to the WiFi module without a reply yet.
$script:status = $null        # Last WiFi status given to the panel.
$script:commandNumber = $null
$script:passwordTime = $null
$script:results = New-Object System.Collections.ArrayList
$setupBlocks = '0259', '027B', '02E2', '0315', '0348', '0362', '0383'

function Write-Log([string]$Type, $Data) {
    $entry = [ordered]@{ time = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss.fff'); step = $script:step; type = $Type; data = $Data }
    $script:writer.WriteLine(($entry | ConvertTo-Json -Compress -Depth 6))
}

function Get-Module-Json([string]$Path) { Invoke-RestMethod -Uri "$base$Path" -TimeoutSec 5 -UseBasicParsing }

function Send-Command([string]$Command) {
    Invoke-RestMethod -Uri "$base/command" -Method Post -Body $Command -ContentType 'text/plain' -TimeoutSec 5 -UseBasicParsing | Out-Null
}

# Status code of a command that is expected to be refused.
function Get-CommandCode([string]$Command) {
    try { Send-Command $Command; return 200 }
    catch {
        if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
        throw
    }
}

# The module can be restarting, only give up after 2 minutes without an answer.
function Invoke-Retry([scriptblock]$Action) {
    $until = (Get-Date).AddSeconds(120)
    $told = $false
    $began = Get-Date
    while ($true) {
        try {
            $value = & $Action
            if ($told) { Write-Host '  Connected to the module again.' }
            return $value
        }
        catch {
            if ((Get-Date) -gt $until) { throw "No answer from the module for 2 minutes. $($_.Exception.Message)" }
            if (-not $told -and ((Get-Date) - $began).TotalSeconds -gt 5) {
                $told = $true
                Write-Host '  No answer from the module, still trying...' -ForegroundColor Yellow
                Write-Log 'note' 'Connection lost'
            }
            Start-Sleep -Milliseconds 700
        }
    }
}

# Passed can be $null if it could not be checked.
function Add-Result([string]$Check, $Passed, [string]$Detail) {
    $result = if ($null -eq $Passed) { 'UNCLEAR' } elseif ($Original) { $(if ($Passed) { 'yes' } else { 'no' }) } elseif ($Passed) { 'PASS' } else { 'FAIL' }
    [void]$script:results.Add([pscustomobject][ordered]@{ step = $script:step; check = $Check; result = $result; detail = $Detail })
    Write-Log 'result' ([ordered]@{ check = $Check; result = $result; detail = $Detail })
    $color = switch ($result) { 'PASS' { 'Green' } 'FAIL' { 'Red' } 'UNCLEAR' { 'Yellow' } default { 'Gray' } }
    Write-Host "  $result  $Check  $Detail" -ForegroundColor $color
}

# Messages seen in the current step. Answered and unanswered hold the first register and count of each request.
function Reset-Seen {
    $script:answered = @{}
    $script:unanswered = @{}
    $script:writes = @{}
    $script:listStarts = New-Object System.Collections.ArrayList
    $script:statuses = New-Object System.Collections.ArrayList
}
Reset-Seen

function Clear-Pending {
    if ($script:pending) { $script:unanswered[$script:pending.key] = 1 + $script:unanswered[$script:pending.key] }
    $script:pending = $null
}

# Requests and replies are told apart by length, so the original module can be wired to either side.
function Read-Frame($Frame) {
    $hex = [string]$Frame.hex
    if ($hex.Length -lt 10) { return }
    if ($hex.Substring(0, 2) -ne 'EB') { Clear-Pending; return }
    $function = $hex.Substring(2, 2)
    $isRead = $function -eq '03'
    $isWrite = $function -eq '10'

    if (($isRead -and $hex.Length -eq 16) -or ($isWrite -and $hex.Length -gt 18)) {
        Clear-Pending
        $key = '{0} {1} x{2}' -f $(if ($isRead) { 'R' } else { 'W' }), $hex.Substring(4, 4), [Convert]::ToInt32($hex.Substring(8, 4), 16)
        $script:pending = @{ key = $key; function = $function; register = $hex.Substring(4, 4) }
        if ($isWrite) {
            $register = $hex.Substring(4, 4)
            $script:writes[$register] = $hex.Substring(14, $hex.Length - 18)
            if ($register -eq '027B') { $script:passwordTime = Get-Date }
            if ($register -eq '029C') { [void]$script:listStarts.Add($script:writes[$register]) }
            if ($register -eq '029C') { Write-Host "  The panel asked for the network list (029C = $($script:writes[$register]))." }
        }
    }
    elseif ($script:pending -and $script:pending.function -eq $function) {
        $script:answered[$script:pending.key] = $hex
        if ($script:pending.register -eq '0258' -and $isRead) {
            $status = $hex.Substring(8, 2)
            if ($status -ne $script:status) {
                Write-Host "  WiFi status given to the panel: $status"
                Write-Log 'note' "WiFi status $status"
            }
            $script:status = $status
            [void]$script:statuses.Add(@{ time = Get-Date; status = $status })
        }
        elseif ($script:pending.register -eq '0B0C' -and $isRead) { $script:commandNumber = $hex.Substring(6, 4) }
        $script:pending = $null
    }
}

function Start-Capture {
    if ($Original) { Send-Command 'monitor=on' }   # First, so the ESP32 stops replying as soon as possible.
    Send-Command 'capture=on'
    $script:nextSeq = 0; $script:pending = $null
}

function Read-Capture {
    $capture = Get-Module-Json "/capture?since=$($script:nextSeq)"
    if (-not $capture.enabled -or $capture.total -lt $script:nextSeq) {
        Start-Capture
        $script:restarts++
        Write-Log 'note' 'Capture was off, the ESP32 has likely restarted. Turned on again'
        return
    }
    foreach ($frame in $capture.frames) {
        if ($frame.seq -lt $script:nextSeq) { continue }
        if ($frame.seq -gt $script:nextSeq) { $script:missed += $frame.seq - $script:nextSeq; $script:pending = $null }
        $script:nextSeq = $frame.seq + 1
        Write-Log 'frame' ([ordered]@{ seq = $frame.seq; t = $frame.t; s = $frame.s; hex = $frame.hex })
        Read-Frame $frame
    }
}

# Reads a line, and keeps recording while waiting for it.
function Read-Answer([string]$Question) {
    Write-Host "$Question " -NoNewline -ForegroundColor Cyan
    $line = ''
    if ([Console]::IsInputRedirected) {
        $line = [string][Console]::In.ReadLine()
        Invoke-Retry { Read-Capture }
    }
    else {
        while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }  # Ignore keys pressed before the question.
        :typing while ($true) {
            while ([Console]::KeyAvailable) {
                $key = [Console]::ReadKey($true)
                if ($key.Key -eq 'Enter') { break typing }
                if ($key.Key -eq 'Backspace') {
                    if ($line) { $line = $line.Substring(0, $line.Length - 1); Write-Host "`b `b" -NoNewline }
                }
                elseif (-not [char]::IsControl($key.KeyChar)) { $line += $key.KeyChar; Write-Host $key.KeyChar -NoNewline }
            }
            Invoke-Retry { Read-Capture }
            Start-Sleep -Milliseconds 200
        }
    }
    Write-Host ''
    Write-Log 'answer' ([ordered]@{ question = $Question; answer = $line })
    return $line.Trim()
}

function Read-YesNo([string]$Question) {
    while ($true) {
        $answer = Read-Answer "$Question (y/n)"
        if ($answer -match '^y') { return $true }
        if ($answer -match '^n') { return $false }
    }
}

# Records until the time is up, or $Until returns true.
function Watch-Messages([int]$Seconds, [scriptblock]$Until) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ($true) {
        Invoke-Retry { Read-Capture }
        if ($Until -and (& $Until)) { return }
        if ((Get-Date) -ge $end) { return }
        Start-Sleep -Milliseconds 300
    }
}

function Set-Step([string]$Name) {
    $script:step = $Name
    Reset-Seen
    Write-Host ''
    Write-Host "== $Name"
    Write-Log 'note' 'Step started'
}

function Get-WifiAddress { return [string](Invoke-Retry { Get-Module-Json '/network' }).WIFI_IP }

function Test-Unanswered {
    $list = @($script:unanswered.Keys | Sort-Object)
    Add-Result 'All panel requests answered' ($list.Count -eq 0) $(if ($list) { "Not answered: $($list -join ', ')" })
}

# Waits for the panel to send the password.
function Wait-Password([string]$Message) {
    $script:passwordTime = $null
    [void](Read-Answer "$Message Press Enter here first, then do it. [Enter]")
    Write-Host '  Waiting for the password from the panel, up to 5 minutes...'
    if (-not $script:passwordTime) { Watch-Messages 300 { $null -ne $script:passwordTime } }
    if (-not $script:passwordTime) {
        Add-Result 'Password received from the panel' $false 'Not sent within 5 minutes'
        return $false
    }
    Add-Result 'Password received from the panel' $true
    if (-not $Original) {
        Add-Result 'Password hidden in the message capture' ($script:writes['027B'] -match '^0+$')
    }
    return $true
}

# --- Checks before starting ---
$LogFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogFile)
$script:writer = New-Object System.IO.StreamWriter($LogFile, $false, (New-Object System.Text.UTF8Encoding($false)))
$script:writer.AutoFlush = $true

$failed = $null
try {
    if ((Invoke-Retry { Get-Module-Json '/api' }).system_power -ne 0) { throw 'The system is on. Turn it off at the panel and run this again.' }
    if (-not $Original -and (Get-CommandCode 'monitor=check') -ne 400) {
        throw 'This firmware does not have WiFi setup from the panel. Upload the new version first, or use -Original.'
    }
    $wifiBefore = Get-WifiAddress
    $hadWifi = $wifiBefore -and $wifiBefore -ne '0.0.0.0'
    Write-Host "Module WiFi address: $(if ($hadWifi) { $wifiBefore } else { 'not connected' })"
    if ($hadWifi -and $wifiBefore -eq $Address -and -not $Original) {
        Write-Warning 'You are connected over the module''s WiFi. The connection will be lost when the network changes, use the Ethernet address if there is one.'
    }
    $script:started = $true
    Start-Capture

    if ($Original) {
        Write-Host 'Monitor mode is on. The log will contain the WiFi password, use a temporary network.' -ForegroundColor Yellow
        [void](Read-Answer 'Connect the original module, and wait until the panel shows it. [Enter]')
    }
    else {
        Set-Step 'Monitor mode'
        Write-Host "Recording for $($MonitorSeconds * 2) seconds, leave the panel alone."
        Watch-Messages $MonitorSeconds { $null -ne $script:commandNumber }
        $numberBefore = $script:commandNumber
        Send-Command 'monitor=on'
        # Not a valid speed, so nothing is changed even if it is accepted.
        $code = Get-CommandCode 'fanspeed=99'
        Add-Result 'Control command refused in monitor mode' ($code -eq 409) "Code $code"
        Watch-Messages 5
        Send-Command 'monitor=off'
        $script:commandNumber = $null
        Watch-Messages $MonitorSeconds
        Add-Result 'Module replies to the panel again' ($null -ne $script:commandNumber)
        Add-Result 'No command sent to the panel' ($numberBefore -and $numberBefore -eq $script:commandNumber) "Command number $numberBefore before, $($script:commandNumber) after"
        Add-Result 'System is still off' ((Invoke-Retry { Get-Module-Json '/api' }).system_power -eq 0)
    }

    Set-Step 'WiFi setup screen'
    [void](Read-Answer 'Open the MagIQtouch Smart App Setup screen, then Wi-Fi Connection. If it shows as connected choose Modify Wi-Fi Connection, do not disconnect. Press Enter once the network list is shown, or after 30 seconds. [Enter]')
    $blocks = @($setupBlocks | Where-Object { $block = $_; $script:answered.Keys -like "R $block *" })
    Add-Result 'Setup blocks answered' ($blocks.Count -eq $setupBlocks.Count) "$($blocks.Count) of $($setupBlocks.Count)"
    $list = $script:answered['R 029D x35']
    $count = if ($list) { [Convert]::ToInt32($list.Substring(8, 2), 16) } else { 0 }
    Add-Result 'Network list sent' ($count -gt 0) "$count networks found"
    Add-Result 'Network names shown on the panel' (Read-YesNo 'Does the panel show the network names correctly?')
    if ($count -gt 4) {
        $shown = Read-YesNo 'Go to the next page of networks. Does it show more networks?'
        Add-Result 'Next page of networks' ($shown -and $script:listStarts -contains '0004') "Panel sent: $($script:listStarts -join ', ')"
    }
    else { Write-Host '  4 or less networks were found, so the next page was not tested.' }
    Test-Unanswered

    Set-Step 'Wrong password'
    if (Wait-Password 'Select your network and enter a WRONG password of at least 8 characters.') {
        Write-Host "  Watching for $WrongSeconds seconds. Note what the panel shows, and leave it on that screen."
        $sent = $script:passwordTime
        Watch-Messages $WrongSeconds
        $connected = @($script:statuses | Where-Object { $_.time -gt $sent -and ($_.time - $sent).TotalSeconds -lt [Math]::Min(45, $WrongSeconds) -and $_.status -ne '21' })
        Add-Result 'Panel is not told it connected' ($connected.Count -eq 0) $(if ($connected) { "Status $($connected[0].status) after $([int]($connected[0].time - $sent).TotalSeconds) seconds" })
        if (-not $Original) {
            $wifi = Get-WifiAddress
            if ($hadWifi) { Add-Result 'Previous network is used again' ($wifi -ne '0.0.0.0') "Address $wifi" }
            else { Add-Result 'Still not connected' ($wifi -eq '0.0.0.0') "Address $wifi" }
        }
        [void](Read-Answer 'What does the panel show? [Enter]')
    }
    Test-Unanswered

    if ($hadWifi -or $Original) {
        Set-Step 'Disconnect'
        Write-Host 'Waiting up to 2 minutes for the previous network to show as connected...'
        if (-not $Original) { Watch-Messages 120 { $script:status -eq '00' } }
        $script:writes.Remove('027B')
        $restartsBefore = $script:restarts
        [void](Read-Answer 'Go back into Wi-Fi Connection and choose Disconnect From Wi-Fi, then press Enter. Press Enter now if there is no option to. [Enter]')
        # The ESP32 restarts after this.
        Watch-Messages 25 { $script:writes.ContainsKey('027B') -and $script:status -eq '21' -and ($Original -or $script:restarts -gt $restartsBefore) }
        # The panel can clear only the first character of the name, which is the second byte.
        $sent = $script:writes['026A'] -match '^..00' -and $script:writes.ContainsKey('027B')
        Add-Result 'Disconnect sent by the panel' $(if ($sent) { $true }) $(if (-not $sent) { 'Not seen' })
        if ($sent) {
            Add-Result 'Panel is told it is disconnected' ($script:status -eq '21') "Status $($script:status)"
            if (-not $Original) {
                $wifi = Get-WifiAddress
                Add-Result 'Module left the network' ($wifi -eq '0.0.0.0') "Address $wifi"
            }
        }
        Test-Unanswered
    }

    Set-Step 'Correct password'
    if (Wait-Password 'Select your network again and enter the CORRECT password.') {
        $sent = $script:passwordTime
        # The first status can be from just before the password.
        $isConnected = { @($script:statuses | Where-Object { $_.time -gt $sent -and '00', '01' -contains $_.status }).Count -gt 0 }
        Watch-Messages $JoinSeconds $isConnected
        $joined = & $isConnected
        Add-Result 'Panel is told it connected' $joined $(if ($joined) { "After about $([int]((Get-Date) - $sent).TotalSeconds) seconds, status $($script:status)" } else { "Not within $JoinSeconds seconds" })
        if (-not $Original) {
            $wifi = Get-WifiAddress
            Add-Result 'Module has a WiFi address' ($wifi -ne '0.0.0.0') "Address $wifi"
        }
        Watch-Messages 5
        Add-Result 'Connected on the panel' (Read-YesNo 'Does the panel show it is connected, with the correct network name?')
    }
    Test-Unanswered

    if (-not $Original) {
        Set-Step 'Module restart'
        Write-Host 'Restarting the module...'
        $restartsBefore = $script:restarts
        try { Invoke-WebRequest -Uri "$base/restart" -TimeoutSec 5 -UseBasicParsing | Out-Null } catch { }  # Can restart before it answers.
        Start-Sleep -Seconds 3
        Watch-Messages 30 { $script:restarts -gt $restartsBefore }
        Add-Result 'Module restarted' ($script:restarts -gt $restartsBefore)
        $end = (Get-Date).AddSeconds($JoinSeconds)
        do { Watch-Messages 3; $wifi = Get-WifiAddress } while ($wifi -eq '0.0.0.0' -and (Get-Date) -lt $end)
        Add-Result 'WiFi connects by itself' ($wifi -ne '0.0.0.0') "Address $wifi"
    }

    Set-Step 'Panel restart'
    Write-Host 'If "System modification detected" is shown, take a photo and do not accept it.' -ForegroundColor Yellow
    [void](Read-Answer 'Restart the control panel now, then press Enter. [Enter]')
    Write-Host "  Recording for $RestartSeconds seconds, wait for the panel to finish starting."
    Watch-Messages $RestartSeconds
    $asked = @($script:answered.Keys) + @($script:unanswered.Keys) -contains 'R 03E4 x6'
    $reply = $script:answered['R 03E4 x6']
    # The panel repeats it until it is answered, so not seeing it can mean it was answered before the capture was on again.
    Add-Result '6 register request answered' $(if ($asked) { [bool]$reply }) $(if ($reply) { "$($script:unanswered['R 03E4 x6'] + 0) not answered" } elseif ($asked) { 'Requested, but not answered' } else { 'Request not seen, likely answered while the module was starting' })
    Test-Unanswered
    Add-Result 'No "System modification detected"' (-not (Read-YesNo 'Did the panel show "System modification detected"?'))
    Add-Result 'Panel works normally' (Read-YesNo 'Is the panel back to its normal screen without errors?')
}
catch {
    $failed = $_.Exception.Message
    Write-Log 'error' $failed
}
finally {
    if ($script:started) {
        try { Read-Capture } catch { }
        try { Send-Command 'capture=off' } catch { Write-Warning 'Could not stop the capture.' }
        # Also when stopped during the monitor mode step.
        if (-not $Original) { try { Send-Command 'monitor=off' } catch { Write-Warning 'Could not turn monitor mode off, restart the module.' } }
    }
    Write-Log 'summary' ([ordered]@{ results = @($script:results); missed = $script:missed; restarts = $script:restarts; error = $failed })
    $script:writer.Dispose()
}

Write-Host ''
Write-Host '== Results'
$script:results | Format-Table step, check, result, detail -AutoSize -Wrap | Out-String | Write-Host
if ($script:missed) { Write-Host "Messages missed: $($script:missed). Unanswered requests can be wrong if this is high." }
if ($failed) { Write-Warning "Test did not complete: $failed" }
elseif ($Original) { Write-Host 'Recording finished.' }
else {
    $bad = @($script:results | Where-Object { $_.result -eq 'FAIL' }).Count
    $unclear = @($script:results | Where-Object { $_.result -eq 'UNCLEAR' }).Count
    Write-Host $(if ($bad -or $unclear) { "$bad of $($script:results.Count) checks failed, $unclear unclear." } else { "All $($script:results.Count) checks passed." }) -ForegroundColor $(if ($bad) { 'Red' } else { 'Green' })
}
if ($Original -and $script:started) { Write-Host "Monitor mode is still on. After disconnecting the original module, restart the ESP32: $base/restart" }
Write-Host "Log file: $LogFile"
if ($failed) { exit 1 }
