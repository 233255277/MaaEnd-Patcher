#requires -Version 5.1
<#
.SYNOPSIS
    MaaEnd-Patcher 真实 GUI 端到端回归测试。

.DESCRIPTION
    在系统 TEMP 下创建一次性 fixture（MaaEnd 目录）、临时 LOCALAPPDATA、临时 GUI 副本，
    启动真实的 WinForms GUI（runtime\MaaEndPatcherGUI.dat 的字节副本），通过 Windows UI Automation
    操作真实控件（文本框 ValuePattern、复选框 TogglePattern、下拉框 SelectionItemPattern），
    点击“应用补丁”与“一键还原”，校验界面状态标签、真实文件与生成物，最后关闭并重启验证
     remembered lastRoot 与干净状态，同时验证同一 LOCALAPPDATA 的单实例提示。
    一次运行依次执行 8 个真实 GUI 场景：
      1) 主场景（release 根布局）：全量功能（版本调试版/快捷键/滑索/库存转移/任务链启动/等待 10）、
         应用→断言→一键还原→断言→关闭→重启记住目录且干净→单实例提示→再次关闭；
      2) 扩展场景 A / assets-config（F-02 回归 + N-01 混合配置）：assets/interface.json +
         assets/config/mxu-MaaEnd.json（真配置 delay=12/theme=dark）同时放 root/config/mxu.json
         decoy（delay=7/theme=decoy）；初始识别连接等待 12 秒（非 decoy 的 7 秒、输入框 enabled）与
         快捷键“全局”；UIA 改等待 10 + 勾选快捷键并应用，断言 assets/config 写入且校验通过、
         root decoy 字节/语义保持 7 不变（只改 assets）、摘要为“已应用（部分功能）”，一键还原后两者恢复；
      3) 扩展场景 B / partial（仅 launch-order 部分功能摘要）：仅勾选“解除启动游戏置顶限制”
         （不改版本、不勾其它功能），应用后 Patched=false/PartialApplied=true →
         “补丁状态：已应用（部分功能）”，还原后回到“尚未应用”，生成任务/节点/导入被清理；
      4) 扩展场景 C / start-stop（v0.2.2 启动 MaaEnd 前停止旧进程）：fixture 内放真实可执行
         dummy MaaEnd.exe（优先复制系统 notepad.exe；本机 notepad 启动即退出时改用 mstsc.exe/cmd.exe），
         先启动旧 dummy，再点 GUI“启动 MaaEnd”，断言旧 PID 被结束、日志顺序（启动前检查→检测到旧进程→
         同步→正在启动 MaaEnd.exe）、新 dummy PID 不同且是带可见窗口的真实进程；只操作 fixture dummy，
         不碰真实安装；随后清理新 dummy 并关闭 GUI。
      5) 扩展场景 D / delay-only（N-02 仅连接等待 12→10）：不改版本、不勾任何复选框，仅 UIA 改等待 10；
         应用后 ConnectDelayApplied=true → 摘要“已应用（部分功能）”，config 写入 10 且最早备份保留 12、
         无版本 meta/生成物；一键还原可触发确认并成功（hasApplied 由 ConnectDelayApplied 触发）；
         还原后 config=12、摘要“尚未应用”。另在应用前验证：仅 MXU 原有 delay=12 且无备份时点一键还原
         不弹确认框、走“没有发现需要还原…”信息提示且不改文件。
      6) 扩展场景 E / version-keep（v0.3.0 版本下拉第 4 项“不修改（保持原版本）”）：UIA 选“不修改（保持原版本）”
         + 仅勾传送；应用日志无 --version-status、含“版本状态：不修改（保持原版本），跳过版本切换与版本校验。”，
         interface.version 始终 beta.3（interface 整份未改）、无版本 meta、无 interface 备份、传送生效且摘要“已是最新”；
         还原后全部恢复、日志无“已恢复初始版本状态”。
      7) 扩展场景 F / v030-ui-cdk-log：v0.3.0 新 UI 只读断言（版本下拉 4 项/频道 2 项默认正式版/来源 4 项；
         “打开 MaaEnd 目录”“打开日志”“限制缓存写入（实验性）”“恢复缓存写入”“重新检测网络”等按钮；
         自动缓存限制默认 Off、记住 CDK 默认 Off；Node 完整包标签与安装按钮文案存在但绝不点击）；
         CDK 显式授权（临时 LOCALAPPDATA settings 预置测试值 TEST-CDK-E2E；启动不自动读取/不回填、日志无明文；
         读取按钮先“否”不填、再“是”才填入；清除按钮先“否”不清、再“是”移除 settings CDK 键并清空输入、MXU 配置字节不变；
         清除后再读取提示未找到；不勾记住时输入不保存、刷新不清空、重启后为空）；
        持久日志 logs\gui.log（存在、[yyyy-MM-dd HH:mm:ss]、含启动/操作日志、不含 CDK 明文/无 PowerShell 调用栈）；
         事件驱动网络（启动日志“计费网络检测已启用事件触发…无周期轮询”、无“每 60 秒”/旧“自动阻止…已启用”日志）。
      8) 扩展场景 G / lite（v0.3.1-lite 精简包真实启动 + Node 依赖 UI）：把 workspace 的
         MaaEnd-Patcher-v0.3.1-lite.zip（SHA256 ED7C6D27…F271BCE，11 条目、无 runtime\node.exe）解压到临时工具目录；
         真实启动 MaaEndPatcherGUI.exe（WinExe→launch-gui.vbs→隐藏 PowerShell GUI），处理须知；
         断言 Node 标签“Node.js 运行时：未安装（精简包）”、按钮“一键安装 Node.js 依赖（官方下载）”、
         无完整包标签/按钮、GUI/状态/持久日志/事件网络/CDK 默认值正常；点击安装按钮→确认框（nodejs.org/SHA-256/
         约 30-40MB/工具 runtime 目录/当前用户全局目录/PATH/不需要管理员权限）→只点“否”，
         断言无下载/无安装（工具 runtime 无 node.exe、临时 LOCALAPPDATA\Programs\nodejs 无 node.exe）、
         真实 HKCU 用户 PATH 与真实用户 node 路径状态前后完全一致、真实用户 MaaEnd/MXU PID 集合不变；刷新后仍为精简包；关闭 GUI 正常。
    安全边界：用户真实 MaaEnd/MXU 可能在运行——本测试只读快照 fixture 外部的 MaaEnd*/MXU* PID 集合并断言全测试前后
    完全不变；绝不结束/重启外部进程；清理只按 fixture 路径+PID 精准清理并只断言 fixture 内无残留。绝不点击
    完整包 Node.js 安装按钮（避免写真实用户 PATH；lite 场景仅点“否”取消）或缓存限制/恢复按钮（避免改真实 ACL）；CDK 仅用测试值。
    不读取、不启动、不修改真实 MaaEnd 安装目录；只清理本脚本启动的 GUI 进程、fixture dummy 与自己的临时目录。
    本文件必须保持 UTF-8 BOM（Windows PowerShell 5.1 读取中文字面量所需）。

.PARAMETER ProjectRoot
    MaaEnd-Patcher 项目根目录。默认是 tests 的上一级目录。

.PARAMETER KeepTemp
    即使测试通过也保留临时目录（排障用）。

.PARAMETER ForceProjectToolHome
    强制 MAAEND_PATCHER_TOOL_HOME 指向项目根，不自动使用临时工具副本。
    本工作区内置 runtime\node.exe 继承 Low 完整性标签，无法写入中等完整性 TEMP，通常不应加此开关。

.PARAMETER StartupTimeoutSec
    等待 GUI 启动/用户须知/主窗体的超时（秒）。

.PARAMETER ApplyTimeoutSec
    点击“应用补丁”后等待全部文件生效的超时（秒）。

.PARAMETER RestoreTimeoutSec
    确认“一键还原”后等待完成提示+恢复的超时（秒）。

.PARAMETER LiteZipPath
    v0.3.0 精简包 zip（MaaEnd-Patcher-v0.3.1-lite.zip）路径；默认在项目根上一级与项目根下自动查找。
    场景 G 会把它解压到临时工具目录并真实启动 MaaEndPatcherGUI.exe，只点 Node 安装确认框“否”，绝不安装/不写 PATH。

.PARAMETER LiteZipSha256
    覆盖 lite 场景期望的 ZIP SHA256（默认值见脚本内；用于预验证/新版本 zip 构建前后对齐，正式运行无需指定）。

.PARAMETER SkipLite
    跳过第 8 场景 G（lite 精简包启动/Node UI 取消）。仅用于排障/临时环境无 lite zip 时；默认完整运行 8 场景。

.NOTES
    环境前提：
      * Windows PowerShell 5.1（脚本自身保持 UTF-8 BOM），交互式桌面会话（WinForms 窗口需可见，UIA 才能操作）；
      * 当前网络为非“按流量计费”连接。本脚本在 2026-12-19 的测试环境为“按流量计费的连接：否”；
        若系统处于计费网络且旧式自动阻止开启会改写临时 fixture 的 cache；v0.3.0 自动缓存限制默认关闭，
        本脚本仍不对计费网络场景做断言（会如实失败而不是伪造通过）；
      * 管理员权限可选：非管理员会自动读取并确认“权限提示”。
      * 场景 4 会短暂显示 fixture dummy 的窗口（notepad 不可用时为 mstsc “远程桌面连接”或 cmd 控制台），
        并在断言后立即结束该 dummy；若本机 notepad.exe 复制的 MaaEnd.exe 能稳定驻留则优先使用 notepad。
      * 用户真实 MaaEnd/MXU 可能在运行：脚本只读快照 fixture 外部的 MaaEnd*/MXU* PID 集合并断言全测试前后
        完全不变；不结束/不重启外部进程；只按 fixture 路径+PID 清理自己的 dummy；不点 Node.js 安装按钮
        （避免写真实用户 PATH）与缓存限制按钮（避免改真实 ACL）；CDK 仅用测试值 TEST-CDK-E2E。
    隔离说明：
      * 只使用 %TEMP%\maaend-gui-e2e-* 下的临时 fixture、临时 LOCALAPPDATA、临时 GUI 副本，
        不读取、不启动、不修改真实 MaaEnd 安装目录；结束时清理自己启动的 GUI 进程与自己的临时目录；
      * 默认令 MAAEND_PATCHER_TOOL_HOME 指向项目根、移除 MAAEND_PATCHER_HOME。若内置 runtime\node.exe
        无法写入 TEMP（例如本工作区内它继承了 Low 完整性标签，写中等完整性 TEMP 得到 EPERM），
        脚本会自动把项目工具文件同字节复制到临时工具目录并改指向该副本（会核对 maaend-patcher.js 哈希与
        node.exe 大小/修改时间，并实际探测复制后的 node 可写 TEMP）。在正常环境会自动直接使用项目根。
    版本预期：
      * fixture 的 interface.version 为 v3.6.0-beta.3；选择“调试版”后，当前补丁核心按 beta 序号生成
        v3.6.0-custom.3（不是 custom.1）。应用/还原断言均以实际规则为准。
    摘要规则（v0.2.2 GUI 起）：
      * Patched = AutoUpdate≠未知 且 AutoTeleport 已恢复 且 NodesReady 已就绪 → “补丁状态：已是最新”；
      * 否则 PartialApplied（AutoUpdate 已禁用 / AutoTeleport 已恢复 / NodesReady 已就绪 /
        LocalHotkey 仅前台（已应用）/ LaunchTasks 已启用 / LegacyCrafting 已启用 / ZiplineAlways 已解锁 /
        ConnectDelayApplied 仅连接等待被工具改过）→ “补丁状态：已应用（部分功能）”；
      * 否则 “补丁状态：尚未应用”。主场景全量应用后为“已是最新”；assets 场景应用后（LocalHotkey 已应用）
        与仅 launch-order 场景应用后均为“已应用（部分功能）”。
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = '',
    [string]$LiteZipPath = '',
    [string]$LiteZipSha256 = '',
    [switch]$SkipLite,
    [switch]$KeepTemp,
    [switch]$ForceProjectToolHome,
    [int]$StartupTimeoutSec = 25,
    [int]$ApplyTimeoutSec = 90,
    [int]$RestoreTimeoutSec = 90
)

$ErrorActionPreference = 'Stop'
$script:StartTime = Get-Date
$script:PassCount = 0
$script:FailCount = 0
$script:Success = $false
$script:ExitCode = 0
$script:TempBase = $null
$script:DriverExe = $null
$script:GuiProcs = New-Object System.Collections.ArrayList
$script:TrackedPids = New-Object System.Collections.ArrayList
$script:LastDriverExit = 0
$script:LastDump = ''
$script:LastState = ''
$script:StatusLabels = $null
$script:EnvBackup = @{}
$script:OldConsoleEncoding = $null
$script:ToolHome = ''
$script:ToolHomeMode = ''
$script:Root = ''
$script:LocalAppData = ''
$script:GuiScript = ''
$script:Ps51 = ''
$script:ForceProjectToolHome = [bool]$ForceProjectToolHome
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:NoticeDump = ''
$script:PermissionDump = ''
$script:ScenarioStats = New-Object System.Collections.ArrayList
$script:LastScenarioApplyMs = 0
$script:LastScenarioRestoreMs = 0
$script:LastScenarioStartMs = 0
$script:LastScenarioLiteStartupMs = 0
$script:DummyRoots = New-Object System.Collections.ArrayList

$script:TitleMain = 'MaaEnd 补丁管理工具'
$script:OriginalImports = @(
    'tasks/pretasks/LaunchGamePC.json',
    'tasks/pretasks/LaunchCloudWeb.json',
    'tasks/CloseGamePC.json',
    'tasks/Crafting.json',
    'tasks/ItemTransfer.json'
)
# Zipline.json 原始内容是带注释的 JSONC，不能直接 ConvertFrom-Json，因此不进入 canonical 快照，
# 而是在 Assert-FixtureRestored 中做结构化断言。
$script:CanonicalJsonFiles = @(
    'interface.json',
    'config\mxu-MaaEnd.json',
    'tasks\ItemTransfer.json',
    'resource\pipeline\nodes.json',
    'resource_adb\pipeline\nodes.json',
    'tasks\CloseGamePC.json',
    'tasks\Crafting.json',
    'tasks\pretasks\LaunchGamePC.json',
    'tasks\pretasks\LaunchCloudWeb.json'
)
$script:InitialExpected = [ordered]@{
    '版本'         = '版本：v3.6.0-beta.3'
    '自动更新'     = '自动更新：未禁用（仍会自动更新）'
    '库存转移'     = '库存转移：未恢复（强制传送）'
    '库存转移流程' = '库存转移流程：未就绪'
    '快捷键'       = '快捷键：全局'
    '启动游戏任务' = '启动游戏任务：未启用'
    '旧版制作兼容' = '旧版制作兼容：未启用'
    '滑索隐藏选项' = '滑索隐藏选项：未解锁'
    '连接前等待'   = '连接前等待：12 秒'
    '补丁状态'     = '补丁状态：尚未应用'
}
$script:AppliedExpected = [ordered]@{
    '版本'         = '版本：v3.6.0-custom.3'
    '自动更新'     = '自动更新：已禁用（非强制）'
    '库存转移'     = '库存转移：已恢复（默认关闭）'
    '库存转移流程' = '库存转移流程：已就绪'
    '快捷键'       = '快捷键：仅前台（已应用）'
    '启动游戏任务' = '启动游戏任务：已启用（仅网页可选）'
    '旧版制作兼容' = '旧版制作兼容：未启用'
    '滑索隐藏选项' = '滑索隐藏选项：已解锁'
    '连接前等待'   = '连接前等待：10 秒'
    '补丁状态'     = '补丁状态：已是最新'
}

# ---------------------------------------------------------------------------
# 日志与断言
# ---------------------------------------------------------------------------
function Get-ElapsedSeconds {
    return ((Get-Date) - $script:StartTime).TotalSeconds
}
function Write-Info {
    param([string]$Message)
    Write-Host ("[{0:0.0}s][INFO] {1}" -f (Get-ElapsedSeconds), $Message)
}
function Write-Step {
    param([string]$Message)
    Write-Host ("[{0:0.0}s][STEP] {1}" -f (Get-ElapsedSeconds), $Message)
}
function Write-Note {
    param([string]$Message)
    Write-Host ("[{0:0.0}s][NOTE] {1}" -f (Get-ElapsedSeconds), $Message)
}
function Add-Pass {
    param([string]$Message)
    $script:PassCount++
    Write-Host ("[OK] {0}" -f $Message)
}
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw ("断言失败：{0}" -f $Message) }
    Add-Pass $Message
}
function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ([string]$Actual -ne [string]$Expected) {
        throw ("断言失败：{0}（期望 [{1}]，实际 [{2}]）" -f $Message, $Expected, $Actual)
    }
    Add-Pass ("{0} = [{1}]" -f $Message, $Actual)
}
function Assert-Contains {
    param([string]$Text, [string]$Needle, [string]$Message)
    if ([string]::IsNullOrEmpty($Text) -or -not $Text.Contains($Needle)) {
        throw ("断言失败：{0}（未找到文本 [{1}]）" -f $Message, $Needle)
    }
    Add-Pass $Message
}
function Assert-SequenceEqual {
    param($Actual, $Expected, [string]$Message)
    $a = @($Actual | ForEach-Object { [string]$_ })
    $e = @($Expected | ForEach-Object { [string]$_ })
    $ok = ($a.Count -eq $e.Count)
    if ($ok) {
        for ($i = 0; $i -lt $a.Count; $i++) {
            if ($a[$i] -ne $e[$i]) { $ok = $false; break }
        }
    }
    if (-not $ok) {
        throw ("断言失败：{0}（期望 [{1}]，实际 [{2}]）" -f $Message, ($e -join ', '), ($a -join ', '))
    }
    Add-Pass ("{0} = [{1}]" -f $Message, ($a -join ', '))
}
function Get-FixtureFiles {
    param([string]$Root, [switch]$ExcludeCache)
    $files = @(Get-ChildItem -LiteralPath $Root -Recurse -File | ForEach-Object {
        $_.FullName.Substring($Root.Length).TrimStart('\')
    })
    if ($ExcludeCache) { $files = @($files | Where-Object { $_ -notmatch '^cache\\' }) }
    return @($files | Sort-Object)
}
function Read-JsonFile {
    param([string]$Path)
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json)
}
function Write-TextFile {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, $script:Utf8NoBom)
}
function Write-JsonFile {
    param([string]$Path, $Value)
    $json = $Value | ConvertTo-Json -Depth 30
    Write-TextFile -Path $Path -Text ($json + "`n")
}

# 递归规范化 JSON（对象 key 排序），用于跨“补丁改写过的 JSON”做语义快照比较。
function ConvertTo-CanonicalJson {
    param($Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [string]) { return (ConvertTo-Json -InputObject $Value -Compress) }
    if ($Value -is [System.Collections.IDictionary]) {
        $keys = @($Value.Keys | ForEach-Object { [string]$_ } | Sort-Object -CaseSensitive)
        $parts = foreach ($k in $keys) {
            (ConvertTo-Json -InputObject $k -Compress) + ':' + (ConvertTo-CanonicalJson $Value[$k])
        }
        return '{' + (@($parts) -join ',') + '}'
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $props = @($Value.PSObject.Properties | Sort-Object Name)
        $parts = foreach ($p in $props) {
            (ConvertTo-Json -InputObject $p.Name -Compress) + ':' + (ConvertTo-CanonicalJson $p.Value)
        }
        return '{' + (@($parts) -join ',') + '}'
    }
    if (($Value -is [System.Collections.IEnumerable]) -and ($Value -isnot [string])) {
        $parts = @()
        foreach ($item in $Value) { $parts += (ConvertTo-CanonicalJson $item) }
        return '[' + ($parts -join ',') + ']'
    }
    return (ConvertTo-Json -InputObject $Value -Compress)
}

# 与 GUI ConvertTo-ObfuscatedSecret 相同的 XOR+Base64 混淆（非强加密），仅用于给临时 LOCALAPPDATA
# 预置测试用 saved CDK（纯测试值 TEST-CDK-E2E，绝非真实 CDK），以验证“启动不自动读取、需点击读取按钮+确认”。
function ConvertTo-TestObfuscatedSecret {
    param([string]$PlainText, [string]$KeyMaterial)
    if ([string]::IsNullOrEmpty($PlainText)) { return '' }
    $key = [Text.Encoding]::UTF8.GetBytes($KeyMaterial)
    $bytes = [Text.Encoding]::UTF8.GetBytes($PlainText)
    $out = New-Object byte[] $bytes.Length
    for ($i = 0; $i -lt $bytes.Length; $i++) { $out[$i] = [byte]($bytes[$i] -bxor $key[$i % $key.Length]) }
    return [Convert]::ToBase64String($out)
}

# ---------------------------------------------------------------------------
# 驱动调用 / 窗口读取
# ---------------------------------------------------------------------------
function Invoke-Driver {
    param([string[]]$DriverArgs, [int]$GuiPid = 0, [switch]$AllowFail)
    $all = @($DriverArgs)
    if ($GuiPid -gt 0) { $all += @('--pid', [string]$GuiPid) }
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = & $script:DriverExe @all 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    $text = (@($raw | ForEach-Object { [string]$_ }) -join "`n").Trim()
    $script:LastDriverExit = $code
    if ((-not $AllowFail) -and ($code -ne 0)) {
        throw ("驱动命令失败 (exit={0})：{1}`n{2}" -f $code, ($all -join ' '), $text)
    }
    return $text
}
function Get-MainDump {
    param([int]$GuiPid)
    $d = Invoke-Driver -DriverArgs @('dump', $script:TitleMain) -GuiPid $GuiPid
    $script:LastDump = $d
    return $d
}
function Get-MainState {
    param([int]$GuiPid)
    $s = Invoke-Driver -DriverArgs @('state', $script:TitleMain) -GuiPid $GuiPid
    $script:LastState = $s
    return $s
}
function Update-StatusLabels {
    param([string]$Dump)
    $map = [ordered]@{}
    $rx = '^\d+\|[^|]+\|((?:库存转移流程|库存转移|版本|自动更新|快捷键|启动游戏任务|旧版制作兼容|滑索隐藏选项|连接前等待|补丁状态|权限)：[^|]*)$'
    foreach ($line in ($Dump -split "`r?`n")) {
        $m = [regex]::Match($line, $rx)
        if (-not $m.Success) { continue }
        $value = $m.Groups[1].Value
        $idx = $value.IndexOf('：')
        if ($idx -lt 0) { continue }
        $key = $value.Substring(0, $idx)
        if (-not $map.Contains($key)) { $map[$key] = $value }
    }
    $script:StatusLabels = $map
}
function Assert-StatusLabels {
    param($Expected, [string]$Phase)
    $labels = $script:StatusLabels
    $bad = @()
    foreach ($k in @($Expected.Keys)) {
        $exp = [string]$Expected[$k]
        $act = if ($labels.Contains($k)) { [string]$labels[$k] } else { '(缺失)' }
        if ($act -ne $exp) { $bad += ("{0} | 期望 [{1}] | 实际 [{2}]" -f $k, $exp, $act) }
    }
    if ($bad.Count -gt 0) {
        throw ("{0} 状态标签与预期不符：`n  {1}" -f $Phase, ($bad -join "`n  "))
    }
    Add-Pass ("{0}：{1} 项状态标签全部符合预期" -f $Phase, @($Expected.Keys).Count)
    foreach ($k in @($Expected.Keys)) { Write-Host ("        {0}" -f $labels[$k]) }
}
function Assert-PermissionLabel {
    param([string]$Phase)
    $labels = $script:StatusLabels
    $ok = $labels.Contains('权限') -and ([string]$labels['权限'] -match '^权限：(管理员|普通)$')
    if (-not $ok) { throw ("{0}：权限标签缺失或格式异常" -f $Phase) }
    Add-Pass ("{0}：权限标签存在（{1}）" -f $Phase, $labels['权限'])
}

function Wait-DialogDump {
    param([string]$Title, [int]$GuiPid, [string]$Needle, [int]$TimeoutMs = 10000)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $last = ''
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $out = Invoke-Driver -DriverArgs @('dump', $Title) -GuiPid $GuiPid -AllowFail
        if (($script:LastDriverExit -eq 0) -and $out.StartsWith("WINDOW|$GuiPid|") -and $out.Contains($Needle)) {
            return $out
        }
        if ($out.Length -gt 0) { $last = $out }
        Start-Sleep -Milliseconds 150
    }
    throw ("等待对话框超时：{0}（pid={1}，需要文本 [{2}]）`n最后输出：`n{3}" -f $Title, $GuiPid, $Needle, $last)
}
function Wait-MainDump {
    param([int]$GuiPid, [string[]]$Needles, [int]$TimeoutMs, [string]$Message)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $d = ''
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $d = Get-MainDump -GuiPid $GuiPid
        $all = $true
        foreach ($n in $Needles) { if (-not $d.Contains($n)) { $all = $false; break } }
        if ($all) { return $d }
        Start-Sleep -Milliseconds 250
    }
    Update-StatusLabels -Dump $d
    $shown = @()
    if ($script:StatusLabels) { $shown = @($script:StatusLabels.Keys | ForEach-Object { $script:StatusLabels[$_] }) }
    throw ("等待主窗体状态超时：{0}`n最后标签：{1}`n最近日志（尾部）：`n{2}" -f $Message, ($shown -join ' | '), (Get-DumpLogText -Dump $d -TailLines 25))
}
function Wait-MainState {
    param([int]$GuiPid, [string[]]$Needles, [int]$TimeoutMs, [string]$Message)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $s = ''
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $s = Get-MainState -GuiPid $GuiPid
        $all = $true
        foreach ($n in $Needles) { if (-not $s.Contains($n)) { $all = $false; break } }
        if ($all) { return $s }
        Start-Sleep -Milliseconds 200
    }
    throw ("等待控件状态超时：{0}`n{1}" -f $Message, $s)
}
function Get-DumpLogText {
    param([string]$Dump, [int]$TailLines = 25)
    $candidates = @($Dump -split "`r?`n" | Where-Object { $_ -match '^\d+\|WindowsForms10\.EDIT\.' -and $_.Length -gt 200 })
    if ($candidates.Count -eq 0) { return '(未找到日志文本框)' }
    $line = $candidates[$candidates.Count - 1]
    $p1 = $line.IndexOf('|')
    $p2 = $line.IndexOf('|', $p1 + 1)
    if ($p2 -lt 0) { return $line }
    $text = $line.Substring($p2 + 1).Replace('\n', "`n")
    $lines = @($text -split "`n" | Where-Object { $_.Trim().Length -gt 0 })
    return (@($lines | Select-Object -Last $TailLines) -join "`n")
}

function Assert-CleanUiState {
    param([string]$StateText, [string]$Phase)
    Assert-True ($StateText.Contains('STATE|Edit|' + $script:Root + '|enabled=True')) ("{0}：路径输入框为临时 fixture 目录" -f $Phase)
    foreach ($pair in @(
        @('库存转移移除强制传送', 'Off'),
        @('快捷键仅 MaaEnd 前台生效', 'Off'),
        @('解除启动游戏置顶限制', 'Off'),
        @('兼容旧版简易制作/批量制作', 'Off'),
        @('解锁滑索「始终启用」隐藏选项', 'Off')
    )) {
        $needle = 'STATE|CheckBox|' + $pair[0] + '|' + $pair[1] + '|'
        Assert-True ($StateText.Contains($needle)) ("{0}：复选框 [{1}] = {2}" -f $Phase, $pair[0], $pair[1])
    }
    Assert-True ($StateText.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) ("{0}：版本下拉框当前值/选中项 = 公测版" -f $Phase)
    Assert-True ($StateText.Contains('STATE|ComboBox|正式版|正式版|enabled=True')) ('{0}：更新频道默认 = 正式版（v0.3.0 已无“自动”频道）' -f $Phase)
    Assert-True ($StateText.Contains('STATE|CheckBox|计费网络时限制缓存写入（实验性，默认关闭）|Off|')) ("{0}：自动缓存限制复选框默认 Off" -f $Phase)
    Assert-True ($StateText.Contains('STATE|CheckBox|记住 CDK（混淆保存）|Off|')) ('{0}：“记住 CDK（混淆保存）”默认 Off' -f $Phase)
    Assert-True ($StateText.Contains('STATE|Edit|12|enabled=True')) ("{0}：连接等待输入框 = 12" -f $Phase)
    Assert-True ($StateText.Contains('STATE|Button|应用补丁||enabled=True') -and $StateText.Contains('STATE|Button|一键还原||enabled=True')) ("{0}：应用/还原按钮均可用（非忙碌态）" -f $Phase)
}
function Assert-AppliedUiState {
    param([string]$StateText, [string]$Phase)
    foreach ($label in @('库存转移移除强制传送', '快捷键仅 MaaEnd 前台生效', '解除启动游戏置顶限制', '解锁滑索「始终启用」隐藏选项')) {
        Assert-True ($StateText.Contains('STATE|CheckBox|' + $label + '|On|')) ("{0}：复选框 [{1}] = On" -f $Phase, $label)
    }
    Assert-True ($StateText.Contains('STATE|CheckBox|兼容旧版简易制作/批量制作|Off|')) ("{0}：未勾选的旧版制作兼容保持 Off" -f $Phase)
    Assert-True ($StateText.Contains('STATE|ComboBox|调试版|调试版|enabled=True')) ("{0}：版本下拉框当前值/选中项 = 调试版" -f $Phase)
    Assert-True ($StateText.Contains('STATE|Edit|10|enabled=True')) ("{0}：连接等待输入框 = 10" -f $Phase)
    Assert-True ($StateText.Contains('STATE|Button|应用补丁||enabled=True') -and $StateText.Contains('STATE|Button|一键还原||enabled=True')) ("{0}：应用/还原按钮均可用（非忙碌态）" -f $Phase)
}

