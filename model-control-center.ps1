Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$ErrorActionPreference = 'Stop'
if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
    $PSNativeCommandUseErrorActionPreference = $false
}

function Get-ScriptAppRoot {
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

function Show-UiError {
    param([string]$Message,[string]$Title = '模型控制中心')
    [System.Windows.MessageBox]::Show($Message, $Title, [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Error) | Out-Null
}

function New-Brush {
    param([string]$Hex)
    return [System.Windows.Media.BrushConverter]::new().ConvertFromString($Hex)
}

$appRoot = Get-ScriptAppRoot
$coreScript = Join-Path $appRoot 'model-control-center-core.ps1'
$xamlPath = Join-Path $appRoot 'model-control-center.xaml'

if (-not (Test-Path $coreScript)) {
    Show-UiError "未找到核心脚本：$coreScript"
    exit 1
}
if (-not (Test-Path $xamlPath)) {
    Show-UiError "未找到界面文件：$xamlPath"
    exit 1
}

. $coreScript

try {
    [xml]$xaml = Get-Content -Path $xamlPath -Raw -Encoding UTF8
    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)
}
catch {
    Show-UiError "加载 WPF 界面失败：$($_.Exception.Message)"
    exit 1
}

$workArea = [System.Windows.SystemParameters]::WorkArea
$window.Width = [Math]::Min(1440, [Math]::Max(1180, $workArea.Width - 40))
$window.Height = [Math]::Min(960, [Math]::Max(720, $workArea.Height - 40))
$window.MaxWidth = $workArea.Width
$window.MaxHeight = $workArea.Height
$window.MinWidth = [Math]::Min(1180, $workArea.Width)
$window.MinHeight = [Math]::Min(720, $workArea.Height)

$controlNames = @(
    'StatusBanner','StatusBannerText','RefreshStatusButton','StartDockerButton',
    'NavCreateButton','NavDepsButton','NavVllmButton',
    'CreatePage','DepsPage','VllmPage',
    'ModelTypeCombo','ModelPathBox','BrowsePathButton','PastePathButton','PortBox','SuggestPortButton','CreateModelButton',
    'ValidationDot','ValidationStateText','ValidationBox','RiskBox','PreviewBox','CreateProgressText','CreateProgressBar','CreateOutputBox',
    'DepsStatusBox','DepsRefreshButton','InstallDockerButton','PullVllmImageButton','PullOpenWebUIButton','BuildComfyUIButton','DepsProgressText','DepsProgressBar','DepsOutputBox',
    'VllmInfoText','RefreshSharedWebUIButton','ListVllmModelsButton','OpenSharedWebUIButton','VllmProgressText','VllmProgressBar','VllmOutputBox'
)

foreach ($name in $controlNames) {
    $control = $window.FindName($name)
    if (-not $control) {
        Show-UiError "界面控件缺失：$name"
        exit 1
    }
    Set-Variable -Name $name -Value $control -Scope Script
}

$script:BrushMap = @{
    NavActiveBackground = (New-Brush '#16202A')
    NavActiveBorder     = (New-Brush '#16202A')
    NavActiveForeground = (New-Brush '#FFFFFF')
    NavIdleBackground   = (New-Brush '#FFFFFF')
    NavIdleBorder       = (New-Brush '#D6DEE8')
    NavIdleForeground   = (New-Brush '#475467')
    BannerGoodBackground = (New-Brush '#E8F6EF')
    BannerGoodBorder     = (New-Brush '#B8DCC6')
    BannerGoodForeground = (New-Brush '#1F6F4A')
    BannerWarnBackground = (New-Brush '#FFF7D6')
    BannerWarnBorder     = (New-Brush '#F2D675')
    BannerWarnForeground = (New-Brush '#8A5A12')
    ValidationNeutral = (New-Brush '#CBD5E1')
    ValidationGood    = (New-Brush '#34C759')
    ValidationWarn    = (New-Brush '#F59E0B')
    ValidationBad     = (New-Brush '#EF4444')
    ValidationGoodText = (New-Brush '#166534')
    ValidationWarnText = (New-Brush '#92400E')
    ValidationBadText  = (New-Brush '#B91C1C')
    ValidationNeutralText = (New-Brush '#64748B')
}

$script:CurrentValidationLevel = 'neutral'
$script:CurrentValidationMessage = '待检查'
$script:CurrentResolvedModelInfo = $null
$script:CurrentModelCandidates = @()
$script:CurrentSourceType = ''
$script:CurrentResolvedPath = ''
$script:LatestDependencySummary = $null
$script:DependencySummaryPending = $false
$script:DependencySummaryWorker = $null
$script:ActiveLongOperation = $null

function Ensure-FormsLoaded {
    if (-not ('System.Windows.Forms.FolderBrowserDialog' -as [type])) {
        Add-Type -AssemblyName System.Windows.Forms
    }
}

function Get-FallbackDependencySummary {
    return [pscustomobject]@{
        DockerInstalled = Test-DockerInstalled
        DockerRunning = $false
        WslReady = $false
        NvidiaReady = $false
        VllmImageReady = $false
        OpenWebUiReady = $false
        ComfyUiReady = $false
    }
}

function Set-DependencyButtonsEnabled {
    param([bool]$Enabled)

    foreach ($button in @($DepsRefreshButton, $InstallDockerButton, $PullVllmImageButton, $PullOpenWebUIButton, $BuildComfyUIButton)) {
        if ($button) {
            $button.IsEnabled = $Enabled
        }
    }
}

function Set-CreateControlsEnabled {
    param([bool]$Enabled)

    foreach ($control in @($ModelTypeCombo, $ModelPathBox, $BrowsePathButton, $PastePathButton, $PortBox, $SuggestPortButton, $CreateModelButton)) {
        if ($control) {
            $control.IsEnabled = $Enabled
        }
    }
}

function Set-VllmButtonsEnabled {
    param([bool]$Enabled)

    foreach ($button in @($RefreshSharedWebUIButton, $ListVllmModelsButton)) {
        if ($button) {
            $button.IsEnabled = $Enabled
        }
    }
}

function Set-LongOperationControlsEnabled {
    param([bool]$Enabled)

    Set-CreateControlsEnabled -Enabled $Enabled
    Set-DependencyButtonsEnabled -Enabled $Enabled
    Set-VllmButtonsEnabled -Enabled $Enabled
}

function Set-ProgressVisual {
    param(
        [Parameter(Mandatory)]$TextControl,
        [Parameter(Mandatory)]$BarControl,
        [string]$Message,
        [nullable[double]]$Percent = $null,
        [bool]$Indeterminate = $false
    )

    $TextControl.Text = $Message
    $BarControl.IsIndeterminate = $Indeterminate
    if ($Percent -ne $null) {
        $clamped = [Math]::Max(0, [Math]::Min(100, [double]$Percent))
        $BarControl.Value = $clamped
    }
}

function Convert-SizeTextToBytes {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }

    if ($Text -notmatch '^\s*(\d+(?:\.\d+)?)\s*([KMGT]?B)\s*$') {
        return $null
    }

    $value = [double]$matches[1]
    $unit = $matches[2].ToUpperInvariant()
    $scale = switch ($unit) {
        'B'  { 1 }
        'KB' { 1KB }
        'MB' { 1MB }
        'GB' { 1GB }
        'TB' { 1TB }
        default { 1 }
    }

    return [double]($value * $scale)
}

