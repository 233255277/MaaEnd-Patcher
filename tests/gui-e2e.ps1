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
    不读取、不启动、不修改真实 MaaEnd 安装目录；只清理本脚本启动的 GUI 进程与自己的临时目录。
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

.NOTES
    环境前提：
      * Windows PowerShell 5.1（脚本自身保持 UTF-8 BOM），交互式桌面会话（WinForms 窗口需可见，UIA 才能操作）；
      * 当前网络为非“按流量计费”连接。本脚本在 2026-12-19 的测试环境为“按流量计费的连接：否”；
        若系统处于计费网络，GUI 启动时的“自动阻止计费网络下载”会改写临时 fixture 的 cache，
        本脚本未针对该场景做断言（会如实失败而不是伪造通过）；
      * 管理员权限可选：非管理员会自动读取并确认“权限提示”。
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
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = '',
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
    param([string]$Root, [string]$LocalDir)
    foreach ($d in @('config', 'tasks\setting', 'tasks\pretasks', 'resource\pipeline', 'resource_adb\pipeline', 'agent')) {
        New-Item -ItemType Directory -Path (Join-Path $Root $d) -Force | Out-Null
    }
    New-Item -ItemType Directory -Path (Join-Path $LocalDir 'MaaEndPatcher') -Force | Out-Null

    Write-JsonFile -Path (Join-Path $Root 'interface.json') -Value ([ordered]@{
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
    Write-JsonFile -Path (Join-Path $Root 'tasks\pretasks\LaunchGamePC.json') -Value ([ordered]@{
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
    Write-JsonFile -Path (Join-Path $Root 'tasks\pretasks\LaunchCloudWeb.json') -Value ([ordered]@{
        pretask = [ordered]@{
            controller = @('CloudWeb')
            exec       = 'agent/go-service'
            args       = @('--pretask', 'LaunchCloudWeb')
            name       = 'LaunchCloudWeb'
            label      = '$pretask.LaunchCloudWeb.label'
            option     = @()
        }
    })
    Write-JsonFile -Path (Join-Path $Root 'tasks\CloseGamePC.json') -Value ([ordered]@{
        task = @([ordered]@{ name = 'CloseGamePC'; entry = 'CloseGamePC'; controller = @('Win32-Front') })
    })
    Write-JsonFile -Path (Join-Path $Root 'tasks\Crafting.json') -Value ([ordered]@{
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
    Write-JsonFile -Path (Join-Path $Root 'tasks\ItemTransfer.json') -Value ([ordered]@{
        task   = @([ordered]@{ name = 'ItemTransfer'; entry = 'ItemTransfer'; option = @('WhatToTransfer') })
        option = [ordered]@{
            WhatToTransfer = [ordered]@{ type = 'select'; cases = @([ordered]@{ name = 'All' }) }
        }
    })
    Write-JsonFile -Path (Join-Path $Root 'resource\pipeline\nodes.json') -Value ([ordered]@{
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
    Write-JsonFile -Path (Join-Path $Root 'resource_adb\pipeline\nodes.json') -Value ([ordered]@{})
    Write-JsonFile -Path (Join-Path $Root 'config\mxu-MaaEnd.json') -Value ([ordered]@{
        settings  = [ordered]@{
            preActionConnectDelaySec = 12
            hotkeys                 = [ordered]@{ globalEnabled = $true; screenshot = 'F8' }
            theme                   = 'dark'
        }
        instances = @([ordered]@{ name = 'Test'; controllerName = 'CloudWeb' })
    })
    Write-TextFile -Path (Join-Path $Root 'agent\go-service.exe') -Text ''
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
    Write-TextFile -Path (Join-Path $Root 'tasks\setting\Zipline.json') -Text $zipline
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

    $totalSec = Get-ElapsedSeconds
    Write-Step '全部阶段通过'
    Write-Host ("[OK] 真实 GUI 端到端回归通过：{0} 项断言 | 总耗时 {1:0.0}s | 应用 {2}ms | 还原 {3}ms | 工具目录模式 {4}" -f $script:PassCount, $totalSec, $applyMs, $restoreMs, $script:ToolHomeMode)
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