# ---------------------------------------------------------------------------
# 进程与对话框
# ---------------------------------------------------------------------------
function Start-GuiProcess {
    param([string]$ScriptPath)
    $argLine = '-NoProfile -STA -ExecutionPolicy Bypass -File "' + $ScriptPath + '"'
    $proc = Start-Process -FilePath $script:Ps51 -ArgumentList $argLine -WorkingDirectory $script:ProjectRoot -WindowStyle Hidden -PassThru
    [void]$script:GuiProcs.Add($proc)
    Write-Info ("已启动 GUI 进程：pid={0}（Windows PowerShell 5.1 -STA，脚本为临时副本）" -f $proc.Id)
    return $proc
}
function Wait-ProcessExit {
    param([System.Diagnostics.Process]$Proc, [int]$TimeoutMs, [string]$Message)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        try { if ($Proc.HasExited) { return } } catch { return }
        Start-Sleep -Milliseconds 100
    }
    throw ("等待进程退出超时：{0}（pid={1}）" -f $Message, $Proc.Id)
}
function Open-GuiToMain {
    param([int]$TimeoutMs = 25000)
    $proc = Start-GuiProcess -ScriptPath $script:GuiScript
    $script:CurrentPid = $proc.Id
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $noticeDump = ''
    $permDump = ''
    $mainSeen = $false
    $permCount = 0
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if ($proc.HasExited) { throw ("GUI 进程提前退出：pid={0} exit={1}" -f $proc.Id, $proc.ExitCode) }
        $perm = Invoke-Driver -DriverArgs @('dump', '权限提示') -GuiPid $proc.Id -AllowFail
        if (($script:LastDriverExit -eq 0) -and $perm.StartsWith("WINDOW|$($proc.Id)|") -and $perm.Contains('当前不是以 Windows 管理员身份运行')) {
            $permDump = $perm
            $permCount++
            Write-Info '检测到“权限提示”，记录内容并点击确定'
            Invoke-Driver -DriverArgs @('click', '权限提示', '确定') -GuiPid $proc.Id | Out-Null
            Start-Sleep -Milliseconds 350
            continue
        }
        $notice = Invoke-Driver -DriverArgs @('dump', '用户须知') -GuiPid $proc.Id -AllowFail
        if (($script:LastDriverExit -eq 0) -and $notice.StartsWith("WINDOW|$($proc.Id)|") -and $notice.Contains('用户须知：')) {
            $noticeDump = $notice
            Write-Info '检测到“用户须知”，记录内容并点击确定'
            Invoke-Driver -DriverArgs @('click', '用户须知', '确定') -GuiPid $proc.Id | Out-Null
            Start-Sleep -Milliseconds 400
            continue
        }
        $main = Invoke-Driver -DriverArgs @('dump', $script:TitleMain) -GuiPid $proc.Id -AllowFail
        if (($script:LastDriverExit -eq 0) -and $main.StartsWith("WINDOW|$($proc.Id)|") -and $main.Contains('MaaEnd 目录：')) {
            $script:LastDump = $main
            $mainSeen = $true
            break
        }
        Start-Sleep -Milliseconds 180
    }
    if (-not $mainSeen) { throw ("等待 GUI 主窗体出现超时（pid={0}，{1} ms）" -f $proc.Id, $TimeoutMs) }
    return [pscustomobject]@{
        Proc           = $proc
        NoticeDump     = $noticeDump
        PermissionDump = $permDump
        PermissionSeen = ($permCount -gt 0)
        StartupMs      = [int]$sw.ElapsedMilliseconds
    }
}

# 通过真实入口 MaaEndPatcherGUI.exe（WinExe → runtime\launch-gui.vbs → 隐藏 PowerShell GUI）启动精简包，
# 通过“新出现的窗口 PID”发现 GUI 进程，再复用与 Open-GuiToMain 相同的须知/权限提示处理。
# 仅把 launcher 与发现到的 GUI 进程（均为本次启动）加入清理列表；不触碰任何既有进程。
function Open-GuiViaLauncher {
    param([string]$LauncherPath, [int]$TimeoutMs = 60000)
    $beforePids = @()
    foreach ($line in ((Invoke-Driver -DriverArgs @('list')) -split "`r?`n")) {
        if ($line -match '^TOP\|(\d+)\|') { $beforePids += [int]$Matches[1] }
    }
    $launcher = Start-Process -FilePath $LauncherPath -WorkingDirectory (Split-Path -Parent $LauncherPath) -PassThru
    [void]$script:GuiProcs.Add($launcher)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $guiPid = 0
    $discoveryTitle = ''
    $errorPid = 0
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $list = Invoke-Driver -DriverArgs @('list')
        foreach ($line in ($list -split "`r?`n")) {
            if ($line -notmatch '^TOP\|(\d+)\|[^|]+\|[^|]+\|(.*)$') { continue }
            $wpid = [int]$Matches[1]
            $wt = $Matches[2]
            if ($beforePids -contains $wpid) { continue }
            if ($wt -eq '用户须知' -or $wt -eq '权限提示' -or $wt -eq $script:TitleMain) { $guiPid = $wpid; $discoveryTitle = $wt; break }
            if ($wt -eq 'MaaEnd 补丁工具') { $errorPid = $wpid; break }
        }
        if ($guiPid -gt 0 -or $errorPid -gt 0) { break }
        try { if ($launcher.HasExited -and $launcher.ExitCode -ne 0) { break } } catch { }
        Start-Sleep -Milliseconds 150
    }
    if ($guiPid -eq 0) {
        if ($errorPid -gt 0) {
            $errDump = Invoke-Driver -DriverArgs @('dump', 'MaaEnd 补丁工具') -GuiPid $errorPid -AllowFail
            throw ("通过 MaaEndPatcherGUI.exe 启动失败：出现启动器错误框`n{0}" -f $errDump)
        }
        $ls = Invoke-Driver -DriverArgs @('list')
        throw ("通过 MaaEndPatcherGUI.exe 启动精简包 GUI 超时（{0} ms 内未发现新的用户须知/权限提示/主窗体；launcherExited={1}）`n当前窗口：`n{2}" -f $TimeoutMs, $launcher.HasExited, $ls)
    }
    $guiProc = Get-Process -Id $guiPid -ErrorAction Stop
    [void]$script:GuiProcs.Add($guiProc)
    [void]$script:TrackedPids.Add($guiPid)
    $script:CurrentPid = $guiPid
    Write-Info ("已通过 MaaEndPatcherGUI.exe 启动精简包 GUI：launcher pid={0}，发现 GUI 进程 pid={1}（首个窗口：{2}）" -f $launcher.Id, $guiPid, $discoveryTitle)

    $noticeDump = ''
    $permDump = ''
    $mainSeen = $false
    $permCount = 0
    $dialogDeadline = $TimeoutMs + 20000
    while ($sw.ElapsedMilliseconds -lt $dialogDeadline) {
        if ($guiProc.HasExited) { throw ("精简包 GUI 进程提前退出：pid={0} exit={1}" -f $guiPid, $guiProc.ExitCode) }
        $perm = Invoke-Driver -DriverArgs @('dump', '权限提示') -GuiPid $guiPid -AllowFail
        if (($script:LastDriverExit -eq 0) -and $perm.StartsWith("WINDOW|$guiPid|") -and $perm.Contains('当前不是以 Windows 管理员身份运行')) {
            $permDump = $perm
            $permCount++
            Write-Info '检测到“权限提示”，记录内容并点击确定'
            Invoke-Driver -DriverArgs @('click', '权限提示', '确定') -GuiPid $guiPid | Out-Null
            Start-Sleep -Milliseconds 350
            continue
        }
        $notice = Invoke-Driver -DriverArgs @('dump', '用户须知') -GuiPid $guiPid -AllowFail
        if (($script:LastDriverExit -eq 0) -and $notice.StartsWith("WINDOW|$guiPid|") -and $notice.Contains('用户须知：')) {
            $noticeDump = $notice
            Write-Info '检测到“用户须知”，记录内容并点击确定'
            Invoke-Driver -DriverArgs @('click', '用户须知', '确定') -GuiPid $guiPid | Out-Null
            Start-Sleep -Milliseconds 400
            continue
        }
        $main = Invoke-Driver -DriverArgs @('dump', $script:TitleMain) -GuiPid $guiPid -AllowFail
        if (($script:LastDriverExit -eq 0) -and $main.StartsWith("WINDOW|$guiPid|") -and $main.Contains('MaaEnd 目录：')) {
            $script:LastDump = $main
            $mainSeen = $true
            break
        }
        Start-Sleep -Milliseconds 180
    }
    if (-not $mainSeen) { throw ("等待精简包 GUI 主窗体出现超时（pid={0}）" -f $guiPid) }
    return [pscustomobject]@{
        Proc           = $guiProc
        NoticeDump     = $noticeDump
        PermissionDump = $permDump
        PermissionSeen = ($permCount -gt 0)
        StartupMs      = [int]$sw.ElapsedMilliseconds
        LauncherPid    = [int]$launcher.Id
        GuiPid         = $guiPid
    }
}
function Close-GuiMain {
    param([System.Diagnostics.Process]$Proc)
    $out = Invoke-Driver -DriverArgs @('close', $script:TitleMain) -GuiPid $Proc.Id
    Write-Info ("close: {0}" -f $out)
    Wait-ProcessExit -Proc $Proc -TimeoutMs 10000 -Message '关闭主窗体后 GUI 进程退出'
    Assert-True ($Proc.HasExited) ("关闭主窗体后 GUI 进程退出（pid={0}）" -f $Proc.Id)
}

# ---------------------------------------------------------------------------
# fixture / 快照 / 断言
# ---------------------------------------------------------------------------
function Build-Fixture {
    param([string]$Root, [string]$LocalDir, [string]$AssetBase = '')
    # AssetBase 默认等于 Root（release 根布局）；assets 布局场景传入 <root>\assets。
    if ([string]::IsNullOrWhiteSpace($AssetBase)) { $AssetBase = $Root }
    $Base = $AssetBase
    foreach ($d in @('config', 'tasks\setting', 'tasks\pretasks', 'resource\pipeline', 'resource_adb\pipeline', 'agent')) {
        New-Item -ItemType Directory -Path (Join-Path $Base $d) -Force | Out-Null
    }
    New-Item -ItemType Directory -Path (Join-Path $LocalDir 'MaaEndPatcher') -Force | Out-Null

    Write-JsonFile -Path (Join-Path $Base 'interface.json') -Value ([ordered]@{
        interface_version = 2
        name              = 'MaaEnd'
        version           = 'v3.6.0-beta.3'
        controller        = @(
            [ordered]@{ name = 'Win32-Front'; type = 'Win32'; win32 = [ordered]@{ class_regex = 'UnityWndClass'; window_regex = 'Endfield' } },
            [ordered]@{ name = 'CloudWeb'; type = 'Win32'; win32 = [ordered]@{ class_regex = '^MaaEnd\.CloudShell$'; window_regex = '^MaaEnd CloudShell' } }
        )
        task              = @()
        import            = $script:OriginalImports
    })
    Write-JsonFile -Path (Join-Path $Base 'tasks\pretasks\LaunchGamePC.json') -Value ([ordered]@{
        pretask = [ordered]@{
            controller = @('Win32-Front')
            exec       = 'agent/go-service'
            args       = @('--pretask', 'LaunchGamePC')
            name       = 'LaunchGamePC'
            label      = '$pretask.LaunchGamePC.label'
            option     = @('LaunchGamePCRegion')
        }
        option  = [ordered]@{
            LaunchGamePCRegion = [ordered]@{
                type         = 'select'
                label        = '区服'
                cases        = @(
                    [ordered]@{ name = 'CN'; label = '国服' },
                    [ordered]@{ name = 'Global'; label = '国际服' },
                    [ordered]@{ name = 'Steam'; label = 'Steam' }
                )
                default_case = 'CN'
            }
        }
    })
    Write-JsonFile -Path (Join-Path $Base 'tasks\pretasks\LaunchCloudWeb.json') -Value ([ordered]@{
        pretask = [ordered]@{
            controller = @('CloudWeb')
            exec       = 'agent/go-service'
            args       = @('--pretask', 'LaunchCloudWeb')
            name       = 'LaunchCloudWeb'
            label      = '$pretask.LaunchCloudWeb.label'
            option     = @()
        }
    })
    Write-JsonFile -Path (Join-Path $Base 'tasks\CloseGamePC.json') -Value ([ordered]@{
        task = @([ordered]@{ name = 'CloseGamePC'; entry = 'CloseGamePC'; controller = @('Win32-Front') })
    })
    Write-JsonFile -Path (Join-Path $Base 'tasks\Crafting.json') -Value ([ordered]@{
        task   = @([ordered]@{
            name       = 'Crafting'
            label      = '$task.Crafting.label'
            entry      = 'CraftingStart'
            controller = @('Win32-Front', 'CloudWeb')
            group      = @('backpack')
            option     = @('CraftingCategory', 'CraftingRounds')
        })
        option = [ordered]@{
            CraftingCategory = [ordered]@{
                type         = 'select'
                label        = '制作类别'
                cases        = @(
                    [ordered]@{ name = 'Emergency'; label = '应急食药' },
                    [ordered]@{ name = 'Device'; label = '随身装置' }
                )
                default_case = 'Emergency'
            }
            CraftingRounds   = [ordered]@{
                type   = 'input'
                label  = '制作轮数'
                inputs = @([ordered]@{ name = 'Rounds'; default = '1' })
            }
        }
    })
    Write-JsonFile -Path (Join-Path $Base 'tasks\ItemTransfer.json') -Value ([ordered]@{
        task   = @([ordered]@{ name = 'ItemTransfer'; entry = 'ItemTransfer'; option = @('WhatToTransfer') })
        option = [ordered]@{
            WhatToTransfer = [ordered]@{ type = 'select'; cases = @([ordered]@{ name = 'All' }) }
        }
    })
    Write-JsonFile -Path (Join-Path $Base 'resource\pipeline\nodes.json') -Value ([ordered]@{
        InCrafting                              = [ordered]@{ recognition = [ordered]@{ type = 'OCR'; param = [ordered]@{ expected = @('简易制作') } } }
        SceneEnterMenuBackpackWithDepot         = [ordered]@{}
        SceneAnyEnterWorld                      = [ordered]@{}
        SceneNoticeRewardsConfirmWithAnchor     = [ordered]@{ next = @('SceneNoticeRewardsConfirmWithAnchorClick') }
        SceneNoticeRewardsConfirmWithAnchorClick = [ordered]@{ next = @('[Anchor]SceneNoticeRewardsConfirmNextAnchor') }
        ItemTransfer                            = [ordered]@{ next = @('ItemTransferStart', 'ItemTransferAfterStart') }
        ItemTransferStart                       = [ordered]@{}
        ItemTransferAfterStart                  = [ordered]@{}
        ItemTransferInBackpack                  = [ordered]@{}
    })
    Write-JsonFile -Path (Join-Path $Base 'resource_adb\pipeline\nodes.json') -Value ([ordered]@{})
    Write-JsonFile -Path (Join-Path $Base 'config\mxu-MaaEnd.json') -Value ([ordered]@{
        settings  = [ordered]@{
            preActionConnectDelaySec = 12
            hotkeys                 = [ordered]@{ globalEnabled = $true; screenshot = 'F8' }
            theme                   = 'dark'
        }
        instances = @([ordered]@{ name = 'Test'; controllerName = 'CloudWeb' })
    })
    Write-TextFile -Path (Join-Path $Base 'agent\go-service.exe') -Text ''
    # 模拟官方带注释/隐藏 Always 的 JSONC 文件；恢复后应为严格 JSON（注释不保证保留）。
    $zipline = @'
{
  // 官方原始文件带有隐藏选项的注释
  "option": {
    "ZiplineRouting": {
      "type": "select",
      "cases": [
        { "name": "Auto", "label": "$option.ZiplineRouting.cases.Auto.label", "pipeline_override": { "X": { "attach": { "zipline": "auto" } } } },
        // 隐藏“始终启用”。
        // { "name": "Always", "label": "$option.ZiplineRouting.cases.Always.label" },
        { "name": "Never", "label": "$option.ZiplineRouting.cases.Never.label", "pipeline_override": { "X": { "attach": { "zipline": "never" } } } }
      ],
      "default_case": "Auto"
    }
  },
  "global_option": ["ZiplineRouting"],
  "extraField": { "keep": true },
}
'@
    Write-TextFile -Path (Join-Path $Base 'tasks\setting\Zipline.json') -Text $zipline
    Write-JsonFile -Path (Join-Path $LocalDir 'MaaEndPatcher\settings.json') -Value ([ordered]@{ lastRoot = $Root })
}

function Assert-FixtureRestored {
    param([string]$Phase)
    $root = $script:Root
    $nonCache = @(Get-FixtureFiles -Root $root -ExcludeCache)
    Assert-SequenceEqual -Actual $nonCache -Expected $script:OriginalFiles -Message ("{0}：非缓存文件清单与初始完全一致（{1} 个）" -f $Phase, $script:OriginalFiles.Count)
    $mismatch = @()
    foreach ($rel in $script:CanonicalJsonFiles) {
        try {
            $current = Read-JsonFile (Join-Path $root $rel)
            $canon = ConvertTo-CanonicalJson $current
            if ($canon -ne $script:OriginalCanonical[$rel]) { $mismatch += $rel }
        } catch {
            $mismatch += ($rel + '（解析失败：' + $_.Exception.Message + '）')
        }
    }
    if ($mismatch.Count -gt 0) {
        throw ("{0}：以下 JSON 与初始快照语义不一致：{1}" -f $Phase, ($mismatch -join '; '))
    }
    Add-Pass ("{0}：{1} 个严格 JSON 文件内容与初始快照语义一致" -f $Phase, @($script:CanonicalJsonFiles).Count)

    $zip = Read-JsonFile (Join-Path $root 'tasks\setting\Zipline.json')
    $names = @($zip.option.ZiplineRouting.cases | ForEach-Object { [string]$_.name })
    Assert-SequenceEqual -Actual $names -Expected @('Auto', 'Never') -Message ("{0}：Zipline 选项恢复为 Auto/Never（Always 已移除）" -f $Phase)
    Assert-True (($zip.option.ZiplineRouting.default_case -eq 'Auto') -and ($zip.extraField.keep -eq $true) -and (@($zip.global_option) -contains 'ZiplineRouting')) ("{0}：Zipline 默认值/额外字段/全局选项保留" -f $Phase)

    $intf = Read-JsonFile (Join-Path $root 'interface.json')
    Assert-Equal ([string]$intf.version) 'v3.6.0-beta.3' ("{0}：interface.version 恢复 v3.6.0-beta.3" -f $Phase)
    Assert-SequenceEqual -Actual @($intf.import) -Expected $script:OriginalImports -Message ("{0}：interface.import 干净（无本工具生成的导入）" -f $Phase)

    $cfg = Read-JsonFile (Join-Path $root 'config\mxu-MaaEnd.json')
    Assert-Equal ([int]$cfg.settings.preActionConnectDelaySec) 12 ("{0}：config 连接等待恢复 12 秒" -f $Phase)
    Assert-True ($cfg.settings.hotkeys.globalEnabled -eq $true) ("{0}：config hotkeys.globalEnabled 恢复 true" -f $Phase)
    Assert-True (($cfg.settings.theme -eq 'dark') -and ($cfg.settings.hotkeys.screenshot -eq 'F8') -and (@($cfg.instances).Count -eq 1) -and ($cfg.instances[0].controllerName -eq 'CloudWeb')) ("{0}：config 无关配置（theme/screenshot/instances CloudWeb）保留" -f $Phase)

    $item = Read-JsonFile (Join-Path $root 'tasks\ItemTransfer.json')
    Assert-True ((@($item.task[0].option) -notcontains 'AutoTeleport') -and ($null -eq $item.option.AutoTeleport)) ("{0}：ItemTransfer 移除 AutoTeleport 选项" -f $Phase)
    $nodes = Read-JsonFile (Join-Path $root 'resource\pipeline\nodes.json')
    Assert-SequenceEqual -Actual @($nodes.ItemTransfer.next) -Expected @('ItemTransferStart', 'ItemTransferAfterStart') -Message ("{0}：nodes.ItemTransfer.next 恢复原顺序" -f $Phase)
    $patcherNodes = @($nodes.PSObject.Properties | Where-Object { $_.Name -like 'MaaEndPatcher*' } | ForEach-Object { $_.Name })
    Assert-True ($patcherNodes.Count -eq 0) ("{0}：nodes 无本工具生成的 MaaEndPatcher* 节点" -f $Phase)
}

function Assert-GeneratedAbsent {
    param([string]$Phase)
    foreach ($rel in @('tasks\MaaEndPatcherLaunchTasks.json', 'resource\MaaEndPatcherLaunchTask.ps1', 'resource\MaaEndPatcherLaunchTask.vbs', 'cache\maaend-patcher-version.json')) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $script:Root $rel))) ("{0}：生成物/版本记录已清理：{1}" -f $Phase, $rel)
    }
    $cacheDir = Join-Path $script:Root 'cache'
    $backupDir = Join-Path $cacheDir 'maaend-patcher-backup'
    Assert-True (Test-Path -LiteralPath $backupDir -PathType Container) ("{0}：文档约定保留的备份目录存在" -f $Phase)
    $cacheFiles = @(Get-ChildItem -LiteralPath $cacheDir -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($cacheDir.Length).TrimStart('\') })
    $nonBackup = @($cacheFiles | Where-Object { $_ -notmatch '^maaend-patcher-backup\\' })
    Assert-True ($nonBackup.Count -eq 0) ("{0}：cache 下除备份目录外无残留（版本记录元数据已删）" -f $Phase)
    $backupFiles = @($cacheFiles | Where-Object { $_ -match '^maaend-patcher-backup\\' })
    Assert-True ($backupFiles.Count -gt 0) ("{0}：备份目录保留 {1} 个备份文件" -f $Phase, $backupFiles.Count)
}

function Assert-AppliedFiles {
    $root = $script:Root
    $intf = Read-JsonFile (Join-Path $root 'interface.json')
    Assert-Equal ([string]$intf.version) 'v3.6.0-custom.3' '应用后 interface.version = v3.6.0-custom.3（beta.3 的调试版）'
    $imports = @($intf.import | ForEach-Object { [string]$_ })
    Assert-True ($imports -contains 'tasks/MaaEndPatcherLaunchTasks.json') '应用后 interface.import 含生成的任务文件'
    foreach ($imp in $script:OriginalImports) { Assert-True ($imports -contains $imp) ("  └ 保留原始导入：{0}" -f $imp) }
    Assert-Equal $imports.Count ($script:OriginalImports.Count + 1) '应用后 interface.import 仅新增 1 项（生成任务）'

    $cfg = Read-JsonFile (Join-Path $root 'config\mxu-MaaEnd.json')
    Assert-Equal ([int]$cfg.settings.preActionConnectDelaySec) 10 '应用后 config.preActionConnectDelaySec = 10'
    Assert-True ($cfg.settings.hotkeys.globalEnabled -eq $false) '应用后 config.hotkeys.globalEnabled = false'
    Assert-Equal ([string]$cfg.settings.theme) 'dark' '应用后 config.theme 保留 dark'
    Assert-Equal ([string]$cfg.settings.hotkeys.screenshot) 'F8' '应用后 config.hotkeys.screenshot 保留 F8'
    Assert-True ((@($cfg.instances).Count -eq 1) -and ($cfg.instances[0].controllerName -eq 'CloudWeb') -and ($cfg.instances[0].name -eq 'Test')) '应用后 config.instances 保留 CloudWeb/Test'

    $zip = Read-JsonFile (Join-Path $root 'tasks\setting\Zipline.json')
    $names = @($zip.option.ZiplineRouting.cases | ForEach-Object { [string]$_.name })
    Assert-SequenceEqual -Actual $names -Expected @('Auto', 'Always', 'Never') -Message '应用后 Zipline 选项 = Auto, Always, Never'
    $always = @($zip.option.ZiplineRouting.cases | Where-Object { $_.name -eq 'Always' })[0]
    Assert-True ($always.pipeline_override.MapNavigatorZiplinePreference.attach.zipline -eq 'always') '应用后 Always 选项带 MapNavigatorZiplinePreference attach=always'
    Assert-True (($zip.extraField.keep -eq $true) -and ($zip.option.ZiplineRouting.default_case -eq 'Auto') -and (@($zip.global_option) -contains 'ZiplineRouting')) '应用后 Zipline 默认值/额外字段/全局选项保留'

    $item = Read-JsonFile (Join-Path $root 'tasks\ItemTransfer.json')
    Assert-True (@($item.task[0].option) -contains 'AutoTeleport') '应用后 ItemTransfer.task[0].option 含 AutoTeleport'
    Assert-True (($null -ne $item.option.AutoTeleport) -and ($item.option.AutoTeleport.type -eq 'switch') -and ($item.option.AutoTeleport.default_case -eq 'No')) '应用后 ItemTransfer 新增 AutoTeleport switch（默认 No）'
    Assert-True (@($item.task[0].option) -contains 'WhatToTransfer') '应用后 ItemTransfer 保留原 WhatToTransfer 选项'

    $nodes = Read-JsonFile (Join-Path $root 'resource\pipeline\nodes.json')
    Assert-True (@($nodes.ItemTransfer.next) -contains 'ItemTransferInBackpack') '应用后 nodes.ItemTransfer.next 插入 ItemTransferInBackpack'
    $launchKeys = @($nodes.PSObject.Properties | Where-Object { $_.Name -like 'MaaEndPatcher*' } | ForEach-Object { $_.Name })
    Assert-Equal $launchKeys.Count 4 '应用后 nodes 合并 4 个任务链启动 Pipeline 节点'
    foreach ($k in @('MaaEndPatcherLaunchGamePCStart', 'MaaEndPatcherLaunchGamePCBind', 'MaaEndPatcherLaunchCloudWebStart', 'MaaEndPatcherLaunchCloudWebBind')) {
        Assert-True ($launchKeys -contains $k) ("  └ nodes 含 {0}" -f $k)
    }

    $taskFile = Join-Path $root 'tasks\MaaEndPatcherLaunchTasks.json'
    Assert-True (Test-Path -LiteralPath $taskFile -PathType Leaf) '应用后生成 tasks/MaaEndPatcherLaunchTasks.json'
    $launch = Read-JsonFile $taskFile
    Assert-SequenceEqual -Actual @($launch.task | ForEach-Object { [string]$_.name }) -Expected @('PatcherLaunchGamePC', 'PatcherLaunchCloudWeb') -Message '生成任务含 PatcherLaunchGamePC / PatcherLaunchCloudWeb'
    Assert-True ((@($launch.task[0].controller) -contains 'Win32-Front') -and (@($launch.task[1].controller) -contains 'CloudWeb')) '生成任务的控制器分别为 Win32-Front / CloudWeb'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'resource\MaaEndPatcherLaunchTask.ps1') -PathType Leaf) '应用后生成 resource/MaaEndPatcherLaunchTask.ps1'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'resource\MaaEndPatcherLaunchTask.vbs') -PathType Leaf) '应用后生成 resource/MaaEndPatcherLaunchTask.vbs'
    Assert-True (((Get-Item -LiteralPath (Join-Path $root 'resource\MaaEndPatcherLaunchTask.ps1')).Length -gt 0) -and ((Get-Item -LiteralPath (Join-Path $root 'resource\MaaEndPatcherLaunchTask.vbs')).Length -gt 0)) '生成的启动辅助脚本非空'

    $metaPath = Join-Path $root 'cache\maaend-patcher-version.json'
    Assert-True (Test-Path -LiteralPath $metaPath -PathType Leaf) '应用后写入 cache/maaend-patcher-version.json 版本记录'
    $meta = Read-JsonFile $metaPath
    Assert-Equal ([string]$meta.sourceVersion) 'v3.6.0-beta.3' '版本记录 sourceVersion = v3.6.0-beta.3'
    Assert-Equal ([string]$meta.currentVersion) 'v3.6.0-custom.3' '版本记录 currentVersion = v3.6.0-custom.3'
    Assert-True (($meta.status -eq 'debug') -and ([int]$meta.preNum -eq 3) -and ([string]$meta.baseVersion -eq '3.6.0')) '版本记录 status=debug / preNum=3 / baseVersion=3.6.0'

    $backupDir = Join-Path $root 'cache\maaend-patcher-backup'
    $backupFiles = @(Get-ChildItem -LiteralPath $backupDir -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    Assert-True ($backupFiles.Count -gt 0) ("应用后备份目录存在（{0} 个备份文件）" -f $backupFiles.Count)
    foreach ($suffix in @('-interface.json', '-Zipline.json', '-mxu-MaaEnd.json', '-ItemTransfer.json', '-nodes.json')) {
        Assert-True (@($backupFiles | Where-Object { $_.EndsWith($suffix) }).Count -gt 0) ("  └ 备份包含被修改的 {0}" -f $suffix.TrimStart('-'))
    }

    foreach ($rel in @('resource_adb\pipeline\nodes.json', 'tasks\CloseGamePC.json', 'tasks\Crafting.json', 'tasks\pretasks\LaunchGamePC.json', 'tasks\pretasks\LaunchCloudWeb.json')) {
        $canon = ConvertTo-CanonicalJson (Read-JsonFile (Join-Path $root $rel))
        Assert-True ($canon -eq $script:OriginalCanonical[$rel]) ("应用后无关文件未改动：{0}" -f $rel)
    }
}

# ---------------------------------------------------------------------------
# 构建驱动 / 工具目录
# ---------------------------------------------------------------------------
function Build-Driver {
    param([string]$TempDir, [string]$SourcePath)
    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) { throw ("找不到驱动源码：{0}" -f $SourcePath) }
    $cscCandidates = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    )
    $csc = @($cscCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })[0]
    if (-not $csc) { throw '找不到 .NET Framework 4.x csc.exe，无法编译 GUI 测试驱动' }
    $wpf = Join-Path (Split-Path -Parent $csc) 'WPF'
    $uiaClient = Join-Path $wpf 'UIAutomationClient.dll'
    $uiaTypes = Join-Path $wpf 'UIAutomationTypes.dll'
    $winBase = Join-Path $wpf 'WindowsBase.dll'
    foreach ($ref in @($uiaClient, $uiaTypes, $winBase)) {
        if (-not (Test-Path -LiteralPath $ref -PathType Leaf)) { throw ("找不到 UIAutomation 依赖：{0}" -f $ref) }
    }
    # 无论仓库里的源码 BOM 是否完好，都显式以 UTF-8 读取并带 BOM 写入临时副本再编译，保证中文常量正确。
    $copy = Join-Path $TempDir 'gui-e2e-driver.cs'
    $srcText = [IO.File]::ReadAllText($SourcePath, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($copy, $srcText, (New-Object System.Text.UTF8Encoding($true)))
    $exe = Join-Path $TempDir 'gui-e2e-driver.exe'
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $compileOut = & $csc /nologo /target:exe /optimize+ "/out:$exe" "/r:$uiaClient" "/r:$uiaTypes" "/r:$winBase" $copy 2>&1 | Out-String
        $compileCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    if (($compileCode -ne 0) -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
        throw ("编译 GUI 测试驱动失败（csc exit={0}）：`n{1}" -f $compileCode, $compileOut)
    }
    Write-Info ("已用系统 csc 编译 UIA 驱动：{0}（csc={1}）" -f $exe, $csc)
    return $exe
}

