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

function Get-PatchStatus {
    param([string]$Root)
    $status = [ordered]@{
        Root         = $Root
        Exists       = Test-Path -LiteralPath $Root
        Version      = ''
        AutoUpdate   = '未知'
        AutoTeleport = '未恢复'
        NodesReady   = '未就绪'
        LocalHotkey  = '未知'
        Patched      = $false
    }
    if (-not $status.Exists) { return $status }

    $intf = Get-JsonFile (Join-Path $Root 'interface.json')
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

    $item = Get-JsonFile (Join-Path $Root 'tasks/ItemTransfer.json')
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
        if (Test-Path -LiteralPath $p) { $nodesFile = $p; break }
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
        if (Test-Path -LiteralPath $p) { $cfgFile = $p; break }
    }
    $cfg = if ($cfgFile) { Get-JsonFile $cfgFile } else { $null }
    if ($cfg -and $cfg.settings -and $cfg.settings.hotkeys) {
        if ($cfg.settings.hotkeys.globalEnabled -eq $false) {
            $status.LocalHotkey = '仅前台'
        } elseif ($cfg.settings.hotkeys.globalEnabled -eq $true) {
            $status.LocalHotkey = '全局'
        }
    }

    $status.Patched = ($status.AutoUpdate -like '已禁用*') -and ($status.AutoTeleport -like '已恢复*') -and ($status.NodesReady -eq '已就绪')
    return $status
}

