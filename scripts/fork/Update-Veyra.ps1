<#
  Updates this Veyra folder to the latest release of the GitHub repository it was
  built from (update-repository.txt, written by .github/workflows/windows-build.yml).

  Kept as they are: runtime_local (settings, presets, sessions), runtime (GPU
  runtimes copied from an official package), media and logs. The program files
  being replaced are first copied to .previous, so an update can be undone by
  copying that folder back.

  Windows PowerShell 5.1 compatible; started by "Update Veyra.cmd".
#>
param([switch]$Yes)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is far slower with the progress bar
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$app = $PSScriptRoot
$keep = @('runtime_local', 'runtime', 'media', 'logs', '.previous')

function Get-VersionKey([string]$text) {
    # v2.2.1-ui.3 -> 2.2.1.3 ; v2.2.2 -> 2.2.2.0 (same rule as the app's update check)
    if ($text -match '^v?(\d+)\.(\d+)\.(\d+)(?:-ui\.(\d+))?') {
        $rev = 0; if ($Matches[4]) { $rev = [int]$Matches[4] }
        return New-Object Version ([int]$Matches[1]), ([int]$Matches[2]), ([int]$Matches[3]), $rev
    }
    return $null
}

try {
    $repoFile = Join-Path $app 'update-repository.txt'
    if (-not (Test-Path $repoFile)) { throw "update-repository.txt is missing; this folder was not built by the fork's workflow." }
    $repo = (Get-Content $repoFile -Raw).Trim()
    if ($repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw "update-repository.txt does not contain owner/repo: '$repo'" }
    $installed = '0.0.0'
    if (Test-Path (Join-Path $app 'VERSION.txt')) { $installed = (Get-Content (Join-Path $app 'VERSION.txt') -Raw).Trim() }

    Write-Host "Veyra in $app"
    Write-Host "Installed version: $installed. Checking https://github.com/$repo/releases ..."
    $headers = @{ 'User-Agent' = 'Veyra-Fork-Updater'; 'Accept' = 'application/vnd.github+json' }
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/latest" -Headers $headers
    $latest = $release.tag_name
    $latestKey = Get-VersionKey $latest; $installedKey = Get-VersionKey $installed
    if (-not $latestKey) { throw "The latest release tag '$latest' is not a Veyra version." }
    if ($installedKey -and $latestKey -le $installedKey) { Write-Host "Already up to date ($installed)."; exit 0 }

    $zip = $release.assets | Where-Object { $_.name -like '*.zip' } | Select-Object -First 1
    $sums = $release.assets | Where-Object { $_.name -eq 'SHA256SUMS.txt' } | Select-Object -First 1
    if (-not $zip -or -not $sums) { throw "Release $latest has no ZIP or SHA256SUMS.txt." }
    Write-Host ""
    Write-Host "New version: $latest ($([math]::Round($zip.size / 1MB)) MB)  $($release.html_url)"

    $running = @(Get-Process veyra_qml_ui -ErrorAction SilentlyContinue | Where-Object {
        try { $_.Path -and $_.Path.StartsWith($app, [StringComparison]::OrdinalIgnoreCase) } catch { $false } })
    if ($running) { throw "Veyra is running from this folder. Close it and run the update again." }
    if (-not $Yes) {
        Write-Host "Close Veyra if it is open (including one started as administrator)."
        $answer = Read-Host "Install $latest now? (Y/N)"
        if ($answer -notmatch '^[Yy]') { Write-Host 'Cancelled.'; exit 1 }
    }

    $work = Join-Path $env:TEMP ("veyra-update-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $work | Out-Null
    try {
        $zipPath = Join-Path $work $zip.name
        Write-Host "Downloading $($zip.name) ..."
        Invoke-WebRequest -UseBasicParsing -Uri $zip.browser_download_url -OutFile $zipPath -Headers @{ 'User-Agent' = 'Veyra-Fork-Updater' }
        $sumsText = (Invoke-WebRequest -UseBasicParsing -Uri $sums.browser_download_url -Headers @{ 'User-Agent' = 'Veyra-Fork-Updater' }).Content
        if ($sumsText -is [byte[]]) { $sumsText = [Text.Encoding]::UTF8.GetString($sumsText) }
        $expected = $null
        foreach ($line in ($sumsText -split "`r?`n")) {
            if ($line -match '^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$' -and $Matches[2] -eq $zip.name) { $expected = $Matches[1].ToLowerInvariant() }
        }
        if (-not $expected) { throw "SHA256SUMS.txt has no entry for $($zip.name)." }
        $actual = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) { throw "Checksum mismatch for $($zip.name): expected $expected, got $actual. Nothing was changed." }
        Write-Host "Checksum OK."

        $extract = Join-Path $work 'x'
        Expand-Archive -Path $zipPath -DestinationPath $extract
        $source = @(Get-ChildItem $extract -Directory)
        if ($source.Count -ne 1 -or -not (Test-Path (Join-Path $source[0].FullName 'veyra_qml_ui.exe'))) { throw 'Unexpected package layout.' }
        $source = $source[0].FullName

        # Back up the program files about to be replaced.
        $previous = Join-Path $app '.previous'
        if (Test-Path $previous) { Remove-Item $previous -Recurse -Force }
        New-Item -ItemType Directory $previous | Out-Null
        Get-ChildItem $app -Force | Where-Object { $keep -notcontains $_.Name } | ForEach-Object {
            Copy-Item $_.FullName (Join-Path $previous $_.Name) -Recurse -Force
        }
        Set-Content -LiteralPath (Join-Path $previous 'VERSION.txt') -Value $installed -Encoding ascii -NoNewline

        # qml is replaced as a whole so files removed upstream do not linger.
        if (Test-Path (Join-Path $app 'qml')) { Remove-Item (Join-Path $app 'qml') -Recurse -Force }
        Get-ChildItem $source -Force | Where-Object { $keep -notcontains $_.Name } | ForEach-Object {
            Copy-Item $_.FullName (Join-Path $app $_.Name) -Recurse -Force
        }
        Write-Host ""
        Write-Host "Updated to $latest. Your settings, runtime and media folders were kept."
        Write-Host "The previous version is in .previous (copy its files back to undo)."
    } finally {
        Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    }
} catch {
    Write-Host ""
    Write-Host "Update failed: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
