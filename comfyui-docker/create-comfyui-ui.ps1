param(
    [Parameter(Mandatory = $true)]
    [string]$ContainerName,

    [Parameter(Mandatory = $true)]
    [int]$HostPort,

    [Parameter(Mandatory = $true)]
    [string]$ModelHostPath,

    [Parameter(Mandatory = $true)]
    [string]$OutputHostPath,

    [string]$ImageName = "codex-comfyui:latest"
)

$ErrorActionPreference = "Stop"
$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"
$projectDir = Split-Path -Parent $MyInvocation.MyCommand.Path

function Join-ProcessArguments {
    param([string[]]$Arguments = @())

    $quoted = foreach ($arg in $Arguments) {
        if ($null -eq $arg) { '""'; continue }
        if ($arg -notmatch '[\s"]') { $arg; continue }
        $escaped = $arg -replace '(\\*)"', '$1$1\"'
        $escaped = $escaped -replace '(\\+)$', '$1$1'
        '"' + $escaped + '"'
    }
    return ($quoted -join ' ')
}

function Invoke-ProcessCapture {
    param(
        [Parameter(Mandatory)] [string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = ''
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.Arguments = Join-ProcessArguments -Arguments $Arguments
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        $psi.WorkingDirectory = $WorkingDirectory
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    $null = $process.Start()
    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    $parts = @($stdout, $stderr) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Output   = (($parts -join [Environment]::NewLine).Trim())
    }
}

function Invoke-DockerStrict {
    param([string[]]$Arguments)
    $result = Invoke-ProcessCapture -FilePath $docker -Arguments $Arguments
    if ($result.ExitCode -ne 0) {
        $message = if ($result.Output) { $result.Output } else { "docker exited with code $($result.ExitCode)" }
        throw $message
    }
    return $result.Output
}

function Test-ImageExists {
    param([string]$Name)
    $result = Invoke-ProcessCapture -FilePath $docker -Arguments @('image', 'inspect', $Name)
    return ($result.ExitCode -eq 0)
}

function Wait-ComfyUiReady {
    param([int]$Port,[int]$TimeoutSeconds = 180)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Seconds 3
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/system_stats" -TimeoutSec 15
            if ($response.StatusCode -eq 200) { return }
        } catch {}
    } while ((Get-Date) -lt $deadline)
    throw "ComfyUI on port $Port did not become ready in time."
}

function Get-ModelSearchCandidates {
    param(
        [string]$RootPath,
        [int]$MaxDepth = 6
    )

    $resolvedRoot = (Resolve-Path $RootPath).Path
    $queue = New-Object System.Collections.Generic.Queue[object]
    $seen = @{}
    $results = New-Object System.Collections.Generic.List[string]
    $queue.Enqueue([pscustomobject]@{ Path = $resolvedRoot; Depth = 0 })

    while ($queue.Count -gt 0) {
        $item = $queue.Dequeue()
        if ($seen.ContainsKey($item.Path)) { continue }
        $seen[$item.Path] = $true
        [void]$results.Add($item.Path)

        if ($item.Depth -ge $MaxDepth) { continue }
        $children = Get-ChildItem -Path $item.Path -Directory -ErrorAction SilentlyContinue
        foreach ($child in $children) {
            if ($child.Name -in @('.git', '__pycache__', 'blobs')) { continue }
            $queue.Enqueue([pscustomobject]@{ Path = $child.FullName; Depth = ($item.Depth + 1) })
        }
    }

    return $results
}

