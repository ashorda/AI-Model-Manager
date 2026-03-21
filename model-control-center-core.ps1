$ErrorActionPreference = "Stop"
if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
    $PSNativeCommandUseErrorActionPreference = $false
}

function Get-AppRoot {
    if ($PSScriptRoot) { return $PSScriptRoot }
    if ($PSCommandPath) { return (Split-Path -Parent $PSCommandPath) }
    if ($MyInvocation -and $MyInvocation.MyCommand -and $MyInvocation.MyCommand.Path) {
        return (Split-Path -Parent $MyInvocation.MyCommand.Path)
    }
    if ([System.AppDomain]::CurrentDomain.BaseDirectory) {
        return ([System.AppDomain]::CurrentDomain.BaseDirectory.TrimEnd('\'))
    }
    return [Environment]::CurrentDirectory
}

$appRoot = Get-AppRoot
$dataRoot = Join-Path $appRoot "data"
$stateRoot = Join-Path $dataRoot "state"
$firstRunMarker = Join-Path $stateRoot "first-run-complete.txt"
$chromeMargin = 12
$contentMargin = 52

$docker = "C:\Program Files\Docker\Docker\resources\bin\docker.exe"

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

function Invoke-ProcessStream {
    param(
        [Parameter(Mandatory)] [string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = '',
        [int]$PollMilliseconds = 250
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

    $stdoutQueue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $stderrQueue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    $stdoutBuilder = New-Object System.Text.StringBuilder
    $stderrBuilder = New-Object System.Text.StringBuilder
    $stdoutEnded = $false
    $stderrEnded = $false

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    $process.EnableRaisingEvents = $true

    $stdoutHandler = [System.Diagnostics.DataReceivedEventHandler]{
        param($sender, $eventArgs)
        if ($null -eq $eventArgs.Data) {
            $stdoutEnded = $true
            return
        }
        [void]$stdoutQueue.Enqueue($eventArgs.Data)
    }.GetNewClosure()

    $stderrHandler = [System.Diagnostics.DataReceivedEventHandler]{
        param($sender, $eventArgs)
        if ($null -eq $eventArgs.Data) {
            $stderrEnded = $true
            return
        }
        [void]$stderrQueue.Enqueue($eventArgs.Data)
    }.GetNewClosure()

    try {
        $null = $process.Start()
        $process.add_OutputDataReceived($stdoutHandler)
        $process.add_ErrorDataReceived($stderrHandler)
        $process.BeginOutputReadLine()
        $process.BeginErrorReadLine()

        while (-not $process.HasExited -or -not $stdoutEnded -or -not $stderrEnded -or -not $stdoutQueue.IsEmpty -or -not $stderrQueue.IsEmpty) {
            $line = $null
            $emitted = $false

            while ($stdoutQueue.TryDequeue([ref]$line)) {
                $emitted = $true
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    [void]$stdoutBuilder.AppendLine($line)
                    Write-Output $line
                }
            }

            while ($stderrQueue.TryDequeue([ref]$line)) {
                $emitted = $true
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    [void]$stderrBuilder.AppendLine($line)
                    Write-Output $line
                }
            }

            if (-not $emitted) {
                Start-Sleep -Milliseconds $PollMilliseconds
            }
        }

        $parts = @(
            $stdoutBuilder.ToString().Trim(),
            $stderrBuilder.ToString().Trim()
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            Output   = (($parts -join [Environment]::NewLine).Trim())
        }
    }
    finally {
        if ($process) {
            try { $process.remove_OutputDataReceived($stdoutHandler) } catch {}
            try { $process.remove_ErrorDataReceived($stderrHandler) } catch {}
            $process.Dispose()
        }
    }
}

function Resolve-AppAssetPath {
    param([string]$RelativePath)

    $candidates = New-Object System.Collections.Generic.List[string]
    [void]$candidates.Add((Join-Path $appRoot $RelativePath))
    $parentRoot = Split-Path $appRoot -Parent
    if (-not [string]::IsNullOrWhiteSpace($parentRoot)) {
        [void]$candidates.Add((Join-Path $parentRoot $RelativePath))
    }

    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) {
            return (Resolve-Path $candidate).Path
        }
    }

    return $candidates[0]
}

