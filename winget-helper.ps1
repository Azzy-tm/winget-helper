#Requires -Version 5.1
<#
.SYNOPSIS
    Interactive winget helper: update management + pin list.
.DESCRIPTION
    1. Check for updates       4. View pin list
    2. Update all              5. Add a program to the pin list
    3. Update one program      6. Remove a program from the pin list
    Pin commands require winget 1.9 or newer.
.NOTES
    Run with: powershell -ExecutionPolicy Bypass -Scope Process -File .\winget-helper.ps1
    (or: Set-ExecutionPolicy -Scope Process Bypass; .\winget-helper.ps1)
#>

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$script:PinSupported = $null
$script:KeepScreen = $false   # set by update actions so their output stays visible
$script:SessionLog = [System.Collections.Generic.List[string]]::new()
$IdPattern = '^[A-Za-z0-9][A-Za-z0-9._+-]*$'   # no leading '-', no spaces/shell chars

# ---------------------------------------------------------------------
# EXCEPTION LIST - apps that update themselves, so winget skips them.
#
# NOTES FOR ANYONE EDITING THIS SCRIPT
#  - Menu options 9 and 10 REWRITE this script file to save the list.
#    Everything between the BEGIN EXCEPTIONS / END EXCEPTIONS marker lines
#    is replaced automatically, so do not put other code or comments there.
#  - Do not delete or rename the two marker lines. If they are missing,
#    changes are kept for the current session only (a warning is shown).
#  - You can still edit the entries by hand. Keep the format:
#        'Publisher.App' = 'note shown to the user'
#    Use '' (two single quotes) for an apostrophe inside a note.
#  - Saving needs write access to this file. In a read-only or protected
#    folder, saving fails and a message is shown.
#  - Run with -File (see .NOTES). The script uses $PSCommandPath to find
#    itself, which is empty when pasted into a console or dot-sourced; then
#    changes last only for that session.
#  - The file is saved as UTF-8 with BOM (needed for Windows PowerShell 5.1)
#    and keeps its existing line endings (CRLF or LF).
#  - If the file is synced (OneDrive, Git, etc.) or open in an editor,
#    reload it after using options 9 or 10 so you don't overwrite the change.
# ---------------------------------------------------------------------
# BEGIN EXCEPTIONS
$SelfUpdating = [ordered]@{
    'EpicGames.EpicGamesLauncher' = 'updates automatically when the launcher is started'
    'Microsoft.Edge' = 'updates automatically, or manually via Settings > About Microsoft Edge (edge://settings/help)'
}
# END EXCEPTIONS

# ---------- helpers ----------------------------------------------------

# Keeps the window open so error messages can be read.
function Wait-BeforeClose {
    param([string]$Message = 'Press Enter to close this window')
    Read-Host $Message | Out-Null
}

function Test-WingetAvailable {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Host 'winget was not found. Install "App Installer" from the Microsoft Store first.' -ForegroundColor Red
        return $false
    }
    return $true
}

function Test-PinSupport {
    if ($null -ne $script:PinSupported) { return $script:PinSupported }
    $ok = $false
    try {
        $text = ([string](& winget --version)).Trim().TrimStart('v')
        if ($text -match '^(\d+)\.(\d+)') {
            $v = [version]::new([int]$Matches[1], [int]$Matches[2])
            $ok = $v -ge [version]'1.9'
        } else {
            Write-Host 'Could not detect the winget version, so pin support is unknown.' -ForegroundColor Yellow
        }
    } catch {
        Write-Host 'Could not run winget --version.' -ForegroundColor Yellow
    }
    if (-not $ok) {
        Write-Host 'Pin commands need winget 1.9 or newer. Update App Installer from the Microsoft Store.' -ForegroundColor Yellow
    }
    $script:PinSupported = $ok
    return $ok
}

function Test-PackageId {
    param([string]$Id)
    return (-not [string]::IsNullOrWhiteSpace($Id)) -and ($Id -match $IdPattern)
}

# Reads the "Id" column of winget's table output using the header position.
# Language-independent: finds the table via the '-----' separator line.
function Get-PackageIds {
    param([object[]]$Lines)
    $script:ParseFailed = $false
    $sawTable = $false
    $found = [System.Collections.Generic.List[string]]::new()
    $start = -1; $end = -1; $inTable = $false
    $prev = ''

    foreach ($line in $Lines) {
        # drop spinner/progress text that precedes a carriage return
        $text = (([string]$line) -split "`r")[-1].TrimEnd()
        if (-not $inTable) {
            if ($text -match '^-{5,}\s*$') { $sawTable = $true }
            if ($text -match '^-{5,}\s*$' -and $prev -match '\S\s+\S') {
                $cols = [regex]::Matches($prev, '\S+')
                if ($cols.Count -ge 2) {
                    $start = $cols[1].Index
                    $end = if ($cols.Count -ge 3) { $cols[2].Index } else { -1 }
                    $inTable = $true
                }
            }
            $prev = $text
            continue
        }
        if ([string]::IsNullOrWhiteSpace($text)) { break }          # end of first table
        if ($text.Length -le $start) { continue }
        if ($start -gt 0 -and -not [char]::IsWhiteSpace($text[$start - 1])) { continue }   # footer line, not a table row
        $len = if ($end -gt $start -and $text.Length -ge $end) { $end - $start } else { $text.Length - $start }
        $id = $text.Substring($start, $len).Trim()
        if ((Test-PackageId $id) -and -not $found.Contains($id)) { $found.Add($id) }
    }
    # A table was shown but no IDs could be read: output format not understood
    $script:ParseFailed = ($sawTable -and $found.Count -eq 0)
    return ,$found.ToArray()
}

function Select-Package {
    param([string[]]$Ids)
    if ($Ids.Count -eq 0) { return $null }
    if ($Ids.Count -eq 1) {
        $pick = Read-Host ("Only one result: {0}. Use it? [Y/n]" -f $Ids[0])
        if ($pick -match '^[nN]') { return $null }
        return $Ids[0]
    }
    Write-Host 'Results:' -ForegroundColor Cyan
    for ($i = 0; $i -lt $Ids.Count; $i++) {
        Write-Host ('  [{0}] {1}' -f ($i + 1), $Ids[$i])
    }
    while ($true) {
        $answer = Read-Host 'Pick a number (or press Enter to go back)'
        if ([string]::IsNullOrWhiteSpace($answer)) { return $null }
        $n = 0
        if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $Ids.Count) {
            return $Ids[$n - 1]
        }
        Write-Host 'Invalid choice.' -ForegroundColor Yellow
    }
}

