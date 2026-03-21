param(
    [Parameter(Mandatory = $true)]
    [string]$BaseName,

    [Parameter(Mandatory = $true)]
    [string]$ModelHostPath,

    [Parameter(Mandatory = $true)]
    [int]$ApiPort,

    [int]$SharedWebUiPort = 3000,
    [string]$SharedWebUiContainer = "open-webui",
    [string]$SharedWebUiImage = "ghcr.io/open-webui/open-webui:main",
    [string]$VllmImage = "vllm/vllm-openai:latest-cu130",
    [string]$ApiKey = "sk-local-vllm",
    [string]$ExtraVllmArgs = ""
)

$ErrorActionPreference = "Stop"
$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"
$sharedNetwork = "codex-vllm-shared"
$appRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
if (-not $appRoot) {
    $appRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
}
$dataRoot = Join-Path $appRoot "data"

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
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        $psi.WorkingDirectory = $WorkingDirectory
    }
    foreach ($arg in $Arguments) {
        [void]$psi.ArgumentList.Add([string]$arg)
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

function Invoke-DockerStrict {
    param(
        [string[]]$Arguments,
        [switch]$IgnoreFailure
    )

    $result = Invoke-ProcessCapture -FilePath $docker -Arguments $Arguments
    $output = $result.Output
    $exitCode = $result.ExitCode
    if (-not $IgnoreFailure -and $exitCode -ne 0) {
        $message = if ($output) { $output } else { "docker exited with code $exitCode" }
        throw $message
    }
    return $output
}

function Split-CommandLines {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    return @($Text -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
}

function Get-ListeningPort {
    param([int]$Port)
    return Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue
}

function Test-ContainerPublishesPort {
    param(
        [string]$ContainerName,
        [int]$Port
    )

    $ports = Invoke-DockerStrict -Arguments @("ps", "--filter", "name=^/${ContainerName}$", "--format", "{{.Ports}}") -IgnoreFailure
    if (-not $ports) {
        return $false
    }
    return (($ports | Out-String) -match (":$Port->"))
}

function Assert-PortAvailable {
    param(
        [int]$Port,
        [string]$AllowContainerName,
        [string]$Label
    )

    $listener = Get-ListeningPort -Port $Port
    if (-not $listener) {
        return
    }

    if ($AllowContainerName -and (Test-ContainerPublishesPort -ContainerName $AllowContainerName -Port $Port)) {
        return
    }

    throw "$Label host port $Port is already in use."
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

function Resolve-VllmModelPath {
    param([string]$Path)

    if (-not (Test-Path $Path)) {
        throw "Model path not found: $Path"
    }

    $candidates = Get-ModelSearchCandidates -RootPath $Path -MaxDepth 6
    foreach ($candidate in $candidates) {
        $hasConfig = Test-Path (Join-Path $candidate "config.json")
        $hasParams = Test-Path (Join-Path $candidate "params.json")
        if (-not ($hasConfig -or $hasParams)) {
            continue
        }

        $displayName = Split-Path $candidate -Leaf
        $parent = Split-Path $candidate -Parent
        $hostMountPath = $candidate
        $containerModelPath = "/models/$displayName"
        if ((Split-Path $parent -Leaf) -eq "snapshots") {
            $displayName = Split-Path (Split-Path $parent -Parent) -Leaf
            $hostMountPath = Split-Path $parent -Parent
            $snapshotName = Split-Path $candidate -Leaf
            $containerModelPath = "/models/$displayName/snapshots/$snapshotName"
        }

        $servedModelName = Normalize-ModelDisplayName -Name $displayName
        $mountFolderName = Split-Path $hostMountPath -Leaf

        return [pscustomobject]@{
            ResolvedPath       = $candidate
            DisplayName        = $displayName
            ServedModelName    = $servedModelName
            HostMountPath      = $hostMountPath
            MountFolderName    = $mountFolderName
            ContainerModelPath = $containerModelPath
        }
    }

    throw "No vLLM-compatible model folder was found under: $Path"
}

function Ensure-Network {
    param([string]$NetworkName)

    $existing = Split-CommandLines (Invoke-DockerStrict -Arguments @("network", "ls", "--format", "{{.Name}}")) | Where-Object { $_ -eq $NetworkName }
    if (-not $existing) {
        $null = Invoke-DockerStrict -Arguments @("network", "create", $NetworkName)
    }
}

function Get-ContainerStatus {
    param([string]$ContainerName)

    $status = Invoke-DockerStrict -Arguments @("inspect", "--format", "{{.State.Status}}", $ContainerName)
    if ($status -is [array]) {
        return ($status | Select-Object -Last 1).Trim()
    }
    return "$status".Trim()
}

function Wait-ContainerRunning {
    param(
        [string]$ContainerName,
        [int]$TimeoutSeconds = 30
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Seconds 2
        $status = Get-ContainerStatus -ContainerName $ContainerName
        if ($status -eq "running") {
            return
        }
        if ($status -in @("exited", "dead", "removing", "restarting")) {
            $logs = Invoke-DockerStrict -Arguments @("logs", "--tail", "120", $ContainerName) -IgnoreFailure
            $logText = if ($logs) { ($logs | Out-String).Trim() } else { "No container logs available." }
            throw "Container '$ContainerName' failed during startup (status: $status).`n$logText"
        }
    } while ((Get-Date) -lt $deadline)

    throw "Container '$ContainerName' did not reach running state in time."
}

function Wait-VllmApiReady {
    param(
        [int]$Port,
        [string]$Key,
        [int]$TimeoutSeconds = 240
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Seconds 5
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/v1/models" -Headers @{ Authorization = "Bearer $Key" } -TimeoutSec 20
            if ($response.StatusCode -eq 200) {
                return
            }
        }
        catch {
        }
    } while ((Get-Date) -lt $deadline)

    throw "vLLM API on port $Port did not become ready in time."
}

function Wait-WebUiReady {
    param(
        [int]$Port,
        [int]$TimeoutSeconds = 90
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Seconds 3
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port" -TimeoutSec 15
            if ($response.StatusCode -eq 200) {
                return
            }
        }
        catch {
        }
    } while ((Get-Date) -lt $deadline)

    throw "Open WebUI on port $Port did not become ready in time."
}

function Update-SharedWebUiDatabaseConfig {
    param(
        [string]$DbPath,
        [string[]]$Urls,
        [string[]]$Keys
    )

    if (-not (Test-Path $DbPath)) {
        return
    }

    $payload = [pscustomobject]@{
        db_path = $DbPath
        urls    = $Urls
        keys    = $Keys
    } | ConvertTo-Json -Compress

    $script = @'
import json
import sqlite3
import sys

payload = json.loads(sys.stdin.read())
db = sqlite3.connect(payload["db_path"])
cur = db.cursor()
cur.execute("SELECT id, data FROM config WHERE id=1")
row = cur.fetchone()
if not row:
    raise SystemExit("config row not found")
data = json.loads(row[1])
data.setdefault("direct", {})["enable"] = True
data.setdefault("models", {})["base_models_cache"] = False
data.setdefault("ollama", {})["enable"] = False
openai = data.setdefault("openai", {})
openai["enable"] = True
openai["api_base_urls"] = payload["urls"]
openai["api_keys"] = payload["keys"]
openai["api_configs"] = {str(i): {"enable": True} for i in range(len(payload["urls"]))}
cur.execute("UPDATE config SET data=?, updated_at=CURRENT_TIMESTAMP WHERE id=1", (json.dumps(data, ensure_ascii=False),))
db.commit()
'@

    $tempScript = Join-Path $env:TEMP "codex_update_openwebui_config.py"
    Set-Content -Path $tempScript -Value $script -Encoding UTF8
    $payload | python $tempScript
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to update shared Open WebUI database config."
    }
}

