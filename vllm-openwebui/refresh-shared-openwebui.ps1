$ErrorActionPreference = "Stop"
$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"
$sharedContainer = "open-webui"
$sharedPort = 3000
$sharedNetwork = "codex-vllm-shared"
$sharedImage = "ghcr.io/open-webui/open-webui:main"
$defaultApiKey = "sk-local-vllm"
$appRoot = Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -Parent
if (-not $appRoot) {
    $appRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
}
$dataRoot = Join-Path $appRoot "data"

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
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        $psi.WorkingDirectory = $WorkingDirectory
    }
    $psi.Arguments = Join-ProcessArguments -Arguments $Arguments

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

function Ensure-Network {
    param([string]$NetworkName)

    $existing = Split-CommandLines (Invoke-DockerStrict -Arguments @("network", "ls", "--format", "{{.Name}}")) | Where-Object { $_ -eq $NetworkName }
    if (-not $existing) {
        $null = Invoke-DockerStrict -Arguments @("network", "create", $NetworkName)
    }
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

    $tempScript = Join-Path $env:TEMP "codex_refresh_openwebui_config.py"
    Set-Content -Path $tempScript -Value $script -Encoding UTF8
$payload | python $tempScript
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to update shared Open WebUI database config."
    }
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

    try {
        $json = $inspect | ConvertFrom-Json
    }
    catch {
        return $null
    }
    if (-not $json) {
        return $null
    }

    $mount = $json[0].Mounts | Where-Object { $_.Destination -eq $DestinationPath } | Select-Object -First 1
    if ($mount) {
        return $mount.Source
    }
    return $null
}

if (-not (Test-Path $docker)) {
    throw "Docker CLI not found: $docker"
}

$null = Invoke-DockerStrict -Arguments @("info", "--format", "{{.ServerVersion}}")
Ensure-Network -NetworkName $sharedNetwork
Assert-PortAvailable -Port $sharedPort -AllowContainerName $sharedContainer -Label "Shared Web UI"

$names = Split-CommandLines (Invoke-DockerStrict -Arguments @("ps", "--filter", "label=codex.vllm.managed=true", "--format", "{{.Names}}") -IgnoreFailure)
$items = @()
foreach ($name in $names) {
    if ([string]::IsNullOrWhiteSpace($name)) {
        continue
    }

    $inspect = (Invoke-DockerStrict -Arguments @("inspect", $name) | ConvertFrom-Json)[0]
    if ($inspect.State.Status -ne 'running') {
        continue
    }

    $labels = $inspect.Config.Labels
    $items += [pscustomobject]@{
        Name    = $name
        ApiKey  = $(if ([string]::IsNullOrWhiteSpace($labels.'codex.vllm.api_key')) { $defaultApiKey } else { $labels.'codex.vllm.api_key' })
        Created = [datetime]$inspect.Created
    }
}

$items = $items | Sort-Object Created -Descending
if (-not $items) {
    throw "No running managed vLLM backends found."
}

$urls = @($items | ForEach-Object { "http://$($_.Name):8000/v1" })
$keys = @($items | ForEach-Object { $_.ApiKey })
$firstUrl = $urls[0]
$firstKey = $keys[0]
$joinedUrls = $urls -join ';'
$joinedKeys = $keys -join ';'
$dataPath = Get-ContainerDataMountPath -ContainerName $sharedContainer -DestinationPath "/app/backend/data"
if (-not $dataPath) {
    $dataPath = Join-Path $dataRoot $sharedContainer
}
if (-not (Test-Path $dataPath)) {
    New-Item -ItemType Directory -Path $dataPath -Force | Out-Null
}

$null = Invoke-DockerStrict -Arguments @("rm", "-f", $sharedContainer) -IgnoreFailure
$args = @(
    "run", "-d",
    "--name", $sharedContainer,
    "--restart", "unless-stopped",
    "--network", $sharedNetwork,
    "-p", "${sharedPort}:8080",
    "-e", "ENABLE_OLLAMA_API=false",
    "-e", "OPENAI_API_BASE_URL=$firstUrl",
    "-e", "OPENAI_API_BASE_URLS=$joinedUrls",
    "-e", "OPENAI_API_KEY=$firstKey",
    "-e", "OPENAI_API_KEYS=$joinedKeys",
    "-e", "WEBUI_NAME=Open WebUI",
    "-v", "${dataPath}:/app/backend/data",
    $sharedImage
)
$null = Invoke-DockerStrict -Arguments $args
Wait-WebUiReady -Port $sharedPort -TimeoutSeconds 90
Update-SharedWebUiDatabaseConfig -DbPath (Join-Path $dataPath "webui.db") -Urls $urls -Keys $keys
$null = Invoke-DockerStrict -Arguments @("restart", $sharedContainer)
Wait-WebUiReady -Port $sharedPort -TimeoutSeconds 90

Write-Output "Shared Open WebUI refreshed: http://127.0.0.1:$sharedPort"
