Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = "Stop"

function T {
    param([string]$Text)
    return [regex]::Unescape($Text)
}

function Get-Slug {
    param([string]$Text)
    $slug = $Text.ToLower()
    $slug = $slug -replace '[^a-z0-9]+', '-'
    $slug = $slug.Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) {
        $slug = 'vllm-model'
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

function Ensure-UniqueBaseName {
    param(
        [string]$DockerExe,
        [string]$BaseName
    )

    if (-not (Test-Path $DockerExe)) {
        return $BaseName
    }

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

function Resolve-VllmModelPath {
    param([string]$ModelPath)

    $result = [ordered]@{
        Text         = T '\u672a\u68c0\u6d4b'
        Color        = [System.Drawing.Color]::DarkGoldenrod
        Level        = 'warn'
        ResolvedPath = $null
        DisplayName  = $null
        ServedName   = $null
    }

    if ([string]::IsNullOrWhiteSpace($ModelPath)) {
        $result.Text = T '\u8bf7\u5148\u9009\u62e9\u6a21\u578b\u6587\u4ef6\u5939\u3002'
        return [pscustomobject]$result
    }

    if (-not (Test-Path $ModelPath)) {
        $result.Text = T '\u6a21\u578b\u76ee\u5f55\u4e0d\u5b58\u5728\u3002'
        $result.Color = [System.Drawing.Color]::Crimson
        $result.Level = 'error'
        return [pscustomobject]$result
    }

    $resolvedInputPath = (Resolve-Path $ModelPath).Path
    $candidates = New-Object System.Collections.Generic.List[string]
    [void]$candidates.Add($resolvedInputPath)

    $snapshotRoot = Join-Path $resolvedInputPath 'snapshots'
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

        $detected = New-Object System.Collections.Generic.List[string]
        foreach ($name in @('config.json', 'params.json')) {
            if (Test-Path (Join-Path $candidate $name)) {
                [void]$detected.Add($name)
            }
        }

        if ($detected.Count -gt 0) {
            $displayName = Split-Path $candidate -Leaf
            $parent = Split-Path $candidate -Parent
            if ((Split-Path $parent -Leaf) -eq 'snapshots') {
                $displayName = Split-Path (Split-Path $parent -Parent) -Leaf
            }
            $servedName = Normalize-ModelDisplayName -Name $displayName
            $prefix = if ($candidate -eq $resolvedInputPath) {
                T '\u6a21\u578b\u76ee\u5f55\u53ef\u76f4\u63a5\u7528\u4e8e vLLM\uff0c\u68c0\u6d4b\u5230\uff1a'
            }
            else {
                T '\u5df2\u4ece\u5916\u5c42\u76ee\u5f55\u81ea\u52a8\u5b9a\u4f4d\u5230\u53ef\u7528\u5feb\u7167\uff0c\u68c0\u6d4b\u5230\uff1a'
            }

            $result.Text = $prefix + ($detected -join ', ') + "`n" + (T '\u5b9e\u9645\u4f7f\u7528\uff1a') + ' ' + $candidate
            $result.Color = [System.Drawing.Color]::ForestGreen
            $result.Level = 'ok'
            $result.ResolvedPath = $candidate
            $result.DisplayName = $displayName
            $result.ServedName = $servedName
            return [pscustomobject]$result
        }
    }

    $result.Text = T '\u672a\u627e\u5230\u53ef\u7528\u7684 vLLM \u6a21\u578b\u76ee\u5f55\u3002\u53ef\u4ee5\u7ee7\u7eed\u521b\u5efa\uff0c\u4f46\u5927\u6982\u7387\u65e0\u6cd5\u6b63\u5e38\u542f\u52a8\u3002'
    $result.Color = [System.Drawing.Color]::DarkOrange
    $result.Level = 'risk'
    return [pscustomobject]$result
}

function Get-PortStatus {
    param([string]$ApiPortText)

    $result = [ordered]@{
        Text          = T '\u672a\u68c0\u6d4b'
        Color         = [System.Drawing.Color]::DarkGoldenrod
        Level         = 'warn'
        ParsedPort    = $null
        SuggestedPort = $null
    }

    if ([string]::IsNullOrWhiteSpace($ApiPortText)) {
        $result.Text = T '\u8bf7\u586b\u5199 API \u7aef\u53e3\u3002'
        return [pscustomobject]$result
    }

    $parsedPort = 0
    if (-not [int]::TryParse($ApiPortText, [ref]$parsedPort)) {
        $result.Text = T '\u7aef\u53e3\u53f7\u683c\u5f0f\u65e0\u6548\u3002'
        $result.Color = [System.Drawing.Color]::Crimson
        $result.Level = 'error'
        return [pscustomobject]$result
    }

    if ($parsedPort -lt 1 -or $parsedPort -gt 65535) {
        $result.Text = T '\u7aef\u53e3\u53f7\u5fc5\u987b\u5728 1 \u5230 65535 \u4e4b\u95f4\u3002'
        $result.Color = [System.Drawing.Color]::Crimson
        $result.Level = 'error'
        return [pscustomobject]$result
    }

    $result.ParsedPort = $parsedPort
    $portInUse = Get-NetTCPConnection -State Listen -LocalPort $parsedPort -ErrorAction SilentlyContinue
    if ($portInUse) {
        $nextPort = Get-NextFreePort -StartPort ($parsedPort + 1)
        $result.Text = ('{0}{1}{2}{3}{4}' -f (T '\u7aef\u53e3 '), $parsedPort, (T ' \u5df2\u88ab\u5360\u7528\uff0c\u5efa\u8bae\u6539\u7528 '), $nextPort, '.')
        $result.Color = [System.Drawing.Color]::Crimson
        $result.Level = 'error'
        $result.SuggestedPort = $nextPort
        return [pscustomobject]$result
    }

    $result.Text = ('{0}{1}{2}' -f (T 'API \u7aef\u53e3 '), $parsedPort, (T ' \u5f53\u524d\u53ef\u7528\u3002'))
    $result.Color = [System.Drawing.Color]::ForestGreen
    $result.Level = 'ok'
    return [pscustomobject]$result
}

function Test-DockerDaemon {
    param([string]$DockerExe)

    if (-not (Test-Path $DockerExe)) {
        return $false
    }

    & $DockerExe info --format "{{.ServerVersion}}" | Out-Null 2>$null
    return ($LASTEXITCODE -eq 0)
}

function Update-Preview {
    param(
        [string]$DockerExe,
        [System.Windows.Forms.TextBox]$ModelTextBox,
        [System.Windows.Forms.TextBox]$ApiPortTextBox,
        [System.Windows.Forms.Label]$BaseNameValueLabel,
        [System.Windows.Forms.Label]$ApiUrlValueLabel,
        [System.Windows.Forms.Label]$WebUrlValueLabel,
        [System.Windows.Forms.Label]$DataPathValueLabel,
        [System.Windows.Forms.Label]$ModelStatusValueLabel,
        [System.Windows.Forms.Label]$PortStatusValueLabel,
        [System.Windows.Forms.Button]$UseSuggestedPortButton
    )

    $modelInfo = Resolve-VllmModelPath -ModelPath $ModelTextBox.Text.Trim('"').Trim()
    $servedName = if ($modelInfo.ServedName) { $modelInfo.ServedName } else { 'vllm-model' }
    $baseName = Ensure-UniqueBaseName -DockerExe $DockerExe -BaseName (Get-Slug -Text $servedName)
    $portStatus = Get-PortStatus -ApiPortText $ApiPortTextBox.Text.Trim()

    $BaseNameValueLabel.Text = $baseName
    if ($null -eq $portStatus.ParsedPort) {
        $ApiUrlValueLabel.Text = 'http://127.0.0.1:<API>/v1'
    }
    else {
        $ApiUrlValueLabel.Text = 'http://127.0.0.1:{0}/v1' -f $portStatus.ParsedPort
    }
    $WebUrlValueLabel.Text = 'http://127.0.0.1:3000'
    $DataPathValueLabel.Text = 'E:\Docker\data\open-webui'
    $ModelStatusValueLabel.Text = $modelInfo.Text
    $ModelStatusValueLabel.ForeColor = $modelInfo.Color
    $ModelStatusValueLabel.Tag = $modelInfo.Level
    $PortStatusValueLabel.Text = $portStatus.Text
    $PortStatusValueLabel.ForeColor = $portStatus.Color
    $PortStatusValueLabel.Tag = $portStatus.Level

    if ($null -ne $portStatus.SuggestedPort) {
        $UseSuggestedPortButton.Tag = $portStatus.SuggestedPort
        $UseSuggestedPortButton.Visible = $true
    }
    else {
        $UseSuggestedPortButton.Tag = $null
        $UseSuggestedPortButton.Visible = $false
    }
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$templateScript = Join-Path $scriptDir 'create-vllm-openwebui.ps1'
$docker = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'

if (-not (Test-Path $templateScript)) {
    [System.Windows.Forms.MessageBox]::Show(((T '\u672a\u627e\u5230\u6a21\u677f\u811a\u672c\uff1a') + "`n$templateScript"), (T '\u9519\u8bef'))
    exit 1
}

if (-not (Test-Path $docker)) {
    [System.Windows.Forms.MessageBox]::Show(((T '\u672a\u627e\u5230 Docker CLI\uff1a') + "`n$docker"), (T '\u9519\u8bef'))
    exit 1
}

$form = New-Object System.Windows.Forms.Form
$form.Text = T '\u5feb\u901f\u65b0\u589e vLLM \u6a21\u578b\uff08\u590d\u7528\u5171\u4eab Open WebUI\uff09'
$form.Size = New-Object System.Drawing.Size(940, 560)
$form.MinimumSize = New-Object System.Drawing.Size(940, 560)
$form.StartPosition = 'CenterScreen'
$form.Topmost = $true
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
$form.Font = New-Object System.Drawing.Font('Segoe UI', 10)

$labelModel = New-Object System.Windows.Forms.Label
$labelModel.Text = T '\u6a21\u578b\u6587\u4ef6\u5939\u8def\u5f84'
$labelModel.Location = New-Object System.Drawing.Point(20, 20)
$labelModel.AutoSize = $true
$form.Controls.Add($labelModel)

$textModel = New-Object System.Windows.Forms.TextBox
$textModel.Location = New-Object System.Drawing.Point(20, 45)
$textModel.Size = New-Object System.Drawing.Size(700, 32)
$form.Controls.Add($textModel)

$buttonBrowse = New-Object System.Windows.Forms.Button
$buttonBrowse.Text = T '\u6d4f\u89c8...'
$buttonBrowse.Location = New-Object System.Drawing.Point(740, 42)
$buttonBrowse.Size = New-Object System.Drawing.Size(160, 38)
$buttonBrowse.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = T '\u8bf7\u9009\u62e9 vLLM \u6a21\u578b\u6587\u4ef6\u5939'
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $textModel.Text = $dialog.SelectedPath
    }
})
$form.Controls.Add($buttonBrowse)

