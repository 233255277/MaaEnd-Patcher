# MaaEnd 补丁管理 GUI
# 依赖：Windows PowerShell 5.1+，Node.js（仅应用补丁时需要）
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# 默认 MaaEnd 目录：脚本所在目录
$script:DefaultRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:PatcherName = 'maaend-patcher.js'

# 备份文件 -> 目标相对路径（用于还原）
$script:BackupTargetMap = @{
    'interface.json'    = 'interface.json'
    'ItemTransfer.json' = 'tasks/ItemTransfer.json'
    'nodes.json'        = 'resource/pipeline/nodes.json'
    'mxu-MaaEnd.json'   = 'config/mxu-MaaEnd.json'
}

# 下载阻止状态：blocked 表示当前是否已禁止下载；blockSource 为 'manual' 或 'auto'
$script:blocked = $false
$script:blockSource = ''
# 自动阻止权限不足时只提示一次
$script:autoBlockWarned = $false

function Get-JsonFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        return Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        return $null
    }
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-NetworkMeteredStatus {
    try {
        [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime] | Out-Null
        $profile = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
        if (-not $profile) {
            return @{ Available = $false; Metered = $false; Detail = '未连接' }
        }

        $cost = $profile.GetConnectionCost()
        $costType = [int]$cost.NetworkCostType
        # Windows 系统设置中的“按流量计费的连接”开关：
        # 固定流量/按流量计费/接近上限/已超上限/漫游 都视为“是”
        $metered = ($costType -eq 2 -or $costType -eq 3) -or $cost.ApproachingDataLimit -or $cost.OverDataLimit -or $cost.Roaming

        if ($costType -eq 0) {
            $detail = '未知'
        } elseif ($metered) {
            $detail = '是'
        } else {
            $detail = '否'
        }

        return @{ Available = $true; Metered = $metered; Detail = $detail }
    } catch {
        return @{ Available = $false; Metered = $false; Detail = '无法获取' }
    }
}

function Test-DirectoryPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        return [bool](Test-Path -LiteralPath $Path -PathType Container)
    } catch {
        return $false
    }
}

function Test-FilePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        return [bool](Test-Path -LiteralPath $Path -PathType Leaf)
    } catch {
        return $false
    }
}

function Find-InterfacePath {
    param([string]$Root)
    if (-not (Test-DirectoryPath $Root)) { return $null }
    foreach ($relative in @('interface.json', 'assets/interface.json')) {
        $candidate = Join-Path $Root $relative
        if (Test-FilePath $candidate) { return $candidate }
    }
    return $null
}

function ConvertTo-NormalizedImportPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $normalized = $Path.Trim() -replace '\\', '/'
    $normalized = $normalized -replace '/+', '/'
    while ($normalized.StartsWith('./')) { $normalized = $normalized.Substring(2) }
    $normalized = $normalized.TrimStart('/')
    return $normalized.ToLowerInvariant()
}

function Test-ImportContains {
    param(
        $InterfaceData,
        [string]$RelativePath
    )
    if (-not $InterfaceData -or -not $InterfaceData.import) { return $false }
    $target = ConvertTo-NormalizedImportPath $RelativePath
    if (-not $target) { return $false }
    foreach ($entry in @($InterfaceData.import)) {
        if ($entry -is [string] -and (ConvertTo-NormalizedImportPath $entry) -eq $target) { return $true }
    }
    return $false
}

function Get-PatchStatus {
    param([string]$Root)
    $rootExists = $false
    if (-not [string]::IsNullOrWhiteSpace($Root)) {
        try { $rootExists = Test-Path -LiteralPath $Root -PathType Container } catch { $rootExists = $false }
    }
    $status = [ordered]@{
        Root           = $Root
        Exists         = $rootExists
        Version        = ''
        AutoUpdate     = '未知'
        AutoTeleport   = '未恢复'
        NodesReady     = '未就绪'
        LocalHotkey    = '未知'
        LaunchTasks    = '未启用'
        LegacyCrafting = '未启用'
        Patched        = $false
    }
    if (-not $status.Exists) { return $status }

    # interface.json 可能在根目录，也可能在 assets 子目录（v3.6 源码布局）；优先根目录。
    $interfacePath = Find-InterfacePath -Root $Root
    $assetRoot = if ($interfacePath) { Split-Path -Parent $interfacePath } else { $Root }
    $intf = if ($interfacePath) { Get-JsonFile $interfacePath } else { $null }
    if ($intf -and $intf.version) {
        $status.Version = [string]$intf.version
        $v = $status.Version -replace '^v',''
        if ($v -match '^(\d+\.\d+\.\d+)(?:-([0-9A-Za-z.-]+))?') {
            $pre = $Matches[2]
            if ($pre -and ($pre -notmatch '(^|[.])beta([.]|$)|(^|[.])rc([.]|$)')) {
                $status.AutoUpdate = '已禁用（非强制）'
            } else {
                $status.AutoUpdate = '未禁用（仍会自动更新）'
            }
        } else {
            $status.AutoUpdate = '未知'
        }
    }

    $itemFile = $null
    foreach ($candidate in @((Join-Path $assetRoot 'tasks/ItemTransfer.json'), (Join-Path $Root 'tasks/ItemTransfer.json'))) {
        if (Test-FilePath $candidate) { $itemFile = $candidate; break }
    }
    $item = if ($itemFile) { Get-JsonFile $itemFile } else { $null }
    if ($item -and $item.task -and $item.task[0] -and $item.task[0].option) {
        if (@($item.task[0].option) -contains 'AutoTeleport') {
            $status.AutoTeleport = '已恢复（默认关闭）'
        } else {
            $status.AutoTeleport = '未恢复（强制传送）'
        }
    }

    $nodesFile = $null
    foreach ($candidate in @('resource/pipeline/nodes.json', 'assets/resource/pipeline/nodes.json')) {
        $p = Join-Path $Root $candidate
        if (Test-FilePath $p) { $nodesFile = $p; break }
    }
    $nodes = if ($nodesFile) { Get-JsonFile $nodesFile } else { $null }
    if ($nodes -and $nodes.ItemTransfer -and $nodes.ItemTransfer.next) {
        if (@($nodes.ItemTransfer.next) -contains 'ItemTransferInBackpack') {
            $status.NodesReady = '已就绪'
        } else {
            $status.NodesReady = '未就绪'
        }
    }

    $cfgFile = $null
    foreach ($candidate in @('config/mxu-MaaEnd.json', 'config/mxu.json')) {
        $p = Join-Path $Root $candidate
        if (Test-FilePath $p) { $cfgFile = $p; break }
    }
    $cfg = if ($cfgFile) { Get-JsonFile $cfgFile } else { $null }
    if ($cfg -and $cfg.settings -and $cfg.settings.hotkeys) {
        if ($cfg.settings.hotkeys.globalEnabled -eq $false) {
            $status.LocalHotkey = '仅前台'
        } elseif ($cfg.settings.hotkeys.globalEnabled -eq $true) {
            $status.LocalHotkey = '全局'
        }
    }

    $launchImport = 'tasks/MaaEndPatcherLaunchTasks.json'
    if ($intf -and (Test-ImportContains -InterfaceData $intf -RelativePath $launchImport) -and
        (Test-FilePath (Join-Path $assetRoot $launchImport)) -and
        (Test-FilePath (Join-Path $assetRoot 'resource/MaaEndPatcherLaunchTask.ps1'))) {
        $status.LaunchTasks = '已启用'
    }

    $legacyImport = 'tasks/MaaEndPatcherLegacyCrafting.json'
    if ($intf -and (Test-ImportContains -InterfaceData $intf -RelativePath $legacyImport) -and
        (Test-FilePath (Join-Path $assetRoot $legacyImport))) {
        $status.LegacyCrafting = '已启用'
    } else {
        foreach ($nativeCandidate in @(
            (Join-Path $assetRoot 'tasks/SimpleProductionBatchStart.json'),
            (Join-Path $Root 'tasks/SimpleProductionBatchStart.json'),
            (Join-Path $Root 'assets/tasks/SimpleProductionBatchStart.json')
        )) {
            if (Test-FilePath $nativeCandidate) { $status.LegacyCrafting = '已原生支持'; break }
        }
    }

    $status.Patched = ($status.AutoUpdate -like '已禁用*') -and ($status.AutoTeleport -like '已恢复*') -and ($status.NodesReady -eq '已就绪')
    return $status
}