$diffusersCreateScript = Resolve-AppAssetPath "comfyui-docker\create-comfyui-ui.ps1"
$vllmCreateScript = Resolve-AppAssetPath "vllm-openwebui\create-vllm-openwebui.ps1"
$vllmRefreshScript = Resolve-AppAssetPath "vllm-openwebui\refresh-shared-openwebui.ps1"
$vllmListScript = Resolve-AppAssetPath "vllm-openwebui\list-vllm-models.ps1"
$diffusersProjectPath = Resolve-AppAssetPath "comfyui-docker"
$vllmImageName = "vllm/vllm-openai:latest-cu130"
$openWebUiImageName = "ghcr.io/open-webui/open-webui:main"
$diffusersImageName = "codex-comfyui:latest"

$script:DockerDaemonCache = $null
$script:DockerDaemonCacheTime = [datetime]::MinValue
$script:DependencySummaryCache = $null
$script:DependencySummaryCacheTime = [datetime]::MinValue

function Get-Slug {
    param([string]$Text)
    $slug = $Text.ToLowerInvariant()
    $slug = $slug -replace '[^a-z0-9]+', '-'
    $slug = $slug.Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) { return "model" }
    return $slug
}

function Test-DockerInstalled { return (Test-Path $docker) }

function Test-DockerDaemon {
    param([switch]$Refresh)

    if (-not (Test-DockerInstalled)) {
        $script:DockerDaemonCache = $false
        $script:DockerDaemonCacheTime = Get-Date
        return $false
    }

    if (-not $Refresh -and $script:DockerDaemonCacheTime -ne [datetime]::MinValue) {
        if (((Get-Date) - $script:DockerDaemonCacheTime).TotalSeconds -lt 3) {
            return [bool]$script:DockerDaemonCache
        }
    }

    try {
        & $docker info --format '{{.ServerVersion}}' 2>$null *> $null
        $result = ($LASTEXITCODE -eq 0)
    }
    catch {
        $result = $false
    }

    $script:DockerDaemonCache = $result
    $script:DockerDaemonCacheTime = Get-Date
    return $result
}

function Get-NextFreePort {
    param([int]$StartPort)
    $port = $StartPort
    while ($true) {
        $listener = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue
        if (-not $listener) { return $port }
        $port += 1
    }
}

function Invoke-DockerSimple {
    param([string[]]$Arguments)
    if (-not (Test-DockerInstalled)) { throw "Docker 未安装。" }
    return (Invoke-ProcessCapture -FilePath $docker -Arguments $Arguments)
}

function Run-Script {
    param([string]$Path,[string[]]$Arguments,[switch]$StreamOutput)
    if (-not (Test-Path $Path)) {
        return [pscustomobject]@{ ExitCode = 1; Output = "未找到运行时脚本：$Path`r`n请重新安装程序，或确认程序目录中的运行时文件已完整释放。" }
    }
    $powerShellExe = (Get-Command powershell.exe -ErrorAction SilentlyContinue).Source
    if (-not $powerShellExe) { $powerShellExe = 'powershell.exe' }
    if ($StreamOutput) {
        return (Invoke-ProcessStream -FilePath $powerShellExe -Arguments @('-ExecutionPolicy', 'Bypass', '-File', $Path) + $Arguments)
    }
    return (Invoke-ProcessCapture -FilePath $powerShellExe -Arguments @('-ExecutionPolicy', 'Bypass', '-File', $Path) + $Arguments)
}

function Get-ExistingContainerNames {
    if (-not (Test-DockerDaemon)) { return @() }
    try {
        $names = & $docker ps -a --format '{{.Names}}' 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $names) { return @() }
        return @($names)
    }
    catch {
        return @()
    }
}

function Ensure-UniqueName {
    param([string]$BaseName)
    $existing = Get-ExistingContainerNames
    $name = $BaseName
    $index = 2
    while ($existing -contains $name) {
        $name = "$BaseName-$index"
        $index += 1
    }
    return $name
}

function Normalize-ServedName {
    param([string]$Name)
    if ($Name -like 'models--*') { return ($Name.Substring(8) -replace '--', '/') }
    return $Name
}

