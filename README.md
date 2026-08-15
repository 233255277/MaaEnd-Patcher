# MaaEnd-Patcher

MaaEnd 补丁工具：针对 MaaEnd（明日方舟：终末地辅助工具）的外置补丁/管理工具。

## 功能

- 修改版本后缀：禁用 MaaEnd 自动更新与数据上报（Telemetry）
- 库存转移移除强制传送，恢复含气液体瓶子的支持
- 外置更新检查：GitHub Releases API → MaaEnd 官网 → MirrorChyan 三级回退
- 计费网络检测：显示“按流量计费的连接：是/否”
- 阻止更新下载：重定向 cache 子目录 + 禁止 cache 目录写入（需管理员）
- 自动阻止计费网络下载：默认每 60 秒检测一次，周期可自定义
- 管理员权限检测与提示

## 文件

- `maaend-patcher.js` — 补丁核心（Node.js）
- `maaend-check-update.js` — 外置更新检查
- `MaaEndPatcherGUI.ps1` — WinForms GUI（PowerShell）
- `MaaEndPatcherGUI.cmd` — GUI 启动器（隐藏窗口）
- `MaaEndPatcherGUI.vbs` — 无窗口 GUI 启动器
- `MaaEndCacheBlock.ps1` — 缓存重定向 + ACL 阻止下载
- `start-patched.cmd` / `patch-only.cmd` — 命令行启动器
- `使用说明.txt` — 使用说明

## 使用

1. 下载并解压到 MaaEnd 安装目录；
2. 双击 `MaaEndPatcherGUI.vbs` 打开 GUI（无黑框）；
3. 按需勾选功能并点击「应用补丁」；
4. 需要管理员权限的功能（如阻止下载、结束 MaaEnd 进程）请以管理员身份运行。

## 依赖

- Node.js 18+（用于补丁和更新检查）
- Windows PowerShell 5.1+

## 免责声明

- 本工具为第三方补丁，使用本补丁引发的 bug 请勿联系 MaaEnd 开发者。
- MaaEnd 本身是违反游戏用户使用协议的工具，使用前请自行评估风险。
- 游戏脚本类工具存在账号风险，请自行权衡。

## 作者

邮箱：3039053739@qq.com
