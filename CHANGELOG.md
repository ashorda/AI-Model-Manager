# Changelog

## 2.0.4

- 修复 `刷新共享 Open WebUI` 时的 PowerShell 参数绑定错误。
- 修复共享 Open WebUI 刷新脚本在容器不存在时的容错问题。
- 改造底层进程流式输出，依赖安装、镜像下载、镜像构建可实时显示日志。
- 为 Docker pull / build 日志增加更细粒度的进度汇总提示。
- 执行输出文本增加自动折行，避免超长日志影响界面布局体验。
- 新增统一发布脚本，自动生成 exe、portable zip 和安装包。
- 构建产物补充 `ModelControlCenter.exe.config`，避免长路径配置丢失。
- 补齐 README、使用说明、安装说明和 GitHub Release / Actions 发布流程。

