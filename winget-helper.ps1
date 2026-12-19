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
function Get-PackageIds {
    param([object[]]$Lines)
    $found = [System.Collections.Generic.List[string]]::new()
    $start = -1; $end = -1; $inTable = $false

    foreach ($line in $Lines) {
        $text = ([string]$line).TrimEnd()
        if (-not $inTable) {
            $idPos = $text.IndexOf(' Id ')
            if ($text -match '^\s*Name\s' -and $idPos -ge 0) {
                $start = $idPos + 1
                $next = [regex]::Match($text.Substring($start + 2), '\S')
                $end = if ($next.Success) { $start + 2 + $next.Index } else { -1 }
                $inTable = $true
            }
            continue
        }
        if ([string]::IsNullOrWhiteSpace($text) -or $text -match '^-+$') { continue }
        if ($text.Length -le $start) { continue }
        $len = if ($end -gt $start -and $text.Length -ge $end) { $end - $start } else { $text.Length - $start }
        $id = $text.Substring($start, $len).Trim()
        if ((Test-PackageId $id) -and -not $found.Contains($id)) { $found.Add($id) }
    }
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

    # Ignore the "N upgrades available." footer line when looking for packages
    $ids = Get-PackageIds ($output | Where-Object { ([string]$_) -notmatch 'upgrade' })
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
        $Ids = Get-UpdatableIds (Get-PackageIds ($output | Where-Object { ([string]$_) -notmatch 'upgrade' }))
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
    & winget upgrade --id $selected --exact --accept-source-agreements --accept-package-agreements
    Add-SessionLog $selected $LASTEXITCODE
    if ($LASTEXITCODE -eq 0) { Write-Host "Upgrade of $selected finished." -ForegroundColor Green }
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
        Write-Host 'Skipped (exception list) - these update themselves:' -ForegroundColor DarkYellow
        foreach ($s in $skipped) {
            Write-Host ('  - {0}: {1}' -f $s, $SelfUpdating[$s]) -ForegroundColor DarkYellow
        }
        Write-Host ''
    }
    return ,$todo
}

function Add-SessionLog {
    param([string]$Id, [int]$Code)
    $status = if ($Code -eq 0) { 'OK' } else { 'FAILED (exit code {0})' -f $Code }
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

# Upgrades the given IDs one at a time and logs each result.
function Invoke-UpgradeFromIds {
    param([string[]]$Ids)
    Write-Host ("Updating {0} package(s)..." -f $Ids.Count) -ForegroundColor Cyan
    $script:KeepScreen = $true
    $failed = @()
    foreach ($id in $Ids) {
        Write-Host ("--- {0} ---" -f $id) -ForegroundColor Cyan
        & winget upgrade --id $id --exact --accept-source-agreements --accept-package-agreements | Out-Host
        $code = $LASTEXITCODE
        Add-SessionLog $id $code
        if ($code -ne 0) {
            Write-Host ("winget reported a problem for {0} (exit code {1})." -f $id, $code) -ForegroundColor Yellow
            $failed += $id
        }
    }
    if ($failed.Count -eq 0) { Write-Host 'All updates finished.' -ForegroundColor Green }
    else { Write-Host ('Finished with problems: {0}' -f ($failed -join ', ')) -ForegroundColor Yellow }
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
    if (-not (Test-WingetAvailable)) { return }
    while ($true) {
        Show-Header
        try {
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
            }
        } catch {
            Write-Host ("Unexpected error: {0}" -f $_.Exception.Message) -ForegroundColor Red
        }
        # After an update, skip the pause so its output stays above the menu
        if (-not $script:KeepScreen) { Read-Host 'Press Enter to return to the menu' | Out-Null }
    }
}

Start-Menu