function Resolve-ComfyModelPath {
    param([string]$RootPath)

    $candidates = Get-ModelSearchCandidates -RootPath $RootPath -MaxDepth 6
    foreach ($candidate in $candidates) {
        $hasModelIndex = Test-Path (Join-Path $candidate 'model_index.json')
        $hasConfig = Test-Path (Join-Path $candidate 'config.json')
        $hasTransformer = (Test-Path (Join-Path $candidate 'transformer')) -or (Test-Path (Join-Path $candidate 'unet'))
        $hasText = (Test-Path (Join-Path $candidate 'text_encoder')) -or (Test-Path (Join-Path $candidate 'text_encoders')) -or (Test-Path (Join-Path $candidate 'clip'))
        $hasVae = Test-Path (Join-Path $candidate 'vae')
        $hasWeights = (Get-ChildItem -Path $candidate -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.safetensors', '.ckpt', '.pt', '.bin' })
        $looksValid = $hasModelIndex -or ($hasTransformer -and ($hasText -or $hasVae)) -or ($hasConfig -and ($hasTransformer -or $hasVae)) -or $hasWeights
        if (-not $looksValid) { continue }

        $displayName = Split-Path $candidate -Leaf
        $hostMountPath = $candidate
        $containerBasePath = "/models/external/$displayName"
        $parent = Split-Path $candidate -Parent
        if ((Split-Path $parent -Leaf) -eq 'snapshots') {
            $displayName = Split-Path (Split-Path $parent -Parent) -Leaf
            $hostMountPath = Split-Path $parent -Parent
            $snapshotName = Split-Path $candidate -Leaf
            $containerBasePath = "/models/external/$displayName/snapshots/$snapshotName"
        }

        return [pscustomobject]@{
            ResolvedPath       = $candidate
            HostMountPath      = $hostMountPath
            DisplayName        = $displayName
            ContainerBasePath  = $containerBasePath
        }
    }

    throw "No ComfyUI-compatible image model folder was found under: $RootPath"
}

function New-ExtraModelPathsContent {
    param(
        [string]$ResolvedModelPath,
        [string]$ContainerModelRoot
    )

    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add('external_models:')
    [void]$lines.Add("    base_path: $ContainerModelRoot")

    $hasAny = $false
    $rootFiles = Get-ChildItem -Path $ResolvedModelPath -File -ErrorAction SilentlyContinue
    if ($rootFiles | Where-Object { $_.Extension -in '.safetensors', '.ckpt', '.pt', '.bin' }) {
        [void]$lines.Add('    checkpoints: .')
        [void]$lines.Add('    configs: .')
        $hasAny = $true
    }

    if (Test-Path (Join-Path $ResolvedModelPath 'transformer')) {
        [void]$lines.Add('    diffusion_models: transformer')
        $hasAny = $true
    } elseif (Test-Path (Join-Path $ResolvedModelPath 'unet')) {
        [void]$lines.Add('    diffusion_models: unet')
        $hasAny = $true
    }

    if (Test-Path (Join-Path $ResolvedModelPath 'vae')) {
        [void]$lines.Add('    vae: vae')
        $hasAny = $true
    }

    if (Test-Path (Join-Path $ResolvedModelPath 'text_encoder')) {
        [void]$lines.Add('    text_encoders: text_encoder')
        $hasAny = $true
    } elseif (Test-Path (Join-Path $ResolvedModelPath 'text_encoders')) {
        [void]$lines.Add('    text_encoders: text_encoders')
        $hasAny = $true
    } elseif (Test-Path (Join-Path $ResolvedModelPath 'clip')) {
        [void]$lines.Add('    text_encoders: clip')
        $hasAny = $true
    }

    if (Test-Path (Join-Path $ResolvedModelPath 'loras')) {
        [void]$lines.Add('    loras: loras')
        $hasAny = $true
    }

    if (-not $hasAny) {
        [void]$lines.Add('    checkpoints: .')
        [void]$lines.Add('    configs: .')
    }

    return ($lines -join [Environment]::NewLine)
}

if (-not (Test-Path $docker)) {
    throw "Docker CLI not found: $docker"
}
if (-not (Test-Path $ModelHostPath)) {
    throw "Model path not found: $ModelHostPath"
}

Invoke-DockerStrict -Arguments @('info', '--format', '{{.ServerVersion}}') | Out-Null

$portInUse = Get-NetTCPConnection -State Listen -LocalPort $HostPort -ErrorAction SilentlyContinue
if ($portInUse) {
    throw "Host port $HostPort is already in use."
}

if (-not (Test-ImageExists -Name $ImageName)) {
    Invoke-DockerStrict -Arguments @('build', '-t', $ImageName, $projectDir) | Out-Null
}

$resolvedModel = Resolve-ComfyModelPath -RootPath $ModelHostPath
$workspacePath = $OutputHostPath
$extraModelFile = Join-Path $workspacePath 'extra_model_paths.yaml'
$notesFile = Join-Path $workspacePath 'MODEL_README.txt'
New-Item -ItemType Directory -Path $workspacePath -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $workspacePath 'input') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $workspacePath 'output') -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $workspacePath 'user') -Force | Out-Null

$extraModelContent = New-ExtraModelPathsContent -ResolvedModelPath $resolvedModel.ResolvedPath -ContainerModelRoot $resolvedModel.ContainerBasePath
Set-Content -Path $extraModelFile -Value $extraModelContent -Encoding UTF8

$notes = @(
    "Selected model path: $ModelHostPath",
    "Resolved model path: $($resolvedModel.ResolvedPath)",
    "Mounted host path: $($resolvedModel.HostMountPath)",
    "Container model root: $($resolvedModel.ContainerBasePath)",
    "If the model does not appear in the default nodes, you may need a workflow or custom nodes compatible with this model family.",
    "This frontend is the default diffusers frontend in this toolkit from now on."
)
Set-Content -Path $notesFile -Value $notes -Encoding UTF8

& $docker rm -f $ContainerName 2>$null | Out-Null

Invoke-DockerStrict -Arguments @(
    'run', '-d',
    '--name', $ContainerName,
    '--restart', 'unless-stopped',
    '--gpus', 'all',
    '--ipc=host',
    '-p', "${HostPort}:8188",
    '-v', "${resolvedModel.HostMountPath}:/models/external/$($resolvedModel.DisplayName):ro",
    '-v', "${workspacePath}:/workspace",
    '-v', "${extraModelFile}:/app/ComfyUI/extra_model_paths.yaml:ro",
    $ImageName
) | Out-Null

Wait-ComfyUiReady -Port $HostPort -TimeoutSeconds 180

Write-Host ""
Write-Host "ComfyUI container created: $ContainerName"
Write-Host "Open: http://127.0.0.1:$HostPort"
Write-Host "Workspace: $workspacePath"
Write-Host "Resolved model: $($resolvedModel.ResolvedPath)"
Write-Host "Model config: $extraModelFile"
