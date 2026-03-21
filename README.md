# AI Model Manager

自动加载支持 `diffusers` 和 `vLLM` 的本地模型，并尽量用更直观的图形界面帮助用户一键使用已经下载好的模型。

`AI Model Manager` 是一套面向 Windows 的本地模型管理工具，当前主要聚焦两类工作流：

- `diffusers -> ComfyUI`
- `LLM -> vLLM + Shared Open WebUI`

它的目标不是做一个“全能启动器”，而是把本地模型服务的常见重活整理成一套更可见、可维护、可分发的桌面工具：检查依赖、补齐镜像、创建服务、刷新共享前端、查看聚合状态。

当前发布版本：`2.0.4`

## 2.0.4 更新

- 修复了 `vLLM 工具 -> 刷新共享 Open WebUI` 的参数绑定报错。
- 依赖安装、镜像下载、镜像构建现在会实时显示执行日志和更细的进度信息。
- 执行输出区域会自动折行，不再因为超长日志把界面视觉上往右撑开。
- 统一了源码、安装包、portable 包和发布流程，生成产物默认进入 GitHub Release，而不是源码仓。

详细变更见 [CHANGELOG.md](./CHANGELOG.md)。

## 仓库结构

- `model-control-center.ps1`: 主界面与交互逻辑
- `model-control-center-core.ps1`: 底层能力、依赖检测、脚本调用、运行时工具函数
- `model-control-center.xaml`: WPF 界面定义
- `comfyui-docker/`: ComfyUI 相关运行时脚本与 Dockerfile
- `vllm-openwebui/`: vLLM / Shared Open WebUI 相关运行时脚本
- `installer/`: Inno Setup 安装器脚本与安装前说明
- `build-model-control-center-release.ps1`: 本地一键构建脚本
- `PACKAGE-README.txt`: 随安装版与 portable 版一起分发的简版说明

## 获取可执行程序

不要从源码仓直接下载可执行文件。安装包和 portable 压缩包会放在 GitHub Releases：

- 安装版：`ModelControlCenter-Setup.exe`
- 便携版：`ModelControlCenter-Portable.zip`

发布页建议入口：

- [Releases](../../releases)

## 本地开发

### 运行源码版

```powershell
powershell -ExecutionPolicy Bypass -File .\model-control-center.ps1
```

### 运行打包版

构建完成后可直接双击：

- `ModelControlCenter\ModelControlCenter.exe`
- 或 portable 包中的 `ModelControlCenter.exe`

## 本地构建

### 依赖

- Windows PowerShell 5.1 或更高版本
- [ps2exe](https://www.powershellgallery.com/packages/ps2exe)
- Inno Setup 6

安装示例：

```powershell
Install-Module ps2exe -Scope CurrentUser -Force
winget install -e --id JRSoftware.InnoSetup
```

### 一键构建

默认使用仓库根目录的 `VERSION` 文件：

```powershell
powershell -ExecutionPolicy Bypass -File .\build-model-control-center-release.ps1
```

也可以显式指定版本：

```powershell
powershell -ExecutionPolicy Bypass -File .\build-model-control-center-release.ps1 -Version 2.0.4
```

构建输出：

- `dist/ModelControlCenter-Setup.exe`
- `ModelControlCenter-Portable.zip`
- `ModelControlCenter/` 和 `ModelControlCenter-Portable/` 本地构建目录

注意：

- `ModelControlCenter/`、`ModelControlCenter-Portable/`、`dist/`、`*.exe`、`*.zip` 都是生成物，不提交到源码仓。
- 真正用于分享下载的文件应该放到 GitHub Release。

## GitHub 发布建议

这个仓库已经按“源码入库，产物走 Release”的方式组织：

1. 修改源码并提交。
2. 更新 `VERSION`。
3. 打 tag，例如 `v2.0.4`。
4. 触发 GitHub Actions 自动构建。
5. 在 Release 中下载或分发安装包与 portable 包。

## 运行要求

- 软件本体无需额外安装 Python。
- 如果要创建和运行容器，仍然需要 Docker Desktop。
- 如果要运行 GPU 模型，建议准备好 NVIDIA 驱动、WSL 以及 Docker GPU 支持。

## 贡献

欢迎提交 issue 和 PR。提交前建议至少做下面几件事：

- 用源码方式跑一遍主程序。
- 跑一遍本地构建脚本，确认安装包和 portable 包都能生成。
- 如果改动涉及 UI 输出、下载流程或 Open WebUI 聚合，请补充验证说明。
