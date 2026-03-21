param(
    [string]$Version = ''
)

$ErrorActionPreference = 'Stop'

function Get-ProjectRoot {
    if ($PSScriptRoot) { return $PSScriptRoot }
    return (Split-Path -Parent $MyInvocation.MyCommand.Path)
}

function Get-IsccPath {
    $candidates = @(
        'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
        'C:\Program Files\Inno Setup 6\ISCC.exe',
        (Join-Path $env:LocalAppData 'Programs\Inno Setup 6\ISCC.exe')
    )

    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) { return $candidate }
    }

    $cmd = Get-Command iscc.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Reset-Directory {
    param([Parameter(Mandatory)][string]$Path)

    if (Test-Path $Path) {
        Remove-Item -Path $Path -Recurse -Force
    }
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
}

function Copy-TreeClean {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )

    if (Test-Path $Destination) {
        Remove-Item -Path $Destination -Recurse -Force
    }
    Copy-Item -Path $Source -Destination $Destination -Recurse -Force
}

$projectRoot = Get-ProjectRoot
$distDir = Join-Path $projectRoot 'dist'
$installerDir = Join-Path $projectRoot 'installer'
$bundleRoot = Join-Path $projectRoot 'ModelControlCenter'
$portableRoot = Join-Path $projectRoot 'ModelControlCenter-Portable'
$portableZip = Join-Path $projectRoot 'ModelControlCenter-Portable.zip'
$sourcePs1 = Join-Path $projectRoot 'model-control-center.ps1'
$sourceCore = Join-Path $projectRoot 'model-control-center-core.ps1'
$sourceXaml = Join-Path $projectRoot 'model-control-center.xaml'
$sourceReadme = Join-Path $projectRoot 'PACKAGE-README.txt'
$versionFile = Join-Path $projectRoot 'VERSION'
$rootExe = Join-Path $projectRoot 'model-control-center.exe'
$rootExeConfig = Join-Path $projectRoot 'model-control-center.exe.config'
$bundleExe = Join-Path $bundleRoot 'ModelControlCenter.exe'
$portableExe = Join-Path $portableRoot 'ModelControlCenter.exe'
$issPath = Join-Path $installerDir 'ModelControlCenter.iss'

if (-not (Test-Path $sourcePs1)) { throw "Missing source script: $sourcePs1" }
if (-not (Test-Path $sourceCore)) { throw "Missing source script: $sourceCore" }
if (-not (Test-Path $sourceXaml)) { throw "Missing source XAML: $sourceXaml" }
if (-not (Test-Path $sourceReadme)) { throw "Missing package README: $sourceReadme" }
if (-not (Test-Path $issPath)) { throw "Missing installer script: $issPath" }

if ([string]::IsNullOrWhiteSpace($Version)) {
    if (-not (Test-Path $versionFile)) {
        throw "Missing VERSION file: $versionFile"
    }
    $Version = (Get-Content -Path $versionFile -Raw -Encoding UTF8).Trim()
}

if (-not (Get-Command Invoke-ps2exe -ErrorAction SilentlyContinue)) {
    Import-Module ps2exe -ErrorAction Stop
}

foreach ($dir in @($distDir, $bundleRoot, $portableRoot)) {
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

$iconCandidates = @(
    'C:\Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\WindowsBackup\Assets\WindowsBackup.ico'
)
$iconFile = $iconCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1

Write-Host 'Compiling EXE with ps2exe...'
$compileParams = @{
    inputFile   = $sourcePs1
    outputFile  = $rootExe
    x64         = $true
    STA         = $true
    noConsole   = $true
    DPIAware    = $true
    longPaths   = $true
    title       = 'AI Model Manager'
    description = 'Manage local ComfyUI and vLLM model services on Windows'
    company     = 'Codex'
    product     = 'AI Model Manager'
    version     = $Version
}
if ($iconFile) {
    $compileParams.iconFile = $iconFile
}

Invoke-ps2exe @compileParams
if (-not (Test-Path $rootExeConfig)) {
    throw "Missing generated EXE config: $rootExeConfig"
}

Write-Host 'Preparing bundle directories...'
foreach ($targetRoot in @($bundleRoot, $portableRoot)) {
    foreach ($file in @('ModelControlCenter.exe', 'ModelControlCenter.exe.config', 'model-control-center.ps1', 'model-control-center-core.ps1', 'model-control-center.xaml', 'README.txt')) {
        $targetPath = Join-Path $targetRoot $file
        if (Test-Path $targetPath) {
            Remove-Item -Path $targetPath -Force -ErrorAction SilentlyContinue
        }
    }

    Copy-Item -Path $rootExe -Destination (Join-Path $targetRoot 'ModelControlCenter.exe') -Force
    Copy-Item -Path $rootExeConfig -Destination (Join-Path $targetRoot 'ModelControlCenter.exe.config') -Force
    Copy-Item -Path $sourcePs1 -Destination (Join-Path $targetRoot 'model-control-center.ps1') -Force
    Copy-Item -Path $sourceCore -Destination (Join-Path $targetRoot 'model-control-center-core.ps1') -Force
    Copy-Item -Path $sourceXaml -Destination (Join-Path $targetRoot 'model-control-center.xaml') -Force
    Copy-Item -Path $sourceReadme -Destination (Join-Path $targetRoot 'README.txt') -Force

    foreach ($runtimeDir in @('comfyui-docker', 'vllm-openwebui')) {
        Copy-TreeClean -Source (Join-Path $projectRoot $runtimeDir) -Destination (Join-Path $targetRoot $runtimeDir)
    }

    $dataDir = Join-Path $targetRoot 'data'
    Reset-Directory -Path $dataDir
}

if (Test-Path $portableZip) {
    Remove-Item -Path $portableZip -Force
}

Write-Host 'Creating portable ZIP...'
Compress-Archive -Path (Join-Path $portableRoot '*') -DestinationPath $portableZip -CompressionLevel Optimal

$iscc = Get-IsccPath
if (-not $iscc) {
    throw 'Inno Setup 6 (ISCC.exe) was not found. Please install it and rerun this build script.'
}

Write-Host 'Building installer with Inno Setup...'
& $iscc "/DMyAppVersion=$Version" $issPath
if ($LASTEXITCODE -ne 0) {
    throw 'Installer build failed.'
}

Write-Host 'Build complete.'
Write-Host "Root EXE: $rootExe"
Write-Host "Bundle EXE: $bundleExe"
Write-Host "Portable EXE: $portableExe"
Write-Host "Portable ZIP: $portableZip"
Write-Host ("Installer: " + (Join-Path $distDir 'ModelControlCenter-Setup.exe'))
