# MaaEnd-Patcher

MaaEnd 补丁工具：针对 MaaEnd（明日方舟：终末地辅助工具）的外置补丁/管理工具。

## 功能

- **修改版本后缀**：禁用 MaaEnd 自动更新与数据上报（Telemetry），仍可用「检查更新」手动检测新版本
- **库存转移移除强制传送**：恢复 `AutoTeleport` 开关（默认关闭），并补充直接进入背包的流程分支
- **解除 Windows 不信任（来源阻止标记）**：清除从网络下载的压缩包解压后残留在 MaaEnd 文件上的 `Zone.Identifier`（Mark of the Web）；「应用补丁」「启动 MaaEnd」会自动执行，也可用「解除文件阻止标记」按钮或 `--unblock-files` 单独处理。只删除 NTFS 附加数据流，不修改文件内容，也不关闭 Defender/SmartScreen
- **解除启动游戏必须置顶的限制（任务链启动）**
  - 保留原有置顶预任务，用于冷启动时在连接控制器前打开游戏/云游戏外壳
  - 额外新增可拖动的普通任务「🚀启动游戏（PC·任务链）」与「🚀启动游戏（网页·任务链）」
  - 因此可以把「关闭游戏（PC/网页）」排在启动任务前面，实现“关闭并写入设置 → 重新启动”，不再只有置顶预任务能启动游戏
- **旧版简易制作与批量简易制作兼容**
  - 保留并继续使用新版 `Crafting`（支持应急食药、精制食药、种植调配、随身装置及硬编码物品清单）
  - 同时恢复旧版通用任务「🧪简易制作（旧版·通用）」与「🔨批量简易制作（旧版·通用）」：直接制作**游戏当前选中**的物品，不切类别、不搜索物品，可用于任意类别与游戏新增物品
  - 旧版任务使用独立的 `MaaEndPatcherLegacyCrafting_*` / `MaaEndPatcherLegacyBatch_*` 节点前缀，不覆盖、不禁用新版流程；批量制作优先使用新版奖励确认锚点，保留旧版 OCR 兜底
- **快捷键仅 MaaEnd 前台生效**：关闭全局快捷键（需手动勾选，不随默认命令行应用）
- **外置更新检查**：支持「自动」（GitHub Releases API → MaaEnd 官网 → MirrorChyan 三级回退）、GitHub、MaaEnd 官网、Mirror酱（MirrorChyan，需用户填写 CDK）四种方式；Mirror酱方式在填写有效 CDK 且发现新版本时会返回带时效的下载链接；CDK 不保存、不写入日志或输出
- **计费网络检测与自动阻止下载**：显示“按流量计费的连接：是/否”，默认每 60 秒检测一次，周期可自定义
- **可靠还原**：应用前自动备份；各功能支持独立撤销，撤销一个功能不会破坏其他补丁

## 文件

- `maaend-patcher.js` — 补丁核心（Node.js，支持 JSONC/源码与发布布局）
- `maaend-check-update.js` — 外置更新检查
- `MaaEndPatcherGUI.ps1` — WinForms GUI（PowerShell）
- `MaaEndPatcherGUI.cmd` / `MaaEndPatcherGUI.vbs` — GUI 启动器
- `MaaEndCacheBlock.ps1` — 缓存重定向 + ACL 阻止下载
- `start-patched.cmd` / `patch-only.cmd` — 命令行启动器
- `tests/` — Node 内置测试框架编写的自动化测试
- `使用说明.txt` — 面向用户的详细说明

## 使用

1. 下载发布包并解压到 MaaEnd 安装目录（包内文件直接与 `interface.json`、`MaaEnd.exe` 同级；发布包不含 `README.md` / `LICENSE`，不会覆盖 MaaEnd 原有文档；这两个文件仅随本项目源码分发）；
2. 双击 `MaaEndPatcherGUI.cmd` 打开；
3. 按需勾选功能（新功能按实际状态显示）：修改版本后缀、库存转移移除强制传送、快捷键仅前台生效、解除启动游戏置顶限制、兼容旧版制作；
4. 点击「应用补丁」或「启动 MaaEnd」。启动前会自动同步当前勾选状态，并自动清除 MaaEnd 文件的 Windows 下载来源阻止标记；下载控制旁的「解除文件阻止标记」按钮可单独执行该检查；
5. 需要管理员权限的功能（如阻止下载、结束 MaaEnd 进程）请以管理员身份运行。