function Update-StatusDisplay {
    $root = $txtRoot.Text.Trim()
    $isAdmin = Test-IsAdministrator
    $adminText = if ($isAdmin) { '管理员' } else { '普通' }

    if (-not (Test-Path -LiteralPath $root)) {
        $lblVersion.Text = '版本：目录不存在'
        $lblAutoUpdate.Text = '自动更新：-'
        $lblTeleport.Text = '库存转移：-'
        $lblNodes.Text = '库存转移流程：-'
        $lblHotkey.Text = '快捷键：-'
        $lblSummary.Text = '补丁状态：目录无效'
        $lblAdmin.Text = "权限：$adminText"
        $lblAdmin.ForeColor = if ($isAdmin) { [System.Drawing.Color]::ForestGreen } else { [System.Drawing.Color]::Firebrick }
        $chkAutoUpdate.Checked = $false
        $chkTeleport.Checked = $false
        $chkLocalHotkey.Checked = $false
        return
    }

    $s = Get-PatchStatus -Root $root
    $lblVersion.Text = "版本：$($s.Version)"
    $lblAutoUpdate.Text = "自动更新：$($s.AutoUpdate)"
    $lblTeleport.Text = "库存转移：$($s.AutoTeleport)"
    $lblNodes.Text = "库存转移流程：$($s.NodesReady)"
    $lblHotkey.Text = "快捷键：$($s.LocalHotkey)"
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

function Invoke-Patcher {
    param(
        [string]$Root,
        [string[]]$Actions
    )
    if (-not (Test-Path -LiteralPath (Join-Path $Root 'interface.json'))) {
        Write-Log "错误：$Root 不是有效的 MaaEnd 目录"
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
        $output = & $node.Source @argList 2>&1 | Out-String
    } finally {
        [Console]::OutputEncoding = $prevEncoding
    }
    Write-Log $output.Trim()
    return $LASTEXITCODE -eq 0
}

function Sync-PatchState {
    param([string]$Root)
    $s = Get-PatchStatus -Root $Root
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

    if ($actions.Count -eq 0) {
        Write-Log '当前状态与开关一致，无需修改。'
        return $true
    }
    return Invoke-Patcher -Root $Root -Actions $actions
}

function Invoke-CheckUpdate {
    param(
        [string]$Root,
        [string]$Channel
    )
    if (-not (Test-Path -LiteralPath (Join-Path $Root 'interface.json'))) {
        Write-Log "错误：$Root 不是有效的 MaaEnd 目录"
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

    $channelDisplay = if ($Channel -and $Channel -ne '自动') { $Channel } else { '自动' }
    Write-Log "正在检查更新（频道：$channelDisplay）..."
    $prevEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        $output = & $node.Source @argList 2>&1 | Out-String
    } finally {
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
    Write-Log "检查更新输出解析失败：$brief"
    [System.Windows.Forms.MessageBox]::Show($brief, '检查更新结果', 'OK', 'Warning') | Out-Null
}

function Stop-MaaEndProcess {
    param([string]$Root)
    if (-not $Root) { $Root = $txtRoot.Text.Trim() }

    $targets = Get-Process -ErrorAction SilentlyContinue | Where-Object {
        ($_.ProcessName -like 'MaaEnd*' -or $_.ProcessName -like 'MXU*') -and
        $_.Path -and
        $_.Path.StartsWith($Root, [System.StringComparison]::OrdinalIgnoreCase)
    }
    if (-not $targets) {
        return $true
    }

    $names = (($targets | Select-Object -ExpandProperty ProcessName -Unique) -join ', ')
    Write-Log "检测到 MaaEnd/MXU 相关进程正在运行（$names），正在全部结束以释放文件并确保补丁生效..."
    $targets | Stop-Process -Force -ErrorAction SilentlyContinue

    # 循环等待最多 10 秒，确保文件句柄释放
    $deadline = (Get-Date).AddSeconds(10)
    do {
        Start-Sleep -Milliseconds 500
        $remaining = Get-Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ProcessName -like 'MaaEnd*' -or $_.ProcessName -like 'MXU*'
        }
    } while ($remaining -and (Get-Date) -lt $deadline)

    if ($remaining) {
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
    if (-not (Test-Path -LiteralPath $root)) { return }

    $net = Get-NetworkMeteredStatus
    if (-not $net.Available) { return }

    $scriptPath = Join-Path $script:DefaultRoot 'MaaEndCacheBlock.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        $scriptPath = Join-Path $root 'MaaEndCacheBlock.ps1'
    }
    if (-not (Test-Path -LiteralPath $scriptPath)) { return }

    if ($net.Metered) {
        if (-not $script:blocked) {
            if (-not (Test-IsAdministrator)) {
                if (-not $script:autoBlockWarned) {
                    $script:autoBlockWarned = $true
                    $chkAutoBlock.Checked = $false
                    Write-Log '自动阻止需要管理员权限，已自动关闭自动阻止功能。'
                    [System.Windows.Forms.MessageBox]::Show(
                        '自动阻止计费网络下载需要管理员权限。`n当前未以管理员身份运行，已自动关闭该功能。',
                        '需要管理员',
                        'OK',
                        'Warning'
                    ) | Out-Null
                }
                return
            }
            Write-Log '检测到计费网络，正在自动禁止下载更新包...'
            $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath -Action Block -MaaEndDir $root 2>&1 | Out-String
            Write-Log $output.Trim()
            $script:blocked = $true
            $script:blockSource = 'auto'
        }
    } else {
        if ($script:blocked -and $script:blockSource -eq 'auto') {
            if (-not (Test-IsAdministrator)) {
                Write-Log '自动恢复失败：当前不是管理员，无法修改写入权限。'
                return
            }
            Write-Log '网络已非计费，正在自动恢复允许下载更新包...'
            $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath -Action Unblock -MaaEndDir $root 2>&1 | Out-String
            Write-Log $output.Trim()
            $script:blocked = $false
            $script:blockSource = ''
        }
    }
}

function Start-MaaEndApp {
    param([string]$Root)
    if (-not (Test-Path -LiteralPath (Join-Path $Root 'MaaEnd.exe'))) {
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
    Start-Process -FilePath (Join-Path $Root 'MaaEnd.exe') -WorkingDirectory $Root
}

function Show-RestoreDialog {
    param([string]$Root)
    $backupDir = Join-Path $Root 'cache\maaend-patcher-backup'
    if (-not (Test-Path -LiteralPath $backupDir)) {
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

# ---------- 构建主窗体 ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'MaaEnd 补丁管理工具'
$form.Size = New-Object System.Drawing.Size(720, 700)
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
$grpStatus.Size = New-Object System.Drawing.Size(668, 155)
$form.Controls.Add($grpStatus)

$lblVersion = New-Object System.Windows.Forms.Label
$lblVersion.Text = '版本：-'
$lblVersion.Location = New-Object System.Drawing.Point(15, 25)
$lblVersion.AutoSize = $true
$grpStatus.Controls.Add($lblVersion)

$lblAutoUpdate = New-Object System.Windows.Forms.Label
$lblAutoUpdate.Text = '自动更新：-'
$lblAutoUpdate.Location = New-Object System.Drawing.Point(15, 50)
$lblAutoUpdate.AutoSize = $true
$grpStatus.Controls.Add($lblAutoUpdate)

$lblTeleport = New-Object System.Windows.Forms.Label
$lblTeleport.Text = '库存转移：-'
$lblTeleport.Location = New-Object System.Drawing.Point(15, 75)
$lblTeleport.AutoSize = $true
$grpStatus.Controls.Add($lblTeleport)

$lblNodes = New-Object System.Windows.Forms.Label
$lblNodes.Text = '库存转移流程：-'
$lblNodes.Location = New-Object System.Drawing.Point(15, 100)
$lblNodes.AutoSize = $true
$grpStatus.Controls.Add($lblNodes)

$lblHotkey = New-Object System.Windows.Forms.Label
$lblHotkey.Text = '快捷键：-'
$lblHotkey.Location = New-Object System.Drawing.Point(15, 125)
$lblHotkey.AutoSize = $true
$grpStatus.Controls.Add($lblHotkey)

$lblSummary = New-Object System.Windows.Forms.Label
$lblSummary.Text = '补丁状态：-'
$lblSummary.Location = New-Object System.Drawing.Point(330, 25)
$lblSummary.AutoSize = $true
$lblSummary.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$grpStatus.Controls.Add($lblSummary)

$chkAutoUpdate = New-Object System.Windows.Forms.CheckBox
$chkAutoUpdate.Text = '修改版本后缀'
$chkAutoUpdate.Location = New-Object System.Drawing.Point(330, 50)
$chkAutoUpdate.AutoSize = $true
$grpStatus.Controls.Add($chkAutoUpdate)

$chkTeleport = New-Object System.Windows.Forms.CheckBox
$chkTeleport.Text = '库存转移移除强制传送'
$chkTeleport.Location = New-Object System.Drawing.Point(330, 75)
$chkTeleport.AutoSize = $true
$grpStatus.Controls.Add($chkTeleport)

$lblNetwork = New-Object System.Windows.Forms.Label
$lblNetwork.Text = '按流量计费的连接：检测中...'
$lblNetwork.Location = New-Object System.Drawing.Point(330, 100)
$lblNetwork.AutoSize = $true
$grpStatus.Controls.Add($lblNetwork)

$chkLocalHotkey = New-Object System.Windows.Forms.CheckBox
$chkLocalHotkey.Text = '快捷键仅 MaaEnd 前台生效'
$chkLocalHotkey.Location = New-Object System.Drawing.Point(330, 125)
$chkLocalHotkey.AutoSize = $true
$grpStatus.Controls.Add($chkLocalHotkey)

# 日志
$grpLog = New-Object System.Windows.Forms.GroupBox
$grpLog.Text = '日志'
$grpLog.Location = New-Object System.Drawing.Point(12, 220)
$grpLog.Size = New-Object System.Drawing.Size(668, 230)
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
$btnApply.Location = New-Object System.Drawing.Point(12, 450)
$btnApply.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnApply)

$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = '启动 MaaEnd'
$btnStart.Location = New-Object System.Drawing.Point(132, 450)
$btnStart.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnStart)

$btnRestore = New-Object System.Windows.Forms.Button
$btnRestore.Text = '还原备份'
$btnRestore.Location = New-Object System.Drawing.Point(252, 450)
$btnRestore.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnRestore)

$btnOpen = New-Object System.Windows.Forms.Button
$btnOpen.Text = '打开目录'
$btnOpen.Location = New-Object System.Drawing.Point(372, 450)
$btnOpen.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnOpen)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = '刷新状态'
$btnRefresh.Location = New-Object System.Drawing.Point(492, 450)
$btnRefresh.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnRefresh)

