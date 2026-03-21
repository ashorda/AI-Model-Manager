$ErrorActionPreference = "Stop"

function Get-Slug {
    param([string]$Text)

    $slug = $Text.ToLower()
    $slug = $slug -replace '[^a-z0-9]+', '-'
    $slug = $slug.Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) {
        $slug = "vllm-model"
    }
    return $slug
}

function Normalize-ModelDisplayName {
    param([string]$Name)

    if ($Name -like 'models--*') {
        return ($Name.Substring(8) -replace '--', '/')
    }
    return $Name
}

function Resolve-VllmModelPath {
    param([string]$Path)

    if (-not (Test-Path $Path)) {
        throw "Model folder not found: $Path"
    }

    $resolvedInputPath = (Resolve-Path $Path).Path
    $candidates = New-Object System.Collections.Generic.List[string]
    [void]$candidates.Add($resolvedInputPath)

    $snapshotRoot = Join-Path $resolvedInputPath "snapshots"
    if (Test-Path $snapshotRoot) {
        Get-ChildItem -Path $snapshotRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            ForEach-Object { [void]$candidates.Add($_.FullName) }
    }

    $seen = @{}
    foreach ($candidate in $candidates) {
        if ($seen.ContainsKey($candidate)) {
            continue
        }
        $seen[$candidate] = $true

        if ((Test-Path (Join-Path $candidate "config.json")) -or (Test-Path (Join-Path $candidate "params.json"))) {
            $displayName = Split-Path $candidate -Leaf
            $parent = Split-Path $candidate -Parent
            if ((Split-Path $parent -Leaf) -eq "snapshots") {
                $displayName = Split-Path (Split-Path $parent -Parent) -Leaf
            }

            return [pscustomobject]@{
                ResolvedPath    = $candidate
                DisplayName     = $displayName
                ServedModelName = Normalize-ModelDisplayName -Name $displayName
            }
        }
    }

    throw "No vLLM-compatible model folder was found under: $Path"
}

function Ensure-UniqueBaseName {
    param(
        [string]$DockerExe,
        [string]$BaseName
    )

    $name = $BaseName
    $index = 2
    while ($true) {
        $existing = & $DockerExe ps -a --format "{{.Names}}" | Where-Object { $_ -eq "$name-vllm" }
        if (-not $existing) {
            return $name
        }
        $name = "$BaseName-$index"
        $index += 1
    }
}

function Get-NextFreePort {
    param([int]$StartPort)

    $port = $StartPort
    while ($true) {
        $inUse = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue
        if (-not $inUse) {
            return $port
        }
        $port += 1
    }
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$templateScript = Join-Path $scriptDir "create-vllm-openwebui.ps1"
$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"

if (-not (Test-Path $templateScript)) {
    throw "Template script not found: $templateScript"
}

if (-not (Test-Path $docker)) {
    throw "Docker CLI not found: $docker"
}

& $docker info --format "{{.ServerVersion}}" | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Docker daemon is not running or Docker Desktop is unavailable."
}

$modelHostPath = Read-Host "Enter vLLM model folder path"
if ([string]::IsNullOrWhiteSpace($modelHostPath)) {
    throw "Model folder path is required."
}

$modelHostPath = $modelHostPath.Trim('"')
$resolvedModel = Resolve-VllmModelPath -Path $modelHostPath

$apiPortText = Read-Host "Enter vLLM API host port"
$apiPort = 0
if (-not [int]::TryParse($apiPortText, [ref]$apiPort)) {
    throw "Invalid API port: $apiPortText"
}

$apiPortInUse = Get-NetTCPConnection -State Listen -LocalPort $apiPort -ErrorAction SilentlyContinue
if ($apiPortInUse) {
    throw "vLLM API host port $apiPort is already in use."
}

$slug = Get-Slug -Text $resolvedModel.ServedModelName
$baseName = Ensure-UniqueBaseName -DockerExe $docker -BaseName $slug

& powershell -ExecutionPolicy Bypass -File $templateScript `
    -BaseName $baseName `
    -ModelHostPath $modelHostPath `
    -ApiPort $apiPort
if ($LASTEXITCODE -ne 0) {
    throw "Failed to create the vLLM backend or refresh the shared Open WebUI container."
}
