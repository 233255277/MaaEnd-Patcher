MaaEnd-Patcher 内置运行时与内部文件
====================================

本目录随发布包附带，用于直接运行补丁与更新检查，用户无需另行安装 Node.js。
其中还包含 GUI 的内部运行文件，请勿删除或改名。

- Node.js 版本：v24.22.3
- 平台：Windows x64（win32-x64）
- node.exe：官方 Node.js 可执行文件，未作修改
- LICENSE：Node.js 许可证与第三方组件声明
- launch-gui.vbs：无窗口启动辅助文件（由 MaaEndPatcherGUI.exe 调用，勿直接运行）
- MaaEndPatcherGUI.dat：GUI 内部运行脚本（由 MaaEndPatcherGUI.exe 启动，勿直接运行）
- MaaEndCacheBlock.ps1：下载控制内部脚本（由 GUI 调用）

用户只需双击根目录的 MaaEndPatcherGUI.exe；请勿删除本目录。