function Resolve-PackageSelection {
    param([string]$Query)
    if ([string]::IsNullOrWhiteSpace($Query)) { return $null }
    $Query = $Query.Trim()

    # Looks like a full ID (Publisher.Package)
    if ($Query -match '^[A-Za-z0-9][A-Za-z0-9._+-]*\.[A-Za-z0-9._+-]+$') {
        return Select-Package @($Query)
    }

    Write-Host ("Searching for '{0}'..." -f $Query) -ForegroundColor Cyan
    $output = & winget search --query $Query --accept-source-agreements
    $output | ForEach-Object { Write-Host ([string]$_) }
    $ids = Get-PackageIds $output
    if ($ids.Count -eq 0) {
        Write-Host 'No results found.' -ForegroundColor Yellow
        return Read-ManualId 'Type the exact package ID (or press Enter to go back)'
    }
    return Select-Package $ids
}

function Read-ManualId {
    param([string]$Prompt)
    $manual = (Read-Host $Prompt).Trim()
    if ([string]::IsNullOrWhiteSpace($manual)) { return $null }
    if (-not (Test-PackageId $manual)) {
        Write-Host 'That does not look like a valid package ID.' -ForegroundColor Yellow
        return $null
    }
    return $manual
}

# ---------- menu actions ----------------------------------------------

function Show-Header {
    if (-not $script:KeepScreen) { Clear-Host }   # keep update output on screen
    $script:KeepScreen = $false
    Write-Host '=== winget helper ===' -ForegroundColor Cyan
    Write-Host ' 1. Check for updates'
    Write-Host ' 2. Update all'
    Write-Host ' 3. Update a specific program'
    Write-Host ' 4. View pin list'
    Write-Host ' 5. Add to pin list'
    Write-Host ' 6. Remove from pin list'
    Write-Host ' 7. View updates run this session'
    Write-Host ' 8. View exception list'
    Write-Host ' 9. Add to exception list'
    Write-Host '10. Remove from exception list'
    Write-Host ' 0. Exit'
}

function Read-MenuChoice {
    while ($true) {
        $choice = Read-Host 'Choose an option [0-10]'
        if ($choice.Trim() -eq 'test') { return 'test' }   # hidden test mode
        if ($choice -match '^(10|[0-9])$') { return [int]$choice }
        Write-Host 'Please enter a number between 0 and 10.' -ForegroundColor Yellow
    }
}

# Returns $true if the user chose to quit the script, otherwise $false.
function Invoke-UpdateCheck {
    Write-Host 'Checking for updates...' -ForegroundColor Cyan
    $output = & winget upgrade --accept-source-agreements
    $code = $LASTEXITCODE
    $output | ForEach-Object { Write-Host ([string]$_) }
    if ($code -ne 0) {
        Write-Host 'winget reported a problem during the check, see output above.' -ForegroundColor Yellow
        return $false
    }

    $ids = Get-PackageIds $output
    if ($script:ParseFailed) { Invoke-FallbackUpgrade; return $false }
    $ids = Get-UpdatableIds $ids   # drop exception-list apps (prints a notice)
    if ($ids.Count -eq 0) {
        Write-Host 'No updates found.' -ForegroundColor Green
        return $false
    }

    Write-Host 'Note: this accepts all package license agreements automatically.' -ForegroundColor Yellow
    if ((Read-Host 'Update all now? [Y/n]') -notmatch '^[nN]') {
        Start-UpdateAll -SkipConfirm -Ids $ids
        return $false
    }

    # Declined: ask about quitting (Enter = yes)
    if ((Read-Host 'Quit? [Y/n]') -match '^[nN]') { return $false }
    return $true
}

function Start-UpdateAll {
    param([switch]$SkipConfirm, [string[]]$Ids)
    if (-not $SkipConfirm) {
        Write-Host 'Note: this accepts all package license agreements automatically.' -ForegroundColor Yellow
        if ((Read-Host 'Update ALL upgradable packages? [Y/n]') -match '^[nN]') { return }
    }

    # Upgrade by ID (not --all) so exception-list apps are skipped
    if (-not $Ids) {
        $output = & winget upgrade --accept-source-agreements
        $output | ForEach-Object { Write-Host ([string]$_) }
        $parsed = Get-PackageIds $output
        if ($script:ParseFailed) { Invoke-FallbackUpgrade; return }
        $Ids = Get-UpdatableIds $parsed
        if ($Ids.Count -eq 0) {
            Write-Host 'No updates found.' -ForegroundColor Green
            return
        }
    }
    Invoke-UpgradeFromIds $Ids | Out-Null
}

function Update-SpecificProgram {
    $selected = Resolve-PackageSelection (Read-Host 'Enter a name to search, or a full package ID')
    if (-not $selected) { return }
    if ($SelfUpdating.Contains($selected)) {
        Write-Host ('{0} is on the exception list: {1}.' -f $selected, $SelfUpdating[$selected]) -ForegroundColor DarkYellow
        return
    }
    if ((Read-Host "Upgrade '$selected' now? [y/N]") -notmatch '^[yY]') { return }

    $script:KeepScreen = $true
    Reset-DebugLog
    Write-Host 'Looking up download size...' -ForegroundColor DarkGray
    $size = Get-PackageDownloadSize $selected
    Start-ProgressBar -Total 1
    try {
        $code = Invoke-WingetWithBar -WingetArgs @('upgrade', '--id', $selected, '--exact', '--accept-source-agreements', '--accept-package-agreements') -Name $selected -Index 1 -ExpectedSize $size
    } finally {
        Stop-ProgressBar
    }
    Add-SessionLog $selected $code
    if ($code -eq -1978335189) { Invoke-InstallFallback @($selected) }
    elseif ($code -eq 0) { Write-Host "Upgrade of $selected finished." -ForegroundColor Green }
    else { Write-Host "winget reported an error for $selected." -ForegroundColor Yellow }
}

function Show-PinList {
    if (-not (Test-PinSupport)) { return }
    & winget pin list
    if ($LASTEXITCODE -ne 0) { Write-Host 'Could not read the pin list.' -ForegroundColor Yellow }
}

function Add-Pin {
    if (-not (Test-PinSupport)) { return }
    $selected = Resolve-PackageSelection (Read-Host 'Enter a name to search, or a full package ID')
    if (-not $selected) { return }

    & winget pin add --id $selected --exact
    if ($LASTEXITCODE -eq 0) { Write-Host "Pinned $selected." -ForegroundColor Green }
    else { Write-Host "Could not pin $selected. Check 'winget pin add --help'." -ForegroundColor Yellow }
}