function Update-StatusDisplay {
    $root = $txtRoot.Text.Trim()
    $isAdmin = Test-IsAdministrator
    $adminText = if ($isAdmin) { '管理员' } else { '普通' }

    if (-not (Test-DirectoryPath $root)) {
        $lblVersion.Text = '版本：目录不存在'
        $lblAutoUpdate.Text = '自动更新：-'
        $lblTeleport.Text = '库存转移：-'
        $lblNodes.Text = '库存转移流程：-'
        $lblHotkey.Text = '快捷键：-'
        $lblLaunch.Text = '启动游戏任务：-'
        $lblLegacy.Text = '旧版制作兼容：-'
        $lblSummary.Text = '补丁状态：目录无效'
        $lblAdmin.Text = "权限：$adminText"
        $lblAdmin.ForeColor = if ($isAdmin) { [System.Drawing.Color]::ForestGreen } else { [System.Drawing.Color]::Firebrick }
        # 目录暂时无效（例如用户正在编辑路径）时保留各复选框，避免清空用户选择。
        return
    }

    $s = Get-PatchStatus -Root $root
    $lblVersion.Text = "版本：$($s.Version)"
    $lblAutoUpdate.Text = "自动更新：$($s.AutoUpdate)"
    $lblTeleport.Text = "库存转移：$($s.AutoTeleport)"
    $lblNodes.Text = "库存转移流程：$($s.NodesReady)"
    $lblHotkey.Text = "快捷键：$($s.LocalHotkey)"
    $lblLaunch.Text = "启动游戏任务：$($s.LaunchTasks)"
    $lblLegacy.Text = "旧版制作兼容：$($s.LegacyCrafting)"
    $lblAdmin.Text = "权限：$adminText"
    $lblAdmin.ForeColor = if ($isAdmin) { [System.Drawing.Color]::ForestGreen } else { [System.Drawing.Color]::Firebrick }
    if ($s.Patched) {
        $lblSummary.Text = '补丁状态：已是最新'
        $lblSummary.ForeColor = [System.Drawing.Color]::ForestGreen
    } else {
        $lblSummary.Text = '补丁状态：需要应用'
        $lblSummary.ForeColor = [System.Drawing.Color]::Firebrick
    }
    $chkAutoUpdate.Checked = ($s.AutoUpdate -like '已禁用*')
    $chkTeleport.Checked = ($s.AutoTeleport -like '已恢复*') -and ($s.NodesReady -eq '已就绪')
    $chkLocalHotkey.Checked = ($s.LocalHotkey -eq '仅前台')
    $chkLaunchOrder.Checked = ($s.LaunchTasks -eq '已启用')
    $chkLegacyCrafting.Checked = ($s.LegacyCrafting -eq '已启用')

    $net = Get-NetworkMeteredStatus
    $lblNetwork.Text = "按流量计费的连接：$($net.Detail)"
    if (-not $net.Available) {
        $lblNetwork.ForeColor = [System.Drawing.Color]::DimGray
    } elseif ($net.Metered) {
        $lblNetwork.ForeColor = [System.Drawing.Color]::Firebrick
    } else {
        $lblNetwork.ForeColor = [System.Drawing.Color]::ForestGreen
    }
}

function Write-Log {
    param([string]$Message)
    $txtLog.AppendText("[$(Get-Date -Format 'HH:mm:ss')] $Message`r`n")
}

function Invoke-CacheBlockScript {
    param(
        [string]$ScriptPath,
        [string]$Action,
        [string]$Root
    )
    try {
        # 合并 stderr 时不应因调用方的 ErrorActionPreference=Stop 提前抛出，必须读取真实退出码。
        $ErrorActionPreference = 'Continue'
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath -Action $Action -MaaEndDir $Root 2>&1 | Out-String
        $exitCode = $LASTEXITCODE
        return [PSCustomObject]@{
            ExitCode = $exitCode
            Output   = ([string]$output).Trim()
        }
    } catch {
        return [PSCustomObject]@{
            ExitCode = -1
            Output   = $_.Exception.Message
        }
    }
}

function Invoke-Patcher {
    param(
        [string]$Root,
        [string[]]$Actions
    )
    if (-not (Find-InterfacePath -Root $Root)) {
        Write-Log "错误：$Root 不是有效的 MaaEnd 目录（未找到 interface.json）"
        return $false
    }
    $node = (Get-Command node.exe -ErrorAction SilentlyContinue)
    if (-not $node) {
        Write-Log '错误：未找到 Node.js，请先安装 https://nodejs.org/'
        [System.Windows.Forms.MessageBox]::Show('未找到 Node.js，请先安装。', 'MaaEnd 补丁工具', 'OK', 'Error') | Out-Null
        return $false
    }

    $patcher = Join-Path $Root $script:PatcherName
    if (-not (Test-Path -LiteralPath $patcher)) {
        $patcher = Join-Path $script:DefaultRoot $script:PatcherName
    }
    if (-not (Test-Path -LiteralPath $patcher)) {
        Write-Log "错误：找不到 $script:PatcherName"
        return $false
    }

    if (-not $Actions -or $Actions.Count -eq 0) {
        Write-Log '没有需要执行的补丁动作。'
        return $true
    }

    $argList = @($patcher, $Root) + $Actions
    Write-Log "正在执行补丁动作：$($Actions -join ', ')"
    $prevEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        # 把 stderr 的 NativeCommandError 转回纯文本，避免结果框显示 PowerShell 调用栈。
        $output = & $node.Source @argList 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { $_.ToString() }
        } | Out-String
    } finally {
        [Console]::OutputEncoding = $prevEncoding
    }
    Write-Log $output.Trim()
    return $LASTEXITCODE -eq 0
}

