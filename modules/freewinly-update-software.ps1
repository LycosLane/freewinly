#Requires -Version 5.1
<#
.SYNOPSIS
    Queries and installs application updates using Microsoft WinGet.
.DESCRIPTION
    Checks installed software packages against the configured WinGet repositories.
    Supports excluding specific package identifiers, including temporary postponements
    with expiration dates configured in config.json.
.PARAMETER Action
    'Info'  - Outputs module metadata (Name, Description, Order, Default, RequiresAdmin, DefaultSettings).
    'Check' - Lists available software updates without installing them.
    'Run'   - Downloads and installs eligible updates sequentially.
.PARAMETER Settings
    Optional module settings object or hashtable (supports excluded list).
.PARAMETER LogFile
    Optional file path to append update results.
.EXAMPLE
    .\modules\freewinly-update-software.ps1 -Action Check
.EXAMPLE
    .\modules\freewinly-update-software.ps1 -Action Run
#>
[CmdletBinding()]
param(
    [ValidateSet('Info', 'Check', 'Run', 'Scan')]
    [string]$Action = 'Run',

    [object]$Settings = $null,
    [string]$LogFile = $null
)

function Get-WingetAvailablePackages {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        return @()
    }
    $origEncoding = [Console]::OutputEncoding
    $wingetExit = 0
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        $global:LASTEXITCODE = 0
        $lines = @(& winget upgrade --include-unknown --accept-source-agreements --disable-interactivity 2>&1 | Out-String -Stream)
        $wingetExit = $LASTEXITCODE
    } finally {
        [Console]::OutputEncoding = $origEncoding
    }
    $sepIdx = -1
    for ($idx = 0; $idx -lt $lines.Count; $idx++) {
        if ($lines[$idx] -match '^-{20,}') {
            $sepIdx = $idx
            break
        }
    }
    if ($sepIdx -lt 1 -and $wingetExit -ne 0 -and $wingetExit -ne -1978335189) {
        $errSnippet = (($lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 3) -join ' ').Trim()
        if ($errSnippet.Length -gt 200) { $errSnippet = $errSnippet.Substring(0, 197) + '...' }
        throw "Winget upgrade scan failed (ExitCode $wingetExit): $errSnippet"
    }
    $packages = [System.Collections.Generic.List[PSCustomObject]]::new()
    if ($sepIdx -ge 1) {
        $header     = $lines[$sepIdx - 1]
        $colMatches = [regex]::Matches($header, '(?<=^|\s{2,})\S+')
        if ($colMatches.Count -ge 3) {
            $idStart    = $colMatches[1].Index
            $verStart   = $colMatches[2].Index
            $availStart = if ($colMatches.Count -ge 4) { $colMatches[3].Index } else { $header.Length }

            for ($i = $sepIdx + 1; $i -lt $lines.Count; $i++) {
                $line = $lines[$i]
                if ([string]::IsNullOrWhiteSpace($line) -or $line -match '^-{20,}') { break }
                if ($line.Length -gt $verStart) {
                    $name = $line.Substring(0, $idStart).Trim()
                    $id   = $line.Substring($idStart, $verStart - $idStart).Trim()
                    $verLen = [math]::Min($availStart - $verStart, $line.Length - $verStart)
                    $verText = if ($verLen -gt 0) { $line.Substring($verStart, $verLen).Trim() } else { "" }
                    $availText = if ($line.Length -gt $availStart) { ($line.Substring($availStart).Trim() -split '\s+')[0] } else { "" }

                    # Matches standard Publisher.Product IDs as well as 12-character Microsoft Store product IDs
                    if ($id -match '^[A-Za-z0-9\._+-]+\.[A-Za-z0-9\._+-]+$|^[A-Za-z0-9]{12}$') {
                        $packages.Add([PSCustomObject]@{
                            Id               = $id
                            Name             = $name
                            InstalledVersion = $verText
                            AvailableVersion = $availText
                        })
                    }
                }
            }
        }
    }
    return @($packages)
}