function Initialize-ToolHome {
    param([string]$ProjectRoot, [string]$TempBase)
    $node = Join-Path $ProjectRoot 'runtime\node.exe'
    $probeScript = "try{require('fs').writeFileSync(process.argv[1],'ok');process.exit(0)}catch(e){process.exit(7)}"
    if (-not $script:ForceProjectToolHome) {
        $probe = Join-Path $TempBase 'node-write-probe.txt'
        $old = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $node -e $probeScript $probe 2>$null | Out-Null
            $code = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $old
        }
        $writable = ($code -eq 0) -and (Test-Path -LiteralPath $probe -PathType Leaf)
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        if ($writable) {
            Write-Info '内置 runtime\node.exe 可直接写入系统 TEMP：MAAEND_PATCHER_TOOL_HOME 指向项目根。'
            return @{ Path = $ProjectRoot; Mode = 'project' }
        }
        Write-Note '内置 runtime\node.exe 无法写入系统 TEMP（本工作区中它继承了 Low 完整性标签，EPERM）。'
        Write-Note '为继续使用 TEMP 隔离的 fixture/LOCALAPPDATA，测试将同字节复制项目工具文件到临时工具目录，并令 MAAEND_PATCHER_TOOL_HOME 指向该临时副本。'
    }
    $tool = Join-Path $TempBase 'tool'
    New-Item -ItemType Directory -Path (Join-Path $tool 'runtime') -Force | Out-Null
    foreach ($rel in @('maaend-patcher.js', 'maaend-check-update.js')) {
        $src = Join-Path $ProjectRoot $rel
        if (Test-Path -LiteralPath $src -PathType Leaf) { [IO.File]::Copy($src, (Join-Path $tool $rel), $true) }
    }
    foreach ($rel in @('runtime\node.exe', 'runtime\MaaEndCacheBlock.ps1')) {
        $src = Join-Path $ProjectRoot $rel
        if (Test-Path -LiteralPath $src -PathType Leaf) { [IO.File]::Copy($src, (Join-Path $tool $rel), $true) }
    }
    # 94MB 的 node.exe 在部分机器上 Get-FileHash 很慢（AV 扫描）；用大小+修改时间校验副本同一性，
    # 随后的写入探针再实际验证复制的 node 能运行且能写 TEMP。
    $nodeSrcItem = Get-Item -LiteralPath $node
    $nodeDstItem = Get-Item -LiteralPath (Join-Path $tool 'runtime\node.exe')
    if (($nodeSrcItem.Length -ne $nodeDstItem.Length) -or ($nodeSrcItem.LastWriteTimeUtc.Ticks -ne $nodeDstItem.LastWriteTimeUtc.Ticks)) {
        throw '临时工具副本 node.exe 与项目 runtime\node.exe 大小/修改时间不一致'
    }
    $patcherSrc = Join-Path $ProjectRoot 'maaend-patcher.js'
    $patcherDst = Join-Path $tool 'maaend-patcher.js'
    if ((Test-Path -LiteralPath $patcherSrc -PathType Leaf) -and ((Get-FileHash -LiteralPath $patcherSrc -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $patcherDst -Algorithm SHA256).Hash)) {
        throw '临时工具副本 maaend-patcher.js 与项目文件哈希不一致'
    }
    $probe2 = Join-Path $TempBase 'mirror-node-write-probe.txt'
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & (Join-Path $tool 'runtime\node.exe') -e $probeScript $probe2 2>$null | Out-Null
        $code2 = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    $writable2 = ($code2 -eq 0) -and (Test-Path -LiteralPath $probe2 -PathType Leaf)
    Remove-Item -LiteralPath $probe2 -Force -ErrorAction SilentlyContinue
    if (-not $writable2) { throw '临时工具副本中的 node.exe 仍无法写入 TEMP（完整性标签/权限/安全软件拦截），无法继续 GUI E2E' }
    Write-Info ("临时工具目录（同字节副本，node.exe 大小/修改时间一致）：{0}" -f $tool)
    return @{ Path = $tool; Mode = 'temp-mirror' }
}

# ---------------------------------------------------------------------------
# 扩展场景辅助：assets/config 布局、仅 launch-order 部分功能摘要
# ---------------------------------------------------------------------------
function Get-CanonicalSnapshot {
    param([string]$Root, [string[]]$RelativePaths)
    $snap = @{}
    foreach ($rel in $RelativePaths) {
        $snap[$rel] = ConvertTo-CanonicalJson (Read-JsonFile (Join-Path $Root $rel))
    }
    return $snap
}

function Assert-JsonSnapshot {
    param([string]$Root, [hashtable]$Snapshot, [string]$Phase, [string]$What)
    $bad = @()
    foreach ($rel in @($Snapshot.Keys)) {
        try {
            $current = ConvertTo-CanonicalJson (Read-JsonFile (Join-Path $Root $rel))
            if ($current -ne $Snapshot[$rel]) { $bad += $rel }
        } catch {
            $bad += ($rel + '（解析失败）')
        }
    }
    if ($bad.Count -gt 0) { throw ("{0}：{1} 与初始快照不一致：{2}" -f $Phase, $What, ($bad -join '; ')) }
    Add-Pass ("{0}：{1}（{2} 个 JSON）与初始快照语义一致" -f $Phase, $What, @($Snapshot.Keys).Count)
}

function Assert-RawFileHash {
    param([string]$Path, [string]$ExpectedHash, [string]$Message)
    Assert-Equal ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash) $ExpectedHash $Message
}

function Assert-GeneratedAndBackupState {
    param(
        [string]$Root,
        [string]$Phase,
        [string[]]$GeneratedPaths = @('tasks\MaaEndPatcherLaunchTasks.json', 'resource\MaaEndPatcherLaunchTask.ps1', 'resource\MaaEndPatcherLaunchTask.vbs', 'cache\maaend-patcher-version.json'),
        [string[]]$ExpectedBackupSuffixes = @()
    )
    foreach ($rel in $GeneratedPaths) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $Root $rel))) ("{0}：生成物/版本记录已清理：{1}" -f $Phase, $rel)
    }
    $cacheDir = Join-Path $Root 'cache'
    $backupDir = Join-Path $cacheDir 'maaend-patcher-backup'
    Assert-True (Test-Path -LiteralPath $backupDir -PathType Container) ("{0}：备份目录保留" -f $Phase)
    $cacheFiles = @(Get-ChildItem -LiteralPath $cacheDir -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($cacheDir.Length).TrimStart('\') })
    $nonBackup = @($cacheFiles | Where-Object { $_ -notmatch '^maaend-patcher-backup\\' })
    Assert-True ($nonBackup.Count -eq 0) ("{0}：cache 下除备份目录外无残留（无版本记录元数据）" -f $Phase)
    $backupFiles = @($cacheFiles | Where-Object { $_ -match '^maaend-patcher-backup\\' } | ForEach-Object { Split-Path -Leaf $_ })
    Assert-True ($backupFiles.Count -gt 0) ("{0}：备份目录保留 {1} 个备份文件" -f $Phase, $backupFiles.Count)
    if (@($ExpectedBackupSuffixes).Count -gt 0) {
        $unexpected = @()
        foreach ($name in $backupFiles) {
            $ok = $false
            foreach ($suffix in $ExpectedBackupSuffixes) { if ($name.EndsWith($suffix)) { $ok = $true; break } }
            if (-not $ok) { $unexpected += $name }
        }
        if ($unexpected.Count -gt 0) { throw ("{0}：备份目录出现非预期备份：{1}" -f $Phase, ($unexpected -join ', ')) }
        foreach ($suffix in $ExpectedBackupSuffixes) {
            Assert-True (@($backupFiles | Where-Object { $_.EndsWith($suffix) }).Count -gt 0) ("  └ 备份包含被修改的 {0}" -f $suffix.TrimStart('-'))
        }
    }
}

function Invoke-RestoreDialogFlow {
    param([int]$GuiPid, [int]$TimeoutMs = 20000)
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '一键还原') -GuiPid $GuiPid
    Assert-Contains $r 'CLICKED|一键还原' '点击“一键还原”按钮'
    $confirmDump = Wait-DialogDump -Title '一键还原备份' -GuiPid $GuiPid -Needle '将一键还原本工具添加的全部补丁' -TimeoutMs 10000
    Assert-Contains $confirmDump '将一键还原本工具添加的全部补丁' '一键还原确认框说明还原范围'
    Assert-Contains $confirmDump '不会用旧备份强行覆盖新版结构' '一键还原确认框说明更新保护'
    Assert-True ($confirmDump.Contains('是(&Y)') -and $confirmDump.Contains('否(&N)')) '一键还原确认框提供 是(&Y) / 否(&N)'
    $r = Invoke-Driver -DriverArgs @('click', '一键还原备份', '是(&Y)') -GuiPid $GuiPid
    Assert-Contains $r 'CLICKED|是(&Y)' '点击确认框“是(&Y)”'
    $successDump = Wait-DialogDump -Title '一键还原' -GuiPid $GuiPid -Needle '一键还原完成。' -TimeoutMs $TimeoutMs
    Assert-Contains $successDump '一键还原完成。' '显示“一键还原完成”成功提示'
    Assert-Contains $successDump '备份仍保留在 cache\maaend-patcher-backup' '成功提示说明备份保留'
    $r = Invoke-Driver -DriverArgs @('click', '一键还原', '确定') -GuiPid $GuiPid
    Assert-Contains $r 'CLICKED|确定' '点击成功提示“确定”'
}

# 扩展场景 A：assets/interface.json + assets/config/mxu-MaaEnd.json 布局（覆盖 F-02 修复）
# 叠加 N-01 混合配置：root/config/mxu.json（decoy：delay=7/theme=decoy）与 assets/config/mxu-MaaEnd.json
# （真配置：delay=12/theme=dark）同时存在；按文件名跨目录优先级应选 assets 的 mxu-MaaEnd.json。
# 初始应识别 MxuConfigPresent（连接等待 12 秒而非 decoy 的 7 秒、输入框 enabled、快捷键：全局非未知、摘要尚未应用）。
# 真实 UIA 改等待 12→10 并勾选快捷键；应用后 assets/config 写入 10/false，root decoy 字节/语义保持 7 不变，
# 日志无“补丁同步校验失败”；摘要按新规则为“已应用（部分功能）”（LocalHotkey 已应用，teleport/nodes 未就绪）。
function Invoke-AssetsConfigScenario {
    Write-Step '扩展场景 A：assets/config 布局 + N-01 混合配置（root/config/mxu.json decoy=7 vs assets/config/mxu-MaaEnd.json=12）'
    $base = Join-Path $script:TempBase 'assets'
    $root = Join-Path $base 'fixture\MaaEnd'
    $local = Join-Path $base 'local'
    $script:Root = $root
    $script:LocalAppData = $local
    New-Item -ItemType Directory -Path (Join-Path $base 'fixture'), $local -Force | Out-Null
    $assetBase = Join-Path $root 'assets'
    Build-Fixture -Root $root -LocalDir $local -AssetBase $assetBase
    # N-01 混合配置 decoy：root/config/mxu.json（旧式通用名，delay=7、theme=decoy）与
    # assets/config/mxu-MaaEnd.json（真配置，delay=12、theme=dark）同时存在。
    # 正确优先级（按名称跨目录，与 core getHotkeyConfigFile 一致）应选 assets 的 mxu-MaaEnd.json。
    Write-JsonFile -Path (Join-Path $root 'config\mxu.json') -Value ([ordered]@{
        settings  = [ordered]@{
            preActionConnectDelaySec = 7
            hotkeys                 = [ordered]@{ globalEnabled = $true; screenshot = 'F7' }
            theme                   = 'decoy'
        }
        instances = @([ordered]@{ name = 'Decoy'; controllerName = 'Win32-Front' })
    })
    $env:LOCALAPPDATA = $local
    $env:MAAEND_PATCHER_TOOL_HOME = $script:ToolHome
    Remove-Item Env:MAAEND_PATCHER_HOME -ErrorAction SilentlyContinue
    $swScenario = [System.Diagnostics.Stopwatch]::StartNew()

    $origFiles = @(Get-FixtureFiles -Root $root -ExcludeCache)
    Assert-Equal $origFiles.Count 12 'assets 场景：fixture 含 12 个初始文件（assets/ 下 10 JSON + agent/go-service.exe + root/config/mxu.json decoy）'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'interface.json'))) 'assets 场景：根目录无 interface.json（确为 assets 布局）'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'config\mxu-MaaEnd.json'))) 'assets 场景：根目录 config 下无 mxu-MaaEnd.json（真配置只在 assets/config）'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'config\mxu.json') -PathType Leaf) 'assets 场景：root/config/mxu.json decoy 存在（混合配置 N-01）'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'assets\config\mxu-MaaEnd.json') -PathType Leaf) 'assets 场景：真配置位于 assets/config/mxu-MaaEnd.json'
    $decoyPath = Join-Path $root 'config\mxu.json'
    $decoyHash = (Get-FileHash -LiteralPath $decoyPath -Algorithm SHA256).Hash
    $decoy = Read-JsonFile $decoyPath
    Assert-Equal ([int]$decoy.settings.preActionConnectDelaySec) 7 'assets 场景：root decoy 原值 delay=7（若被误选，界面会显示 7 秒）'
    Assert-True (($decoy.settings.theme -eq 'decoy') -and ($decoy.settings.hotkeys.globalEnabled -eq $true) -and ($decoy.settings.hotkeys.screenshot -eq 'F7') -and ($decoy.instances[0].name -eq 'Decoy')) 'assets 场景：decoy 其余值（theme=decoy/global=true/screenshot=F7/instances Decoy）就绪'
    $zipPath = Join-Path $root 'assets\tasks\setting\Zipline.json'
    $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
    $strictRels = @(
        'assets\interface.json',
        'assets\config\mxu-MaaEnd.json',
        'config\mxu.json',
        'assets\tasks\ItemTransfer.json',
        'assets\resource\pipeline\nodes.json',
        'assets\resource_adb\pipeline\nodes.json',
        'assets\tasks\CloseGamePC.json',
        'assets\tasks\Crafting.json',
        'assets\tasks\pretasks\LaunchGamePC.json',
        'assets\tasks\pretasks\LaunchCloudWeb.json'
    )
    $snap = Get-CanonicalSnapshot -Root $root -RelativePaths $strictRels
    $assetsInitial = [ordered]@{
        '版本'         = '版本：v3.6.0-beta.3'
        '自动更新'     = '自动更新：未禁用（仍会自动更新）'
        '库存转移'     = '库存转移：未恢复（强制传送）'
        '库存转移流程' = '库存转移流程：未就绪'
        '快捷键'       = '快捷键：全局'
        '启动游戏任务' = '启动游戏任务：未启用'
        '旧版制作兼容' = '旧版制作兼容：未启用'
        '滑索隐藏选项' = '滑索隐藏选项：未解锁'
        '连接前等待'   = '连接前等待：12 秒'
        '补丁状态'     = '补丁状态：尚未应用'
    }
    $assetsApplied = [ordered]@{
        '版本'         = '版本：v3.6.0-beta.3'
        '自动更新'     = '自动更新：未禁用（仍会自动更新）'
        '库存转移'     = '库存转移：未恢复（强制传送）'
        '库存转移流程' = '库存转移流程：未就绪'
        '快捷键'       = '快捷键：仅前台（已应用）'
        '启动游戏任务' = '启动游戏任务：未启用'
        '旧版制作兼容' = '旧版制作兼容：未启用'
        '滑索隐藏选项' = '滑索隐藏选项：未解锁'
        '连接前等待'   = '连接前等待：10 秒'
        '补丁状态'     = '补丁状态：已应用（部分功能）'
    }

    $start = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
    $guiPid = $start.Proc.Id
    [void]$script:TrackedPids.Add($guiPid)
    Assert-True ($null -ne $start.NoticeDump -and $start.NoticeDump.Length -gt 0) 'assets 场景：启动时出现“用户须知”并已点击确定'
    Assert-Contains $start.NoticeDump '用户须知：' 'assets 场景：用户须知正文已加载'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '连接前等待：12 秒', '快捷键：全局') -TimeoutMs 12000 -Message 'assets 场景初始状态加载'
    $state = Get-MainState -GuiPid $guiPid
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $assetsInitial -Phase 'assets 初始'
    Assert-PermissionLabel -Phase 'assets 初始'
    Assert-True ($state.Contains('STATE|Edit|' + $root + '|enabled=True')) 'assets 初始：界面路径为临时 assets fixture'
    Assert-True ($state.Contains('STATE|Edit|12|enabled=True')) 'assets 初始：连接等待输入框检测到 assets/config 且 enabled（值 12）'
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) 'assets 初始：版本下拉 = 公测版'
    foreach ($lbl in @('库存转移移除强制传送', '快捷键仅 MaaEnd 前台生效', '解除启动游戏置顶限制', '兼容旧版简易制作/批量制作', '解锁滑索「始终启用」隐藏选项')) {
        Assert-True ($state.Contains('STATE|CheckBox|' + $lbl + '|Off|')) ("assets 初始：复选框 [{0}] = Off" -f $lbl)
    }
    Assert-True (-not $dump.Contains('快捷键：未知')) 'assets 初始：快捷键状态不为“未知”（assets/config 已被读取）'
    Assert-True (-not $dump.Contains('连接前等待：-')) 'assets 初始：连接等待不为“-”（MxuConfigPresent=true）'
    Assert-True (-not $dump.Contains('连接前等待：7 秒')) 'assets 初始：未被 root decoy 的 7 秒抢占（选中的是 assets/config/mxu-MaaEnd.json 的 12 秒）'
    Assert-RawFileHash -Path $decoyPath -ExpectedHash $decoyHash -Message 'assets 初始：root decoy 文件字节未变'
    Assert-Contains $dump '已恢复上次使用的 MaaEnd 目录：' 'assets 场景：启动日志记录按临时 LOCALAPPDATA 恢复目录'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message 'assets 初始：fixture 文件未改动'

    $r = Invoke-Driver -DriverArgs @('toggle', $script:TitleMain, '快捷键仅 MaaEnd 前台生效', 'on') -GuiPid $guiPid
    Write-Info ("toggle: {0}" -f $r)
    Assert-Contains $r 'TOGGLE|ok|' 'assets 场景：UIA 勾选“快捷键仅 MaaEnd 前台生效”'
    Assert-Contains $r '|method=uia' '  └ 由 TogglePattern 生效'
    $r = Invoke-Driver -DriverArgs @('set-edit', $script:TitleMain, '12', '10') -GuiPid $guiPid
    Write-Info ("set-edit: {0}" -f $r)
    Assert-Contains $r 'SET_EDIT|ok|10|method=uia' 'assets 场景：UIA 修改连接等待 12 → 10'
    $state = Get-MainState -GuiPid $guiPid
    Assert-True ($state.Contains('STATE|CheckBox|快捷键仅 MaaEnd 前台生效|On|')) 'assets 操作后：快捷键复选框 = On'
    Assert-True ($state.Contains('STATE|Edit|10|enabled=True')) 'assets 操作后：连接等待输入框 = 10 且 enabled'

    $applyWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '应用补丁') -GuiPid $guiPid
    Write-Info ("apply click: {0}" -f $r)
    Assert-Contains $r 'CLICKED|应用补丁' 'assets 场景：点击“应用补丁”'
    $applyOk = $false
    $waitSw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($waitSw.ElapsedMilliseconds -lt ($ApplyTimeoutSec * 1000)) {
        try {
            $cfgNow = Read-JsonFile (Join-Path $root 'assets\config\mxu-MaaEnd.json')
            if (([int]$cfgNow.settings.preActionConnectDelaySec -eq 10) -and ($cfgNow.settings.hotkeys.globalEnabled -eq $false)) {
                $dNow = Get-MainDump -GuiPid $guiPid
                if ($dNow.Contains('补丁同步完成') -and $dNow.Contains('连接前等待：10 秒') -and $dNow.Contains('补丁状态：已应用（部分功能）')) { $applyOk = $true; break }
            }
        } catch { }
        Start-Sleep -Milliseconds 250
    }
    if (-not $applyOk) {
        $cd = ''
        try { $cd = Get-MainDump -GuiPid $guiPid } catch { }
        throw ("assets 场景：等待应用补丁完成超时`n最近日志（尾部）：`n{0}" -f (Get-DumpLogText -Dump $cd -TailLines 30))
    }
    Add-Pass 'assets 场景：应用补丁完成（assets/config 写入 + 标签更新）'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '快捷键：仅前台（已应用）', '连接前等待：10 秒', '补丁状态：已应用（部分功能）', '补丁同步完成') -TimeoutMs 20000 -Message 'assets 场景应用后的标签与日志'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message 'assets 场景应用结束后按钮恢复可用'
    $applyMs = [int]$applyWatch.ElapsedMilliseconds
    Write-Info ("assets 场景应用完成：{0} ms" -f $applyMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $assetsApplied -Phase 'assets 应用后'
    Assert-PermissionLabel -Phase 'assets 应用后'
    Assert-True ($state.Contains('STATE|CheckBox|快捷键仅 MaaEnd 前台生效|On|')) 'assets 应用后：快捷键复选框 = On'
    Assert-True ($state.Contains('STATE|CheckBox|库存转移移除强制传送|Off|')) 'assets 应用后：未勾选的库存转移保持 Off'
    Assert-True ($state.Contains('STATE|CheckBox|解锁滑索「始终启用」隐藏选项|Off|')) 'assets 应用后：未勾选的滑索保持 Off'
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) 'assets 应用后：版本下拉保持 公测版（未改版本）'
    Assert-True ($state.Contains('STATE|Edit|10|enabled=True')) 'assets 应用后：连接等待输入框 = 10'
    Assert-Contains $dump '正在执行补丁动作：--version-status=beta' 'assets 应用日志：动作含 --version-status=beta（已是公测版，跳过切换）'
    foreach ($flag in @('--local-hotkey', '--connect-delay=10', '--unblock-files')) { Assert-Contains $dump $flag ("  └ assets 应用日志含 {0}" -f $flag) }
    Assert-Contains $dump '补丁同步完成。MaaEnd 进程已结束，下次启动时生效。' 'assets 应用日志：补丁同步完成'
    Assert-True ((-not $dump.Contains('补丁同步校验失败')) -and (-not $dump.Contains('[失败]')) -and (-not $dump.Contains('备份失败'))) 'assets 应用日志无失败项（F-02：assets/config 写入并校验通过）'
    Assert-Contains $dump '已将 MXU 连接前稳定等待设为 10 秒' 'assets 应用日志：连接等待写入 10 秒'
    Assert-Contains $dump '已将快捷键改为仅 MaaEnd 前台生效（关闭全局快捷键）' 'assets 应用日志：快捷键写入仅前台'
    Assert-Contains $dump '版本状态已是「公测版」' 'assets 应用日志：版本状态已是公测版而跳过'
    $cfg = Read-JsonFile (Join-Path $root 'assets\config\mxu-MaaEnd.json')
    Assert-Equal ([int]$cfg.settings.preActionConnectDelaySec) 10 'assets 应用后：assets/config/preActionConnectDelaySec = 10'
    Assert-True ($cfg.settings.hotkeys.globalEnabled -eq $false) 'assets 应用后：assets/config/hotkeys.globalEnabled = false'
    Assert-True (($cfg.settings.theme -eq 'dark') -and ($cfg.settings.hotkeys.screenshot -eq 'F8') -and (@($cfg.instances).Count -eq 1) -and ($cfg.instances[0].controllerName -eq 'CloudWeb')) 'assets 应用后：assets/config 其余字段（theme/screenshot/instances）保留'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'config\mxu-MaaEnd.json'))) 'assets 应用后：根目录未生成/写入 mxu-MaaEnd.json（仍只用 assets/config）'
    $rootConfigFiles = @(Get-ChildItem -LiteralPath (Join-Path $root 'config') -File | ForEach-Object { $_.Name })
    Assert-SequenceEqual -Actual $rootConfigFiles -Expected @('mxu.json') -Message 'assets 应用后：root/config 仍只有 decoy mxu.json'
    $decoyAfter = Read-JsonFile $decoyPath
    Assert-True (([int]$decoyAfter.settings.preActionConnectDelaySec -eq 7) -and ($decoyAfter.settings.theme -eq 'decoy') -and ($decoyAfter.settings.hotkeys.globalEnabled -eq $true) -and ($decoyAfter.settings.hotkeys.screenshot -eq 'F7') -and ($decoyAfter.instances[0].name -eq 'Decoy')) 'assets 应用后：root decoy 值仍为 delay=7/theme=decoy/global=true/screenshot=F7/instances Decoy'
    Assert-RawFileHash -Path $decoyPath -ExpectedHash $decoyHash -Message 'assets 应用后：root decoy 文件字节完全未变（只改 assets/config）'
    $intf = Read-JsonFile (Join-Path $root 'assets\interface.json')
    Assert-Equal ([string]$intf.version) 'v3.6.0-beta.3' 'assets 应用后：版本仍为 v3.6.0-beta.3（未改版本状态）'
    Assert-SequenceEqual -Actual @($intf.import) -Expected $script:OriginalImports -Message 'assets 应用后：interface.import 未变'
    $unchanged = @{}
    foreach ($k in @($snap.Keys)) { if ($k -ne 'assets\config\mxu-MaaEnd.json') { $unchanged[$k] = $snap[$k] } }
    Assert-JsonSnapshot -Root $root -Snapshot $unchanged -Phase 'assets 应用后' -What '除 assets/config 外的 9 个 JSON 未改动（含 root decoy）'
    Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message 'assets 应用后：Zipline.json 未改动（原 JSONC 字节一致）'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message 'assets 应用后：非缓存文件清单不变（无生成物）'
    $backupDir = Join-Path $root 'cache\maaend-patcher-backup'
    $backupFiles = @(Get-ChildItem -LiteralPath $backupDir -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    Assert-True ($backupFiles.Count -gt 0) 'assets 应用后：生成 assets/config 备份'
    $badBackup = @($backupFiles | Where-Object { -not $_.EndsWith('-mxu-MaaEnd.json') })
    Assert-True ($badBackup.Count -eq 0) 'assets 应用后：备份仅来自 assets/config（无 interface/nodes 备份）'
    Assert-True (@($backupFiles | Where-Object { $_.EndsWith('-mxu.json') }).Count -eq 0) 'assets 应用后：没有对 root decoy mxu.json 做备份（说明从未写入它）'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'cache\maaend-patcher-version.json'))) 'assets 应用后：未创建版本记录 meta（未改版本）'

    $restoreWatch = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-RestoreDialogFlow -GuiPid $guiPid -TimeoutMs ($RestoreTimeoutSec * 1000)
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '连接前等待：12 秒', '快捷键：全局', '补丁状态：尚未应用', '一键还原完成') -TimeoutMs 20000 -Message 'assets 场景还原后的主窗体状态'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message 'assets 场景还原结束后按钮恢复可用'
    $restoreMs = [int]$restoreWatch.ElapsedMilliseconds
    Write-Info ("assets 场景一键还原完成：{0} ms" -f $restoreMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $assetsInitial -Phase 'assets 还原后'
    Assert-PermissionLabel -Phase 'assets 还原后'
    Assert-True (-not $dump.Contains('连接前等待：7 秒')) 'assets 还原后：仍显示 12 秒而非 decoy 的 7 秒'
    Assert-True ($state.Contains('STATE|Edit|12|enabled=True')) 'assets 还原后：连接等待输入框恢复 12 且 enabled'
    Assert-True ($state.Contains('STATE|CheckBox|快捷键仅 MaaEnd 前台生效|Off|')) 'assets 还原后：快捷键复选框 = Off'
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) 'assets 还原后：版本下拉 = 公测版'
    Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase 'assets 还原后' -What '10 个严格 JSON 全部恢复（含 root decoy 原样）'
    Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message 'assets 还原后：Zipline.json 字节一致'
    Assert-RawFileHash -Path $decoyPath -ExpectedHash $decoyHash -Message 'assets 还原后：root decoy 文件字节仍与初始一致'
    $decoyRestored = Read-JsonFile $decoyPath
    Assert-True (([int]$decoyRestored.settings.preActionConnectDelaySec -eq 7) -and ($decoyRestored.settings.theme -eq 'decoy')) 'assets 还原后：root decoy 仍为 delay=7/theme=decoy'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message 'assets 还原后：非缓存文件清单与初始一致（12 个）'
    Assert-GeneratedAndBackupState -Root $root -Phase 'assets 还原后' -GeneratedPaths @('assets\tasks\MaaEndPatcherLaunchTasks.json', 'assets\resource\MaaEndPatcherLaunchTask.ps1', 'assets\resource\MaaEndPatcherLaunchTask.vbs', 'cache\maaend-patcher-version.json') -ExpectedBackupSuffixes @('-mxu-MaaEnd.json')
    Assert-True ((-not $dump.Contains('[失败]')) -and (-not $dump.Contains('一键还原存在失败项'))) 'assets 还原后：还原日志无失败项'

    Close-GuiMain -Proc $start.Proc
    Assert-True ($start.Proc.HasExited) 'assets 场景：GUI 正常退出'
    $settings = Read-JsonFile (Join-Path $local 'MaaEndPatcher\settings.json')
    Assert-Equal ([string]$settings.lastRoot) $root 'assets 场景：退出后 lastRoot = 临时 assets fixture 目录'
    $script:LastScenarioApplyMs = $applyMs
    $script:LastScenarioRestoreMs = $restoreMs
    Write-Info ("assets 场景完成：本场景耗时 {0:0.0}s" -f $swScenario.Elapsed.TotalSeconds)
}