function Sync-PatchState {
    param([string]$Root)
    $s = Get-PatchStatus -Root $Root
    if (-not $s.Exists) {
        Write-Log "错误：$Root 不是有效的 MaaEnd 目录"
        return $false
    }
    if (-not (Find-InterfacePath -Root $Root)) {
        Write-Log "错误：$Root 不是有效的 MaaEnd 目录（未找到 interface.json）"
        return $false
    }
    $actions = @()

    $autoUpdateEnabled = $s.AutoUpdate -like '已禁用*'
    if ($chkAutoUpdate.Checked -and -not $autoUpdateEnabled) {
        $actions += '--auto-update'
    } elseif (-not $chkAutoUpdate.Checked -and $autoUpdateEnabled) {
        $actions += '--revert-auto-update'
    }

    $teleportEnabled = ($s.AutoTeleport -like '已恢复*') -and ($s.NodesReady -eq '已就绪')
    if ($chkTeleport.Checked -and -not $teleportEnabled) {
        $actions += '--teleport'
    } elseif (-not $chkTeleport.Checked -and $teleportEnabled) {
        $actions += '--revert-teleport'
    }

    $localHotkeyEnabled = ($s.LocalHotkey -eq '仅前台')
    if ($chkLocalHotkey.Checked -and -not $localHotkeyEnabled) {
        $actions += '--local-hotkey'
    } elseif (-not $chkLocalHotkey.Checked -and $localHotkeyEnabled) {
        $actions += '--revert-local-hotkey'
    }

    $launchEnabled = ($s.LaunchTasks -eq '已启用')
    if ($chkLaunchOrder.Checked -and -not $launchEnabled) {
        $actions += '--launch-order'
    } elseif (-not $chkLaunchOrder.Checked -and $launchEnabled) {
        $actions += '--revert-launch-order'
    }

    if ($s.LegacyCrafting -eq '已原生支持') {
        # 原生已提供旧版制作入口，不安装也不撤销兼容补丁。
        if ($chkLegacyCrafting.Checked) {
            Write-Log '当前 MaaEnd 已原生支持旧版简易制作/批量制作，无需应用兼容补丁。'
        }
    } elseif ($chkLegacyCrafting.Checked -and $s.LegacyCrafting -ne '已启用') {
        $actions += '--legacy-crafting'
    } elseif (-not $chkLegacyCrafting.Checked -and $s.LegacyCrafting -eq '已启用') {
        $actions += '--revert-legacy-crafting'
    }

    $needsPatch = $actions.Count -gt 0
    # 每次应用/启动都顺带清除下载来源阻止标记（Mark of the Web），
    # 避免 MaaEnd 更新或重新解压后又被 Windows 视为不受信任。
    $actions += '--unblock-files'
    if (-not $needsPatch) {
        Write-Log '当前补丁状态与开关一致，将检查并解除 Windows 文件阻止标记。'
    }
    return Invoke-Patcher -Root $Root -Actions $actions
}

function Invoke-CheckUpdate {
    param(
        [string]$Root,
        [string]$Channel,
        [string]$Source,
        [string]$Cdk
    )
    if (-not (Find-InterfacePath -Root $Root)) {
        Write-Log "错误：$Root 不是有效的 MaaEnd 目录（未找到 interface.json）"
        return
    }

    $sourceArg = 'auto'
    $sourceDisplay = '自动'
    switch ($Source) {
        'GitHub' { $sourceArg = 'github'; $sourceDisplay = 'GitHub' }
        'MaaEnd 官网' { $sourceArg = 'official'; $sourceDisplay = 'MaaEnd 官网' }
        'Mirror酱（CDK）' { $sourceArg = 'mirror'; $sourceDisplay = 'Mirror酱（CDK）' }
        default { $sourceArg = 'auto'; $sourceDisplay = '自动' }
    }
    $cdkText = if ($Cdk) { $Cdk.Trim() } else { '' }
    if ($sourceArg -eq 'mirror' -and -not $cdkText) {
        Write-Log '使用 Mirror酱方式检查更新需要提供 CDK，请先在 CDK 输入框填写。'
        [System.Windows.Forms.MessageBox]::Show(
            "使用 Mirror酱（CDK）方式检查更新需要提供 CDK。`n请在 CDK 输入框填写你的 Mirror酱 CDK 后重试。",
            '需要 CDK',
            'OK',
            'Warning'
        ) | Out-Null
        return
    }

    # 计费网络提醒
    $net = Get-NetworkMeteredStatus
    if ($net.Metered) {
        $choice = [System.Windows.Forms.MessageBox]::Show(
            "当前系统「按流量计费的连接」为「$($net.Detail)」。`n检查更新可能消耗移动流量，是否继续？",
            '计费网络提醒',
            'YesNo',
            'Warning'
        )
        if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) {
            Write-Log '用户取消检查更新（当前为计费网络）。'
            return
        }
    }

    $node = (Get-Command node.exe -ErrorAction SilentlyContinue)
    if (-not $node) {
        Write-Log '错误：未找到 Node.js，请先安装 https://nodejs.org/'
        [System.Windows.Forms.MessageBox]::Show('未找到 Node.js，请先安装。', 'MaaEnd 补丁工具', 'OK', 'Error') | Out-Null
        return
    }

    $script = Join-Path $Root 'maaend-check-update.js'
    if (-not (Test-Path -LiteralPath $script)) {
        $script = Join-Path $script:DefaultRoot 'maaend-check-update.js'
    }
    if (-not (Test-Path -LiteralPath $script)) {
        Write-Log '错误：找不到 maaend-check-update.js'
        return
    }

    $argList = @($script, $Root)
    # 中文频道名 -> MirrorChyan 频道参数
    $channelArg = ''
    switch ($Channel) {
        '正式版' { $channelArg = 'stable' }
        '公测版' { $channelArg = 'beta' }
        default  { $channelArg = '' }
    }
    if ($channelArg) {
        $argList += $channelArg
    }
    if ($sourceArg -ne 'auto') {
        $argList += @('--source', $sourceArg)
    }

    $channelDisplay = if ($Channel -and $Channel -ne '自动') { $Channel } else { '自动' }
    Write-Log "正在检查更新（频道：$channelDisplay，方式：$sourceDisplay）..."
    $prevEncoding = [Console]::OutputEncoding
    $prevCdkEnv = [Environment]::GetEnvironmentVariable('MIRRORCHYAN_CDK', 'Process')
    $checkExitCode = 0
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        # CDK 只通过子进程环境变量传递，不出现在命令行参数和日志中。
        [Environment]::SetEnvironmentVariable('MIRRORCHYAN_CDK', $cdkText, 'Process')
        # 把 stderr 的 NativeCommandError 转回纯文本，避免结果框显示 PowerShell 调用栈。
        $output = & $node.Source @argList 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { $_.ToString() }
        } | Out-String
        $checkExitCode = $LASTEXITCODE
    } finally {
        [Environment]::SetEnvironmentVariable('MIRRORCHYAN_CDK', $prevCdkEnv, 'Process')
        [Console]::OutputEncoding = $prevEncoding
    }

    # 直接用整个输出解析 JSON
    $info = $null
    try {
        $info = $output | ConvertFrom-Json
    } catch {
        $info = $null
    }

    if ($info) {
        $msg = "当前版本：$($info.current)`n"
        $msg += "最新版本：$($info.latest)`n"
        $msg += "频道：$($info.channel)`n"
        if ($info.hasUpdate) {
            $msg += "结果：发现新版本！`n"
            if ($info.downloadUrl) {
                $msg += "下载链接：`n$($info.downloadUrl)`n"
            } elseif ($sourceArg -eq 'mirror') {
                $msg += "未获取到下载链接，请确认填写了有效的 Mirror酱 CDK。`n"
            }
            if ($info.releaseNote) {
                $msg += "`n更新日志：`n$($info.releaseNote)"
            }
        } else {
            $msg += '结果：已是最新版本。'
        }
        Write-Log "检查更新完成：当前=$($info.current)，最新=$($info.latest)，有更新=$($info.hasUpdate)，来源=$($info.downloadSource)"
        [System.Windows.Forms.MessageBox]::Show($msg, '检查更新结果', 'OK', 'Information') | Out-Null
        return
    }

    $brief = $output.Trim()
    if ($brief.Length -gt 500) {
        $brief = $brief.Substring(0, 500) + '...'
    }
    if ($checkExitCode -ne 0) {
        Write-Log "检查更新失败：$brief"
        [System.Windows.Forms.MessageBox]::Show($brief, '检查更新失败', 'OK', 'Warning') | Out-Null
    } else {
        Write-Log "检查更新输出解析失败：$brief"
        [System.Windows.Forms.MessageBox]::Show($brief, '检查更新结果', 'OK', 'Warning') | Out-Null
    }
}