if ($Action -eq 'Scan') {
    return (Get-WingetAvailablePackages)
}

if ($Action -eq 'Info') {
    return [PSCustomObject]@{
        Name                 = "Software Updates (Winget)"
        Description          = "Checks and installs pending Winget application updates (skipping excluded packages)"
        Order                = 20
        Default              = $true
        RequiresAdmin        = $false
        DefaultSettings      = [ordered]@{
            excluded = @()
        }
        SettingsDescriptions = [ordered]@{}
    }
}

Write-Host "`n--- [freewinly-update-software] Software Updates (Winget) [$Action] ---" -ForegroundColor Cyan

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Host "Winget CLI is not available on this system. Skipping." -ForegroundColor Yellow
    if ($LogFile) { Add-Content -LiteralPath $LogFile -Value "Winget CLI not available on this system." -Encoding UTF8 }
    return
}

$today = (Get-Date).Date
$activeExcludes = [System.Collections.Generic.List[string]]::new()
$cleanExcludes  = [System.Collections.Generic.List[object]]::new()
$excludedSource = if ($Settings -and $Settings.excluded) { $Settings.excluded } else { @() }
$excludesModified = $false

foreach ($item in $excludedSource) {
    if ($item -is [string]) {
        if (-not [string]::IsNullOrWhiteSpace($item)) {
            $activeExcludes.Add($item)
            $cleanExcludes.Add($item)
        }
    } elseif ($item -and $item.id) {
        if ($item.until) {
            $untilDate = try { [datetime]$item.until } catch { $null }
            if ($untilDate -and $today -le $untilDate) {
                $activeExcludes.Add([string]$item.id)
                $cleanExcludes.Add($item)
                Write-Host "Exclusion active (postponed until $($item.until)): $($item.id)" -ForegroundColor Gray
            } elseif (-not $untilDate) {
                $activeExcludes.Add([string]$item.id)
                $cleanExcludes.Add($item)
            } else {
                Write-Host "Expired postponement removed: $($item.id)" -ForegroundColor Yellow
                $excludesModified = $true
            }
        } else {
            $activeExcludes.Add([string]$item.id)
            $cleanExcludes.Add($item)
        }
    }
}

if ($excludesModified -and $Settings -is [PSCustomObject]) {
    $Settings | Add-Member -NotePropertyName excluded -NotePropertyValue @($cleanExcludes) -Force
}

if ($activeExcludes.Count -gt 0) {
    Write-Host "Excluded IDs: $($activeExcludes -join ', ')" -ForegroundColor Gray
}

if ($Action -eq 'Run') {
    Write-Host "Syncing Winget package catalogs..." -ForegroundColor Gray
    $origSyncEnc = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        & winget source update --disable-interactivity 2>&1 | Out-Null
    } finally {
        [Console]::OutputEncoding = $origSyncEnc
    }
}

$packages = Get-WingetAvailablePackages

$toUpdate = [System.Collections.Generic.List[PSCustomObject]]::new()
$skipped  = [System.Collections.Generic.List[PSCustomObject]]::new()

foreach ($pkg in $packages) {
    $isExcluded = $false
    foreach ($ex in $activeExcludes) {
        if ($pkg.Id -eq $ex -or $pkg.Name -match [regex]::Escape($ex)) {
            $isExcluded = $true
            break
        }
    }
    if ($isExcluded) {
        $skipped.Add($pkg)
    } else {
        $toUpdate.Add($pkg)
    }
}

foreach ($s in $skipped) {
    Write-Host "SKIPPED: $($s.Name) ($($s.Id))" -ForegroundColor Yellow
    if ($LogFile) { Add-Content -LiteralPath $LogFile -Value "SKIPPED: $($s.Name) ($($s.Id))" -Encoding UTF8 }
}