# 扩展场景 B：仅勾选“解除启动游戏置顶限制”（不改版本、不勾其它功能）。
# 新摘要规则：Patched=false（teleport/nodes 未就绪），但 LaunchTasks 已启用于是 PartialApplied=true
# → “补丁状态：已应用（部分功能）”；还原后回到“尚未应用”。
function Invoke-PartialFeatureScenario {
    Write-Step '扩展场景 B：仅勾选“解除启动游戏置顶限制”（部分功能摘要）'
    $base = Join-Path $script:TempBase 'partial'
    $root = Join-Path $base 'fixture\MaaEnd'
    $local = Join-Path $base 'local'
    $script:Root = $root
    $script:LocalAppData = $local
    New-Item -ItemType Directory -Path (Join-Path $base 'fixture'), $local -Force | Out-Null
    Build-Fixture -Root $root -LocalDir $local
    $env:LOCALAPPDATA = $local
    $env:MAAEND_PATCHER_TOOL_HOME = $script:ToolHome
    Remove-Item Env:MAAEND_PATCHER_HOME -ErrorAction SilentlyContinue
    $swScenario = [System.Diagnostics.Stopwatch]::StartNew()

    $origFiles = @(Get-FixtureFiles -Root $root -ExcludeCache)
    Assert-Equal $origFiles.Count 11 '部分功能场景：fixture 含 11 个初始文件'
    $zipPath = Join-Path $root 'tasks\setting\Zipline.json'
    $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
    $snap = Get-CanonicalSnapshot -Root $root -RelativePaths $script:CanonicalJsonFiles
    $partialApplied = [ordered]@{
        '版本'         = '版本：v3.6.0-beta.3'
        '自动更新'     = '自动更新：未禁用（仍会自动更新）'
        '库存转移'     = '库存转移：未恢复（强制传送）'
        '库存转移流程' = '库存转移流程：未就绪'
        '快捷键'       = '快捷键：全局'
        '启动游戏任务' = '启动游戏任务：已启用（仅网页可选）'
        '旧版制作兼容' = '旧版制作兼容：未启用'
        '滑索隐藏选项' = '滑索隐藏选项：未解锁'
        '连接前等待'   = '连接前等待：12 秒'
        '补丁状态'     = '补丁状态：已应用（部分功能）'
    }

    $start = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
    $guiPid = $start.Proc.Id
    [void]$script:TrackedPids.Add($guiPid)
    Assert-True ($null -ne $start.NoticeDump -and $start.NoticeDump.Length -gt 0) '部分功能场景：启动时出现“用户须知”并已点击确定'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '连接前等待：12 秒') -TimeoutMs 12000 -Message '部分功能场景初始状态加载'
    $state = Get-MainState -GuiPid $guiPid
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '部分功能初始'
    Assert-CleanUiState -StateText $state -Phase '部分功能初始'

    $r = Invoke-Driver -DriverArgs @('toggle', $script:TitleMain, '解除启动游戏置顶限制', 'on') -GuiPid $guiPid
    Write-Info ("toggle: {0}" -f $r)
    Assert-Contains $r 'TOGGLE|ok|解除启动游戏置顶限制|Off->On|method=uia' '部分功能场景：UIA 仅勾选“解除启动游戏置顶限制”'
    $state = Get-MainState -GuiPid $guiPid
    Assert-True ($state.Contains('STATE|CheckBox|解除启动游戏置顶限制|On|')) '部分功能操作后：解除置顶复选框 = On'
    foreach ($lbl in @('库存转移移除强制传送', '快捷键仅 MaaEnd 前台生效', '兼容旧版简易制作/批量制作', '解锁滑索「始终启用」隐藏选项')) {
        Assert-True ($state.Contains('STATE|CheckBox|' + $lbl + '|Off|')) ("部分功能操作后：复选框 [{0}] 保持 Off" -f $lbl)
    }
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) '部分功能操作后：版本下拉保持 公测版（不改版本状态）'
    Assert-True ($state.Contains('STATE|Edit|12|enabled=True')) '部分功能操作后：连接等待保持 12'

    $applyWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '应用补丁') -GuiPid $guiPid
    Write-Info ("apply click: {0}" -f $r)
    Assert-Contains $r 'CLICKED|应用补丁' '部分功能场景：点击“应用补丁”'
    $applyOk = $false
    $waitSw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($waitSw.ElapsedMilliseconds -lt ($ApplyTimeoutSec * 1000)) {
        try {
            $intfNow = Read-JsonFile (Join-Path $root 'interface.json')
            $nodesNow = Read-JsonFile (Join-Path $root 'resource\pipeline\nodes.json')
            $launchKeysNow = @($nodesNow.PSObject.Properties | Where-Object { $_.Name -like 'MaaEndPatcher*' })
            $taskNow = Join-Path $root 'tasks\MaaEndPatcherLaunchTasks.json'
            if ((Test-Path -LiteralPath $taskNow -PathType Leaf) -and (@($intfNow.import) -contains 'tasks/MaaEndPatcherLaunchTasks.json') -and ($launchKeysNow.Count -eq 4)) {
                $dNow = Get-MainDump -GuiPid $guiPid
                if ($dNow.Contains('补丁同步完成') -and $dNow.Contains('补丁状态：已应用（部分功能）')) { $applyOk = $true; break }
            }
        } catch { }
        Start-Sleep -Milliseconds 250
    }
    if (-not $applyOk) {
        $cd = ''
        try { $cd = Get-MainDump -GuiPid $guiPid } catch { }
        throw ("部分功能场景：等待应用补丁完成超时`n最近日志（尾部）：`n{0}" -f (Get-DumpLogText -Dump $cd -TailLines 30))
    }
    Add-Pass '部分功能场景：应用补丁完成（仅 launch-order 生效）'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '启动游戏任务：已启用（仅网页可选）', '快捷键：全局', '滑索隐藏选项：未解锁', '连接前等待：12 秒', '补丁状态：已应用（部分功能）', '补丁同步完成') -TimeoutMs 20000 -Message '部分功能场景应用后的标签与日志'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message '部分功能应用结束后按钮恢复可用'
    $applyMs = [int]$applyWatch.ElapsedMilliseconds
    Write-Info ("部分功能场景应用完成：{0} ms" -f $applyMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $partialApplied -Phase '部分功能应用后'
    Assert-PermissionLabel -Phase '部分功能应用后'
    Assert-True ($state.Contains('STATE|CheckBox|解除启动游戏置顶限制|On|')) '部分功能应用后：解除置顶复选框 = On'
    Assert-True ($state.Contains('STATE|CheckBox|库存转移移除强制传送|Off|')) '部分功能应用后：库存转移复选框保持 Off'
    Assert-True ($state.Contains('STATE|CheckBox|快捷键仅 MaaEnd 前台生效|Off|')) '部分功能应用后：快捷键复选框保持 Off'
    Assert-True ($state.Contains('STATE|CheckBox|解锁滑索「始终启用」隐藏选项|Off|')) '部分功能应用后：滑索复选框保持 Off'
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) '部分功能应用后：版本下拉保持 公测版'
    Assert-True ($state.Contains('STATE|Edit|12|enabled=True')) '部分功能应用后：连接等待保持 12'
    Assert-Contains $dump '正在执行补丁动作：--version-status=beta, --launch-order' '部分功能应用日志：动作仅版本状态(跳过)+launch-order+unblock'
    Assert-Contains $dump '--unblock-files' '  └ 部分功能应用日志含 --unblock-files'
    Assert-Contains $dump '补丁同步完成。MaaEnd 进程已结束，下次启动时生效。' '部分功能应用日志：补丁同步完成'
    Assert-True ((-not $dump.Contains('补丁同步校验失败')) -and (-not $dump.Contains('[失败]')) -and (-not $dump.Contains('备份失败'))) '部分功能应用日志无失败项'
    Assert-Contains $dump '版本状态已是「公测版」' '部分功能应用日志：版本状态已是公测版而跳过'
    Assert-Contains $dump '已添加可放在任务链任意位置的启动游戏任务' '部分功能应用日志：已添加任务链启动任务'
    $intf = Read-JsonFile (Join-Path $root 'interface.json')
    Assert-Equal ([string]$intf.version) 'v3.6.0-beta.3' '部分功能应用后：版本仍为 v3.6.0-beta.3'
    $imports = @($intf.import | ForEach-Object { [string]$_ })
    Assert-True ($imports -contains 'tasks/MaaEndPatcherLaunchTasks.json') '部分功能应用后：interface.import 含生成任务'
    foreach ($imp in $script:OriginalImports) { Assert-True ($imports -contains $imp) ("  └ 保留原始导入：{0}" -f $imp) }
    Assert-Equal $imports.Count 6 '部分功能应用后：interface.import 仅新增 1 项'
    $nodes = Read-JsonFile (Join-Path $root 'resource\pipeline\nodes.json')
    Assert-SequenceEqual -Actual @($nodes.ItemTransfer.next) -Expected @('ItemTransferStart', 'ItemTransferAfterStart') -Message '部分功能应用后：未启用库存转移补丁，nodes.ItemTransfer.next 保持原样'
    $launchKeys = @($nodes.PSObject.Properties | Where-Object { $_.Name -like 'MaaEndPatcher*' } | ForEach-Object { $_.Name })
    Assert-Equal $launchKeys.Count 4 '部分功能应用后：nodes 合并 4 个任务链启动 Pipeline 节点'
    foreach ($k in @('MaaEndPatcherLaunchGamePCStart', 'MaaEndPatcherLaunchGamePCBind', 'MaaEndPatcherLaunchCloudWebStart', 'MaaEndPatcherLaunchCloudWebBind')) { Assert-True ($launchKeys -contains $k) ("  └ nodes 含 {0}" -f $k) }
    $taskFile = Join-Path $root 'tasks\MaaEndPatcherLaunchTasks.json'
    Assert-True (Test-Path -LiteralPath $taskFile -PathType Leaf) '部分功能应用后：生成 tasks/MaaEndPatcherLaunchTasks.json'
    $launch = Read-JsonFile $taskFile
    Assert-SequenceEqual -Actual @($launch.task | ForEach-Object { [string]$_.name }) -Expected @('PatcherLaunchGamePC', 'PatcherLaunchCloudWeb') -Message '生成任务含 PatcherLaunchGamePC / PatcherLaunchCloudWeb'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'resource\MaaEndPatcherLaunchTask.ps1') -PathType Leaf) '部分功能应用后：生成 resource/MaaEndPatcherLaunchTask.ps1'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'resource\MaaEndPatcherLaunchTask.vbs') -PathType Leaf) '部分功能应用后：生成 resource/MaaEndPatcherLaunchTask.vbs'
    $expectedAppliedFiles = @((@($origFiles) + @('resource\MaaEndPatcherLaunchTask.ps1', 'resource\MaaEndPatcherLaunchTask.vbs', 'tasks\MaaEndPatcherLaunchTasks.json')) | Sort-Object)
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $expectedAppliedFiles -Message '部分功能应用后：非缓存文件 = 初始 11 + 生成任务 3（仅 launch-order）'
    $unchanged = @{}
    foreach ($k in @($snap.Keys)) { if ($k -ne 'interface.json' -and $k -ne 'resource\pipeline\nodes.json') { $unchanged[$k] = $snap[$k] } }
    Assert-JsonSnapshot -Root $root -Snapshot $unchanged -Phase '部分功能应用后' -What '未参与 launch-order 的 7 个 JSON 未改动（含 config/ItemTransfer）'
    Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message '部分功能应用后：Zipline.json 未改动（原 JSONC 字节一致）'
    $backupDir = Join-Path $root 'cache\maaend-patcher-backup'
    $backupFiles = @(Get-ChildItem -LiteralPath $backupDir -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    Assert-True ($backupFiles.Count -gt 0) '部分功能应用后：生成 nodes.json 备份'
    $unexpectedBackup = @($backupFiles | Where-Object { -not $_.EndsWith('-nodes.json') })
    Assert-True ($unexpectedBackup.Count -eq 0) '部分功能应用后：备份仅来自 nodes.json（interface 导入追加不单独备份，避免覆盖版本快照）'
    Assert-True (@($backupFiles | Where-Object { $_.EndsWith('-nodes.json') }).Count -gt 0) '  └ 备份包含 nodes.json'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'cache\maaend-patcher-version.json'))) '部分功能应用后：未创建版本记录 meta（version-status 跳过）'

    $restoreWatch = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-RestoreDialogFlow -GuiPid $guiPid -TimeoutMs ($RestoreTimeoutSec * 1000)
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '启动游戏任务：未启用', '快捷键：全局', '连接前等待：12 秒', '一键还原完成') -TimeoutMs 20000 -Message '部分功能场景还原后的主窗体状态'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message '部分功能还原结束后按钮恢复可用'
    $restoreMs = [int]$restoreWatch.ElapsedMilliseconds
    Write-Info ("部分功能场景一键还原完成：{0} ms" -f $restoreMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '部分功能还原后'
    Assert-PermissionLabel -Phase '部分功能还原后'
    Assert-CleanUiState -StateText $state -Phase '部分功能还原后'
    Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase '部分功能还原后' -What '9 个严格 JSON 全部恢复'
    Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message '部分功能还原后：Zipline.json 字节一致'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '部分功能还原后：非缓存文件清单与初始一致（11 个）'
    Assert-GeneratedAndBackupState -Root $root -Phase '部分功能还原后' -ExpectedBackupSuffixes @('-nodes.json')
    Assert-True ((-not $dump.Contains('[失败]')) -and (-not $dump.Contains('一键还原存在失败项'))) '部分功能还原后：还原日志无失败项'
    Assert-Contains $dump '已添加可放在任务链任意位置的启动游戏任务' '部分功能还原前日志：曾添加任务链启动任务'
    Close-GuiMain -Proc $start.Proc
    Assert-True ($start.Proc.HasExited) '部分功能场景：GUI 正常退出'
    $settings = Read-JsonFile (Join-Path $local 'MaaEndPatcher\settings.json')
    Assert-Equal ([string]$settings.lastRoot) $root '部分功能场景：退出后 lastRoot = 临时 fixture 目录'
    $script:LastScenarioApplyMs = $applyMs
    $script:LastScenarioRestoreMs = $restoreMs
    Write-Info ("部分功能场景完成：本场景耗时 {0:0.0}s" -f $swScenario.Elapsed.TotalSeconds)
}

# ---------------------------------------------------------------------------
# 扩展场景 C：启动 MaaEnd 前真实停止旧进程（v0.2.2 Start-MaaEndApp）
# ---------------------------------------------------------------------------
# 只查找可执行路径位于 fixture Root 下的 MaaEnd.exe 进程；绝不枚举/结束 fixture 外的同名进程。
function Get-FixtureMaaEndProcesses {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { return @() }
    $prefix = $Root.TrimEnd('\') + '\'
    return @(Get-CimInstance Win32_Process -Filter "Name='MaaEnd.exe'" -ErrorAction SilentlyContinue | Where-Object {
        $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
    })
}

# 只读快照 fixture 外部（不在本次临时根下）的同名 MaaEnd*/MXU* 进程 PID。
# 用户真实 MaaEnd/MXU 可能在运行：本测试绝不结束/重启它们，只断言测试前后该集合完全不变。
function Get-ExternalMaaEndProcesses {
    $tempPrefix = $script:TempBase.TrimEnd('\') + '\'
    return @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        ($_.Name -like 'MaaEnd*' -or $_.Name -like 'MXU*') -and
        (-not $_.ExecutablePath -or -not $_.ExecutablePath.StartsWith($tempPrefix, [System.StringComparison]::OrdinalIgnoreCase))
    } | ForEach-Object { [int]$_.ProcessId } | Sort-Object)
}

function Stop-FixtureDummyProcesses {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { return }
    $prefix = $Root.TrimEnd('\') + '\'
    $procs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        ($_.Name -like 'MaaEnd*' -or $_.Name -like 'MXU*') -and
        $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
    })
    foreach ($p in $procs) {
        try {
            Write-Info ("清理 fixture dummy 进程：pid={0} name={1} path={2}" -f $p.ProcessId, $p.Name, $p.ExecutablePath)
            Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
        } catch { }
    }
}

# 复制真实系统可执行文件为 <fixture>\MaaEnd.exe 并运行，返回驻留的旧 dummy。
# 任务示例是 notepad.exe；本机（Windows 11 26100）复制后的 notepad.exe 启动即退出（Store/资源存根），
# 因此按 notepad.exe → mstsc.exe → cmd.exe 依次尝试，首个能以 MaaEnd.exe 进程名/路径稳定驻留者胜出。
function Start-FixtureDummyMaaEnd {
    param([string]$Root)
    $dest = Join-Path $Root 'MaaEnd.exe'
    $candidates = @(
        @{ Label = 'notepad.exe（任务示例）'; Path = (Join-Path $env:WINDIR 'System32\notepad.exe') },
        @{ Label = 'mstsc.exe'; Path = (Join-Path $env:WINDIR 'System32\mstsc.exe') },
        @{ Label = 'cmd.exe'; Path = (Join-Path $env:WINDIR 'System32\cmd.exe') }
    )
    foreach ($cand in $candidates) {
        if (-not (Test-Path -LiteralPath $cand.Path -PathType Leaf)) { continue }
        Copy-Item -LiteralPath $cand.Path -Destination $dest -Force
        $proc = Start-Process -FilePath $dest -WorkingDirectory $Root -PassThru
        Start-Sleep -Milliseconds 1500
        try { $proc.Refresh() } catch { }
        if ($proc.HasExited) {
            Write-Info ("dummy 候选 {0} 启动后立即退出（exit={1}），改用下一候选" -f $cand.Label, $proc.ExitCode)
            continue
        }
        $match = @(Get-FixtureMaaEndProcesses -Root $Root | Where-Object { $_.ProcessId -eq $proc.Id })
        if ($match.Count -eq 1) {
            Write-Info ("fixture dummy MaaEnd.exe 已启动：来源={0}，pid={1}，Path={2}" -f $cand.Label, $proc.Id, $match[0].ExecutablePath)
            return [pscustomobject]@{ Proc = $proc; Pid = [int]$proc.Id; SourceLabel = $cand.Label; SourcePath = $cand.Path; ExePath = $dest }
        }
        Write-Info ("dummy 候选 {0} 未能以 MaaEnd.exe 进程名/路径稳定驻留，清理后改试下一候选" -f $cand.Label)
        try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch { }
    }
    throw '无法在 fixture 中启动可长期驻留的 dummy MaaEnd.exe（尝试 notepad.exe / mstsc.exe / cmd.exe 均失败）'
}

function Invoke-StartStopScenario {
    Write-Step '扩展场景 C：启动 MaaEnd 前停止旧进程（v0.2.2 Start-MaaEndApp）'
    $base = Join-Path $script:TempBase 'startstop'
    $root = Join-Path $base 'fixture\MaaEnd'
    $local = Join-Path $base 'local'
    $script:Root = $root
    $script:LocalAppData = $local
    New-Item -ItemType Directory -Path (Join-Path $base 'fixture'), $local -Force | Out-Null
    Build-Fixture -Root $root -LocalDir $local
    $env:LOCALAPPDATA = $local
    $env:MAAEND_PATCHER_TOOL_HOME = $script:ToolHome
    Remove-Item Env:MAAEND_PATCHER_HOME -ErrorAction SilentlyContinue
    [void]$script:DummyRoots.Add($root)
    $swScenario = [System.Diagnostics.Stopwatch]::StartNew()
    $startElapsed = 0
    $oldDummy = $null
    try {
        $zipPath = Join-Path $root 'tasks\setting\Zipline.json'
        $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
        $snap = Get-CanonicalSnapshot -Root $root -RelativePaths $script:CanonicalJsonFiles
        # 记录 fixture 之外已有的同名进程（用户真实 MaaEnd/MXU 可能正在运行），用于证明本次操作不触碰真实安装。
        $foreignBefore = @(Get-ExternalMaaEndProcesses)
        Write-Info ("启动场景开始前 fixture 外部同名 MaaEnd/MXU PID 快照：{0}" -f (($foreignBefore | ForEach-Object { [string]$_ }) -join ', '))

        # 1) 先启动旧 dummy：fixture 根目录下的真实可执行 MaaEnd.exe
        $oldDummy = Start-FixtureDummyMaaEnd -Root $root
        $oldPid = $oldDummy.Pid
        $oldStartTime = $oldDummy.Proc.StartTime
        Add-Pass ("启动场景：旧 dummy MaaEnd.exe 已作为真实进程运行（pid={0}，来源 {1}）" -f $oldPid, $oldDummy.SourceLabel)
        Assert-True (-not $oldDummy.Proc.HasExited) '启动场景：点击前旧 dummy 进程存活'
        $oldCim = @(Get-FixtureMaaEndProcesses -Root $root | Where-Object { $_.ProcessId -eq $oldPid })
        Assert-True (($oldCim.Count -eq 1) -and ($oldCim[0].Name -eq 'MaaEnd.exe') -and ($oldCim[0].ExecutablePath -ieq $oldDummy.ExePath)) '启动场景：旧 dummy 进程名为 MaaEnd.exe 且 Path 在 fixture 根目录下'
        $dummyExe = $oldDummy.ExePath
        $origFiles = @(Get-FixtureFiles -Root $root -ExcludeCache)
        Assert-Equal $origFiles.Count 12 '启动场景：fixture 原始文件 11 + dummy MaaEnd.exe = 12 个'

        # 2) 启动 GUI（临时 LOCALAPPDATA/lastRoot 已由 fixture 预置）
        $start = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
        $guiPid = $start.Proc.Id
        [void]$script:TrackedPids.Add($guiPid)
        Assert-True ($null -ne $start.NoticeDump -and $start.NoticeDump.Length -gt 0) '启动场景：启动时出现“用户须知”并已点击确定'
        $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '连接前等待：12 秒') -TimeoutMs 12000 -Message '启动场景初始状态加载'
        $state = Get-MainState -GuiPid $guiPid
        Update-StatusLabels -Dump $dump
        Assert-StatusLabels -Expected $script:InitialExpected -Phase '启动场景初始'
        Assert-CleanUiState -StateText $state -Phase '启动场景初始'
        Assert-True (-not $dump.Contains('检测到 MaaEnd/MXU 相关进程正在运行')) '启动场景：仅打开 GUI 不会停止旧 dummy（只有点“启动 MaaEnd”才停止）'
        Assert-True ([bool](Get-Process -Id $oldPid -ErrorAction SilentlyContinue)) '启动场景：GUI 就绪后旧 dummy 仍在运行'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'cache'))) '启动场景：点击前 fixture 无 cache'

        # 3) 点击“启动 MaaEnd”：Start-MaaEndApp 应先停旧进程 → Sync-PatchState → 启动新 MaaEnd.exe
        $clickTime = Get-Date
        $startWatch = [System.Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '启动 MaaEnd') -GuiPid $guiPid
        Write-Info ("start click: {0}" -f $r)
        Assert-Contains $r 'CLICKED|启动 MaaEnd' '启动场景：点击“启动 MaaEnd”按钮'

        $newProcInfo = $null
        $waitSw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($waitSw.ElapsedMilliseconds -lt 45000) {
            $oldAlive = [bool](Get-Process -Id $oldPid -ErrorAction SilentlyContinue)
            $fixtureProcs = @(Get-FixtureMaaEndProcesses -Root $root)
            $fresh = @($fixtureProcs | Where-Object { $_.ProcessId -ne $oldPid })
            if ((-not $oldAlive) -and ($fresh.Count -ge 1)) { $newProcInfo = $fresh[0]; break }
            Start-Sleep -Milliseconds 250
        }
        if ($null -eq $newProcInfo) {
            $cd = ''
            try { $cd = Get-MainDump -GuiPid $guiPid } catch { }
            $oldAliveNow = [bool](Get-Process -Id $oldPid -ErrorAction SilentlyContinue)
            throw ("启动场景：等待「旧 dummy 结束 + 新 dummy 启动」超时（oldAlive={0}，fixtureMaaEnd={1}）`n最近日志（尾部）：`n{2}" -f $oldAliveNow, (@(Get-FixtureMaaEndProcesses -Root $root).Count), (Get-DumpLogText -Dump $cd -TailLines 35))
        }
        $newPid = [int]$newProcInfo.ProcessId
        $newStartTime = (Get-Process -Id $newPid -ErrorAction Stop).StartTime
        $startElapsed = [int]$startWatch.ElapsedMilliseconds
        Write-Info ("启动场景：旧 dummy 已结束，新 dummy 已启动（oldPid={0} -> newPid={1}，从点击 {2} ms）" -f $oldPid, $newPid, $startElapsed)

        $dump = Wait-MainDump -GuiPid $guiPid -Needles @('启动前检查本目录运行中的 MaaEnd/MXU 相关进程...', '检测到 MaaEnd/MXU 相关进程正在运行（MaaEnd）', '正在启动 MaaEnd.exe ...', '正在执行补丁动作：--version-status=beta, --unblock-files') -TimeoutMs 20000 -Message '启动场景：启动日志（停止旧进程→同步→启动）'
        $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True', 'STATE|Button|启动 MaaEnd||enabled=True') -TimeoutMs 15000 -Message '启动场景结束后按钮恢复可用'
        $iCheck = $dump.IndexOf('启动前检查本目录运行中的 MaaEnd/MXU 相关进程...')
        $iDetect = $dump.IndexOf('检测到 MaaEnd/MXU 相关进程正在运行（MaaEnd）')
        $iSync = $dump.IndexOf('正在执行补丁动作：--version-status=beta, --unblock-files')
        $iStart = $dump.IndexOf('正在启动 MaaEnd.exe ...')
        Assert-True (($iCheck -ge 0) -and ($iDetect -gt $iCheck) -and ($iSync -gt $iDetect) -and ($iStart -gt $iSync)) '启动场景：日志顺序为 启动前检查 → 检测到旧进程 → 同步补丁 → 正在启动 MaaEnd.exe ...'
        Assert-Contains $dump '启动前检查本目录运行中的 MaaEnd/MXU 相关进程...' '启动场景：日志出现“启动前检查本目录运行中的 MaaEnd/MXU 相关进程...”'
        Assert-Contains $dump '检测到 MaaEnd/MXU 相关进程正在运行（MaaEnd）' '启动场景：日志出现“检测到 MaaEnd/MXU 相关进程正在运行（MaaEnd）”'
        Assert-Contains $dump '正在启动 MaaEnd.exe ...' '启动场景：日志出现“正在启动 MaaEnd.exe ...”'
        Assert-Contains $dump '正在执行补丁动作：--version-status=beta, --unblock-files' '启动场景：停止旧进程后、启动前执行 Sync-PatchState（--version-status=beta, --unblock-files）'
        Assert-True ((-not $dump.Contains('已中止启动')) -and (-not $dump.Contains('补丁同步未成功')) -and (-not $dump.Contains('补丁同步校验失败')) -and (-not $dump.Contains('[失败]')) -and (-not $dump.Contains('错误：启动 MaaEnd.exe 失败'))) '启动场景：启动日志无中止/同步失败/启动失败'

        # 旧进程已结束、新进程由 GUI 启动且 PID 不同
        Assert-True (-not [bool](Get-Process -Id $oldPid -ErrorAction SilentlyContinue)) ("启动场景：旧 dummy 进程已被结束（旧 pid={0} 不存在）" -f $oldPid)
        Assert-True ($newPid -ne $oldPid) ("启动场景：新 dummy PID 与旧 PID 不同（{0} ≠ {1}）" -f $newPid, $oldPid)
        $cimNew = @(Get-FixtureMaaEndProcesses -Root $root | Where-Object { $_.ProcessId -eq $newPid })
        Assert-True (($cimNew.Count -eq 1) -and ($cimNew[0].Name -eq 'MaaEnd.exe')) ("启动场景：新进程进程名为 MaaEnd.exe（pid={0}）" -f $newPid)
        Assert-Equal ([string]$cimNew[0].ExecutablePath) ([string]$dummyExe) '启动场景：新 dummy 的可执行路径仍是 fixture 根目录的 MaaEnd.exe'
        Assert-True ($newStartTime -gt $oldStartTime) '启动场景：新 dummy 启动时间晚于旧 dummy'
        $fixtureDummiesNow = @(Get-FixtureMaaEndProcesses -Root $root)
        Assert-Equal $fixtureDummiesNow.Count 1 '启动场景：fixture 下现在恰好 1 个 MaaEnd.exe 进程（新的）'
        Assert-Equal ([int]$fixtureDummiesNow[0].ProcessId) $newPid '启动场景：fixture 下仅存的新 MaaEnd.exe 即新 PID'

        # 新 dummy 是真实 GUI 进程：应有可见顶层窗口
        $winSw = [System.Diagnostics.Stopwatch]::StartNew()
        $dummyWindows = @()
        while ($winSw.ElapsedMilliseconds -lt 6000) {
            $tops = Invoke-Driver -DriverArgs @('list')
            $dummyWindows = @($tops -split "`r?`n" | Where-Object { $_ -match ("^TOP\|" + $newPid + "\|") })
            if ($dummyWindows.Count -gt 0) { break }
            Start-Sleep -Milliseconds 250
        }
        Assert-True ($dummyWindows.Count -gt 0) ("启动场景：新 dummy 是带可见窗口的真实 GUI 进程（PID {0} 的顶层窗口：{1}）" -f $newPid, (($dummyWindows[0] -replace '\|', ' / ')))

        # 启动前同步未改动干净配置/状态；无 cache/生成物
        Update-StatusLabels -Dump $dump
        Assert-StatusLabels -Expected $script:InitialExpected -Phase '启动场景点击后'
        Assert-CleanUiState -StateText $state -Phase '启动场景点击后'
        Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase '启动场景点击后' -What '9 个严格 JSON 均未被启动前同步改动'
        Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message '启动场景点击后：Zipline.json 原字节未改'
        Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '启动场景点击后：非缓存文件仍为 12 个（11 + dummy MaaEnd.exe）'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'cache'))) '启动场景点击后：干净状态同步未创建 cache/备份/版本记录'
        foreach ($rel in @('tasks\MaaEndPatcherLaunchTasks.json', 'resource\MaaEndPatcherLaunchTask.ps1', 'resource\MaaEndPatcherLaunchTask.vbs')) {
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $root $rel))) ("  └ 未生成 {0}" -f $rel)
        }

        # 4) 清理新 dummy：只结束已按 fixture 路径校验过的 PID；确认窗口随进程结束
        $toStop = @(Get-FixtureMaaEndProcesses -Root $root | Where-Object { $_.ProcessId -eq $newPid -and $_.ExecutablePath -ieq $dummyExe })
        Assert-True ($toStop.Count -eq 1) '启动场景：清理前再次按 fixture 路径校验新 dummy PID，确保只结束自己的 dummy'
        Stop-Process -Id $newPid -Force -ErrorAction SilentlyContinue
        $killSw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($killSw.ElapsedMilliseconds -lt 8000 -and [bool](Get-Process -Id $newPid -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 150 }
        Assert-True (-not [bool](Get-Process -Id $newPid -ErrorAction SilentlyContinue)) ("启动场景：新 dummy 进程已结束（pid={0}）" -f $newPid)
        $remAfterKill = @(Get-FixtureMaaEndProcesses -Root $root)
        Assert-True ($remAfterKill.Count -eq 0) '启动场景：清理后 fixture 下无残留 MaaEnd.exe 进程'
        $winSw2 = [System.Diagnostics.Stopwatch]::StartNew()
        $leftDummyWindows = @()
        while ($winSw2.ElapsedMilliseconds -lt 5000) {
            $tops2 = Invoke-Driver -DriverArgs @('list')
            $leftDummyWindows = @($tops2 -split "`r?`n" | Where-Object { $_ -match ("^TOP\|" + $newPid + "\|") })
            if ($leftDummyWindows.Count -eq 0) { break }
            Start-Sleep -Milliseconds 200
        }
        Assert-True ($leftDummyWindows.Count -eq 0) '启动场景：新 dummy 的窗口已随进程结束而关闭'

        # 确认未触碰 fixture 外的同名 MaaEnd/MXU 进程：场景前后 PID 集合完全一致（真实安装/真实运行进程不受影响）
        $foreignAfter = @(Get-ExternalMaaEndProcesses)
        Assert-SequenceEqual -Actual $foreignAfter -Expected $foreignBefore -Message '启动场景：fixture 外部同名 MaaEnd/MXU 进程 PID 集合与场景开始前完全一致（未触碰真实进程）'

        # 5) 关闭 GUI，核对 lastRoot 与最终干净文件状态
        Close-GuiMain -Proc $start.Proc
        Assert-True ($start.Proc.HasExited) '启动场景：GUI 正常退出'
        $settings = Read-JsonFile (Join-Path $local 'MaaEndPatcher\settings.json')
        Assert-Equal ([string]$settings.lastRoot) $root '启动场景：退出后 lastRoot = 临时 fixture 目录'
        Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase '启动场景退出后' -What '9 个严格 JSON 仍与初始快照一致'
        Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '启动场景退出后：非缓存文件仍为 12 个'
        $script:LastScenarioStartMs = $startElapsed
        Write-Info ("启动场景完成：本场景耗时 {0:0.0}s（从点击到旧进程结束+新 dummy 启动 {1} ms）" -f $swScenario.Elapsed.TotalSeconds, $startElapsed)
    } finally {
        try { Stop-FixtureDummyProcesses -Root $root } catch { }
    }
}