function Get-NormalizedRootPrefix {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { return $null }
    try {
        $full = [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
        return ($full + '\')
    } catch {
        return $null
    }
}

function Test-PathUnderRoot {
    param(
        [string]$Path,
        [string]$RootPrefix
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($RootPrefix)) { return $false }
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
    } catch {
        return $false
    }
    return $full.StartsWith($RootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
}

function Stop-MaaEndProcess {
    param([string]$Root)
    if (-not $Root) { $Root = $txtRoot.Text.Trim() }
    if ([string]::IsNullOrWhiteSpace($Root)) { return $true }

    $rootPrefix = Get-NormalizedRootPrefix -Root $Root
    if (-not $rootPrefix) {
        Write-Log "错误：无法解析 MaaEnd 目录：$Root"
        return $false
    }

    $targets = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        ($_.ProcessName -like 'MaaEnd*' -or $_.ProcessName -like 'MXU*') -and
        $_.Path -and
        (Test-PathUnderRoot -Path $_.Path -RootPrefix $rootPrefix)
    })
    if ($targets.Count -eq 0) {
        return $true
    }

    $targetIds = @($targets | ForEach-Object { $_.Id })
    $names = (($targets | Select-Object -ExpandProperty ProcessName -Unique) -join ', ')
    Write-Log "检测到 MaaEnd/MXU 相关进程正在运行（$names），正在全部结束以释放文件并确保补丁生效..."
    $targets | Stop-Process -Force -ErrorAction SilentlyContinue

    # 只等待本次匹配到、且仍位于规范化 Root 路径边界内的进程；其他目录的同名进程不影响结果。
    $deadline = (Get-Date).AddSeconds(10)
    $remaining = @()
    do {
        Start-Sleep -Milliseconds 500
        $remaining = @(Get-Process -Id $targetIds -ErrorAction SilentlyContinue | Where-Object {
            ($_.ProcessName -like 'MaaEnd*' -or $_.ProcessName -like 'MXU*') -and
            $_.Path -and
            (Test-PathUnderRoot -Path $_.Path -RootPrefix $rootPrefix)
        })
    } while ($remaining.Count -gt 0 -and (Get-Date) -lt $deadline)

    if ($remaining.Count -gt 0) {
        $still = (($remaining | Select-Object -ExpandProperty ProcessName -Unique) -join ', ')
        Write-Log "错误：仍有进程无法结束（$still）。请以管理员身份运行本工具，或手动关闭 MaaEnd 后再试。"
        [System.Windows.Forms.MessageBox]::Show(
            "无法结束 MaaEnd/MXU 进程：$still`n`n请以管理员身份运行本工具，或手动关闭 MaaEnd 后再试。",
            '进程占用',
            'OK',
            'Error'
        ) | Out-Null
        return $false
    }
    return $true
}

function Invoke-AutoBlockCheck {
    if (-not $chkAutoBlock.Checked) { return }

    $root = $txtRoot.Text.Trim()
    if (-not (Test-DirectoryPath $root)) { return }

    $net = Get-NetworkMeteredStatus
    if (-not $net.Available) { return }

    $scriptPath = Join-Path $script:DefaultRoot 'MaaEndCacheBlock.ps1'
    if (-not (Test-FilePath $scriptPath)) {
        $scriptPath = Join-Path $root 'MaaEndCacheBlock.ps1'
    }
    if (-not (Test-FilePath $scriptPath)) { return }

    if ($net.Metered) {
        if (-not $script:blocked) {
            if (-not (Test-IsAdministrator)) {
                if (-not $script:autoBlockWarned) {
                    $script:autoBlockWarned = $true
                    $chkAutoBlock.Checked = $false
                    Write-Log '自动阻止需要管理员权限，已自动关闭自动阻止功能。'
                    [System.Windows.Forms.MessageBox]::Show(
                        "自动阻止计费网络下载需要管理员权限。`n当前未以管理员身份运行，已自动关闭该功能。",
                        '需要管理员',
                        'OK',
                        'Warning'
                    ) | Out-Null
                }
                return
            }
            Write-Log '检测到计费网络，正在自动禁止下载更新包...'
            $result = Invoke-CacheBlockScript -ScriptPath $scriptPath -Action 'Block' -Root $root
            if ($result.Output) { Write-Log $result.Output }
            if ($result.ExitCode -eq 0) {
                $script:blocked = $true
                $script:blockSource = 'auto'
                Write-Log '已自动禁止下载更新包。'
            } else {
                Write-Log "自动禁止下载更新包失败（退出码 $($result.ExitCode)），将在下次检测时重试。"
            }
        }
    } else {
        if ($script:blocked -and $script:blockSource -eq 'auto') {
            if (-not (Test-IsAdministrator)) {
                Write-Log '自动恢复失败：当前不是管理员，无法修改写入权限。'
                return
            }
            Write-Log '网络已非计费，正在自动恢复允许下载更新包...'
            $result = Invoke-CacheBlockScript -ScriptPath $scriptPath -Action 'Unblock' -Root $root
            if ($result.Output) { Write-Log $result.Output }
            if ($result.ExitCode -eq 0) {
                $script:blocked = $false
                $script:blockSource = ''
                Write-Log '已自动恢复允许下载更新包。'
            } else {
                Write-Log "自动恢复允许下载更新包失败（退出码 $($result.ExitCode)），将在下次检测时重试。"
            }
        }
    }
}