function Remove-Pin {
    if (-not (Test-PinSupport)) { return }
    Write-Host 'Current pin list:' -ForegroundColor Cyan
    $output = & winget pin list
    $output | ForEach-Object { Write-Host ([string]$_) }
    $ids = Get-PackageIds $output

    $selected = $null
    if ($ids.Count -gt 0) { $selected = Select-Package $ids }
    if (-not $selected) { $selected = Read-ManualId 'Type the package ID to unpin (or press Enter to go back)' }
    if (-not $selected) { return }

    & winget pin remove --id $selected --exact
    if ($LASTEXITCODE -eq 0) { Write-Host "Unpinned $selected." -ForegroundColor Green }
    else { Write-Host "Could not unpin $selected. Check 'winget pin remove --help'." -ForegroundColor Yellow }
}

# ---------- exception list and session log ----------------------------

# Splits IDs into updatable ones and exceptions; prints a notice for exceptions.
function Get-UpdatableIds {
    param([string[]]$Ids)
    $skipped = @($Ids | Where-Object { $SelfUpdating.Contains($_) })
    $todo    = @($Ids | Where-Object { -not $SelfUpdating.Contains($_) })
    if ($skipped.Count -gt 0) {
        Write-Host ''
        Write-Host 'Skipped (exception list) - updated outside winget:' -ForegroundColor DarkYellow
        foreach ($s in $skipped) {
            Write-Host ('  - {0}: {1}' -f $s, $SelfUpdating[$s]) -ForegroundColor DarkYellow
        }
        Write-Host ''
    }
    return ,$todo
}

function Add-SessionLog {
    param([string]$Id, [int]$Code)
    $status = if ($Code -eq 0) { 'OK' } elseif ($Code -eq -1978335189) { 'SKIPPED (upgrade not applicable)' } else { 'FAILED (exit code {0})' -f $Code }
    $script:SessionLog.Add(('{0}  {1}  {2}' -f (Get-Date -Format 'HH:mm:ss'), $Id, $status))
}

function Show-SessionLog {
    if ($script:SessionLog.Count -eq 0) {
        Write-Host 'No updates have been run in this session yet.' -ForegroundColor Yellow
        return
    }
    Write-Host 'Updates run this session:' -ForegroundColor Cyan
    foreach ($entry in $script:SessionLog) {
        $color = if ($entry -match '  OK$') { 'Green' } else { 'Yellow' }
        Write-Host ('  ' + $entry) -ForegroundColor $color
    }
}

# ---------- progress bar (bottom of the window) ------------------------

$script:BarActive = $false
$script:TestMode = $false   # hidden test mode: type 'test' at the menu
$script:BarState = @{ Index = 1; Total = 1; Name = ''; Frac = 0.0; Speed = 0.0; WriteSpeed = 0.0; Stage = ''; Weights = [double[]]@(1.0) }
$script:RunSw = $null
$script:DataDir = Join-Path $env:LOCALAPPDATA 'winget-helper'
$script:DebugLogPath = Join-Path $script:DataDir 'debug.log'
$script:HistoryPath = Join-Path $script:DataDir 'install-times.txt'
$script:TestSizes = @{ 'Test.Small' = 5MB; 'Test.Large' = 20MB }
$SizeRegex = '(\d+(?:[.,]\d+)?)\s*(B|KB|MB|GB)\s*/\s*(\d+(?:[.,]\d+)?)\s*(B|KB|MB|GB)'

$UrlRegex = '(?i)https?://[^\s\]\)\[]+?\.(?:exe|msi|msix|msixbundle|appx|appxbundle|zip|7z|msp)(?:\?[^\s\]\)]*)?(?=$|[\s\]\)])'

# Asks the download server how big the installer is (HEAD, then a 1-byte range request). 0 if unknown.
function Get-RemoteSize {
    param([string]$Url)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    foreach ($mode in 'HEAD', 'RANGE') {
        try {
            $req = [System.Net.HttpWebRequest]::Create($Url)
            $req.Timeout = 4000
            $req.AllowAutoRedirect = $true
            $req.UserAgent = 'winget-helper'
            if ($mode -eq 'HEAD') { $req.Method = 'HEAD' } else { $req.Method = 'GET'; $req.AddRange(0, 0) }
            $resp = $req.GetResponse()
            try {
                $len = [double]$resp.ContentLength
                $cr = $resp.Headers['Content-Range']
                if ($cr -and $cr -match '/(\d+)\s*$') { $len = [double]$Matches[1] }
            } finally { $resp.Close() }
            if ($len -gt 0) { return $len }
        } catch { }
    }
    return 0.0
}

function ConvertTo-Bytes {
    param([string]$Number, [string]$Unit)
    $n = [double]::Parse(($Number -replace ',', '.'), [System.Globalization.CultureInfo]::InvariantCulture)
    switch ($Unit) {
        'KB' { return $n * 1KB }
        'MB' { return $n * 1MB }
        'GB' { return $n * 1GB }
        default { return $n }
    }
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N1} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    return ('{0:N0} KB' -f ($Bytes / 1KB))
}

# ---------- debug log, install-time history, size lookup ---------------
# The log (%LOCALAPPDATA%\winget-helper\debug.log) is rewritten on every update run.

function Reset-DebugLog {
    try {
        if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null }
        Set-Content -LiteralPath $script:DebugLogPath -Value ('winget-helper debug log, started {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
    } catch { }
}

function Write-DebugLog {
    param([string]$Message)
    try {
        Add-Content -LiteralPath $script:DebugLogPath -Value ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss.f'), $Message) -Encoding UTF8
    } catch { }
}

# Remembered install durations (seconds) per package, used to pace the bar while an installer runs.
function Get-InstallHistory {
    $h = @{}
    try {
        if (Test-Path -LiteralPath $script:HistoryPath) {
            foreach ($line in @(Get-Content -LiteralPath $script:HistoryPath)) {
                $parts = ([string]$line) -split '\|'
                if ($parts.Count -eq 2) {
                    $h[$parts[0]] = [double]::Parse($parts[1], [System.Globalization.CultureInfo]::InvariantCulture)
                }
            }
        }
    } catch { }
    return $h
}

function Save-InstallTime {
    param([string]$Id, [double]$Seconds)
    try {
        if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Force -Path $script:DataDir | Out-Null }
        $h = Get-InstallHistory
        $new = if ($h.ContainsKey($Id)) { 0.5 * $h[$Id] + 0.5 * $Seconds } else { $Seconds }
        $h[$Id] = [math]::Max(1.0, $new)
        $out = foreach ($k in $h.Keys) { '{0}|{1}' -f $k, $h[$k].ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture) }
        Set-Content -LiteralPath $script:HistoryPath -Value $out -Encoding UTF8
    } catch { }
}

