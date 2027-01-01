<#
Records all modbus messages while the original WiFi module is set up, with notes on what you were doing at the time.

1. Turns on monitor mode, so the ESP32 only listens and does not reply as the WiFi module.
2. Records every message to a log file. New and changed WiFi module (EB) messages are also shown on screen.
3. Type a note and press Enter just before each thing you do. Type done and press Enter to finish.

The ESP32 can restart when the panel does, and monitor mode is not saved. The script turns both monitor mode and the
capture back on when this happens, but the ESP32 replies as the WiFi module until then. This is noted in the log.

Monitor mode is left on at the end. Restart the ESP32 (/restart) once the original module is disconnected. This is safe on
all versions, monitor=off could send an old command to the panel before WiFi setup from the panel was added.

This only records the modbus side. It does not see traffic between a phone and the module, or the module and the internet.

THE LOG CAN CONTAIN YOUR WIFI PASSWORD, serial numbers and MAC addresses. Use a temporary WiFi network if you can.

Use -Find to be told when the network name or password is seen, in normal or reversed byte order, in any message.
The search words are not written to the log, only their position in the list. Any that are 4 characters or longer can
also match in part, in case they are split over several messages.

Example: .\Capture-WifiSetup.ps1 -Address 192.168.20.112 -Find 'network name', 'password'
#>
param(
    [string]$Address = 'esp32-aircon.local',
    [string]$Password,          # Only needed if a login password is set on the module.
    [string]$LogFile = (Join-Path $PSScriptRoot ("wifi-setup-{0:yyyyMMdd-HHmmss}.jsonl" -f (Get-Date))),
    [string[]]$Find = @(),   # Text to look for, such as the network name and password.
    [int]$Seconds = 0,       # Stop after this long, 0 = until you type done.
    [int]$PollMs = 250       # The ESP32 only keeps 64 messages, a few seconds of traffic.
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$base = "http://$Address"
if ($Password) {
    $login = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$Password")) }
    $PSDefaultParameterValues = @{ 'Invoke-RestMethod:Headers' = $login; 'Invoke-WebRequest:Headers' = $login }
}

$script:nextSeq = 0
$script:missed = 0
$script:frames = 0
$script:restarts = 0
$script:espReplies = 0
$script:monitorSet = [datetime]::MinValue
$script:connected = $true
$script:pending = $null      # Request to the WiFi module that has not been answered yet.
$script:blocks = [ordered]@{}
$script:typed = ''
$script:found = @{}

function Write-Log([string]$Type, $Data) {
    $entry = [ordered]@{ time = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss.fff'); type = $Type; data = $Data }
    $script:writer.WriteLine(($entry | ConvertTo-Json -Compress -Depth 6))
}

# Keeps a partly typed note on the last line.
function Show-Line([string]$Text, [string]$Color = 'Gray') {
    if ($script:typed) { Write-Host '' }
    Write-Host ('{0:HH:mm:ss}  {1}' -f (Get-Date), $Text) -ForegroundColor $Color
    if ($script:typed) { Write-Host "> $($script:typed)" -NoNewline }
}

function Get-Module-Json([string]$Path) { Invoke-RestMethod -Uri "$base$Path" -TimeoutSec 5 -UseBasicParsing }

function Send-Command([string]$Command) {
    Invoke-RestMethod -Uri "$base/command" -Method Post -Body $Command -ContentType 'text/plain' -TimeoutSec 5 -UseBasicParsing | Out-Null
}

function Start-Monitor {
    Send-Command 'monitor=on'   # First, so the ESP32 stops replying as soon as possible.
    $script:monitorSet = Get-Date
}

# Readable text in a block. Names are sent with each pair of bytes reversed, models are not, so both are shown.
function Get-BlockText([string]$Hex) {
    $plain = ''; $swapped = ''
    for ($i = 0; $i + 4 -le $Hex.Length; $i += 4) {
        $pair = foreach ($offset in 0, 2) {
            $byte = [Convert]::ToInt32($Hex.Substring($i + $offset, 2), 16)
            if ($byte -ge 32 -and $byte -le 126) { [string][char]$byte } else { '.' }
        }
        $plain += $pair[0] + $pair[1]
        $swapped += $pair[1] + $pair[0]
    }
    if ($swapped -match '[A-Za-z0-9 _\-]{4,}') { return "  text: `"$swapped`"  not reversed: `"$plain`"" }
    return ''
}

# Looks for the -Find text in a whole message. Reversed pairs can start on an odd or even byte.
function Find-Text($Frame) {
    $hex = [string]$Frame.hex
    $bytes = for ($i = 0; $i + 2 -le $hex.Length; $i += 2) { [Convert]::ToByte($hex.Substring($i, 2), 16) }
    $latin = [System.Text.Encoding]::GetEncoding(28591)   # One character for every byte.
    $versions = [ordered]@{ 'normal order' = $latin.GetString([byte[]]$bytes) }
    foreach ($start in 0, 1) {
        $copy = [byte[]]$bytes
        for ($i = $start; $i + 1 -lt $copy.Length; $i += 2) { $copy[$i], $copy[$i + 1] = $copy[$i + 1], $copy[$i] }
        $versions["reversed pairs $start"] = $latin.GetString($copy)
    }
    for ($n = 0; $n -lt $Find.Count; $n++) {
        $word = $Find[$n]
        if (-not $word) { continue }
        foreach ($order in $versions.Keys) {
            $match = ''
            if ($versions[$order].Contains($word)) { $match = 'full' }
            else {
                for ($i = 0; $i + 4 -le $word.Length; $i++) {
                    if ($versions[$order].Contains($word.Substring($i, 4))) { $match = 'part'; break }
                }
            }
            if (-not $match) { continue }
            # Once for each kind of message.
            $key = "$n $match $order $($hex.Substring(0, [Math]::Min(12, $hex.Length)))"
            if (-not $script:found.ContainsKey($key)) {
                $script:found[$key] = $true
                Show-Line "FOUND    -Find item $($n + 1), $match match, $($order): $hex" 'Red'
                Write-Log 'found' ([ordered]@{ item = $n + 1; match = $match; order = $order; seq = $Frame.seq })
            }
            break
        }
    }
}

function Get-Block([string]$Kind, [int]$First, [int]$Count) {
    $key = '{0} {1:X4} x{2}' -f $Kind, $First, $Count
    if (-not $script:blocks.Contains($key)) {
        $script:blocks[$key] = [pscustomobject][ordered]@{ block = $key; requests = 0; unanswered = 0; changes = 0; value = $null; reported = $false }
    }
    return $script:blocks[$key]
}

function Save-Value($Block, [int]$First, [string]$Data) {
    $before = $Block.value
    if ($before -eq $Data) { return }
    $Block.value = $Data
    if ($null -eq $before) {
        Show-Line "NEW      $($Block.block)  $Data$(Get-BlockText $Data)" 'Cyan'
        return
    }
    $Block.changes++
    $changed = for ($i = 0; $i -lt $Data.Length; $i += 4) {
        if ($before.Substring($i, 4) -ne $Data.Substring($i, 4)) {
            '{0:X4}: {1}>{2}' -f ($First + $i / 4), $before.Substring($i, 4), $Data.Substring($i, 4)
        }
    }
    Show-Line "CHANGED  $($Block.block)  $($changed -join '  ')$(Get-BlockText $Data)"
}

function Clear-Pending {
    if (-not $script:pending) { return }
    $block = $script:pending.block
    $block.unanswered++
    if (-not $block.reported) {
        $block.reported = $true
        Show-Line "NO REPLY $($block.block)" 'DarkYellow'
    }
    $script:pending = $null
}

# Requests and replies are told apart by length instead of port, so the original module can be wired to either side.
# Read requests are always 8 bytes and their replies an odd length. Writes are the opposite way around.
function Read-Frame($Frame) {
    $hex = [string]$Frame.hex
    if ($hex.Length -lt 10) { return }
    $unit = $hex.Substring(0, 2)
    $function = $hex.Substring(2, 2)

    if ($Frame.s -eq 0) {
        if ($unit -eq 'EB') {
            $script:espReplies++
            # Allow time for messages recorded before monitor mode was turned on.
            if (((Get-Date) - $script:monitorSet).TotalSeconds -gt 5) {
                Show-Line 'The ESP32 is replying as the WiFi module, turning monitor mode on again.' 'Yellow'
                Write-Log 'warning' 'ESP32 replied as the WiFi module, monitor mode was off'
                Start-Monitor
            }
        }
        return
    }
    if ($unit -ne 'EB') {
        Clear-Pending   # The panel has moved on.
        return
    }

    $isRead = $function -eq '03'
    $isWrite = $function -eq '10'
    if (($isRead -and $hex.Length -eq 16) -or ($isWrite -and $hex.Length -gt 18)) {
        Clear-Pending
        $first = [Convert]::ToInt32($hex.Substring(4, 4), 16)
        $count = [Convert]::ToInt32($hex.Substring(8, 4), 16)
        $block = Get-Block $(if ($isRead) { 'READ ' } else { 'WRITE' }) $first $count
        $block.requests++
        $script:pending = @{ block = $block; function = $function; first = $first; count = $count }
        if ($isWrite -and $hex.Length -eq 18 + $count * 4) { Save-Value $block $first $hex.Substring(14, $count * 4) }
    }
    elseif ($script:pending -and $script:pending.function -eq $function) {
        if ($isRead -and $hex.Length -eq 10 + $script:pending.count * 4) {
            Save-Value $script:pending.block $script:pending.first $hex.Substring(6, $script:pending.count * 4)
        }
        elseif ($isRead) { Show-Line "OTHER    $hex" 'Magenta' }
        $script:pending = $null
    }
    else {
        # Error replies, other functions, or a reply where the request was missed.
        Show-Line "OTHER    $hex" 'Magenta'
        $script:pending = $null
    }
}

function Read-Capture {
    $capture = Get-Module-Json "/capture?since=$($script:nextSeq)"
    if (-not $capture.enabled) {
        # The ESP32 restarted, or the capture was stopped from the web page.
        Start-Monitor
        Send-Command 'capture=on'
        $script:nextSeq = 0; $script:pending = $null; $script:restarts++
        Show-Line 'The capture had stopped, likely an ESP32 restart. Monitor mode and capture are on again.' 'Yellow'
        Write-Log 'warning' 'Capture was off, likely an ESP32 restart. Monitor mode and capture turned on again'
        return
    }
    if ($capture.total -lt $script:nextSeq) {
        # Restarted from the web page.
        $script:nextSeq = 0; $script:pending = $null
        Write-Log 'warning' 'Capture was restarted'
        $capture = Get-Module-Json '/capture'
    }
    foreach ($frame in $capture.frames) {
        if ($frame.seq -lt $script:nextSeq) { continue }
        if ($frame.seq -gt $script:nextSeq) {
            $gap = $frame.seq - $script:nextSeq
            $script:missed += $gap
            $script:pending = $null
            Write-Log 'warning' "Missed $gap messages"
        }
        $script:nextSeq = $frame.seq + 1
        $script:frames++
        # Saved before it is processed, so everything is kept even if it is not understood.
        Write-Log 'frame' ([ordered]@{ seq = $frame.seq; t = $frame.t; s = $frame.s; hex = $frame.hex })
        if ($Find.Count) { Find-Text $frame }
        Read-Frame $frame
    }
}

# Returns a finished line, or nothing. Does not wait, so recording continues while typing.
function Read-Note {
    if ([Console]::IsInputRedirected) { return }
    while ([Console]::KeyAvailable) {
        $key = [Console]::ReadKey($true)
        if ($key.Key -eq 'Enter') {
            $line = $script:typed.Trim()
            if ($script:typed) { Write-Host '' }
            $script:typed = ''
            if ($line) { return $line }
        }
        elseif ($key.Key -eq 'Backspace') {
            if ($script:typed) {
                $script:typed = $script:typed.Substring(0, $script:typed.Length - 1)
                Write-Host "`b `b" -NoNewline
            }
        }
        elseif (-not [char]::IsControl($key.KeyChar)) {
            if (-not $script:typed) { Write-Host '> ' -NoNewline }
            $script:typed += $key.KeyChar
            Write-Host $key.KeyChar -NoNewline
        }
    }
}

# --- Start ---
try { $errorsBefore = Get-Module-Json '/errors' }
catch { Write-Error "Could not connect to $base. $($_.Exception.Message)" }

$LogFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogFile)
$script:writer = New-Object System.IO.StreamWriter($LogFile, $false, (New-Object System.Text.UTF8Encoding($false)))
$script:writer.AutoFlush = $true   # Keep everything recorded so far if the script is closed.

try {
    Write-Log 'errors' $errorsBefore
    Start-Monitor
    Send-Command 'capture=on'
    Write-Log 'note' 'Capture started, monitor mode on'

    Write-Host ''
    Write-Host 'Recording. Monitor mode is on, do not control the system from Home Assistant or the ESP32 page until finished.' -ForegroundColor Green
    Write-Host 'The log can contain your WiFi password. Check it before sharing.' -ForegroundColor Yellow
    Write-Host ''
    Write-Host 'Type a note and press Enter just BEFORE each action. Type done and press Enter to finish. Suggested notes:'
    Write-Host '  idle                      leave everything alone for a minute, to record the normal traffic'
    Write-Host '  module connected          then wait for the panel to find it'
    Write-Host '  open wifi screen / start setup / pairing button pressed'
    Write-Host '  network list shown / network selected / password entered'
    Write-Host '  connected                 then leave it for 2 minutes'
    Write-Host '  panel restarted           the restart is worth recording too, wait 3 minutes'
    Write-Host ''

    $began = Get-Date
    $lastOk = Get-Date
    while ($true) {
        try {
            Read-Capture
            $lastOk = Get-Date
            if (-not $script:connected) {
                $script:connected = $true
                Show-Line 'Connected to the ESP32 again.' 'Green'
                Write-Log 'note' 'Connection restored'
            }
        }
        catch {
            # Single failures are common on WiFi. Keep trying for as long as it takes, it may be restarting.
            if ($script:connected -and ((Get-Date) - $lastOk).TotalSeconds -gt 3) {
                $script:connected = $false
                Show-Line "No answer from the ESP32, still trying. $($_.Exception.Message)" 'Yellow'
                Write-Log 'warning' "Connection lost: $($_.Exception.Message)"
            }
        }

        $note = Read-Note
        if ($note -eq 'done') { break }
        if ($note) {
            Write-Log 'note' $note
            Show-Line "NOTE     $note" 'Green'
        }
        if ($Seconds -and ((Get-Date) - $began).TotalSeconds -ge $Seconds) { break }
        Start-Sleep -Milliseconds $PollMs
    }
}
finally {
    # Also runs on Ctrl+C.
    try { Read-Capture } catch { }
    try { Send-Command 'capture=off' } catch { Write-Warning 'Could not stop the capture.' }
    try { Write-Log 'errors' (Get-Module-Json '/errors') } catch { }
    $summary = @($script:blocks.Values | Sort-Object block | Select-Object block, requests, unanswered, changes, value)
    Write-Log 'summary' ([ordered]@{
        frames = $script:frames; missed = $script:missed; restarts = $script:restarts; esp_replies = $script:espReplies; blocks = $summary
    })
    $script:writer.Dispose()
}

Write-Host ''
Write-Host '== WiFi module messages seen'
$summary | Format-Table block, requests, unanswered, changes -AutoSize | Out-String | Write-Host
Write-Host "Messages: $($script:frames)   Missed: $($script:missed)   ESP32 restarts: $($script:restarts)   Replies sent by the ESP32: $($script:espReplies)"
if ($Find.Count) {
    for ($n = 0; $n -lt $Find.Count; $n++) {
        $seen = @($script:found.Keys | Where-Object { $_ -like "$n *" })
        $result = if ($seen -like "$n full *") { 'found' } elseif ($seen) { 'part found' } else { 'not found' }
        Write-Host "-Find item $($n + 1): $result"
    }
}
if (-not ($summary | Where-Object { $_.requests -gt $_.unanswered })) {
    Write-Warning 'The original module did not answer any messages. Check it is connected.'
}
Write-Host 'Monitor mode is still on. After disconnecting the original module restart the ESP32 to go back to normal:'
Write-Host "  $base/restart"
Write-Host "Log file: $LogFile"