function Start-MaaEndApp {
    param([string]$Root)
    if (-not (Test-DirectoryPath $Root)) {
        Write-Log "错误：MaaEnd 目录为空或不存在：$Root"
        [System.Windows.Forms.MessageBox]::Show('MaaEnd 目录为空或不存在。', 'MaaEnd 补丁工具', 'OK', 'Error') | Out-Null
        return
    }
    $exePath = Join-Path $Root 'MaaEnd.exe'
    if (-not (Test-FilePath $exePath)) {
        Write-Log "错误：$Root 下没有 MaaEnd.exe"
        [System.Windows.Forms.MessageBox]::Show('没有找到 MaaEnd.exe。', 'MaaEnd 补丁工具', 'OK', 'Error') | Out-Null
        return
    }

    # 计费网络提醒：如果用户未勾选“禁用自动更新”，MaaEnd 启动后可能自动下载更新
    if (-not $chkAutoUpdate.Checked) {
        $net = Get-NetworkMeteredStatus
        if ($net.Metered) {
            $choice = [System.Windows.Forms.MessageBox]::Show(
                "当前系统「按流量计费的连接」为「$($net.Detail)」。`n自动更新补丁未启用，MaaEnd 启动后可能自动下载更新并消耗流量。`n是否仍然启动？",
                '计费网络提醒',
                'YesNo',
                'Warning'
            )
            if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) {
                Write-Log '用户取消启动（当前为计费网络）。'
                return
            }
        }
    }

    if (-not (Sync-PatchState -Root $Root)) {
        Write-Log '补丁同步未成功，不启动 MaaEnd。'
        return
    }
    Write-Log '正在启动 MaaEnd.exe ...'
    try {
        Start-Process -FilePath $exePath -WorkingDirectory $Root
    } catch {
        Write-Log "错误：启动 MaaEnd.exe 失败：$($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show("启动 MaaEnd.exe 失败：`n$($_.Exception.Message)", 'MaaEnd 补丁工具', 'OK', 'Error') | Out-Null
    }
}

function Show-RestoreDialog {
    param([string]$Root)
    if (-not (Test-DirectoryPath $Root)) {
        Write-Log "错误：MaaEnd 目录为空或不存在：$Root"
        [System.Windows.Forms.MessageBox]::Show('MaaEnd 目录为空或不存在，无法还原备份。', '还原备份', 'OK', 'Warning') | Out-Null
        return
    }
    $backupDir = Join-Path $Root 'cache\maaend-patcher-backup'
    if (-not (Test-DirectoryPath $backupDir)) {
        [System.Windows.Forms.MessageBox]::Show('没有找到备份目录。', '还原备份', 'OK', 'Information') | Out-Null
        return
    }

    $files = Get-ChildItem -LiteralPath $backupDir -File | Sort-Object LastWriteTime -Descending
    if (-not $files) {
        [System.Windows.Forms.MessageBox]::Show('备份目录为空。', '还原备份', 'OK', 'Information') | Out-Null
        return
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = '还原备份'
    $dlg.Size = New-Object System.Drawing.Size(560, 420)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = '选择要还原的备份（同名文件只显示最新一份）：'
    $lbl.Location = New-Object System.Drawing.Point(12, 12)
    $lbl.AutoSize = $true
    $dlg.Controls.Add($lbl)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Location = New-Object System.Drawing.Point(12, 40)
    $list.Size = New-Object System.Drawing.Size(520, 280)
    $list.SelectionMode = 'One'
    $dlg.Controls.Add($list)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = '还原选中'
    $btnOk.Location = New-Object System.Drawing.Point(340, 335)
    $btnOk.Size = New-Object System.Drawing.Size(90, 30)
    $dlg.Controls.Add($btnOk)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = '取消'
    $btnCancel.Location = New-Object System.Drawing.Point(442, 335)
    $btnCancel.Size = New-Object System.Drawing.Size(90, 30)
    $dlg.Controls.Add($btnCancel)

    # 按原始文件名分组（去掉时间戳前缀），每组取最新一份
    $groups = @($files | Group-Object { $_.Name -replace '^\d+-', '' } | ForEach-Object {
        $latest = $_.Group | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        $originalName = $_.Name
        $rel = $script:BackupTargetMap[$originalName]
        [PSCustomObject]@{
            File   = $latest
            Target = $rel
            Label  = if ($rel) { "$originalName  ->  $rel" } else { "$($latest.Name)  (未映射)" }
        }
    } | Sort-Object Label)

    foreach ($g in $groups) {
        [void]$list.Items.Add($g.Label)
    }

    $btnCancel.Add_Click({ $dlg.DialogResult = 'Cancel'; $dlg.Close() })
    $btnOk.Add_Click({
        if ($list.SelectedIndex -lt 0) {
            [System.Windows.Forms.MessageBox]::Show('请先选择一个备份。', '还原备份', 'OK', 'Warning') | Out-Null
            return
        }
        $g = $groups[$list.SelectedIndex]
        if (-not $g.Target) {
            [System.Windows.Forms.MessageBox]::Show('该备份无法自动识别目标位置，请手动还原。', '还原备份', 'OK', 'Warning') | Out-Null
            return
        }
        $target = Join-Path $Root $g.Target
        # 主路径不存在时尝试候选路径（与 patcher 保持一致）
        if (-not (Test-Path -LiteralPath $target)) {
            $altCandidates = @()
            if ($g.Target -eq 'resource/pipeline/nodes.json') {
                $altCandidates += 'assets/resource/pipeline/nodes.json'
            } elseif ($g.Target -eq 'config/mxu-MaaEnd.json') {
                $altCandidates += 'config/mxu.json'
            }
            foreach ($c in $altCandidates) {
                $alt = Join-Path $Root $c
                if (Test-Path -LiteralPath $alt) { $target = $alt; break }
            }
        }
        $targetDir = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $targetDir)) {
            New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
        }
        # 还原前先备份当前文件，避免覆盖用户后续修改
        if (Test-Path -LiteralPath $target) {
            $beforeName = "before-restore-$(Get-Date -Format 'yyyyMMddHHmmss')-$(Split-Path -Leaf $target)"
            Copy-Item -LiteralPath $target -Destination (Join-Path $backupDir $beforeName) -Force
            Write-Log "还原前已备份当前文件：$beforeName"
        }
        Copy-Item -LiteralPath $g.File.FullName -Destination $target -Force
        Write-Log "已还原：$($g.File.Name) -> $($g.Target)"
        [System.Windows.Forms.MessageBox]::Show("已还原：`n$($g.Target)", '还原备份', 'OK', 'Information') | Out-Null
        $dlg.DialogResult = 'OK'
        $dlg.Close()
    })

    [void]$dlg.ShowDialog()
}

function Get-ValidRootFromUi {
    $root = $txtRoot.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($root)) {
        Write-Log '错误：请先选择 MaaEnd 目录。'
        return $null
    }
    if (-not (Test-DirectoryPath $root)) {
        Write-Log "错误：目录不存在：$root"
        return $null
    }
    return $root
}

# ---------- 构建主窗体 ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'MaaEnd 补丁管理工具'
$form.Size = New-Object System.Drawing.Size(720, 728)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false

# 路径行
$lblRoot = New-Object System.Windows.Forms.Label
$lblRoot.Text = 'MaaEnd 目录：'
$lblRoot.Location = New-Object System.Drawing.Point(12, 18)
$lblRoot.AutoSize = $true
$form.Controls.Add($lblRoot)

$txtRoot = New-Object System.Windows.Forms.TextBox
$txtRoot.Location = New-Object System.Drawing.Point(110, 15)
$txtRoot.Size = New-Object System.Drawing.Size(470, 23)
$txtRoot.Text = $script:DefaultRoot
$form.Controls.Add($txtRoot)

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = '浏览...'
$btnBrowse.Location = New-Object System.Drawing.Point(590, 14)
$btnBrowse.Size = New-Object System.Drawing.Size(90, 25)
$form.Controls.Add($btnBrowse)

# 状态区域
$grpStatus = New-Object System.Windows.Forms.GroupBox
$grpStatus.Text = '补丁状态'
$grpStatus.Location = New-Object System.Drawing.Point(12, 55)
$grpStatus.Size = New-Object System.Drawing.Size(668, 220)
$form.Controls.Add($grpStatus)