$labelApiPort = New-Object System.Windows.Forms.Label
$labelApiPort.Text = T 'vLLM API \u672c\u5730\u7aef\u53e3'
$labelApiPort.Location = New-Object System.Drawing.Point(20, 95)
$labelApiPort.AutoSize = $true
$form.Controls.Add($labelApiPort)

$textApiPort = New-Object System.Windows.Forms.TextBox
$textApiPort.Location = New-Object System.Drawing.Point(20, 120)
$textApiPort.Size = New-Object System.Drawing.Size(140, 32)
$textApiPort.Text = '4100'
$form.Controls.Add($textApiPort)

$buttonSuggestPort = New-Object System.Windows.Forms.Button
$buttonSuggestPort.Text = T '\u63a8\u8350\u53ef\u7528\u7aef\u53e3'
$buttonSuggestPort.Location = New-Object System.Drawing.Point(180, 117)
$buttonSuggestPort.Size = New-Object System.Drawing.Size(190, 38)
$buttonSuggestPort.Add_Click({
    $candidate = 4100
    if ([int]::TryParse($textApiPort.Text, [ref]$candidate)) {
        $textApiPort.Text = (Get-NextFreePort -StartPort $candidate).ToString()
    }
    else {
        $textApiPort.Text = (Get-NextFreePort -StartPort 4100).ToString()
    }
})
$form.Controls.Add($buttonSuggestPort)