function Get-ModelSearchCandidates {
    param(
        [string]$RootPath,
        [int]$MaxDepth = 5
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

function Get-ModelSourceType {
    param(
        [string]$InputPath,
        [string]$ResolvedPath
    )

    $inputResolved = (Resolve-Path $InputPath).Path
    $resolved = (Resolve-Path $ResolvedPath).Path

    if ($inputResolved -match '\\snapshots\\' -or $resolved -match '\\snapshots\\') {
        return "Hugging Face 快照目录"
    }
    if ($inputResolved -match '\\hub\\models--' -or $resolved -match '\\hub\\models--' -or $inputResolved -match '\\models--' -or $resolved -match '\\models--') {
        return "Hugging Face 缓存目录"
    }
    if ($inputResolved -match '\\models\\[^\\]+\\[^\\]+' -or $resolved -match '\\models\\[^\\]+\\[^\\]+') {
        return "ModelScope 缓存目录"
    }
    if ($inputResolved -eq $resolved) {
        return "直接模型目录"
    }
    return "嵌套模型目录（程序自动向下识别）"
}

function Resolve-VllmModelPath {
    param([string]$ModelPath)
    $candidates = @(Get-VllmModelCandidates -ModelPath $ModelPath)
    if ($candidates.Count -gt 0) { return $candidates[0] }
    return $null
}

function Get-VllmModelCandidates {
    param([string]$ModelPath)
    if ([string]::IsNullOrWhiteSpace($ModelPath) -or -not (Test-Path $ModelPath)) { return @() }
    $candidates = Get-ModelSearchCandidates -RootPath $ModelPath -MaxDepth 6
    $results = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($candidate in $candidates) {
        $hasConfig = Test-Path (Join-Path $candidate "config.json")
        $hasParams = Test-Path (Join-Path $candidate "params.json")
        if (-not ($hasConfig -or $hasParams)) { continue }
        $displayName = Split-Path $candidate -Leaf
        $parent = Split-Path $candidate -Parent
        if ((Split-Path $parent -Leaf) -eq "snapshots") {
            $displayName = Split-Path (Split-Path $parent -Parent) -Leaf
        }
        $resolvedPath = (Resolve-Path $candidate).Path
        if ($seen.ContainsKey($resolvedPath)) { continue }
        $seen[$resolvedPath] = $true
        [void]$results.Add([pscustomobject]@{
            ResolvedPath = $resolvedPath
            DisplayName  = $displayName
            ServedName   = (Normalize-ServedName -Name $displayName)
            SourceType   = (Get-ModelSourceType -InputPath $ModelPath -ResolvedPath $candidate)
        })
    }
    return @($results.ToArray())
}

function Get-DiffusersModelInfo {
    param([string]$ModelPath)
    $candidates = @(Get-DiffusersModelCandidates -ModelPath $ModelPath)
    if ($candidates.Count -gt 0) { return $candidates[0] }
    return $null
}

function Get-DiffusersModelCandidates {
    param([string]$ModelPath)
    if ([string]::IsNullOrWhiteSpace($ModelPath) -or -not (Test-Path $ModelPath)) { return @() }
    $candidates = Get-ModelSearchCandidates -RootPath $ModelPath -MaxDepth 6
    $results = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($resolved in $candidates) {
        $hasModelIndex = Test-Path (Join-Path $resolved "model_index.json")
        $hasConfig = Test-Path (Join-Path $resolved "config.json")
        $hasTransformer = (Test-Path (Join-Path $resolved "transformer")) -or (Test-Path (Join-Path $resolved "unet"))
        $hasText = (Test-Path (Join-Path $resolved "text_encoder")) -or (Test-Path (Join-Path $resolved "text_encoders")) -or (Test-Path (Join-Path $resolved "clip"))
        $hasVae = Test-Path (Join-Path $resolved "vae")
        $looksValid = $hasModelIndex -or ($hasTransformer -and ($hasText -or $hasVae)) -or ($hasConfig -and ($hasTransformer -or $hasVae))
        if (-not $looksValid) { continue }

        $resolvedPath = (Resolve-Path $resolved).Path
        if ($seen.ContainsKey($resolvedPath)) { continue }
        $seen[$resolvedPath] = $true
        $display = Split-Path $resolved -Leaf
        $parent = Split-Path $resolved -Parent
        if ((Split-Path $parent -Leaf) -eq "snapshots") {
            $display = Split-Path (Split-Path $parent -Parent) -Leaf
        }
        $isTurbo = $display -match "turbo"
        [void]$results.Add([pscustomobject]@{
            ResolvedPath = $resolvedPath
            DisplayName = $display
            IsTurbo = $isTurbo
            LooksValid = $looksValid
            SourceType = (Get-ModelSourceType -InputPath $ModelPath -ResolvedPath $resolved)
        })
    }
    return @($results.ToArray())
}

function Get-OverviewText {
    if (-not (Test-DockerDaemon)) { return "Docker 未启动。" }
    try {
        $lines = & $docker ps -a --format '{{.Names}}`t{{.Image}}`t{{.Status}}`t{{.Ports}}' 2>$null
    }
    catch {
        return "Docker 未启动。"
    }
    if ($LASTEXITCODE -ne 0 -or -not $lines) { return "当前没有容器。" }
    $filtered = $lines | Where-Object { $_ -match 'open-webui|vllm|gradio|z-image|comfyui' }
    if (-not $filtered) { return "当前没有模型相关容器。" }
    return ("名称`t镜像`t状态`t端口" + [Environment]::NewLine + ($filtered -join [Environment]::NewLine))
}

function Get-ManagedContainerRows {
    if (-not (Test-DockerDaemon)) { return @() }
    try {
        $lines = & $docker ps -a --format '{{.Names}}`t{{.Image}}`t{{.Status}}`t{{.Ports}}' 2>$null
    }
    catch {
        return @()
    }
    if ($LASTEXITCODE -ne 0 -or -not $lines) { return @() }
    $filtered = $lines | Where-Object { $_ -match 'open-webui|vllm|gradio|z-image|comfyui' }
    $rows = @()
    foreach ($line in $filtered) {
        $parts = $line -split "`t", 4
        $rows += [pscustomobject]@{ Name = if ($parts.Count -ge 1) { $parts[0] } else { "" }; Image = if ($parts.Count -ge 2) { $parts[1] } else { "" }; Status = if ($parts.Count -ge 3) { $parts[2] } else { "" }; Ports = if ($parts.Count -ge 4) { $parts[3] } else { "" } }
    }
    return $rows
}
function Get-ContainerUrl {
    param([string]$ContainerName)
    if ([string]::IsNullOrWhiteSpace($ContainerName) -or -not (Test-DockerDaemon)) { return $null }
    try {
        $ports = & $docker ps --filter "name=^/${ContainerName}$" --format '{{.Ports}}' 2>$null
    }
    catch {
        return $null
    }
    if ($LASTEXITCODE -ne 0 -or -not $ports) { return $null }
    $text = ($ports | Out-String).Trim()
    if ($text -match '127\.0\.0\.1:(\d+)->8080/tcp') { return "http://127.0.0.1:$($matches[1])" }
    if ($text -match '127\.0\.0\.1:(\d+)->7860/tcp') { return "http://127.0.0.1:$($matches[1])" }
    if ($text -match '127\.0\.0\.1:(\d+)->8000/tcp') { return "http://127.0.0.1:$($matches[1])/v1" }
    if ($text -match ':(\d+)->8080/tcp') { return "http://127.0.0.1:$($matches[1])" }
    if ($text -match ':(\d+)->7860/tcp') { return "http://127.0.0.1:$($matches[1])" }
    if ($text -match ':(\d+)->8000/tcp') { return "http://127.0.0.1:$($matches[1])/v1" }
    return $null
}

function Test-ImageExists {
    param([string]$ImageName)
    if (-not (Test-DockerDaemon)) { return $false }
    try {
        & $docker image inspect $ImageName 2>$null *> $null
        return ($LASTEXITCODE -eq 0)
    }
    catch {
        return $false
    }
}

function Install-DockerDesktop {
    param([switch]$StreamOutput)
    if (Test-DockerInstalled) { return [pscustomobject]@{ ExitCode = 0; Output = "Docker 已安装。" } }
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $winget) { return [pscustomobject]@{ ExitCode = 1; Output = "未找到 winget，无法自动安装 Docker Desktop。" } }
    if ($StreamOutput) {
        return (Invoke-ProcessStream -FilePath $winget.Source -Arguments @('install', '-e', '--id', 'Docker.DockerDesktop', '--accept-package-agreements', '--accept-source-agreements'))
    }
    return (Invoke-ProcessCapture -FilePath $winget.Source -Arguments @('install', '-e', '--id', 'Docker.DockerDesktop', '--accept-package-agreements', '--accept-source-agreements'))
}

function Start-DockerDesktop {
    $candidates = New-Object System.Collections.Generic.List[string]
    [void]$candidates.Add("C:\Program Files\Docker\Docker\Docker Desktop.exe")
    if (-not [string]::IsNullOrWhiteSpace($env:LocalAppData)) {
        [void]$candidates.Add((Join-Path $env:LocalAppData "Programs\Docker\Docker\Docker Desktop.exe"))
    }
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) {
            Start-Process -FilePath $candidate | Out-Null
            return $true
        }
    }
    return $false
}

