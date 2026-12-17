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
$IdPattern = '^[A-Za-z0-9][A-Za-z0-9._+-]*$'   # no leading '-', no spaces/shell chars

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
    Clear-Host
    Write-Host '=== winget helper ===' -ForegroundColor Cyan
    Write-Host ' 1. Check for updates'
    Write-Host ' 2. Update all'
    Write-Host ' 3. Update a specific program'
    Write-Host ' 4. View pin list'
    Write-Host ' 5. Add to pin list'
    Write-Host ' 6. Remove from pin list'
    Write-Host ' 0. Exit'
}

function Read-MenuChoice {
    while ($true) {
        $choice = Read-Host 'Choose an option [0-6]'
        if ($choice -match '^[0-6]$') { return [int]$choice }
        Write-Host 'Please enter a number between 0 and 6.' -ForegroundColor Yellow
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
    if ($ids.Count -eq 0) {
        Write-Host 'No updates found.' -ForegroundColor Green
        return $false
    }

    Write-Host 'Note: this accepts all package license agreements automatically.' -ForegroundColor Yellow
    if ((Read-Host 'Update all now? [Y/n]') -notmatch '^[nN]') {
        Start-UpdateAll -SkipConfirm
        return $false
    }

    # Declined: ask about quitting (Enter = yes)
    if ((Read-Host 'Quit? [Y/n]') -match '^[nN]') { return $false }
    return $true
}

function Start-UpdateAll {
    param([switch]$SkipConfirm)
    if (-not $SkipConfirm) {
        Write-Host 'Note: this accepts all package license agreements automatically.' -ForegroundColor Yellow
        if ((Read-Host 'Update ALL upgradable packages? [Y/n]') -match '^[nN]') { return }
    }

    & winget upgrade --all --accept-source-agreements --accept-package-agreements | Out-Host
    if ($LASTEXITCODE -eq 0) { Write-Host 'All updates finished.' -ForegroundColor Green }
    else { Write-Host 'winget reported an error during the updates.' -ForegroundColor Yellow }
}

function Update-SpecificProgram {
    $selected = Resolve-PackageSelection (Read-Host 'Enter a name to search, or a full package ID')
    if (-not $selected) { return }
    if ((Read-Host "Upgrade '$selected' now? [y/N]") -notmatch '^[yY]') { return }

    & winget upgrade --id $selected --exact --accept-source-agreements --accept-package-agreements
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

# ---------- main loop --------------------------------------------------

function Start-Menu {
    if (-not (Test-WingetAvailable)) { return }
    while ($true) {
        Show-Header
        try {
            switch (Read-MenuChoice) {
                1 { if (Invoke-UpdateCheck) { Write-Host 'Bye!'; return } }
                2 { Start-UpdateAll }
                3 { Update-SpecificProgram }
                4 { Show-PinList }
                5 { Add-Pin }
                6 { Remove-Pin }
                0 { Write-Host 'Bye!'; return }
            }
        } catch {
            Write-Host ("Unexpected error: {0}" -f $_.Exception.Message) -ForegroundColor Red
        }
        Read-Host 'Press Enter to return to the menu' | Out-Null
    }
}

Start-Menu
