MaaEnd-Patcher 内置运行时与内部文件
====================================

本目录随完整版发布包附带，用于直接运行补丁与更新检查，用户无需另行安装 Node.js。
精简版（文件名带 -lite）不包含 node.exe，可在 GUI 中点击「安装 Node.js 依赖」从 Node.js 官方渠道下载安装。
其中还包含 GUI 的内部运行文件，请勿删除或改名。

- Node.js 版本：v26.15.1（官方最新 LTS，Lithium；完整版内置）
- 平台：Windows x64（win32-x64）
- node.exe：官方 Node.js 可执行文件，未作修改（v26.15.1 官方 win-x64 zip SHA-256：d2547f11d5f9b9d227c73ae32ce7c47ea9acfdf1fe77421268909c5e0c37de1e；已校验 SHASUMS256 与 Authenticode 签名）
- LICENSE：Node.js 许可证与第三方组件声明
- launch-gui.vbs：无窗口启动辅助文件（由 MaaEndPatcherGUI.exe 调用，勿直接运行）
- MaaEndPatcherGUI.dat：GUI 内部运行脚本（由 MaaEndPatcherGUI.exe 启动，勿直接运行）
- MaaEndCacheBlock.ps1：缓存写入限制内部脚本（实验性；由 GUI 调用）
- MaaEndInstallNode.ps1：一键安装/全局安装 Node.js 运行时的内部脚本（由 GUI 调用；从 nodejs.org 官方渠道下载并校验）

用户只需双击根目录的 MaaEndPatcherGUI.exe；请勿删除本目录。
