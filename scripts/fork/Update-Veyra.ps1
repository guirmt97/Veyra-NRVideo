<#
  Updates this Veyra folder to the latest release of the GitHub repository it was
  built from (update-repository.txt, written by .github/workflows/windows-build.yml).

  Kept as they are: runtime_local (settings, presets, sessions), runtime (GPU
  runtimes copied from an official package), media and logs. The program files
  being replaced are first copied to .previous, so an update can be undone by
  copying that folder back. Files the previous release shipped and the new one
  no longer does are removed (they are in .previous too).

    -Yes          install without asking
    -SyncRuntime  after updating, bring runtime\ (DLSS, RTX Video, VFG) and
                  runtime_local\amd, runtime_local\intel (FSR, XeSS) up to the
                  official Veyra package of the same version (downloaded from the
                  official releases, SHA-256 checked); skipped when already done
    -Unattended   for a scheduled task: no prompts, output to logs\update.log, a
                  Windows notification when something changed or needs attention;
                  if Veyra is open, the update waits for the next run
    -NotifyTest   show a test notification and exit

  Install-AutoUpdate.ps1 registers a scheduled task that runs
  "-Unattended -SyncRuntime" at logon and every few hours.

  Windows PowerShell 5.1 compatible; started by "Update Veyra.cmd".
#>
param(
    [switch]$Yes,
    [switch]$SyncRuntime,
    [switch]$Unattended,
    [switch]$NotifyTest,
    [string]$OfficialRepository = 'Likely7/Veyra-NRVideo',
    [ValidateSet('NVIDIA', 'AMD')][string]$OfficialFlavor = 'NVIDIA',
    [string]$OfficialZip   # an official portable ZIP already on disk (still checked against SHA256SUMS.txt)
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is far slower with the progress bar
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
if ($Unattended) { $Yes = $true }

$app = $PSScriptRoot
$keep = @('runtime_local', 'runtime', 'media', 'logs', '.previous', '.package-files.txt', '.update-state.json')
$headers = @{ 'User-Agent' = 'Veyra-Fork-Updater'; 'Accept' = 'application/vnd.github+json' }
$logFile = Join-Path $app 'logs\update.log'

function Write-Log([string]$text, [string]$color) {
    if ($Unattended) {
        $dir = Split-Path $logFile
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir | Out-Null }
        Add-Content -LiteralPath $logFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $text) -Encoding UTF8
    } elseif ($color) { Write-Host $text -ForegroundColor $color } else { Write-Host $text }
}

function Show-Notification([string]$title, [string]$body) {
    # Windows toast, attributed to Windows PowerShell; failures only go to the log.
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
        $t = [Security.SecurityElement]::Escape($title); $b = [Security.SecurityElement]::Escape($body)
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml("<toast><visual><binding template='ToastGeneric'><text>$t</text><text>$b</text></binding></visual></toast>")
        $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show([Windows.UI.Notifications.ToastNotification]::new($xml))
    } catch { Write-Log "Notification failed: $($_.Exception.Message)" }
}

function Get-VersionKey([string]$text) {
    # v2.2.1-ui.3 -> 2.2.1.3 ; v2.2.2 -> 2.2.2.0 (same rule as the app's update check)
    if ($text -match '^v?(\d+)\.(\d+)\.(\d+)(?:-ui\.(\d+))?') {
        $rev = 0; if ($Matches[4]) { $rev = [int]$Matches[4] }
        return New-Object Version ([int]$Matches[1]), ([int]$Matches[2]), ([int]$Matches[3]), $rev
    }
    return $null
}
function Get-BaseVersion([string]$text) { if ($text -match '^v?(\d+\.\d+\.\d+)') { return $Matches[1] }; return $null }

