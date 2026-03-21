# Contributing

这个仓库是一个 Windows 本地桌面工具项目。贡献时优先保证两件事：

- 功能行为清楚，变更理由可解释
- 发布链路不被破坏，安装包和 portable 包仍然能生成

## 开发环境

建议环境：

- Windows PowerShell 5.1 或更高版本
- Docker Desktop
- WSL
- Inno Setup 6
- `ps2exe`

安装示例：

```powershell
Install-Module ps2exe -Scope CurrentUser -Force
winget install -e --id JRSoftware.InnoSetup
```

## 代码结构

主要文件：

- `model-control-center.ps1`: WPF 界面逻辑
- `model-control-center-core.ps1`: 核心函数、依赖检测、脚本调用
- `model-control-center.xaml`: UI 定义
- `comfyui-docker/`: ComfyUI 相关脚本
- `vllm-openwebui/`: vLLM / Open WebUI 相关脚本
- `installer/`: 安装包脚本和安装前文案

## 开发流程

1. 从 `main` 拉出分支。
2. 修改代码。
3. 本地运行源码版确认主流程不崩：

```powershell
powershell -ExecutionPolicy Bypass -File .\model-control-center.ps1
```

4. 本地跑一遍构建：

```powershell
powershell -ExecutionPolicy Bypass -File .\build-model-control-center-release.ps1
```

5. 确认生成物只出现在本地，不被提交到仓库。

## 提交前检查

至少确认以下几点：

- PowerShell 脚本没有语法错误
- UI 关键流程能启动
- 如果改了依赖安装或镜像构建，执行输出能正常显示
- 如果改了 Open WebUI / vLLM 聚合逻辑，至少手动验证一次相关流程
- 如果改了发布脚本或 workflow，至少解释清楚变更影响

## 关于生成物

不要把这些内容提交进源码仓：

- `dist/`
- `ModelControlCenter/`
- `ModelControlCenter-Portable/`
- `*.exe`
- `*.zip`
- 本地运行产生的 `data/`

这些内容应该只出现在本地构建目录和 GitHub Release 中。

## 版本与发布

发布前请同步更新：

- `VERSION`
- `CHANGELOG.md`
- `README.md` 中的当前版本说明
- `installer/install-notes.txt` 中的安装说明

推荐发布流程：

1. 合并到 `main`
2. 更新版本号
3. 打 tag，例如 `v2.0.5`
4. 等待 GitHub Actions 的 `Release Build`
5. 检查 Release 资产是否正确

## Pull Request 内容

PR 描述建议至少包含：

- 这个改动解决了什么问题
- 为什么这样改
- 本地做了哪些验证
- 有什么已知限制或后续项