# 第二行：检查更新
$lblChannel = New-Object System.Windows.Forms.Label
$lblChannel.Text = '更新频道：'
$lblChannel.Location = New-Object System.Drawing.Point(12, 515)
$lblChannel.AutoSize = $true
$form.Controls.Add($lblChannel)

$cmbChannel = New-Object System.Windows.Forms.ComboBox
$cmbChannel.DropDownStyle = 'DropDownList'
$cmbChannel.Items.AddRange(@('自动', '正式版', '公测版'))
$cmbChannel.Location = New-Object System.Drawing.Point(90, 511)
$cmbChannel.Size = New-Object System.Drawing.Size(100, 25)
$cmbChannel.SelectedItem = '自动'
$form.Controls.Add($cmbChannel)

$btnCheckUpdate = New-Object System.Windows.Forms.Button
$btnCheckUpdate.Text = '检查更新'
$btnCheckUpdate.Location = New-Object System.Drawing.Point(200, 505)
$btnCheckUpdate.Size = New-Object System.Drawing.Size(110, 35)
$form.Controls.Add($btnCheckUpdate)

$lblAdmin = New-Object System.Windows.Forms.Label
$lblAdmin.Text = '权限：检测中...'
$lblAdmin.Location = New-Object System.Drawing.Point(500, 516)
$lblAdmin.AutoSize = $true
$form.Controls.Add($lblAdmin)