$lblVersion = New-Object System.Windows.Forms.Label
$lblVersion.Text = '版本：-'
$lblVersion.Location = New-Object System.Drawing.Point(15, 22)
$lblVersion.AutoSize = $true
$grpStatus.Controls.Add($lblVersion)

$lblAutoUpdate = New-Object System.Windows.Forms.Label
$lblAutoUpdate.Text = '自动更新：-'
$lblAutoUpdate.Location = New-Object System.Drawing.Point(15, 48)
$lblAutoUpdate.AutoSize = $true
$grpStatus.Controls.Add($lblAutoUpdate)

$lblTeleport = New-Object System.Windows.Forms.Label
$lblTeleport.Text = '库存转移：-'
$lblTeleport.Location = New-Object System.Drawing.Point(15, 74)
$lblTeleport.AutoSize = $true
$grpStatus.Controls.Add($lblTeleport)

$lblNodes = New-Object System.Windows.Forms.Label
$lblNodes.Text = '库存转移流程：-'
$lblNodes.Location = New-Object System.Drawing.Point(15, 100)
$lblNodes.AutoSize = $true
$grpStatus.Controls.Add($lblNodes)

$lblHotkey = New-Object System.Windows.Forms.Label
$lblHotkey.Text = '快捷键：-'
$lblHotkey.Location = New-Object System.Drawing.Point(15, 126)
$lblHotkey.AutoSize = $true
$grpStatus.Controls.Add($lblHotkey)

$lblLaunch = New-Object System.Windows.Forms.Label
$lblLaunch.Text = '启动游戏任务：-'
$lblLaunch.Location = New-Object System.Drawing.Point(15, 152)
$lblLaunch.AutoSize = $true
$grpStatus.Controls.Add($lblLaunch)

$lblLegacy = New-Object System.Windows.Forms.Label
$lblLegacy.Text = '旧版制作兼容：-'
$lblLegacy.Location = New-Object System.Drawing.Point(15, 178)
$lblLegacy.AutoSize = $true
$grpStatus.Controls.Add($lblLegacy)

$lblSummary = New-Object System.Windows.Forms.Label
$lblSummary.Text = '补丁状态：-'
$lblSummary.Location = New-Object System.Drawing.Point(330, 22)
$lblSummary.AutoSize = $true
$lblSummary.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$grpStatus.Controls.Add($lblSummary)

$chkAutoUpdate = New-Object System.Windows.Forms.CheckBox
$chkAutoUpdate.Text = '修改版本后缀'
$chkAutoUpdate.Location = New-Object System.Drawing.Point(330, 48)
$chkAutoUpdate.AutoSize = $true
$grpStatus.Controls.Add($chkAutoUpdate)

$chkTeleport = New-Object System.Windows.Forms.CheckBox
$chkTeleport.Text = '库存转移移除强制传送'
$chkTeleport.Location = New-Object System.Drawing.Point(330, 74)
$chkTeleport.AutoSize = $true
$grpStatus.Controls.Add($chkTeleport)

$lblNetwork = New-Object System.Windows.Forms.Label
$lblNetwork.Text = '按流量计费的连接：检测中...'
$lblNetwork.Location = New-Object System.Drawing.Point(330, 100)
$lblNetwork.AutoSize = $true
$grpStatus.Controls.Add($lblNetwork)

$chkLocalHotkey = New-Object System.Windows.Forms.CheckBox
$chkLocalHotkey.Text = '快捷键仅 MaaEnd 前台生效'
$chkLocalHotkey.Location = New-Object System.Drawing.Point(330, 126)
$chkLocalHotkey.AutoSize = $true
$grpStatus.Controls.Add($chkLocalHotkey)

$chkLaunchOrder = New-Object System.Windows.Forms.CheckBox
$chkLaunchOrder.Text = '解除启动游戏置顶限制'
$chkLaunchOrder.Location = New-Object System.Drawing.Point(330, 152)
$chkLaunchOrder.AutoSize = $true
$grpStatus.Controls.Add($chkLaunchOrder)

$chkLegacyCrafting = New-Object System.Windows.Forms.CheckBox
$chkLegacyCrafting.Text = '兼容旧版简易制作/批量制作'
$chkLegacyCrafting.Location = New-Object System.Drawing.Point(330, 178)
$chkLegacyCrafting.AutoSize = $true
$grpStatus.Controls.Add($chkLegacyCrafting)

# 日志
$grpLog = New-Object System.Windows.Forms.GroupBox
$grpLog.Text = '日志'
$grpLog.Location = New-Object System.Drawing.Point(12, 287)
$grpLog.Size = New-Object System.Drawing.Size(668, 228)
$form.Controls.Add($grpLog)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.Location = New-Object System.Drawing.Point(12, 22)
$txtLog.Size = New-Object System.Drawing.Size(640, 195)
$grpLog.Controls.Add($txtLog)

# 按钮
$btnApply = New-Object System.Windows.Forms.Button
$btnApply.Text = '应用补丁'
$btnApply.Location = New-Object System.Drawing.Point(12, 525)
$btnApply.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnApply)

$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = '启动 MaaEnd'
$btnStart.Location = New-Object System.Drawing.Point(132, 525)
$btnStart.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnStart)

$btnRestore = New-Object System.Windows.Forms.Button
$btnRestore.Text = '还原备份'
$btnRestore.Location = New-Object System.Drawing.Point(252, 525)
$btnRestore.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnRestore)

$btnOpen = New-Object System.Windows.Forms.Button
$btnOpen.Text = '打开目录'
$btnOpen.Location = New-Object System.Drawing.Point(372, 525)
$btnOpen.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnOpen)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = '刷新状态'
$btnRefresh.Location = New-Object System.Drawing.Point(492, 525)
$btnRefresh.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnRefresh)

# 第二行：检查更新
$lblChannel = New-Object System.Windows.Forms.Label
$lblChannel.Text = '更新频道：'
$lblChannel.Location = New-Object System.Drawing.Point(12, 580)
$lblChannel.AutoSize = $true
$form.Controls.Add($lblChannel)

$cmbChannel = New-Object System.Windows.Forms.ComboBox
$cmbChannel.DropDownStyle = 'DropDownList'
$cmbChannel.Items.AddRange(@('自动', '正式版', '公测版'))
$cmbChannel.Location = New-Object System.Drawing.Point(78, 576)
$cmbChannel.Size = New-Object System.Drawing.Size(86, 25)
$cmbChannel.SelectedItem = '自动'
$form.Controls.Add($cmbChannel)

$lblSource = New-Object System.Windows.Forms.Label
$lblSource.Text = '更新方式：'
$lblSource.Location = New-Object System.Drawing.Point(172, 580)
$lblSource.AutoSize = $true
$form.Controls.Add($lblSource)

$cmbSource = New-Object System.Windows.Forms.ComboBox
$cmbSource.DropDownStyle = 'DropDownList'
$cmbSource.Items.AddRange(@('自动', 'GitHub', 'MaaEnd 官网', 'Mirror酱（CDK）'))
$cmbSource.Location = New-Object System.Drawing.Point(240, 576)
$cmbSource.Size = New-Object System.Drawing.Size(124, 25)
$cmbSource.SelectedItem = '自动'
$form.Controls.Add($cmbSource)