function Get-ManagedBackends {
    $names = Split-CommandLines (Invoke-DockerStrict -Arguments @("ps", "--filter", "label=codex.vllm.managed=true", "--format", "{{.Names}}") -IgnoreFailure)
    $items = @()
    foreach ($name in $names) {
        if ([string]::IsNullOrWhiteSpace($name)) {
            continue
        }

        $inspect = Invoke-DockerStrict -Arguments @("inspect", $name) | ConvertFrom-Json
        if (-not $inspect) {
            continue
        }
        $info = $inspect[0]
        $labels = $info.Config.Labels
        if (-not $labels) {
            continue
        }
        $items += [pscustomobject]@{
            Name         = $name
            ApiPort      = $labels.'codex.vllm.api_port'
            ApiKey       = $labels.'codex.vllm.api_key'
            ModelName    = $labels.'codex.vllm.model_name'
            Status       = $info.State.Status
            Created      = [datetime]$info.Created
        }
    }
    return $items | Sort-Object Created -Descending
}

function Get-ContainerDataMountPath {
    param(
        [string]$ContainerName,
        [string]$DestinationPath
    )

    $inspect = Invoke-DockerStrict -Arguments @("inspect", $ContainerName) -IgnoreFailure
    if (-not $inspect) {
        return $null
    }

    $json = $inspect | ConvertFrom-Json
    if (-not $json) {
        return $null
    }

    $mount = $json[0].Mounts | Where-Object { $_.Destination -eq $DestinationPath } | Select-Object -First 1
    if ($mount) {
        return $mount.Source
    }
    return $null
}