function Format-BytesForUi {
    param([double]$Bytes)

    if ($Bytes -ge 1TB) { return ('{0:N2} TB' -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

function Reset-ProgressVisual {
    param(
        [Parameter(Mandatory)]$TextControl,
        [Parameter(Mandatory)]$BarControl,
        [string]$Message = '空闲'
    )

    Set-ProgressVisual -TextControl $TextControl -BarControl $BarControl -Message $Message -Percent 0 -Indeterminate:$false
}

function Get-DockerPreparationPlan {
    param(
        [string]$Purpose = '继续当前操作',
        [switch]$RequireDockerRunning
    )

    $plan = [pscustomobject]@{
        Cancelled   = $false
        AutoInstall = $false
        AutoStart   = $false
    }

    if (-not (Test-DockerInstalled)) {
        $message = if ($RequireDockerRunning) {
            "当前机器未安装 Docker Desktop。是否现在自动安装并启动，以继续$Purpose？"
        }
        else {
            "当前机器未安装 Docker Desktop。是否现在自动安装，以继续$Purpose？"
        }
        if (-not (Confirm-UiAction -Message $message -Title '准备 Docker')) {
            $plan.Cancelled = $true
            return $plan
        }
        $plan.AutoInstall = $true
        $plan.AutoStart = [bool]$RequireDockerRunning
        return $plan
    }

    if ($RequireDockerRunning -and -not (Test-DockerDaemon)) {
        if (-not (Confirm-UiAction -Message "Docker 当前未启动。是否现在尝试启动 Docker Desktop，以继续$Purpose？" -Title '启动 Docker')) {
            $plan.Cancelled = $true
            return $plan
        }
        $plan.AutoStart = $true
    }

    return $plan
}

function Format-LongOperationText {
    param([Parameter(Mandatory)]$State)

    $elapsed = if ($State.StartTime) { [int]((Get-Date) - $State.StartTime).TotalSeconds } else { 0 }
    $spinnerFrames = @('|', '/', '-', '\')
    $frame = $spinnerFrames[$elapsed % $spinnerFrames.Count]
    $lines = New-Object System.Collections.Generic.List[string]

    if (-not [string]::IsNullOrWhiteSpace($State.StartMessage)) {
        [void]$lines.Add($State.StartMessage)
    }

    [void]$lines.Add('')
    if ($State.Completed) {
        [void]$lines.Add('后台任务已完成。')
    }
    else {
        [void]$lines.Add(("后台执行中 {0}  已运行 {1}s" -f $frame, $elapsed))
    }

    if (-not [string]::IsNullOrWhiteSpace($State.ProgressMessage)) {
        [void]$lines.Add($State.ProgressMessage)
    }

    if ($State.LogLines.Count -gt 0) {
        [void]$lines.Add('')
        foreach ($line in $State.LogLines) {
            [void]$lines.AddRange((Get-UiWrappedLines -Text $line))
        }
    }

    return ($lines -join [Environment]::NewLine)
}

function Get-UiWrappedLines {
    param(
        [string]$Text,
        [int]$MaxLength = 110
    )

    if ([string]::IsNullOrEmpty($Text)) {
        return @('')
    }

    $sourceLines = @($Text -split "`r?`n")
    $result = New-Object System.Collections.Generic.List[string]

    foreach ($sourceLine in $sourceLines) {
        if ([string]::IsNullOrEmpty($sourceLine)) {
            [void]$result.Add('')
            continue
        }

        $remaining = $sourceLine
        while ($remaining.Length -gt $MaxLength) {
            $candidateLength = [Math]::Min($MaxLength, $remaining.Length)
            $breakIndex = -1
            for ($i = $candidateLength - 1; $i -ge [Math]::Max(0, $candidateLength - 24); $i--) {
                $char = $remaining[$i]
                if ($char -match '[\s\\/\|\;\,\:\]\)]') {
                    $breakIndex = $i + 1
                    break
                }
            }
            if ($breakIndex -lt 1) {
                $breakIndex = $candidateLength
            }

            [void]$result.Add($remaining.Substring(0, $breakIndex).TrimEnd())
            $remaining = $remaining.Substring($breakIndex).TrimStart()
        }

        [void]$result.Add($remaining)
    }

    return @($result.ToArray())
}

function Get-DockerLogProgress {
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][string]$Line
    )

    if (-not $State.Telemetry) {
        $State | Add-Member -NotePropertyName Telemetry -NotePropertyValue ([ordered]@{
            DockerLayers = @{}
            BuildSteps   = @{}
        }) -Force
    }

    $dockerLine = $Line.Trim()
    $layers = $State.Telemetry.DockerLayers
    $buildSteps = $State.Telemetry.BuildSteps

    if ($dockerLine -match '^(?<layer>[0-9a-f]{4,64}):\s+(?<status>Pulling fs layer|Waiting|Download complete|Verifying Checksum|Pull complete|Already exists)$') {
        $layers[$matches['layer']] = [ordered]@{
            Status       = $matches['status']
            CurrentBytes = $null
            TotalBytes   = $null
        }
    }
    elseif ($dockerLine -match '^(?<layer>[0-9a-f]{4,64}):\s+(?<status>Downloading|Extracting)\s+\[[^\]]*\]\s+(?<current>\d+(?:\.\d+)?\s*[KMGT]?B)\/(?<total>\d+(?:\.\d+)?\s*[KMGT]?B)\s*$') {
        $layers[$matches['layer']] = [ordered]@{
            Status       = $matches['status']
            CurrentBytes = (Convert-SizeTextToBytes -Text $matches['current'])
            TotalBytes   = (Convert-SizeTextToBytes -Text $matches['total'])
        }
    }
    elseif ($dockerLine -match '^#(?<step>\d+)\s+\[(?<label>[^\]]+)\]') {
        $buildSteps[$matches['step']] = [ordered]@{
            Label  = $matches['label']
            Status = 'running'
        }
    }
    elseif ($dockerLine -match '^#(?<step>\d+)\s+DONE\s+') {
        $existing = if ($buildSteps.Contains($matches['step'])) { $buildSteps[$matches['step']] } else { [ordered]@{ Label = "步骤 $($matches['step'])"; Status = 'done' } }
        $existing.Status = 'done'
        $buildSteps[$matches['step']] = $existing
    }

    if ($layers.Count -gt 0) {
        $done = 0
        $downloading = 0
        $extracting = 0
        $waiting = 0
        [double]$knownCurrent = 0
        [double]$knownTotal = 0

        foreach ($entry in $layers.GetEnumerator()) {
            $item = $entry.Value
            switch ($item.Status) {
                'Pull complete' { $done += 1 }
                'Already exists' { $done += 1 }
                'Extracting' { $extracting += 1 }
                'Downloading' { $downloading += 1 }
                default { $waiting += 1 }
            }

            if ($null -ne $item.TotalBytes -and $item.TotalBytes -gt 0) {
                $knownTotal += [double]$item.TotalBytes
                if ($item.Status -in @('Pull complete', 'Already exists')) {
                    $knownCurrent += [double]$item.TotalBytes
                }
                elseif ($null -ne $item.CurrentBytes) {
                    $knownCurrent += [double]([Math]::Min($item.CurrentBytes, $item.TotalBytes))
                }
            }
        }

        $percent = $null
        if ($knownTotal -gt 0) {
            $percent = [Math]::Round(($knownCurrent / $knownTotal) * 100, 1)
        }
        elseif ($layers.Count -gt 0) {
            $percent = [Math]::Round(($done / [double]$layers.Count) * 100, 1)
        }

        $message = "镜像层进度：已完成 $done/$($layers.Count)"
        if ($downloading -gt 0 -or $extracting -gt 0) {
            $message += "，下载中 $downloading，解压中 $extracting"
        }
        elseif ($waiting -gt 0) {
            $message += "，等待中 $waiting"
        }
        if ($knownTotal -gt 0) {
            $message += "，已传输 $(Format-BytesForUi -Bytes $knownCurrent) / $(Format-BytesForUi -Bytes $knownTotal)"
        }

        return [pscustomobject]@{
            Message = $message
            Percent = $percent
        }
    }

    if ($buildSteps.Count -gt 0) {
        $done = @($buildSteps.GetEnumerator() | Where-Object { $_.Value.Status -eq 'done' }).Count
        $running = @($buildSteps.GetEnumerator() | Where-Object { $_.Value.Status -ne 'done' }).Count
        $percent = [Math]::Round(($done / [double]$buildSteps.Count) * 100, 1)
        return [pscustomobject]@{
            Message = "构建步骤进度：已完成 $done/$($buildSteps.Count)，进行中 $running"
            Percent = $percent
        }
    }

    return $null
}

function Update-ProgressFromLogLine {
    param(
        [Parameter(Mandatory)]$State,
        [string]$Line
    )

    if ([string]::IsNullOrWhiteSpace($Line)) {
        return
    }

    $message = $null
    $percent = $null
    $dockerProgress = Get-DockerLogProgress -State $State -Line $Line
    if ($dockerProgress) {
        $message = $dockerProgress.Message
        $percent = $dockerProgress.Percent
    }

    if ($null -eq $message -and $Line -match '(?i)(installing|downloading|extracting).*(\d{1,3}(?:\.\d+)?)%') {
        $message = $Line.Trim()
        $percent = [double]$matches[2]
    }
    elseif ($null -eq $message -and $Line -match '^\s*(\d{1,3})%\s') {
        $message = $Line.Trim()
        $percent = [double]$matches[1]
    }
    elseif ($null -eq $message -and $Line -match '(?i)(downloading|extracting|pull complete|download complete|already exists|exporting|naming to|resolving|unpacking)') {
        $message = $Line.Trim()
    }

    if ($null -eq $message) {
        return
    }

    $effectivePercent = if ($null -ne $percent) { $percent } else { $State.ProgressBar.Value }
    $State.ProgressMessage = $message
    Set-ProgressVisual -TextControl $State.ProgressText -BarControl $State.ProgressBar -Message $message -Percent $effectivePercent -Indeterminate:$false
}

function Start-LongUiAction {
    param(
        [Parameter(Mandatory)][string]$StartMessage,
        [Parameter(Mandatory)]$OutputControl,
        [Parameter(Mandatory)]$ProgressTextControl,
        [Parameter(Mandatory)]$ProgressBarControl,
        [Parameter(Mandatory)][scriptblock]$Action,
        $Payload = $null,
        [scriptblock]$OnComplete = $null,
        [string]$FailureMessage = '操作执行失败，请查看日志。'
    )

    if ($script:ActiveLongOperation) {
        Show-UiError '当前已有一个后台任务正在执行，请等待它完成后再试。'
        return $false
    }

    $outputCollection = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $inputCollection = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $inputCollection.Complete()
    $ps = [System.Management.Automation.PowerShell]::Create()
    $actionSource = $Action.ToString()
    $null = $ps.AddScript({
        param($corePath, $actionText, $payload)
        $ErrorActionPreference = 'Stop'
        if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
            $PSNativeCommandUseErrorActionPreference = $false
        }
        . $corePath
        function Write-UiActionLog {
            param([string]$Message)
            [pscustomobject]@{ Kind = 'log'; Message = $Message }
        }
        function Write-UiActionProgress {
            param(
                [int]$Percent,
                [string]$Message
            )
            [pscustomobject]@{ Kind = 'progress'; Percent = $Percent; Message = $Message }
        }
        function New-UiActionResult {
            param(
                [int]$ExitCode,
                [string]$Output = '',
                [string]$OpenUrl = ''
            )
            [pscustomobject]@{ Kind = 'result'; ExitCode = $ExitCode; Output = $Output; OpenUrl = $OpenUrl }
        }

        try {
            $emittedAny = $false
            $emittedResult = $false
            & ([scriptblock]::Create($actionText)) $payload | ForEach-Object {
                $emittedAny = $true
                if ($null -eq $_) {
                    return
                }

                if ($_.PSObject.Properties.Name -contains 'Kind') {
                    if ($_.Kind -eq 'result') {
                        $emittedResult = $true
                    }
                    Write-Output $_
                    return
                }

                if ($_.PSObject.Properties.Name -contains 'Output' -and $_.PSObject.Properties.Name -contains 'ExitCode') {
                    $emittedResult = $true
                    Write-Output (New-UiActionResult -ExitCode $_.ExitCode -Output $_.Output)
                    return
                }

                if ($_ -is [bool]) {
                    $emittedResult = $true
                    Write-Output (New-UiActionResult -ExitCode $(if ($_ ) { 0 } else { 1 }) -Output $(if ($_ ) { '操作已完成。' } else { '操作失败。' }))
                    return
                }

                $text = ($_ | Out-String).Trim()
                if (-not [string]::IsNullOrWhiteSpace($text)) {
                    Write-Output (Write-UiActionLog $text)
                }
            }

            if (-not $emittedAny) {
                Write-Output (New-UiActionResult -ExitCode 0 -Output '操作已完成。')
            }
            elseif (-not $emittedResult) {
                Write-Output (New-UiActionResult -ExitCode 0 -Output '操作已完成。')
            }
        }
        catch {
            Write-Output (New-UiActionResult -ExitCode 1 -Output ('错误：' + $_.Exception.Message))
        }
    }).AddArgument($coreScript).AddArgument($actionSource).AddArgument($Payload)

    $async = $ps.BeginInvoke($inputCollection, $outputCollection)
    $script:ActiveLongOperation = [pscustomobject]@{
        StartMessage     = $StartMessage
        StartTime        = Get-Date
        OutputControl    = $OutputControl
        ProgressText     = $ProgressTextControl
        ProgressBar      = $ProgressBarControl
        PowerShell       = $ps
        AsyncResult      = $async
        OutputCollection = $outputCollection
        LastIndex        = 0
        LogLines         = New-Object System.Collections.Generic.List[string]
        Telemetry        = [ordered]@{ DockerLayers = @{}; BuildSteps = @{} }
        ProgressMessage  = '已切换到后台执行，界面不会卡住。'
        FinalResult      = $null
        OnComplete       = $OnComplete
        FailureMessage   = $FailureMessage
        Completed        = $false
    }

    Set-LongOperationControlsEnabled -Enabled $false
    Set-ProgressVisual -TextControl $ProgressTextControl -BarControl $ProgressBarControl -Message '后台执行中...' -Percent 0 -Indeterminate:$true
    Set-WpfText -Control $OutputControl -Value (Format-LongOperationText -State $script:ActiveLongOperation)
    $script:LongOperationTimer.Start()
    return $true
}

function Get-UiDependencySummary {
    if ($script:LatestDependencySummary) {
        return $script:LatestDependencySummary
    }
    return (Get-FallbackDependencySummary)
}

function Convert-DependencySummaryToText {
    param([Parameter(Mandatory)]$Summary)

    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add(("Docker CLI：" + $(if ($Summary.DockerInstalled) { "已安装" } else { "未安装" })))
    [void]$lines.Add(("Docker daemon：" + $(if ($Summary.DockerRunning) { "已启动" } else { "未启动" })))
    [void]$lines.Add(("WSL：" + $(if ($Summary.WslReady) { "可用" } else { "不可用/未启用" })))
    [void]$lines.Add(("NVIDIA GPU：" + $(if ($Summary.NvidiaReady) { "已检测到" } else { "未检测到或驱动不可用" })))
    [void]$lines.Add(("vLLM 镜像：" + $(if ($Summary.VllmImageReady) { "已存在" } else { "未下载" })))
    [void]$lines.Add(("Open WebUI 镜像：" + $(if ($Summary.OpenWebUiReady) { "已存在" } else { "未下载" })))
    [void]$lines.Add(("ComfyUI 镜像：" + $(if ($Summary.ComfyUiReady) { "已存在" } else { "未构建" })))
    if ($script:DependencySummaryPending) {
        [void]$lines.Add("")
        [void]$lines.Add("正在后台刷新依赖状态...")
    }
    return ($lines -join [Environment]::NewLine)
}

function Start-DependencySummaryRefresh {
    param([switch]$Refresh)

    if ($script:DependencySummaryWorker -and -not $script:DependencySummaryWorker.AsyncResult.IsCompleted) {
        $script:DependencySummaryPending = $true
        return
    }

    $script:DependencySummaryPending = $true
    $escapedCore = $coreScript.Replace("'", "''")
    $refreshLiteral = if ($Refresh) { '$true' } else { '$false' }
    $ps = [System.Management.Automation.PowerShell]::Create()
    $scriptText = @"
`$ErrorActionPreference = 'Stop'
. '$escapedCore'
Get-DependencySummary -Refresh:$refreshLiteral | ConvertTo-Json -Compress
"@
    $null = $ps.AddScript($scriptText)
    $async = $ps.BeginInvoke()
    $script:DependencySummaryWorker = [pscustomobject]@{
        PowerShell = $ps
        AsyncResult = $async
    }
    $script:DependencyPollTimer.Start()
}

function Set-WpfText {
    param(
        [Parameter(Mandatory)]$Control,
        [string]$Value,
        [switch]$ScrollToEnd
    )

    $Control.Text = $Value
    if ($Control -is [System.Windows.Controls.TextBox]) {
        if ($ScrollToEnd) {
            $Control.CaretIndex = $Control.Text.Length
            $Control.ScrollToEnd()
        }
        else {
            $Control.CaretIndex = 0
            $Control.ScrollToHome()
        }
    }
}

function Append-WpfText {
    param(
        [Parameter(Mandatory)]$Control,
        [string]$Value
    )

    $existing = if ([string]::IsNullOrWhiteSpace($Control.Text)) { '' } else { $Control.Text.TrimEnd() + [Environment]::NewLine + [Environment]::NewLine }
    Set-WpfText -Control $Control -Value ($existing + $Value) -ScrollToEnd
}

$script:DependencyPollTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:DependencyPollTimer.Interval = [TimeSpan]::FromMilliseconds(180)
$script:DependencyPollTimer.Add_Tick({
    if (-not $script:DependencySummaryWorker) {
        $script:DependencyPollTimer.Stop()
        return
    }
    if (-not $script:DependencySummaryWorker.AsyncResult.IsCompleted) {
        return
    }

    try {
        $result = $script:DependencySummaryWorker.PowerShell.EndInvoke($script:DependencySummaryWorker.AsyncResult)
        $json = (($result | ForEach-Object { $_.ToString() }) -join '').Trim()
        if ($json) {
            $summary = $json | ConvertFrom-Json
            $script:LatestDependencySummary = $summary
            $script:DependencySummaryCache = $summary
            $script:DependencySummaryCacheTime = Get-Date
        }
    }
    catch {
        if (-not $script:LatestDependencySummary) {
            $script:LatestDependencySummary = Get-FallbackDependencySummary
        }
    }
    finally {
        $script:DependencySummaryPending = $false
        if ($script:DependencySummaryWorker.PowerShell) {
            $script:DependencySummaryWorker.PowerShell.Dispose()
        }
        $script:DependencySummaryWorker = $null
        $script:DependencyPollTimer.Stop()
    }

    Update-DockerBannerWpf
    Refresh-DependencyStatus
    Request-CreateStateRefresh -Immediate
})

function Set-NavActive {
    param(
        [Parameter(Mandatory)]$Button,
        [bool]$Active
    )

    if ($Active) {
        $Button.Background = $script:BrushMap.NavActiveBackground
        $Button.BorderBrush = $script:BrushMap.NavActiveBorder
        $Button.Foreground = $script:BrushMap.NavActiveForeground
        $Button.FontWeight = [System.Windows.FontWeights]::SemiBold
    }
    else {
        $Button.Background = $script:BrushMap.NavIdleBackground
        $Button.BorderBrush = $script:BrushMap.NavIdleBorder
        $Button.Foreground = $script:BrushMap.NavIdleForeground
        $Button.FontWeight = [System.Windows.FontWeights]::Normal
    }
}

function Show-Page {
    param([ValidateSet('Create','Deps','Vllm')][string]$Page)

    $CreatePage.Visibility = if ($Page -eq 'Create') { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $DepsPage.Visibility   = if ($Page -eq 'Deps') { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    $VllmPage.Visibility   = if ($Page -eq 'Vllm') { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }

    Set-NavActive -Button $NavCreateButton -Active ($Page -eq 'Create')
    Set-NavActive -Button $NavDepsButton -Active ($Page -eq 'Deps')
    Set-NavActive -Button $NavVllmButton -Active ($Page -eq 'Vllm')
}

function Update-DockerBannerWpf {
    param([switch]$Refresh)

    if ($Refresh) {
        Start-DependencySummaryRefresh -Refresh
    }

    $summary = Get-UiDependencySummary
    if ($summary.DockerRunning) {
        $StatusBanner.Background = $script:BrushMap.BannerGoodBackground
        $StatusBanner.BorderBrush = $script:BrushMap.BannerGoodBorder
        $StatusBannerText.Foreground = $script:BrushMap.BannerGoodForeground
        $StatusBannerText.Text = 'Docker 已启动，容器相关功能可以正常使用。'
        $StartDockerButton.IsEnabled = $false
    }
    else {
        $StatusBanner.Background = $script:BrushMap.BannerWarnBackground
        $StatusBanner.BorderBrush = $script:BrushMap.BannerWarnBorder
        $StatusBannerText.Foreground = $script:BrushMap.BannerWarnForeground
        $StatusBannerText.Text = $(if ($script:DependencySummaryPending) { '正在后台检测 Docker 与镜像状态，请稍候…' } else { 'Docker 当前未启动，软件仍可继续使用，但创建和运行容器前需要先启动 Docker。' })
        $StartDockerButton.IsEnabled = $true
    }
}

function Refresh-DependencyStatus {
    param([switch]$Refresh)
    if ($Refresh) {
        Start-DependencySummaryRefresh -Refresh
    }
    Set-WpfText -Control $DepsStatusBox -Value (Convert-DependencySummaryToText -Summary (Get-UiDependencySummary))
}

function Set-ValidationState {
    param(
        [ValidateSet('neutral','good','warn','bad')][string]$Level,
        [string]$Label
    )

    switch ($Level) {
        'good' {
            $ValidationDot.Background = $script:BrushMap.ValidationGood
            $ValidationStateText.Foreground = $script:BrushMap.ValidationGoodText
        }
        'warn' {
            $ValidationDot.Background = $script:BrushMap.ValidationWarn
            $ValidationStateText.Foreground = $script:BrushMap.ValidationWarnText
        }
        'bad' {
            $ValidationDot.Background = $script:BrushMap.ValidationBad
            $ValidationStateText.Foreground = $script:BrushMap.ValidationBadText
        }
        default {
            $ValidationDot.Background = $script:BrushMap.ValidationNeutral
            $ValidationStateText.Foreground = $script:BrushMap.ValidationNeutralText
        }
    }

    $ValidationStateText.Text = $Label
}

function Get-SelectedMode {
    $item = $ModelTypeCombo.SelectedItem
    if ($item -is [System.Windows.Controls.ComboBoxItem]) {
        return [string]$item.Content
    }
    return [string]$ModelTypeCombo.Text
}

function Get-DefaultPortForMode {
    param([string]$Mode)
    if ($Mode -eq 'vLLM') { return 4100 }
    return 9983
}

function Update-CreateState {
    $mode = Get-SelectedMode
    $rawPath = $ModelPathBox.Text.Trim().Trim('"')
    $portText = $PortBox.Text.Trim()
    $validationLines = New-Object System.Collections.Generic.List[string]
    $previewLines = New-Object System.Collections.Generic.List[string]
    $summary = Get-UiDependencySummary

    $script:CurrentResolvedModelInfo = $null
    $script:CurrentModelCandidates = @()
    $script:CurrentSourceType = ''
    $script:CurrentResolvedPath = ''

    [void]$validationLines.Add(('Docker daemon：' + $(if ($summary.DockerRunning) { '已启动' } elseif ($summary.DockerInstalled) { '未启动' } else { '未安装' })))

    $parsedPort = 0
    $portIsValid = [int]::TryParse($portText, [ref]$parsedPort)
    if ($portIsValid) {
        $listener = Get-NetTCPConnection -State Listen -LocalPort $parsedPort -ErrorAction SilentlyContinue
        [void]$validationLines.Add(('端口 ' + $parsedPort + '：' + $(if ($listener) { '已被占用' } else { '可用' })))
    }
    else {
        [void]$validationLines.Add('端口：格式无效')
    }

    if ([string]::IsNullOrWhiteSpace($rawPath)) {
        $script:CurrentValidationLevel = 'neutral'
        $script:CurrentValidationMessage = '待检查'
        Set-ValidationState -Level 'neutral' -Label '待检查'
        [void]$validationLines.Add('模型路径：未填写')
        Set-WpfText -Control $ValidationBox -Value ($validationLines -join [Environment]::NewLine)
        Set-WpfText -Control $RiskBox -Value '请选择模型路径。程序会递归识别 Hugging Face、ModelScope 以及直接模型目录等常见结构，并给出风险提示。'
        Set-WpfText -Control $PreviewBox -Value '填写模型路径后，这里会显示创建预览。'
        return
    }

    if (-not (Test-Path $rawPath)) {
        $script:CurrentValidationLevel = 'bad'
        $script:CurrentValidationMessage = '模型路径不存在'
        Set-ValidationState -Level 'bad' -Label '无效'
        [void]$validationLines.Add('模型路径：不存在')
        Set-WpfText -Control $ValidationBox -Value ($validationLines -join [Environment]::NewLine)
        Set-WpfText -Control $RiskBox -Value '当前路径在本机上不存在，程序不会直接创建。请确认路径是否正确，或重新选择模型目录。'
        Set-WpfText -Control $PreviewBox -Value '当前选择的模型路径不存在。'
        return
    }

    if (-not $portIsValid) {
        $script:CurrentValidationLevel = 'bad'
        $script:CurrentValidationMessage = '端口格式无效'
        Set-ValidationState -Level 'bad' -Label '无效'
        [void]$validationLines.Add('模型路径：已填写')
        Set-WpfText -Control $ValidationBox -Value ($validationLines -join [Environment]::NewLine)
        Set-WpfText -Control $RiskBox -Value '端口必须是整数。请先修正端口后再创建模型服务。'
        Set-WpfText -Control $PreviewBox -Value '端口格式无效，暂时无法生成创建预览。'
        return
    }

    if ($mode -eq 'vLLM') {
        $candidates = @(Get-VllmModelCandidates -ModelPath $rawPath)
        $info = if ($candidates.Count -gt 0) { $candidates[0] } else { $null }
        if ($info) {
            $script:CurrentResolvedModelInfo = $info
            $script:CurrentModelCandidates = $candidates
            $script:CurrentSourceType = $info.SourceType
            $script:CurrentResolvedPath = $info.ResolvedPath
            $baseName = Ensure-UniqueName -BaseName (Get-Slug $info.ServedName)
            $script:CurrentValidationLevel = 'good'
            $script:CurrentValidationMessage = 'vLLM 模型目录可识别'
            Set-ValidationState -Level 'good' -Label '正常'
            [void]$validationLines.Add('模型目录：可识别为 vLLM 模型')
            if ($candidates.Count -gt 1) {
                [void]$validationLines.Add("识别结果：检测到 $($candidates.Count) 个可用模型")
            }
            [void]$validationLines.Add('来源类型：' + $info.SourceType)
            [void]$validationLines.Add('实际解析目录：' + $info.ResolvedPath)
            if ($candidates.Count -gt 1) {
                $ports = Get-BatchPorts -StartPort $parsedPort -Count ([Math]::Min($candidates.Count, 6))
                [void]$previewLines.Add("已检测到 $($candidates.Count) 个模型。点击创建后可多选。")
                for ($i = 0; $i -lt [Math]::Min($candidates.Count, 6); $i++) {
                    [void]$previewLines.Add((" - {0}  ->  API http://127.0.0.1:{1}/v1" -f $candidates[$i].ServedName, $ports[$i]))
                }
                if ($candidates.Count -gt 6) {
                    [void]$previewLines.Add(' - ...其余模型会在多选窗口中显示')
                }
                [void]$previewLines.Add('共享前端：http://127.0.0.1:3000')
                Set-WpfText -Control $RiskBox -Value '已检测到多个 vLLM 模型。点击“创建模型服务”后，程序会弹出多选窗口，让你选择要创建的模型，并从当前端口开始自动分配可用 API 端口，统一接入共享 Open WebUI。'
            }
            else {
                [void]$previewLines.Add('后端容器：' + $baseName + '-vllm')
                [void]$previewLines.Add('服务模型名：' + $info.ServedName)
                [void]$previewLines.Add('来源类型：' + $info.SourceType)
                [void]$previewLines.Add('实际解析目录：' + $info.ResolvedPath)
                [void]$previewLines.Add('API 地址：http://127.0.0.1:' + $parsedPort + '/v1')
                [void]$previewLines.Add('共享前端：http://127.0.0.1:3000')
                Set-WpfText -Control $RiskBox -Value '已检测到 vLLM 常见配置文件（config.json 或 params.json）。如果你选择的是 Hugging Face 或 ModelScope 的外层缓存目录，程序也会继续向内递归定位真正可用的模型目录。'
            }
        }
        else {
            $script:CurrentValidationLevel = 'warn'
            $script:CurrentValidationMessage = '未检测到 vLLM 常见配置文件'
            Set-ValidationState -Level 'warn' -Label '有风险'
            [void]$validationLines.Add('模型目录：未识别到 config.json 或 params.json')
            [void]$previewLines.Add('程序仍会尝试按当前路径创建 vLLM 服务，但成功率取决于目录结构是否完整。')
            Set-WpfText -Control $RiskBox -Value 'vLLM 通常要求模型目录内包含 config.json 或 params.json。当前没有识别到这些文件；如果模型目录结构特殊，你仍然可以执意继续，但创建后可能无法正常启动。'
        }
    }
    else {
        $candidates = @(Get-DiffusersModelCandidates -ModelPath $rawPath)
        $info = if ($candidates.Count -gt 0) { $candidates[0] } else { $null }
        $displayName = if ($info) { $info.DisplayName } else { Split-Path $rawPath -Leaf }
        $containerName = Ensure-UniqueName -BaseName ((Get-Slug $displayName) + '-comfyui')
        $outputPath = Join-Path $dataRoot "$containerName\workspace"
        if ($info) {
            $script:CurrentResolvedModelInfo = $info
            $script:CurrentModelCandidates = $candidates
            $script:CurrentSourceType = $info.SourceType
            $script:CurrentResolvedPath = $info.ResolvedPath
            $script:CurrentValidationLevel = 'good'
            $script:CurrentValidationMessage = '图像模型目录可识别'
            Set-ValidationState -Level 'good' -Label '正常'
            [void]$validationLines.Add('模型目录：可识别为 ComfyUI 可挂载的图像模型')
            if ($candidates.Count -gt 1) {
                [void]$validationLines.Add("识别结果：检测到 $($candidates.Count) 个可用模型")
            }
            [void]$validationLines.Add('来源类型：' + $info.SourceType)
            [void]$validationLines.Add('实际解析目录：' + $info.ResolvedPath)
            if ($candidates.Count -gt 1) {
                $ports = Get-BatchPorts -StartPort $parsedPort -Count ([Math]::Min($candidates.Count, 6))
                [void]$previewLines.Add("已检测到 $($candidates.Count) 个模型。点击创建后可多选。")
                for ($i = 0; $i -lt [Math]::Min($candidates.Count, 6); $i++) {
                    [void]$previewLines.Add((" - {0}  ->  http://127.0.0.1:{1}" -f $candidates[$i].DisplayName, $ports[$i]))
                }
                if ($candidates.Count -gt 6) {
                    [void]$previewLines.Add(' - ...其余模型会在多选窗口中显示')
                }
                Set-WpfText -Control $RiskBox -Value '已检测到多个图像模型。点击“创建模型服务”后，程序会弹出多选窗口，让你选择要创建的模型，并从当前端口开始自动分配可用端口，分别创建 ComfyUI 服务。'
            }
            else {
                Set-WpfText -Control $RiskBox -Value '已检测到常见图像模型目录结构。程序会使用 ComfyUI 作为默认前端，并把识别到的模型目录挂载到 ComfyUI 可访问的位置。某些模型家族仍可能需要对应工作流或自定义节点。'
            }
        }
        else {
            $script:CurrentValidationLevel = 'warn'
            $script:CurrentValidationMessage = '未检测到常见图像模型结构'
            Set-ValidationState -Level 'warn' -Label '有风险'
            [void]$validationLines.Add('模型目录：未识别到常见图像模型结构')
            Set-WpfText -Control $RiskBox -Value '当前没有识别到常见的 diffusers / 图像模型结构。程序仍然可以尝试创建 ComfyUI 服务，但如果目录结构不完整，创建后可能无法在默认节点里直接使用。'
        }
        if ($candidates.Count -le 1) {
            [void]$previewLines.Add('前端容器：' + $containerName)
            [void]$previewLines.Add('访问地址：http://127.0.0.1:' + $parsedPort)
            [void]$previewLines.Add('工作目录：' + $outputPath)
            if ($info) {
                [void]$previewLines.Add('来源类型：' + $info.SourceType)
                [void]$previewLines.Add('实际解析目录：' + $info.ResolvedPath)
            }
        }
    }

    Set-WpfText -Control $ValidationBox -Value ($validationLines -join [Environment]::NewLine)
    Set-WpfText -Control $PreviewBox -Value ($previewLines -join [Environment]::NewLine)
}

$script:CreateStateTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:CreateStateTimer.Interval = [TimeSpan]::FromMilliseconds(220)
$script:CreateStateTimer.Add_Tick({
    $script:CreateStateTimer.Stop()
    Update-CreateState
})

function Request-CreateStateRefresh {
    param([switch]$Immediate)

    $script:CreateStateTimer.Stop()
    if ($Immediate) {
        Update-CreateState
    }
    else {
        $script:CreateStateTimer.Start()
    }
}

function Confirm-RiskyCreate {
    param([string]$Mode)

    $message = if ($Mode -eq 'vLLM') {
        '当前没有识别到 vLLM 的常见配置文件。继续创建有可能启动失败。你确定仍要继续吗？'
    }
    else {
        '当前没有识别到常见的图像模型结构。继续创建有可能无法在 ComfyUI 中正常使用。你确定仍要继续吗？'
    }

    $result = [System.Windows.MessageBox]::Show(
        $message,
        '创建前确认',
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Warning
    )

    return ($result -eq [System.Windows.MessageBoxResult]::Yes)
}

function Confirm-UiAction {
    param(
        [string]$Message,
        [string]$Title = '模型控制中心'
    )

    $result = [System.Windows.MessageBox]::Show(
        $Message,
        $Title,
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )

    return ($result -eq [System.Windows.MessageBoxResult]::Yes)
}

function Get-BatchPorts {
    param(
        [int]$StartPort,
        [int]$Count
    )

    $ports = New-Object System.Collections.Generic.List[int]
    $reserved = @{}
    $candidate = [Math]::Max($StartPort, 1)
    while ($ports.Count -lt $Count) {
        if (-not $reserved.ContainsKey($candidate)) {
            $listener = Get-NetTCPConnection -State Listen -LocalPort $candidate -ErrorAction SilentlyContinue
            if (-not $listener) {
                [void]$ports.Add($candidate)
                $reserved[$candidate] = $true
            }
        }
        $candidate += 1
    }
    return @($ports)
}

$script:LongOperationTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:LongOperationTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$script:LongOperationTimer.Add_Tick({
    if (-not $script:ActiveLongOperation) {
        $script:LongOperationTimer.Stop()
        return
    }

    $state = $script:ActiveLongOperation

    while ($state.LastIndex -lt $state.OutputCollection.Count) {
        $item = $state.OutputCollection[$state.LastIndex]
        $state.LastIndex += 1
        if ($null -eq $item) { continue }

        $kind = if ($item.PSObject.Properties.Name -contains 'Kind') { [string]$item.Kind } else { '' }
        switch ($kind) {
            'log' {
                if (-not [string]::IsNullOrWhiteSpace($item.Message)) {
                    $message = [string]$item.Message
                    [void]$state.LogLines.Add($message)
                    Update-ProgressFromLogLine -State $state -Line $message
                }
            }
            'progress' {
                $message = if ($item.PSObject.Properties.Name -contains 'Message') { [string]$item.Message } else { '后台执行中...' }
                $percent = if ($item.PSObject.Properties.Name -contains 'Percent') { [double]$item.Percent } else { 0 }
                $state.ProgressMessage = $message
                Set-ProgressVisual -TextControl $state.ProgressText -BarControl $state.ProgressBar -Message $message -Percent $percent -Indeterminate:$false
            }
            'result' {
                $state.FinalResult = $item
            }
            default {
                $text = $item.ToString()
                if (-not [string]::IsNullOrWhiteSpace($text)) {
                    [void]$state.LogLines.Add($text)
                }
            }
        }
    }

    Set-WpfText -Control $state.OutputControl -Value (Format-LongOperationText -State $state)

    if (-not $state.AsyncResult.IsCompleted) {
        return
    }

    $script:LongOperationTimer.Stop()
    $state.Completed = $true

    try {
        $null = $state.PowerShell.EndInvoke($state.AsyncResult)
    }
    catch {
        if (-not $state.FinalResult) {
            $state.FinalResult = [pscustomobject]@{ Kind = 'result'; ExitCode = 1; Output = ('错误：' + $_.Exception.Message); OpenUrl = '' }
        }
    }

    while ($state.LastIndex -lt $state.OutputCollection.Count) {
        $item = $state.OutputCollection[$state.LastIndex]
        $state.LastIndex += 1
        if ($null -eq $item) { continue }
        if ($item.PSObject.Properties.Name -contains 'Kind' -and $item.Kind -eq 'result') {
            $state.FinalResult = $item
        }
        elseif ($item.PSObject.Properties.Name -contains 'Kind' -and $item.Kind -eq 'log' -and -not [string]::IsNullOrWhiteSpace($item.Message)) {
            $message = [string]$item.Message
            [void]$state.LogLines.Add($message)
            Update-ProgressFromLogLine -State $state -Line $message
        }
    }

    if (-not $state.FinalResult) {
        $state.FinalResult = [pscustomobject]@{ Kind = 'result'; ExitCode = 0; Output = '操作已完成。'; OpenUrl = '' }
    }

    if (-not [string]::IsNullOrWhiteSpace($state.FinalResult.Output)) {
        $finalOutput = [string]$state.FinalResult.Output
        if ($state.LogLines.Count -eq 0 -or $state.LogLines[$state.LogLines.Count - 1] -ne $finalOutput) {
            [void]$state.LogLines.Add($finalOutput)
        }
    }

    if ($state.FinalResult.ExitCode -eq 0) {
        Set-ProgressVisual -TextControl $state.ProgressText -BarControl $state.ProgressBar -Message '已完成' -Percent 100 -Indeterminate:$false
    }
    else {
        Set-ProgressVisual -TextControl $state.ProgressText -BarControl $state.ProgressBar -Message '执行失败' -Percent 100 -Indeterminate:$false
    }

    Set-WpfText -Control $state.OutputControl -Value (Format-LongOperationText -State $state)

    try {
        if ($state.OnComplete) {
            & $state.OnComplete $state.FinalResult
        }
        if ($state.FinalResult.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($state.FinalResult.OpenUrl)) {
            Start-Process $state.FinalResult.OpenUrl | Out-Null
        }
        if ($state.FinalResult.ExitCode -ne 0) {
            Show-UiError $state.FailureMessage
        }
    }
    finally {
        if ($state.PowerShell) {
            $state.PowerShell.Dispose()
        }
        Set-LongOperationControlsEnabled -Enabled $true
        $script:ActiveLongOperation = $null
        Update-DockerBannerWpf -Refresh
        Refresh-DependencyStatus
        Request-CreateStateRefresh -Immediate
    }
})

function Show-MultiModelSelectionDialog {
    param(
        [System.Windows.Window]$OwnerWindow,
        [string]$Mode,
        [object[]]$Candidates,
        [int]$BasePort
    )

    if (-not $Candidates -or $Candidates.Count -eq 0) {
        return @()
    }

    $previewPorts = Get-BatchPorts -StartPort $BasePort -Count $Candidates.Count
    $dialogXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="选择要创建的模型"
        Width="760"
        Height="620"
        WindowStartupLocation="CenterOwner"
        ResizeMode="NoResize"
        Background="#F4F7F5"
        FontFamily="Microsoft YaHei UI">
    <Grid Margin="18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <TextBlock x:Name="DialogTitle"
                   Text="检测到多个模型"
                   FontSize="22"
                   FontWeight="SemiBold"
                   Foreground="#173024"/>
        <TextBlock x:Name="DialogHint"
                   Grid.Row="1"
                   Margin="0,10,0,14"
                   TextWrapping="Wrap"
                   FontSize="13"
                   Foreground="#55645A"/>
        <Border Grid.Row="2"
                CornerRadius="16"
                BorderThickness="1"
                BorderBrush="#D7E2DA"
                Background="White"
                Padding="12">
            <ScrollViewer VerticalScrollBarVisibility="Auto">
                <StackPanel x:Name="ItemsHost"/>
            </ScrollViewer>
        </Border>
        <Grid Grid.Row="3" Margin="0,16,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Button x:Name="SelectAllButton" Grid.Column="1" Content="全选" Width="88" Height="36" Margin="0,0,10,0"/>
            <Button x:Name="ClearAllButton" Grid.Column="2" Content="清空" Width="88" Height="36" Margin="0,0,10,0"/>
            <Button x:Name="CancelButton" Grid.Column="3" Content="取消" Width="96" Height="36" Margin="0,0,10,0"/>
            <Button x:Name="OkButton" Grid.Column="4" Content="开始创建" Width="110" Height="36"/>
        </Grid>
    </Grid>
</Window>
"@

    [xml]$dialogXml = $dialogXaml
    $dialogReader = New-Object System.Xml.XmlNodeReader $dialogXml
    $dialog = [Windows.Markup.XamlReader]::Load($dialogReader)
    if ($OwnerWindow) {
        $dialog.Owner = $OwnerWindow
    }

    $itemsHost = $dialog.FindName('ItemsHost')
    $selectAllButton = $dialog.FindName('SelectAllButton')
    $clearAllButton = $dialog.FindName('ClearAllButton')
    $cancelButton = $dialog.FindName('CancelButton')
    $okButton = $dialog.FindName('OkButton')
    $dialogHint = $dialog.FindName('DialogHint')

    if ($Mode -eq 'vLLM') {
        $dialogHint.Text = "检测到 $($Candidates.Count) 个 vLLM 模型。请勾选要创建的模型；程序会从端口 $BasePort 开始自动跳过已占用端口，并统一接入共享 Open WebUI。"
    }
    else {
        $dialogHint.Text = "检测到 $($Candidates.Count) 个图像模型。请勾选要创建的模型；程序会从端口 $BasePort 开始自动跳过已占用端口，并分别创建 ComfyUI 服务。"
    }

    $checkBoxes = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $Candidates.Count; $i++) {
        $candidate = $Candidates[$i]
        $port = $previewPorts[$i]

        $rowBorder = New-Object System.Windows.Controls.Border
        $rowBorder.CornerRadius = [System.Windows.CornerRadius]::new(12)
        $rowBorder.BorderBrush = (New-Brush '#E1E8E3')
        $rowBorder.BorderThickness = [System.Windows.Thickness]::new(1)
        $rowBorder.Background = (New-Brush '#FBFCFB')
        $rowBorder.Padding = [System.Windows.Thickness]::new(12)
        $rowBorder.Margin = [System.Windows.Thickness]::new(0,0,0,10)

        $dock = New-Object System.Windows.Controls.DockPanel
        $dock.LastChildFill = $true

        $check = New-Object System.Windows.Controls.CheckBox
        $check.IsChecked = $true
        $check.VerticalAlignment = 'Top'
        $check.Margin = [System.Windows.Thickness]::new(0,4,12,0)
        $check.Tag = $candidate
        [void]$checkBoxes.Add($check)
        [System.Windows.Controls.DockPanel]::SetDock($check, 'Left')

        $textStack = New-Object System.Windows.Controls.StackPanel
        $textStack.Orientation = 'Vertical'

        $title = New-Object System.Windows.Controls.TextBlock
        $title.Text = $candidate.DisplayName
        $title.FontSize = 14
        $title.FontWeight = 'SemiBold'
        $title.Foreground = (New-Brush '#173024')

        $meta = New-Object System.Windows.Controls.TextBlock
        $meta.Margin = [System.Windows.Thickness]::new(0,4,0,0)
        $meta.FontSize = 12.5
        $meta.Foreground = (New-Brush '#5A675E')
        $meta.TextWrapping = 'Wrap'
        if ($Mode -eq 'vLLM') {
            $meta.Text = "服务名：$($candidate.ServedName)    预计 API 端口：$port`n来源：$($candidate.SourceType)`n$($candidate.ResolvedPath)"
        }
        else {
            $meta.Text = "预计访问端口：$port`n来源：$($candidate.SourceType)`n$($candidate.ResolvedPath)"
        }

        [void]$textStack.Children.Add($title)
        [void]$textStack.Children.Add($meta)
        [void]$dock.Children.Add($check)
        [void]$dock.Children.Add($textStack)
        $rowBorder.Child = $dock
        [void]$itemsHost.Children.Add($rowBorder)
    }

    $selectAllButton.Add_Click({
        foreach ($cb in $checkBoxes) { $cb.IsChecked = $true }
    })
    $clearAllButton.Add_Click({
        foreach ($cb in $checkBoxes) { $cb.IsChecked = $false }
    })
    $cancelButton.Add_Click({
        $dialog.DialogResult = $false
        $dialog.Close()
    })
    $okButton.Add_Click({
        $selectedCount = @($checkBoxes | Where-Object { $_.IsChecked }).Count
        if ($selectedCount -le 0) {
            [System.Windows.MessageBox]::Show('请至少选择一个模型。', '选择模型', [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information) | Out-Null
            return
        }
        $dialog.DialogResult = $true
        $dialog.Close()
    })

    $dialog.ShowDialog() | Out-Null
    if (-not $dialog.DialogResult) {
        return @()
    }

    return @($checkBoxes | Where-Object { $_.IsChecked } | ForEach-Object { $_.Tag })
}

function Invoke-CreateModel {
    $mode = Get-SelectedMode
    $rawPath = $ModelPathBox.Text.Trim().Trim('"')
    $portText = $PortBox.Text.Trim()
    $port = 0

    Update-CreateState

    if ([string]::IsNullOrWhiteSpace($rawPath) -or -not (Test-Path $rawPath)) {
        Show-UiError '请先选择一个存在的模型目录。'
        return
    }
    if (-not [int]::TryParse($portText, [ref]$port)) {
        Show-UiError '端口格式无效，请输入整数端口。'
        return
    }
    $hasMultipleCandidates = ($script:CurrentModelCandidates -and $script:CurrentModelCandidates.Count -gt 1)
    $listener = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue
    if ($listener -and -not $hasMultipleCandidates) {
        Show-UiError "端口 $port 已被占用，请换一个端口后再创建。"
        return
    }
    if ($script:CurrentValidationLevel -eq 'warn' -and -not (Confirm-RiskyCreate -Mode $mode)) {
        return
    }

    $selectedTargets = @()
    if ($hasMultipleCandidates) {
        $selectedTargets = @(Show-MultiModelSelectionDialog -OwnerWindow $window -Mode $mode -Candidates $script:CurrentModelCandidates -BasePort $port)
        if (-not $selectedTargets -or $selectedTargets.Count -eq 0) {
            Set-WpfText -Control $CreateOutputBox -Value '已取消批量创建。'
            return
        }
    }
    elseif ($script:CurrentResolvedModelInfo) {
        $selectedTargets = @($script:CurrentResolvedModelInfo)
    }

    if (-not $selectedTargets -or $selectedTargets.Count -eq 0) {
        if ($mode -eq 'vLLM') {
            $selectedTargets = @([pscustomobject]@{
                ResolvedPath = $rawPath
                DisplayName  = Split-Path $rawPath -Leaf
                ServedName   = (Normalize-ServedName -Name (Split-Path $rawPath -Leaf))
                SourceType   = ''
            })
        }
        else {
            $selectedTargets = @([pscustomobject]@{
                ResolvedPath = $rawPath
                DisplayName  = Split-Path $rawPath -Leaf
                SourceType   = ''
            })
        }
    }

    $dockerPlan = Get-DockerPreparationPlan -Purpose '创建模型服务' -RequireDockerRunning
    if ($dockerPlan.Cancelled) {
        return
    }

    $ports = if ($selectedTargets.Count -gt 1) { Get-BatchPorts -StartPort $port -Count $selectedTargets.Count } else { @($port) }
    $payloadTargets = @()
    for ($i = 0; $i -lt $selectedTargets.Count; $i++) {
        $target = $selectedTargets[$i]
        $payloadTargets += [pscustomobject]@{
            ResolvedPath  = $target.ResolvedPath
            DisplayName   = $target.DisplayName
            ServedName    = if ($target.PSObject.Properties.Name -contains 'ServedName') { $target.ServedName } else { '' }
            AssignedPort  = $ports[$i]
        }
    }

    $payload = [pscustomobject]@{
        Mode              = $mode
        RawPath           = $rawPath
        Targets           = $payloadTargets
        AutoInstallDocker = [bool]$dockerPlan.AutoInstall
        AutoStartDocker   = [bool]$dockerPlan.AutoStart
    }

    Set-WpfText -Control $CreateOutputBox -Value ''
    Reset-ProgressVisual -TextControl $CreateProgressText -BarControl $CreateProgressBar -Message '准备中'

    $startMessage = if ($mode -eq 'vLLM') { '正在后台创建 vLLM 模型服务...' } else { '正在后台创建 ComfyUI 模型服务...' }
    Start-LongUiAction -StartMessage $startMessage -OutputControl $CreateOutputBox -ProgressTextControl $CreateProgressText -ProgressBarControl $CreateProgressBar -FailureMessage '模型创建失败，请查看执行输出。' -Payload $payload -Action {
        param($payload)

        $targets = @($payload.Targets)
        $targetCount = [Math]::Max($targets.Count, 1)

        Write-Output (Write-UiActionProgress -Percent 5 -Message '正在检查 Docker 环境...')
        if ($payload.AutoInstallDocker) {
            Write-Output (Write-UiActionLog '检测到 Docker 未安装，正在自动安装 Docker Desktop...')
            Write-Output (Write-UiActionProgress -Percent 10 -Message '正在安装 Docker Desktop...')
            $installDocker = Install-DockerDesktop -StreamOutput
            if ($installDocker.ExitCode -ne 0 -or -not (Test-DockerInstalled)) {
                return (New-UiActionResult -ExitCode 1 -Output 'Docker 安装失败，请稍后重试。')
            }
        }

        if ($payload.AutoStartDocker) {
            Write-Output (Write-UiActionLog '正在尝试启动 Docker Desktop...')
            Write-Output (Write-UiActionProgress -Percent 18 -Message '正在启动 Docker Desktop...')
            if (-not (Start-DockerDesktop)) {
                return (New-UiActionResult -ExitCode 1 -Output '未找到 Docker Desktop 启动程序，请先手动启动 Docker。')
            }
            if (-not (Wait-DockerDaemonReady -TimeoutSeconds 60 -PollSeconds 2)) {
                return (New-UiActionResult -ExitCode 1 -Output 'Docker 还没有准备完成，请稍后再试。')
            }
        }
        elseif (-not (Test-DockerDaemon -Refresh)) {
            return (New-UiActionResult -ExitCode 1 -Output 'Docker 当前未启动，请先启动 Docker 再试。')
        }

        if ($payload.Mode -eq 'vLLM') {
            Write-Output (Write-UiActionProgress -Percent 24 -Message '正在准备 vLLM 镜像环境...')
            if (-not (Test-ImageExists $vllmImageName)) {
                Write-Output (Write-UiActionLog '正在拉取 vLLM 镜像，这一步可能需要几分钟...')
                Write-Output (Write-UiActionProgress -Percent 30 -Message '正在下载 vLLM 镜像...')
                $pullVllm = Ensure-VllmImage -StreamOutput
                if ($pullVllm.ExitCode -ne 0) {
                    return (New-UiActionResult -ExitCode 1 -Output 'vLLM 镜像拉取失败。')
                }
            }

            if (-not (Test-ImageExists $openWebUiImageName)) {
                Write-Output (Write-UiActionLog '正在下载 Open WebUI 镜像...')
                Write-Output (Write-UiActionProgress -Percent 40 -Message '正在下载 Open WebUI 镜像...')
                $pullWebUi = Ensure-OpenWebUiImage -StreamOutput
                if ($pullWebUi.ExitCode -ne 0) {
                    return (New-UiActionResult -ExitCode 1 -Output 'Open WebUI 镜像拉取失败。')
                }
            }

            $basePercent = 48
            $percentSpan = 44
            for ($i = 0; $i -lt $targets.Count; $i++) {
                $target = $targets[$i]
                $servedName = if ($target.ServedName) { $target.ServedName } else { Normalize-ServedName -Name $target.DisplayName }
                $progress = $basePercent + [int](($i * $percentSpan) / $targetCount)
                Write-Output (Write-UiActionProgress -Percent $progress -Message ("正在创建 vLLM 模型：{0}" -f $servedName))
                Write-Output (Write-UiActionLog ("=== 创建 vLLM 模型：{0} ===" -f $servedName))
                $baseName = Ensure-UniqueName -BaseName (Get-Slug $servedName)
                $result = Run-Script -Path $vllmCreateScript -Arguments @(
                    '-BaseName', $baseName,
                    '-ModelHostPath', $target.ResolvedPath,
                    '-ApiPort', "$($target.AssignedPort)"
                ) -StreamOutput
                if ($result.ExitCode -ne 0) {
                    return (New-UiActionResult -ExitCode 1 -Output ("vLLM 创建失败：{0}" -f $servedName))
                }
            }

            Write-Output (Write-UiActionProgress -Percent 96 -Message '正在整理共享 Open WebUI...')
            return (New-UiActionResult -ExitCode 0 -Output 'vLLM 模型服务已创建完成。' -OpenUrl 'http://127.0.0.1:3000')
        }

        Write-Output (Write-UiActionProgress -Percent 24 -Message '正在准备 ComfyUI 镜像环境...')
        if (-not (Test-ImageExists $diffusersImageName)) {
            Write-Output (Write-UiActionLog '正在准备 ComfyUI 镜像，这一步可能需要几分钟...')
            Write-Output (Write-UiActionProgress -Percent 34 -Message '正在下载 ComfyUI 镜像...')
            $buildComfy = Ensure-DiffusersImage -StreamOutput
            if ($buildComfy.ExitCode -ne 0) {
                return (New-UiActionResult -ExitCode 1 -Output 'ComfyUI 镜像准备失败。')
            }
        }

        $firstUrl = ''
        $basePercent = 46
        $percentSpan = 46
        for ($i = 0; $i -lt $targets.Count; $i++) {
            $target = $targets[$i]
            $displayName = if ($target.DisplayName) { $target.DisplayName } else { Split-Path $target.ResolvedPath -Leaf }
            $progress = $basePercent + [int](($i * $percentSpan) / $targetCount)
            Write-Output (Write-UiActionProgress -Percent $progress -Message ("正在创建 ComfyUI 模型：{0}" -f $displayName))
            Write-Output (Write-UiActionLog ("=== 创建 ComfyUI 模型：{0} ===" -f $displayName))
            $containerName = Ensure-UniqueName -BaseName ((Get-Slug $displayName) + '-comfyui')
            $outputPath = Join-Path $dataRoot "$containerName\workspace"
            $result = Run-Script -Path $diffusersCreateScript -Arguments @(
                '-ContainerName', $containerName,
                '-HostPort', "$($target.AssignedPort)",
                '-ModelHostPath', $target.ResolvedPath,
                '-OutputHostPath', $outputPath
            ) -StreamOutput
            if ($result.ExitCode -ne 0) {
                return (New-UiActionResult -ExitCode 1 -Output ("ComfyUI 创建失败：{0}" -f $displayName))
            }
            if (-not $firstUrl) {
                $firstUrl = "http://127.0.0.1:$($target.AssignedPort)"
            }
        }

        return (New-UiActionResult -ExitCode 0 -Output 'ComfyUI 模型服务已创建完成。' -OpenUrl $firstUrl)
    } | Out-Null
}

function Format-DependencyProgressText {
    $elapsed = if ($script:DependencyActionStartTime) { [int]((Get-Date) - $script:DependencyActionStartTime).TotalSeconds } else { 0 }
    $spinnerFrames = @('|', '/', '-', '\')
    $frame = $spinnerFrames[$elapsed % $spinnerFrames.Count]
    $lines = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($script:DependencyActionStartMessage)) {
        [void]$lines.Add($script:DependencyActionStartMessage)
    }
    [void]$lines.Add('')
    [void]$lines.Add(("后台执行中 {0}  已运行 {1}s" -f $frame, $elapsed))
    if (-not [string]::IsNullOrWhiteSpace($script:DependencyActionStatusMessage)) {
        [void]$lines.Add($script:DependencyActionStatusMessage)
    }
    [void]$lines.Add('首次下载或构建镜像通常会比较久，请等待 Docker 在后台完成。')
    return ($lines -join [Environment]::NewLine)
}

$script:DependencyActionTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:DependencyActionTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$script:DependencyActionTimer.Add_Tick({
    if (-not $script:DependencyActionPending -or -not $script:DependencyActionWorker) {
        $script:DependencyActionTimer.Stop()
        return
    }

    if (-not $script:DependencyActionWorker.AsyncResult.IsCompleted) {
        Set-WpfText -Control $DepsOutputBox -Value (Format-DependencyProgressText)
        return
    }

    $script:DependencyActionTimer.Stop()
    try {
        $records = @($script:DependencyActionWorker.PowerShell.EndInvoke($script:DependencyActionWorker.AsyncResult))
        $result = if ($records.Count -gt 0) { $records[-1] } else { [pscustomobject]@{ ExitCode = 0; Output = '操作已完成。' } }
        if ($result -and $result.PSObject.Properties.Name -contains 'Output') {
            $finalText = $result.Output
        }
        else {
            $finalText = (($records | Out-String).Trim())
        }
        if ([string]::IsNullOrWhiteSpace($finalText)) {
            $finalText = '操作已完成。'
        }
        Set-WpfText -Control $DepsOutputBox -Value $finalText
        if ($result -and $result.PSObject.Properties.Name -contains 'ExitCode' -and $result.ExitCode -ne 0) {
            Show-UiError '依赖操作执行失败，请查看执行输出。'
        }
    }
    catch {
        $message = '错误：' + $_.Exception.Message
        Set-WpfText -Control $DepsOutputBox -Value $message
        Show-UiError $_.Exception.Message
    }
    finally {
        if ($script:DependencyActionWorker.PowerShell) {
            $script:DependencyActionWorker.PowerShell.Dispose()
        }
        $script:DependencyActionWorker = $null
        $script:DependencyActionPending = $false
        $script:DependencyActionStartTime = $null
        $script:DependencyActionStartMessage = ''
        $script:DependencyActionStatusMessage = ''
        Set-DependencyButtonsEnabled -Enabled $true
        Update-DockerBannerWpf -Refresh
        Refresh-DependencyStatus
        Request-CreateStateRefresh -Immediate
    }
})

function Invoke-DependencyAction {
    param(
        [scriptblock]$Action,
        [string]$StartMessage
    )

    if ($script:DependencyActionPending) {
        Show-UiError '当前已有一个依赖任务正在后台执行，请等待它完成后再试。'
        return
    }

    $actionText = $Action.ToString()
    $script:DependencyActionPending = $true
    $script:DependencyActionStartTime = Get-Date
    $script:DependencyActionStartMessage = $StartMessage
    $script:DependencyActionStatusMessage = '正在准备 Docker 命令，请稍候...'
    Set-DependencyButtonsEnabled -Enabled $false
    Set-WpfText -Control $DepsOutputBox -Value (Format-DependencyProgressText)

    $ps = [powershell]::Create()
    $null = $ps.AddScript({
        param($corePath, $actionSource)
        $ErrorActionPreference = 'Stop'
        if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
            $PSNativeCommandUseErrorActionPreference = $false
        }
        . $corePath
        try {
            $result = & ([scriptblock]::Create($actionSource))
            if ($null -eq $result) {
                return [pscustomobject]@{ ExitCode = 0; Output = '操作已完成。' }
            }
            if ($result -is [bool]) {
                return [pscustomobject]@{ ExitCode = $(if ($result) { 0 } else { 1 }); Output = $(if ($result) { '操作已发起。' } else { '操作未执行。' }) }
            }
            if ($result.PSObject.Properties.Name -contains 'Output') {
                return $result
            }
            return [pscustomobject]@{ ExitCode = 0; Output = (($result | Out-String).Trim()) }
        }
        catch {
            return [pscustomobject]@{ ExitCode = 1; Output = ('错误：' + $_.Exception.Message) }
        }
    }).AddArgument($coreScript).AddArgument($actionText)

    $async = $ps.BeginInvoke()
    $script:DependencyActionWorker = [pscustomobject]@{
        PowerShell = $ps
        AsyncResult = $async
    }
    $script:DependencyActionStatusMessage = '已切换到后台执行，界面可以继续操作。'
    $script:DependencyActionTimer.Start()
}

function Invoke-DependencyLongAction {
    param(
        [string]$Purpose,
        [string]$StartMessage,
        [switch]$RequireDockerRunning,
        [scriptblock]$Action
    )

    $plan = [pscustomobject]@{
        Cancelled   = $false
        AutoInstall = $false
        AutoStart   = $false
    }
    if ($RequireDockerRunning) {
        $plan = Get-DockerPreparationPlan -Purpose $Purpose -RequireDockerRunning
        if ($plan.Cancelled) {
            return
        }
    }

    Set-WpfText -Control $DepsOutputBox -Value ''
    Reset-ProgressVisual -TextControl $DepsProgressText -BarControl $DepsProgressBar -Message '准备中'

    $payload = [pscustomobject]@{
        Purpose           = $Purpose
        AutoInstallDocker = [bool]$plan.AutoInstall
        AutoStartDocker   = [bool]$plan.AutoStart
    }

    Start-LongUiAction -StartMessage $StartMessage -OutputControl $DepsOutputBox -ProgressTextControl $DepsProgressText -ProgressBarControl $DepsProgressBar -FailureMessage "$Purpose失败，请查看执行输出。" -Payload $payload -Action $Action | Out-Null
}

function Invoke-VllmToolLongAction {
    param(
        [string]$StartMessage,
        [scriptblock]$Action,
        [string]$FailureMessage
    )

    Set-WpfText -Control $VllmOutputBox -Value ''
    Reset-ProgressVisual -TextControl $VllmProgressText -BarControl $VllmProgressBar -Message '准备中'
    Start-LongUiAction -StartMessage $StartMessage -OutputControl $VllmOutputBox -ProgressTextControl $VllmProgressText -ProgressBarControl $VllmProgressBar -FailureMessage $FailureMessage -Action $Action | Out-Null
}

$NavCreateButton.Add_Click({ Show-Page -Page 'Create' })
$NavDepsButton.Add_Click({ Show-Page -Page 'Deps' })
$NavVllmButton.Add_Click({ Show-Page -Page 'Vllm' })

$RefreshStatusButton.Add_Click({
    Update-DockerBannerWpf -Refresh
    Refresh-DependencyStatus
    Request-CreateStateRefresh -Immediate
})

$StartDockerButton.Add_Click({
    if (-not (Test-DockerInstalled)) {
        Show-UiError '当前未检测到 Docker Desktop。请先到“依赖检测”页安装 Docker。'
        return
    }

    if (Start-DockerDesktop) {
        Start-Sleep -Seconds 3
        Update-DockerBannerWpf -Refresh
        Refresh-DependencyStatus
        Request-CreateStateRefresh -Immediate
    }
    else {
        Show-UiError '没有找到 Docker Desktop 的可执行文件，请确认 Docker 是否已正确安装。'
    }
})

$BrowsePathButton.Add_Click({
    Ensure-FormsLoaded
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = '请选择模型目录'
    $dialog.ShowNewFolderButton = $true
    $currentPath = $ModelPathBox.Text.Trim().Trim('"')
    if ($currentPath -and (Test-Path $currentPath)) {
        $dialog.SelectedPath = (Resolve-Path $currentPath).Path
    }
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $ModelPathBox.Text = $dialog.SelectedPath
    }
})

$PastePathButton.Add_Click({
    if ([System.Windows.Clipboard]::ContainsText()) {
        $ModelPathBox.Text = [System.Windows.Clipboard]::GetText().Trim()
    }
})

$SuggestPortButton.Add_Click({
    $mode = Get-SelectedMode
    $currentPort = 0
    if (-not [int]::TryParse($PortBox.Text.Trim(), [ref]$currentPort)) {
        $currentPort = Get-DefaultPortForMode -Mode $mode
    }
    $PortBox.Text = [string](Get-NextFreePort -StartPort $currentPort)
})

$ModelTypeCombo.Add_SelectionChanged({
    if ([string]::IsNullOrWhiteSpace($PortBox.Text)) {
        $PortBox.Text = [string](Get-DefaultPortForMode -Mode (Get-SelectedMode))
    }
    Request-CreateStateRefresh
})
$ModelPathBox.Add_TextChanged({ Request-CreateStateRefresh })
$PortBox.Add_TextChanged({ Request-CreateStateRefresh })
$CreateModelButton.Add_Click({ Invoke-CreateModel })

$DepsRefreshButton.Add_Click({
    Set-WpfText -Control $DepsOutputBox -Value '已刷新依赖状态。'
    Update-DockerBannerWpf -Refresh
    Refresh-DependencyStatus
    Request-CreateStateRefresh -Immediate
})
$InstallDockerButton.Add_Click({
    Invoke-DependencyLongAction -Purpose '安装 Docker Desktop' -StartMessage '正在后台安装 Docker Desktop...' -Action {
        param($payload)
        Write-Output (Write-UiActionProgress -Percent 10 -Message '正在安装 Docker Desktop...')
        $result = Install-DockerDesktop -StreamOutput
        if ($result.ExitCode -ne 0) {
            return (New-UiActionResult -ExitCode 1 -Output 'Docker Desktop 安装失败。')
        }
        return (New-UiActionResult -ExitCode 0 -Output 'Docker Desktop 安装完成。')
    }
})
$PullVllmImageButton.Add_Click({
    Invoke-DependencyLongAction -Purpose '下载 vLLM 镜像' -StartMessage '正在后台下载 vLLM 镜像...' -RequireDockerRunning -Action {
        param($payload)
        if ($payload.AutoInstallDocker) {
            Write-Output (Write-UiActionProgress -Percent 8 -Message '正在安装 Docker Desktop...')
            $installDocker = Install-DockerDesktop
            if ($installDocker.Output) { Write-Output (Write-UiActionLog $installDocker.Output) }
            if ($installDocker.ExitCode -ne 0 -or -not (Test-DockerInstalled)) {
                return (New-UiActionResult -ExitCode 1 -Output 'Docker 安装失败。')
            }
        }
        if ($payload.AutoStartDocker) {
            Write-Output (Write-UiActionProgress -Percent 18 -Message '正在启动 Docker Desktop...')
            if (-not (Start-DockerDesktop) -or -not (Wait-DockerDaemonReady -TimeoutSeconds 60 -PollSeconds 2)) {
                return (New-UiActionResult -ExitCode 1 -Output 'Docker 启动失败。')
            }
        }
        Write-Output (Write-UiActionLog '正在拉取 vLLM 镜像，这一步可能需要几分钟...')
        Write-Output (Write-UiActionProgress -Percent 34 -Message '正在下载 vLLM 镜像...')
        $result = Ensure-VllmImage -StreamOutput
        if ($result.ExitCode -ne 0) {
            return (New-UiActionResult -ExitCode 1 -Output 'vLLM 镜像下载失败。')
        }
        return (New-UiActionResult -ExitCode 0 -Output 'vLLM 镜像已准备完成。')
    }
})
$PullOpenWebUIButton.Add_Click({
    Invoke-DependencyLongAction -Purpose '下载 Open WebUI 镜像' -StartMessage '正在后台下载 Open WebUI 镜像...' -RequireDockerRunning -Action {
        param($payload)
        if ($payload.AutoInstallDocker) {
            Write-Output (Write-UiActionProgress -Percent 8 -Message '正在安装 Docker Desktop...')
            $installDocker = Install-DockerDesktop
            if ($installDocker.Output) { Write-Output (Write-UiActionLog $installDocker.Output) }
            if ($installDocker.ExitCode -ne 0 -or -not (Test-DockerInstalled)) {
                return (New-UiActionResult -ExitCode 1 -Output 'Docker 安装失败。')
            }
        }
        if ($payload.AutoStartDocker) {
            Write-Output (Write-UiActionProgress -Percent 18 -Message '正在启动 Docker Desktop...')
            if (-not (Start-DockerDesktop) -or -not (Wait-DockerDaemonReady -TimeoutSeconds 60 -PollSeconds 2)) {
                return (New-UiActionResult -ExitCode 1 -Output 'Docker 启动失败。')
            }
        }
        Write-Output (Write-UiActionLog '正在下载 Open WebUI 镜像...')
        Write-Output (Write-UiActionProgress -Percent 34 -Message '正在下载 Open WebUI 镜像...')
        $result = Ensure-OpenWebUiImage -StreamOutput
        if ($result.ExitCode -ne 0) {
            return (New-UiActionResult -ExitCode 1 -Output 'Open WebUI 镜像下载失败。')
        }
        return (New-UiActionResult -ExitCode 0 -Output 'Open WebUI 镜像已准备完成。')
    }
})
$BuildComfyUIButton.Add_Click({
    Invoke-DependencyLongAction -Purpose '下载 ComfyUI 镜像' -StartMessage '正在后台下载 ComfyUI 镜像...' -RequireDockerRunning -Action {
        param($payload)
        if ($payload.AutoInstallDocker) {
            Write-Output (Write-UiActionProgress -Percent 8 -Message '正在安装 Docker Desktop...')
            $installDocker = Install-DockerDesktop
            if ($installDocker.Output) { Write-Output (Write-UiActionLog $installDocker.Output) }
            if ($installDocker.ExitCode -ne 0 -or -not (Test-DockerInstalled)) {
                return (New-UiActionResult -ExitCode 1 -Output 'Docker 安装失败。')
            }
        }
        if ($payload.AutoStartDocker) {
            Write-Output (Write-UiActionProgress -Percent 18 -Message '正在启动 Docker Desktop...')
            if (-not (Start-DockerDesktop) -or -not (Wait-DockerDaemonReady -TimeoutSeconds 60 -PollSeconds 2)) {
                return (New-UiActionResult -ExitCode 1 -Output 'Docker 启动失败。')
            }
        }
        Write-Output (Write-UiActionLog '正在准备 ComfyUI 镜像，这一步可能需要几分钟...')
        Write-Output (Write-UiActionProgress -Percent 34 -Message '正在下载 ComfyUI 镜像...')
        $result = Ensure-DiffusersImage -StreamOutput
        if ($result.ExitCode -ne 0) {
            return (New-UiActionResult -ExitCode 1 -Output 'ComfyUI 镜像下载失败。')
        }
        return (New-UiActionResult -ExitCode 0 -Output 'ComfyUI 镜像已准备完成。')
    }
})

$RefreshSharedWebUIButton.Add_Click({
    Invoke-VllmToolLongAction -StartMessage '正在后台刷新共享 Open WebUI...' -FailureMessage '刷新共享 Open WebUI 失败。' -Action {
        param($payload)
        Write-Output (Write-UiActionProgress -Percent 20 -Message '正在刷新共享 Open WebUI...')
        $result = Run-Script -Path $vllmRefreshScript -Arguments @() -StreamOutput
        if ($result.ExitCode -ne 0) {
            return (New-UiActionResult -ExitCode 1 -Output '刷新共享 Open WebUI 失败。')
        }
        Write-Output (Write-UiActionProgress -Percent 72 -Message '正在读取当前聚合的模型列表...')
        $listResult = Run-Script -Path $vllmListScript -Arguments @() -StreamOutput
        if ($listResult.Output) {
            Write-Output (Write-UiActionLog '')
            Write-Output (Write-UiActionLog '当前已聚合的 vLLM 模型：')
        }
        if ($listResult.ExitCode -ne 0) {
            return (New-UiActionResult -ExitCode 1 -Output '共享 Open WebUI 已刷新，但读取聚合模型列表失败。')
        }
        return (New-UiActionResult -ExitCode 0 -Output '共享 Open WebUI 已刷新，并已同步显示当前聚合模型。' -OpenUrl 'http://127.0.0.1:3000')
    }
})

$ListVllmModelsButton.Add_Click({
    Invoke-VllmToolLongAction -StartMessage '正在后台查看已接入的 vLLM 模型...' -FailureMessage '查看已接入的 vLLM 模型失败。' -Action {
        param($payload)
        Write-Output (Write-UiActionProgress -Percent 24 -Message '正在读取共享模型列表...')
        $result = Run-Script -Path $vllmListScript -Arguments @() -StreamOutput
        if ($result.ExitCode -ne 0) {
            return (New-UiActionResult -ExitCode 1 -Output '查看已接入的 vLLM 模型失败。')
        }
        return (New-UiActionResult -ExitCode 0 -Output '已刷新共享模型列表。')
    }
})

$OpenSharedWebUIButton.Add_Click({
    Start-Process 'http://127.0.0.1:3000' | Out-Null
})

$window.Add_ContentRendered({
    try {
        Show-Page -Page 'Create'
        Update-DockerBannerWpf -Refresh
        Refresh-DependencyStatus
        Set-WpfText -Control $DepsOutputBox -Value '这里会显示依赖安装和镜像拉取的执行日志。'
        Set-WpfText -Control $VllmOutputBox -Value '这里会显示共享 Open WebUI 的刷新结果和已接入模型列表。'
        Reset-ProgressVisual -TextControl $CreateProgressText -BarControl $CreateProgressBar -Message '空闲'
        Reset-ProgressVisual -TextControl $DepsProgressText -BarControl $DepsProgressBar -Message '空闲'
        Reset-ProgressVisual -TextControl $VllmProgressText -BarControl $VllmProgressBar -Message '空闲'
        $VllmInfoText.Text = '共享前端地址：http://127.0.0.1:3000。新增 vLLM 模型后，会自动聚合到这个前端中。'
        Request-CreateStateRefresh -Immediate

        if (-not (Test-Path $stateRoot)) {
            New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
        }
        if (-not (Test-Path $firstRunMarker)) {
            [System.Windows.MessageBox]::Show(
                (Get-FirstRunStatusText),
                '首次启动引导',
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Information
            ) | Out-Null
            Set-Content -Path $firstRunMarker -Value ('Shown on ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) -Encoding UTF8
            Update-DockerBannerWpf -Refresh
            Refresh-DependencyStatus
            Request-CreateStateRefresh -Immediate
        }
    }
    catch {
        Show-UiError $_.Exception.Message
    }
})

$window.ShowDialog() | Out-Null