# Expected install time in seconds: remembered value, otherwise a guess from the installer size.
function Get-InstallEstimate {
    param([string]$Id, [double]$Size)
    if (-not $script:TestMode) {
        $h = Get-InstallHistory
        if ($h.ContainsKey($Id) -and $h[$Id] -ge 2.0) { return [double]$h[$Id] }
    }
    return [math]::Min(120.0, 8.0 + $Size / 10MB)
}

# Download size of a package's installer: finds the installer URL in 'winget show' and asks the server. 0 = unknown.
function Get-PackageDownloadSize {
    param([string]$Id)
    if ($script:TestMode) {
        if ($script:TestSizes.ContainsKey($Id)) { return [double]$script:TestSizes[$Id] }
        return 0.0
    }
    try {
        $out = (& cmd.exe /c "winget show --id $Id --exact --accept-source-agreements 2>&1") -join "`n"
        $m = [regex]::Match($out, $UrlRegex)
        if (-not $m.Success) {
            Write-DebugLog ('size lookup {0}: no installer URL found in winget show' -f $Id)
            return 0.0
        }
        $size = Get-RemoteSize $m.Value
        Write-DebugLog ('size lookup {0}: {1} -> {2} bytes' -f $Id, $m.Value, $size)
        return [double]$size
    } catch {
        Write-DebugLog ('size lookup {0} failed: {1}' -f $Id, $_.Exception.Message)
    }
    return 0.0
}

# Share of the overall bar per package: its download size plus a fixed part for installing.
function Get-PackageWeights {
    param([double[]]$Sizes)
    $known = @($Sizes | Where-Object { $_ -gt 0 })
    $avg = if ($known.Count -gt 0) { ($known | Measure-Object -Average).Average } else { 50MB }
    $w = New-Object 'double[]' $Sizes.Count
    for ($i = 0; $i -lt $Sizes.Count; $i++) {
        $base = if ($Sizes[$i] -gt 0) { $Sizes[$i] } else { $avg }
        $w[$i] = $base + 10MB
    }
    return ,$w
}

# Draws the bar on the last visible row of the window and puts the cursor back.
function Update-ProgressBar {
    if (-not $script:BarActive) { return }
    try {
        $w = [Console]::WindowWidth - 1
        $bottom = [Console]::WindowTop + [Console]::WindowHeight - 1
        $s = $script:BarState
        $weights = $s.Weights
        $sumW = 0.0; $doneW = 0.0
        for ($k = 0; $k -lt $weights.Count; $k++) {
            $sumW += $weights[$k]
            if ($k -lt ($s.Index - 1)) { $doneW += $weights[$k] }
        }
        $curW = if (($s.Index - 1) -lt $weights.Count) { $weights[$s.Index - 1] } else { 0.0 }
        $overall = if ($sumW -gt 0) { ($doneW + $s.Frac * $curW) / $sumW } else { 0.0 }
        $overall = [math]::Max(0.0, [math]::Min(1.0, $overall))
        $barWidth = 20
        $filled = [int][math]::Floor($overall * $barWidth)
        $bar = ([string][char]0x2588) * $filled + ([string][char]0x2591) * ($barWidth - $filled)
        $speed = if ($s.Speed -gt 0) { (Format-Size $s.Speed) + '/s' } else { '--' }
        $wspeed = if ($s.WriteSpeed -gt 0) { (Format-Size $s.WriteSpeed) + '/s' } else { '--' }
        $spin = '|', '/', '-', '\'
        $sp = $spin[[math]::Abs([int][math]::Floor([Environment]::TickCount / 150)) % 4]
        $el = if ($script:RunSw) { $script:RunSw.Elapsed } else { [TimeSpan]::Zero }
        $elText = '{0}:{1:00}' -f [int][math]::Floor($el.TotalMinutes), $el.Seconds
        $line = '{0} {1,3}% {2} {3}/{4} {5}  Speed {6}  Disk write {7}  {8}  {9}' -f $bar, [int][math]::Floor($overall * 100), $sp, $s.Index, $s.Total, $s.Stage, $speed, $wspeed, $elText, $s.Name
        if ($line.Length -gt $w) { $line = $line.Substring(0, $w) } else { $line = $line.PadRight($w) }
        $x = [Console]::CursorLeft; $y = [Console]::CursorTop
        $old = [Console]::ForegroundColor
        [Console]::SetCursorPosition(0, $bottom)
        [Console]::ForegroundColor = [ConsoleColor]::Cyan
        [Console]::Write($line)
        [Console]::ForegroundColor = $old
        [Console]::SetCursorPosition($x, $y)
    } catch { $script:BarActive = $false }
}

function Start-ProgressBar {
    param([int]$Total, [double[]]$Weights)
    $n = [math]::Max(1, $Total)
    if (-not $Weights -or $Weights.Count -ne $n) {
        $Weights = New-Object 'double[]' $n
        for ($i = 0; $i -lt $n; $i++) { $Weights[$i] = 1.0 }
    }
    $script:BarState = @{ Index = 1; Total = $n; Name = ''; Frac = 0.0; Speed = 0.0; WriteSpeed = 0.0; Stage = ''; Weights = $Weights }
    $script:RunSw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        if ([Console]::IsOutputRedirected) { return }
        [void][Console]::WindowHeight
        $script:BarActive = $true
    } catch { $script:BarActive = $false }
    Update-ProgressBar
}

function Stop-ProgressBar {
    if (-not $script:BarActive) { return }
    $script:BarActive = $false
    try {
        $bottom = [Console]::WindowTop + [Console]::WindowHeight - 1
        $x = [Console]::CursorLeft; $y = [Console]::CursorTop
        [Console]::SetCursorPosition(0, $bottom)
        [Console]::Write(' ' * ([Console]::WindowWidth - 1))
        [Console]::SetCursorPosition($x, $y)
    } catch { }
}

# Writes a line above the bar (the bar row is cleared first if the cursor is on it).
function Write-BarLine {
    param([string]$Text, [string]$Color = 'Gray')
    if ($script:BarActive) {
        try {
            $bottom = [Console]::WindowTop + [Console]::WindowHeight - 1
            if ([Console]::CursorTop -ge $bottom) {
                [Console]::SetCursorPosition(0, $bottom)
                [Console]::Write(' ' * ([Console]::WindowWidth - 1))
                [Console]::SetCursorPosition(0, $bottom)
            }
        } catch { $script:BarActive = $false }
    }
    Write-Host $Text -ForegroundColor $Color
    Update-ProgressBar
}