function Wait-DockerDaemonReady {
    param(
        [int]$TimeoutSeconds = 60,
        [int]$PollSeconds = 2
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        if (Test-DockerDaemon -Refresh) {
            return $true
        }
        Start-Sleep -Seconds $PollSeconds
    } while ((Get-Date) -lt $deadline)

    return (Test-DockerDaemon -Refresh)
}

function Ensure-VllmImage {
    param([switch]$StreamOutput)
    if (-not (Test-DockerDaemon)) { return [pscustomobject]@{ ExitCode = 1; Output = "Docker 未启动。" } }
    if ($StreamOutput) { return (Invoke-ProcessStream -FilePath $docker -Arguments @("pull", $vllmImageName)) }
    return (Invoke-DockerSimple -Arguments @("pull", $vllmImageName))
}

function Ensure-OpenWebUiImage {
    param([switch]$StreamOutput)
    if (-not (Test-DockerDaemon)) { return [pscustomobject]@{ ExitCode = 1; Output = "Docker 未启动。" } }
    if ($StreamOutput) { return (Invoke-ProcessStream -FilePath $docker -Arguments @("pull", $openWebUiImageName)) }
    return (Invoke-DockerSimple -Arguments @("pull", $openWebUiImageName))
}

function Ensure-DiffusersImage {
    param([switch]$StreamOutput)
    if (-not (Test-DockerDaemon)) { return [pscustomobject]@{ ExitCode = 1; Output = "Docker 未启动。" } }
    if (-not (Test-Path $diffusersProjectPath)) { return [pscustomobject]@{ ExitCode = 1; Output = "未找到 ComfyUI 运行时目录：$diffusersProjectPath`r`n请重新安装程序，或确认程序目录中的 comfyui-docker 已存在。" } }
    $dockerfilePath = Join-Path $diffusersProjectPath 'Dockerfile'
    if (-not (Test-Path $dockerfilePath)) { return [pscustomobject]@{ ExitCode = 1; Output = "未找到 ComfyUI Dockerfile：$dockerfilePath`r`n请重新安装程序，或确认运行时文件完整。" } }
    if ($StreamOutput) {
        return (Invoke-ProcessStream -FilePath $docker -Arguments @('build', '-t', $diffusersImageName, '.') -WorkingDirectory $diffusersProjectPath)
    }
    return (Invoke-ProcessCapture -FilePath $docker -Arguments @('build', '-t', $diffusersImageName, '.') -WorkingDirectory $diffusersProjectPath)
}