if ($toUpdate.Count -eq 0) {
    Write-Host "All non-excluded packages are up to date." -ForegroundColor Green
    if ($LogFile) { Add-Content -LiteralPath $LogFile -Value "All non-excluded packages are up to date." -Encoding UTF8 }
    return
}

if ($Action -eq 'Check') {
    Write-Host "`n[Check Mode] Found $($toUpdate.Count) pending application update(s):" -ForegroundColor Yellow
    foreach ($pkg in $toUpdate) {
        Write-Host "  -> $($pkg.Name) ($($pkg.Id))" -ForegroundColor White
    }
    Write-Host "Dry run complete. No packages were modified." -ForegroundColor Green
    return
}

Write-Host "Updating $($toUpdate.Count) package(s) one by one..." -ForegroundColor Cyan
$idx = 0
foreach ($pkg in $toUpdate) {
    $idx++
    $id = $pkg.Id
    $appName = $pkg.Name
    if ($appName.Length -gt 24) { $appName = $appName.Substring(0, 21) + "..." }
    $padApp = "  [$idx/$($toUpdate.Count)] $appName".PadRight(35)
    $oldVer = "$($pkg.InstalledVersion)".PadRight(10)
    $newVer = "$($pkg.AvailableVersion)".PadRight(12)
    Write-Host "$padApp $oldVer -> $newVer " -NoNewline -ForegroundColor White

    $swPkg = [System.Diagnostics.Stopwatch]::StartNew()
    $origUpgEnc = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        $global:LASTEXITCODE = 0
        $out = & winget upgrade --id $id --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        [Console]::OutputEncoding = $origUpgEnc
    }
    $swPkg.Stop()
    $elapsed = [math]::Round($swPkg.Elapsed.TotalSeconds, 1)

    if ($env:FREEWINLY_OUTPUT_MODE -eq 'Advanced' -or ($Settings -and $Settings.outputMode -eq 'Advanced')) {
        $out | Out-Host
    }

    if ($LogFile) {
        $out | Add-Content -LiteralPath $LogFile -Encoding UTF8
        Add-Content -LiteralPath $LogFile -Value "RESULT: $id => ExitCode $exitCode" -Encoding UTF8
    }

    $outStr = ($out | Out-String)
    if ($exitCode -eq 0) {
        Write-Host "[ OK ] " -NoNewline -ForegroundColor Green
        Write-Host "(${elapsed}s)" -ForegroundColor Gray
    } elseif ($exitCode -eq -2147009240 -or $outStr -match '0x80073d28|administrator privileges are required|elevation required') {
        Write-Host "[ Notice ] " -NoNewline -ForegroundColor Yellow
        Write-Host "(Requires Admin) (${elapsed}s)" -ForegroundColor Gray
    } elseif ($outStr -match 'different from the current version installed|different install technology') {
        Write-Host "[ Notice ] " -NoNewline -ForegroundColor Yellow
        Write-Host "(Manual install needed) (${elapsed}s)" -ForegroundColor Gray
    } elseif ($exitCode -eq -1978335212) {
        Write-Host "[ Notice ] " -NoNewline -ForegroundColor Yellow
        Write-Host "(App in use - close and retry) (${elapsed}s)" -ForegroundColor Gray
    } elseif ($exitCode -eq -1978335107) {
        Write-Host "[ Notice ] " -NoNewline -ForegroundColor Yellow
        Write-Host "(User-scope app - run non-Admin) (${elapsed}s)" -ForegroundColor Gray
    } elseif ($exitCode -eq 3010) {
        Write-Host "[ Notice ] " -NoNewline -ForegroundColor Yellow
        Write-Host "(Restart required) (${elapsed}s)" -ForegroundColor Gray
    } else {
        Write-Host "[ Notice ] " -NoNewline -ForegroundColor Yellow
        Write-Host "(ExitCode $exitCode) (${elapsed}s)" -ForegroundColor Gray
    }
}
