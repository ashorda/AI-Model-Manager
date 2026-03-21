AI Model Manager 2.0.4

启动方式：
- 双击 ModelControlCenter.exe

主要功能：
- 创建 diffusers / vLLM 模型服务
- 检测 Docker、WSL、GPU 与常用镜像状态
- 安装 Docker、下载 vLLM / Open WebUI / ComfyUI 相关镜像
- 刷新共享 Open WebUI，并查看当前已聚合的 vLLM 模型

2.0.4 重点更新：
- 修复刷新共享 Open WebUI 报错
- 下载与构建过程支持更实时的执行输出和进度观察
- 执行输出自动换行，界面不再被长日志撑宽

注意：
- 软件本体无需额外安装 Python
- 如需创建和运行容器，仍然需要 Docker Desktop
- 如需运行 GPU 模型，仍然需要 NVIDIA 驱动、WSL 与 Docker GPU 支持
