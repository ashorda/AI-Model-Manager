<div align="center">

# AI Model Manager

自动加载支持 `diffusers` 和 `vLLM` 的本地模型，并尽量用更直观的图形界面帮助用户一键使用已经下载好的模型。

[![Release](https://img.shields.io/github/v/release/ashorda/AI-Model-Manager)](https://github.com/ashorda/AI-Model-Manager/releases)
[![CI](https://github.com/ashorda/AI-Model-Manager/actions/workflows/ci.yml/badge.svg)](https://github.com/ashorda/AI-Model-Manager/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/ashorda/AI-Model-Manager)](./LICENSE)

[下载 Releases](https://github.com/ashorda/AI-Model-Manager/releases) • [查看更新日志](./CHANGELOG.md) • [贡献说明](./CONTRIBUTING.md)

</div>

![AI Model Manager Screenshot](./docs/images/model-control-center-deps.png)

## 项目定位

`AI Model Manager` 是一套面向 Windows 的本地模型管理工具，当前主要聚焦两类工作流：

- `diffusers -> ComfyUI`
- `LLM -> vLLM + Shared Open WebUI`

它不是一个泛化的“模型启动器”。这个项目更关注把本地模型服务真正麻烦的部分收束成一个可见、可维护、可分发的桌面工具：

- 检查 Docker / WSL / GPU / 镜像状态
- 自动补齐常用依赖和镜像
- 创建模型服务
- 刷新共享 Open WebUI
- 查看聚合状态和执行日志

当前发布版本：`2.0.4`

## 2.0.4 更新

- 修复 `vLLM 工具 -> 刷新共享 Open WebUI` 的参数绑定报错
- 依赖安装、镜像下载、镜像构建支持实时执行日志和更细粒度的进度展示
- 执行输出区域自动折行，不再因为超长日志把界面视觉上往右撑开
- 统一源码仓、构建脚本、安装包、portable 包和 GitHub Release 流程

## 下载

可执行文件不放在源码仓。安装包和 portable 包统一从 GitHub Releases 下载：

- 安装版：`ModelControlCenter-Setup.exe`
- 便携版：`ModelControlCenter-Portable.zip`

入口：

- [GitHub Releases](https://github.com/ashorda/AI-Model-Manager/releases)

## 快速开始

### 直接使用发布版

1. 从 [Releases](https://github.com/ashorda/AI-Model-Manager/releases) 下载安装版或 portable 包。
2. 启动 `ModelControlCenter.exe`。
3. 首次启动时先看一遍依赖检测结果。
4. 如果要运行容器，请先保证 Docker Desktop 可用。

### 运行源码版

```powershell
powershell -ExecutionPolicy Bypass -File .\model-control-center.ps1
```

## 运行要求

- 软件本体无需额外安装 Python
- 如果要创建和运行容器，仍然需要 Docker Desktop
- 如果要运行 GPU 模型，建议准备好 NVIDIA 驱动、WSL 以及 Docker GPU 支持

## 仓库结构

- `model-control-center.ps1`: 主界面与交互逻辑
- `model-control-center-core.ps1`: 底层能力、依赖检测、脚本调用、运行时工具函数
- `model-control-center.xaml`: WPF 界面定义
- `comfyui-docker/`: ComfyUI 相关运行时脚本与 Dockerfile
- `vllm-openwebui/`: vLLM / Shared Open WebUI 相关运行时脚本
- `installer/`: Inno Setup 安装器脚本与安装前说明
- `build-model-control-center-release.ps1`: 本地一键构建脚本
- `PACKAGE-README.txt`: 随安装版与 portable 版一起分发的简版说明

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

- `ModelControlCenter/`、`ModelControlCenter-Portable/`、`dist/`、`*.exe`、`*.zip` 都是生成物，不提交到源码仓
- 真正用于分享下载的文件应该放到 GitHub Release

## 发布流程

仓库已经按“源码入库，产物走 Release”的方式组织：

1. 修改源码并提交到 `main`
2. 更新 `VERSION`
3. 打 tag，例如 `v2.0.4`
4. 触发 GitHub Actions 构建
5. 在 Release 中下载或分发安装包与 portable 包

当前仓库还包含：

- `CI`: 做基础 PowerShell 语法检查
- `Release Build`: 负责构建安装包与 portable 包

## 贡献

欢迎提交 issue 和 PR。提交前请至少做到：

- 用源码方式跑一遍主程序
- 跑一遍本地构建脚本，确认安装包和 portable 包都能生成
- 如果改动涉及 UI 输出、下载流程或 Open WebUI 聚合，请补充验证说明

更完整的协作约定见 [CONTRIBUTING.md](./CONTRIBUTING.md)。