$labelHint = New-Object System.Windows.Forms.Label
$labelHint.Text = T '\u811a\u672c\u4f1a\u53ea\u521b\u5efa\u65b0\u7684 vLLM \u540e\u7aef\uff0c\u7136\u540e\u5237\u65b0\u5171\u4eab\u7684 Open WebUI\uff0c\u8ba9\u65b0\u6a21\u578b\u548c\u65e7\u6a21\u578b\u4e00\u8d77\u51fa\u73b0\u5728\u540c\u4e00\u4e2a\u524d\u7aef\u91cc\u3002'
$labelHint.Location = New-Object System.Drawing.Point(20, 170)
$labelHint.Size = New-Object System.Drawing.Size(880, 40)
$labelHint.MaximumSize = New-Object System.Drawing.Size(880, 0)
$labelHint.AutoSize = $true
$form.Controls.Add($labelHint)

$previewLabels = @(
    @{ Text = T '\u57fa\u7840\u540d\u79f0\uff1a'; Y = 215 },
    @{ Text = T 'API \u5730\u5740\uff1a'; Y = 245 },
    @{ Text = T '\u5171\u4eab\u524d\u7aef\u5730\u5740\uff1a'; Y = 275 },
    @{ Text = T '\u5171\u4eab\u524d\u7aef\u6570\u636e\u76ee\u5f55\uff1a'; Y = 305 }
)