# 扩展场景 D：仅连接等待 12→10（N-02 delay-only 摘要 + 一键还原可触发 + 还原）
# - 初始仅 MXU 原有 delay=12 且无任何备份：点“一键还原”不应弹确认框/不应被误判为已应用（信息提示“没有发现需要还原…”）；
# - 仅把等待改成 10（不勾任何复选框/不改版本）并应用：ConnectDelayApplied=true → 摘要“已应用（部分功能）”，
#   config 写入 10、最早备份保留原始 12、无版本 meta/无生成物/其它 JSON 不变；
# - 一键还原必须出现确认框（hasApplied 由 ConnectDelayApplied 触发）并成功；还原后 config=12、摘要“尚未应用”。
function Invoke-DelayOnlyScenario {
    Write-Step '扩展场景 D：仅把连接等待 12→10（N-02 delay-only 部分功能摘要）'
    $base = Join-Path $script:TempBase 'delayonly'
    $root = Join-Path $base 'fixture\MaaEnd'
    $local = Join-Path $base 'local'
    $script:Root = $root
    $script:LocalAppData = $local
    New-Item -ItemType Directory -Path (Join-Path $base 'fixture'), $local -Force | Out-Null
    Build-Fixture -Root $root -LocalDir $local
    $env:LOCALAPPDATA = $local
    $env:MAAEND_PATCHER_TOOL_HOME = $script:ToolHome
    Remove-Item Env:MAAEND_PATCHER_HOME -ErrorAction SilentlyContinue
    $swScenario = [System.Diagnostics.Stopwatch]::StartNew()
    $zipPath = Join-Path $root 'tasks\setting\Zipline.json'
    $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
    $origFiles = @(Get-FixtureFiles -Root $root -ExcludeCache)
    $snap = Get-CanonicalSnapshot -Root $root -RelativePaths $script:CanonicalJsonFiles
    $delayApplied = [ordered]@{
        '版本'         = '版本：v3.6.0-beta.3'
        '自动更新'     = '自动更新：未禁用（仍会自动更新）'
        '库存转移'     = '库存转移：未恢复（强制传送）'
        '库存转移流程' = '库存转移流程：未就绪'
        '快捷键'       = '快捷键：全局'
        '启动游戏任务' = '启动游戏任务：未启用'
        '旧版制作兼容' = '旧版制作兼容：未启用'
        '滑索隐藏选项' = '滑索隐藏选项：未解锁'
        '连接前等待'   = '连接前等待：10 秒'
        '补丁状态'     = '补丁状态：已应用（部分功能）'
    }

    $start = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
    $guiPid = $start.Proc.Id
    [void]$script:TrackedPids.Add($guiPid)
    Assert-True ($null -ne $start.NoticeDump -and $start.NoticeDump.Length -gt 0) '仅连接等待场景：启动时出现“用户须知”并已点击确定'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '连接前等待：12 秒') -TimeoutMs 12000 -Message '仅连接等待场景初始状态加载'
    $state = Get-MainState -GuiPid $guiPid
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '仅连接等待初始'
    Assert-CleanUiState -StateText $state -Phase '仅连接等待初始'
    $cfgInitial = Read-JsonFile (Join-Path $root 'config\mxu-MaaEnd.json')
    Assert-Equal ([int]$cfgInitial.settings.preActionConnectDelaySec) 12 '仅连接等待初始：config 原值 delay=12 且无任何备份'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'cache'))) '仅连接等待初始：无 cache/备份（N-02：原有 delay=12 不应被当成本工具已应用）'

    # N-02 修复点 1：纯配置 delay=12 且无备份时点“一键还原”不应弹确认框；应走“没有发现需要还原…”信息提示且不改文件。
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '一键还原') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|一键还原' '仅连接等待场景：应用前点击“一键还原”'
    $noopDump = Wait-DialogDump -Title '一键还原' -GuiPid $guiPid -Needle '没有发现需要还原的本工具补丁或备份。' -TimeoutMs 8000
    Assert-Contains $noopDump '没有发现需要还原的本工具补丁或备份。' '仅连接等待场景：无备份/无已应用功能时显示“没有发现需要还原…”（N-02：原有 delay=12 不被误判为已应用）'
    Assert-True (-not $noopDump.Contains('将一键还原本工具添加的全部补丁')) '仅连接等待场景：未弹出“一键还原备份”确认框（hasApplied 未被裸 ConnectDelayConfigured 误触发）'
    Assert-Contains $noopDump '确定' '仅连接等待场景：无操作提示提供确定按钮'
    $r = Invoke-Driver -DriverArgs @('click', '一键还原', '确定') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|确定' '仅连接等待场景：关闭“没有发现需要还原…”提示'
    $gone = Invoke-Driver -DriverArgs @('wait-gone', '一键还原', '5000') -GuiPid $guiPid
    Assert-Contains $gone 'GONE|一键还原' '仅连接等待场景：提示框关闭'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('一键还原：没有发现需要还原的本工具补丁或备份。') -TimeoutMs 6000 -Message '仅连接等待场景：还原空操作后的主窗体状态'
    Assert-Contains $dump '一键还原：没有发现需要还原的本工具补丁或备份。' '仅连接等待场景：日志记录“没有发现需要还原…”'
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '仅连接等待应用前还原空操作后'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'cache'))) '仅连接等待场景：还原空操作未创建备份/未改动 fixture'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '仅连接等待场景：还原空操作后文件清单不变（11 个）'

    # 仅 UIA 修改连接等待 12→10，不勾任何复选框、不改版本
    $r = Invoke-Driver -DriverArgs @('set-edit', $script:TitleMain, '12', '10') -GuiPid $guiPid
    Write-Info ("set-edit: {0}" -f $r)
    Assert-Contains $r 'SET_EDIT|ok|10|method=uia' '仅连接等待场景：UIA 把连接等待 12 → 10'
    $state = Get-MainState -GuiPid $guiPid
    foreach ($lbl in @('库存转移移除强制传送', '快捷键仅 MaaEnd 前台生效', '解除启动游戏置顶限制', '兼容旧版简易制作/批量制作', '解锁滑索「始终启用」隐藏选项')) {
        Assert-True ($state.Contains('STATE|CheckBox|' + $lbl + '|Off|')) ("仅连接等待操作后：复选框 [{0}] 保持 Off" -f $lbl)
    }
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) '仅连接等待操作后：版本下拉保持 公测版'
    Assert-True ($state.Contains('STATE|Edit|10|enabled=True')) '仅连接等待操作后：连接等待输入框 = 10'

    $applyWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '应用补丁') -GuiPid $guiPid
    Write-Info ("apply click: {0}" -f $r)
    Assert-Contains $r 'CLICKED|应用补丁' '仅连接等待场景：点击“应用补丁”'
    $applyOk = $false
    $waitSw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($waitSw.ElapsedMilliseconds -lt ($ApplyTimeoutSec * 1000)) {
        try {
            $cfgNow = Read-JsonFile (Join-Path $root 'config\mxu-MaaEnd.json')
            if ([int]$cfgNow.settings.preActionConnectDelaySec -eq 10) {
                $dNow = Get-MainDump -GuiPid $guiPid
                if ($dNow.Contains('补丁同步完成') -and $dNow.Contains('连接前等待：10 秒') -and $dNow.Contains('补丁状态：已应用（部分功能）')) { $applyOk = $true; break }
            }
        } catch { }
        Start-Sleep -Milliseconds 250
    }
    if (-not $applyOk) {
        $cd = ''
        try { $cd = Get-MainDump -GuiPid $guiPid } catch { }
        throw ("仅连接等待场景：等待应用补丁完成超时`n最近日志（尾部）：`n{0}" -f (Get-DumpLogText -Dump $cd -TailLines 30))
    }
    Add-Pass '仅连接等待场景：应用补丁完成（仅 connect-delay 生效）'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '连接前等待：10 秒', '补丁状态：已应用（部分功能）', '补丁同步完成') -TimeoutMs 20000 -Message '仅连接等待场景应用后的标签与日志'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message '仅连接等待应用结束后按钮恢复可用'
    $applyMs = [int]$applyWatch.ElapsedMilliseconds
    Write-Info ("仅连接等待场景应用完成：{0} ms" -f $applyMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $delayApplied -Phase '仅连接等待应用后'
    Assert-PermissionLabel -Phase '仅连接等待应用后'
    foreach ($lbl in @('库存转移移除强制传送', '快捷键仅 MaaEnd 前台生效', '解除启动游戏置顶限制', '兼容旧版简易制作/批量制作', '解锁滑索「始终启用」隐藏选项')) {
        Assert-True ($state.Contains('STATE|CheckBox|' + $lbl + '|Off|')) ("仅连接等待应用后：复选框 [{0}] 保持 Off" -f $lbl)
    }
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) '仅连接等待应用后：版本下拉保持 公测版'
    Assert-True ($state.Contains('STATE|Edit|10|enabled=True')) '仅连接等待应用后：连接等待输入框 = 10'
    Assert-Contains $dump '正在执行补丁动作：--version-status=beta, --connect-delay=10, --unblock-files' '仅连接等待应用日志：动作仅版本状态(跳过)+connect-delay=10+unblock'
    Assert-Contains $dump '版本状态已是「公测版」' '仅连接等待应用日志：版本状态已是公测版而跳过'
    Assert-Contains $dump '已将 MXU 连接前稳定等待设为 10 秒' '仅连接等待应用日志：连接等待写入 10 秒'
    Assert-Contains $dump '补丁同步完成。MaaEnd 进程已结束，下次启动时生效。' '仅连接等待应用日志：补丁同步完成'
    Assert-True ((-not $dump.Contains('补丁同步校验失败')) -and (-not $dump.Contains('[失败]')) -and (-not $dump.Contains('备份失败'))) '仅连接等待应用日志无失败项'
    $cfg = Read-JsonFile (Join-Path $root 'config\mxu-MaaEnd.json')
    Assert-Equal ([int]$cfg.settings.preActionConnectDelaySec) 10 '仅连接等待应用后：config delay = 10'
    Assert-True ($cfg.settings.hotkeys.globalEnabled -eq $true) '仅连接等待应用后：config globalEnabled 保持 true（未勾选快捷键）'
    Assert-True (($cfg.settings.theme -eq 'dark') -and ($cfg.settings.hotkeys.screenshot -eq 'F8') -and (@($cfg.instances).Count -eq 1) -and ($cfg.instances[0].controllerName -eq 'CloudWeb')) '仅连接等待应用后：config 其余字段（theme/screenshot/instances）保留'
    $intf = Read-JsonFile (Join-Path $root 'interface.json')
    Assert-Equal ([string]$intf.version) 'v3.6.0-beta.3' '仅连接等待应用后：版本仍为 v3.6.0-beta.3（未改版本）'
    Assert-SequenceEqual -Actual @($intf.import) -Expected $script:OriginalImports -Message '仅连接等待应用后：interface.import 未变'
    $unchanged = @{}
    foreach ($k in @($snap.Keys)) { if ($k -ne 'config\mxu-MaaEnd.json') { $unchanged[$k] = $snap[$k] } }
    Assert-JsonSnapshot -Root $root -Snapshot $unchanged -Phase '仅连接等待应用后' -What '除 config 外的 8 个严格 JSON 未改动'
    Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message '仅连接等待应用后：Zipline.json 未改动（原 JSONC 字节一致）'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '仅连接等待应用后：非缓存文件仍 11 个（无生成物）'
    $backupDir = Join-Path $root 'cache\maaend-patcher-backup'
    $backupFiles = @(Get-ChildItem -LiteralPath $backupDir -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    Assert-True ($backupFiles.Count -gt 0) '仅连接等待应用后：生成 config 备份（原始 delay 来源）'
    $badBackup = @($backupFiles | Where-Object { -not $_.EndsWith('-mxu-MaaEnd.json') })
    Assert-True ($badBackup.Count -eq 0) '仅连接等待应用后：备份仅来自 config/mxu-MaaEnd.json'
    $orderedBackups = @($backupFiles | Where-Object { $_.EndsWith('-mxu-MaaEnd.json') } | Sort-Object)
    $earliestBackup = Read-JsonFile (Join-Path $backupDir $orderedBackups[0])
    Assert-Equal ([int]$earliestBackup.settings.preActionConnectDelaySec) 12 '仅连接等待应用后：最早 config 备份保留原始 delay=12（ConnectDelayApplied 依据）'
    Assert-True ($earliestBackup.settings.hotkeys.globalEnabled -eq $true) '仅连接等待应用后：最早 config 备份 globalEnabled=true'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'cache\maaend-patcher-version.json'))) '仅连接等待应用后：未创建版本记录 meta（未改版本）'
    foreach ($rel in @('tasks\MaaEndPatcherLaunchTasks.json', 'resource\MaaEndPatcherLaunchTask.ps1', 'resource\MaaEndPatcherLaunchTask.vbs')) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root $rel))) ("  └ 未生成 {0}" -f $rel)
    }

    # N-02 修复点 2：仅 delay 改动后点“一键还原”必须出现确认框（hasApplied=ConnectDelayApplied），并成功恢复
    $restoreWatch = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-RestoreDialogFlow -GuiPid $guiPid -TimeoutMs ($RestoreTimeoutSec * 1000)
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '连接前等待：12 秒', '补丁状态：尚未应用', '一键还原完成') -TimeoutMs 20000 -Message '仅连接等待场景还原后的主窗体状态'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message '仅连接等待还原结束后按钮恢复可用'
    $restoreMs = [int]$restoreWatch.ElapsedMilliseconds
    Write-Info ("仅连接等待场景一键还原完成：{0} ms" -f $restoreMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '仅连接等待还原后'
    Assert-PermissionLabel -Phase '仅连接等待还原后'
    Assert-CleanUiState -StateText $state -Phase '仅连接等待还原后'
    Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase '仅连接等待还原后' -What '9 个严格 JSON 全部恢复（config delay 回 12）'
    Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message '仅连接等待还原后：Zipline.json 字节一致'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '仅连接等待还原后：非缓存文件清单与初始一致（11 个）'
    Assert-GeneratedAndBackupState -Root $root -Phase '仅连接等待还原后' -ExpectedBackupSuffixes @('-mxu-MaaEnd.json')
    Assert-True ((-not $dump.Contains('[失败]')) -and (-not $dump.Contains('一键还原存在失败项'))) '仅连接等待还原后：还原日志无失败项'
    Assert-Contains $dump '已一键撤销本工具补丁并清理生成文件' '仅连接等待还原后：日志记录已撤销补丁（ConnectDelayApplied/hasApplied 闭环）'
    $cfgRestored = Read-JsonFile (Join-Path $root 'config\mxu-MaaEnd.json')
    Assert-Equal ([int]$cfgRestored.settings.preActionConnectDelaySec) 12 '仅连接等待还原后：config delay 恢复 12'
    Assert-True (($cfgRestored.settings.hotkeys.globalEnabled -eq $true) -and ($cfgRestored.settings.theme -eq 'dark')) '仅连接等待还原后：config globalEnabled/theme 保持原值'

    Close-GuiMain -Proc $start.Proc
    Assert-True ($start.Proc.HasExited) '仅连接等待场景：GUI 正常退出'
    $settings = Read-JsonFile (Join-Path $local 'MaaEndPatcher\settings.json')
    Assert-Equal ([string]$settings.lastRoot) $root '仅连接等待场景：退出后 lastRoot = 临时 fixture 目录'
    $script:LastScenarioApplyMs = $applyMs
    $script:LastScenarioRestoreMs = $restoreMs
    $script:LastScenarioStartMs = 0
    Write-Info ("仅连接等待场景完成：本场景耗时 {0:0.0}s" -f $swScenario.Elapsed.TotalSeconds)
}

# 扩展场景 E：版本“不修改（保持原版本）”+ 仅传送（v0.3.0 版本下拉第 4 项）
# 选“不修改（保持原版本）”后只勾库存转移：不追加 --version-status、不校验版本、version 始终 beta.3、无版本 meta；
# 传送补丁生效 → Patched=true（版本可识别+传送+节点）→ 摘要“已是最新”；还原后全部恢复且无版本还原日志。
function Invoke-VersionKeepScenario {
    Write-Step '扩展场景 E：版本“不修改（保持原版本）”+ 仅传送（v0.3.0 第 4 个版本选项）'
    $base = Join-Path $script:TempBase 'versionkeep'
    $root = Join-Path $base 'fixture\MaaEnd'
    $local = Join-Path $base 'local'
    $script:Root = $root
    $script:LocalAppData = $local
    New-Item -ItemType Directory -Path (Join-Path $base 'fixture'), $local -Force | Out-Null
    Build-Fixture -Root $root -LocalDir $local
    $env:LOCALAPPDATA = $local
    $env:MAAEND_PATCHER_TOOL_HOME = $script:ToolHome
    Remove-Item Env:MAAEND_PATCHER_HOME -ErrorAction SilentlyContinue
    $swScenario = [System.Diagnostics.Stopwatch]::StartNew()
    $zipPath = Join-Path $root 'tasks\setting\Zipline.json'
    $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
    $origFiles = @(Get-FixtureFiles -Root $root -ExcludeCache)
    $snap = Get-CanonicalSnapshot -Root $root -RelativePaths $script:CanonicalJsonFiles
    $keepApplied = [ordered]@{
        '版本'         = '版本：v3.6.0-beta.3'
        '自动更新'     = '自动更新：未禁用（仍会自动更新）'
        '库存转移'     = '库存转移：已恢复（默认关闭）'
        '库存转移流程' = '库存转移流程：已就绪'
        '快捷键'       = '快捷键：全局'
        '启动游戏任务' = '启动游戏任务：未启用'
        '旧版制作兼容' = '旧版制作兼容：未启用'
        '滑索隐藏选项' = '滑索隐藏选项：未解锁'
        '连接前等待'   = '连接前等待：12 秒'
        '补丁状态'     = '补丁状态：已是最新'
    }
    $start = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
    $guiPid = $start.Proc.Id
    [void]$script:TrackedPids.Add($guiPid)
    Assert-True ($null -ne $start.NoticeDump -and $start.NoticeDump.Length -gt 0) '不修改版本场景：启动时出现“用户须知”并已点击确定'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '连接前等待：12 秒') -TimeoutMs 12000 -Message '不修改版本场景初始状态加载'
    $state = Get-MainState -GuiPid $guiPid
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '不修改版本初始'
    Assert-CleanUiState -StateText $state -Phase '不修改版本初始'
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) '不修改版本初始：版本下拉默认 = 公测版（普通三项行为不变）'

    # 选第 4 项“不修改（保持原版本）”
    $r = Invoke-Driver -DriverArgs @('select', $script:TitleMain, '公测版', '不修改（保持原版本）') -GuiPid $guiPid
    Write-Info ("select: {0}" -f $r)
    Assert-Contains $r 'SELECT|ok|不修改（保持原版本）|method=uia' '不修改版本场景：UIA 选择版本下拉第 4 项“不修改（保持原版本）”'
    $state = Get-MainState -GuiPid $guiPid
    Assert-True ($state.Contains('STATE|ComboBox|不修改（保持原版本）|不修改（保持原版本）|enabled=True')) '不修改版本场景：下拉当前值 = 不修改（保持原版本）'
    # 仅勾选“库存转移移除强制传送”，其余不动
    $r = Invoke-Driver -DriverArgs @('toggle', $script:TitleMain, '库存转移移除强制传送', 'on') -GuiPid $guiPid
    Write-Info ("toggle: {0}" -f $r)
    Assert-Contains $r 'TOGGLE|ok|库存转移移除强制传送|Off->On|method=uia' '不修改版本场景：UIA 仅勾选“库存转移移除强制传送”'
    $state = Get-MainState -GuiPid $guiPid
    Assert-True ($state.Contains('STATE|CheckBox|库存转移移除强制传送|On|')) '不修改版本操作后：库存转移复选框 = On'
    foreach ($lbl in @('快捷键仅 MaaEnd 前台生效', '解除启动游戏置顶限制', '兼容旧版简易制作/批量制作', '解锁滑索「始终启用」隐藏选项')) {
        Assert-True ($state.Contains('STATE|CheckBox|' + $lbl + '|Off|')) ("不修改版本操作后：复选框 [{0}] 保持 Off" -f $lbl)
    }
    Assert-True ($state.Contains('STATE|ComboBox|不修改（保持原版本）|不修改（保持原版本）|enabled=True')) '不修改版本操作后：版本下拉仍为 不修改（保持原版本）'
    Assert-True ($state.Contains('STATE|Edit|12|enabled=True')) '不修改版本操作后：连接等待保持 12'

    $applyWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '应用补丁') -GuiPid $guiPid
    Write-Info ("apply click: {0}" -f $r)
    Assert-Contains $r 'CLICKED|应用补丁' '不修改版本场景：点击“应用补丁”'
    $applyOk = $false
    $waitSw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($waitSw.ElapsedMilliseconds -lt ($ApplyTimeoutSec * 1000)) {
        $intfNow = $null
        try {
            $intfNow = Read-JsonFile (Join-Path $root 'interface.json')
            $itemNow = Read-JsonFile (Join-Path $root 'tasks\ItemTransfer.json')
            $nodesNow = Read-JsonFile (Join-Path $root 'resource\pipeline\nodes.json')
        } catch { }
        if ($null -ne $intfNow) {
            if ([string]$intfNow.version -ne 'v3.6.0-beta.3') {
                throw ("不修改版本场景：interface.version 被意外改为 [{0}]（应保持 v3.6.0-beta.3）" -f $intfNow.version)
            }
            try {
                if ((@($itemNow.task[0].option) -contains 'AutoTeleport') -and (@($nodesNow.ItemTransfer.next) -contains 'ItemTransferInBackpack')) {
                    $dNow = Get-MainDump -GuiPid $guiPid
                    if ($dNow.Contains('补丁同步完成') -and $dNow.Contains('补丁状态：已是最新') -and $dNow.Contains('版本状态：不修改（保持原版本），跳过版本切换与版本校验。')) { $applyOk = $true; break }
                }
            } catch { }
        }
        Start-Sleep -Milliseconds 250
    }
    if (-not $applyOk) {
        $cd = ''
        try { $cd = Get-MainDump -GuiPid $guiPid } catch { }
        throw ("不修改版本场景：等待应用补丁完成超时`n最近日志（尾部）：`n{0}" -f (Get-DumpLogText -Dump $cd -TailLines 30))
    }
    Add-Pass '不修改版本场景：应用补丁完成（仅传送生效，版本保持 beta.3）'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '库存转移：已恢复（默认关闭）', '库存转移流程：已就绪', '补丁状态：已是最新', '版本状态：不修改（保持原版本），跳过版本切换与版本校验。', '补丁同步完成') -TimeoutMs 20000 -Message '不修改版本场景应用后的标签与日志'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message '不修改版本应用结束后按钮恢复可用'
    $applyMs = [int]$applyWatch.ElapsedMilliseconds
    Write-Info ("不修改版本场景应用完成：{0} ms" -f $applyMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $keepApplied -Phase '不修改版本应用后'
    Assert-PermissionLabel -Phase '不修改版本应用后'
    Assert-True ($state.Contains('STATE|CheckBox|库存转移移除强制传送|On|')) '不修改版本应用后：库存转移复选框 = On'
    foreach ($lbl in @('快捷键仅 MaaEnd 前台生效', '解除启动游戏置顶限制', '兼容旧版简易制作/批量制作', '解锁滑索「始终启用」隐藏选项')) {
        Assert-True ($state.Contains('STATE|CheckBox|' + $lbl + '|Off|')) ("不修改版本应用后：复选框 [{0}] 保持 Off" -f $lbl)
    }
    Assert-True ($state.Contains('STATE|ComboBox|公测版|公测版|enabled=True')) '不修改版本应用后：下拉刷新回当前版本标签 公测版（不保持“不修改”选中）'
    Assert-True ($state.Contains('STATE|Edit|12|enabled=True')) '不修改版本应用后：连接等待保持 12'
    Assert-Contains $dump '正在执行补丁动作：--teleport, --unblock-files' '不修改版本应用日志：动作仅 --teleport, --unblock-files（无 --version-status）'
    Assert-True (-not $dump.Contains('--version-status')) '不修改版本应用日志：完全不出现 --version-status'
    Assert-Contains $dump '版本状态：不修改（保持原版本），跳过版本切换与版本校验。' '不修改版本应用日志：明确记录跳过版本切换与版本校验'
    Assert-Contains $dump '补丁同步完成。MaaEnd 进程已结束，下次启动时生效。' '不修改版本应用日志：补丁同步完成'
    Assert-True ((-not $dump.Contains('补丁同步校验失败')) -and (-not $dump.Contains('[失败]')) -and (-not $dump.Contains('备份失败'))) '不修改版本应用日志无失败项'

    # 文件：interface 完全未改（version 与 imports 均原样）；传送补丁生效；无版本 meta
    $intf = Read-JsonFile (Join-Path $root 'interface.json')
    Assert-Equal ([string]$intf.version) 'v3.6.0-beta.3' '不修改版本应用后：interface.version 仍为 v3.6.0-beta.3'
    Assert-SequenceEqual -Actual @($intf.import) -Expected $script:OriginalImports -Message '不修改版本应用后：interface.import 未变（未追加任务导入）'
    $item = Read-JsonFile (Join-Path $root 'tasks\ItemTransfer.json')
    Assert-True (@($item.task[0].option) -contains 'AutoTeleport') '不修改版本应用后：ItemTransfer.task[0].option 含 AutoTeleport'
    Assert-True (($null -ne $item.option.AutoTeleport) -and ($item.option.AutoTeleport.type -eq 'switch') -and ($item.option.AutoTeleport.default_case -eq 'No')) '不修改版本应用后：ItemTransfer 新增 AutoTeleport switch（默认 No）'
    Assert-True (@($item.task[0].option) -contains 'WhatToTransfer') '不修改版本应用后：ItemTransfer 保留原 WhatToTransfer 选项'
    $nodes = Read-JsonFile (Join-Path $root 'resource\pipeline\nodes.json')
    Assert-True (@($nodes.ItemTransfer.next) -contains 'ItemTransferInBackpack') '不修改版本应用后：nodes.ItemTransfer.next 插入 ItemTransferInBackpack'
    $patcherNodes = @($nodes.PSObject.Properties | Where-Object { $_.Name -like 'MaaEndPatcher*' })
    Assert-Equal $patcherNodes.Count 0 '不修改版本应用后：未启用 launch-order，nodes 无 MaaEndPatcher* 节点'
    $unchanged = @{}
    foreach ($k in @($snap.Keys)) { if ($k -ne 'tasks\ItemTransfer.json' -and $k -ne 'resource\pipeline\nodes.json') { $unchanged[$k] = $snap[$k] } }
    Assert-JsonSnapshot -Root $root -Snapshot $unchanged -Phase '不修改版本应用后' -What '除 ItemTransfer/nodes 外的 7 个严格 JSON 未改动（含 interface.json 整份）'
    Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message '不修改版本应用后：Zipline.json 未改动（原 JSONC 字节一致）'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '不修改版本应用后：非缓存文件仍 11 个（无生成物）'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'cache\maaend-patcher-version.json'))) '不修改版本应用后：无版本记录 meta（从未执行版本切换）'
    foreach ($rel in @('tasks\MaaEndPatcherLaunchTasks.json', 'resource\MaaEndPatcherLaunchTask.ps1', 'resource\MaaEndPatcherLaunchTask.vbs')) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root $rel))) ("  └ 未生成 {0}" -f $rel)
    }
    $backupDir = Join-Path $root 'cache\maaend-patcher-backup'
    $backupFiles = @(Get-ChildItem -LiteralPath $backupDir -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    Assert-True ($backupFiles.Count -gt 0) '不修改版本应用后：生成 ItemTransfer/nodes 备份'
    $badBackup = @($backupFiles | Where-Object { -not ($_.EndsWith('-ItemTransfer.json') -or $_.EndsWith('-nodes.json')) })
    Assert-True ($badBackup.Count -eq 0) '不修改版本应用后：备份仅来自 ItemTransfer.json / nodes.json（无 interface 备份/无版本 meta 来源）'
    Assert-True (@($backupFiles | Where-Object { $_.EndsWith('-ItemTransfer.json') }).Count -gt 0) '  └ 备份包含 ItemTransfer.json'
    Assert-True (@($backupFiles | Where-Object { $_.EndsWith('-nodes.json') }).Count -gt 0) '  └ 备份包含 nodes.json'
    Assert-True (@($backupFiles | Where-Object { $_.EndsWith('-interface.json') }).Count -eq 0) '  └ 无 interface.json 备份（未改版本/interface）'

    # 一键还原：恢复初始，且日志无“已恢复初始版本状态”或版本切换
    $restoreWatch = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-RestoreDialogFlow -GuiPid $guiPid -TimeoutMs ($RestoreTimeoutSec * 1000)
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '库存转移：未恢复（强制传送）', '连接前等待：12 秒', '一键还原完成') -TimeoutMs 20000 -Message '不修改版本场景还原后的主窗体状态'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message '不修改版本还原结束后按钮恢复可用'
    $restoreMs = [int]$restoreWatch.ElapsedMilliseconds
    Write-Info ("不修改版本场景一键还原完成：{0} ms" -f $restoreMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '不修改版本还原后'
    Assert-PermissionLabel -Phase '不修改版本还原后'
    Assert-CleanUiState -StateText $state -Phase '不修改版本还原后'
    Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase '不修改版本还原后' -What '9 个严格 JSON 全部恢复'
    Assert-RawFileHash -Path $zipPath -ExpectedHash $zipHash -Message '不修改版本还原后：Zipline.json 字节一致'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '不修改版本还原后：非缓存文件清单与初始一致（11 个）'
    Assert-GeneratedAndBackupState -Root $root -Phase '不修改版本还原后' -ExpectedBackupSuffixes @('-ItemTransfer.json', '-nodes.json')
    Assert-True ((-not $dump.Contains('[失败]')) -and (-not $dump.Contains('一键还原存在失败项'))) '不修改版本还原后：还原日志无失败项'
    Assert-Contains $dump '已一键撤销本工具补丁并清理生成文件' '不修改版本还原后：日志记录已撤销补丁'
    Assert-True (-not $dump.Contains('已恢复初始版本状态')) '不修改版本还原后：日志无版本恢复动作（版本从未改动，无 meta）'

    Close-GuiMain -Proc $start.Proc
    Assert-True ($start.Proc.HasExited) '不修改版本场景：GUI 正常退出'
    $settings = Read-JsonFile (Join-Path $local 'MaaEndPatcher\settings.json')
    Assert-Equal ([string]$settings.lastRoot) $root '不修改版本场景：退出后 lastRoot = 临时 fixture 目录'
    Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase '不修改版本场景退出后' -What '9 个严格 JSON 仍与初始快照一致'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message '不修改版本场景退出后：非缓存文件仍 11 个'
    $script:LastScenarioApplyMs = $applyMs
    $script:LastScenarioRestoreMs = $restoreMs
    $script:LastScenarioStartMs = 0
    Write-Info ("不修改版本场景完成：本场景耗时 {0:0.0}s" -f $swScenario.Elapsed.TotalSeconds)
}