function Get-State {
    $path = Join-Path $app '.update-state.json'
    if (Test-Path $path) { try { return Get-Content $path -Raw | ConvertFrom-Json } catch { } }
    return New-Object PSObject
}
function Save-State($state) {
    $state | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $app '.update-state.json') -Encoding UTF8
}
function Set-StateValue($state, [string]$name, $value) {
    if ($state.PSObject.Properties[$name]) { $state.$name = $value } else { $state | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}

function Get-Checksum([string]$sumsUrl, [string]$fileName) {
    $sumsText = (Invoke-WebRequest -UseBasicParsing -Uri $sumsUrl -Headers @{ 'User-Agent' = 'Veyra-Fork-Updater' }).Content
    if ($sumsText -is [byte[]]) { $sumsText = [Text.Encoding]::UTF8.GetString($sumsText) }
    foreach ($line in ($sumsText -split "`r?`n")) {
        if ($line -match '^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$' -and $Matches[2] -eq $fileName) { return $Matches[1].ToLowerInvariant() }
    }
    throw "SHA256SUMS.txt has no entry for $fileName."
}

function Test-VeyraRunning {
    @(Get-Process veyra_qml_ui -ErrorAction SilentlyContinue | Where-Object {
        try { $_.Path -and $_.Path.StartsWith($app, [StringComparison]::OrdinalIgnoreCase) } catch { $false } }).Count -gt 0
}

function Move-LockedAside([string]$file) {
    $aside = "$file.$([guid]::NewGuid().ToString('N').Substring(0, 8)).locked-old"
    Rename-Item -LiteralPath $file -NewName (Split-Path $aside -Leaf) -Force
    Write-Log "$file is in use by another program; moved aside as $(Split-Path $aside -Leaf)."
}
function Remove-Robust([string]$path) {
    # Deletes a file or folder; files in use are renamed aside instead.
    if (Test-Path -LiteralPath $path -PathType Container) {
        Get-ChildItem -LiteralPath $path -Force | ForEach-Object { Remove-Robust $_.FullName }
        try { Remove-Item -LiteralPath $path -Force -ErrorAction Stop } catch { }  # stays if a renamed file is left inside
    } elseif (Test-Path -LiteralPath $path) {
        if ($path -like '*.locked-old') { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue; return }
        try { Remove-Item -LiteralPath $path -Force -ErrorAction Stop } catch { Move-LockedAside $path }
    }
}
function Copy-Robust([string]$from, [string]$to) {
    if (Test-Path -LiteralPath $from -PathType Container) {
        if (-not (Test-Path -LiteralPath $to)) { New-Item -ItemType Directory $to | Out-Null }
        Get-ChildItem -LiteralPath $from -Force | ForEach-Object { Copy-Robust $_.FullName (Join-Path $to $_.Name) }
    } else {
        try { Copy-Item -LiteralPath $from $to -Force -ErrorAction Stop }
        catch {
            if (-not (Test-Path -LiteralPath $to)) { throw }
            Move-LockedAside $to
            Copy-Item -LiteralPath $from $to -Force
        }
    }
}
function Remove-LockedLeftovers {
    Get-ChildItem $app -Recurse -Force -Filter *.locked-old -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\(runtime|runtime_local|media|logs|\.previous)\\' } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
}

function Get-RuntimeMarker {
    $marker = Join-Path $app 'runtime\OFFICIAL-RUNTIME.txt'
    if (Test-Path $marker) { return (Get-Content $marker -TotalCount 1).Trim() }
    return $null
}

function Sync-OfficialRuntime([string]$base, [string]$work) {
    # runtime\ and runtime_local\amd, runtime_local\intel from the official package of
    # the same version. Only new or changed files are written; the files they replace
    # are kept in .previous\runtime-<old version>.
    $done = Get-RuntimeMarker
    if ($done -eq "$base $OfficialFlavor") { Write-Log "Runtimes already match the official $base package."; return $null }

    $tag = "v$base"
    try { $official = Invoke-RestMethod -Uri "https://api.github.com/repos/$OfficialRepository/releases/tags/$tag" -Headers $headers }
    catch { Write-Log "No official release $tag in $OfficialRepository yet; runtimes left as they are."; return $null }
    $zipName = "Veyra-$base-$OfficialFlavor-win64-portable.zip"
    $zip = $official.assets | Where-Object { $_.name -eq $zipName } | Select-Object -First 1
    $sums = $official.assets | Where-Object { $_.name -eq 'SHA256SUMS.txt' } | Select-Object -First 1
    if (-not $zip -or -not $sums) { Write-Log "Official $tag has no $zipName or SHA256SUMS.txt; runtimes left as they are."; return $null }

    $expected = Get-Checksum $sums.browser_download_url $zipName
    if ($OfficialZip -and (Split-Path $OfficialZip -Leaf) -eq $zipName) {
        $zipPath = $OfficialZip
        Write-Log "Using the official $zipName already downloaded to $OfficialZip."
    } else {
        $zipPath = Join-Path $work $zipName
        Write-Log "Downloading the official $zipName ($([math]::Round($zip.size / 1MB)) MB) for its GPU runtimes ..."
        Invoke-WebRequest -UseBasicParsing -Uri $zip.browser_download_url -OutFile $zipPath -Headers @{ 'User-Agent' = 'Veyra-Fork-Updater' }
    }
    $actual = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) { throw "Checksum mismatch for the official $zipName; runtimes left as they are." }
    $changed = Copy-RuntimeFromZip $zipPath $done
    Set-Content -LiteralPath (Join-Path $app 'runtime\OFFICIAL-RUNTIME.txt') -Value "$base $OfficialFlavor`r`nFrom $($zip.browser_download_url)`r`nSHA-256 $expected" -Encoding ascii
    return $changed
}