# 第三行：下载控制（手动阻止）
$lblBlock = New-Object System.Windows.Forms.Label
$lblBlock.Text = '下载控制：'
$lblBlock.Location = New-Object System.Drawing.Point(12, 560)
$lblBlock.AutoSize = $true
$form.Controls.Add($lblBlock)

$btnBlockDownload = New-Object System.Windows.Forms.Button
$btnBlockDownload.Text = '禁止下载更新包'
$btnBlockDownload.Location = New-Object System.Drawing.Point(90, 552)
$btnBlockDownload.Size = New-Object System.Drawing.Size(130, 35)
$form.Controls.Add($btnBlockDownload)

$btnUnblockDownload = New-Object System.Windows.Forms.Button
$btnUnblockDownload.Text = '恢复允许下载更新包'
$btnUnblockDownload.Location = New-Object System.Drawing.Point(230, 552)
$btnUnblockDownload.Size = New-Object System.Drawing.Size(150, 35)
$form.Controls.Add($btnUnblockDownload)

# 第四行：自动阻止计费网络下载
$chkAutoBlock = New-Object System.Windows.Forms.CheckBox
$chkAutoBlock.Text = '自动阻止计费网络下载'
$chkAutoBlock.Location = New-Object System.Drawing.Point(12, 600)
$chkAutoBlock.AutoSize = $true
$chkAutoBlock.Checked = $true
$form.Controls.Add($chkAutoBlock)

$lblAutoInterval = New-Object System.Windows.Forms.Label
$lblAutoInterval.Text = '检测周期(秒)'
$lblAutoInterval.Location = New-Object System.Drawing.Point(220, 604)
$lblAutoInterval.AutoSize = $true
$form.Controls.Add($lblAutoInterval)

$txtAutoInterval = New-Object System.Windows.Forms.TextBox
$txtAutoInterval.Text = '60'
$txtAutoInterval.Location = New-Object System.Drawing.Point(310, 600)
$txtAutoInterval.Size = New-Object System.Drawing.Size(50, 23)
$form.Controls.Add($txtAutoInterval)

# 事件
$btnBrowse.Add_Click({
    $folder = New-Object System.Windows.Forms.FolderBrowserDialog
    $folder.Description = '选择 MaaEnd 安装目录'
    $folder.SelectedPath = $txtRoot.Text
    if ($folder.ShowDialog() -eq 'OK') {
        $txtRoot.Text = $folder.SelectedPath
        Update-StatusDisplay
    }
})

