<#
.SYNOPSIS
  One-step setup for a fresh copy: downloads Real-ESRGAN and the face models, installs the Python
  packages, and checks that everything runs. Safe to run again; finished steps are skipped.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\setup.ps1
  powershell -ExecutionPolicy Bypass -File .\setup.ps1 -Shortcuts -Menu   # also add shortcuts and right-click menu
  powershell -ExecutionPolicy Bypass -File .\setup.ps1 -NoFaces           # upscaling only (about 43 MB)
#>
[CmdletBinding()]
param(
    [switch]$NoFaces,     # skip face restoration (about 325 MB of models plus Python packages)
    [switch]$Shortcuts,   # run install-shortcuts.ps1 afterwards
    [switch]$Menu         # run install-menu.ps1 afterwards
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'        # Windows PowerShell downloads are very slow with it on
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$root = $PSScriptRoot

# Download to a temporary name, verify, then move into place - so a broken download never looks finished.
function Get-Checked([string]$Url, [string]$Dest, [string]$Sha256) {
    if ((Test-Path -LiteralPath $Dest) -and (Get-FileHash -LiteralPath $Dest).Hash -eq $Sha256) {
        Write-Host "  already there: $(Split-Path $Dest -Leaf)"; return
    }
    New-Item -ItemType Directory -Force (Split-Path $Dest) | Out-Null
    $part = "$Dest.part"
    Write-Host "  downloading $(Split-Path $Dest -Leaf) ..."
    try {
        Invoke-WebRequest -Uri $Url -OutFile $part -UseBasicParsing
        $got = (Get-FileHash -LiteralPath $part).Hash
        if ($got -ne $Sha256) { throw "Checksum mismatch for $Url`n  expected $Sha256`n  got      $got" }
        Move-Item -LiteralPath $part -Destination $Dest -Force
    } finally { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }
}

# ---------- 1. Real-ESRGAN ----------
Write-Host 'Real-ESRGAN' -ForegroundColor Cyan
$esrDir = Join-Path $root 'realesrgan'
$esrExe = Join-Path $esrDir 'realesrgan-ncnn-vulkan.exe'
if ((Test-Path $esrExe) -and (Test-Path (Join-Path $esrDir 'models\realesrgan-x4plus.bin'))) {
    Write-Host '  already installed'
} else {
    $zip = Join-Path ([IO.Path]::GetTempPath()) 'photoupscaler-realesrgan.zip'
    Get-Checked 'https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesrgan-ncnn-vulkan-20220424-windows.zip' `
        $zip 'ABC02804E17982A3BE33675E4D471E91EA374E65B70167ABC09E31ACB412802D'
    Expand-Archive -LiteralPath $zip -DestinationPath $esrDir -Force
    Remove-Item -LiteralPath $zip -Force
}

# ---------- 2. Face restoration ----------
if ($NoFaces) {
    Write-Host 'Face restoration: skipped (-NoFaces)' -ForegroundColor DarkYellow
} else {
    Write-Host 'Face restoration models' -ForegroundColor Cyan
    $base = 'https://github.com/facefusion/facefusion-assets/releases/download'
    $models = Join-Path $root 'faces\models'
    Get-Checked "$base/models-3.4.0/yunet_2023_mar.onnx" (Join-Path $models 'yunet_2023_mar.onnx') '490D79BC15C0E958D91C999C566C6A338B310EAD96E0274DD004E59DD6ABECB9'
    Get-Checked "$base/models-3.0.0/gfpgan_1.4.onnx"     (Join-Path $models 'gfpgan_1.4.onnx')     'ACCC4757B26BDB89B32B4D3500D4F79C9DFF97C1DD7C7104BF9DCB95E3311385'

    Write-Host 'Python packages' -ForegroundColor Cyan
    $venvPy = Join-Path $root 'faces\.venv\Scripts\python.exe'
    if (-not (Test-Path $venvPy)) {
        # Find Python 3.12+ (the Microsoft Store placeholder "python" fails this test, which is what we want).
        $python = $null
        foreach ($c in @(@('py', '-3'), @('python'))) {
            if (-not (Get-Command $c[0] -ErrorAction SilentlyContinue)) { continue }
            $pre = @($c | Select-Object -Skip 1)
            try { & $c[0] @pre -c 'import sys; sys.exit(0 if sys.version_info >= (3, 12) else 1)' 2>&1 | Out-Null } catch { continue }
            if ($LASTEXITCODE -eq 0) { $python = $c; break }
        }
        if (-not $python) { throw "Python 3.12 or newer is needed for face restoration. Install it (winget install Python.Python.3.14) and run setup again, or use -NoFaces." }
        $pre = @($python | Select-Object -Skip 1)
        & $python[0] @pre -m venv (Join-Path $root 'faces\.venv')
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python environment.' }
    }
    & $venvPy -m pip install --disable-pip-version-check --quiet numpy==2.5.5 opencv-python-headless==5.1.0.95 onnxruntime-directml==1.24.4
    if ($LASTEXITCODE -ne 0) { throw 'Installing the Python packages failed (see messages above).' }
    & $venvPy -c "import cv2, numpy, onnxruntime as ort; print('  packages ok; GPU (DirectML) available:', 'DmlExecutionProvider' in ort.get_available_providers())"
    if ($LASTEXITCODE -ne 0) { throw 'The Python packages installed but do not load.' }
}

# ---------- 3. Check it runs ----------
Write-Host 'Test upscale' -ForegroundColor Cyan
$test = Join-Path ([IO.Path]::GetTempPath()) ('photoupscaler-setup-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $test | Out-Null
try {
    Copy-Item (Join-Path $esrDir 'input.jpg') $test
    & (Join-Path $root 'upscale.ps1') (Join-Path $test 'input.jpg') | Out-Null
    if (-not (Test-Path (Join-Path $test 'upscaled\input_x4.png'))) { throw 'The test upscale produced no output. A graphics card with Vulkan support and current drivers is required.' }
    Write-Host '  works'
} finally { Remove-Item $test -Recurse -Force -ErrorAction SilentlyContinue }

if ($Shortcuts) { & (Join-Path $root 'install-shortcuts.ps1') }
if ($Menu)      { & (Join-Path $root 'install-menu.ps1') }

Write-Host 'Setup complete.' -ForegroundColor Green
if (-not $Shortcuts) { Write-Host 'Start the window with gui.ps1, or run install-shortcuts.ps1 for desktop and Start menu icons.' }