# Adds a sample (time, total bytes) and returns the average speed over the last few seconds.
# Returns -1 while there is not enough data yet. Short pauses or bursts no longer show as 0.
function Get-WindowSpeed {
    param([System.Collections.Generic.List[object]]$Samples, [double]$T, [double]$Bytes, [double]$Window = 4.0)
    $Samples.Add([pscustomobject]@{ T = $T; B = $Bytes })
    while ($Samples.Count -gt 2 -and ($T - $Samples[0].T) -gt $Window) { $Samples.RemoveAt(0) }
    $span = $T - $Samples[0].T
    if ($span -lt 1.0) { return -1.0 }
    return [math]::Max(0.0, ($Bytes - $Samples[0].B) / $span)
}

# Total bytes received on all network adapters so far (system-wide). Tracks a download closely (about +5% overhead).
function Get-NetReceivedBytes {
    try {
        $r = @(Get-CimInstance -Query 'SELECT BytesReceivedPersec FROM Win32_PerfRawData_Tcpip_NetworkInterface' -ErrorAction Stop)
        $sum = 0.0
        foreach ($x in $r) { $sum += [double]$x.BytesReceivedPersec }
        return $sum
    } catch { }
    return $null
}

# Total bytes written to all physical disks so far (system-wide). Locale-independent WMI class.
# Includes writes by other programs, so the bar labels it "Disk write".
function Get-DiskWriteBytes {
    try {
        $r = @(Get-CimInstance -Query "SELECT DiskWriteBytesPersec FROM Win32_PerfRawData_PerfDisk_PhysicalDisk WHERE Name='_Total'" -ErrorAction Stop)
        if ($r.Count -gt 0) { return [double]$r[0].DiskWriteBytesPersec }
    } catch { }
    return 0.0
}