function Ensure-SharedOpenWebUi {
    param(
        [string]$ContainerName,
        [string]$Image,
        [int]$Port,
        [string]$ApiKey
    )

    Assert-PortAvailable -Port $Port -AllowContainerName $ContainerName -Label "Shared Web UI"
    Ensure-Network -NetworkName $sharedNetwork

    $backends = Get-ManagedBackends | Where-Object { $_.Status -eq 'running' }
    if (-not $backends) {
        throw "No running vLLM backends were found to attach to the shared Open WebUI container."
    }

    $urls = @($backends | ForEach-Object { "http://$($_.Name):8000/v1" })
    $keys = @($backends | ForEach-Object { if ([string]::IsNullOrWhiteSpace($_.ApiKey)) { $ApiKey } else { $_.ApiKey } })

    $dataPath = Get-ContainerDataMountPath -ContainerName $ContainerName -DestinationPath "/app/backend/data"
    if (-not $dataPath) {
        $dataPath = Join-Path $dataRoot $ContainerName
    }
    if (-not (Test-Path $dataPath)) {
        New-Item -ItemType Directory -Path $dataPath -Force | Out-Null
    }

    $null = Invoke-DockerStrict -Arguments @("rm", "-f", $ContainerName) -IgnoreFailure

    $firstUrl = $urls[0]
    $firstKey = $keys[0]
    $joinedUrls = $urls -join ';'
    $joinedKeys = $keys -join ';'

    $args = @(
        "run", "-d",
        "--name", $ContainerName,
        "--restart", "unless-stopped",
        "--network", $sharedNetwork,
        "-p", "${Port}:8080",
        "-e", "ENABLE_OLLAMA_API=false",
        "-e", "OPENAI_API_BASE_URL=$firstUrl",
        "-e", "OPENAI_API_BASE_URLS=$joinedUrls",
        "-e", "OPENAI_API_KEY=$firstKey",
        "-e", "OPENAI_API_KEYS=$joinedKeys",
        "-e", "WEBUI_NAME=Open WebUI",
        "-v", "${dataPath}:/app/backend/data",
        $Image
    )

    $null = Invoke-DockerStrict -Arguments $args
    Wait-ContainerRunning -ContainerName $ContainerName -TimeoutSeconds 30
    Wait-WebUiReady -Port $Port -TimeoutSeconds 90
    Update-SharedWebUiDatabaseConfig -DbPath (Join-Path $dataPath "webui.db") -Urls $urls -Keys $keys
    $null = Invoke-DockerStrict -Arguments @("restart", $ContainerName)
    Wait-WebUiReady -Port $Port -TimeoutSeconds 90
}

if (-not (Test-Path $docker)) {
    throw "Docker CLI not found: $docker"
}

$null = Invoke-DockerStrict -Arguments @("info", "--format", "{{.ServerVersion}}")

$resolvedModel = Resolve-VllmModelPath -Path $ModelHostPath
$servedModelName = $resolvedModel.ServedModelName
$vllmContainer = "$BaseName-vllm"
$legacyWebUiContainer = "$BaseName-webui"

Assert-PortAvailable -Port $ApiPort -AllowContainerName $vllmContainer -Label "vLLM API"
Ensure-Network -NetworkName $sharedNetwork

$null = Invoke-DockerStrict -Arguments @("rm", "-f", $legacyWebUiContainer) -IgnoreFailure
$null = Invoke-DockerStrict -Arguments @("rm", "-f", $vllmContainer) -IgnoreFailure

$vllmArgs = @(
    "run", "-d",
    "--name", $vllmContainer,
    "--restart", "unless-stopped",
    "--gpus", "all",
    "--ipc=host",
    "--network", $sharedNetwork,
    "--label", "codex.vllm.managed=true",
    "--label", "codex.vllm.api_port=$ApiPort",
    "--label", "codex.vllm.api_key=$ApiKey",
    "--label", "codex.vllm.model_name=$servedModelName",
    "-p", "${ApiPort}:8000",
    "-v", "$($resolvedModel.HostMountPath):/models/$($resolvedModel.DisplayName)",
    $VllmImage,
    "--host", "0.0.0.0",
    "--port", "8000",
    "--model", $resolvedModel.ContainerModelPath,
    "--served-model-name", $servedModelName,
    "--api-key", $ApiKey
)

if (-not [string]::IsNullOrWhiteSpace($ExtraVllmArgs)) {
    $extraParts = [System.Management.Automation.PSParser]::Tokenize($ExtraVllmArgs, [ref]$null) |
        Where-Object { $_.Type -in @("CommandArgument", "String") } |
        ForEach-Object { $_.Content }
    $vllmArgs += $extraParts
}

$null = Invoke-DockerStrict -Arguments $vllmArgs
Wait-ContainerRunning -ContainerName $vllmContainer -TimeoutSeconds 30
Wait-VllmApiReady -Port $ApiPort -Key $ApiKey -TimeoutSeconds 240
Ensure-SharedOpenWebUi -ContainerName $SharedWebUiContainer -Image $SharedWebUiImage -Port $SharedWebUiPort -ApiKey $ApiKey

Write-Host ""
Write-Host "Created:"
Write-Host "  vLLM backend    : $vllmContainer"
Write-Host "  Shared Web UI   : $SharedWebUiContainer"
Write-Host "  Network         : $sharedNetwork"
Write-Host "  Model           : $servedModelName"
Write-Host "  API             : http://127.0.0.1:$ApiPort/v1"
Write-Host "  Shared Web UI   : http://127.0.0.1:$SharedWebUiPort"
