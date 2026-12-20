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
    Start-ProgressBar -Total 1
    try {
        $code = Invoke-WingetWithBar -WingetArgs @('upgrade', '--id', $selected, '--exact', '--accept-source-agreements', '--accept-package-agreements') -Name $selected -Index 1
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
$script:BarState = @{ Index = 1; Total = 1; Name = ''; Frac = 0.0; Speed = 0.0 }
$SizeRegex = '(\d+(?:[.,]\d+)?)\s*(B|KB|MB|GB)\s*/\s*(\d+(?:[.,]\d+)?)\s*(B|KB|MB|GB)'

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

# Draws the bar on the last visible row of the window and puts the cursor back.
function Update-ProgressBar {
    if (-not $script:BarActive) { return }
    try {
        $w = [Console]::WindowWidth - 1
        $bottom = [Console]::WindowTop + [Console]::WindowHeight - 1
        $s = $script:BarState
        $overall = (($s.Index - 1) + $s.Frac) / $s.Total
        $overall = [math]::Max(0.0, [math]::Min(1.0, $overall))
        $barWidth = 20
        $filled = [int][math]::Floor($overall * $barWidth)
        $bar = ([string][char]0x2588) * $filled + ([string][char]0x2591) * ($barWidth - $filled)
        $speed = if ($s.Speed -gt 0) { (Format-Size $s.Speed) + '/s' } else { '--' }
        $line = '{0} {1,3}%  Package {2}/{3}  Speed {4}  {5}' -f $bar, [int][math]::Floor($overall * 100), $s.Index, $s.Total, $speed, $s.Name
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
    param([int]$Total)
    $script:BarState = @{ Index = 1; Total = [math]::Max(1, $Total); Name = ''; Frac = 0.0; Speed = 0.0 }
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

# Runs winget, shows its text output above the bar, and returns the exit code.
# Speed comes from winget's "x MB / y MB" lines when it prints them. Otherwise it is
# measured live from the growth of winget's download folder (%TEMP%\WinGet).
function Invoke-WingetWithBar {
    param([string[]]$WingetArgs, [string]$Name, [int]$Index)
    $script:BarState.Index = $Index
    $script:BarState.Name = $Name
    $script:BarState.Frac = 0.0
    $script:BarState.Speed = 0.0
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
        if (Test-Path -LiteralPath $winGetTemp) {
            [double](Get-ChildItem -LiteralPath $winGetTemp -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        } else { 0.0 }
    }
    $pollBytes = & $getSize
    $pollT = 0.0
    $useOutputSpeed = $false

    $p = [System.Diagnostics.Process]::Start($psi)
    $sb = [System.Text.StringBuilder]::new()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lastBytes = -1.0; $lastT = 0.0; $lastDraw = 0

    # Live speed from folder growth; dot-sourced so it can update the variables above.
    $poll = {
        $t = $sw.Elapsed.TotalSeconds
        if ($useOutputSpeed -or ($t - $pollT) -lt 0.5) { return }
        $size = & $getSize
        if ($size -lt $pollBytes) {
            $script:BarState.Speed = 0.0
        } else {
            $inst = ($size - $pollBytes) / ($t - $pollT)
            $prevSpeed = $script:BarState.Speed
            $script:BarState.Speed = if ($inst -le 0) { 0.0 } elseif ($prevSpeed -gt 0) { 0.7 * $prevSpeed + 0.3 * $inst } else { $inst }
        }
        $pollBytes = $size; $pollT = $t
        Update-ProgressBar
    }

    $buf = New-Object char[] 4096
    $reader = $p.StandardOutput
    try {
        $task = $reader.ReadAsync($buf, 0, $buf.Length)
        while ($true) {
            if (-not $task.Wait(200)) { . $poll; continue }   # no output right now: keep the speed live
            $count = $task.Result
            if ($count -le 0) { break }
            for ($k = 0; $k -lt $count; $k++) {
                $ch = $buf[$k]
                if ($ch -ne "`r" -and $ch -ne "`n") { [void]$sb.Append($ch); continue }
                $seg = $sb.ToString(); [void]$sb.Clear()
                if ([string]::IsNullOrWhiteSpace($seg)) { continue }

                $isProgress = $false
                $m = [regex]::Match($seg, $SizeRegex)
                if ($m.Success) {
                    $isProgress = $true
                    $useOutputSpeed = $true
                    $cur = ConvertTo-Bytes $m.Groups[1].Value $m.Groups[2].Value
                    $tot = ConvertTo-Bytes $m.Groups[3].Value $m.Groups[4].Value
                    if ($tot -gt 0) { $script:BarState.Frac = [math]::Min(0.9, 0.9 * $cur / $tot) }
                    $t = $sw.Elapsed.TotalSeconds
                    if ($lastBytes -lt 0 -or $cur -lt $lastBytes) { $lastBytes = $cur; $lastT = $t }
                    elseif (($t - $lastT) -ge 0.5) {
                        $inst = ($cur - $lastBytes) / ($t - $lastT)
                        $prevSpeed = $script:BarState.Speed
                        $script:BarState.Speed = if ($prevSpeed -gt 0) { 0.7 * $prevSpeed + 0.3 * $inst } else { $inst }
                        $lastBytes = $cur; $lastT = $t
                    }
                }
                elseif ($seg -match '^\s*(\d{1,3})\s*%\s*$') {
                    $isProgress = $true
                    $script:BarState.Frac = [math]::Min(0.9, 0.9 * [int]$Matches[1] / 100)
                }
                elseif ($seg -match '^[\s\-\\|/]+$' -or $seg -match '[\u2588\u2591\u2592]') { $isProgress = $true }

                if ($isProgress) {
                    if (($sw.ElapsedMilliseconds - $lastDraw) -ge 150) { Update-ProgressBar; $lastDraw = $sw.ElapsedMilliseconds }
                    continue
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
    $script:BarState.Frac = 1.0
    $script:BarState.Speed = 0.0
    Update-ProgressBar
    return $code
}

# ---------- test mode (type 'test' at the menu) ------------------------
# Runs fake packages through the real progress bar and result handling.
# Nothing is installed; the 'winget install' step is only printed.

function Get-TestScript {
    param([string]$Id)
    switch ($Id) {
        'Test.WithSizes' {
            return @'
$o = [Console]::Out
$o.WriteLine('Found Test.WithSizes [Test.WithSizes] Version 2.0')
$o.WriteLine('Downloading https://example.invalid/test.exe')
for ($i = 1; $i -le 20; $i++) { $o.Write(("`r  {0:N1} MB / 10.0 MB" -f ($i * 0.5))); Start-Sleep -Milliseconds 500 }
$o.WriteLine('')
$o.WriteLine('Successfully verified installer hash')
$o.WriteLine('Starting package install...')
Start-Sleep -Seconds 2
$o.WriteLine('Successfully installed')
exit 0
'@
        }
        'Test.NoSizes' {
            return @'
$o = [Console]::Out
$dir = Join-Path ([System.IO.Path]::GetTempPath()) 'WinGet\Test.NoSizes.1.0'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$o.WriteLine('Found Test.NoSizes [Test.NoSizes] Version 2.0')
$o.WriteLine('Downloading https://example.invalid/test.exe')
$fs = [System.IO.File]::Create((Join-Path $dir 'installer.exe'))
$chunk = New-Object byte[] 524288
for ($i = 0; $i -lt 20; $i++) { $fs.Write($chunk, 0, $chunk.Length); $fs.Flush(); Start-Sleep -Milliseconds 500 }
$fs.Close()
$o.WriteLine('Successfully verified installer hash')
$o.WriteLine('Starting package install...')
Start-Sleep -Seconds 2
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
        Invoke-UpgradeFromIds @('Test.WithSizes', 'Test.NoSizes', 'Test.NotApplicable', 'Test.Fail') | Out-Null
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
    Start-ProgressBar -Total $Ids.Count
    try {
        foreach ($id in $Ids) {
            $n++
            Write-BarLine ("--- {0} ---" -f $id) 'Cyan'
            $code = Invoke-WingetWithBar -WingetArgs @('upgrade', '--id', $id, '--exact', '--accept-source-agreements', '--accept-package-agreements') -Name $id -Index $n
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