$lblCdk = New-Object System.Windows.Forms.Label
$lblCdk.Text = 'CDK：'
$lblCdk.Location = New-Object System.Drawing.Point(370, 580)
$lblCdk.AutoSize = $true
$form.Controls.Add($lblCdk)

$txtCdk = New-Object System.Windows.Forms.TextBox
$txtCdk.Location = New-Object System.Drawing.Point(410, 576)
$txtCdk.Size = New-Object System.Drawing.Size(136, 25)
$txtCdk.UseSystemPasswordChar = $true
$form.Controls.Add($txtCdk)

$btnCheckUpdate = New-Object System.Windows.Forms.Button
$btnCheckUpdate.Text = '检查更新'
$btnCheckUpdate.Location = New-Object System.Drawing.Point(552, 570)
$btnCheckUpdate.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnCheckUpdate)

$toolTipUpdate = New-Object System.Windows.Forms.ToolTip
$toolTipUpdate.SetToolTip($cmbSource, '自动：GitHub → MaaEnd 官网 → Mirror酱；也可单独指定更新方式。')
$toolTipUpdate.SetToolTip($txtCdk, 'Mirror酱方式需要填写 CDK。CDK 仅随本次检查通过环境变量传递，不保存、不写入日志。')

$lblAdmin = New-Object System.Windows.Forms.Label
$lblAdmin.Text = '权限：检测中...'
$lblAdmin.Location = New-Object System.Drawing.Point(500, 667)
$lblAdmin.AutoSize = $true
$form.Controls.Add($lblAdmin)

# 第三行：下载控制（手动阻止）
$lblBlock = New-Object System.Windows.Forms.Label
$lblBlock.Text = '下载控制：'
$lblBlock.Location = New-Object System.Drawing.Point(12, 623)
$lblBlock.AutoSize = $true
$form.Controls.Add($lblBlock)

$btnBlockDownload = New-Object System.Windows.Forms.Button
$btnBlockDownload.Text = '禁止下载更新包'
$btnBlockDownload.Location = New-Object System.Drawing.Point(90, 615)
$btnBlockDownload.Size = New-Object System.Drawing.Size(130, 35)
$form.Controls.Add($btnBlockDownload)

$btnUnblockDownload = New-Object System.Windows.Forms.Button
$btnUnblockDownload.Text = '恢复允许下载更新包'
$btnUnblockDownload.Location = New-Object System.Drawing.Point(230, 615)
$btnUnblockDownload.Size = New-Object System.Drawing.Size(150, 35)
$form.Controls.Add($btnUnblockDownload)

$btnUnblockFiles = New-Object System.Windows.Forms.Button
$btnUnblockFiles.Text = '解除文件阻止标记'
$btnUnblockFiles.Location = New-Object System.Drawing.Point(400, 615)
$btnUnblockFiles.Size = New-Object System.Drawing.Size(160, 35)
$form.Controls.Add($btnUnblockFiles)

# 第四行：自动阻止计费网络下载
$chkAutoBlock = New-Object System.Windows.Forms.CheckBox
$chkAutoBlock.Text = '自动阻止计费网络下载'
$chkAutoBlock.Location = New-Object System.Drawing.Point(12, 663)
$chkAutoBlock.AutoSize = $true
$chkAutoBlock.Checked = $true
$form.Controls.Add($chkAutoBlock)

$lblAutoInterval = New-Object System.Windows.Forms.Label
$lblAutoInterval.Text = '检测周期(秒)'
$lblAutoInterval.Location = New-Object System.Drawing.Point(220, 667)
$lblAutoInterval.AutoSize = $true
$form.Controls.Add($lblAutoInterval)

$txtAutoInterval = New-Object System.Windows.Forms.TextBox
$txtAutoInterval.Text = '60'
$txtAutoInterval.Location = New-Object System.Drawing.Point(310, 663)
$txtAutoInterval.Size = New-Object System.Drawing.Size(50, 23)
$form.Controls.Add($txtAutoInterval)

# 事件
$btnBrowse.Add_Click({
    $folder = New-Object System.Windows.Forms.FolderBrowserDialog
    $folder.Description = '选择 MaaEnd 安装目录'
    $currentRoot = $txtRoot.Text.Trim()
    if (Test-DirectoryPath $currentRoot) { $folder.SelectedPath = $currentRoot }
    if ($folder.ShowDialog() -eq 'OK') {
        $txtRoot.Text = $folder.SelectedPath
        Update-StatusDisplay
    }
})

$btnApply.Add_Click({
    $root = Get-ValidRootFromUi
    if (-not $root) { return }
    if (-not (Find-InterfacePath -Root $root)) {
        Write-Log "错误：$root 不是有效的 MaaEnd 目录（未找到 interface.json）。"
        return
    }
    if (-not (Stop-MaaEndProcess -Root $root)) {
        Write-Log '已中止补丁：MaaEnd/MXU 进程无法结束。'
        return
    }
    if (Sync-PatchState -Root $root) {
        Write-Log '补丁同步完成。MaaEnd 进程已结束，下次启动时生效。'
    } else {
        Write-Log '补丁同步失败。'
    }
    Update-StatusDisplay
})

$btnStart.Add_Click({
    $root = $txtRoot.Text.Trim()
    Start-MaaEndApp -Root $root
    Update-StatusDisplay
})

$btnRestore.Add_Click({
    $root = $txtRoot.Text.Trim()
    Show-RestoreDialog -Root $root
    Update-StatusDisplay
})

$btnOpen.Add_Click({
    $root = Get-ValidRootFromUi
    if (-not $root) { return }
    try {
        Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$root`""
    } catch {
        Write-Log "错误：无法打开目录：$($_.Exception.Message)"
    }
})

$btnRefresh.Add_Click({ Update-StatusDisplay })

$chkAutoUpdate.Add_Click({
    if ($chkAutoUpdate.Checked) {
        [System.Windows.Forms.MessageBox]::Show(
            "修改版本后缀后，MXU 会将当前版本识别为调试版本：`n`n- 禁用自动更新`n- 禁用数据上报（Telemetry）`n`n手动检查更新仍可通过本工具的「检查更新」按钮进行。",
            '提示',
            'OK',
            'Information'
        ) | Out-Null
    }
})

$btnCheckUpdate.Add_Click({
    $root = Get-ValidRootFromUi
    if (-not $root) { return }
    $channel = [string]$cmbChannel.SelectedItem
    $source = [string]$cmbSource.SelectedItem
    $cdk = $txtCdk.Text
    Invoke-CheckUpdate -Root $root -Channel $channel -Source $source -Cdk $cdk
})