$btnApply.Add_Click({
    $root = $txtRoot.Text.Trim()
    if (-not (Test-Path -LiteralPath $root)) {
        Write-Log "错误：目录不存在 $root"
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
    $root = $txtRoot.Text.Trim()
    if (Test-Path -LiteralPath $root) {
        Start-Process explorer.exe -ArgumentList "`"$root`""
    } else {
        Write-Log "目录不存在：$root"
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
    $root = $txtRoot.Text.Trim()
    if (-not (Test-Path -LiteralPath $root)) {
        Write-Log "错误：目录不存在 $root"
        return
    }
    $channel = [string]$cmbChannel.SelectedItem
    Invoke-CheckUpdate -Root $root -Channel $channel
})

$btnBlockDownload.Add_Click({
    $root = $txtRoot.Text.Trim()
    if (-not (Test-Path -LiteralPath $root)) {
        Write-Log "错误：目录不存在 $root"
        return
    }
    if (-not (Test-IsAdministrator)) {
        [System.Windows.Forms.MessageBox]::Show('该操作需要管理员权限，请以管理员身份运行本工具。', '需要管理员', 'OK', 'Warning') | Out-Null
        return
    }
    $script = Join-Path $script:DefaultRoot 'MaaEndCacheBlock.ps1'
    if (-not (Test-Path -LiteralPath $script)) {
        $script = Join-Path $root 'MaaEndCacheBlock.ps1'
    }
    Write-Log '正在禁止下载更新包（重定向缓存并禁止 cache 写入）...'
    $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Action Block -MaaEndDir $root 2>&1 | Out-String
    Write-Log $output.Trim()
    if ($LASTEXITCODE -eq 0) {
        $script:blocked = $true
        $script:blockSource = 'manual'
    }
    [System.Windows.Forms.MessageBox]::Show($output.Trim(), '禁止下载更新包', 'OK', 'Information') | Out-Null
})

$btnUnblockDownload.Add_Click({
    $root = $txtRoot.Text.Trim()
    if (-not (Test-Path -LiteralPath $root)) {
        Write-Log "错误：目录不存在 $root"
        return
    }
    if (-not (Test-IsAdministrator)) {
        [System.Windows.Forms.MessageBox]::Show('该操作需要管理员权限，请以管理员身份运行本工具。', '需要管理员', 'OK', 'Warning') | Out-Null
        return
    }
    $script = Join-Path $script:DefaultRoot 'MaaEndCacheBlock.ps1'
    if (-not (Test-Path -LiteralPath $script)) {
        $script = Join-Path $root 'MaaEndCacheBlock.ps1'
    }
    Write-Log '正在恢复允许下载更新包...'
    $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Action Unblock -MaaEndDir $root 2>&1 | Out-String
    Write-Log $output.Trim()
    if ($LASTEXITCODE -eq 0) {
        $script:blocked = $false
        $script:blockSource = ''
    }
    [System.Windows.Forms.MessageBox]::Show($output.Trim(), '恢复允许下载更新包', 'OK', 'Information') | Out-Null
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
    "用户须知：`n`n本补丁的开发初衷，是因为 MaaEnd 开发者精力有限，有些功能没有精力优化。本工具用于帮助优化以下问题：`n`n1. 本工具中所指的「管理员」，指的不是《明日方舟：终末地》中所指的管理员，而是 Windows 系统下的管理员。该工具无需管理员权限也能正常运行，但是阻止下载以及关闭进程功能不可用。`n2. 识别当前网络是否按流量计费：避免在个人热点等计费网络下自动下载全量更新包，浪费流量。`n3. 库存转移移除强制传送，恢复含气液体瓶子的支持：全物品爆仓玩法下，仓库中大量瓶子等物品会遮挡后方物品，导致正常装备/零件也无法被识别；旧版本可通过手动定位仓库位置绕过，新版本强制传送后无法手动定位。`n4. 该补丁未做任何代码混淆，包含 AI 生成代码，您可以使用人工或 AI 审阅代码。`n5. 即使该补丁对游戏本身没有任何影响，您也应当知晓：MaaEnd 本身是违反游戏用户使用协议的工具，使用前请自行评估风险。`n`n使用本补丁所引发的 bug 请勿联系 MaaEnd 的开发者，这是第三方补丁导致的 bug，不要干扰 MaaEnd 开发者。`n使用本补丁遇到 bug 时，请尝试删除 MaaEnd 目录，然后解压文件覆盖安装。`n`n当前补丁基于 MaaEnd V2.25.0 版本开发，主要功能有效。`n当前版本为 V0.1；更新检测已实现，使用官网链接下载仍在规划中。`n作者邮箱：3039053739@qq.com",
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
# 启动后立即检查一次，避免计费网络下前 60 秒未阻止
Invoke-AutoBlockCheck
Write-Log '自动阻止计费网络下载已启用（默认每 60 秒检查一次）。'

# 关闭窗口时停止定时器
$form.Add_FormClosing({
    if ($script:autoTimer) {
        $script:autoTimer.Stop()
    }
})

[void]$form.ShowDialog()