function Test-WSLInstalled {
    $wsl = Get-Command wsl.exe -ErrorAction SilentlyContinue
    if (-not $wsl) { return $false }
    & $wsl.Source --status *> $null
    return ($LASTEXITCODE -eq 0)
}

function Test-NvidiaGpuAvailable {
    $smi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if (-not $smi) { return $false }
    & $smi.Source -L *> $null
    return ($LASTEXITCODE -eq 0)
}

function Get-DependencySummary {
    param([switch]$Refresh)

    if (-not $Refresh -and $script:DependencySummaryCache -and $script:DependencySummaryCacheTime -ne [datetime]::MinValue) {
        if (((Get-Date) - $script:DependencySummaryCacheTime).TotalSeconds -lt 6) {
            return $script:DependencySummaryCache
        }
    }

    $dockerInstalled = Test-DockerInstalled
    $dockerRunning = if ($dockerInstalled) { Test-DockerDaemon -Refresh:$Refresh } else { $false }
    $summary = [pscustomobject]@{
        DockerInstalled = $dockerInstalled
        DockerRunning = $dockerRunning
        WslReady = Test-WSLInstalled
        NvidiaReady = Test-NvidiaGpuAvailable
        VllmImageReady = if ($dockerRunning) { Test-ImageExists $vllmImageName } else { $false }
        OpenWebUiReady = if ($dockerRunning) { Test-ImageExists $openWebUiImageName } else { $false }
        ComfyUiReady = if ($dockerRunning) { Test-ImageExists $diffusersImageName } else { $false }
    }

    $script:DependencySummaryCache = $summary
    $script:DependencySummaryCacheTime = Get-Date
    return $summary
}