# Runs winget, shows its text output above the bar, and returns the exit code.
# winget prints no progress when its output is captured, so progress is built from:
#  - download: network bytes received since winget printed its download link, against the server's file size
#  - install: elapsed time against the install time remembered from earlier runs (or a size-based guess)
function Invoke-WingetWithBar {
    param([string[]]$WingetArgs, [string]$Name, [int]$Index, [double]$ExpectedSize = 0.0)
    if ($script:TestMode -and $script:TestSizes.ContainsKey($Name)) { $ExpectedSize = [double]$script:TestSizes[$Name] }
    $script:BarState.Index = $Index
    $script:BarState.Name = $Name
    $script:BarState.Frac = 0.0
    $script:BarState.Speed = 0.0
    $script:BarState.WriteSpeed = 0.0
    $script:BarState.Stage = 'Starting'
    Update-ProgressBar

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'cmd.exe'
    $psi.Arguments = '/c winget ' + ($WingetArgs -join ' ') + ' 2>&1'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.CreateNoWindow = $true
    if ($script:TestMode) {
        # Test mode: run a fake "winget" instead of the real one
        $psi.FileName = 'powershell.exe'
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes((Get-TestScript $Name)))
        $psi.Arguments = '-NoProfile -NonInteractive -EncodedCommand ' + $encoded
    }

    $winGetTemp = Join-Path ([System.IO.Path]::GetTempPath()) 'WinGet'
    $getSize = {
        # Size from an open handle: the directory entry of a file that is still being written is often stale.
        # winget deletes its temp folder when it finishes, so enumeration can fail at any moment: return $null then.
        try {
            $total = 0.0
            if (Test-Path -LiteralPath $winGetTemp) {
                foreach ($f in @(Get-ChildItem -LiteralPath $winGetTemp -Recurse -File -Force -ErrorAction SilentlyContinue)) {
                    $len = [double]$f.Length
                    try {
                        $fs = [System.IO.File]::Open($f.FullName, 'Open', 'Read', 'ReadWrite,Delete')
                        try { $len = [double]$fs.Length } finally { $fs.Dispose() }
                    } catch { }
                    $total += $len
                }
            }
            $total
        } catch { $null }
    }
    # Download bytes: network counter for real runs (file sizes are not visible while winget writes the file);
    # test mode uses the fake package's temp file instead, which is readable.
    $getBytes = if ($script:TestMode) { $getSize } else { { Get-NetReceivedBytes } }
    $overhead = if ($script:TestMode) { 1.0 } else { 1.04 }
    $pollBytes = & $getBytes
    if ($null -eq $pollBytes) { $pollBytes = 0.0 }
    $pollT = 0.0
    $target = 0.0; $smoothT = 0.0
    $dlStartT = $null; $dlBase = 0.0; $dlTotal = $ExpectedSize; $dlCur = 0.0; $instStartT = $null
    $installEst = Get-InstallEstimate $Name $ExpectedSize
    $wPollT = 0.0; $drawT = 0.0; $logT = 0.0
    $dlSamples = [System.Collections.Generic.List[object]]::new()
    $wSamples = [System.Collections.Generic.List[object]]::new()

    $p = [System.Diagnostics.Process]::Start($psi)
    $sb = [System.Text.StringBuilder]::new()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    Write-DebugLog ('{0}: started, expected download {1} bytes, install estimate {2:N0}s' -f $Name, $ExpectedSize, $installEst)

    # Called often (every 200 ms at least); dot-sourced so it can update the variables above.
    $poll = {
        try {
            $t = $sw.Elapsed.TotalSeconds
            if (($t - $wPollT) -ge 1.0) {
                $v = Get-WindowSpeed $wSamples $t (Get-DiskWriteBytes)
                if ($v -ge 0) { $script:BarState.WriteSpeed = $v }
                $wPollT = $t
            }
            if (($t - $pollT) -ge 0.25) {
                $size = & $getBytes
                if ($null -ne $size) {
                    if ($size -lt $pollBytes) {
                        $dlSamples.Clear()
                        $script:BarState.Speed = 0.0
                    } else {
                        $v = Get-WindowSpeed $dlSamples $t $size 3.0
                        if ($v -ge 0) { $script:BarState.Speed = $v / $overhead }
                    }
                    $pollBytes = $size
                    if ($null -ne $dlStartT -and $null -ne $dlBase -and $null -eq $instStartT) {
                        $dlCur = [math]::Max($dlCur, ($size - $dlBase) / $overhead)
                    }
                }
                $pollT = $t
            }

            if ($null -eq $dlStartT) {
                $f = [math]::Min(0.03, 0.002 * $t)
                $stage = 'Preparing'
            } elseif ($null -eq $instStartT) {
                if ($dlTotal -gt 0 -and $null -ne $dlBase -and ($dlCur -gt 0 -or ($t - $dlStartT) -le 4.0)) {
                    $ratio = [math]::Min(1.0, $dlCur / $dlTotal)
                    $f = 0.02 + 0.68 * $ratio
                    $stage = 'Downloading {0}%' -f [int][math]::Floor($ratio * 100)
                    if ($ratio -ge 0.995 -and $script:BarState.Speed -lt 300KB) {
                        $instStartT = $t
                        Write-DebugLog ('{0}: download complete ({1} bytes seen), install phase starts' -f $Name, $dlCur)
                    }
                } else {
                    # size or folder growth unknown: slowly rising estimate that stays below the install phase
                    $f = 0.02 + 0.68 * (1.0 - [math]::Exp(-($t - $dlStartT) / 30.0))
                    $stage = 'Downloading'
                }
            } else {
                $x = ($t - $instStartT) / $installEst
                $g = if ($x -le 1.0) { 0.9 * $x } else { 0.9 + 0.1 * (1.0 - [math]::Exp(-($x - 1.0) * 2.0)) }
                $f = 0.70 + 0.27 * $g
                $stage = 'Installing'
            }
            # the shown value glides toward the target instead of jumping
            if ($f -gt $target) { $target = $f }
            $dtS = $t - $smoothT; $smoothT = $t
            $shown = $script:BarState.Frac
            $script:BarState.Frac = $shown + ($target - $shown) * (1.0 - [math]::Exp(-$dtS / 0.5))
            $script:BarState.Stage = $stage

            if (($t - $drawT) -ge 0.2) { Update-ProgressBar; $drawT = $t }
            if (($t - $logT) -ge 5.0) {
                Write-DebugLog ('{0}: t={1:N0}s stage={2} seen={3:N0} total={4:N0} frac={5:N2} speed={6:N0} write={7:N0}' -f $Name, $t, $stage, $dlCur, $dlTotal, $script:BarState.Frac, $script:BarState.Speed, $script:BarState.WriteSpeed)
                $logT = $t
            }
        } catch {
            Write-DebugLog ('{0}: poll error: {1} (line {2})' -f $Name, $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber)
        }
    }

    $buf = New-Object char[] 4096
    $reader = $p.StandardOutput
    try {
        $task = $reader.ReadAsync($buf, 0, $buf.Length)
        while ($true) {
            if (-not $task.Wait(200)) { . $poll; continue }   # no output right now: keep the bar live
            $count = $task.Result
            if ($count -le 0) { break }
            for ($k = 0; $k -lt $count; $k++) {
                $ch = $buf[$k]
                if ($ch -ne "`r" -and $ch -ne "`n") { [void]$sb.Append($ch); continue }
                $seg = $sb.ToString(); [void]$sb.Clear()
                if ([string]::IsNullOrWhiteSpace($seg)) { continue }

                # spinner and progress-bar lines are not shown (the bar at the bottom replaces them)
                if ($seg -match '^[\s\-\\|/]+$' -or $seg -match '[\u2588\u2591\u2592]' -or $seg -match $SizeRegex -or $seg -match '^\s*\d{1,3}\s*%\s*$') { continue }

                $tNow = $sw.Elapsed.TotalSeconds
                if ($null -eq $dlStartT) {
                    $um = [regex]::Match($seg, $UrlRegex)
                    if ($um.Success) {
                        $dlStartT = $tNow
                        $dlBase = & $getBytes
                        $dlCur = 0.0
                        if ($dlTotal -le 0) { $dlTotal = Get-RemoteSize $um.Value }
                        Write-DebugLog ('{0}: download link seen, total {1} bytes, byte counter base {2:N0}' -f $Name, $dlTotal, [double]$dlBase)
                    }
                }
                if ($null -eq $instStartT -and $seg -match '(?i)verified installer hash|starting package install') {
                    $instStartT = $tNow
                    if ($null -eq $dlStartT) { $dlStartT = $tNow }
                    Write-DebugLog ('{0}: install phase starts (winget line: {1})' -f $Name, $seg.Trim())
                }
                Write-BarLine $seg.TrimEnd()
            }
            . $poll
            $task = $reader.ReadAsync($buf, 0, $buf.Length)
        }
    } finally {
        $p.WaitForExit()
    }
    $code = $p.ExitCode
    Write-DebugLog ('{0}: finished with exit code {1} after {2:N0}s' -f $Name, $code, $sw.Elapsed.TotalSeconds)
    if ($code -eq 0 -and $null -ne $instStartT -and -not $script:TestMode) {
        Save-InstallTime $Name ($sw.Elapsed.TotalSeconds - $instStartT)
    }
    $script:BarState.Speed = 0.0
    $script:BarState.WriteSpeed = 0.0
    $script:BarState.Stage = 'Finishing'
    $endSw = [System.Diagnostics.Stopwatch]::StartNew()
    $lastE = 0.0
    while ($script:BarState.Frac -lt 0.995 -and $endSw.Elapsed.TotalSeconds -lt 2.0) {
        $nowE = $endSw.Elapsed.TotalSeconds
        $script:BarState.Frac += (1.0 - $script:BarState.Frac) * (1.0 - [math]::Exp(-($nowE - $lastE) / 0.25))
        $lastE = $nowE
        Update-ProgressBar
        Start-Sleep -Milliseconds 40
    }
    $script:BarState.Frac = 1.0
    $script:BarState.Stage = 'Done'
    Update-ProgressBar
    return $code
}

# ---------- test mode (type 'test' at the menu) ------------------------
# Runs fake packages through the real progress bar and result handling.
# Nothing is installed; the 'winget install' step is only printed.