# 扩展场景 F：v0.3.0 新 UI / CDK 显式授权 / 持久日志 / 事件驱动网络 / Node 运行时标签（只读断言，不点危险按钮）
# 绝不点击“全局安装 Node.js”/缓存限制按钮（避免写真实用户 PATH / ACL）；CDK 为纯测试值 TEST-CDK-E2E，
# 仅预置在临时 LOCALAPPDATA settings；只点读取/清除 CDK 的确认框（是/否），断言日志不含 CDK 明文。
function Invoke-V030UiScenario {
    Write-Step '扩展场景 F：v0.3.0 新 UI / CDK 显式授权 / 持久日志 / 事件驱动网络 / Node 标签'
    $base = Join-Path $script:TempBase 'v030ui'
    $root = Join-Path $base 'fixture\MaaEnd'
    $local = Join-Path $base 'local'
    $script:Root = $root
    $script:LocalAppData = $local
    New-Item -ItemType Directory -Path (Join-Path $base 'fixture'), $local -Force | Out-Null
    Build-Fixture -Root $root -LocalDir $local
    $env:LOCALAPPDATA = $local
    $env:MAAEND_PATCHER_TOOL_HOME = $script:ToolHome
    Remove-Item Env:MAAEND_PATCHER_HOME -ErrorAction SilentlyContinue
    $swScenario = [System.Diagnostics.Stopwatch]::StartNew()
    $cdkPlain = 'TEST-CDK-E2E'
    $cdkTyped = 'TEST-CDK-TYPED'
    $keyMaterial = 'MXU-CDK-MaaEnd'
    $enc = ConvertTo-TestObfuscatedSecret -PlainText $cdkPlain -KeyMaterial $keyMaterial
    # 预置测试用 saved CDK（仅临时 LOCALAPPDATA settings；绝不触碰真实用户目录/真实 CDK）
    Write-JsonFile -Path (Join-Path $local 'MaaEndPatcher\settings.json') -Value ([ordered]@{
        lastRoot                 = $root
        mirrorChyanCdkProject    = 'MaaEnd'
        mirrorChyanCdkEncrypted  = $enc
    })
    $guiLogPath = Join-Path $local 'MaaEndPatcher\logs\gui.log'
    $mxuConfigPath = Join-Path $root 'config\mxu-MaaEnd.json'
    $mxuHash = (Get-FileHash -LiteralPath $mxuConfigPath -Algorithm SHA256).Hash
    $origFiles = @(Get-FixtureFiles -Root $root -ExcludeCache)
    $snap = Get-CanonicalSnapshot -Root $root -RelativePaths $script:CanonicalJsonFiles
    $settingsPath = Join-Path $local 'MaaEndPatcher\settings.json'
    $nodeVer = ([string](Get-Item -LiteralPath (Join-Path $script:ToolHome 'runtime\node.exe')).VersionInfo.ProductVersion).Trim()
    if ($nodeVer -notmatch '^v') { $nodeVer = 'v' + $nodeVer }
    $expectedNodeLabel = 'Node.js 运行时：完整包内置 ' + $nodeVer

    $start = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
    $guiPid = $start.Proc.Id
    [void]$script:TrackedPids.Add($guiPid)
    Assert-True ($null -ne $start.NoticeDump -and $start.NoticeDump.Length -gt 0) 'v0.3.0 场景：启动时出现“用户须知”并已点击确定'
    Assert-Contains $start.NoticeDump '限制缓存写入（实验性' 'v0.3.0 用户须知更新：包含缓存限制/不保证流量消耗说明'
    Assert-Contains $start.NoticeDump '不能保证阻止流量消耗' 'v0.3.0 用户须知更新：明确不保证阻止流量消耗'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '连接前等待：12 秒', '日志文件：') -TimeoutMs 12000 -Message 'v0.3.0 场景初始状态加载'
    $state = Get-MainState -GuiPid $guiPid
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase 'v0.3.0 初始'
    Assert-CleanUiState -StateText $state -Phase 'v0.3.0 初始'
    $uiLog = Get-DumpLogText -Dump $dump -TailLines 500
    Assert-True (Test-Path -LiteralPath $guiLogPath -PathType Leaf) 'v0.3.0 持久日志：临时 LOCALAPPDATA\MaaEndPatcher\logs\gui.log 已生成'
    $persisted = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-True (-not [string]::IsNullOrWhiteSpace($persisted)) 'v0.3.0 持久日志：gui.log 非空'
    Assert-True ([regex]::IsMatch($persisted, '\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] ')) 'v0.3.0 持久日志：每行含 [yyyy-MM-dd HH:mm:ss] 时间戳'
    Assert-Contains $uiLog ('日志文件：' + $guiLogPath) 'v0.3.0 启动日志（界面）：含“日志文件：<临时 LOCALAPPDATA 路径>”'
    Assert-Contains $persisted ('日志文件：' + $guiLogPath) 'v0.3.0 启动日志（持久）：含“日志文件：<路径>”'
    Assert-Contains $uiLog 'MaaEnd 补丁管理工具已启动。' 'v0.3.0 启动日志：含已启动记录'
    Assert-Contains $persisted 'MaaEnd 补丁管理工具已启动。' 'v0.3.0 持久日志：含启动记录'
    Assert-Contains $persisted '已恢复上次使用的 MaaEnd 目录：' 'v0.3.0 持久日志：含记住目录恢复记录'

    # 事件驱动网络（无 60 秒定时器/无“自动阻止”旧日志）
    Assert-Contains $uiLog '计费网络检测已启用事件触发' 'v0.3.0 事件网络：启动日志含“计费网络检测已启用事件触发”'
    Assert-Contains $uiLog '无周期轮询' 'v0.3.0 事件网络：启动日志含“无周期轮询”'
    Assert-Contains $persisted '700ms 单次去抖' 'v0.3.0 事件网络：持久日志记录 700ms 单次去抖'
    Assert-True ((-not $uiLog.Contains('每 60 秒')) -and (-not $persisted.Contains('每 60 秒'))) 'v0.3.0 事件网络：日志不含“每 60 秒”'
    Assert-True ((-not $uiLog.Contains('自动阻止计费网络下载已启用')) -and (-not $persisted.Contains('自动阻止计费网络下载已启用'))) 'v0.3.0 事件网络：不含旧“自动阻止计费网络下载已启用”日志'
    Assert-True ((-not $uiLog.Contains('检测周期')) -and (-not $state.Contains('检测周期'))) 'v0.3.0 事件网络：已无“检测周期”输入框/文案'
    Assert-True ((-not $state.Contains('STATE|CheckBox|自动阻止计费网络下载|')) -and (-not $state.Contains('STATE|Edit|60|enabled=True'))) 'v0.3.0 事件网络：旧自动阻止复选框/60 秒周期控件不存在'

    # 新按钮/重命名/Node 标签；不点击 Node 安装/缓存限制/打开类按钮
    foreach ($btn in @('限制缓存写入（实验性）', '恢复缓存写入', '解除文件阻止标记', '重新检测网络', '打开 MaaEnd 目录', '打开日志', '读取已保存 CDK（需确认）', '清除本工具保存的 CDK')) {
        Assert-True ($state.Contains('STATE|Button|' + $btn + '|')) ("v0.3.0 新 UI：按钮 [{0}] 存在" -f $btn)
    }
    foreach ($oldBtn in @('禁止下载更新包', '恢复允许下载更新包', '打开目录')) {
        Assert-True (-not $state.Contains('STATE|Button|' + $oldBtn + '||')) ("v0.3.0 新 UI：旧按钮 [{0}] 已不存在" -f $oldBtn)
    }
    Assert-True ($state.Contains('STATE|CheckBox|计费网络时限制缓存写入（实验性，默认关闭）|Off|')) 'v0.3.0 新 UI：缓存自动限制复选框默认 Off（不点击）'
    Assert-True ($state.Contains('STATE|CheckBox|记住 CDK（混淆保存）|Off|')) 'v0.3.0 CDK：记住 CDK 复选框默认 Off'
    Assert-True ($dump.Contains($expectedNodeLabel)) ("v0.3.0 Node 行：完整包标签 [{0}]" -f $expectedNodeLabel)
    Assert-True (-not $dump.Contains('Node.js 运行时：未安装（精简包）')) 'v0.3.0 Node 行：不是精简包标签'
    Assert-True ($state.Contains('STATE|Button|全局安装 Node.js（使用内置版本）||enabled=True')) 'v0.3.0 Node 行：完整包按钮“全局安装 Node.js（使用内置版本）”存在（未点击，不写真实 PATH）'
    Assert-True (-not $state.Contains('STATE|Button|一键安装 Node.js 依赖（官方下载）|')) 'v0.3.0 Node 行：无精简包下载按钮'
    $comboItems = Invoke-Driver -DriverArgs @('combo-items', $script:TitleMain) -GuiPid $guiPid
    Write-Info 'combo-items:'
    Write-Host $comboItems
    Assert-Contains $comboItems 'COMBO_ITEMS|公测版|正式版 / 公测版 / 调试版 / 不修改（保持原版本）' 'v0.3.0：版本下拉恰好 4 项（正式版/公测版/调试版/不修改（保持原版本））'
    Assert-Contains $comboItems 'COMBO_ITEMS|正式版|正式版 / 公测版' 'v0.3.0：更新频道下拉仅 2 项（正式版/公测版，无 自动）'
    Assert-Contains $comboItems 'COMBO_ITEMS|自动|自动 / GitHub / MaaEnd 官网 / Mirror酱（CDK）' 'v0.3.0：更新方式（来源）仍有 自动/GitHub/MaaEnd 官网/Mirror酱（CDK）'
    $comboLines = @($state -split "`r?`n" | Where-Object { $_.StartsWith('STATE|ComboBox|') })
    Assert-Equal $comboLines.Count 3 'v0.3.0：界面共 3 个下拉（版本/频道/来源）'
    Assert-Equal (@($comboLines | Where-Object { $_ -like 'STATE|ComboBox|自动|自动|*' }).Count) 1 'v0.3.0：仅更新方式（来源）为 自动，频道不是 自动'

    # CDK：启动不自动读取/填入；输入框为空；日志无自动填充记录、无测试 CDK 明文
    Assert-True ($state.Contains('STATE|Edit||enabled=True')) 'v0.3.0 CDK：启动后 CDK 输入框为空'
    Assert-True (-not $state.Contains($cdkPlain)) 'v0.3.0 CDK：启动后输入框未自动填入预置保存的 CDK'
    Assert-True ((-not $uiLog.Contains('已从 MXU 配置读取并解密')) -and (-not $uiLog.Contains('自动填入')) -and (-not $uiLog.Contains('已载入本工具保存的 CDK'))) 'v0.3.0 CDK：启动日志无自动读取/自动填入记录'
    Assert-True (-not $uiLog.Contains($cdkPlain)) 'v0.3.0 CDK：界面日志无 CDK 明文'
    Assert-True (-not $persisted.Contains($cdkPlain)) 'v0.3.0 CDK：持久日志无 CDK 明文'
    $seedSettings = Read-JsonFile $settingsPath
    Assert-Equal ([string]$seedSettings.mirrorChyanCdkEncrypted) $enc 'v0.3.0 CDK：预置 saved CDK 仍保留在临时 settings（混淆值）'
    Assert-Equal ([string]$seedSettings.mirrorChyanCdkProject) 'MaaEnd' 'v0.3.0 CDK：预置 saved CDK project 仍保留'
    Assert-RawFileHash -Path $mxuConfigPath -ExpectedHash $mxuHash -Message 'v0.3.0 CDK：MXU 配置未被自动读取流程修改'

    # 读取 CDK：先点“否”取消 → 不填入；再点“是”确认 → 填入；日志仅确认记录，不含明文
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '读取已保存 CDK（需确认）') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|读取已保存 CDK（需确认）' 'v0.3.0 CDK：点击“读取已保存 CDK（需确认）”按钮'
    $readConfirm = Wait-DialogDump -Title '读取已保存 CDK（需确认）' -GuiPid $guiPid -Needle '将从该目录的 MXU 配置' -TimeoutMs 8000
    Assert-Contains $readConfirm '读取结果不会写入日志' 'v0.3.0 CDK：读取确认框说明读取结果不写入日志'
    Assert-True ($readConfirm.Contains('是(&Y)') -and $readConfirm.Contains('否(&N)')) 'v0.3.0 CDK：读取确认框提供 是(&Y)/否(&N)'
    $r = Invoke-Driver -DriverArgs @('click', '读取已保存 CDK（需确认）', '否(&N)') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|否(&N)' 'v0.3.0 CDK：读取确认框点“否(&N)”取消'
    $gone = Invoke-Driver -DriverArgs @('wait-gone', '读取已保存 CDK（需确认）', '5000') -GuiPid $guiPid
    Assert-Contains $gone 'GONE|读取已保存 CDK（需确认）' 'v0.3.0 CDK：读取确认框关闭'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Edit||enabled=True') -TimeoutMs 5000 -Message 'v0.3.0 CDK：取消读取后输入框保持为空'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('用户取消读取已保存 CDK。') -TimeoutMs 6000 -Message 'v0.3.0 CDK：取消读取日志'
    Assert-Contains $dump '用户取消读取已保存 CDK。' 'v0.3.0 CDK：取消读取后日志记录用户取消'
    Assert-True (-not $state.Contains($cdkPlain)) 'v0.3.0 CDK：取消读取后输入框仍未填入'
    Assert-RawFileHash -Path $mxuConfigPath -ExpectedHash $mxuHash -Message 'v0.3.0 CDK：取消读取后 MXU 配置不变'

    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '读取已保存 CDK（需确认）') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|读取已保存 CDK（需确认）' 'v0.3.0 CDK：再次点击“读取已保存 CDK（需确认）”'
    $readConfirm = Wait-DialogDump -Title '读取已保存 CDK（需确认）' -GuiPid $guiPid -Needle '将从该目录的 MXU 配置' -TimeoutMs 8000
    $r = Invoke-Driver -DriverArgs @('click', '读取已保存 CDK（需确认）', '是(&Y)') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|是(&Y)' 'v0.3.0 CDK：读取确认框点“是(&Y)”确认'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Edit|' + $cdkPlain + '|enabled=True') -TimeoutMs 8000 -Message 'v0.3.0 CDK：确认读取后输入框填入 saved CDK'
    Assert-True ($state.Contains('STATE|Edit|' + $cdkPlain + '|enabled=True')) 'v0.3.0 CDK：经确认后 CDK 输入框 = 预置 saved CDK'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('经用户确认已从 MXU/本工具设置读取 CDK（不写入日志）。') -TimeoutMs 6000 -Message 'v0.3.0 CDK：读取成功日志'
    $uiLog = Get-DumpLogText -Dump $dump -TailLines 500
    $persisted = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-Contains $uiLog '经用户确认已从 MXU/本工具设置读取 CDK（不写入日志）。' 'v0.3.0 CDK：界面日志仅记录经确认读取（不写值）'
    Assert-Contains $persisted '经用户确认已从 MXU/本工具设置读取 CDK（不写入日志）。' 'v0.3.0 CDK：持久日志同样仅记录经确认读取'
    Assert-True (-not $uiLog.Contains($cdkPlain)) 'v0.3.0 CDK：读取后界面日志仍不含 CDK 明文'
    Assert-True (-not $persisted.Contains($cdkPlain)) 'v0.3.0 CDK：读取后持久日志仍不含 CDK 明文'
    $settingsAfterRead = Read-JsonFile $settingsPath
    Assert-Equal ([string]$settingsAfterRead.mirrorChyanCdkEncrypted) $enc 'v0.3.0 CDK：读取不改变临时 settings 中的 saved CDK'
    Assert-RawFileHash -Path $mxuConfigPath -ExpectedHash $mxuHash -Message 'v0.3.0 CDK：读取不修改 MXU 配置'

    # 清除 CDK：先取消（不清），再确认（清 settings 键 + 清空输入，不改 MXU）
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '清除本工具保存的 CDK') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|清除本工具保存的 CDK' 'v0.3.0 CDK：点击“清除本工具保存的 CDK”按钮'
    $clearConfirm = Wait-DialogDump -Title '清除本工具保存的 CDK' -GuiPid $guiPid -Needle '不会修改 MXU 配置文件' -TimeoutMs 8000
    Assert-Contains $clearConfirm '不会修改 MXU 配置文件' 'v0.3.0 CDK：清除确认框说明不修改 MXU 配置文件'
    Assert-Contains $clearConfirm '不会删除 MXU 中保存的 CDK' 'v0.3.0 CDK：清除确认框说明不删除 MXU 中 CDK'
    Assert-True ($clearConfirm.Contains('是(&Y)') -and $clearConfirm.Contains('否(&N)')) 'v0.3.0 CDK：清除确认框提供 是(&Y)/否(&N)'
    $r = Invoke-Driver -DriverArgs @('click', '清除本工具保存的 CDK', '否(&N)') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|否(&N)' 'v0.3.0 CDK：清除确认框点“否(&N)”取消'
    $gone = Invoke-Driver -DriverArgs @('wait-gone', '清除本工具保存的 CDK', '5000') -GuiPid $guiPid
    Assert-Contains $gone 'GONE|清除本工具保存的 CDK' 'v0.3.0 CDK：清除确认框关闭'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Edit|' + $cdkPlain + '|enabled=True') -TimeoutMs 5000 -Message 'v0.3.0 CDK：取消清除后输入框仍保留 CDK'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('用户取消清除本工具保存的 CDK。') -TimeoutMs 6000 -Message 'v0.3.0 CDK：取消清除日志'
    Assert-Contains $dump '用户取消清除本工具保存的 CDK。' 'v0.3.0 CDK：取消清除后日志记录用户取消'
    $settingsAfterCancel = Read-JsonFile $settingsPath
    Assert-Equal ([string]$settingsAfterCancel.mirrorChyanCdkEncrypted) $enc 'v0.3.0 CDK：取消清除后 settings 中 saved CDK 仍在'

    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '清除本工具保存的 CDK') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|清除本工具保存的 CDK' 'v0.3.0 CDK：再次点击“清除本工具保存的 CDK”'
    $clearConfirm = Wait-DialogDump -Title '清除本工具保存的 CDK' -GuiPid $guiPid -Needle '不会修改 MXU 配置文件' -TimeoutMs 8000
    $r = Invoke-Driver -DriverArgs @('click', '清除本工具保存的 CDK', '是(&Y)') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|是(&Y)' 'v0.3.0 CDK：清除确认框点“是(&Y)”确认'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Edit||enabled=True') -TimeoutMs 8000 -Message 'v0.3.0 CDK：确认清除后输入框清空'
    Assert-True (-not $state.Contains('STATE|Edit|' + $cdkPlain + '|')) 'v0.3.0 CDK：清除后输入框不再含 saved CDK'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('已清除本工具保存的 CDK（未修改 MXU 配置）。') -TimeoutMs 6000 -Message 'v0.3.0 CDK：清除成功日志'
    $uiLog = Get-DumpLogText -Dump $dump -TailLines 500
    $persisted = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-Contains $uiLog '已清除本工具保存的 CDK（未修改 MXU 配置）。' 'v0.3.0 CDK：界面日志记录已清除且未改 MXU'
    Assert-Contains $persisted '已清除本工具保存的 CDK（未修改 MXU 配置）。' 'v0.3.0 CDK：持久日志记录已清除且未改 MXU'
    $settingsAfterClear = Read-JsonFile $settingsPath
    $settingProps = @($settingsAfterClear.PSObject.Properties | ForEach-Object { $_.Name })
    Assert-True ($settingProps -notcontains 'mirrorChyanCdkEncrypted') 'v0.3.0 CDK：清除后临时 settings 无 mirrorChyanCdkEncrypted 键'
    Assert-True ($settingProps -notcontains 'mirrorChyanCdkProject') 'v0.3.0 CDK：清除后临时 settings 无 mirrorChyanCdkProject 键'
    Assert-Equal ([string]$settingsAfterClear.lastRoot) $root 'v0.3.0 CDK：清除仅移除 CDK 键，settings.lastRoot 保留'
    Assert-RawFileHash -Path $mxuConfigPath -ExpectedHash $mxuHash -Message 'v0.3.0 CDK：清除不修改 MXU 配置文件（字节一致）'
    Assert-True (-not $uiLog.Contains($cdkPlain)) 'v0.3.0 CDK：清除后界面日志不含 CDK 明文'
    Assert-True (-not $persisted.Contains($cdkPlain)) 'v0.3.0 CDK：清除后持久日志不含 CDK 明文'

    # 清除后再点读取：先确认，再提示“未找到已保存的 CDK”
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '读取已保存 CDK（需确认）') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|读取已保存 CDK（需确认）' 'v0.3.0 CDK：清除后再次点击读取'
    $readConfirm = Wait-DialogDump -Title '读取已保存 CDK（需确认）' -GuiPid $guiPid -Needle '将从该目录的 MXU 配置' -TimeoutMs 8000
    $r = Invoke-Driver -DriverArgs @('click', '读取已保存 CDK（需确认）', '是(&Y)') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|是(&Y)' 'v0.3.0 CDK：清除后读取确认框点“是(&Y)”'
    $notFound = Wait-DialogDump -Title '读取已保存 CDK' -GuiPid $guiPid -Needle '未找到已保存的 CDK' -TimeoutMs 8000
    Assert-Contains $notFound '未找到已保存的 CDK' 'v0.3.0 CDK：无 saved CDK 时提示“未找到已保存的 CDK”'
    Assert-Contains $notFound '请手动填写' 'v0.3.0 CDK：无 saved CDK 提示手动填写'
    $r = Invoke-Driver -DriverArgs @('click', '读取已保存 CDK', '确定') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|确定' 'v0.3.0 CDK：关闭“未找到已保存的 CDK”提示'
    $gone = Invoke-Driver -DriverArgs @('wait-gone', '读取已保存 CDK', '5000') -GuiPid $guiPid
    Assert-Contains $gone 'GONE|读取已保存 CDK' 'v0.3.0 CDK：“未找到已保存的 CDK”提示框关闭'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('未找到已保存的 CDK（MXU 配置与本工具设置均无可用记录）。') -TimeoutMs 6000 -Message 'v0.3.0 CDK：未找到保存的 CDK 日志'
    Assert-Contains $dump '未找到已保存的 CDK（MXU 配置与本工具设置均无可用记录）。' 'v0.3.0 CDK：日志记录未找到已保存的 CDK'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Edit||enabled=True') -TimeoutMs 5000 -Message 'v0.3.0 CDK：未找到时输入框保持为空'
    Assert-True (-not $state.Contains($cdkTyped)) 'v0.3.0 CDK：未找到时未填入任何值'

    # 不勾“记住 CDK”时手动输入 CDK：不保存、不写日志、不自动填充；刷新后仍保留输入，重启后为空
    Assert-True ($state.Contains('STATE|CheckBox|记住 CDK（混淆保存）|Off|')) 'v0.3.0 CDK：输入前“记住 CDK”保持 Off'
    $r = Invoke-Driver -DriverArgs @('set-edit', $script:TitleMain, '__EMPTY__', $cdkTyped) -GuiPid $guiPid
    Write-Info ("set-edit cdk: {0}" -f $r)
    Assert-Contains $r ('SET_EDIT|ok|' + $cdkTyped + '|method=uia') 'v0.3.0 CDK：UIA 手动输入测试 CDK（不勾记住）'
    $state = Get-MainState -GuiPid $guiPid
    Assert-True ($state.Contains('STATE|Edit|' + $cdkTyped + '|enabled=True')) 'v0.3.0 CDK：输入框显示手动输入的测试 CDK'
    Assert-True ($state.Contains('STATE|CheckBox|记住 CDK（混淆保存）|Off|')) 'v0.3.0 CDK：记住 CDK 仍为 Off'
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '刷新状态') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|刷新状态' 'v0.3.0 CDK：点击“刷新状态”'
    Start-Sleep -Milliseconds 600
    $state = Get-MainState -GuiPid $guiPid
    Assert-True ($state.Contains('STATE|Edit|' + $cdkTyped + '|enabled=True')) 'v0.3.0 CDK：同目录刷新不自动清空/不自动读取 CDK 输入'
    $settingsAfterType = Read-JsonFile $settingsPath
    $settingProps2 = @($settingsAfterType.PSObject.Properties | ForEach-Object { $_.Name })
    Assert-True ($settingProps2 -notcontains 'mirrorChyanCdkEncrypted') 'v0.3.0 CDK：不勾记住时输入 CDK 后 settings 无 CDK 加密键（不保存）'
    Assert-True ($settingProps2 -notcontains 'mirrorChyanCdkProject') 'v0.3.0 CDK：不勾记住时输入 CDK 后 settings 无 CDK project 键'
    $dump = Get-MainDump -GuiPid $guiPid
    $uiLog = Get-DumpLogText -Dump $dump -TailLines 500
    $persisted = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-True (-not $uiLog.Contains($cdkTyped)) 'v0.3.0 CDK：手动输入值不写入界面日志'
    Assert-True (-not $persisted.Contains($cdkTyped)) 'v0.3.0 CDK：手动输入值不写入持久日志'
    Assert-True (-not $persisted.Contains($cdkPlain)) 'v0.3.0 CDK：持久日志始终无任何 CDK 明文'
    Assert-RawFileHash -Path $mxuConfigPath -ExpectedHash $mxuHash -Message 'v0.3.0 CDK：手动输入不修改 MXU 配置'

    # PowerShell 调用栈绝不进入日志
    foreach ($marker in @('powershell.exe', '所在位置', 'CategoryInfo')) {
        Assert-True (-not $uiLog.Contains($marker)) ("v0.3.0 日志：界面日志不含 PowerShell 调用栈标记 [{0}]" -f $marker)
        Assert-True (-not $persisted.Contains($marker)) ("v0.3.0 日志：持久日志不含 PowerShell 调用栈标记 [{0}]" -f $marker)
    }

    # 关闭 GUI（未勾记住的手动 CDK 不落盘）；重启后 CDK 输入框为空，持久日志保留两次启动记录
    Close-GuiMain -Proc $start.Proc
    Assert-True ($start.Proc.HasExited) 'v0.3.0 场景：第 1 个 GUI 正常退出'
    $settingsAtClose = Read-JsonFile $settingsPath
    $settingProps3 = @($settingsAtClose.PSObject.Properties | ForEach-Object { $_.Name })
    Assert-True (($settingProps3 -notcontains 'mirrorChyanCdkEncrypted') -and ($settingProps3 -notcontains 'mirrorChyanCdkProject')) 'v0.3.0 CDK：关闭后 settings 仍无 CDK 键（未勾记住不保存）'
    $persistedBeforeRestart = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-True (-not $persistedBeforeRestart.Contains($cdkTyped)) 'v0.3.0 CDK：关闭后持久日志不含手动输入 CDK'
    $logLenBefore = $persistedBeforeRestart.Length

    $second = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
    $guiPid2 = $second.Proc.Id
    [void]$script:TrackedPids.Add($guiPid2)
    Assert-True ($null -ne $second.NoticeDump -and $second.NoticeDump.Length -gt 0) 'v0.3.0 场景：重启时再次出现“用户须知”并已点击确定'
    $dump2 = Wait-MainDump -GuiPid $guiPid2 -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '日志文件：') -TimeoutMs 12000 -Message 'v0.3.0 场景重启后的初始状态'
    $state2 = Get-MainState -GuiPid $guiPid2
    Update-StatusLabels -Dump $dump2
    Assert-StatusLabels -Expected $script:InitialExpected -Phase 'v0.3.0 重启后'
    Assert-CleanUiState -StateText $state2 -Phase 'v0.3.0 重启后'
    Assert-True ($state2.Contains('STATE|Edit||enabled=True')) 'v0.3.0 CDK：重启后 CDK 输入框为空（未自动回填）'
    Assert-True (-not $state2.Contains($cdkTyped)) 'v0.3.0 CDK：重启后不含上次未保存的手动输入'
    Assert-True (-not $state2.Contains($cdkPlain)) 'v0.3.0 CDK：重启后不含已清除的 saved CDK'
    $persisted2 = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-True ($persisted2.Length -gt $logLenBefore) 'v0.3.0 持久日志：重启后继续追加（跨会话保留）'
    $startupMark = [regex]::Matches($persisted2, [regex]::Escape('MaaEnd 补丁管理工具已启动。')).Count
    Assert-True ($startupMark -ge 2) 'v0.3.0 持久日志：包含两次启动记录'
    Assert-True (-not $persisted2.Contains($cdkTyped)) 'v0.3.0 持久日志：重启后仍不含手动输入 CDK'
    Assert-True (-not $persisted2.Contains($cdkPlain)) 'v0.3.0 持久日志：重启后仍不含 saved CDK 明文'
    Assert-Contains $persisted2 '无周期轮询' 'v0.3.0 持久日志：重启后仍有事件触发网络日志'

    Close-GuiMain -Proc $second.Proc
    Assert-True ($second.Proc.HasExited) 'v0.3.0 场景：第 2 个 GUI 正常退出'
    $settingsFinal = Read-JsonFile $settingsPath
    Assert-Equal ([string]$settingsFinal.lastRoot) $root 'v0.3.0 场景：退出后 lastRoot = 临时 fixture 目录'
    $settingProps4 = @($settingsFinal.PSObject.Properties | ForEach-Object { $_.Name })
    Assert-True (($settingProps4 -notcontains 'mirrorChyanCdkEncrypted') -and ($settingProps4 -notcontains 'mirrorChyanCdkProject')) 'v0.3.0 场景：最终临时 settings 无任何 CDK 键'
    Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase 'v0.3.0 场景退出后' -What '9 个严格 JSON 仍与初始快照一致'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message 'v0.3.0 场景退出后：非缓存文件仍 11 个'
    Assert-RawFileHash -Path $mxuConfigPath -ExpectedHash $mxuHash -Message 'v0.3.0 场景退出后：MXU 配置始终未改（字节一致）'
    $script:LastScenarioApplyMs = 0
    $script:LastScenarioRestoreMs = 0
    $script:LastScenarioStartMs = 0
    Write-Info ("v0.3.0 UI/CDK/日志场景完成：本场景耗时 {0:0.0}s" -f $swScenario.Elapsed.TotalSeconds)
}