$btnBlockDownload.Add_Click({
    $root = Get-ValidRootFromUi
    if (-not $root) { return }
    if (-not (Test-IsAdministrator)) {
        [System.Windows.Forms.MessageBox]::Show('该操作需要管理员权限，请以管理员身份运行本工具。', '需要管理员', 'OK', 'Warning') | Out-Null
        return
    }
    $blockScript = Join-Path $script:DefaultRoot 'MaaEndCacheBlock.ps1'
    if (-not (Test-FilePath $blockScript)) {
        $blockScript = Join-Path $root 'MaaEndCacheBlock.ps1'
    }
    if (-not (Test-FilePath $blockScript)) {
        Write-Log '错误：找不到 MaaEndCacheBlock.ps1，无法执行禁止下载更新包操作。'
        [System.Windows.Forms.MessageBox]::Show('找不到 MaaEndCacheBlock.ps1，请确认脚本文件完整。', '禁止下载更新包', 'OK', 'Error') | Out-Null
        return
    }
    Write-Log '正在禁止下载更新包（重定向缓存并禁止 cache 写入）...'
    $result = Invoke-CacheBlockScript -ScriptPath $blockScript -Action 'Block' -Root $root
    if ($result.Output) { Write-Log $result.Output }
    if ($result.ExitCode -eq 0) {
        $script:blocked = $true
        $script:blockSource = 'manual'
        Write-Log '已禁止下载更新包。'
        $msg = if ($result.Output) { $result.Output } else { '操作完成：已禁止下载更新包。' }
        [System.Windows.Forms.MessageBox]::Show($msg, '禁止下载更新包', 'OK', 'Information') | Out-Null
    } else {
        Write-Log "禁止下载更新包失败（退出码 $($result.ExitCode)）。"
        $msg = if ($result.Output) { $result.Output } else { "操作失败（退出码 $($result.ExitCode)）。" }
        [System.Windows.Forms.MessageBox]::Show($msg, '禁止下载更新包', 'OK', 'Warning') | Out-Null
    }
})

$btnUnblockDownload.Add_Click({
    $root = Get-ValidRootFromUi
    if (-not $root) { return }
    if (-not (Test-IsAdministrator)) {
        [System.Windows.Forms.MessageBox]::Show('该操作需要管理员权限，请以管理员身份运行本工具。', '需要管理员', 'OK', 'Warning') | Out-Null
        return
    }
    $blockScript = Join-Path $script:DefaultRoot 'MaaEndCacheBlock.ps1'
    if (-not (Test-FilePath $blockScript)) {
        $blockScript = Join-Path $root 'MaaEndCacheBlock.ps1'
    }
    if (-not (Test-FilePath $blockScript)) {
        Write-Log '错误：找不到 MaaEndCacheBlock.ps1，无法执行恢复下载更新包操作。'
        [System.Windows.Forms.MessageBox]::Show('找不到 MaaEndCacheBlock.ps1，请确认脚本文件完整。', '恢复允许下载更新包', 'OK', 'Error') | Out-Null
        return
    }
    Write-Log '正在恢复允许下载更新包...'
    $result = Invoke-CacheBlockScript -ScriptPath $blockScript -Action 'Unblock' -Root $root
    if ($result.Output) { Write-Log $result.Output }
    if ($result.ExitCode -eq 0) {
        $script:blocked = $false
        $script:blockSource = ''
        Write-Log '已恢复允许下载更新包。'
        $msg = if ($result.Output) { $result.Output } else { '操作完成：已恢复允许下载更新包。' }
        [System.Windows.Forms.MessageBox]::Show($msg, '恢复允许下载更新包', 'OK', 'Information') | Out-Null
    } else {
        Write-Log "恢复允许下载更新包失败（退出码 $($result.ExitCode)）。"
        $msg = if ($result.Output) { $result.Output } else { "操作失败（退出码 $($result.ExitCode)）。" }
        [System.Windows.Forms.MessageBox]::Show($msg, '恢复允许下载更新包', 'OK', 'Warning') | Out-Null
    }
})

$btnUnblockFiles.Add_Click({
    $root = Get-ValidRootFromUi
    if (-not $root) { return }
    Write-Log '正在检查并解除 Windows 对 MaaEnd 文件的下载来源阻止标记（Mark of the Web）...'
    if (Invoke-Patcher -Root $root -Actions @('--unblock-files')) {
        Write-Log 'Windows 文件阻止标记检查完成（详见上方日志）。'
        [System.Windows.Forms.MessageBox]::Show(
            '已检查并解除 MaaEnd 目录中的 Windows 下载来源阻止标记（Mark of the Web）。',
            '解除文件阻止标记',
            'OK',
            'Information'
        ) | Out-Null
    }
})

$txtRoot.Add_TextChanged({ Update-StatusDisplay })

# 初始化
# 启动时检查管理员权限
if (-not (Test-IsAdministrator)) {
    [System.Windows.Forms.MessageBox]::Show(
        "当前不是以 Windows 管理员身份运行。`n`n本工具无需管理员权限也能正常运行，但是阻止下载以及关闭进程功能不可用。",
        '权限提示',
        'OK',
        'Warning'
    ) | Out-Null
}

[System.Windows.Forms.MessageBox]::Show(
    "用户须知：`n`n本补丁的开发初衷，是因为 MaaEnd 开发者精力有限，有些功能没有精力优化。本工具用于帮助优化以下问题：`n`n1. 本工具中所指的「管理员」，指的不是《明日方舟：终末地》中所指的管理员，而是 Windows 系统下的管理员。该工具无需管理员权限也能正常运行，但是阻止下载以及关闭进程功能不可用。`n2. 识别当前网络是否按流量计费：避免在个人热点等计费网络下自动下载全量更新包，浪费流量。`n3. 库存转移移除强制传送，恢复含气液体瓶子的支持：全物品爆仓玩法下，仓库中大量瓶子等物品会遮挡后方物品，导致正常装备/零件也无法被识别；旧版本可通过手动定位仓库位置绕过，新版本强制传送后无法手动定位。`n4. 该补丁未做任何代码混淆，包含 AI 生成代码，您可以使用人工或 AI 审阅代码。`n5. 即使该补丁对游戏本身没有任何影响，您也应当知晓：MaaEnd 本身是违反游戏用户使用协议的工具，使用前请自行评估风险。`n`n使用本补丁所引发的 bug 请勿联系 MaaEnd 的开发者，这是第三方补丁导致的 bug，不要干扰 MaaEnd 开发者。`n使用本补丁遇到 bug 时，请尝试删除 MaaEnd 目录，然后解压文件覆盖安装。`n`n当前补丁基于 MaaEnd v3.6 版本开发，已适配根目录与 assets 子目录两种 interface.json 布局，并新增「解除启动游戏置顶限制」「兼容旧版简易制作/批量制作」功能。`n作者邮箱：3039053739@qq.com",
    '用户须知',
    'OK',
    'Information'
) | Out-Null

Update-StatusDisplay
Write-Log 'MaaEnd 补丁管理工具已启动。'
Write-Log "默认目录：$script:DefaultRoot"

# 自动阻止计费网络下载：默认每 60 秒检查一次，周期可在界面修改
$script:autoTimer = New-Object System.Windows.Forms.Timer
$script:autoTimer.Interval = 60000
$script:autoTimer.Add_Tick({
    $val = 0
    if ([int]::TryParse($txtAutoInterval.Text, [ref]$val) -and $val -gt 0) {
        $newInterval = $val * 1000
        if ($script:autoTimer.Interval -ne $newInterval) {
            $script:autoTimer.Interval = $newInterval
        }
    }
    Invoke-AutoBlockCheck
})
$script:autoTimer.Start()
Write-Log '自动阻止计费网络下载已启用（默认每 60 秒检查一次）。'

# 首次自动检查放到主窗体显示之后，避免窗体尚未显示就先弹出提示框。
$form.Add_Shown({
    Invoke-AutoBlockCheck
})

# 关闭窗口时停止定时器
$form.Add_FormClosing({
    if ($script:autoTimer) {
        $script:autoTimer.Stop()
    }
})

[void]$form.ShowDialog()