function Get-TestScript {
    param([string]$Id)
    switch ($Id) {
        'Test.Small' {
            # Like real winget with captured output: no progress lines, only a growing file in the temp folder
            return @'
$o = [Console]::Out
$dir = Join-Path ([System.IO.Path]::GetTempPath()) 'WinGet\Test.Small.1.0'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$o.WriteLine('Found Test.Small [Test.Small] Version 2.0')
$o.WriteLine('Downloading https://example.invalid/small.exe')
$fs = New-Object System.IO.FileStream((Join-Path $dir 'installer.exe'), [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
$chunk = New-Object byte[] 1048576
for ($i = 0; $i -lt 5; $i++) { $fs.Write($chunk, 0, $chunk.Length); $fs.Flush(); Start-Sleep -Seconds 1 }
$fs.Close()
$o.WriteLine('Successfully verified installer hash')
$o.WriteLine('Starting package install...')
Start-Sleep -Seconds 6
Remove-Item -Recurse -Force $dir
$o.WriteLine('Successfully installed')
exit 0
'@
        }
        'Test.Large' {
            return @'
$o = [Console]::Out
$dir = Join-Path ([System.IO.Path]::GetTempPath()) 'WinGet\Test.Large.1.0'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$o.WriteLine('Found Test.Large [Test.Large] Version 2.0')
$o.WriteLine('Downloading https://example.invalid/large.exe')
$fs = New-Object System.IO.FileStream((Join-Path $dir 'installer.exe'), [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
$chunk = New-Object byte[] 1048576
for ($i = 0; $i -lt 20; $i++) { $fs.Write($chunk, 0, $chunk.Length); $fs.Flush(); Start-Sleep -Milliseconds 500 }
$fs.Close()
$o.WriteLine('Successfully verified installer hash')
$o.WriteLine('Starting package install...')
Start-Sleep -Seconds 10
Remove-Item -Recurse -Force $dir
$o.WriteLine('Successfully installed')
exit 0
'@
        }
        'Test.NotApplicable' {
            return @'
$o = [Console]::Out
$o.WriteLine('Found Test.NotApplicable [Test.NotApplicable] Version 2.0')
$o.WriteLine('No applicable upgrade found.')
$o.WriteLine('A newer package version is available in a configured source, but it does not apply to your system or requirements.')
exit -1978335189
'@
        }
        default {
            return @'
$o = [Console]::Out
$o.WriteLine('Found Test.Fail [Test.Fail] Version 2.0')
Start-Sleep -Seconds 1
$o.WriteLine('Installer failed with exit code: 1603')
exit 1
'@
        }
    }
}

function Invoke-TestMode {
    Write-Host 'TEST MODE: fake packages, nothing is installed.' -ForegroundColor Magenta
    $script:TestMode = $true
    try {
        Invoke-UpgradeFromIds @('Test.Small', 'Test.Large', 'Test.NotApplicable', 'Test.Fail') | Out-Null
    } finally {
        $script:TestMode = $false
    }
}

# Offers to put a package on the exception list (used when it cannot be updated by winget).
function Invoke-ExceptionOffer {
    param([string]$Id)
    if ($SelfUpdating.Contains($Id)) { return }
    if ((Read-Host "Add $Id to the exception list so it is skipped next time? [y/N]") -notmatch '^[yY]') { return }
    $note = (Read-Host 'Note (Enter for default: needs a manual update, winget cannot do it)').Trim()
    if ([string]::IsNullOrWhiteSpace($note)) { $note = 'needs a manual update, winget cannot do it' }
    if ($script:TestMode) {
        Write-Host ("TEST MODE: would add {0} to the exception list with note: {1}" -f $Id, $note) -ForegroundColor Magenta
        return
    }
    $SelfUpdating[$Id] = $note
    Write-Host "Added $Id to the exception list." -ForegroundColor Green
    Save-ExceptionList
}

# Some apps (e.g. Hytale) report "upgrade not applicable" but update with 'winget install'.
# Runs without the progress bar so the installer's own prompts are visible.
function Invoke-InstallFallback {
    param([string[]]$Ids)
    foreach ($id in $Ids) {
        Write-Host ''
        Write-Host ("{0}: winget lists an update, but 'upgrade' says it does not apply to this system." -f $id) -ForegroundColor Yellow
        Write-Host "Some apps update with 'winget install' instead. The installer may ask you questions." -ForegroundColor Yellow
        if ((Read-Host "Run 'winget install' for $id now? [y/N]") -notmatch '^[yY]') { Invoke-ExceptionOffer $id; continue }
        if ($script:TestMode) {
            Write-Host ("TEST MODE: would run: winget install --id {0} --exact --accept-source-agreements --accept-package-agreements" -f $id) -ForegroundColor Magenta
            Add-SessionLog ("{0} (install, simulated)" -f $id) 0
            continue
        }
        $script:KeepScreen = $true
        & winget install --id $id --exact --accept-source-agreements --accept-package-agreements
        $code = $LASTEXITCODE
        Add-SessionLog ("{0} (install)" -f $id) $code
        if ($code -eq 0) { Write-Host "Install of $id finished." -ForegroundColor Green }
        else {
            Write-Host ("winget reported a problem for {0} (exit code {1})." -f $id, $code) -ForegroundColor Yellow
            Invoke-ExceptionOffer $id
        }
    }
}

# Upgrades the given IDs one at a time and logs each result.
function Invoke-UpgradeFromIds {
    param([string[]]$Ids)
    Write-Host ("Updating {0} package(s)..." -f $Ids.Count) -ForegroundColor Cyan
    $script:KeepScreen = $true
    $failed = @()
    $notApplicable = @()
    $n = 0
    Reset-DebugLog
    Write-Host 'Looking up download sizes...' -ForegroundColor DarkGray
    $sizes = New-Object 'double[]' $Ids.Count
    for ($i = 0; $i -lt $Ids.Count; $i++) {
        $sizes[$i] = Get-PackageDownloadSize $Ids[$i]
        $label = if ($sizes[$i] -gt 0) { Format-Size $sizes[$i] } else { 'size unknown' }
        Write-Host ('  {0}: {1}' -f $Ids[$i], $label) -ForegroundColor DarkGray
    }
    Start-ProgressBar -Total $Ids.Count -Weights (Get-PackageWeights $sizes)
    try {
        foreach ($id in $Ids) {
            $n++
            Write-BarLine ("--- {0} ---" -f $id) 'Cyan'
            $code = Invoke-WingetWithBar -WingetArgs @('upgrade', '--id', $id, '--exact', '--accept-source-agreements', '--accept-package-agreements') -Name $id -Index $n -ExpectedSize ($sizes[$n - 1])
            Add-SessionLog $id $code
            if ($code -eq -1978335189) {
                $notApplicable += $id   # offered 'winget install' after the bar is gone
            }
            elseif ($code -ne 0) {
                Write-BarLine ("winget reported a problem for {0} (exit code {1})." -f $id, $code) 'Yellow'
                $failed += $id
            }
        }
    } finally {
        Stop-ProgressBar
    }
    if ($notApplicable.Count -gt 0) { Invoke-InstallFallback $notApplicable }
    if ($failed.Count -eq 0) { Write-Host 'All updates finished.' -ForegroundColor Green }
    else { Write-Host ('Finished with problems: {0}' -f ($failed -join ', ')) -ForegroundColor Yellow }
}

# Used when the winget table could not be read (e.g. non-English output).
function Invoke-FallbackUpgrade {
    Write-Host ''
    Write-Host 'Updates are available, but this script could not read the winget list.' -ForegroundColor Yellow
    Write-Host 'Winget is probably running in a language or format the script does not understand.' -ForegroundColor Yellow
    Write-Host 'Fallback: "winget upgrade --all". The exception list will be IGNORED during this run.' -ForegroundColor Yellow
    Write-Host ''
    Write-Host '  [A] Accept all agreements automatically and update everything'
    Write-Host '  [M] Update everything, but accept agreements manually one by one'
    Write-Host '  [N] Cancel'
    $answer = Read-Host 'Choose [A/M/N]'

    $wingetArgs = @('upgrade', '--all', '--accept-source-agreements')
    switch -Regex ($answer) {
        '^[aA]' { $wingetArgs += '--accept-package-agreements' }
        '^[mM]' { }
        default { return }
    }

    $script:KeepScreen = $true
    & winget @wingetArgs | Out-Host
    Add-SessionLog 'winget upgrade --all' $LASTEXITCODE
    if ($LASTEXITCODE -eq 0) { Write-Host 'Fallback upgrade finished.' -ForegroundColor Green }
    else { Write-Host ('winget reported a problem (exit code {0}).' -f $LASTEXITCODE) -ForegroundColor Yellow }
}

# Rewrites the block between the BEGIN/END EXCEPTIONS markers in this file.
# See the notes above the exception list before changing this function.
function Save-ExceptionList {
    if ([string]::IsNullOrWhiteSpace($PSCommandPath) -or -not (Test-Path -LiteralPath $PSCommandPath)) {
        Write-Host 'Cannot save: the script file path is unknown. Change applies to this session only.' -ForegroundColor Yellow
        return
    }
    try {
        $text = [System.IO.File]::ReadAllText($PSCommandPath)
        $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
        $body = '$SelfUpdating = [ordered]@{' + $nl
        foreach ($k in $SelfUpdating.Keys) {
            $note = ([string]$SelfUpdating[$k]).Replace("'", "''")
            $body += ("    '{0}' = '{1}'" -f $k, $note) + $nl
        }
        $body += '}' + $nl
        $pattern = '(?s)(# BEGIN EXCEPTIONS[^\r\n]*\r?\n).*?(# END EXCEPTIONS)'
        if ($text -notmatch $pattern) {
            Write-Host 'Cannot save: BEGIN/END EXCEPTIONS markers were not found in the script.' -ForegroundColor Yellow
            return
        }
        $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Groups[1].Value + $body + $m.Groups[2].Value }
        $newText = [regex]::Replace($text, $pattern, $evaluator)
        [System.IO.File]::WriteAllText($PSCommandPath, $newText, (New-Object System.Text.UTF8Encoding($true)))
        Write-Host 'Exception list saved to the script.' -ForegroundColor Green
    } catch {
        Write-Host ("Could not save the exception list: {0}" -f $_.Exception.Message) -ForegroundColor Yellow
    }
}

function Show-ExceptionList {
    if ($SelfUpdating.Count -eq 0) {
        Write-Host 'The exception list is empty.' -ForegroundColor Yellow
        return
    }
    Write-Host 'Exception list (skipped by winget):' -ForegroundColor Cyan
    foreach ($k in $SelfUpdating.Keys) {
        Write-Host ('  - {0}: {1}' -f $k, $SelfUpdating[$k])
    }
}

function Add-Exception {
    $selected = Resolve-PackageSelection (Read-Host 'Enter a name to search, or a full package ID')
    if (-not $selected) { return }
    if ($SelfUpdating.Contains($selected)) {
        Write-Host "$selected is already on the exception list." -ForegroundColor Yellow
        return
    }
    $note = (Read-Host 'Note (Enter for default: updates itself inside the app)').Trim()
    if ([string]::IsNullOrWhiteSpace($note)) { $note = 'updates itself inside the app' }
    $SelfUpdating[$selected] = $note
    Write-Host "Added $selected to the exception list." -ForegroundColor Green
    Save-ExceptionList
}

function Remove-Exception {
    if ($SelfUpdating.Count -eq 0) {
        Write-Host 'The exception list is empty.' -ForegroundColor Yellow
        return
    }
    Show-ExceptionList
    $selected = Select-Package @($SelfUpdating.Keys)
    if (-not $selected) { return }
    $SelfUpdating.Remove($selected)
    Write-Host "Removed $selected from the exception list." -ForegroundColor Green
    Save-ExceptionList
}

# ---------- main loop --------------------------------------------------

function Start-Menu {
    if (-not (Test-WingetAvailable)) { Wait-BeforeClose; return }
    while ($true) {
        try {
            Show-Header
            $choice = Read-MenuChoice
            Clear-Host
            switch ($choice) {
                1 { if (Invoke-UpdateCheck) { Write-Host 'Bye!'; return } }
                2 { Start-UpdateAll }
                3 { Update-SpecificProgram }
                4 { Show-PinList }
                5 { Add-Pin }
                6 { Remove-Pin }
                7 { Show-SessionLog }
                8 { Show-ExceptionList }
                9 { Add-Exception }
                10 { Remove-Exception }
                0 { Write-Host 'Bye!'; return }
                'test' { Invoke-TestMode }
            }
        } catch {
            Write-Host ("Unexpected error: {0}" -f $_.Exception.Message) -ForegroundColor Red
            Write-Host $_.InvocationInfo.PositionMessage -ForegroundColor Yellow
            $script:KeepScreen = $false   # make sure the pause below runs
        }
        # After an update, skip the pause so its output stays above the menu
        if (-not $script:KeepScreen) { Read-Host 'Press Enter to return to the menu' | Out-Null }
    }
}

# ---------- entry point ------------------------------------------------

$script:HadError = $false
try {
    Start-Menu
}
catch {
    $script:HadError = $true
    Write-Host ''
    Write-Host '=== SCRIPT ERROR ===' -ForegroundColor Red
    Write-Host ('Message : {0}' -f $_.Exception.Message) -ForegroundColor Red
    Write-Host ('Type    : {0}' -f $_.Exception.GetType().FullName) -ForegroundColor Red
    Write-Host ('Location: {0}' -f $_.InvocationInfo.PositionMessage) -ForegroundColor Yellow
    Write-Host ('Stack   : {0}' -f $_.ScriptStackTrace) -ForegroundColor DarkGray
}
finally {
    if ($script:HadError) { Wait-BeforeClose }
}