foreach ($item in $previewLabels) {
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $item.Text
    $label.Location = New-Object System.Drawing.Point(20, $item.Y)
    $label.AutoSize = $true
    $form.Controls.Add($label)
}

$valueBaseName = New-Object System.Windows.Forms.Label
$valueBaseName.Location = New-Object System.Drawing.Point(170, 215)
$valueBaseName.Size = New-Object System.Drawing.Size(730, 22)
$form.Controls.Add($valueBaseName)

$valueApiUrl = New-Object System.Windows.Forms.Label
$valueApiUrl.Location = New-Object System.Drawing.Point(170, 245)
$valueApiUrl.Size = New-Object System.Drawing.Size(730, 22)
$form.Controls.Add($valueApiUrl)

$valueWebUrl = New-Object System.Windows.Forms.Label
$valueWebUrl.Location = New-Object System.Drawing.Point(170, 275)
$valueWebUrl.Size = New-Object System.Drawing.Size(730, 22)
$form.Controls.Add($valueWebUrl)

$valueDataPath = New-Object System.Windows.Forms.Label
$valueDataPath.Location = New-Object System.Drawing.Point(170, 305)
$valueDataPath.Size = New-Object System.Drawing.Size(730, 40)
$valueDataPath.MaximumSize = New-Object System.Drawing.Size(730, 0)
$valueDataPath.AutoSize = $true
$form.Controls.Add($valueDataPath)

$labelPortStatus = New-Object System.Windows.Forms.Label
$labelPortStatus.Text = T '\u7aef\u53e3\u68c0\u67e5\uff1a'
$labelPortStatus.Location = New-Object System.Drawing.Point(20, 355)
$labelPortStatus.AutoSize = $true
$form.Controls.Add($labelPortStatus)

$valuePortStatus = New-Object System.Windows.Forms.Label
$valuePortStatus.Location = New-Object System.Drawing.Point(170, 355)
$valuePortStatus.Size = New-Object System.Drawing.Size(460, 22)
$form.Controls.Add($valuePortStatus)

$buttonUseSuggestedPort = New-Object System.Windows.Forms.Button
$buttonUseSuggestedPort.Text = T '\u4f7f\u7528\u63a8\u8350\u7aef\u53e3'
$buttonUseSuggestedPort.Location = New-Object System.Drawing.Point(650, 349)
$buttonUseSuggestedPort.Size = New-Object System.Drawing.Size(160, 34)
$buttonUseSuggestedPort.Visible = $false
$buttonUseSuggestedPort.Add_Click({
    if ($buttonUseSuggestedPort.Tag) {
        $textApiPort.Text = $buttonUseSuggestedPort.Tag.ToString()
    }
})
$form.Controls.Add($buttonUseSuggestedPort)

$labelModelStatus = New-Object System.Windows.Forms.Label
$labelModelStatus.Text = T '\u6a21\u578b\u68c0\u67e5\uff1a'
$labelModelStatus.Location = New-Object System.Drawing.Point(20, 392)
$labelModelStatus.AutoSize = $true
$form.Controls.Add($labelModelStatus)

$valueModelStatus = New-Object System.Windows.Forms.Label
$valueModelStatus.Location = New-Object System.Drawing.Point(170, 392)
$valueModelStatus.Size = New-Object System.Drawing.Size(730, 60)
$valueModelStatus.MaximumSize = New-Object System.Drawing.Size(730, 0)
$valueModelStatus.AutoSize = $true
$form.Controls.Add($valueModelStatus)

$buttonCreate = New-Object System.Windows.Forms.Button
$buttonCreate.Text = T '\u521b\u5efa\u540e\u7aef\u5e76\u5237\u65b0\u5171\u4eab\u524d\u7aef'
$buttonCreate.Location = New-Object System.Drawing.Point(560, 470)
$buttonCreate.Size = New-Object System.Drawing.Size(200, 42)
$buttonCreate.DialogResult = [System.Windows.Forms.DialogResult]::OK
$form.Controls.Add($buttonCreate)