function Copy-RuntimeFromZip([string]$zipPath, [string]$done) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
    $changed = @()
    try {
        # Package layouts differ between versions (versions\<v>\, app\, ...): the
        # runtime folder is found from one of its files.
        $anchor = $archive.Entries | Where-Object { $_.FullName -match '(^|/)runtime/(experimental|nvidia-vfg)/[^/]+\.dll$' } | Select-Object -First 1
        if (-not $anchor) { throw "No runtime folder found in $(Split-Path $zipPath -Leaf)." }
        $prefix = [regex]::Match($anchor.FullName, '^(.*?)runtime/').Groups[1].Value
        $old = 'unknown'; if ($done) { $old = ($done -split ' ')[0] }
        $backup = Join-Path $app ".previous\runtime-$old"
        $sha = [Security.Cryptography.SHA256]::Create()
        foreach ($entry in $archive.Entries) {
            if (-not $entry.FullName.StartsWith($prefix) -or $entry.FullName.EndsWith('/')) { continue }
            $rel = $entry.FullName.Substring($prefix.Length)
            if ($rel -notmatch '^(runtime/|runtime_local/amd/|runtime_local/intel/)') { continue }
            $dest = Join-Path $app ($rel -replace '/', '\')
            $ms = New-Object IO.MemoryStream
            $s = $entry.Open(); try { $s.CopyTo($ms) } finally { $s.Dispose() }
            $bytes = $ms.ToArray()
            if (Test-Path -LiteralPath $dest) {
                $have = [IO.File]::ReadAllBytes($dest)
                if ($have.Length -eq $bytes.Length -and [BitConverter]::ToString($sha.ComputeHash($have)) -eq [BitConverter]::ToString($sha.ComputeHash($bytes))) { continue }
                $bdest = Join-Path $backup ($rel -replace '/', '\')
                New-Item -ItemType Directory -Force (Split-Path $bdest) | Out-Null
                Copy-Item -LiteralPath $dest $bdest -Force
            }
            New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
            [IO.File]::WriteAllBytes($dest, $bytes)
            $changed += $rel
        }
    } finally { $archive.Dispose() }
    if ($changed) { Write-Log ("Runtimes updated from the official package: " + ($changed -join ', ')) }
    else { Write-Log "Runtimes already identical to the official package." }
    return $changed
}

if ($NotifyTest) { Show-Notification 'Veyra (improved UI)' 'Test notification from Update-Veyra.ps1.'; exit 0 }

$work = $null
try {
    $repoFile = Join-Path $app 'update-repository.txt'
    if (-not (Test-Path $repoFile)) { throw "update-repository.txt is missing; this folder was not built by the fork's workflow." }
    $repo = (Get-Content $repoFile -Raw).Trim()
    if ($repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw "update-repository.txt does not contain owner/repo: '$repo'" }
    $installed = '0.0.0'
    if (Test-Path (Join-Path $app 'VERSION.txt')) { $installed = (Get-Content (Join-Path $app 'VERSION.txt') -Raw).Trim() }
    $state = Get-State
    Remove-LockedLeftovers

    if (-not $Unattended) { Write-Host "Veyra in $app" }
    Write-Log "Installed version: $installed. Checking https://github.com/$repo/releases ..."
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/latest" -Headers $headers
    $latest = $release.tag_name
    $latestKey = Get-VersionKey $latest; $installedKey = Get-VersionKey $installed
    if (-not $latestKey) { throw "The latest release tag '$latest' is not a Veyra version." }
    $updateNeeded = -not ($installedKey -and $latestKey -le $installedKey)

    if ($Unattended) {
        # Upstream ahead of this fork for more than a day and a half: the fork's daily
        # sync could not merge it (conflict) or did not run. Said once per version.
        try {
            $up = Invoke-RestMethod -Uri "https://api.github.com/repos/$OfficialRepository/releases/latest" -Headers $headers
            $upBase = Get-BaseVersion $up.tag_name; $forkBase = Get-BaseVersion $latest
            if ($upBase -and $forkBase -and ([Version]$upBase -gt [Version]$forkBase) -and
                ((Get-Date) - [DateTime]$up.published_at).TotalHours -gt 36 -and $state.upstreamNotified -ne $upBase) {
                Write-Log "Upstream $($up.tag_name) is out, but the fork's latest release is still $latest."
                Show-Notification "Veyra $upBase is out upstream" "The improved-UI fork has no $upBase build yet (the daily merge probably needs a hand). Installed: $installed."
                Set-StateValue $state 'upstreamNotified' $upBase; Save-State $state
            }
        } catch { Write-Log "Upstream check failed: $($_.Exception.Message)" }
    }

    $runtimeDue = $false
    if ($SyncRuntime) {
        $target = Get-BaseVersion $installed; if ($updateNeeded) { $target = Get-BaseVersion $latest }
        $runtimeDue = (Get-RuntimeMarker) -ne "$target $OfficialFlavor"
    }

    if (-not $updateNeeded -and -not $runtimeDue) { Write-Log "Already up to date ($installed)."; exit 0 }

    if (Test-VeyraRunning) {
        if ($Unattended) { Write-Log "Veyra is open; the update ($latest) waits for the next run."; exit 0 }
        throw "Veyra is running from this folder. Close it and run the update again."
    }

    $zip = $null
    if ($updateNeeded) {
        $zip = $release.assets | Where-Object { $_.name -like '*.zip' } | Select-Object -First 1
        $sums = $release.assets | Where-Object { $_.name -eq 'SHA256SUMS.txt' } | Select-Object -First 1
        if (-not $zip -or -not $sums) { throw "Release $latest has no ZIP or SHA256SUMS.txt." }
        if (-not $Unattended) { Write-Host ""; Write-Host "New version: $latest ($([math]::Round($zip.size / 1MB)) MB)  $($release.html_url)" }
        else { Write-Log "New version: $latest ($([math]::Round($zip.size / 1MB)) MB)" }
        if (-not $Yes) {
            Write-Host "Close Veyra if it is open (including one started as administrator)."
            $answer = Read-Host "Install $latest now? (Y/N)"
            if ($answer -notmatch '^[Yy]') { Write-Host 'Cancelled.'; exit 1 }
        }
    }

    $work = Join-Path $env:TEMP ("veyra-update-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $work | Out-Null

    if ($updateNeeded) {
        $zipPath = Join-Path $work $zip.name
        Write-Log "Downloading $($zip.name) ..."
        Invoke-WebRequest -UseBasicParsing -Uri $zip.browser_download_url -OutFile $zipPath -Headers @{ 'User-Agent' = 'Veyra-Fork-Updater' }
        $expected = Get-Checksum $sums.browser_download_url $zip.name
        $actual = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) { throw "Checksum mismatch for $($zip.name): expected $expected, got $actual. Nothing was changed." }
        Write-Log "Checksum OK."

        $extract = Join-Path $work 'x'
        Expand-Archive -Path $zipPath -DestinationPath $extract
        $source = @(Get-ChildItem $extract -Directory)
        if ($source.Count -ne 1 -or -not (Test-Path (Join-Path $source[0].FullName 'veyra_qml_ui.exe'))) { throw 'Unexpected package layout.' }
        $source = $source[0].FullName
        $newItems = @(Get-ChildItem $source -Force | Where-Object { $keep -notcontains $_.Name } | ForEach-Object { $_.Name })

        # Back up the program files about to be replaced.
        $previous = Join-Path $app '.previous'
        if (Test-Path $previous) { Remove-Item $previous -Recurse -Force }
        New-Item -ItemType Directory $previous | Out-Null
        Get-ChildItem $app -Force | Where-Object { $keep -notcontains $_.Name } | ForEach-Object {
            Copy-Item $_.FullName (Join-Path $previous $_.Name) -Recurse -Force
        }
        Set-Content -LiteralPath (Join-Path $previous 'VERSION.txt') -Value $installed -Encoding ascii -NoNewline

        # Remove what the installed release shipped and the new one does not. Its list
        # is .package-files.txt; an install older than that list only loses stale DLLs.
        $listFile = Join-Path $app '.package-files.txt'
        if (Test-Path $listFile) { $oldItems = @(Get-Content $listFile | Where-Object { $_ }) }
        else { $oldItems = @(Get-ChildItem $app -File -Filter *.dll | ForEach-Object { $_.Name }) }
        foreach ($name in $oldItems) {
            if ($keep -contains $name -or $newItems -contains $name -or $name -match '[\\/]|^\.\.?$') { continue }
            $path = Join-Path $app $name
            if (Test-Path -LiteralPath $path) { Remove-Robust $path; Write-Log "Removed $name (no longer in the package)." }
        }

        # Folders are emptied first so files removed upstream do not linger. A file
        # another program has loaded (browsers load virtualcam\veyra-virtualcam64.dll
        # while listing cameras) cannot be deleted or overwritten, but it can be
        # renamed: it is moved aside as *.locked-old and deleted on a later run.
        foreach ($name in $newItems) {
            $dest = Join-Path $app $name
            if (Test-Path -LiteralPath $dest -PathType Container) { Remove-Robust $dest }
        }
        Get-ChildItem $source -Force | Where-Object { $keep -notcontains $_.Name } | ForEach-Object {
            Copy-Robust $_.FullName (Join-Path $app $_.Name)
        }
        Set-Content -LiteralPath $listFile -Value ($newItems -join "`r`n") -Encoding UTF8
        Write-Log "Updated to $latest. Settings, runtime and media folders were kept; the previous version is in .previous." 'Green'
        $installed = $latest.TrimStart('v')
    }

    $runtimeChanged = $null
    if ($runtimeDue) {
        try { $runtimeChanged = Sync-OfficialRuntime (Get-BaseVersion $installed) $work }
        catch {
            Write-Log "Runtime sync failed: $($_.Exception.Message)" 'Yellow'
            if ($Unattended) { Show-Notification 'Veyra runtime sync failed' $_.Exception.Message }
        }
    }

    if ($Unattended -and ($updateNeeded -or $runtimeChanged)) {
        $body = "Installed $installed."
        if ($runtimeChanged) { $body += " GPU runtimes updated ($(@($runtimeChanged).Count) files) from the official package." }
        Show-Notification 'Veyra (improved UI) updated' $body
    }
} catch {
    Write-Log "Update failed: $($_.Exception.Message)" 'Red'
    Write-Log ("  at " + (($_.ScriptStackTrace -split "`r?`n") -join ' <- '))
    if ($Unattended) { Show-Notification 'Veyra update failed' $_.Exception.Message }
    exit 1
} finally {
    if ($work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
}
