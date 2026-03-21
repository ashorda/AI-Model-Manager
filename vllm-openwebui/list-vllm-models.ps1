$ErrorActionPreference = "Stop"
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
        [string[]]$Arguments = @()
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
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

if (-not (Test-Path $docker)) {
    throw "Docker CLI not found: $docker"
}

$info = Invoke-ProcessCapture -FilePath $docker -Arguments @('info', '--format', '{{.ServerVersion}}')
if ($info.ExitCode -ne 0) {
    throw "Docker daemon is not running or Docker Desktop is unavailable."
}

$namesResult = Invoke-ProcessCapture -FilePath $docker -Arguments @('ps', '-a', '--filter', 'label=codex.vllm.managed=true', '--format', '{{.Names}}')
$names = if ($namesResult.Output) { $namesResult.Output -split "`r?`n" } else { @() }

$items = @()
foreach ($name in $names) {
    if ([string]::IsNullOrWhiteSpace($name)) {
        continue
    }

    $inspectResult = Invoke-ProcessCapture -FilePath $docker -Arguments @('inspect', $name)
    if ($inspectResult.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($inspectResult.Output)) {
        continue
    }

    $inspect = ($inspectResult.Output | ConvertFrom-Json)[0]
    $labels = $inspect.Config.Labels
    $ports = @{}
    foreach ($entry in $inspect.NetworkSettings.Ports.PSObject.Properties) {
        $ports[$entry.Name] = $entry.Value
    }

    $hostPort = $null
    if ($ports.ContainsKey('8000/tcp') -and $ports['8000/tcp']) {
        $hostPort = $ports['8000/tcp'][0].HostPort
    }

    $items += [pscustomobject]@{
        ModelName     = $labels.'codex.vllm.model_name'
        ContainerName = $name
        Status        = $inspect.State.Status
        ApiPort       = $hostPort
        Created       = ([datetime]$inspect.Created).ToLocalTime()
    }
}

$items = $items | Sort-Object Created -Descending

Write-Output "Shared Open WebUI: http://127.0.0.1:3000"
Write-Output ""
if (-not $items) {
    Write-Output "No managed vLLM backends found."
    exit 0
}

($items | Format-Table ModelName, ContainerName, Status, ApiPort, Created -AutoSize | Out-String).TrimEnd() | Write-Output
