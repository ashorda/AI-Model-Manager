param()

$ErrorActionPreference = "Stop"

$installerRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$projectRoot = Split-Path -Parent $installerRoot
$issPath = Join-Path $installerRoot "ModelControlCenter.iss"
$distDir = Join-Path $projectRoot "dist"
$appExe = Join-Path $projectRoot "ModelControlCenter\ModelControlCenter.exe"
$appBundleRoot = Join-Path $projectRoot "ModelControlCenter"
$portableRoot = Join-Path $projectRoot "ModelControlCenter-Portable"
$isccCandidates = @(
    "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
    "C:\Program Files\Inno Setup 6\ISCC.exe",
    (Join-Path $env:LocalAppData "Programs\Inno Setup 6\ISCC.exe")
)

function Get-IsccPath {
    foreach ($candidate in $isccCandidates) {
        if (Test-Path $candidate) { return $candidate }
    }
    $cmd = Get-Command iscc.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Ensure-InnoSetup {
    $path = Get-IsccPath
    if ($path) { return $path }

    Write-Host "Inno Setup not found. Trying to install it..."

    $choco = Get-Command choco.exe -ErrorAction SilentlyContinue
    if ($choco) {
        & $choco.Source install innosetup -y
        $path = Get-IsccPath
        if ($path) { return $path }
    }

    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($winget) {
        & $winget.Source install -e --id JRSoftware.InnoSetup --accept-package-agreements --accept-source-agreements
        $path = Get-IsccPath
        if ($path) { return $path }
    }

    throw "Unable to install Inno Setup automatically. Please install it manually and run this script again."
}

function Sync-RuntimeAssets {
    $runtimeDirs = @('comfyui-docker', 'vllm-openwebui')
    foreach ($dirName in $runtimeDirs) {
        $sourceDir = Join-Path $projectRoot $dirName
        if (-not (Test-Path $sourceDir)) { continue }

        foreach ($targetRoot in @($appBundleRoot, $portableRoot)) {
            if (-not (Test-Path $targetRoot)) {
                New-Item -ItemType Directory -Path $targetRoot -Force | Out-Null
            }

            $targetDir = Join-Path $targetRoot $dirName
            if (Test-Path $targetDir) {
                Remove-Item -Path $targetDir -Recurse -Force
            }
            Copy-Item -Path $sourceDir -Destination $targetRoot -Recurse -Force
        }
    }
}

if (-not (Test-Path $appExe)) {
    throw "App EXE not found: $appExe"
}

if (-not (Test-Path $distDir)) {
    New-Item -ItemType Directory -Path $distDir -Force | Out-Null
}

Sync-RuntimeAssets

$iscc = Ensure-InnoSetup
Write-Host "Using Inno Setup: $iscc"
& $iscc $issPath
if ($LASTEXITCODE -ne 0) {
    throw "Installer build failed."
}

Write-Host ("Installer created: " + (Join-Path $distDir "ModelControlCenter-Setup.exe"))