# 扩展场景 G：v0.3.1-lite 精简包（无 runtime\node.exe）真实启动 + Node 依赖 UI。
# 仅解压到临时工具目录，通过真实入口 MaaEndPatcherGUI.exe 启动；只点 Node 安装确认框“否”，绝不点“是”、
# 不运行 MaaEndInstallNode.ps1、不写真实用户 PATH/目录；测试前后快照 HKCU 用户 PATH 与真实用户 node 路径状态。
function Invoke-LitePackageScenario {
    Write-Step '扩展场景 G：v0.3.1-lite 精简包真实启动 + Node 依赖 UI（确认框→否，不安装/不写 PATH）'
    $base = Join-Path $script:TempBase 'lite'
    $root = Join-Path $base 'fixture\MaaEnd'
    $local = Join-Path $base 'local'
    $liteTool = Join-Path $base 'tool'
    $script:Root = $root
    $script:LocalAppData = $local
    # 真实用户环境只读快照（此时 LOCALAPPDATA 仍是真实值；绝不写入）
    $realLocal = [Environment]::GetEnvironmentVariable('LOCALAPPDATA', 'Process')
    $userPathBefore = [Environment]::GetEnvironmentVariable('Path', 'User')
    $realUserNode = Join-Path $realLocal 'Programs\nodejs\node.exe'
    $realUserNodeBefore = if (Test-Path -LiteralPath $realUserNode -PathType Leaf) {
        (Get-Item -LiteralPath $realUserNode).Length.ToString() + '|' + (Get-FileHash -LiteralPath $realUserNode -Algorithm SHA256).Hash
    } else { 'absent' }
    $externalBefore = @(Get-ExternalMaaEndProcesses)

    $zipCandidates = @()
    if (-not [string]::IsNullOrWhiteSpace($LiteZipPath)) { $zipCandidates += $LiteZipPath }
    $zipCandidates += @(
        (Join-Path (Split-Path -Parent $script:ProjectRoot) 'MaaEnd-Patcher-v0.3.1-lite.zip'),
        (Join-Path $script:ProjectRoot 'MaaEnd-Patcher-v0.3.1-lite.zip')
    )
    $zipPath = @($zipCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })[0]
    if (-not $zipPath) { throw ("找不到 v0.3.1-lite zip（尝试：{0}）；可用 -LiteZipPath 指定" -f ($zipCandidates -join '; ')) }
    $zipHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
    $expectedZipHash = if (-not [string]::IsNullOrWhiteSpace($LiteZipSha256)) { $LiteZipSha256.Trim().ToUpperInvariant() } else { '44E12DBACE93F2499EC99436E31A62AD9637ED1A3F16372BF715AB55C729BCCE' }
    Assert-Equal $zipHash $expectedZipHash ('lite 场景：精简包 ZIP SHA256 = 期望值 [{0}]' -f $expectedZipHash)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipObj = [IO.Compression.ZipFile]::OpenRead($zipPath)
    try { $entryNames = @($zipObj.Entries | ForEach-Object { ($_.FullName -replace '/', '\') } | Sort-Object) } finally { $zipObj.Dispose() }
    $expectedEntries = @(
        'maaend-check-update.js', 'maaend-patcher.js', 'MaaEndPatcherGUI.exe', 'MaaEnd-Patcher-LICENSE.txt',
        'runtime\launch-gui.vbs', 'runtime\LICENSE', 'runtime\MaaEndCacheBlock.ps1', 'runtime\MaaEndInstallNode.ps1',
        'runtime\MaaEndPatcherGUI.dat', 'runtime\README.txt', '使用说明.txt'
    ) | Sort-Object
    Assert-Equal $entryNames.Count 11 'lite 场景：ZIP 条目数 = 11'
    Assert-SequenceEqual -Actual $entryNames -Expected $expectedEntries -Message 'lite 场景：ZIP 条目恰为 11 个精简包文件'
    Assert-True (@($entryNames | Where-Object { $_ -match '(^|[\\/])node\.exe$' }).Count -eq 0) 'lite 场景：ZIP 不含任何 node.exe（无 runtime\node.exe）'
    Assert-True (($entryNames -contains 'runtime\MaaEndPatcherGUI.dat') -and ($entryNames -contains 'MaaEndPatcherGUI.exe') -and ($entryNames -contains 'runtime\MaaEndInstallNode.ps1')) 'lite 场景：ZIP 含 GUI dat / launcher exe / Node 安装脚本'

    New-Item -ItemType Directory -Path (Join-Path $base 'fixture'), $local -Force | Out-Null
    if (Test-Path -LiteralPath $liteTool) { Remove-Item -LiteralPath $liteTool -Recurse -Force }
    Expand-Archive -LiteralPath $zipPath -DestinationPath $liteTool -Force
    Build-Fixture -Root $root -LocalDir $local
    $env:LOCALAPPDATA = $local
    $env:MAAEND_PATCHER_TOOL_HOME = $liteTool
    Remove-Item Env:MAAEND_PATCHER_HOME -ErrorAction SilentlyContinue
    $swScenario = [System.Diagnostics.Stopwatch]::StartNew()
    $liteFiles = @(Get-ChildItem -LiteralPath $liteTool -Recurse -File | ForEach-Object { $_.FullName.Substring($liteTool.Length).TrimStart('\') } | Sort-Object)
    Assert-Equal $liteFiles.Count 11 'lite 场景：解压到临时工具目录得到 11 个文件'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $liteTool 'runtime\node.exe'))) 'lite 场景：解压后的临时工具目录确无 runtime\node.exe'
    $liteLauncher = Join-Path $liteTool 'MaaEndPatcherGUI.exe'
    $liteGuiDat = Join-Path $liteTool 'runtime\MaaEndPatcherGUI.dat'
    Assert-True (Test-Path -LiteralPath $liteLauncher -PathType Leaf) 'lite 场景：临时工具目录含真实入口 MaaEndPatcherGUI.exe'
    $projectGuiHash = (Get-FileHash -LiteralPath (Join-Path $script:ProjectRoot 'runtime\MaaEndPatcherGUI.dat') -Algorithm SHA256).Hash
    Assert-Equal ((Get-FileHash -LiteralPath $liteGuiDat -Algorithm SHA256).Hash) $projectGuiHash 'lite 场景：lite 包 GUI dat 与项目最终 GUI 字节一致'
    Assert-True (Test-Path -LiteralPath (Join-Path $liteTool 'runtime\MaaEndInstallNode.ps1') -PathType Leaf) 'lite 场景：lite 包含 runtime\MaaEndInstallNode.ps1（仅确认未执行）'
    $origFiles = @(Get-FixtureFiles -Root $root -ExcludeCache)
    $snap = Get-CanonicalSnapshot -Root $root -RelativePaths $script:CanonicalJsonFiles
    $guiLogPath = Join-Path $local 'MaaEndPatcher\logs\gui.log'
    $origZipline = Join-Path $root 'tasks\setting\Zipline.json'
    $ziplineHash = (Get-FileHash -LiteralPath $origZipline -Algorithm SHA256).Hash

    $start = Open-GuiViaLauncher -LauncherPath $liteLauncher -TimeoutMs 60000
    $guiPid = $start.Proc.Id
    Write-Info ("lite 场景：真实 MaaEndPatcherGUI.exe 启动完成（launcher pid={0} → GUI pid={1}；launcher→主窗体+须知确认 {2} ms）" -f $start.LauncherPid, $guiPid, $start.StartupMs)
    Assert-True ($null -ne $start.NoticeDump -and $start.NoticeDump.Length -gt 0) 'lite 场景：通过真实 MaaEndPatcherGUI.exe 正常启动并出现“用户须知”（已点击确定）'
    Assert-Contains $start.NoticeDump '用户须知：' 'lite 场景：用户须知正文已加载'
    Assert-True (-not $start.NoticeDump.Contains('找不到启动组件')) 'lite 场景：无启动组件缺失提示'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', 'Node.js 运行时：未安装（精简包）', '日志文件：') -TimeoutMs 12000 -Message 'lite 场景初始状态加载'
    $state = Get-MainState -GuiPid $guiPid
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase 'lite 初始'
    Assert-CleanUiState -StateText $state -Phase 'lite 初始'
    Assert-True ($dump.Contains('Node.js 运行时：未安装（精简包）')) 'lite 场景：Node.js 运行时标签 = Node.js 运行时：未安装（精简包）'
    Assert-True (-not $dump.Contains('Node.js 运行时：完整包内置')) 'lite 场景：不显示完整包内置标签'
    Assert-True ($state.Contains('STATE|Button|一键安装 Node.js 依赖（官方下载）||enabled=True')) 'lite 场景：Node 按钮 = 一键安装 Node.js 依赖（官方下载）'
    Assert-True (-not $state.Contains('STATE|Button|全局安装 Node.js（使用内置版本）|')) 'lite 场景：无完整包“全局安装 Node.js（使用内置版本）”按钮'
    Assert-True (-not $dump.Contains('错误：')) 'lite 场景：启动日志无“错误：”记录'

    # lite 也能读状态 / 写持久日志 / 事件网络 / CDK 空 / 默认值
    Assert-True (Test-Path -LiteralPath $guiLogPath -PathType Leaf) 'lite 场景：精简包也能写持久日志（临时 LOCALAPPDATA\MaaEndPatcher\logs\gui.log）'
    $uiLog = Get-DumpLogText -Dump $dump -TailLines 500
    $persisted = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-Contains $uiLog ('日志文件：' + $guiLogPath) 'lite 场景：启动日志（界面）含“日志文件：<临时 LOCALAPPDATA 路径>”'
    Assert-Contains $persisted ('日志文件：' + $guiLogPath) 'lite 场景：持久日志含“日志文件：<路径>”'
    Assert-True ([regex]::IsMatch($persisted, '\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] ')) 'lite 场景：持久日志含 [yyyy-MM-dd HH:mm:ss] 时间戳'
    Assert-Contains $uiLog 'MaaEnd 补丁管理工具已启动。' 'lite 场景：启动日志记录已启动'
    Assert-Contains $uiLog '计费网络检测已启用事件触发' 'lite 场景：事件网络启动日志正常'
    Assert-Contains $uiLog '无周期轮询' 'lite 场景：无周期轮询日志正常'
    if ($uiLog -match 'Node\.js') {
        Assert-True (($uiLog.Contains('未安装')) -or ($uiLog.Contains('一键安装'))) 'lite 场景：启动日志中的 Node 提示与精简包一致（如有）'
    } else {
        Write-Info 'lite 场景：启动日志未单独输出 Node 未安装文案（仅 UI 标签/按钮显示，属当前 GUI 现状）'
    }
    Assert-True ($state.Contains('STATE|Edit||enabled=True')) 'lite 场景：CDK 输入框为空'
    Assert-True ((-not $state.Contains('TEST-CDK')) -and (-not $uiLog.Contains('TEST-CDK')) -and (-not $persisted.Contains('TEST-CDK'))) 'lite 场景：CDK 输入框与日志均无测试/预置 CDK 值'
    Assert-True ((-not $uiLog.Contains('已从 MXU 配置读取并解密')) -and (-not $uiLog.Contains('自动填入')) -and (-not $uiLog.Contains('已载入本工具保存的 CDK'))) 'lite 场景：CDK 无自动读取/自动填入日志'
    $settingsInitial = Read-JsonFile (Join-Path $local 'MaaEndPatcher\settings.json')
    $settingPropsInitial = @($settingsInitial.PSObject.Properties | ForEach-Object { $_.Name })
    Assert-True (($settingPropsInitial -notcontains 'mirrorChyanCdkEncrypted') -and ($settingPropsInitial -notcontains 'mirrorChyanCdkProject')) 'lite 场景：临时 settings 无任何 CDK 键'
    $comboItems = Invoke-Driver -DriverArgs @('combo-items', $script:TitleMain) -GuiPid $guiPid
    Assert-Contains $comboItems 'COMBO_ITEMS|公测版|正式版 / 公测版 / 调试版 / 不修改（保持原版本）' 'lite 场景：版本下拉仍为 v0.3.0 的 4 项'
    Assert-Contains $comboItems 'COMBO_ITEMS|正式版|正式版 / 公测版' 'lite 场景：更新频道仍为 2 项（默认正式版）'
    Assert-True ((-not $uiLog.Contains('每 60 秒')) -and (-not $uiLog.Contains('自动阻止计费网络下载已启用'))) 'lite 场景：无旧 60 秒周期/旧自动阻止日志'
    Assert-True ((-not $uiLog.Contains('powershell.exe')) -and (-not $uiLog.Contains('所在位置')) -and (-not $uiLog.Contains('CategoryInfo'))) 'lite 场景：界面日志无 PowerShell 调用栈'
    Assert-True ((-not $persisted.Contains('powershell.exe')) -and (-not $persisted.Contains('所在位置')) -and (-not $persisted.Contains('CategoryInfo'))) 'lite 场景：持久日志无 PowerShell 调用栈'

    # 点击 Node 安装按钮 → 确认框 → 点“否”（绝不点“是”）
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '一键安装 Node.js 依赖（官方下载）') -GuiPid $guiPid
    Write-Info ("node install click: {0}" -f $r)
    Assert-Contains $r 'CLICKED|一键安装 Node.js 依赖（官方下载）' 'lite 场景：点击“一键安装 Node.js 依赖（官方下载）”（仅打开确认框）'
    $nodeConfirm = Wait-DialogDump -Title '一键安装 Node.js 依赖（官方下载）' -GuiPid $guiPid -Needle 'nodejs.org' -TimeoutMs 8000
    Assert-Contains $nodeConfirm 'nodejs.org' 'lite Node 确认框：含官方下载源 nodejs.org'
    Assert-Contains $nodeConfirm 'SHA-256' 'lite Node 确认框：含 SHA-256 校验说明'
    Assert-Contains $nodeConfirm '约 30-40MB' 'lite Node 确认框：含下载体积约 30-40MB'
    Assert-Contains $nodeConfirm '工具 runtime 目录' 'lite Node 确认框：说明安装到本工具 runtime 目录'
    Assert-Contains $nodeConfirm '当前用户全局目录' 'lite Node 确认框：说明安装到当前用户全局目录'
    Assert-Contains $nodeConfirm '%LOCALAPPDATA%\Programs\nodejs' 'lite Node 确认框：含 %LOCALAPPDATA%\Programs\nodejs 路径'
    Assert-Contains $nodeConfirm 'PATH' 'lite Node 确认框：含当前用户 PATH 说明'
    Assert-Contains $nodeConfirm '不需要管理员权限' 'lite Node 确认框：说明不需要管理员权限'
    Assert-True ($nodeConfirm.Contains('是(&Y)') -and $nodeConfirm.Contains('否(&N)')) 'lite Node 确认框：提供 是(&Y)/否(&N)'
    $r = Invoke-Driver -DriverArgs @('click', '一键安装 Node.js 依赖（官方下载）', '否(&N)') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|否(&N)' 'lite 场景：Node 安装确认框点“否(&N)”（绝不点“是”）'
    $gone = Invoke-Driver -DriverArgs @('wait-gone', '一键安装 Node.js 依赖（官方下载）', '5000') -GuiPid $guiPid
    Assert-Contains $gone 'GONE|一键安装 Node.js 依赖（官方下载）' 'lite 场景：Node 安装确认框关闭'
    $dump = Wait-MainDump -GuiPid $guiPid -Needles @('用户取消 Node.js 运行时安装。') -TimeoutMs 6000 -Message 'lite 场景：取消安装后的日志'
    $state = Wait-MainState -GuiPid $guiPid -Needles @('STATE|Button|一键安装 Node.js 依赖（官方下载）||enabled=True', 'STATE|Button|应用补丁||enabled=True') -TimeoutMs 8000 -Message 'lite 场景：取消安装后按钮恢复可用'
    $uiLog = Get-DumpLogText -Dump $dump -TailLines 500
    $persisted = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-Contains $uiLog '用户取消 Node.js 运行时安装。' 'lite 场景：界面日志记录用户取消 Node.js 运行时安装'
    Assert-Contains $persisted '用户取消 Node.js 运行时安装。' 'lite 场景：持久日志同样记录取消安装'
    Assert-True ((-not $uiLog.Contains('正在安装 Node.js 运行时')) -and (-not $persisted.Contains('正在安装 Node.js 运行时'))) 'lite 场景：未开始安装（无“正在安装 Node.js 运行时”日志）'
    Assert-True (@($persisted -split "`r?`n" | Where-Object { $_ -match 'Node\.js 运行时安装(完成|失败)' }).Count -eq 0) 'lite 场景：无安装完成/失败记录'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $liteTool 'runtime\node.exe'))) 'lite 场景：取消后临时工具目录 runtime 仍无 node.exe（未下载/未安装）'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $local 'Programs\nodejs\node.exe'))) 'lite 场景：取消后临时 LOCALAPPDATA\Programs\nodejs 无 node.exe'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $local 'Programs\nodejs'))) 'lite 场景：取消后未创建临时 LOCALAPPDATA\Programs\nodejs 目录'
    $liteFilesAfter = @(Get-ChildItem -LiteralPath $liteTool -Recurse -File | ForEach-Object { $_.FullName.Substring($liteTool.Length).TrimStart('\') } | Sort-Object)
    Assert-SequenceEqual -Actual $liteFilesAfter -Expected $liteFiles -Message 'lite 场景：取消后工具目录文件清单仍为原 11 个（无下载/安装产物）'
    Assert-True ($state.Contains('STATE|Button|一键安装 Node.js 依赖（官方下载）||enabled=True')) 'lite 场景：取消后 Node 按钮仍为“一键安装 Node.js 依赖（官方下载）”'
    Assert-True ($state.Contains('STATE|Edit||enabled=True')) 'lite 场景：取消后 CDK 输入框仍为空'

    # 真实用户 PATH / 真实用户 node 路径只读快照核对（绝不写入）
    $userPathAfter = [Environment]::GetEnvironmentVariable('Path', 'User')
    Assert-Equal ([string]$userPathAfter) ([string]$userPathBefore) 'lite 场景：真实用户 HKCU PATH 与测试前完全一致（未写 PATH）'
    $realUserNodeAfter = if (Test-Path -LiteralPath $realUserNode -PathType Leaf) {
        (Get-Item -LiteralPath $realUserNode).Length.ToString() + '|' + (Get-FileHash -LiteralPath $realUserNode -Algorithm SHA256).Hash
    } else { 'absent' }
    Assert-Equal $realUserNodeAfter $realUserNodeBefore 'lite 场景：真实用户目录 Programs\nodejs\node.exe 状态与测试前完全一致（未真实安装）'

    # 刷新状态仍显示精简包（Node 检测只读，不会触发安装/下载）
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '刷新状态') -GuiPid $guiPid
    Assert-Contains $r 'CLICKED|刷新状态' 'lite 场景：点击“刷新状态”'
    Start-Sleep -Milliseconds 700
    $dump = Get-MainDump -GuiPid $guiPid
    $state = Get-MainState -GuiPid $guiPid
    Assert-True ($dump.Contains('Node.js 运行时：未安装（精简包）')) 'lite 场景：刷新后仍显示 Node.js 运行时：未安装（精简包）'
    Assert-True ($state.Contains('STATE|Button|一键安装 Node.js 依赖（官方下载）||enabled=True')) 'lite 场景：刷新后 Node 按钮仍为“一键安装 Node.js 依赖（官方下载）”'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $liteTool 'runtime\node.exe'))) 'lite 场景：刷新后仍未下载/安装 node.exe'
    Assert-True ((-not (Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8).Contains('正在安装 Node.js 运行时'))) 'lite 场景：刷新后持久日志仍无安装开始记录'

    # 关闭与最终核对
    Close-GuiMain -Proc $start.Proc
    Assert-True ($start.Proc.HasExited) 'lite 场景：精简包 GUI 正常退出'
    $afterClose = Invoke-Driver -DriverArgs @('list') -GuiPid $guiPid
    Assert-True ([string]::IsNullOrWhiteSpace($afterClose)) 'lite 场景：关闭后该 PID 无残留顶层窗口'
    $settings = Read-JsonFile (Join-Path $local 'MaaEndPatcher\settings.json')
    Assert-Equal ([string]$settings.lastRoot) $root 'lite 场景：退出后 lastRoot = 临时 fixture 目录'
    $persistedEnd = Get-Content -LiteralPath $guiLogPath -Raw -Encoding UTF8
    Assert-Contains $persistedEnd '用户取消 Node.js 运行时安装。' 'lite 场景：退出后持久日志保留取消安装记录'
    Assert-True ((-not $persistedEnd.Contains('powershell.exe')) -and (-not $persistedEnd.Contains('所在位置')) -and (-not $persistedEnd.Contains('CategoryInfo'))) 'lite 场景：退出后持久日志仍无 PowerShell 调用栈'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $root -ExcludeCache) -Expected $origFiles -Message 'lite 场景：fixture 11 文件未被改动'
    Assert-JsonSnapshot -Root $root -Snapshot $snap -Phase 'lite 场景退出后' -What '9 个严格 JSON 仍与初始快照一致'
    Assert-RawFileHash -Path $origZipline -ExpectedHash $ziplineHash -Message 'lite 场景：Zipline.json 原字节未被改动'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $local 'Programs\nodejs\node.exe'))) 'lite 场景：退出后临时 LOCALAPPDATA 仍无 node.exe'
    $userPathEnd = [Environment]::GetEnvironmentVariable('Path', 'User')
    Assert-Equal ([string]$userPathEnd) ([string]$userPathBefore) 'lite 场景：退出后真实用户 HKCU PATH 仍与测试前完全一致'
    $externalAfter = @(Get-ExternalMaaEndProcesses)
    Assert-SequenceEqual -Actual $externalAfter -Expected $externalBefore -Message 'lite 场景：fixture 外部同名 MaaEnd/MXU PID 集合与场景开始前完全一致（真实进程未触碰）'
    $script:LastScenarioApplyMs = 0
    $script:LastScenarioRestoreMs = 0
    $script:LastScenarioStartMs = 0
    $script:LastScenarioLiteStartupMs = $start.StartupMs
    Write-Info ("lite 场景完成：本场景耗时 {0:0.0}s（MaaEndPatcherGUI.exe → 主窗体+须知确认 {1} ms）" -f $swScenario.Elapsed.TotalSeconds, $start.StartupMs)
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
try {
    Write-Info ("MaaEnd-Patcher 真实 GUI 端到端回归开始 | PowerShell {0} | {1}" -f $PSVersionTable.PSVersion.ToString(), (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    Write-Info ("脚本：{0}" -f $PSCommandPath)
    Write-Info ("TEMP={0} | 用户={1}" -f $env:TEMP, $env:USERNAME)

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = Split-Path -Parent $PSScriptRoot }
    if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) { throw ("项目根目录不存在：{0}" -f $ProjectRoot) }
    $ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path.TrimEnd('\')
    $script:ProjectRoot = $ProjectRoot
    $guiSource = Join-Path $ProjectRoot 'runtime\MaaEndPatcherGUI.dat'
    $patcherSource = Join-Path $ProjectRoot 'maaend-patcher.js'
    $nodeSource = Join-Path $ProjectRoot 'runtime\node.exe'
    foreach ($req in @($guiSource, $patcherSource, $nodeSource)) {
        if (-not (Test-Path -LiteralPath $req -PathType Leaf)) { throw ("缺少必需文件：{0}" -f $req) }
    }
    $guiHash = (Get-FileHash -LiteralPath $guiSource -Algorithm SHA256).Hash
    $guiItem = Get-Item -LiteralPath $guiSource
    $patcherHash = (Get-FileHash -LiteralPath $patcherSource -Algorithm SHA256).Hash
    $nodeItem = Get-Item -LiteralPath $nodeSource
    $nodeVersion = ''
    try { $nodeVersion = [string]$nodeItem.VersionInfo.FileVersion } catch { }
    Write-Info ("项目根：{0}" -f $ProjectRoot)
    Write-Info ("GUI 源：{0} | {1} 字节 | 修改 {2:yyyy-MM-dd HH:mm:ss} | SHA256 {3}" -f $guiSource, $guiItem.Length, $guiItem.LastWriteTime, $guiHash)
    Write-Info ("核心：maaend-patcher.js | {0} 字节 | SHA256 {1}" -f (Get-Item -LiteralPath $patcherSource).Length, $patcherHash)
    Write-Info ("运行时：runtime\node.exe | {0} 字节 | 文件版本 {1}（大文件不做慢速哈希）" -f $nodeItem.Length, $nodeVersion)

    $script:Ps51 = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $script:Ps51 -PathType Leaf)) { $script:Ps51 = 'powershell.exe' }
    try { $script:OldConsoleEncoding = [Console]::OutputEncoding } catch { }
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

    $script:TempBase = Join-Path $env:TEMP ('maaend-gui-e2e-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $script:TempBase -Force | Out-Null
    Write-Info ("临时根目录：{0}" -f $script:TempBase)
    $script:Root = Join-Path $script:TempBase 'fixture\MaaEnd'
    $script:LocalAppData = Join-Path $script:TempBase 'local'
    $script:GuiDir = Join-Path $script:TempBase 'gui'
    $script:GuiScript = Join-Path $script:GuiDir 'MaaEndPatcherGUI.ps1'
    New-Item -ItemType Directory -Path (Join-Path $script:TempBase 'fixture'), $script:LocalAppData, $script:GuiDir -Force | Out-Null

    # 用户真实 MaaEnd/MXU 可能正在运行：先快照 fixture 外部的同名进程 PID 集合。
    # 本测试绝不结束/重启它们；只操作 fixture 内 dummy，并在全部场景结束后断言该集合完全不变。
    $script:ExternalMaaEndBefore = @(Get-ExternalMaaEndProcesses)
    Write-Info ("测试开始前 fixture 外部同名 MaaEnd/MXU 进程 PID 快照：{0}" -f (($script:ExternalMaaEndBefore | ForEach-Object { [string]$_ }) -join ', '))

    Write-Step '1/8 编译 UIA 驱动并准备临时 GUI 副本'
    $driverSource = Join-Path $PSScriptRoot 'gui-e2e-driver.cs'
    $script:DriverExe = Build-Driver -TempDir $script:TempBase -SourcePath $driverSource
    Copy-Item -LiteralPath $guiSource -Destination $script:GuiScript -Force
    $copyHash = (Get-FileHash -LiteralPath $script:GuiScript -Algorithm SHA256).Hash
    Assert-Equal $copyHash $guiHash 'GUI 临时副本与 runtime\MaaEndPatcherGUI.dat 字节一致'
    Write-Info ("GUI 副本：{0}" -f $script:GuiScript)

    Write-Step '2/8 构建临时 fixture、原始快照与临时 LOCALAPPDATA'
    Build-Fixture -Root $script:Root -LocalDir $script:LocalAppData
    $script:OriginalFiles = @(Get-FixtureFiles -Root $script:Root -ExcludeCache)
    $script:OriginalCanonical = @{}
    foreach ($rel in $script:CanonicalJsonFiles) {
        $script:OriginalCanonical[$rel] = ConvertTo-CanonicalJson (Read-JsonFile (Join-Path $script:Root $rel))
    }
    Assert-Equal $script:OriginalFiles.Count 11 'fixture 含 11 个初始文件（10 JSON + agent/go-service.exe）'
    $initialSettings = Read-JsonFile (Join-Path $script:LocalAppData 'MaaEndPatcher\settings.json')
    Assert-Equal ([string]$initialSettings.lastRoot) $script:Root '临时 LOCALAPPDATA 预置 lastRoot = 临时 fixture 目录'
    Write-Info ("fixture 根：{0}" -f $script:Root)

    Write-Step '3/8 准备隔离环境（临时 LOCALAPPDATA / 工具目录 / 移除 MAAEND_PATCHER_HOME）'
    $toolInfo = Initialize-ToolHome -ProjectRoot $ProjectRoot -TempBase $script:TempBase
    $script:ToolHome = [string]$toolInfo.Path
    $script:ToolHomeMode = [string]$toolInfo.Mode
    foreach ($name in @('LOCALAPPDATA', 'MAAEND_PATCHER_TOOL_HOME', 'MAAEND_PATCHER_HOME')) {
        $script:EnvBackup[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    $env:LOCALAPPDATA = $script:LocalAppData
    $env:MAAEND_PATCHER_TOOL_HOME = $script:ToolHome
    Remove-Item Env:MAAEND_PATCHER_HOME -ErrorAction SilentlyContinue
    Assert-True (-not (Test-Path Env:MAAEND_PATCHER_HOME)) '已移除 MAAEND_PATCHER_HOME（避免覆盖记住目录逻辑）'
    Assert-Equal $env:LOCALAPPDATA $script:LocalAppData '子进程 LOCALAPPDATA 指向临时目录'
    Assert-Equal $env:MAAEND_PATCHER_TOOL_HOME $script:ToolHome '子进程 MAAEND_PATCHER_TOOL_HOME 指向隔离工具目录'
    Write-Info ("工具目录模式：{0} | {1}" -f $script:ToolHomeMode, $script:ToolHome)

    Write-Step '4/8 启动第 1 个真实 GUI：处理须知/权限提示并断言初始状态'
    $first = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
    $pid1 = $first.Proc.Id
    [void]$script:TrackedPids.Add($pid1)
    Write-Info ("第 1 个 GUI 主窗体就绪：pid={0}（启动+对话框 {1} ms）" -f $pid1, $first.StartupMs)
    Assert-True ($null -ne $first.NoticeDump -and $first.NoticeDump.Length -gt 0) '启动时出现“用户须知”对话框并已点击确定'
    Assert-Contains $first.NoticeDump '用户须知：' '用户须知正文已加载'
    Assert-Contains $first.NoticeDump '使用本补丁所引发的 bug 请勿联系 MaaEnd 的开发者' '用户须知包含完整条款正文'
    Assert-Contains $first.NoticeDump '作者邮箱：3039053739@qq.com' '用户须知包含作者邮箱'
    Assert-Contains $first.NoticeDump '确定' '用户须知提供确定按钮'
    if ($first.PermissionSeen) {
        Assert-Contains $first.PermissionDump '当前不是以 Windows 管理员身份运行' '非管理员环境下“权限提示”正文正确并已点击确定'
        Write-Info '本次以普通权限运行（权限提示已处理）'
    } else {
        Write-Info '本次以管理员权限运行（未触发权限提示）'
    }

    $dump = Wait-MainDump -GuiPid $pid1 -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '连接前等待：12 秒') -TimeoutMs 12000 -Message '第 1 个 GUI 初始状态加载'
    $state = Get-MainState -GuiPid $pid1
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '初始'
    Assert-PermissionLabel -Phase '初始'
    Assert-CleanUiState -StateText $state -Phase '初始'
    Assert-Contains $dump '已恢复上次使用的 MaaEnd 目录：' '启动日志记录已按临时 LOCALAPPDATA 的 lastRoot 恢复目录'
    Assert-Contains $dump $script:Root '初始界面路径显示临时 fixture 目录'
    Assert-SequenceEqual -Actual @(Get-FixtureFiles -Root $script:Root -ExcludeCache) -Expected $script:OriginalFiles -Message '初始状态未改动 fixture 任何文件'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $script:Root 'cache'))) '初始状态 fixture 尚无 cache 目录'

    Write-Step '5/8 通过 UI Automation 操作真实控件（4 个复选框 / 版本下拉 / 连接等待文本框）'
    foreach ($label in @('快捷键仅 MaaEnd 前台生效', '解锁滑索「始终启用」隐藏选项', '库存转移移除强制传送', '解除启动游戏置顶限制')) {
        $r = Invoke-Driver -DriverArgs @('toggle', $script:TitleMain, $label, 'on') -GuiPid $pid1
        Write-Info ("toggle: {0}" -f $r)
        Assert-Contains $r 'TOGGLE|ok|' ("UIA 勾选复选框：{0}" -f $label)
        Assert-Contains $r '|method=uia' ("  └ [{0}] 由 TogglePattern 生效（非消息模拟）" -f $label)
    }
    $r = Invoke-Driver -DriverArgs @('select', $script:TitleMain, '公测版', '调试版') -GuiPid $pid1
    Write-Info ("select: {0}" -f $r)
    Assert-Contains $r 'SELECT|ok|调试版|method=uia' 'UIA 选择版本下拉：公测版 → 调试版'
    $r = Invoke-Driver -DriverArgs @('set-edit', $script:TitleMain, '12', '10') -GuiPid $pid1
    Write-Info ("set-edit: {0}" -f $r)
    Assert-Contains $r 'SET_EDIT|ok|10|method=uia' 'UIA 设置连接等待文本框：12 → 10'
    $state = Get-MainState -GuiPid $pid1
    foreach ($label in @('快捷键仅 MaaEnd 前台生效', '解锁滑索「始终启用」隐藏选项', '库存转移移除强制传送', '解除启动游戏置顶限制')) {
        Assert-True ($state.Contains('STATE|CheckBox|' + $label + '|On|')) ("操作后 UIA 状态：复选框 [{0}] = On" -f $label)
    }
    Assert-True ($state.Contains('STATE|ComboBox|调试版|调试版|enabled=True')) '操作后 UIA 状态：版本下拉 = 调试版'
    Assert-True ($state.Contains('STATE|Edit|10|enabled=True')) '操作后 UIA 状态：连接等待 = 10'

    Write-Step '6/8 点击“应用补丁”：等待文件生效、标签更新、按钮恢复'
    $applyWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '应用补丁') -GuiPid $pid1
    Write-Info ("apply click: {0}" -f $r)
    Assert-Contains $r 'CLICKED|应用补丁' '点击“应用补丁”按钮'
    $applyFilesOk = {
        try {
            $intf = Read-JsonFile (Join-Path $script:Root 'interface.json')
            if ([string]$intf.version -ne 'v3.6.0-custom.3') { return $false }
            $cfg = Read-JsonFile (Join-Path $script:Root 'config\mxu-MaaEnd.json')
            if ([int]$cfg.settings.preActionConnectDelaySec -ne 10) { return $false }
            if ($cfg.settings.hotkeys.globalEnabled -ne $false) { return $false }
            $zip = Read-JsonFile (Join-Path $script:Root 'tasks\setting\Zipline.json')
            if (@($zip.option.ZiplineRouting.cases | Where-Object { $_.name -eq 'Always' }).Count -ne 1) { return $false }
            $item = Read-JsonFile (Join-Path $script:Root 'tasks\ItemTransfer.json')
            if (@($item.task[0].option) -notcontains 'AutoTeleport') { return $false }
            $nodes = Read-JsonFile (Join-Path $script:Root 'resource\pipeline\nodes.json')
            if (@($nodes.ItemTransfer.next) -notcontains 'ItemTransferInBackpack') { return $false }
            foreach ($rel in @('tasks\MaaEndPatcherLaunchTasks.json', 'resource\MaaEndPatcherLaunchTask.ps1', 'resource\MaaEndPatcherLaunchTask.vbs', 'cache\maaend-patcher-version.json')) {
                if (-not (Test-Path -LiteralPath (Join-Path $script:Root $rel) -PathType Leaf)) { return $false }
            }
            return $true
        } catch { return $false }
    }
    $waitSw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($waitSw.ElapsedMilliseconds -lt ($ApplyTimeoutSec * 1000)) {
        if (& $applyFilesOk) { break }
        Start-Sleep -Milliseconds 250
    }
    if (-not (& $applyFilesOk)) {
        $currentDump = ''
        try { $currentDump = Get-MainDump -GuiPid $pid1 } catch { }
        throw ("等待应用补丁文件生效超时（{0} 秒）`n最近日志（尾部）：`n{1}" -f $ApplyTimeoutSec, (Get-DumpLogText -Dump $currentDump -TailLines 30))
    }
    Add-Pass '应用补丁文件生效（version/config/Zipline/ItemTransfer/nodes/生成任务/版本记录均已写入）'
    $dump = Wait-MainDump -GuiPid $pid1 -Needles @('版本：v3.6.0-custom.3', '补丁状态：已是最新', '快捷键：仅前台（已应用）', '滑索隐藏选项：已解锁', '连接前等待：10 秒', '补丁同步完成') -TimeoutMs 30000 -Message '应用补丁完成后的界面标签与日志'
    $state = Wait-MainState -GuiPid $pid1 -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message '应用补丁结束后按钮恢复可用'
    $applyMs = [int]$applyWatch.ElapsedMilliseconds
    Write-Info ("应用补丁完成：{0} ms（从点击到文件/标签/按钮全部就绪）" -f $applyMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:AppliedExpected -Phase '应用后'
    Assert-PermissionLabel -Phase '应用后'
    Assert-AppliedUiState -StateText $state -Phase '应用后'
    Assert-AppliedFiles
    Assert-Contains $dump '正在执行补丁动作：--version-status=debug' '应用日志记录实际执行的补丁动作'
    foreach ($flag in @('--teleport', '--local-hotkey', '--launch-order', '--zipline-always', '--connect-delay=10', '--unblock-files')) {
        Assert-Contains $dump $flag ("  └ 应用日志含动作参数 {0}" -f $flag)
    }
    Assert-Contains $dump '版本状态已切换为「调试版」: v3.6.0-beta.3 -> v3.6.0-custom.3' '应用日志记录版本切换'
    Assert-Contains $dump '补丁同步完成。MaaEnd 进程已结束，下次启动时生效。' '应用日志记录补丁同步完成'
    Assert-True ((-not $dump.Contains('补丁同步校验失败')) -and (-not $dump.Contains('[失败]')) -and (-not $dump.Contains('备份失败'))) '应用日志无失败项'

    Write-Step '7/8 点击“一键还原”→确认“是”→成功提示“确定”，断言全部恢复'
    $restoreWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-Driver -DriverArgs @('click', $script:TitleMain, '一键还原') -GuiPid $pid1
    Write-Info ("restore click: {0}" -f $r)
    Assert-Contains $r 'CLICKED|一键还原' '点击“一键还原”按钮'
    $confirmDump = Wait-DialogDump -Title '一键还原备份' -GuiPid $pid1 -Needle '将一键还原本工具添加的全部补丁' -TimeoutMs 10000
    Write-Info '确认框已出现，内容：'
    Write-Host ('        ' + (($confirmDump -split "`r?`n") | Where-Object { $_ -match '^\d+\|Static\|' -and $_.Length -gt 30 } | Select-Object -Last 1))
    Assert-Contains $confirmDump '将一键还原本工具添加的全部补丁' '一键还原确认框说明还原范围'
    Assert-Contains $confirmDump '不会用旧备份强行覆盖新版结构' '一键还原确认框说明更新保护'
    Assert-True ($confirmDump.Contains('是(&Y)') -and $confirmDump.Contains('否(&N)')) '一键还原确认框提供 是(&Y) / 否(&N)'
    $r = Invoke-Driver -DriverArgs @('click', '一键还原备份', '是(&Y)') -GuiPid $pid1
    Assert-Contains $r 'CLICKED|是(&Y)' '点击确认框“是(&Y)”'
    $successDump = Wait-DialogDump -Title '一键还原' -GuiPid $pid1 -Needle '一键还原完成。' -TimeoutMs ($RestoreTimeoutSec * 1000)
    Assert-Contains $successDump '一键还原完成。' '显示“一键还原完成”成功提示'
    Assert-Contains $successDump '备份仍保留在 cache\maaend-patcher-backup' '成功提示说明备份保留'
    Assert-Contains $successDump '确定' '成功提示提供确定按钮'
    $r = Invoke-Driver -DriverArgs @('click', '一键还原', '确定') -GuiPid $pid1
    Assert-Contains $r 'CLICKED|确定' '点击成功提示“确定”'
    $dump = Wait-MainDump -GuiPid $pid1 -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '快捷键：全局', '滑索隐藏选项：未解锁', '连接前等待：12 秒', '一键还原完成') -TimeoutMs 20000 -Message '一键还原完成后的主窗体状态'
    $state = Wait-MainState -GuiPid $pid1 -Needles @('STATE|Button|应用补丁||enabled=True', 'STATE|Button|一键还原||enabled=True') -TimeoutMs 15000 -Message '一键还原结束后按钮恢复可用'
    $restoreMs = [int]$restoreWatch.ElapsedMilliseconds
    Write-Info ("一键还原完成：{0} ms（从点击到标签/按钮恢复）" -f $restoreMs)
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '还原后'
    Assert-PermissionLabel -Phase '还原后'
    Assert-CleanUiState -StateText $state -Phase '还原后'
    Assert-GeneratedAbsent -Phase '还原后'
    Assert-FixtureRestored -Phase '还原后'
    Assert-Contains $dump '已一键撤销本工具补丁并清理生成文件（保留 MaaEnd 自身更新与备份目录）' '还原日志记录已撤销全部补丁并保留备份目录'
    Assert-Contains $dump '已恢复初始版本状态: v3.6.0-custom.3 -> v3.6.0-beta.3' '还原日志记录版本恢复 custom.3 → beta.3'
    Assert-True ((-not $dump.Contains('[失败]')) -and (-not $dump.Contains('一键还原存在失败项'))) '还原日志无失败项'

    Write-Step '8/8 关闭→核对 lastRoot→重启→单实例→再次关闭'
    Close-GuiMain -Proc $first.Proc
    Assert-True ($first.Proc.HasExited) '第 1 个 GUI 已退出'
    $afterClose = Invoke-Driver -DriverArgs @('list') -GuiPid $pid1
    Assert-True ([string]::IsNullOrWhiteSpace($afterClose)) '关闭后该 PID 没有任何残留顶层窗口'
    $settingsPath = Join-Path $script:LocalAppData 'MaaEndPatcher\settings.json'
    $settings = Read-JsonFile $settingsPath
    Assert-Equal ([string]$settings.lastRoot) $script:Root '关闭后临时 settings.json 的 lastRoot = 临时 fixture 目录'
    Assert-True (Test-Path -LiteralPath (Join-Path $script:LocalAppData 'MaaEndPatcher\gui.lock')) '临时 LOCALAPPDATA 存在 gui.lock（单实例锁文件）'
    Assert-GeneratedAbsent -Phase '关闭后'
    Assert-FixtureRestored -Phase '关闭后'

    Write-Info '重启第 2 个 GUI 实例（同一临时 LOCALAPPDATA / 同一临时 fixture）'
    $second = Open-GuiToMain -TimeoutMs ($StartupTimeoutSec * 1000)
    $pid2 = $second.Proc.Id
    [void]$script:TrackedPids.Add($pid2)
    Assert-True ($null -ne $second.NoticeDump -and $second.NoticeDump.Length -gt 0) '重启时再次出现“用户须知”并已点击确定'
    $dump = Wait-MainDump -GuiPid $pid2 -Needles @('版本：v3.6.0-beta.3', '补丁状态：尚未应用', '连接前等待：12 秒') -TimeoutMs 12000 -Message '重启后主窗体初始状态加载'
    $state = Get-MainState -GuiPid $pid2
    Assert-Contains $dump '已恢复上次使用的 MaaEnd 目录：' '重启后启动日志记录已恢复上次使用的目录'
    Assert-Contains $dump $script:Root '重启后自动记住上次使用的临时 fixture 目录'
    Update-StatusLabels -Dump $dump
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '重启后'
    Assert-PermissionLabel -Phase '重启后'
    Assert-CleanUiState -StateText $state -Phase '重启后'
    Assert-GeneratedAbsent -Phase '重启后'
    Assert-FixtureRestored -Phase '重启后'

    Write-Info '单实例验证：第 2 个实例运行期间再启动一个 GUI（同一 LOCALAPPDATA）'
    $dup = Start-GuiProcess -ScriptPath $script:GuiScript
    [void]$script:TrackedPids.Add($dup.Id)
    $dupDump = Wait-DialogDump -Title 'MaaEnd 补丁工具' -GuiPid $dup.Id -Needle '已经在运行，请切换到已打开的窗口。' -TimeoutMs 15000
    Write-Info ('单实例提示：' + (($dupDump -split "`r?`n") | Where-Object { $_ -match '^\d+\|Static\|' -and $_.Length -gt 10 } | Select-Object -Last 1))
    Assert-Contains $dupDump 'MaaEnd 补丁工具已经在运行，请切换到已打开的窗口。' '单实例：第二个实例提示“已经在运行”'
    Assert-Contains $dupDump '确定' '单实例提示框提供确定按钮'
    $dupTops = Invoke-Driver -DriverArgs @('list') -GuiPid $dup.Id
    Assert-True (-not $dupTops.Contains('MaaEnd 补丁管理工具')) '单实例：重复实例没有创建主窗体'
    $allTops = Invoke-Driver -DriverArgs @('list')
    $ourMain = @($allTops -split "`r?`n" | Where-Object {
        $_.StartsWith('TOP|') -and $_.EndsWith('|MaaEnd 补丁管理工具') -and ($script:TrackedPids -contains [int]($_.Split('|')[1]))
    })
    Assert-Equal $ourMain.Count 1 '单实例：本次测试启动的 GUI 中仅存在 1 个主窗体'
    Assert-Equal ([int]($ourMain[0].Split('|')[1])) $pid2 '单实例：存活主窗体属于第 2 个（重启后的）GUI 进程'
    $beforeDupClose = Get-MainDump -GuiPid $pid2
    Update-StatusLabels -Dump $beforeDupClose
    Assert-StatusLabels -Expected $script:InitialExpected -Phase '单实例提示期间'
    $r = Invoke-Driver -DriverArgs @('click', 'MaaEnd 补丁工具', '确定') -GuiPid $dup.Id
    Assert-Contains $r 'CLICKED|确定' '点击单实例提示“确定”'
    Wait-ProcessExit -Proc $dup -TimeoutMs 10000 -Message '重复实例退出'
    Assert-True ($dup.HasExited) '单实例：点击确定后重复实例进程退出'
    Assert-True (-not $second.Proc.HasExited) '单实例：原 GUI 进程仍存活'
    $afterDupDump = Get-MainDump -GuiPid $pid2
    Assert-Contains $afterDupDump '补丁状态：尚未应用' '单实例提示后原 GUI 仍显示干净状态'
    $allTops2 = Invoke-Driver -DriverArgs @('list')
    $ourMain2 = @($allTops2 -split "`r?`n" | Where-Object {
        $_.StartsWith('TOP|') -and $_.EndsWith('|MaaEnd 补丁管理工具') -and ($script:TrackedPids -contains [int]($_.Split('|')[1]))
    })
    Assert-Equal $ourMain2.Count 1 '单实例：重复实例退出后仍只有 1 个主窗体'
    Assert-Equal ([int]($ourMain2[0].Split('|')[1])) $pid2 '单实例：剩余主窗体仍属于第 2 个 GUI 进程'

    Close-GuiMain -Proc $second.Proc
    Assert-True ($second.Proc.HasExited) '第 2 个 GUI 已退出'
    $afterClose2 = Invoke-Driver -DriverArgs @('list') -GuiPid $pid2
    Assert-True ([string]::IsNullOrWhiteSpace($afterClose2)) '第 2 个 GUI 关闭后无残留顶层窗口'
    $settings = Read-JsonFile $settingsPath
    Assert-Equal ([string]$settings.lastRoot) $script:Root '第二次关闭后 lastRoot 仍为临时 fixture 目录'
    Assert-GeneratedAbsent -Phase '重启后退出'
    Assert-FixtureRestored -Phase '重启后退出'

    $mainSec = Get-ElapsedSeconds
    [void]$script:ScenarioStats.Add([pscustomobject]@{ Name = 'main(release 根布局/全量功能/重启/单实例)'; Assertions = $script:PassCount; Seconds = [math]::Round($mainSec, 1); ApplyMs = $applyMs; RestoreMs = $restoreMs; StartMs = 0 })
    Write-Step ("主场景通过：{0} 项断言 | {1:0.0}s | 应用 {2}ms | 还原 {3}ms" -f $script:PassCount, $mainSec, $applyMs, $restoreMs)

    # ---- 扩展场景 A：assets/config 布局（F-02） ----
    $beforeAssets = $script:PassCount
    $swAssetsScenario = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-AssetsConfigScenario
    [void]$script:ScenarioStats.Add([pscustomobject]@{ Name = 'assets-config(assets 布局/F-02)'; Assertions = ($script:PassCount - $beforeAssets); Seconds = [math]::Round($swAssetsScenario.Elapsed.TotalSeconds, 1); ApplyMs = $script:LastScenarioApplyMs; RestoreMs = $script:LastScenarioRestoreMs; StartMs = 0 })

    # ---- 扩展场景 B：仅 launch-order 的部分功能摘要 ----
    $beforePartial = $script:PassCount
    $swPartialScenario = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-PartialFeatureScenario
    [void]$script:ScenarioStats.Add([pscustomobject]@{ Name = 'partial(仅 launch-order 部分功能摘要)'; Assertions = ($script:PassCount - $beforePartial); Seconds = [math]::Round($swPartialScenario.Elapsed.TotalSeconds, 1); ApplyMs = $script:LastScenarioApplyMs; RestoreMs = $script:LastScenarioRestoreMs; StartMs = 0 })

    # ---- 扩展场景 C：启动 MaaEnd 前停止旧进程（v0.2.2 Start-MaaEndApp） ----
    $beforeStartStop = $script:PassCount
    $swStartStopScenario = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-StartStopScenario
    [void]$script:ScenarioStats.Add([pscustomobject]@{ Name = 'start-stop(启动 MaaEnd 前停止旧进程)'; Assertions = ($script:PassCount - $beforeStartStop); Seconds = [math]::Round($swStartStopScenario.Elapsed.TotalSeconds, 1); ApplyMs = 0; RestoreMs = 0; StartMs = $script:LastScenarioStartMs })

    # ---- 扩展场景 D：仅连接等待 12→10（N-02 delay-only 摘要/一键还原触发） ----
    $beforeDelayOnly = $script:PassCount
    $swDelayOnlyScenario = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-DelayOnlyScenario
    [void]$script:ScenarioStats.Add([pscustomobject]@{ Name = 'delay-only(仅 connect-delay 12→10/N-02)'; Assertions = ($script:PassCount - $beforeDelayOnly); Seconds = [math]::Round($swDelayOnlyScenario.Elapsed.TotalSeconds, 1); ApplyMs = $script:LastScenarioApplyMs; RestoreMs = $script:LastScenarioRestoreMs; StartMs = 0 })

    # ---- 扩展场景 E：版本“不修改（保持原版本）”+ 仅传送（v0.3.0 版本下拉第 4 项） ----
    $beforeVersionKeep = $script:PassCount
    $swVersionKeepScenario = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-VersionKeepScenario
    [void]$script:ScenarioStats.Add([pscustomobject]@{ Name = 'version-keep(不修改版本+仅传送/v0.3.0)'; Assertions = ($script:PassCount - $beforeVersionKeep); Seconds = [math]::Round($swVersionKeepScenario.Elapsed.TotalSeconds, 1); ApplyMs = $script:LastScenarioApplyMs; RestoreMs = $script:LastScenarioRestoreMs; StartMs = 0 })

    # ---- 扩展场景 F：v0.3.0 新 UI / CDK 显式授权 / 持久日志 / 事件网络 / Node 标签 ----
    $beforeV030Ui = $script:PassCount
    $swV030UiScenario = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-V030UiScenario
    [void]$script:ScenarioStats.Add([pscustomobject]@{ Name = 'v030-ui-cdk-log(新UI/CDK授权/持久日志/事件网络)'; Assertions = ($script:PassCount - $beforeV030Ui); Seconds = [math]::Round($swV030UiScenario.Elapsed.TotalSeconds, 1); ApplyMs = 0; RestoreMs = 0; StartMs = 0 })

    # ---- 扩展场景 G：v0.3.1-lite 精简包真实启动 + Node 依赖 UI（只点确认框“否”，绝不安装/不写 PATH） ----
    if (-not $SkipLite) {
        $beforeLite = $script:PassCount
        $swLiteScenario = [System.Diagnostics.Stopwatch]::StartNew()
        Invoke-LitePackageScenario
        [void]$script:ScenarioStats.Add([pscustomobject]@{ Name = 'lite(v0.3.1-lite 启动/Node UI 仅取消)'; Assertions = ($script:PassCount - $beforeLite); Seconds = [math]::Round($swLiteScenario.Elapsed.TotalSeconds, 1); ApplyMs = 0; RestoreMs = 0; StartMs = 0; LiteMs = $script:LastScenarioLiteStartupMs })
    } else {
        Write-Info '已按 -SkipLite 跳过第 8 场景 G（lite 精简包启动/Node UI 取消）'
    }

    # 全测试前后 fixture 外部的同名 MaaEnd/MXU 进程 PID 集合必须完全一致（真实安装/真实运行中进程绝不被触碰）。
    $externalAfter = @(Get-ExternalMaaEndProcesses)
    Assert-SequenceEqual -Actual $externalAfter -Expected $script:ExternalMaaEndBefore -Message '全测试前后 fixture 外部同名 MaaEnd/MXU 进程 PID 集合完全不变（未触碰真实运行/安装）'

    $totalSec = Get-ElapsedSeconds
    Write-Step '全部场景通过'
    foreach ($stat in $script:ScenarioStats) {
        $extra = ''
        if ($stat.StartMs -gt 0) { $extra = (' | 启动 {0}ms' -f $stat.StartMs) }
        if ($stat.LiteMs -gt 0) { $extra += (' | lite启动 {0}ms' -f $stat.LiteMs) }
        Write-Host ("[SUMMARY] {0} | {1} 项断言 | {2:0.0}s | 应用 {3}ms | 还原 {4}ms{5}" -f $stat.Name, $stat.Assertions, $stat.Seconds, $stat.ApplyMs, $stat.RestoreMs, $extra)
    }
    Write-Host ("[OK] 真实 GUI 端到端回归通过：{0} 项断言 | {1} 个场景 | 总耗时 {2:0.0}s | 工具目录模式 {3}" -f $script:PassCount, $script:ScenarioStats.Count, $totalSec, $script:ToolHomeMode)
    $script:Success = $true
} catch {
    $script:ExitCode = 1
    Write-Host ''
    Write-Host ("[FAIL] {0}" -f $_.Exception.Message)
    try {
        if (-not [string]::IsNullOrWhiteSpace($script:LastDump)) {
            Update-StatusLabels -Dump $script:LastDump
            Write-Host '--- 最近一次主窗体状态标签 ---'
            if ($script:StatusLabels) {
                foreach ($k in @($script:StatusLabels.Keys)) { Write-Host ('  ' + $script:StatusLabels[$k]) }
            }
            Write-Host '--- 最近一次日志尾部 ---'
            Write-Host (Get-DumpLogText -Dump $script:LastDump -TailLines 30)
        }
        if (-not [string]::IsNullOrWhiteSpace($script:LastState)) {
            Write-Host '--- 最近一次 UIA 控件状态 ---'
            Write-Host $script:LastState
        }
    } catch { }
} finally {
    if ($script:DummyRoots) {
        foreach ($dr in @($script:DummyRoots)) {
            try { Stop-FixtureDummyProcesses -Root $dr } catch { }
        }
    }
    foreach ($proc in @($script:GuiProcs)) {
        try {
            if ($null -ne $proc) {
                $proc.Refresh()
                if (-not $proc.HasExited) {
                    Write-Host ("[INFO] 清理：终止本次测试启动且仍存活的 GUI 进程 pid={0}" -f $proc.Id)
                    try { $proc.Kill() } catch { }
                    [void]$proc.WaitForExit(3000)
                }
            }
        } catch { }
    }
    foreach ($name in @('LOCALAPPDATA', 'MAAEND_PATCHER_TOOL_HOME', 'MAAEND_PATCHER_HOME')) {
        try {
            $val = $script:EnvBackup[$name]
            if ($null -eq $val) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
            else { [Environment]::SetEnvironmentVariable($name, [string]$val, 'Process') }
        } catch { }
    }
    if ($null -ne $script:OldConsoleEncoding) { try { [Console]::OutputEncoding = $script:OldConsoleEncoding } catch { } }
    if (-not [string]::IsNullOrWhiteSpace($script:TempBase) -and (Test-Path -LiteralPath $script:TempBase)) {
        if ($script:Success -and -not $KeepTemp) {
            $removed = $false
            for ($i = 0; $i -lt 3 -and -not $removed; $i++) {
                try {
                    Remove-Item -LiteralPath $script:TempBase -Recurse -Force -ErrorAction Stop
                    $removed = $true
                } catch {
                    Start-Sleep -Milliseconds 300
                }
            }
            if ($removed) { Write-Host ("[INFO] 已清理临时目录：{0}" -f $script:TempBase) }
            else { Write-Host ("[WARN] 临时目录未能清理，请手动删除：{0}" -f $script:TempBase) }
        } else {
            Write-Host ("[INFO] 临时目录保留：{0}" -f $script:TempBase)
        }
    }
    $elapsedAll = Get-ElapsedSeconds
    if ($script:Success) {
        Write-Host ("[DONE] PASS | 断言 {0} 项 | 总耗时 {1:0.0}s" -f $script:PassCount, $elapsedAll)
    } else {
        Write-Host ("[DONE] FAIL | 已通过断言 {0} 项 | 总耗时 {1:0.0}s" -f $script:PassCount, $elapsedAll)
    }
}
exit $script:ExitCode
