<#
  Two more pieces of the official package that a plain CI build leaves out:

    - AMD optical flow (VEYRA_HAS_AMD_OF, the "AMD 光流" motion source): no FidelityFX
      SDK release ships ffx_opticalflow_x64.lib, so it is built from the SDK 1.1.4
      source exactly as docs/HISTORY.md records: /WX off, static CRT, targets
      ffx_opticalflow_x64 + ffx_backend_dx12_x64, libraries written to <sdk>/bin/ffx_sdk.
      Result: <VeyraRoot>/third_party_local/amd/FidelityFX-SDK/sdk/{bin/ffx_sdk,include}
      (VEYRA_FIDELITYFX_ROOT's default).
    - VB-Audio VB-CABLE Pack46, embedded for the capture panel's optional virtual
      speaker (VEYRA_VB_CABLE_PACKAGE): the original ZIP from vb-audio.com, checked
      against the SHA-256 CMakeLists.txt pins.

  Writes VEYRA_VB_CABLE_PACKAGE to $env:GITHUB_ENV when it is set.
#>
param(
    [Parameter(Mandatory)][string]$VeyraRoot,
    [Parameter(Mandatory)][string]$Work
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$VeyraRoot = (Resolve-Path $VeyraRoot).Path
New-Item -ItemType Directory -Force $Work | Out-Null

function Invoke-Native {
    & $args[0] @($args | Select-Object -Skip 1)
    if ($LASTEXITCODE -ne 0) { throw "$($args -join ' ') failed ($LASTEXITCODE)" }
}

# --- FidelityFX SDK 1.1.4 optical flow -------------------------------------------
$ffxCommit = 'c6efa6bf7f2027b3ec94f28578bb5965eabb9e55'   # tag v1.1.4
$src = Join-Path $Work 'FidelityFX-SDK-1.1.4'
if (Test-Path $src) { Remove-Item $src -Recurse -Force }
Invoke-Native git init -q $src
Invoke-Native git -C $src remote add origin https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK.git
Invoke-Native git -C $src config core.sparseCheckout true
Set-Content (Join-Path $src '.git/info/sparse-checkout') 'sdk/' -Encoding ascii
Invoke-Native git -C $src fetch -q --depth 1 --filter=blob:none origin $ffxCommit
Invoke-Native git -C $src -c advice.detachedHead=false checkout -q FETCH_HEAD
$sdk = Join-Path $src 'sdk'
if (-not (Test-Path (Join-Path $sdk 'src/components/opticalflow'))) { throw 'FidelityFX 1.1.4: src/components/opticalflow missing' }

# The SDK hard-codes /WX; newer MSVC warnings would fail it (docs/HISTORY.md, step 2).
Get-ChildItem $sdk -Recurse -Filter CMakeLists.txt | ForEach-Object {
    $text = [IO.File]::ReadAllText($_.FullName)
    $new = [regex]::Replace($text, '/WX(?![-\w])', '/WX-')
    if ($new -ne $text) { [IO.File]::WriteAllText($_.FullName, $new); Write-Host "/WX -> /WX- in $($_.FullName.Substring($sdk.Length + 1))" }
}

$build = Join-Path $Work 'ffx-build'
Invoke-Native cmake -S $sdk -B $build -G 'Visual Studio 17 2022' -A x64 `
    -DFFX_API_BACKEND=DX12_X64 -DFFX_OF=ON -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded
Invoke-Native cmake --build $build --config Release --parallel --target ffx_opticalflow_x64 ffx_backend_dx12_x64

# The SDK writes its libraries into the source tree, not the build tree (step 5).
$libs = Join-Path $sdk 'bin/ffx_sdk'
$dest = Join-Path $VeyraRoot 'third_party_local/amd/FidelityFX-SDK/sdk'
New-Item -ItemType Directory -Force (Join-Path $dest 'bin/ffx_sdk') | Out-Null
foreach ($lib in 'ffx_opticalflow_x64.lib', 'ffx_backend_dx12_x64.lib') {
    $file = Get-ChildItem $libs -Filter $lib -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $file) { throw "$lib was not built (looked in ${libs}: $((Get-ChildItem $libs -ErrorAction SilentlyContinue).Name -join ', '))" }
    Copy-Item $file.FullName (Join-Path $dest 'bin/ffx_sdk')
    # Static CRT, or the link fails with LNK2038 (step 3).
    $directives = (& dumpbin /nologo /directives $file.FullName) -join "`n"
    if ($directives -notmatch '(?i)DEFAULTLIB:"?LIBCMT') { throw "$lib is not built with the static CRT" }
}
Copy-Item (Join-Path $sdk 'include') $dest -Recurse -Force
Copy-Item (Join-Path $sdk 'LICENSE.txt') (Join-Path $dest 'LICENSE.txt')
Write-Host "AMD optical flow libraries: $(Join-Path $dest 'bin/ffx_sdk')"

# --- VB-CABLE Pack46 ----------------------------------------------------------------
$vb = Join-Path $Work 'VBCABLE_Driver_Pack46.zip'
Invoke-WebRequest -UseBasicParsing 'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack46.zip' -OutFile $vb
$pin = ([regex]::Match((Get-Content (Join-Path $VeyraRoot 'CMakeLists.txt') -Raw), 'veyra_vb_cable_sha256 STREQUAL "([0-9a-f]{64})"')).Groups[1].Value
$hash = (Get-FileHash $vb -Algorithm SHA256).Hash.ToLowerInvariant()
if (-not $pin -or $hash -ne $pin) { throw "VB-CABLE Pack46: SHA-256 $hash, CMakeLists.txt pins '$pin'" }
if ($env:GITHUB_ENV) { "VEYRA_VB_CABLE_PACKAGE=$($vb -replace '\\', '/')" >> $env:GITHUB_ENV }
Write-Host "VB-CABLE Pack46 verified: $vb"