function Get-DependencyStatusText {
    param([switch]$Refresh)

    $summary = Get-DependencySummary -Refresh:$Refresh
    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add(("Docker CLI：" + $(if ($summary.DockerInstalled) { "已安装" } else { "未安装" })))
    [void]$lines.Add(("Docker daemon：" + $(if ($summary.DockerRunning) { "已启动" } else { "未启动" })))
    [void]$lines.Add(("WSL：" + $(if ($summary.WslReady) { "可用" } else { "不可用/未启用" })))
    [void]$lines.Add(("NVIDIA GPU：" + $(if ($summary.NvidiaReady) { "已检测到" } else { "未检测到或驱动不可用" })))
    [void]$lines.Add(("vLLM 镜像：" + $(if ($summary.VllmImageReady) { "已存在" } else { "未下载" })))
    [void]$lines.Add(("Open WebUI 镜像：" + $(if ($summary.OpenWebUiReady) { "已存在" } else { "未下载" })))
    [void]$lines.Add(("ComfyUI 镜像：" + $(if ($summary.ComfyUiReady) { "已存在" } else { "未构建" })))
    return ($lines -join [Environment]::NewLine)
}

function Get-FirstRunStatusText {
    $summary = Get-DependencySummary
    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add("欢迎使用模型控制中心 2.0.4。")
    [void]$lines.Add("")
    [void]$lines.Add("本次版本重点更新：")
    [void]$lines.Add("- 修复共享 Open WebUI 刷新报错")
    [void]$lines.Add("- 下载和构建过程支持更实时的日志与进度观察")
    [void]$lines.Add("- 执行输出自动换行，减少界面被长日志撑宽的问题")
    [void]$lines.Add("")
    [void]$lines.Add(("Docker 安装状态：" + $(if ($summary.DockerInstalled) { "已安装" } else { "未安装" })))
    [void]$lines.Add(("Docker 启动状态：" + $(if ($summary.DockerRunning) { "已启动" } else { "未启动" })))
    [void]$lines.Add(("WSL 状态：" + $(if ($summary.WslReady) { "可用" } else { "不可用/未启用" })))
    [void]$lines.Add(("NVIDIA GPU 状态：" + $(if ($summary.NvidiaReady) { "已检测到" } else { "未检测到或驱动不可用" })))
    [void]$lines.Add(("vLLM 镜像：" + $(if ($summary.VllmImageReady) { "已就绪" } else { "未就绪" })))
    [void]$lines.Add(("Open WebUI 镜像：" + $(if ($summary.OpenWebUiReady) { "已就绪" } else { "未就绪" })))
    [void]$lines.Add(("ComfyUI 镜像：" + $(if ($summary.ComfyUiReady) { "已就绪" } else { "未就绪" })))
    [void]$lines.Add("")
    [void]$lines.Add("说明：程序本身无需 Python。")
    [void]$lines.Add("如需创建和运行模型容器，仍然需要 Docker Desktop；GPU 模型还需要本机具备对应的显卡驱动环境。")
    [void]$lines.Add("如果你只打算运行 CPU 任务，未检测到 NVIDIA GPU 也不影响软件本体使用。")
    [void]$lines.Add("发布下载建议优先使用 GitHub Release 中的安装包或 portable 包。")
    return ($lines -join [Environment]::NewLine)
}



