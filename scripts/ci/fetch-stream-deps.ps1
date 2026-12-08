<#
  CI staging for the features the official build compiles in and a plain CI build
  leaves out (all pins come from this repository's lock files):

    - RIFE / VFG Performance: ONNX Runtime DirectML + DirectML NuGet headers
      (docs/RIFE_DIRECTML.md) -> <Out>\ort-dml\{ort,dml}
    - Moonlight: moonlight-common-c + enet + nanors at scripts/moonlight/dependency-lock.json
      -> <Out>\moonlight-common-c
    - PS5 Remote Play: chiaki-ng at scripts/remoteplay/dependency-lock.json with
      recursive submodules, a clean copy (verification) and a stage with the
      reviewed patches applied, as scripts/remoteplay/build-native.ps1 does
      -> <Out>\chiaki-clean, <Out>\chiaki-stage

  Writes the paths to $env:GITHUB_ENV when it is set.
#>
param(
    [Parameter(Mandatory)][string]$VeyraRoot,
    [Parameter(Mandatory)][string]$Out
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$VeyraRoot = (Resolve-Path $VeyraRoot).Path
New-Item -ItemType Directory -Force $Out | Out-Null

function Invoke-Git {
    & git @args
    if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed ($LASTEXITCODE)" }
}

function Get-PinnedCheckout([string]$url, [string]$commit, [string]$dir) {
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Invoke-Git init -q $dir
    Invoke-Git -C $dir remote add origin $url
    Invoke-Git -C $dir fetch -q --depth 1 origin $commit
    Invoke-Git -C $dir -c advice.detachedHead=false checkout -q FETCH_HEAD
    # Submodules at the gitlinks recorded in the pinned tree (the verify scripts compare them with the locks).
    Invoke-Git -C $dir -c protocol.file.allow=always submodule update -q --init --recursive --depth 1
    $head = (& git -C $dir rev-parse HEAD).Trim()
    if ($head -ne $commit) { throw "$url checked out $head, expected $commit" }
}

# --- ONNX Runtime DirectML + DirectML headers --------------------------------
$nuget = @(
    @{ id = 'microsoft.ml.onnxruntime.directml'; version = '1.24.4'; sha256 = '57e9f11b73437bef7a309496135d4c1f96b1a8e9ddba60013fa27bfc1d788681'; dest = 'ort' },
    @{ id = 'microsoft.ai.directml'; version = '1.15.4'; sha256 = '4e7cb7ddce8cf837a7a75dc029209b520ca0101470fcdf275c1f49736a3615b9'; dest = 'dml' }
)
Add-Type -AssemblyName System.IO.Compression.FileSystem
$ortRoot = Join-Path $Out 'ort-dml'
foreach ($p in $nuget) {
    $file = Join-Path $Out "$($p.id).$($p.version).nupkg"
    Invoke-WebRequest -UseBasicParsing "https://api.nuget.org/v3-flatcontainer/$($p.id)/$($p.version)/$($p.id).$($p.version).nupkg" -OutFile $file
    $hash = (Get-FileHash $file -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $p.sha256) { throw "$($p.id) $($p.version): SHA-256 $hash, expected $($p.sha256)" }
    # Headers only: the runtime DLLs are downloaded by the app (runtime/rife, runtime/vfg-dml).
    $dest = Join-Path $ortRoot $p.dest
    $zip = [IO.Compression.ZipFile]::OpenRead($file)
    try {
        foreach ($e in $zip.Entries) {
            if ($e.FullName -notmatch '^(build/native/include|include)/.+\.h$') { continue }
            $target = Join-Path $dest ($e.FullName -replace '/', '\')
            New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $target, $true)
        }
    } finally { $zip.Dispose() }
    Remove-Item $file
}
foreach ($h in 'ort\build\native\include\dml_provider_factory.h', 'dml\include\DirectML.h') {
    if (-not (Test-Path (Join-Path $ortRoot $h))) { throw "$h missing after extraction" }
}

# --- moonlight-common-c ------------------------------------------------------
$ml = (Get-Content (Join-Path $VeyraRoot 'scripts/moonlight/dependency-lock.json') -Raw | ConvertFrom-Json).moonlight_common_c
$mlDir = Join-Path $Out 'moonlight-common-c'
Get-PinnedCheckout $ml.repository $ml.commit $mlDir
foreach ($name in $ml.submodules.PSObject.Properties.Name) {
    $want = $ml.submodules.$name.commit
    $have = (& git -C (Join-Path $mlDir $name) rev-parse HEAD).Trim()
    if ($have -ne $want) { throw "moonlight-common-c submodule $name is at $have, the lock pins $want" }
}

# --- chiaki-ng: clean verification checkout + patched stage --------------------
$rp = Get-Content (Join-Path $VeyraRoot 'scripts/remoteplay/dependency-lock.json') -Raw | ConvertFrom-Json
$clean = Join-Path $Out 'chiaki-clean'
$stage = Join-Path $Out 'chiaki-stage'
Get-PinnedCheckout $rp.chiaki_repository $rp.chiaki_commit $clean
Get-PinnedCheckout $rp.chiaki_repository $rp.chiaki_commit $stage
# Same order as scripts/remoteplay/build-native.ps1 and verify-chiaki-stage.py.
$patches = [regex]::Matches((Get-Content (Join-Path $VeyraRoot 'scripts/remoteplay/verify-chiaki-stage.py') -Raw), '"(\d{4}-chiaki-[^"]+\.patch)"') | ForEach-Object { $_.Groups[1].Value }
if (-not $patches) { throw 'No patch list found in verify-chiaki-stage.py' }
foreach ($name in $patches) {
    $patch = Join-Path $VeyraRoot "scripts/remoteplay/patches/$name"
    Invoke-Git -C $stage apply --check $patch
    Invoke-Git -C $stage apply $patch
    Write-Host "Applied $name"
}
& python (Join-Path $VeyraRoot 'scripts/remoteplay/verify-chiaki-stage.py') --stage $stage --clean $clean
if ($LASTEXITCODE -ne 0) { throw 'verify-chiaki-stage.py failed' }

if ($env:GITHUB_ENV) {
    "VEYRA_ORT_DML_ROOT=$($ortRoot -replace '\\', '/')" >> $env:GITHUB_ENV
    "VEYRA_MOONLIGHT_SOURCE_DIR=$($mlDir -replace '\\', '/')" >> $env:GITHUB_ENV
    "VEYRA_RP_CHIAKI_SOURCE_DIR=$($stage -replace '\\', '/')" >> $env:GITHUB_ENV
    "VEYRA_RP_CHIAKI_VERIFY_DIR=$($clean -replace '\\', '/')" >> $env:GITHUB_ENV
}
Write-Host "Staged: $ortRoot, $mlDir, $stage (verified against $clean)"