### 启动游戏任务的正确用法

- 首次运行且游戏/云游戏外壳尚未打开时：保留顶部的「启动游戏（PC/网页）」预任务，让 MXU 在连接控制器前打开它；
- 运行过程中需要重启（例如修改画质、重置云游戏黑屏）：在普通任务列表中加入「关闭游戏（PC/网页）」和对应的「启动游戏（…·任务链）」，并把关闭任务排在前面；
- 「启动游戏（PC·任务链）」默认自动检测启动器，仅支持选择区服；需要修改显示设置时，请启用「关闭游戏（PC）」的「关闭后设置游戏」选项；
- 任务链启动依赖 MaaEnd 安装目录中的 `agent/go-service.exe`（由 MaaEnd 自带）和 Windows PowerShell。

### 旧版制作的正确用法

- 启动「🧪简易制作（旧版·通用）」或「🔨批量简易制作（旧版·通用）」前，先在游戏的简易制作界面**手动选中要制作的道具**；
- 两种旧版任务只对当前选中的道具执行制作，不切换类别、不搜索界面列表；
- 新版 `🧪简易制作` 保持不变，可按需选择具体类别与物品；两套任务可以同时出现在任务列表和预设中。

### 更新检查与 Mirror酱 CDK 的用法

- GUI 第二行选择「更新方式」：
  - 「自动」：GitHub → MaaEnd 官网 → Mirror酱（若填写了 CDK，回退到 Mirror酱时会携带）
  - 「GitHub」：只检查 GitHub Releases
  - 「MaaEnd 官网」：只检查官网版本号
  - 「Mirror酱（CDK）」：只通过 MirrorChyan API 检查；**必须填写右侧 CDK 输入框**，输入内容以密码掩码显示
- 发现新版本时结果框会显示下载链接；Mirror酱方式下需有效 CDK 才返回带时效的下载地址；Mirror酱按月卡/季卡/年卡周期订阅（具体方案以官网当前说明为准）
- 按 Mirror酱官方文档：仅检查版本不会扣减下载次数；获取下载链接时才可能计次，并可能触发 7003「CDK 今日下载次数已达上限」（提示明日再试，不自动重试）
- CDK 只通过临时环境变量传给本次 Node 检查子进程，不保存到配置、不显示在日志/标准输出中；过期、错误、类型不匹配、今日下载次数达上限、封禁等错误会给出中文提示并脱敏 CDK

## 命令行

```powershell
node maaend-patcher.js [MaaEnd安装目录] [功能参数...]
```

- 不传目录时使用脚本所在目录；
- 不传功能参数时默认应用：`auto-update`、`teleport`、`launch-order`、`legacy-crafting`，并执行 `unblock-files`（`local-hotkey` 必须显式指定或使用 `--all`）。

| 应用 | 撤销 | 说明 |
| --- | --- | --- |
| `--auto-update` | `--revert-auto-update` | 修改/恢复版本后缀（只改 `version`，保留其它 import 与配置） |
| `--teleport` | `--revert-teleport` | 恢复/撤销库存转移开关与背包分支 |
| `--local-hotkey` | `--revert-local-hotkey` | 关闭/恢复全局快捷键 |
| `--launch-order` | `--revert-launch-order` | 添加/移除任务链启动任务与辅助脚本 |
| `--legacy-crafting` | `--revert-legacy-crafting` | 恢复/移除旧版通用简易制作与批量制作 |
| `--unblock-files` | — | 清除 MaaEnd 目录的 Windows 下载来源阻止标记（Mark of the Web），只删附加数据流不改内容 |
| `--all` | — | 应用全部功能（含 `local-hotkey`） |

- 未知参数、同时指定多个安装目录、对同一功能同时指定应用与撤销都会直接失败（退出码 1）；对不同功能可以在一次调用中混合应用与撤销（GUI 同步勾选状态时会这样使用）；
- 支持两种安装形态：发布包（`resource/pipeline/nodes.json` 已合并）与源码/资源分离布局（`assets/interface.json` + 独立 Pipeline 文件）；前者把新节点并入 `nodes.json`，后者写出独立的 `MaaEndPatcher*.json`；
- 若当前 MaaEnd 已原生包含旧版制作（旧版无选项的 `Crafting` 与 `SimpleProductionBatchStart`），旧版制作补丁会自动跳过，避免重复任务。