$buttonCancel = New-Object System.Windows.Forms.Button
$buttonCancel.Text = T '\u53d6\u6d88'
$buttonCancel.Location = New-Object System.Drawing.Point(780, 470)
$buttonCancel.Size = New-Object System.Drawing.Size(120, 42)
$buttonCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
$form.Controls.Add($buttonCancel)

$form.AcceptButton = $buttonCreate
$form.CancelButton = $buttonCancel

$previewAction = {
    Update-Preview `
        -DockerExe $docker `
        -ModelTextBox $textModel `
        -ApiPortTextBox $textApiPort `
        -BaseNameValueLabel $valueBaseName `
        -ApiUrlValueLabel $valueApiUrl `
        -WebUrlValueLabel $valueWebUrl `
        -DataPathValueLabel $valueDataPath `
        -ModelStatusValueLabel $valueModelStatus `
        -PortStatusValueLabel $valuePortStatus `
        -UseSuggestedPortButton $buttonUseSuggestedPort
}

$textModel.Add_TextChanged($previewAction)
$textApiPort.Add_TextChanged($previewAction)
& $previewAction

$dialogResult = $form.ShowDialog()
if ($dialogResult -ne [System.Windows.Forms.DialogResult]::OK) {
    exit 0
}

try {
    if (-not (Test-DockerDaemon -DockerExe $docker)) {
        throw (T '\u5f53\u524d Docker \u6ca1\u6709\u542f\u52a8\uff0c\u8bf7\u5148\u542f\u52a8 Docker Desktop \u518d\u521b\u5efa\u3002')
    }

    $modelInputPath = $textModel.Text.Trim('"').Trim()
    if ([string]::IsNullOrWhiteSpace($modelInputPath)) {
        throw (T '\u5fc5\u987b\u586b\u5199\u6a21\u578b\u6587\u4ef6\u5939\u8def\u5f84\u3002')
    }

    $resolvedModel = Resolve-VllmModelPath -ModelPath $modelInputPath
    if ($resolvedModel.Level -eq 'error') {
        throw $resolvedModel.Text
    }

    $apiPort = 0
    if (-not [int]::TryParse($textApiPort.Text, [ref]$apiPort)) {
        throw ((T '\u7aef\u53e3\u53f7\u65e0\u6548\uff1a') + $textApiPort.Text)
    }

    $apiPortInUse = Get-NetTCPConnection -State Listen -LocalPort $apiPort -ErrorAction SilentlyContinue
    if ($apiPortInUse) {
        $nextPort = Get-NextFreePort -StartPort ($apiPort + 1)
        throw ('{0}{1}{2}{3}{4}' -f (T 'API \u7aef\u53e3 '), $apiPort, (T ' \u5df2\u88ab\u5360\u7528\u3002\u4f60\u53ef\u4ee5\u6539\u7528 '), $nextPort, '.')
    }

    $baseName = Ensure-UniqueBaseName -DockerExe $docker -BaseName (Get-Slug -Text $(if ($resolvedModel.ServedName) { $resolvedModel.ServedName } else { 'vllm-model' }))

    if ($resolvedModel.Level -eq 'risk') {
        $confirm = [System.Windows.Forms.MessageBox]::Show(
            ($resolvedModel.Text + "`n`n" + (T '\u4ecd\u7136\u7ee7\u7eed\u521b\u5efa\u5417\uff1f')),
            (T '\u6a21\u578b\u76ee\u5f55\u5b58\u5728\u98ce\u9669'),
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
        if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) {
            exit 0
        }
    }

    & powershell -ExecutionPolicy Bypass -File $templateScript `
        -BaseName $baseName `
        -ModelHostPath $modelInputPath `
        -ApiPort $apiPort | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw (T '\u521b\u5efa vLLM \u540e\u7aef\u6216\u5237\u65b0\u5171\u4eab Open WebUI \u5931\u8d25\u3002')
    }

    [System.Windows.Forms.MessageBox]::Show(
        ((T '\u540e\u7aef\u5df2\u521b\u5efa\u6210\u529f\uff0c\u5171\u4eab Open WebUI \u4e5f\u5df2\u5237\u65b0\u3002') + "`n`n" + 'vLLM API: http://127.0.0.1:{0}/v1`nOpen WebUI: http://127.0.0.1:3000' -f $apiPort),
        (T '\u5b8c\u6210')
    )
    Start-Process 'http://127.0.0.1:3000'
}
catch {
    [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, (T '\u9519\u8bef'))
    exit 1
}