### 外置更新检查命令行

```powershell
node maaend-check-update.js [MaaEnd安装目录] [stable|beta] [--source auto|github|official|mirror] [--cdk <CDK>]
```

- `--source mirror` 必须提供 `--cdk <CDK>`，也可通过环境变量 `MIRRORCHYAN_CDK` 提供（命令行 `--cdk` 优先；显式传入 `--cdk ""` 可覆盖环境变量）；
- 不传 `--source` 时为 `auto`；`--cdk` 在自动方式中仍会用于 Mirror酱回退；
- Mirror酱成功时输出仍保持原有 12 个字段：`downloadSource` 为 `mirrorchyan`，`downloadUrl` 为带时效链接，`updateType` 为 `full` 或 `incremental`；
- 输出、错误信息与日志均不会包含 CDK 明文。

## 测试与验证

环境：Node.js 18+；PowerShell 脚本需要 Windows PowerShell 5.1+。

```powershell
.\tests\run-tests.cmd
# 或者分别运行：
node tests\patcher.test.js
node tests\update-check.test.js
```

- `tests/patcher.test.js`：应用/撤销、默认应用、幂等性、独立撤销互不破坏、备份时间戳排序与保留上限、源码/发布布局、参数校验、旧版原生跳过、辅助脚本生成、Mark-of-the-Web 清除等；
- `tests/update-check.test.js`：SemVer 预发布排序、备份选择、Windows 资产筛选、三级回退与参数校验（使用本地 fetch 桩，不访问真实网络）；
- 已在本机真实的 MaaEnd `v3.6.0-beta.3` / MXU 2.13.0 副本上完成实测：真实界面可加载新任务、添加并拖拽“关闭游戏”到任务链启动之前、新旧制作任务同时可见；真实 Go 服务收到正确区服 JSON；真实 ACL/Junction 阻止与恢复成功；完整撤销后 `interface.json`、`nodes.json`、`resource_adb/pipeline/nodes.json` 与 `ItemTransfer.json` 均与原始安装语义一致；
- 已用真实 MaaEnd 副本验证 GUI 状态显示与按钮同步、发布 zip 扁平覆盖安装不覆盖 MaaEnd 原有 README/LICENSE。

> 说明：未在真实游戏中执行完整自动化任务链；游戏内 OCR/模板识别与任务链启动后的实际画面重绑仍需在具体游戏会话中验收。MaaEnd 更新或重新解压后如果重新出现下载来源阻止标记，重新点击「应用补丁」/「启动 MaaEnd」或「解除文件阻止标记」即可。

## 兼容性与已知限制

- 开发与验证基线：MaaEnd `v3.6.0-beta.3`（issue #7944 / #7796 对应版本）；对早期仍含新版 `Crafting` 与启动预任务的版本会按实际节点自动降级适配；
- MXU / MaaEnd 的预任务机制本身要求“连接控制器前”执行，因此冷启动仍需保留顶部预任务或手动先启动游戏；本补丁解除的是“只有置顶预任务能启动游戏”的能力限制，并支持任务链中的关闭→启动顺序；
- 旧版批量制作依赖游戏当前 UI 的识别与奖励确认；当前优先走新版奖励锚点，若版本差异导致效果变化，可在任务链中改用新版 `Crafting`；
- 外部更新检查的行情/下载链接来自第三方公开接口，接口变更、限流或网络不可达时会按既有顺序回退或给出错误提示。

## 依赖

- Node.js 18+（用于补丁、更新检查和测试）
- Windows PowerShell 5.1+（GUI 与缓存阻止脚本）

## 免责声明

- 本工具为第三方补丁，使用本补丁引发的 bug 请勿联系 MaaEnd 开发者。
- MaaEnd 本身是违反游戏用户使用协议的工具，使用前请自行评估风险。
- 游戏脚本类工具存在账号风险，请自行权衡。

## 作者

邮箱：3039053739@qq.com
