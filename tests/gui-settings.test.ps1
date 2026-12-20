$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$dat = Join-Path $projectRoot 'runtime\MaaEndPatcherGUI.dat'

# GUI 脚本必须带 UTF-8 BOM（Windows PowerShell 5.1 依赖 BOM 正确读取中文）且 AST 解析 0 错误。
$datBytes = [System.IO.File]::ReadAllBytes($dat)
if ($datBytes.Length -lt 3 -or $datBytes[0] -ne 0xEF -or $datBytes[1] -ne 0xBB -or $datBytes[2] -ne 0xBF) {
    throw 'GUI script is missing the UTF-8 BOM'
}

$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($dat, [ref]$tokens, [ref]$errors)
if ($errors.Count -gt 0) { throw "GUI script parse errors: $($errors.Count)" }

# 死代码已随一键还原替代而移除；CDK 提示必须与实际“混淆保存到用户 settings.json”的行为一致。
$guiText = [IO.File]::ReadAllText($dat, [System.Text.Encoding]::UTF8)
if ($guiText -match 'BackupTargetMap') { throw 'Dead BackupTargetMap is still referenced in GUI script' }
if ($guiText -match 'Show-RestoreDialog') { throw 'Dead Show-RestoreDialog is still referenced in GUI script' }
$tooltipMatch = [regex]::Match($guiText, '\$toolTipUpdate\.SetToolTip\(\$txtCdk,\s*''([^'']*)''\)')
if (-not $tooltipMatch.Success) { throw 'CDK tooltip text not found in GUI script' }
$cdkTip = $tooltipMatch.Groups[1].Value
foreach ($needle in @('settings.json', 'XOR+Base64', '不是强加密', '不写入日志', '默认不保存', '记住 CDK（混淆保存）', '读取已保存 CDK（需确认）', '清除本工具保存的 CDK')) {
    if ($cdkTip.IndexOf($needle) -lt 0) { throw "CDK tooltip missing expected v0.3.0 wording: $needle" }
}
if ($cdkTip -match '不保存、不写入日志') { throw 'CDK tooltip still uses the outdated "not saved" wording' }

# v0.2.2：启动前必须先结束旧进程再同步；补丁状态摘要需三级分支。
$startAppFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-MaaEndApp' }, $true)
if (-not $startAppFn) { throw 'Missing Start-MaaEndApp' }
$startAppText = $startAppFn.Extent.Text
$stopIndex = $startAppText.IndexOf('Stop-MaaEndProcess')
$syncIndex = $startAppText.IndexOf('Sync-PatchState')
if ($stopIndex -lt 0) { throw 'Start-MaaEndApp must call Stop-MaaEndProcess before syncing/starting' }
if ($syncIndex -lt 0) { throw 'Start-MaaEndApp must still call Sync-PatchState' }
if ($stopIndex -ge $syncIndex) { throw 'Start-MaaEndApp must stop old processes before Sync-PatchState' }
if ($startAppText -notmatch '已中止启动') { throw 'Start-MaaEndApp must abort and log when Stop-MaaEndProcess fails' }
$summaryFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-PatchSummaryDisplay' }, $true)
if (-not $summaryFn) { throw 'Missing Get-PatchSummaryDisplay' }
$summaryText = $summaryFn.Extent.Text
foreach ($needle in @('补丁状态：已是最新', '补丁状态：已应用（部分功能）', '补丁状态：尚未应用', 'ForestGreen', 'DarkOrange', 'Firebrick')) {
    if ($summaryText.IndexOf($needle) -lt 0) { throw "Get-PatchSummaryDisplay missing expected value: $needle" }
}
$updateFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Update-StatusDisplay' }, $true)
if (-not $updateFn -or $updateFn.Extent.Text.IndexOf('Get-PatchSummaryDisplay') -lt 0) { throw 'Update-StatusDisplay must use Get-PatchSummaryDisplay' }
$patchStatusFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-PatchStatus' }, $true)
if (-not $patchStatusFn -or $patchStatusFn.Extent.Text.IndexOf('PartialApplied') -lt 0) { throw 'Get-PatchStatus must compute PartialApplied' }
if ($patchStatusFn.Extent.Text.IndexOf('ConnectDelayConfigured') -lt 0) { throw 'Get-PatchStatus lost ConnectDelayConfigured' }

# v0.2.3：N-01 名称优先跨目录；N-02 ConnectDelayApplied；N-05 删除死分支；Stop-MaaEndProcess 对不可读 Path 不能静默忽略。
$mxuFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-MxuConfigFileForRoot' }, $true)
if (-not $mxuFn) { throw 'Missing Get-MxuConfigFileForRoot' }
$mxuText = $mxuFn.Extent.Text
$nameLoopIndex = $mxuText.IndexOf('foreach ($name in $names)')
$dirLoopIndex = $mxuText.IndexOf('foreach ($dir in @($Root, $assetRoot))')
if ($nameLoopIndex -lt 0 -or $dirLoopIndex -lt 0 -or $nameLoopIndex -ge $dirLoopIndex) { throw 'Get-MxuConfigFileForRoot must prioritize config names across directories (name loop outside dir loop)' }
if ($guiText -match '\$needsPatch') { throw 'Dead $needsPatch branch is still present in GUI script' }
$syncFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Sync-PatchState' }, $true)
if (-not $syncFn) { throw 'Missing Sync-PatchState' }
$syncText = $syncFn.Extent.Text
if ($syncText.IndexOf("'--unblock-files'") -lt 0) { throw 'Sync-PatchState must keep appending --unblock-files' }
if ($syncText.IndexOf('当前补丁状态与开关一致') -ge 0) { throw 'Unreachable needsPatch log branch should be removed' }
if ($patchStatusFn.Extent.Text.IndexOf('ConnectDelayApplied') -lt 0) { throw 'Get-PatchStatus must compute ConnectDelayApplied' }
$oneClickFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-OneClickRestore' }, $true)
if (-not $oneClickFn) { throw 'Missing Invoke-OneClickRestore' }
$oneClickText = $oneClickFn.Extent.Text
if ($oneClickText.IndexOf('Test-HasAppliedPatch') -lt 0) { throw 'Invoke-OneClickRestore must use Test-HasAppliedPatch' }
if ($oneClickText.IndexOf('ConnectDelayConfigured') -ge 0) { throw 'Invoke-OneClickRestore must not use bare ConnectDelayConfigured' }
$hasAppliedFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-HasAppliedPatch' }, $true)
if (-not $hasAppliedFn) { throw 'Missing Test-HasAppliedPatch' }
if ($hasAppliedFn.Extent.Text.IndexOf('ConnectDelayApplied') -lt 0 -or $hasAppliedFn.Extent.Text.IndexOf('ConnectDelayConfigured') -ge 0) { throw 'Test-HasAppliedPatch must use ConnectDelayApplied (not ConnectDelayConfigured)' }
$stopFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Stop-MaaEndProcess' }, $true)
if (-not $stopFn) { throw 'Missing Stop-MaaEndProcess' }
$stopText = $stopFn.Extent.Text
if ($stopText.IndexOf('Get-MaaEndProcessCandidates') -lt 0) { throw 'Stop-MaaEndProcess must classify processes via Get-MaaEndProcessCandidates' }
$unknownIndex = $stopText.IndexOf('$unknownPathProcesses')
$targetsIndex = $stopText.IndexOf('$targets.Count -eq 0')
if ($unknownIndex -lt 0) { throw 'Stop-MaaEndProcess must detect unreadable-path same-name processes' }
if ($targetsIndex -lt 0 -or $unknownIndex -ge $targetsIndex) { throw 'Stop-MaaEndProcess must handle unreadable-path processes before the no-target early return' }
if ($stopText.IndexOf('无法读取其路径') -lt 0 -or $stopText.IndexOf('已中止操作') -lt 0) { throw 'Stop-MaaEndProcess must log unreadable-path abort' }
if ($stopText.IndexOf("'进程占用'") -lt 0) { throw 'Stop-MaaEndProcess must prompt the user about unreadable-path processes' }
if ($stopText -match '\$_\.Path\s+-and') { throw 'Stop-MaaEndProcess must not silently filter processes on missing Path' }

# v0.2.6（R-02/R-03）：缺 hotkeys 备份判定需看当前 hotkeys 是否工具最小形状；官方预发布需独立标签（不以“已禁用”开头）。
# 说明：这两段逻辑内联在 Get-PatchStatus 内、不新增 helper（外部 AST 测试只提取既有函数列表）；下面先做静态检查，再有行为测试。
$patchStatusText = $patchStatusFn.Extent.Text
if ($patchStatusText.IndexOf('官方预发布（不自动更新）') -lt 0) { throw 'Get-PatchStatus is missing the official-preview AutoUpdate label' }
if ($patchStatusText.IndexOf('-custom\.\d+$') -lt 0) { throw 'Get-PatchStatus must treat only the -custom.N suffix as tool debug state' }
if ($patchStatusText.IndexOf("'DEBUG_VERSION'") -lt 0) { throw 'Get-PatchStatus must treat DEBUG_VERSION as tool debug state' }
if ($patchStatusText.IndexOf('PSObject.Properties') -lt 0) { throw 'Get-PatchStatus must inspect the current hotkeys shape for missing-hotkeys backups' }
if ($patchStatusText.IndexOf('currentHotkeysToolShape') -lt 0) { throw 'Get-PatchStatus must gate missing-hotkeys backups on the current tool-only hotkeys shape' }

# v0.3.0：CDK 显式授权、版本“不修改”、频道仅 2 项、事件驱动网络检测、自动失败暂停、持久日志、诚实缓存限制。
$updateStatusText = $updateFn.Extent.Text
if ($updateStatusText.IndexOf('Get-CdkForRoot') -ge 0 -or $updateStatusText.IndexOf('ConvertFrom-ObfuscatedSecret') -ge 0) { throw 'Update-StatusDisplay must not auto-read or decrypt CDK' }
if ($updateStatusText.IndexOf("`$txtCdk.Text = ''") -lt 0) { throw 'Update-StatusDisplay must clear the CDK input when switching directories' }

$checkUpdateFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-CheckUpdate' }, $true)
if (-not $checkUpdateFn) { throw 'Missing Invoke-CheckUpdate' }
$checkUpdateText = $checkUpdateFn.Extent.Text
if ($checkUpdateText.IndexOf('RememberCdk') -lt 0) { throw 'Invoke-CheckUpdate must accept RememberCdk' }
if ($checkUpdateText.IndexOf('$cdkText -and $RememberCdk') -lt 0) { throw 'Invoke-CheckUpdate must save CDK only when manually entered and remember is checked' }
if ($checkUpdateText.IndexOf('Clear-StoredCdkForRoot') -ge 0) { throw 'Invoke-CheckUpdate must not auto-clear the stored CDK' }
if ($checkUpdateText.IndexOf('读取已保存 CDK（需确认）') -lt 0) { throw 'Empty Mirror CDK prompt must point to the explicit read button' }
if ($checkUpdateText.IndexOf('$isBetaChannel') -lt 0 -or $checkUpdateText.IndexOf("'beta'") -lt 0 -or $checkUpdateText.IndexOf("'stable'") -lt 0) { throw 'Invoke-CheckUpdate must always pass stable/beta' }

foreach ($needle in @(
    "`$cmbChannel.Items.AddRange(@('正式版', '公测版'))",
    "`$cmbChannel.SelectedItem = '正式版'",
    "`$cmbVersionStatus.Items.AddRange(@('正式版', '公测版', '调试版', '不修改（保持原版本）'))",
    "`$chkRememberCdk.Checked = `$false",
    "`$chkAutoBlock.Checked = `$false",
    "'限制缓存写入（实验性）'",
    "'恢复缓存写入'",
    "'计费网络时限制缓存写入（实验性，默认关闭）'",
    "'缓存控制：'",
    "'打开 MaaEnd 目录'",
    "'打开日志'",
    "'重新检测网络'",
    "'读取已保存 CDK（需确认）'",
    "'清除本工具保存的 CDK'",
    "'记住 CDK（混淆保存）'",
    "不能保证阻止流量消耗",
    "已暂停自动重试，请手动处理冲突目录后点「重新检测网络」或手动限制",
    "'版本状态：不修改（保持原版本），跳过版本切换与版本校验。'",
    "日志文件：`$(Get-GuiLogPath)"
)) {
    if ($guiText.IndexOf($needle) -lt 0) { throw "GUI script is missing expected v0.3.0 text: $needle" }
}
foreach ($oldNeedle in @('禁止下载更新包', '恢复允许下载更新包', '自动阻止计费网络下载', '下载控制：', '自动阻止计费网络', 'autoTimer', 'txtAutoInterval', 'lblAutoInterval', '检测周期', '将在下次检测时重试', '@(''自动'', ''正式版'', ''公测版'')')) {
    if ($guiText.IndexOf($oldNeedle) -ge 0) { throw "GUI script still contains removed v0.2.x text: $oldNeedle" }
}
if ($guiText.IndexOf('60000') -ge 0) { throw 'GUI script still contains the 60-second periodic timer interval' }
if ($guiText.IndexOf('$chkAutoBlock.Checked = $true') -ge 0) { throw 'Auto cache-limit checkbox must default to unchecked' }

$syncText2 = $syncFn.Extent.Text
if ($syncText2.IndexOf('不修改（保持原版本）') -lt 0 -or $syncText2.IndexOf('$keepVersion') -lt 0) { throw 'Sync-PatchState must support the keep-version option' }
$keepBranchIndex = $syncText2.IndexOf('if (-not $keepVersion)')
$versionArgIndex = $syncText2.IndexOf('--version-status=')
$versionVerifyIndex = $syncText2.IndexOf('$expectedVersionLabel')
if ($keepBranchIndex -lt 0 -or $versionArgIndex -lt 0 -or $keepBranchIndex -ge $versionArgIndex) { throw 'Sync-PatchState must guard --version-status behind the keep-version check' }
if ($versionVerifyIndex -lt 0 -or $keepBranchIndex -ge $versionVerifyIndex) { throw 'Sync-PatchState must skip version verification when keeping the version' }

$confirmFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-CacheLimitConfirmText' }, $true)
if (-not $confirmFn) { throw 'Missing Get-CacheLimitConfirmText' }
$confirmText = $confirmFn.Extent.Text
foreach ($needle in @('不能保证阻止流量消耗', '合并冲突会中止', '需要管理员权限')) { if ($confirmText.IndexOf($needle) -lt 0) { throw "Cache-limit confirmation is missing honest wording: $needle" } }
$failureFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-CacheFailureText' }, $true)
if (-not $failureFn) { throw 'Missing Get-CacheFailureText' }
$autoBlockFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-AutoBlockCheck' }, $true)
if (-not $autoBlockFn) { throw 'Missing Invoke-AutoBlockCheck' }
$autoBlockText = $autoBlockFn.Extent.Text
if ($autoBlockText.IndexOf('autoBlockFailedKey') -lt 0) { throw 'Invoke-AutoBlockCheck must pause repeated auto attempts with a failure key' }
if ($autoBlockText.IndexOf('已暂停自动重试，请手动处理冲突目录后点「重新检测网络」或手动限制') -lt 0) { throw 'Auto cache-limit failure must explain the pause and manual recovery' }
if ($autoBlockText.IndexOf('Get-CacheFailureText') -lt 0) { throw 'Auto cache-limit failure must log plain text errors' }
if ($autoBlockText.IndexOf('Write-Log $result.Output') -ge 0) { throw 'Auto cache-limit failure must not dump raw stderr output' }
$cacheScriptFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-CacheBlockScript' }, $true)
if (-not $cacheScriptFn -or $cacheScriptFn.Extent.Text.IndexOf('ErrorRecord') -lt 0 -or $cacheScriptFn.Extent.Text.IndexOf('Exception.Message') -lt 0) { throw 'Invoke-CacheBlockScript must convert stderr ErrorRecord to plain text' }
if ($guiText.IndexOf('autoBlockConfirmGuard') -lt 0) { throw 'Auto cache-limit checkbox confirmation must guard against recursive CheckedChanged' }
if ($guiText.IndexOf('Get-CacheLimitConfirmText -Auto') -lt 0) { throw 'Auto cache-limit checkbox must show the same honest confirmation' }
if ($guiText -match 'Write-Log[^\r\n]*(\$cdkText|\$cdkInfo\.Cdk|\$Cdk\b)') { throw 'A Write-Log call appears to log the CDK value' }
if ($guiText.IndexOf('Get-GuiLogPath') -lt 0 -or $guiText.IndexOf('Initialize-GuiLogFile') -lt 0) { throw 'Persistent log helpers missing' }
if ($guiText.IndexOf("`$script:networkDebounceTimer.Interval = 700") -lt 0) { throw 'Network debounce timer must be a one-shot 700ms timer' }
if ($guiText.IndexOf('NetworkAddressChanged') -lt 0 -or $guiText.IndexOf('NetworkAvailabilityChanged') -lt 0 -or $guiText.IndexOf('RegNotifyChangeKeyValue') -lt 0) { throw 'Event-driven watcher must listen to NetworkChange and registry changes' }
if ($guiText.IndexOf('Internet Settings') -lt 0 -or $guiText.IndexOf('SynchronizationContext') -lt 0) { throw 'Watcher must watch Internet Settings and marshal via SynchronizationContext' }
$closingMatch = [regex]::Match($guiText, '(?s)\$form\.Add_FormClosing\(\{(.*?)\n\}\)')
if (-not $closingMatch.Success -or $closingMatch.Groups[1].Value.IndexOf('NetworkWatcher.Dispose') -lt 0 -or $closingMatch.Groups[1].Value.IndexOf('networkDebounceTimer.Stop') -lt 0) { throw 'FormClosing must stop the debounce timer and dispose the network watcher' }
$watcherMatch = [regex]::Match($guiText, "(?s)\`$script:NetworkWatcherSource = @'\r?\n(.*?)\r?\n'@")
if (-not $watcherMatch.Success) { throw 'Embedded C# network watcher source not found' }
$watcherSource = $watcherMatch.Groups[1].Value
foreach ($needle in @('NetworkAddressChanged', 'NetworkAvailabilityChanged', 'RegNotifyChangeKeyValue', 'Internet Settings', 'SynchronizationContext', 'Dispose')) { if ($watcherSource.IndexOf($needle) -lt 0) { throw "Network watcher source missing: $needle" } }
if ($guiText.IndexOf('$form.Add_Shown({') -lt 0 -or $guiText.IndexOf('Invoke-AutoBlockCheck') -lt 0) { throw 'First network check on startup missing' }

# v0.3.0 追加：Node.js 运行时状态标签/动态按钮/确认框/安装脚本调用（不自动下载；只用静态与临时夹具验证，不运行真实 GUI）。
$nodeInfoFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-NodeRuntimeInfo' }, $true)
if (-not $nodeInfoFn) { throw 'Missing Get-NodeRuntimeInfo' }
$nodeInfoText = $nodeInfoFn.Extent.Text
foreach ($needle in @('Node.js 运行时：完整包内置', 'Node.js 运行时：未安装（精简包）', '全局安装 Node.js（使用内置版本）', '一键安装 Node.js 依赖（官方下载）', 'nodejs.org', 'SHA-256', '30-40MB', '当前用户全局目录', 'PATH', '不需要管理员权限', 'runtime\node.exe')) {
    if ($nodeInfoText.IndexOf($needle) -lt 0) { throw "Get-NodeRuntimeInfo missing expected wording: $needle" }
}
$nodeHandlerMatch = [regex]::Match($guiText, '(?s)\$btnNodeInstall\.Add_Click\(\{(.*?)\n\}\)')
if (-not $nodeHandlerMatch.Success) { throw 'Node install button handler not found' }
$nodeHandlerText = $nodeHandlerMatch.Groups[1].Value
foreach ($needle in @('Get-NodeRuntimeInfo', 'YesNo', 'MaaEndInstallNode.ps1', '-ToolRoot $script:DefaultRoot -Mode Auto', 'ErrorRecord', 'Exception.Message', 'Get-PlainProcessOutput', 'Update-NodeRuntimeUi')) {
    if ($nodeHandlerText.IndexOf($needle) -lt 0) { throw "Node install handler missing expected behavior: $needle" }
}
if ($guiText -notmatch 'Initialize-GuiLogFile\s*\r?\nUpdate-StatusDisplay\s*\r?\n(?:#.*\r?\n)?Update-NodeRuntimeUi') { throw 'Startup must call Update-NodeRuntimeUi' }
$refreshMatch = [regex]::Match($guiText, '(?s)\$btnRefresh\.Add_Click\(\{(.*?)\n\}\)')
if (-not $refreshMatch.Success -or $refreshMatch.Groups[1].Value.IndexOf('Update-NodeRuntimeUi') -lt 0) { throw 'Refresh must update the Node runtime label' }
$patcherFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-Patcher' }, $true)
if (-not $patcherFn) { throw 'Missing Invoke-Patcher' }
foreach ($needle in @('一键安装 Node.js 依赖（官方下载）', '不会自动下载')) {
    if ($patcherFn.Extent.Text.IndexOf($needle) -lt 0) { throw "Invoke-Patcher no-Node error must guide to install button: $needle" }
    if ($checkUpdateText.IndexOf($needle) -lt 0) { throw "Invoke-CheckUpdate no-Node error must guide to install button: $needle" }
}
if ($guiText.IndexOf('找不到内置 Node.js') -ge 0) { throw 'Old no-Node message text is still present' }
if (([regex]::Matches($guiText, 'Update-NodeRuntimeUi')).Count -lt 4) { throw 'Update-NodeRuntimeUi must be called at startup, refresh and after install' }
# v0.3.1：真实 launcher 用 & ([ScriptBlock]::Create(...)) 执行脚本，顶层局部变量不在 script 作用域；
# 凡函数里用 $script: 访问的控件/状态必须在顶层显式写入 $script:（否则真实入口下永远为 null）。
if ($guiText.IndexOf('$script:lblNodeRuntime = $lblNodeRuntime') -lt 0) { throw 'Node runtime label must be assigned to $script:lblNodeRuntime (real launcher ScriptBlock scope)' }
if ($guiText.IndexOf('$script:btnNodeInstall = $btnNodeInstall') -lt 0) { throw 'Node install button must be assigned to $script:btnNodeInstall (real launcher ScriptBlock scope)' }
if ($guiText.IndexOf('$script:toolTipNode.SetToolTip($script:btnNodeInstall') -lt 0) { throw 'Node tooltip must bind to the script-scoped install button' }
$updateNodeUiFn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Update-NodeRuntimeUi' }, $true)
if (-not $updateNodeUiFn) { throw 'Missing Update-NodeRuntimeUi' }
$updateNodeUiText = $updateNodeUiFn.Extent.Text
foreach ($needle in @('$script:lblNodeRuntime', '$script:btnNodeInstall', '$script:toolTipNode')) {
    if ($updateNodeUiText.IndexOf($needle) -lt 0) { throw "Update-NodeRuntimeUi must use the script-scoped node UI variable: $needle" }
}
# 全文件使用-赋值平衡审计：凡以 $script:name 引用的变量，必须存在 $script:name = 赋值（真实 launcher 中顶层未加 $script: 的局部变量不会被函数里的 $script: 看到）。
$scriptRefs = [regex]::Matches($guiText, '\$script:([A-Za-z_][A-Za-z0-9_]*)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
$missingScriptAssignments = @()
foreach ($scriptVar in $scriptRefs) {
    if ($guiText -notmatch ('\$script:' + [regex]::Escape($scriptVar) + '\s*=')) { $missingScriptAssignments += $scriptVar }
}
if ($missingScriptAssignments.Count -gt 0) { throw "SCRIPT-SCOPE AUDIT failed; referenced via `$script: but never assigned: $($missingScriptAssignments -join ', ')" }
if ($scriptRefs.Count -lt 20) { throw "SCRIPT-SCOPE AUDIT: expected at least 20 script-scoped variables, got $($scriptRefs.Count)" }
# AST 级审计：排除注释/字符串误命中；每个被 $script: 引用的变量必须存在真正的 $script:name = 赋值语句。
$scriptAssignedAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.Left.VariablePath.UserPath -like 'script:*' }, $true) | ForEach-Object { $_.Left.VariablePath.UserPath.Substring(7) } | Sort-Object -Unique
$missingAstAssignments = @($scriptRefs | Where-Object { $scriptAssignedAst -notcontains $_ })
if ($missingAstAssignments.Count -gt 0) { throw "SCRIPT-SCOPE AST AUDIT failed; no AST assignment for: $($missingAstAssignments -join ', ')" }

$names = @(

    'Normalize-RootPath', 'Get-PatcherSettingsPath', 'Read-PatcherSettings', 'Write-PatcherSettings',
    'Get-SavedRootInfo', 'Save-RootPath', 'Test-DirectoryPath', 'Test-FilePath', 'Find-InterfacePath',
    'Get-JsonFile', 'Get-ProjectNameForRoot', 'ConvertTo-ObfuscatedSecret', 'ConvertFrom-ObfuscatedSecret',
    'Get-MxuConfigFileForRoot', 'Get-CdkForRoot', 'Save-CdkForRoot', 'Clear-StoredCdkForRoot',
    'Write-CacheBlockLog', 'Get-CacheBlockKey', 'ConvertTo-CacheBlockMap', 'Get-CacheBlockState',
    'Set-CacheBlockState', 'Clear-CacheBlockState', 'Sync-BlockStateForRoot', 'Get-AutoBlockDecision',
    'ConvertTo-NormalizedImportPath', 'Test-ImportContains', 'Get-PatchStatus', 'Get-PatchSummaryDisplay',
    'Get-ConnectDelayFieldInfo', 'Test-ConnectDelayChangedFromBackup', 'Test-HasAppliedPatch',
    'Get-ProcessPathOrEmpty', 'Get-MaaEndProcessCandidates', 'Get-NormalizedRootPrefix', 'Test-PathUnderRoot',
    'Get-GuiLogPath', 'Initialize-GuiLogFile', 'Get-CacheFailureText', 'Get-CacheLimitConfirmText',
    'Get-PlainProcessOutput', 'Get-NodeRuntimeInfo', 'Update-NodeRuntimeUi'
)
foreach ($name in $names) {
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    if (-not $fn) { throw "Missing GUI function: $name" }
    Invoke-Expression $fn.Extent.Text
}

# Write-CacheBlockLog 通过 Write-Log 输出日志；测试里用同样的函数名捕获告警。
$script:TestLogMessages = @()
function Write-Log {
    param([string]$Message)
    $script:TestLogMessages += [string]$Message
}

$originalLocalAppData = $env:LOCALAPPDATA
$originalAppData = $env:APPDATA
$tmp = Join-Path $env:TEMP ('maaend-gui-settings-test-' + [guid]::NewGuid().ToString('N'))
$root = Join-Path $tmp 'MaaEnd'
$root2 = Join-Path $tmp 'MaaEndSecond'
$root3 = Join-Path $tmp 'MaaEndThird'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
try {
    New-Item -ItemType Directory -Path (Join-Path $root 'config') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $root 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.5"}', $utf8NoBom)
    New-Item -ItemType Directory -Path $root2 -Force | Out-Null
    New-Item -ItemType Directory -Path $root3 -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $root2 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.5"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $root3 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.5"}', $utf8NoBom)
    $env:LOCALAPPDATA = Join-Path $tmp 'LocalAppData'
    $env:APPDATA = Join-Path $tmp 'AppData'
    $script:ToolRoot = $projectRoot
    $script:LastSavedRoot = $null

    if (-not (Save-RootPath -Root $root)) { throw 'Save-RootPath failed' }
    $info = Get-SavedRootInfo
    if ($info.Path -ne $root) { throw "Saved root mismatch: $($info.Path)" }
    $settingsPath = Get-PatcherSettingsPath
    $settingsDir = Split-Path -Parent $settingsPath
    if (-not (Test-Path -LiteralPath $settingsPath)) { throw 'Settings file missing' }
    $raw = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
    if ($raw -notmatch 'lastRoot') { throw 'lastRoot missing in settings' }

    # Official MXU vector: XOR+Base64 with key MXU-CDK-MaaEnd for TEST-CDK-123.
    if (-not (Save-CdkForRoot -Root $root -Cdk 'TEST-CDK-123')) { throw 'Save-CdkForRoot failed' }
    $raw = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
    if ($raw -match 'TEST-CDK-123') { throw 'Plaintext CDK leaked into settings' }
    if ($raw -notmatch 'GR0GeW4HD2ZgUFN2') { throw 'CDK ciphertext does not match the MXU official vector' }
    $cdk = Get-CdkForRoot -Root $root
    if ($cdk.Cdk -ne 'TEST-CDK-123' -or $cdk.Source -ne 'patcher') { throw 'Patcher-saved CDK did not round-trip' }

    [IO.File]::WriteAllText(
        (Join-Path $root 'config\mxu-MaaEnd.json'),
        '{"settings":{"mirrorChyan":{"cdk":"","cdkEncrypted":"GR0GeW4HD2ZgUFN2"}}}',
        $utf8NoBom
    )
    $cdk = Get-CdkForRoot -Root $root
    if ($cdk.Source -ne 'mxu' -or $cdk.Cdk -ne 'TEST-CDK-123') { throw 'Official MXU CDK was not preferred/decrypted' }

    # ===== 缓存下载阻止状态持久化（settings.json: cacheBlocks） =====

    # 保存 auto 状态：写入 cacheBlocks，同时保留 lastRoot 与 CDK 设置。
    if (-not (Set-CacheBlockState -Root $root -Source 'auto')) { throw 'Set-CacheBlockState(auto) failed' }
    $raw = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
    if ($raw -notmatch 'cacheBlocks') { throw 'cacheBlocks missing from settings JSON' }
    if ($raw -notmatch 'GR0GeW4HD2ZgUFN2') { throw 'CDK ciphertext lost when saving cache block state' }
    $settings = Read-PatcherSettings
    if ($settings['lastRoot'] -ne $root) { throw 'lastRoot lost when saving cache block state' }
    if (-not $settings.ContainsKey('mirrorChyanCdkEncrypted')) { throw 'CDK setting lost when saving cache block state' }
    $state = Get-CacheBlockState -Root $root
    if (-not $state.Blocked -or $state.Source -ne 'auto') { throw 'auto cache block state did not round-trip' }
    if ([string]::IsNullOrWhiteSpace($state.At)) { throw 'cache block state is missing timestamp' }

    # 同一路径的尾斜杠与大小写差异应映射到同一条记录。
    $state = Get-CacheBlockState -Root ($root + '\')
    if (-not $state.Blocked -or $state.Source -ne 'auto') { throw 'cache block root key is not normalized (trailing slash)' }
    $state = Get-CacheBlockState -Root ($root.ToUpperInvariant())
    if (-not $state.Blocked -or $state.Source -ne 'auto') { throw 'cache block root key lookup is case-sensitive' }

    # 重启模拟：清空内存状态后按当前目录恢复（auto 状态可自动恢复）。
    $script:blocked = $false
    $script:blockSource = ''
    $script:BlockStateRoot = ''
    $restored = Sync-BlockStateForRoot -Root $root
    if (-not $script:blocked -or $script:blockSource -ne 'auto') { throw 'restart simulation did not restore auto state' }
    if ($script:BlockStateRoot -ne (Get-CacheBlockKey $root)) { throw 'BlockStateRoot was not set to the current root' }
    if ((Get-AutoBlockDecision -Blocked $script:blocked -Source $script:blockSource -Metered $false) -ne 'unblock') { throw 'auto block should auto-unblock on a non-metered network after restart' }
    if ((Get-AutoBlockDecision -Blocked $script:blocked -Source $script:blockSource -Metered $true) -ne 'none') { throw 'auto block should remain while the network is still metered' }

    # 多目录：root2 为 manual，root3 无记录；互不串状态。
    if (-not (Set-CacheBlockState -Root $root2 -Source 'manual')) { throw 'Set-CacheBlockState(manual) failed' }
    $state2 = Get-CacheBlockState -Root $root2
    if (-not $state2.Blocked -or $state2.Source -ne 'manual') { throw 'manual cache block state did not round-trip' }
    $state1 = Get-CacheBlockState -Root $root
    if ($state1.Source -ne 'auto') { throw 'manual state on root2 overwrote auto state on root' }
    if ((Get-CacheBlockState -Root $root3).Blocked) { throw 'third root unexpectedly has a cache block record' }
    if (-not (Save-RootPath -Root $root2)) { throw 'Save-RootPath failed while cache block state exists' }
    $settings = Read-PatcherSettings
    if ($settings['lastRoot'] -ne $root2) { throw 'Save-RootPath did not update lastRoot' }
    if (-not $settings.ContainsKey('cacheBlocks')) { throw 'Save-RootPath dropped cacheBlocks' }
    if ((Get-CacheBlockState -Root $root).Source -ne 'auto') { throw 'Save-RootPath damaged auto cache block state' }
    if ((Get-CacheBlockState -Root $root2).Source -ne 'manual') { throw 'Save-RootPath damaged manual cache block state' }
    if (-not (Save-RootPath -Root $root)) { throw 'Save-RootPath did not switch back to root' }
    if ((Read-PatcherSettings)['lastRoot'] -ne $root) { throw 'lastRoot did not switch back to root' }

    # 切换目录：内存状态跟随当前目录；manual 状态在网络非计费时不被自动恢复。
    [void](Sync-BlockStateForRoot -Root $root2)
    if (-not $script:blocked -or $script:blockSource -ne 'manual') { throw 'switching to the manual root failed' }
    if ((Get-AutoBlockDecision -Blocked $script:blocked -Source $script:blockSource -Metered $false) -ne 'none') { throw 'manual block must not be auto-unblocked on a non-metered network' }
    if ((Get-AutoBlockDecision -Blocked $script:blocked -Source $script:blockSource -Metered $true) -ne 'none') { throw 'manual block should stay while metered' }
    [void](Sync-BlockStateForRoot -Root $root3)
    if ($script:blocked -or $script:blockSource -ne '') { throw 'unblocked root inherited another root state' }
    if ((Get-AutoBlockDecision -Blocked $script:blocked -Source $script:blockSource -Metered $true) -ne 'block') { throw 'unblocked metered root should auto-block' }
    [void](Sync-BlockStateForRoot -Root $root)
    if (-not $script:blocked -or $script:blockSource -ne 'auto') { throw 'switching back to the auto root did not restore auto state' }

    # 模拟自动恢复成功：清除该目录的持久化状态后重启应为未阻止；其它目录与 lastRoot/CDK 保留。
    if (-not (Clear-CacheBlockState -Root $root)) { throw 'Clear-CacheBlockState failed' }
    $script:blocked = $false
    $script:blockSource = ''
    $script:BlockStateRoot = ''
    [void](Sync-BlockStateForRoot -Root $root)
    if ($script:blocked) { throw 'cleared auto state was still restored after simulated restart' }
    $state2 = Get-CacheBlockState -Root $root2
    if (-not $state2.Blocked -or $state2.Source -ne 'manual') { throw 'clearing root state damaged root2 state' }
    $settings = Read-PatcherSettings
    if ($settings['lastRoot'] -ne $root) { throw 'lastRoot lost when clearing cache block state' }
    if (-not $settings.ContainsKey('mirrorChyanCdkEncrypted')) { throw 'CDK lost when clearing cache block state' }
    if (-not $settings.ContainsKey('cacheBlocks')) { throw 'cacheBlocks removed while root2 record still exists' }

    # 清除最后一个 manual 记录后，空的 cacheBlocks 应从设置中移除（保留 lastRoot/CDK）。
    if (-not (Clear-CacheBlockState -Root $root2)) { throw 'Clear-CacheBlockState(root2) failed' }
    $settings = Read-PatcherSettings
    if ($settings.ContainsKey('cacheBlocks')) { throw 'empty cacheBlocks should be removed from settings' }
    if ($settings['lastRoot'] -ne $root) { throw 'lastRoot lost after clearing all cache blocks' }
    if (-not $settings.ContainsKey('mirrorChyanCdkEncrypted')) { throw 'CDK lost after clearing all cache blocks' }
    if ((Get-CdkForRoot -Root $root).Cdk -ne 'TEST-CDK-123') { throw 'CDK no longer readable after cache block state round-trips' }

    [void](Clear-StoredCdkForRoot)
    $after = Read-PatcherSettings
    if ($after.ContainsKey('mirrorChyanCdkEncrypted')) { throw 'CDK was not cleared from settings' }
    if ($after['lastRoot'] -ne $root) { throw 'lastRoot was lost when clearing CDK' }
    Remove-Item -LiteralPath (Join-Path $root 'config\mxu-MaaEnd.json') -Force
    $cdk = Get-CdkForRoot -Root $root
    if ($cdk.Cdk) { throw 'CDK was still returned after clearing both sources' }

    # ===== 保存/清除失败：要有日志，且内存状态仍保持正确 =====
    # 在 settings.json.tmp 位置放一个目录，使 Write-PatcherSettings 的原子写入失败（settings.json 仍可读）。
    $tmpBlocker = "$settingsPath.tmp"
    New-Item -ItemType Directory -Path $tmpBlocker -Force | Out-Null

    # Block 成功后的典型调用顺序：先更新内存状态，再尝试持久化；保存失败只记录告警。
    $script:TestLogMessages = @()
    $script:blocked = $true
    $script:blockSource = 'auto'
    $script:BlockStateRoot = Get-CacheBlockKey $root
    $persisted = Set-CacheBlockState -Root $root -Source 'auto'
    if ($persisted) { throw 'Set-CacheBlockState should report failure when the settings write fails' }
    if (-not $script:blocked -or $script:blockSource -ne 'auto') { throw 'in-memory auto block state was not preserved on save failure' }
    if ((Get-AutoBlockDecision -Blocked $script:blocked -Source $script:blockSource -Metered $false) -ne 'unblock') { throw 'in-memory auto state should still auto-unblock after a save failure' }
    if (@($script:TestLogMessages | Where-Object { $_ -match '保存失败' }).Count -eq 0) { throw 'cache block save failure was not logged' }

    # 先正常写入一条状态，再让写入失败，验证 Unblock 成功但清除持久化失败时内存仍为未阻止且日志有记录。
    Remove-Item -LiteralPath $tmpBlocker -Force
    if (-not (Set-CacheBlockState -Root $root -Source 'auto')) { throw 'Set-CacheBlockState failed while settings write should work' }
    New-Item -ItemType Directory -Path $tmpBlocker -Force | Out-Null
    $script:TestLogMessages = @()
    $script:blocked = $false
    $script:blockSource = ''
    $script:BlockStateRoot = Get-CacheBlockKey $root
    $cleared = Clear-CacheBlockState -Root $root
    if ($cleared) { throw 'Clear-CacheBlockState should report failure when the settings write fails' }
    if ($script:blocked -or $script:blockSource -ne '') { throw 'in-memory unblocked state was not preserved on clear failure' }
    if ((Get-AutoBlockDecision -Blocked $script:blocked -Source $script:blockSource -Metered $true) -ne 'block') { throw 'in-memory unblocked state should still auto-block after a clear failure' }
    if (@($script:TestLogMessages | Where-Object { $_ -match '清除失败' }).Count -eq 0) { throw 'cache block clear failure was not logged' }
    if (-not (Get-CacheBlockState -Root $root).Blocked) { throw 'failed clear should leave the persisted state intact' }
    Remove-Item -LiteralPath $tmpBlocker -Force
    if (-not (Clear-CacheBlockState -Root $root)) { throw 'Clear-CacheBlockState failed after the write blocker was removed' }
    if ((Get-CacheBlockState -Root $root).Blocked) { throw 'cache block state was not cleared after retry' }

    # ===== 旧/异常 cacheBlocks 结构兼容：无效条目忽略，合法条目保留，不破坏其它设置 =====
    $mixed = @{}
    $mixed[$root] = @{ source = 'auto'; at = '2026-01-01T00:00:00+08:00' }
    $mixed[$root2] = @{ source = 'bogus' }
    $mixed[$root3] = 'not-an-object'
    $mixed['C:\Some\Other'] = @{ source = 'MANUAL'; at = '2026-01-02T00:00:00+08:00' }
    $mixedSettings = @{
        lastRoot = $root
        updatedAt = '2026-01-01T00:00:00+08:00'
        mirrorChyanCdkEncrypted = 'GR0GeW4HD2ZgUFN2'
        mirrorChyanCdkProject = 'MaaEnd'
        cacheBlocks = $mixed
    } | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText($settingsPath, $mixedSettings, $utf8NoBom)
    $state = Get-CacheBlockState -Root $root
    if (-not $state.Blocked -or $state.Source -ne 'auto') { throw 'valid entry was lost while parsing mixed cacheBlocks' }
    if ((Get-CacheBlockState -Root $root2).Blocked) { throw 'invalid source entry should be ignored' }
    if ((Get-CacheBlockState -Root $root3).Blocked) { throw 'non-object cacheBlocks entry should be ignored' }
    $stateManual = Get-CacheBlockState -Root 'C:\Some\Other'
    if (-not $stateManual.Blocked -or $stateManual.Source -ne 'manual') { throw 'manual source should be normalized and loaded' }
    if (-not (Set-CacheBlockState -Root $root3 -Source 'manual')) { throw 'Set-CacheBlockState after mixed entries failed' }
    if ((Get-CacheBlockState -Root $root3).Source -ne 'manual') { throw 'root3 manual state was not saved' }
    if ((Get-CacheBlockState -Root $root).Source -ne 'auto') { throw 'existing valid auto entry was lost on resave' }
    if ((Get-CacheBlockState -Root 'C:\Some\Other').Source -ne 'manual') { throw 'existing manual entry was lost on resave' }
    $settings = Read-PatcherSettings
    if ($settings['lastRoot'] -ne $root) { throw 'lastRoot lost while normalizing mixed cacheBlocks' }

    # cacheBlocks 类型完全错误时不应抛异常，并能在下一次保存时自愈。
    [IO.File]::WriteAllText($settingsPath, (@{ lastRoot = $root; cacheBlocks = 'garbage' } | ConvertTo-Json -Depth 4), $utf8NoBom)
    if ((Get-CacheBlockState -Root $root).Blocked) { throw 'string cacheBlocks should be ignored' }
    [IO.File]::WriteAllText($settingsPath, (@{ lastRoot = $root; cacheBlocks = @('x', 'y') } | ConvertTo-Json -Depth 4), $utf8NoBom)
    if ((Get-CacheBlockState -Root $root).Blocked) { throw 'array cacheBlocks should be ignored' }
    if (-not (Set-CacheBlockState -Root $root -Source 'auto')) { throw 'Set-CacheBlockState should recover from malformed cacheBlocks' }
    if ((Get-CacheBlockState -Root $root).Source -ne 'auto') { throw 'cache block state could not be saved after malformed cacheBlocks' }
    if ((Read-PatcherSettings)['lastRoot'] -ne $root) { throw 'lastRoot lost while recovering from malformed cacheBlocks' }

    # ===== assets/config 布局：Get-PatchStatus 复用 Get-MxuConfigFileForRoot，并按实际 cfg basename 匹配备份 =====
    $assetsRoot = Join-Path $tmp 'MaaEndAssets'
    New-Item -ItemType Directory -Path (Join-Path $assetsRoot 'assets\config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $assetsRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $assetsRoot 'assets\interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.5"}', $utf8NoBom)
    [IO.File]::WriteAllText(
        (Join-Path $assetsRoot 'assets\config\mxu-MaaEnd.json'),
        '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":false},"mirrorChyan":{"cdkEncrypted":"GR0GeW4HD2ZgUFN2"}},"instances":[{"controllerName":"Win32-Front"},{"controllerName":"CloudWeb"}]}',
        $utf8NoBom
    )
    $cdk = Get-CdkForRoot -Root $assetsRoot
    if ($cdk.Cdk -ne 'TEST-CDK-123' -or $cdk.Source -ne 'mxu') { throw 'assets/config MXU CDK was not read' }
    $s = Get-PatchStatus -Root $assetsRoot
    if ($s.Version -ne 'v3.6.0-beta.5') { throw "assets layout interface version was not read: $($s.Version)" }
    if (-not $s.MxuConfigPresent) { throw 'assets/config layout: MxuConfigPresent should be true' }
    if ([int]$s.ConnectDelay -ne 12 -or -not $s.ConnectDelayConfigured) { throw "assets/config layout: ConnectDelay should be 12/configured, got $($s.ConnectDelay)/$($s.ConnectDelayConfigured)" }
    if ($s.LocalHotkey -ne '仅前台（原生默认）') { throw "assets/config layout: LocalHotkey should be native-default, got $($s.LocalHotkey)" }
    # basename 不匹配的备份（mxu.json）不应把 mxu-MaaEnd.json 配置误判为本工具已应用。
    [IO.File]::WriteAllText((Join-Path $assetsRoot 'cache\maaend-patcher-backup\1000-mxu.json'), '{"settings":{"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    if ((Get-PatchStatus -Root $assetsRoot).LocalHotkey -ne '仅前台（原生默认）') { throw 'mxu.json backup should not mark mxu-MaaEnd.json config as patched' }
    # 实际 cfg basename（mxu-MaaEnd.json）的备份含 globalEnabled=true 原值 → 视为本工具已应用。
    [IO.File]::WriteAllText((Join-Path $assetsRoot 'cache\maaend-patcher-backup\1001-mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    if ((Get-PatchStatus -Root $assetsRoot).LocalHotkey -ne '仅前台（已应用）') { throw 'mxu-MaaEnd.json backup should mark assets/config mxu-MaaEnd.json config as patched' }

    # 根目录 config/mxu.json 布局：同样按实际 cfg basename 匹配备份（mxu.json 与 mxu-MaaEnd.json 互不混用）。
    $legacyRoot = Join-Path $tmp 'MaaEndLegacyConfig'
    New-Item -ItemType Directory -Path (Join-Path $legacyRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $legacyRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $legacyRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.5"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $legacyRoot 'config\mxu.json'), '{"settings":{"preActionConnectDelaySec":7,"hotkeys":{"globalEnabled":false}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $legacyRoot
    if (-not $s.MxuConfigPresent -or [int]$s.ConnectDelay -ne 7) { throw 'root config/mxu.json layout was not detected' }
    if ($s.LocalHotkey -ne '仅前台（原生默认）') { throw 'mxu.json without a matching backup should be native-default' }
    [IO.File]::WriteAllText((Join-Path $legacyRoot 'cache\maaend-patcher-backup\2000-mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    if ((Get-PatchStatus -Root $legacyRoot).LocalHotkey -ne '仅前台（原生默认）') { throw 'mxu-MaaEnd.json backup should not mark mxu.json config as patched' }
    [IO.File]::WriteAllText((Join-Path $legacyRoot 'cache\maaend-patcher-backup\2001-mxu.json'), '{"settings":{"preActionConnectDelaySec":7,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    if ((Get-PatchStatus -Root $legacyRoot).LocalHotkey -ne '仅前台（已应用）') { throw 'mxu.json backup should mark mxu.json config as patched' }

    # 无 MXU 配置时保持原有默认值（不因 assets 逻辑回归）。
    $noCfgRoot = Join-Path $tmp 'MaaEndNoMxuConfig'
    New-Item -ItemType Directory -Path $noCfgRoot -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $noCfgRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.5"}', $utf8NoBom)
    $s = Get-PatchStatus -Root $noCfgRoot
    if ($s.MxuConfigPresent) { throw 'root without MXU config should report MxuConfigPresent=false' }
    if ([int]$s.ConnectDelay -ne 5 -or $s.ConnectDelayConfigured) { throw 'root without MXU config should keep ConnectDelay=5/unconfigured' }
    if ($s.LocalHotkey -ne '未知') { throw "root without MXU config should report LocalHotkey=未知, got $($s.LocalHotkey)" }

    # ===== 补丁状态三级摘要（Patched / PartialApplied / 尚未应用） =====
    # 初始干净目录（beta 版本，无任何补丁）→ 尚未应用（红）。
    $summaryClean = Join-Path $tmp 'MaaEndSummaryClean'
    New-Item -ItemType Directory -Path $summaryClean -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryClean 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryClean
    if ($s.Patched -or $s.PartialApplied) { throw 'clean beta fixture should be neither Patched nor PartialApplied' }
    $d = Get-PatchSummaryDisplay -Status $s
    if ($d.Text -ne '补丁状态：尚未应用' -or $d.ColorName -ne 'Firebrick') { throw "clean summary should be 尚未应用/Firebrick, got $($d.Text)/$($d.ColorName)" }

    # MXU 既有配置（delay=12、globalEnabled=false 原生仅前台）不算本工具已应用：ConnectDelayConfigured 不计入 PartialApplied。
    $summaryDelay = Join-Path $tmp 'MaaEndSummaryDelayOnly'
    New-Item -ItemType Directory -Path (Join-Path $summaryDelay 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $summaryDelay 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryDelay 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryDelay 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":false}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryDelay
    if (-not $s.MxuConfigPresent -or -not $s.ConnectDelayConfigured) { throw 'delay-only fixture: MXU config/delay should be detected' }
    if ($s.LocalHotkey -ne '仅前台（原生默认）') { throw "delay-only fixture: LocalHotkey should be 原生默认, got $($s.LocalHotkey)" }
    if ($s.Patched -or $s.PartialApplied) { throw 'ConnectDelayConfigured and native-default hotkey alone must not count as applied' }

    # 仅 LocalHotkey 已应用（存在 globalEnabled=true 的原始备份）→ PartialApplied，但 Patched 仍 false。
    [IO.File]::WriteAllText((Join-Path $summaryDelay 'cache\maaend-patcher-backup\3000-mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryDelay
    if ($s.LocalHotkey -ne '仅前台（已应用）') { throw "hotkey-only fixture: LocalHotkey should be 已应用, got $($s.LocalHotkey)" }
    if ($s.ConnectDelayApplied) { throw 'hotkey-only fixture: backup delay equals current => ConnectDelayApplied must stay false' }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'hotkey-only fixture should be PartialApplied but not Patched' }
    $d = Get-PatchSummaryDisplay -Status $s
    if ($d.Text -ne '补丁状态：已应用（部分功能）' -or $d.ColorName -ne 'DarkOrange') { throw "hotkey-only summary wrong: $($d.Text)/$($d.ColorName)" }

    # 仅 AutoUpdate 已禁用（非强制）：custom 版本 → PartialApplied，但 Patched 仍 false。
    $summaryDebug = Join-Path $tmp 'MaaEndSummaryDebugOnly'
    New-Item -ItemType Directory -Path $summaryDebug -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryDebug 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-custom.3"}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryDebug
    if ($s.AutoUpdate -ne '已禁用（非强制）') { throw "debug-only fixture: AutoUpdate should be 已禁用（非强制）, got $($s.AutoUpdate)" }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'AutoUpdate disabled alone should be PartialApplied but not Patched' }

    # 仅 launch-order（版本仍为 beta，无版本 meta）→ LaunchTasks 已启用 → PartialApplied，Patched false。
    $summaryLaunch = Join-Path $tmp 'MaaEndSummaryLaunchOnly'
    $summaryLaunchAssets = Join-Path $summaryLaunch 'assets'
    New-Item -ItemType Directory -Path (Join-Path $summaryLaunchAssets 'tasks') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $summaryLaunchAssets 'resource') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryLaunchAssets 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3","import":["tasks/MaaEndPatcherLaunchTasks.json"]}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryLaunchAssets 'tasks\MaaEndPatcherLaunchTasks.json'), '{}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryLaunchAssets 'resource\MaaEndPatcherLaunchTask.ps1'), '# stub', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryLaunch
    if ($s.AutoUpdate -eq '已禁用（非强制）') { throw 'launch-only fixture should keep beta AutoUpdate so only LaunchTasks contributes' }
    if ($s.AutoTeleport -like '已恢复*' -or $s.NodesReady -eq '已就绪') { throw 'launch-only fixture should not have teleport/nodes applied' }
    if ($s.LaunchTasks -ne '已启用') { throw "launch-only fixture: LaunchTasks should be 已启用, got $($s.LaunchTasks)" }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'launch-only should be PartialApplied but not Patched' }
    $d = Get-PatchSummaryDisplay -Status $s
    if ($d.Text -ne '补丁状态：已应用（部分功能）' -or $d.ColorName -ne 'DarkOrange') { throw "launch-only summary wrong: $($d.Text)/$($d.ColorName)" }

    # 仅 AutoTeleport 已恢复（节点未就绪）→ PartialApplied，Patched false。
    $summaryTeleport = Join-Path $tmp 'MaaEndSummaryTeleportOnly'
    New-Item -ItemType Directory -Path (Join-Path $summaryTeleport 'tasks') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryTeleport 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryTeleport 'tasks\ItemTransfer.json'), '{"task":[{"option":["AutoTeleport"]}]}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryTeleport
    if ($s.AutoTeleport -notlike '已恢复*' -or $s.NodesReady -eq '已就绪') { throw 'teleport-only fixture: expected AutoTeleport restored and NodesReady not ready' }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'teleport-only should be PartialApplied but not Patched' }

    # 仅 NodesReady 已就绪（传送未恢复）→ PartialApplied，Patched false。
    $summaryNodes = Join-Path $tmp 'MaaEndSummaryNodesOnly'
    New-Item -ItemType Directory -Path (Join-Path $summaryNodes 'resource\pipeline') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryNodes 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryNodes 'resource\pipeline\nodes.json'), '{"ItemTransfer":{"next":["ItemTransferInBackpack"]}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryNodes
    if ($s.NodesReady -ne '已就绪' -or $s.AutoTeleport -like '已恢复*') { throw 'nodes-only fixture: expected NodesReady only' }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'nodes-only should be PartialApplied but not Patched' }

    # 仅 LegacyCrafting 已启用（import + 生成文件）→ PartialApplied，Patched false。
    $summaryLegacy = Join-Path $tmp 'MaaEndSummaryLegacyOnly'
    New-Item -ItemType Directory -Path (Join-Path $summaryLegacy 'tasks') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryLegacy 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3","import":["tasks/MaaEndPatcherLegacyCrafting.json"]}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryLegacy 'tasks\MaaEndPatcherLegacyCrafting.json'), '{}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryLegacy
    if ($s.LegacyCrafting -ne '已启用' -or $s.Patched -or -not $s.PartialApplied) { throw "legacy-only should be PartialApplied but not Patched (LegacyCrafting=$($s.LegacyCrafting))" }

    # 仅 ZiplineAlways 已解锁 → PartialApplied，Patched false。
    $summaryZipline = Join-Path $tmp 'MaaEndSummaryZiplineOnly'
    New-Item -ItemType Directory -Path (Join-Path $summaryZipline 'tasks\setting') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryZipline 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryZipline 'tasks\setting\Zipline.json'), '{"option":{"ZiplineRouting":{"cases":[{"name":"Always"}]}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryZipline
    if ($s.ZiplineAlways -ne '已解锁' -or $s.Patched -or -not $s.PartialApplied) { throw "zipline-only should be PartialApplied but not Patched (ZiplineAlways=$($s.ZiplineAlways))" }

    # 全量应用（custom 版本 + 传送 + 节点 + launch）→ Patched=true、PartialApplied=true → 已是最新（绿）。
    $summaryFull = Join-Path $tmp 'MaaEndSummaryFull'
    $summaryFullAssets = Join-Path $summaryFull 'assets'
    New-Item -ItemType Directory -Path (Join-Path $summaryFullAssets 'tasks') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $summaryFullAssets 'resource\pipeline') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $summaryFullAssets 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-custom.3","import":["tasks/MaaEndPatcherLaunchTasks.json"]}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryFullAssets 'tasks\ItemTransfer.json'), '{"task":[{"option":["AutoTeleport"]}]}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryFullAssets 'resource\pipeline\nodes.json'), '{"ItemTransfer":{"next":["ItemTransferInBackpack"]}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryFullAssets 'tasks\MaaEndPatcherLaunchTasks.json'), '{}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $summaryFullAssets 'resource\MaaEndPatcherLaunchTask.ps1'), '# stub', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryFull
    if (-not $s.Patched -or -not $s.PartialApplied) { throw "full fixture should be Patched and PartialApplied (Patched=$($s.Patched), AutoUpdate=$($s.AutoUpdate), Teleport=$($s.AutoTeleport), Nodes=$($s.NodesReady))" }
    $d = Get-PatchSummaryDisplay -Status $s
    if ($d.Text -ne '补丁状态：已是最新' -or $d.ColorName -ne 'ForestGreen') { throw "full summary should be 已是最新/ForestGreen, got $($d.Text)/$($d.ColorName)" }

    # 保留 Patched 语义：beta 版本（AutoUpdate=未禁用）下，只要版本可识别+传送+节点就绪，仍为已是最新。
    [IO.File]::WriteAllText((Join-Path $summaryFullAssets 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3","import":["tasks/MaaEndPatcherLaunchTasks.json"]}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryFull
    if ($s.AutoUpdate -eq '已禁用（非强制）') { throw 'beta full fixture should not have AutoUpdate disabled' }
    if (-not $s.Patched -or -not $s.PartialApplied) { throw 'Patched semantics must stay: beta version + teleport + nodes => Patched' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：已是最新') { throw 'beta full fixture summary should be 已是最新' }

    # Get-PatchSummaryDisplay 纯逻辑：Patched 优先于 PartialApplied；两者皆 false → 尚未应用。
    $d = Get-PatchSummaryDisplay -Status ([ordered]@{ Patched = $true; PartialApplied = $true })
    if ($d.Text -ne '补丁状态：已是最新' -or $d.ColorName -ne 'ForestGreen') { throw 'summary precedence: Patched should win over PartialApplied' }
    $d = Get-PatchSummaryDisplay -Status ([ordered]@{ Patched = $false; PartialApplied = $false })
    if ($d.Text -ne '补丁状态：尚未应用' -or $d.ColorName -ne 'Firebrick') { throw 'summary fallback should be 尚未应用/Firebrick' }

    # ===== N-01：混合配置布局按名称优先跨目录（root mxu-MaaEnd → assets mxu-MaaEnd → root mxu.json → assets mxu.json） =====
    $mixedCfg = Join-Path $tmp 'MaaEndMixedConfig'
    New-Item -ItemType Directory -Path (Join-Path $mixedCfg 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $mixedCfg 'assets\config') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $mixedCfg 'assets\interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $mixedCfg 'config\mxu.json'), '{"settings":{"preActionConnectDelaySec":7,"mirrorChyan":{"cdk":"ROOT-MXU-JSON-SHOULD-NOT-WIN"}}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $mixedCfg 'assets\config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true},"mirrorChyan":{"cdkEncrypted":"GR0GeW4HD2ZgUFN2"}}}', $utf8NoBom)
    $found = Get-MxuConfigFileForRoot -Root $mixedCfg -ProjectName 'MaaEnd'
    $expectedCfg = [IO.Path]::GetFullPath((Join-Path $mixedCfg 'assets\config\mxu-MaaEnd.json'))
    if (-not $found -or -not [string]::Equals([IO.Path]::GetFullPath($found), $expectedCfg, [StringComparison]::OrdinalIgnoreCase)) {
        throw "N-01 mixed layout: expected assets/config/mxu-MaaEnd.json, got $found"
    }
    $s = Get-PatchStatus -Root $mixedCfg
    if (-not $s.MxuConfigPresent -or [int]$s.ConnectDelay -ne 12) { throw "N-01 mixed layout: ConnectDelay should come from assets mxu-MaaEnd.json (12), got $($s.ConnectDelay)" }
    $cdk = Get-CdkForRoot -Root $mixedCfg
    if ($cdk.Cdk -ne 'TEST-CDK-123' -or $cdk.Source -ne 'mxu') { throw "N-01 mixed layout: CDK should come from the same winning config, got $($cdk.Source)/$($cdk.Cdk)" }

    # 同名时 root 优先于 assets：root/config/mxu-MaaEnd.json 胜过 assets/config/mxu-MaaEnd.json、root/config/mxu.json 与 assets/config/mxu.json。
    $mixedCfg2 = Join-Path $tmp 'MaaEndMixedConfigNamePriority'
    New-Item -ItemType Directory -Path (Join-Path $mixedCfg2 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $mixedCfg2 'assets\config') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $mixedCfg2 'assets\interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $mixedCfg2 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":6}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $mixedCfg2 'assets\config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $mixedCfg2 'config\mxu.json'), '{"settings":{"preActionConnectDelaySec":7}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $mixedCfg2 'assets\config\mxu.json'), '{"settings":{"preActionConnectDelaySec":9}}', $utf8NoBom)
    $found = Get-MxuConfigFileForRoot -Root $mixedCfg2 -ProjectName 'MaaEnd'
    $expectedCfg = [IO.Path]::GetFullPath((Join-Path $mixedCfg2 'config\mxu-MaaEnd.json'))
    if (-not $found -or -not [string]::Equals([IO.Path]::GetFullPath($found), $expectedCfg, [StringComparison]::OrdinalIgnoreCase)) { throw "N-01 name priority: expected root/config/mxu-MaaEnd.json, got $found" }
    $s = Get-PatchStatus -Root $mixedCfg2
    if ([int]$s.ConnectDelay -ne 6) { throw "N-01 name priority: ConnectDelay should be 6 from root mxu-MaaEnd.json, got $($s.ConnectDelay)" }

    # 无 mxu-MaaEnd.json 时，root/config/mxu.json 优先于 assets/config/mxu.json。
    $mixedCfg3 = Join-Path $tmp 'MaaEndMixedConfigJsonRoot'
    New-Item -ItemType Directory -Path (Join-Path $mixedCfg3 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $mixedCfg3 'assets\config') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $mixedCfg3 'assets\interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $mixedCfg3 'config\mxu.json'), '{"settings":{"preActionConnectDelaySec":7}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $mixedCfg3 'assets\config\mxu.json'), '{"settings":{"preActionConnectDelaySec":9}}', $utf8NoBom)
    $found = Get-MxuConfigFileForRoot -Root $mixedCfg3 -ProjectName 'MaaEnd'
    $expectedCfg = [IO.Path]::GetFullPath((Join-Path $mixedCfg3 'config\mxu.json'))
    if (-not $found -or -not [string]::Equals([IO.Path]::GetFullPath($found), $expectedCfg, [StringComparison]::OrdinalIgnoreCase)) { throw "N-01 mxu.json dir priority: expected root/config/mxu.json, got $found" }
    if ([int](Get-PatchStatus -Root $mixedCfg3).ConnectDelay -ne 7) { throw 'N-01 mxu.json dir priority: ConnectDelay should be 7' }

    # root 单配置 / assets 单配置行为不变。
    $rootOnlyCfg = Join-Path $tmp 'MaaEndRootOnlyConfig'
    New-Item -ItemType Directory -Path (Join-Path $rootOnlyCfg 'config') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $rootOnlyCfg 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $rootOnlyCfg 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":8}}', $utf8NoBom)
    $found = Get-MxuConfigFileForRoot -Root $rootOnlyCfg -ProjectName 'MaaEnd'
    if (-not $found -or -not [string]::Equals([IO.Path]::GetFullPath($found), [IO.Path]::GetFullPath((Join-Path $rootOnlyCfg 'config\mxu-MaaEnd.json')), [StringComparison]::OrdinalIgnoreCase)) { throw "N-01 root-only config lookup changed: $found" }
    if ([int](Get-PatchStatus -Root $rootOnlyCfg).ConnectDelay -ne 8) { throw 'N-01 root-only ConnectDelay should be 8' }

    $assetsOnlyCfg = Join-Path $tmp 'MaaEndAssetsOnlyConfig'
    New-Item -ItemType Directory -Path (Join-Path $assetsOnlyCfg 'assets\config') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $assetsOnlyCfg 'assets\interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $assetsOnlyCfg 'assets\config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12}}', $utf8NoBom)
    $found = Get-MxuConfigFileForRoot -Root $assetsOnlyCfg -ProjectName 'MaaEnd'
    if (-not $found -or -not [string]::Equals([IO.Path]::GetFullPath($found), [IO.Path]::GetFullPath((Join-Path $assetsOnlyCfg 'assets\config\mxu-MaaEnd.json')), [StringComparison]::OrdinalIgnoreCase)) { throw "N-01 assets-only config lookup changed: $found" }
    if ([int](Get-PatchStatus -Root $assetsOnlyCfg).ConnectDelay -ne 12) { throw 'N-01 assets-only ConnectDelay should be 12' }

    # ===== N-02：delay-only 不算已应用；delay 经工具改过（备份可证）才计入 PartialApplied / 一键还原 =====
    # (a) 仅 MXU 原有 delay=12、无备份 → 尚未应用；一键还原 hasApplied 不因它触发。
    $delayOnlyRoot = Join-Path $tmp 'MaaEndDelayOnly'
    New-Item -ItemType Directory -Path (Join-Path $delayOnlyRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $delayOnlyRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $delayOnlyRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayOnlyRoot 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $delayOnlyRoot
    if (-not $s.MxuConfigPresent -or [int]$s.ConnectDelay -ne 12 -or -not $s.ConnectDelayConfigured) { throw 'N-02 delay-only: config should be detected with delay 12' }
    if ($s.ConnectDelayApplied) { throw 'N-02 delay-only: no backup => ConnectDelayApplied must be false' }
    if ($s.Patched -or $s.PartialApplied) { throw 'N-02 delay-only: no backup => must not be applied' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：尚未应用') { throw 'N-02 delay-only: summary must be 尚未应用' }
    if (Test-HasAppliedPatch -Status $s) { throw 'N-02 delay-only: one-click restore hasApplied must not trigger on pre-existing delay' }

    # (b) delay 12→10，且最早备份含原值 12 → ConnectDelayApplied=true → 已应用（部分功能）；一键还原可触发。
    $delayAppliedRoot = Join-Path $tmp 'MaaEndDelayApplied'
    New-Item -ItemType Directory -Path (Join-Path $delayAppliedRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $delayAppliedRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $delayAppliedRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayAppliedRoot 'cache\maaend-patcher-backup\1700000000000-mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayAppliedRoot 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":10,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $delayAppliedRoot
    if ([int]$s.ConnectDelay -ne 10 -or -not $s.ConnectDelayConfigured) { throw 'N-02 delay-applied: current delay should be 10' }
    if (-not $s.ConnectDelayApplied) { throw 'N-02 delay-applied: backup delay 12 vs current 10 => ConnectDelayApplied must be true' }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'N-02 delay-applied: should be PartialApplied but not Patched' }
    $d = Get-PatchSummaryDisplay -Status $s
    if ($d.Text -ne '补丁状态：已应用（部分功能）' -or $d.ColorName -ne 'DarkOrange') { throw "N-02 delay-applied summary wrong: $($d.Text)/$($d.ColorName)" }
    if (-not (Test-HasAppliedPatch -Status $s)) { throw 'N-02 delay-applied: one-click restore hasApplied should be true' }

    # (c) 还原回 12（最早备份仍为 12，之后可能又有 10 的备份）→ 尚未应用，一键还原不再因 delay 触发。
    [IO.File]::WriteAllText((Join-Path $delayAppliedRoot 'cache\maaend-patcher-backup\1700000005000-mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":10,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayAppliedRoot 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $delayAppliedRoot
    if ($s.ConnectDelayApplied) { throw 'N-02 restored: earliest backup delay equals current => ConnectDelayApplied must be false' }
    if ($s.Patched -or $s.PartialApplied) { throw 'N-02 restored: should be neither Patched nor PartialApplied' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：尚未应用') { throw 'N-02 restored: summary must be 尚未应用' }
    if (Test-HasAppliedPatch -Status $s) { throw 'N-02 restored: one-click restore hasApplied should be false' }

    # (d) 备份与当前 delay 相同（例如仅为快捷键补丁做的备份）→ ConnectDelayApplied=false，不额外贡献 PartialApplied。
    $delaySameRoot = Join-Path $tmp 'MaaEndDelaySameBackup'
    New-Item -ItemType Directory -Path (Join-Path $delaySameRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $delaySameRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $delaySameRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delaySameRoot 'cache\maaend-patcher-backup\1600000000000-mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delaySameRoot 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $delaySameRoot
    if ($s.ConnectDelayApplied -or $s.PartialApplied) { throw 'N-02 same delay backup must not mark delay/hotkey applied' }

    # (e) 字段“有无”不同：原配置有 delay=12，工具改回默认（当前无字段/5 秒）→ 视为改过 → 部分功能；反向（备份无字段，当前 10）也成立。
    $delayRemovedRoot = Join-Path $tmp 'MaaEndDelayRemoved'
    New-Item -ItemType Directory -Path (Join-Path $delayRemovedRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $delayRemovedRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $delayRemovedRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayRemovedRoot 'cache\maaend-patcher-backup\1500000000000-mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayRemovedRoot 'config\mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $delayRemovedRoot
    if (-not $s.ConnectDelayApplied -or $s.Patched -or -not $s.PartialApplied) { throw 'N-02 field removed: backup has field vs current absent => ConnectDelayApplied/PartialApplied true' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：已应用（部分功能）') { throw 'N-02 field removed: summary should be 已应用（部分功能）' }

    $delayAddedRoot = Join-Path $tmp 'MaaEndDelayAdded'
    New-Item -ItemType Directory -Path (Join-Path $delayAddedRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $delayAddedRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $delayAddedRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayAddedRoot 'cache\maaend-patcher-backup\1400000000000-mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayAddedRoot 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":10,"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $delayAddedRoot
    if (-not $s.ConnectDelayApplied -or $s.Patched -or -not $s.PartialApplied) { throw 'N-02 field added: backup lacks field vs current 10 => ConnectDelayApplied/PartialApplied true' }

    # (f) 最早备份损坏/无 settings 时跳过，使用最早的“有效 cfg 备份”。
    $delayCorruptRoot = Join-Path $tmp 'MaaEndDelayCorruptFirstBackup'
    New-Item -ItemType Directory -Path (Join-Path $delayCorruptRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $delayCorruptRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $delayCorruptRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayCorruptRoot 'cache\maaend-patcher-backup\1300000000000-mxu-MaaEnd.json'), '{not-valid-json', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayCorruptRoot 'cache\maaend-patcher-backup\1300000000001-mxu-MaaEnd.json'), '{"version":1}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayCorruptRoot 'cache\maaend-patcher-backup\1300000000002-mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":12}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $delayCorruptRoot 'config\mxu-MaaEnd.json'), '{"settings":{"preActionConnectDelaySec":10}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $delayCorruptRoot
    if (-not $s.ConnectDelayApplied -or -not $s.PartialApplied) { throw 'N-02 corrupt/valueless earlier backups: should use earliest valid cfg backup (delay 12) => applied' }

    # 全量/初始/资产场景保持：全量 custom+teleport+nodes 仍 Patched（已是最新），且无 MXU 配置不会误报 delay。
    $fullAfter = Get-PatchStatus -Root $summaryFull
    if (-not $fullAfter.Patched -or (Get-PatchSummaryDisplay -Status $fullAfter).Text -ne '补丁状态：已是最新') { throw 'N-02 regression: full fixture must remain 已是最新' }
    if ($fullAfter.ConnectDelayApplied) { throw 'N-02 full fixture without MXU config should not report ConnectDelayApplied' }
    if ((Get-PatchStatus -Root $summaryClean).ConnectDelayApplied -or (Get-PatchSummaryDisplay -Status (Get-PatchStatus -Root $summaryClean)).Text -ne '补丁状态：尚未应用') { throw 'N-02 regression: clean fixture must remain 尚未应用' }

    # ===== Stop-MaaEndProcess 逻辑：Path 为空/不可读的同名进程不能静默忽略；正常 Path 可读的 dummy 仍归入 Targets =====
    $procRoot = Join-Path $tmp 'MaaEndProcessRoot'
    New-Item -ItemType Directory -Path $procRoot -Force | Out-Null
    $procRootPrefix = Get-NormalizedRootPrefix -Root $procRoot
    if (-not $procRootPrefix) { throw 'Get-NormalizedRootPrefix failed for process test root' }
    $throwingPath = [pscustomobject]@{ ProcessName = 'MaaEnd-Unreadable'; Id = 9104 }
    $throwingPath | Add-Member -MemberType ScriptProperty -Name Path -Value { throw 'Access denied' }
    $fakeProcesses = @(
        [pscustomobject]@{ ProcessName = 'MaaEnd'; Id = 9101; Path = (Join-Path $procRoot 'MaaEnd.exe') },
        [pscustomobject]@{ ProcessName = 'MaaEnd'; Id = 9102; Path = $null },
        [pscustomobject]@{ ProcessName = 'MXU'; Id = 9103; Path = '' },
        $throwingPath,
        [pscustomobject]@{ ProcessName = 'MaaEnd'; Id = 9105; Path = (Join-Path $tmp 'OtherMaaEnd\MaaEnd.exe') },
        [pscustomobject]@{ ProcessName = 'notepad'; Id = 9106; Path = (Join-Path $procRoot 'notepad.exe') }
    )
    $candidates = Get-MaaEndProcessCandidates -RootPrefix $procRootPrefix -Processes $fakeProcesses
    $targetIds = @($candidates.Targets | ForEach-Object { [int]$_.Id })
    $unknownIds = @($candidates.UnknownPath | ForEach-Object { [int]$_.Id })
    if ($targetIds.Count -ne 1 -or $targetIds[0] -ne 9101) { throw "Process candidates: Targets should be [9101], got [$($targetIds -join ',')]" }
    if ($unknownIds.Count -ne 3 -or ($unknownIds -notcontains 9102) -or ($unknownIds -notcontains 9103) -or ($unknownIds -notcontains 9104)) { throw "Process candidates: UnknownPath should be [9102,9103,9104], got [$($unknownIds -join ',')]" }
    if (($targetIds -contains 9105) -or ($targetIds -contains 9106) -or ($unknownIds -contains 9105) -or ($unknownIds -contains 9106)) { throw 'Process candidates: other-root/unrelated processes must be ignored' }
    if ((Get-ProcessPathOrEmpty -Process ([pscustomobject]@{ Path = ' C:\x\MaaEnd.exe ' })) -ne 'C:\x\MaaEnd.exe') { throw 'Get-ProcessPathOrEmpty should trim a readable path' }
    if ((Get-ProcessPathOrEmpty -Process $throwingPath) -ne '') { throw 'Get-ProcessPathOrEmpty should return empty for unreadable Path (no throw)' }
    if ((Get-ProcessPathOrEmpty -Process $null) -ne '') { throw 'Get-ProcessPathOrEmpty should return empty for null process' }

    # ===== R-02：缺 hotkeys 的备份只有在当前 hotkeys 是工具最小形状时才算“仅前台（已应用）” =====
    # (a) 反例：先 connect-delay 产生缺 hotkeys 的备份，后 MXU 原生写入 globalEnabled:false + screenshot → 不得误判已应用。
    $hotkeyNativeRoot = Join-Path $tmp 'MaaEndHotkeyNativeWithMissingBackup'
    New-Item -ItemType Directory -Path (Join-Path $hotkeyNativeRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $hotkeyNativeRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $hotkeyNativeRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $hotkeyNativeRoot 'cache\maaend-patcher-backup\1700000000000-mxu-MaaEnd.json'), '{"settings":{"theme":"dark"}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $hotkeyNativeRoot 'config\mxu-MaaEnd.json'), '{"settings":{"theme":"dark","hotkeys":{"globalEnabled":false,"screenshot":"F8"}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $hotkeyNativeRoot
    if ($s.LocalHotkey -eq '仅前台（已应用）') { throw 'R-02: missing-hotkeys backup + current hotkeys with extra key must NOT be judged applied' }
    if ($s.LocalHotkey -ne '仅前台（原生默认）') { throw "R-02: expected 仅前台（原生默认）, got $($s.LocalHotkey)" }
    if ($s.Patched -or $s.PartialApplied) { throw 'R-02: MXU-native hotkeys with screenshot must not make Patched/PartialApplied true' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：尚未应用') { throw 'R-02: summary should stay 尚未应用 for MXU-native hotkeys' }
    if (Test-HasAppliedPatch -Status $s) { throw 'R-02: one-click hasApplied must not trigger for MXU-native hotkeys' }

    # (b) 备份缺 hotkeys + 当前 hotkeys 仅为工具最小形状 {globalEnabled:false} → 仍判已应用（部分功能）。
    $hotkeyToolShapeRoot = Join-Path $tmp 'MaaEndHotkeyToolShapeWithMissingBackup'
    New-Item -ItemType Directory -Path (Join-Path $hotkeyToolShapeRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $hotkeyToolShapeRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $hotkeyToolShapeRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $hotkeyToolShapeRoot 'cache\maaend-patcher-backup\1700000000000-mxu-MaaEnd.json'), '{"settings":{"theme":"dark"}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $hotkeyToolShapeRoot 'config\mxu-MaaEnd.json'), '{"settings":{"theme":"dark","hotkeys":{"globalEnabled":false}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $hotkeyToolShapeRoot
    if ($s.LocalHotkey -ne '仅前台（已应用）') { throw "R-02 tool shape: expected 仅前台（已应用）, got $($s.LocalHotkey)" }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'R-02 tool shape: should be PartialApplied but not Patched' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：已应用（部分功能）') { throw 'R-02 tool shape: summary should be 已应用（部分功能）' }
    if (-not (Test-HasAppliedPatch -Status $s)) { throw 'R-02 tool shape: one-click hasApplied should be true' }

    # (c) 备份明确含 hotkeys 且 globalEnabled!==false → 仍算已应用（当前即使带 screenshot 等其它键）。
    $hotkeyExplicitRoot = Join-Path $tmp 'MaaEndHotkeyExplicitBackup'
    New-Item -ItemType Directory -Path (Join-Path $hotkeyExplicitRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $hotkeyExplicitRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $hotkeyExplicitRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $hotkeyExplicitRoot 'cache\maaend-patcher-backup\1700000000000-mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":true,"screenshot":"F8"}}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $hotkeyExplicitRoot 'config\mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":false,"screenshot":"F8"}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $hotkeyExplicitRoot
    if ($s.LocalHotkey -ne '仅前台（已应用）') { throw "R-02 explicit backup: expected 仅前台（已应用）, got $($s.LocalHotkey)" }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'R-02 explicit backup: should be PartialApplied but not Patched' }
    if (-not (Test-HasAppliedPatch -Status $s)) { throw 'R-02 explicit backup: one-click hasApplied should be true' }

    # (d) 备份明确含 hotkeys 但 globalEnabled:false → 不算已应用（即便当前只有 globalEnabled:false）。
    $hotkeyExplicitFalseRoot = Join-Path $tmp 'MaaEndHotkeyExplicitFalseBackup'
    New-Item -ItemType Directory -Path (Join-Path $hotkeyExplicitFalseRoot 'config') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $hotkeyExplicitFalseRoot 'cache\maaend-patcher-backup') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $hotkeyExplicitFalseRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.3"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $hotkeyExplicitFalseRoot 'cache\maaend-patcher-backup\1700000000000-mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":false}}}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $hotkeyExplicitFalseRoot 'config\mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":false}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $hotkeyExplicitFalseRoot
    if ($s.LocalHotkey -ne '仅前台（原生默认）') { throw "R-02 explicit false backup: expected 仅前台（原生默认）, got $($s.LocalHotkey)" }
    if ($s.PartialApplied -or (Test-HasAppliedPatch -Status $s)) { throw 'R-02 explicit false backup: must not count as applied' }


    # ===== R-03：官方预发布（preview/alpha/nightly，无 -custom.N）不判成工具禁用 =====
    # 版本 → AutoUpdate 标签（通过 Get-PatchStatus 端到端验证，不依赖额外 helper）。
    $autoUpdateCases = [ordered]@{
        'v3.6.0-preview.1'          = '官方预发布（不自动更新）'
        'v3.6.0-alpha.1'            = '官方预发布（不自动更新）'
        'v3.6.0-nightly'            = '官方预发布（不自动更新）'
        'v3.6.0-preview.1-custom.2' = '已禁用（非强制）'
        'v3.6.0-custom.3'           = '已禁用（非强制）'
        'DEBUG_VERSION'             = '已禁用（非强制）'
        'v3.6.0-beta.3'             = '未禁用（仍会自动更新）'
        'v3.6.0-rc.1'               = '未禁用（仍会自动更新）'
        'v3.6.0'                    = '未禁用（仍会自动更新）'
        'garbage'                   = '未知'
    }
    $autoUpdateCaseIndex = 0
    foreach ($caseVersion in $autoUpdateCases.Keys) {
        $caseRoot = Join-Path $tmp ('MaaEndAutoUpdateCase-' + $autoUpdateCaseIndex)
        New-Item -ItemType Directory -Path $caseRoot -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $caseRoot 'interface.json'), ('{"name":"MaaEnd","version":"' + $caseVersion + '"}'), $utf8NoBom)
        $caseStatus = Get-PatchStatus -Root $caseRoot
        if ($caseStatus.AutoUpdate -ne $autoUpdateCases[$caseVersion]) { throw "R-03 label case ${caseVersion}: expected $($autoUpdateCases[$caseVersion]), got $($caseStatus.AutoUpdate)" }
        $autoUpdateCaseIndex++
    }
    if ('官方预发布（不自动更新）' -like '已禁用*') { throw 'R-03: official-preview label must not start with 已禁用' }

    # (1) fresh preview：AutoUpdate 独立标签，Patched/PartialApplied=false，摘要尚未应用，一键还原不触发。
    $previewFresh = Join-Path $tmp 'MaaEndPreviewFresh'
    New-Item -ItemType Directory -Path $previewFresh -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $previewFresh 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-preview.1"}', $utf8NoBom)
    $s = Get-PatchStatus -Root $previewFresh
    if ($s.Version -ne 'v3.6.0-preview.1') { throw "R-03 fresh preview: version not read: $($s.Version)" }
    if ($s.AutoUpdate -ne '官方预发布（不自动更新）') { throw "R-03 fresh preview: AutoUpdate wrong: $($s.AutoUpdate)" }
    if ($s.AutoUpdate -like '已禁用*') { throw 'R-03 fresh preview: AutoUpdate must not start with 已禁用' }
    if ($s.Patched -or $s.PartialApplied) { throw 'R-03 fresh preview: must be neither Patched nor PartialApplied' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：尚未应用') { throw 'R-03 fresh preview: summary should be 尚未应用' }
    if (Test-HasAppliedPatch -Status $s) { throw 'R-03 fresh preview: one-click hasApplied must be false' }

    # alpha / nightly fresh 同样按官方预发布处理。
    foreach ($pv in @('v3.6.0-alpha.1', 'v3.6.0-nightly')) {
        $pvRoot = Join-Path $tmp ('MaaEndPreview-' + ($pv -replace '[^0-9A-Za-z]', '_'))
        New-Item -ItemType Directory -Path $pvRoot -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $pvRoot 'interface.json'), ('{"name":"MaaEnd","version":"' + $pv + '"}'), $utf8NoBom)
        $pvStatus = Get-PatchStatus -Root $pvRoot
        if ($pvStatus.AutoUpdate -ne '官方预发布（不自动更新）') { throw "R-03 ${pv}: AutoUpdate wrong: $($pvStatus.AutoUpdate)" }
        if ($pvStatus.Patched -or $pvStatus.PartialApplied -or (Test-HasAppliedPatch -Status $pvStatus)) { throw "R-03 ${pv}: fresh official prerelease must not count as applied" }
    }

    # (2) preview 上真实应用 teleport+nodes → Patched=true（版本可识别）→ 已是最新；AutoUpdate 仍为官方预发布标签。
    $previewApplied = Join-Path $tmp 'MaaEndPreviewApplied'
    New-Item -ItemType Directory -Path (Join-Path $previewApplied 'tasks') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $previewApplied 'resource\pipeline') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $previewApplied 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-preview.1"}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $previewApplied 'tasks\ItemTransfer.json'), '{"task":[{"option":["AutoTeleport"]}]}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $previewApplied 'resource\pipeline\nodes.json'), '{"ItemTransfer":{"next":["ItemTransferInBackpack"]}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $previewApplied
    if ($s.AutoUpdate -ne '官方预发布（不自动更新）') { throw "R-03 preview applied: AutoUpdate changed: $($s.AutoUpdate)" }
    if (-not $s.Patched -or -not $s.PartialApplied) { throw "R-03 preview applied: teleport+nodes should make Patched=true (AutoUpdate=$($s.AutoUpdate))" }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：已是最新') { throw 'R-03 preview applied: summary should be 已是最新 (real patches)' }
    if (-not (Test-HasAppliedPatch -Status $s)) { throw 'R-03 preview applied: hasApplied should be true via real patches' }

    # (3) preview 上仅 launch-order → 真实补丁决定摘要为“已应用（部分功能）”，不是 AutoUpdate 误触发。
    $previewPartial = Join-Path $tmp 'MaaEndPreviewLaunchOnly'
    $previewPartialAssets = Join-Path $previewPartial 'assets'
    New-Item -ItemType Directory -Path (Join-Path $previewPartialAssets 'tasks') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $previewPartialAssets 'resource') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $previewPartialAssets 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-preview.1","import":["tasks/MaaEndPatcherLaunchTasks.json"]}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $previewPartialAssets 'tasks\MaaEndPatcherLaunchTasks.json'), '{}', $utf8NoBom)
    [IO.File]::WriteAllText((Join-Path $previewPartialAssets 'resource\MaaEndPatcherLaunchTask.ps1'), '# stub', $utf8NoBom)
    $s = Get-PatchStatus -Root $previewPartial
    if ($s.AutoUpdate -ne '官方预发布（不自动更新）') { throw 'R-03 preview launch-only: AutoUpdate wrong' }
    if ($s.LaunchTasks -ne '已启用') { throw "R-03 preview launch-only: LaunchTasks should be 已启用, got $($s.LaunchTasks)" }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'R-03 preview launch-only: should be PartialApplied (LaunchTasks) but not Patched' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：已应用（部分功能）') { throw 'R-03 preview launch-only: summary should be 已应用（部分功能）' }

    # (4) preview 带 -custom.N → 工具调试态：AutoUpdate=已禁用（非强制）→ PartialApplied；无真实补丁时 Patched=false。
    $previewCustomRoot = Join-Path $tmp 'MaaEndPreviewCustom'
    New-Item -ItemType Directory -Path $previewCustomRoot -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $previewCustomRoot 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-preview.1-custom.2"}', $utf8NoBom)
    $s = Get-PatchStatus -Root $previewCustomRoot
    if ($s.AutoUpdate -ne '已禁用（非强制）') { throw "R-03 preview-custom: AutoUpdate should be 已禁用（非强制）, got $($s.AutoUpdate)" }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'R-03 preview-custom: tool debug state should make PartialApplied true but not Patched' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：已应用（部分功能）') { throw 'R-03 preview-custom: summary should be 已应用（部分功能）' }
    if (-not (Test-HasAppliedPatch -Status $s)) { throw 'R-03 preview-custom: tool debug state should make hasApplied true' }

    # (5) DEBUG_VERSION（工具调试态）→ AutoUpdate=已禁用（非强制）→ PartialApplied；无真实补丁时 Patched=false。
    $debugVersionRoot = Join-Path $tmp 'MaaEndDebugVersion'
    New-Item -ItemType Directory -Path $debugVersionRoot -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $debugVersionRoot 'interface.json'), '{"name":"MaaEnd","version":"DEBUG_VERSION"}', $utf8NoBom)
    $s = Get-PatchStatus -Root $debugVersionRoot
    if ($s.AutoUpdate -ne '已禁用（非强制）') { throw "R-03 DEBUG_VERSION: AutoUpdate wrong: $($s.AutoUpdate)" }
    if ($s.Patched -or -not $s.PartialApplied) { throw 'R-03 DEBUG_VERSION: should be PartialApplied (tool state) but not Patched' }
    if ((Get-PatchSummaryDisplay -Status $s).Text -ne '补丁状态：已应用（部分功能）') { throw 'R-03 DEBUG_VERSION: summary should be 已应用（部分功能）' }
    if (-not (Test-HasAppliedPatch -Status $s)) { throw 'R-03 DEBUG_VERSION: hasApplied should be true' }

    # ===== v0.3.0：纯函数、事件 watcher、持久日志行为测试 =====
    # (1) Get-CacheFailureText：stderr 纯文本清理（去掉 powershell.exe 前缀与调用栈）。
    $dirty = [pscustomobject]@{
        ExitCode = 1
        Output = "powershell.exe : 错误: 合并冲突：webview_data/EBWebView`n所在位置 行:1 字符: 1`n+ & `$script ...`n    + CategoryInfo          : NotSpecified: (:) [], RemoteException`n    + FullyQualifiedErrorId : NativeCommandError"
    }
    $clean = Get-CacheFailureText -Result $dirty
    if ($clean -notmatch '错误: 合并冲突：webview_data/EBWebView') { throw "Get-CacheFailureText lost the real error: $clean" }
    foreach ($bad in @('powershell.exe', '所在位置', 'CategoryInfo', 'FullyQualifiedErrorId', 'NativeCommandError', '+ &')) {
        if ($clean.IndexOf($bad) -ge 0) { throw "Get-CacheFailureText did not strip stack noise [$bad]: $clean" }
    }
    if ($clean -match '[\r\n]') { throw 'Get-CacheFailureText must return single-line plain text' }
    $cleanEmpty = Get-CacheFailureText -Result ([pscustomobject]@{ ExitCode = 7; Output = '' })
    if ($cleanEmpty -notmatch '退出码 7') { throw "Get-CacheFailureText fallback wrong: $cleanEmpty" }

    # (2) 诚实缓存限制确认文案：手动/自动都包含“不能保证阻止流量消耗”、管理员与合并冲突说明。
    foreach ($confirmMode in @(@{ Auto = $false; Must = '限制缓存写入（实验性）' }, @{ Auto = $true; Must = '计费网络时限制缓存写入' })) {
        $confirm = if ($confirmMode.Auto) { Get-CacheLimitConfirmText -Auto } else { Get-CacheLimitConfirmText }
        foreach ($needle in @('不能保证阻止流量消耗', '合并冲突会中止', '需要管理员权限')) {
            if ($confirm.IndexOf($needle) -lt 0) { throw "Cache-limit confirmation missing [$needle]: $confirm" }
        }
        if ($confirm.IndexOf($confirmMode.Must) -lt 0) { throw "Cache-limit confirmation missing [$($confirmMode.Must)]" }
    }

    # (3) 事件 watcher：编译 GUI dat 内嵌 C#，用临时注册表键验证能收到变化通知（不触碰真实 Internet Settings）。
    if (-not ('MaaEndNetworkWatcher' -as [type])) { Add-Type -TypeDefinition $watcherSource }
    $watchSubKey = 'Software\MaaEndGuiSettingsTestWatcher-' + [guid]::NewGuid().ToString('N')
    $watchRegPath = 'HKCU:\' + $watchSubKey
    New-Item -Path $watchRegPath -Force | Out-Null
    try {
        New-ItemProperty -Path $watchRegPath -Name 'ProxyEnable' -Value 0 -PropertyType DWord -Force | Out-Null
        $watcher = New-Object MaaEndNetworkWatcher -ArgumentList @($null, [Action]{ }, $watchSubKey)
        $watcher.Start()
        Start-Sleep -Milliseconds 350
        $watcherNotified = $false
        for ($i = 0; $i -lt 15 -and -not $watcherNotified; $i++) {
            Set-ItemProperty -Path $watchRegPath -Name 'ProxyEnable' -Value ($i % 2)
            Start-Sleep -Milliseconds 120
            if ($watcher.ChangeCount -gt 0) { $watcherNotified = $true }
        }
        if (-not $watcherNotified) { throw 'MaaEndNetworkWatcher did not receive the temporary registry change notification' }
        $watcher.Dispose()
        $countAfterDispose = $watcher.ChangeCount
        Set-ItemProperty -Path $watchRegPath -Name 'ProxyEnable' -Value 1
        Start-Sleep -Milliseconds 300
        if ($watcher.ChangeCount -ne $countAfterDispose) { throw 'MaaEndNetworkWatcher still reported changes after Dispose' }
    } finally {
        Remove-Item -Path $watchRegPath -Recurse -Force -ErrorAction SilentlyContinue
    }

    # (4) 持久日志：提取真实 Write-Log（重命名为测试副本，保留原 stub 供 cache-block 告警断言）验证写入/日期/无 CDK/轮转。
    Add-Type -AssemblyName System.Windows.Forms
    $writeLogAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-Log' }, $true)
    if (-not $writeLogAst) { throw 'Missing Write-Log' }
    $writeLogBody = $writeLogAst.Extent.Text
    Invoke-Expression ($writeLogBody -replace '^function Write-Log', 'function Write-Log-PersistTest')
    $logTextControl = New-Object System.Windows.Forms.TextBox
    $logTextControl.Multiline = $true
    $txtLog = $logTextControl
    $logPath = Get-GuiLogPath
    $expectedLogPath = Join-Path (Join-Path $env:LOCALAPPDATA 'MaaEndPatcher') 'logs\gui.log'
    if (-not [string]::Equals([IO.Path]::GetFullPath($logPath), [IO.Path]::GetFullPath($expectedLogPath), [StringComparison]::OrdinalIgnoreCase)) { throw "Get-GuiLogPath returned unexpected path: $logPath" }
    $logDir = Split-Path -Parent $logPath
    if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
    Write-Log-PersistTest '持久日志测试消息'
    if (-not (Test-Path -LiteralPath $logPath)) { throw 'Write-Log did not create the persistent gui.log file' }
    $logRaw = [IO.File]::ReadAllText($logPath, [Text.Encoding]::UTF8)
    if ($logRaw -notmatch '^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] 持久日志测试消息\r?\n?$') { throw "Persistent log format unexpected: $logRaw" }
    if ($logTextControl.Text.IndexOf('持久日志测试消息') -lt 0) { throw 'UI log text box did not receive the Write-Log message' }
    if ($logRaw -match 'TEST-CDK-123') { throw 'Persistent log leaked the plaintext CDK' }
    # 轮转：>2MB 的 gui.log 启动时移到 gui.old.log，新日志重新开始写。
    [IO.File]::WriteAllText($logPath, ('x' * 2200000), (New-Object System.Text.UTF8Encoding($false)))
    $oldLogPath = Join-Path $logDir 'gui.old.log'
    if (Test-Path -LiteralPath $oldLogPath) { Remove-Item -LiteralPath $oldLogPath -Force }
    Initialize-GuiLogFile
    if (-not (Test-Path -LiteralPath $oldLogPath)) { throw 'Initialize-GuiLogFile did not rotate a >2MB log to gui.old.log' }
    if ((Get-Item -LiteralPath $oldLogPath).Length -lt 2000000) { throw 'Rotated gui.old.log lost content' }
    if ((Test-Path -LiteralPath $logPath) -and ((Get-Item -LiteralPath $logPath).Length -gt 0)) { throw 'gui.log should restart empty after rotation' }
    Write-Log-PersistTest '轮转后的新日志消息'
    $logRaw2 = [IO.File]::ReadAllText($logPath, [Text.Encoding]::UTF8)
    if ($logRaw2.IndexOf('轮转后的新日志消息') -lt 0) { throw 'Write-Log did not append to the fresh log after rotation' }
    if ($logRaw2.IndexOf('持久日志测试消息') -ge 0) { throw 'Old log content leaked into the fresh log after rotation' }

    # (5) Node.js 运行时状态：精简包 / 完整包（真实 node.exe、伪 node.exe）+ Update-NodeRuntimeUi 标签/按钮切换。
    $slimTool = Join-Path $tmp 'SlimTool'
    New-Item -ItemType Directory -Path $slimTool -Force | Out-Null
    $slimInfo = Get-NodeRuntimeInfo -ToolRoot $slimTool
    if ($slimInfo.Present) { throw 'Slim tool without runtime\node.exe should report Present=false' }
    if ($slimInfo.Label -ne 'Node.js 运行时：未安装（精简包）') { throw "Slim Node label wrong: $($slimInfo.Label)" }
    if ($slimInfo.ButtonText -ne '一键安装 Node.js 依赖（官方下载）') { throw "Slim Node button text wrong: $($slimInfo.ButtonText)" }
    foreach ($needle in @('nodejs.org', 'SHA-256', '30-40MB', '当前用户全局目录', 'runtime', 'PATH', '不需要管理员权限')) {
        if ($slimInfo.ConfirmText.IndexOf($needle) -lt 0) { throw "Slim Node confirmation missing [$needle]: $($slimInfo.ConfirmText)" }
    }
    $realNodeInfo = Get-NodeRuntimeInfo -ToolRoot $projectRoot
    if (-not $realNodeInfo.Present) { throw 'Full tool with runtime\node.exe should report Present=true' }
    if ($realNodeInfo.Version -notmatch '^v\d+\.\d+\.\d+') { throw "Full Node version unexpected: $($realNodeInfo.Version)" }
    if ($realNodeInfo.Label -ne "Node.js 运行时：完整包内置 $($realNodeInfo.Version)") { throw "Full Node label wrong: $($realNodeInfo.Label)" }
    if ($realNodeInfo.ButtonText -ne '全局安装 Node.js（使用内置版本）') { throw "Full Node button text wrong: $($realNodeInfo.ButtonText)" }
    foreach ($needle in @('当前用户全局目录', '%LOCALAPPDATA%\Programs\nodejs', 'PATH', '不需要管理员权限')) {
        if ($realNodeInfo.ConfirmText.IndexOf($needle) -lt 0) { throw "Full Node confirmation missing [$needle]: $($realNodeInfo.ConfirmText)" }
    }
    # 伪完整包（复制系统 exe 为 runtime\node.exe）验证标签切换；不运行/下载任何 Node 安装逻辑。
    $fakeTool = Join-Path $tmp 'FakeFullTool'
    New-Item -ItemType Directory -Path (Join-Path $fakeTool 'runtime') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\where.exe') -Destination (Join-Path $fakeTool 'runtime\node.exe') -Force
    $fakeInfo = Get-NodeRuntimeInfo -ToolRoot $fakeTool
    if (-not $fakeInfo.Present -or $fakeInfo.Label -notlike 'Node.js 运行时：完整包内置 v*') { throw "Fake full tool label wrong: $($fakeInfo.Label)" }
    if ($fakeInfo.ButtonText -ne '全局安装 Node.js（使用内置版本）') { throw 'Fake full tool button text wrong' }
    $script:lblNodeRuntime = [pscustomobject]@{ Text = '' }
    $script:btnNodeInstall = [pscustomobject]@{ Text = '' }
    $script:toolTipNode = $null
    $savedDefaultRoot = $script:DefaultRoot
    try {
        $script:DefaultRoot = $fakeTool
        Update-NodeRuntimeUi
        if ($script:lblNodeRuntime.Text -notlike 'Node.js 运行时：完整包内置 v*') { throw "Update-NodeRuntimeUi full label not set: $($script:lblNodeRuntime.Text)" }
        if ($script:btnNodeInstall.Text -ne '全局安装 Node.js（使用内置版本）') { throw 'Update-NodeRuntimeUi full button not set' }
        $script:DefaultRoot = $slimTool
        Update-NodeRuntimeUi
        if ($script:lblNodeRuntime.Text -ne 'Node.js 运行时：未安装（精简包）') { throw "Update-NodeRuntimeUi slim label not set: $($script:lblNodeRuntime.Text)" }
        if ($script:btnNodeInstall.Text -ne '一键安装 Node.js 依赖（官方下载）') { throw 'Update-NodeRuntimeUi slim button not set' }
    } finally {
        $script:DefaultRoot = $savedDefaultRoot
        $script:lblNodeRuntime = $null
        $script:btnNodeInstall = $null
        $script:toolTipNode = $null
    }
    # Get-PlainProcessOutput（Node 安装错误同样纯文本化）
    $installDirty = [pscustomobject]@{ ExitCode = 1; Output = "powershell.exe : 错误: Node.js 官方包 SHA-256 校验失败`n所在位置 行:1 字符: 1`n+ ...`n    + CategoryInfo          : NotSpecified: (:) [], RemoteException" }
    $installClean = Get-PlainProcessOutput -Result $installDirty
    if ($installClean -notmatch 'SHA-256 校验失败') { throw "Get-PlainProcessOutput lost the real error: $installClean" }
    foreach ($bad in @('powershell.exe', '所在位置', 'CategoryInfo')) { if ($installClean.IndexOf($bad) -ge 0) { throw "Get-PlainProcessOutput leaked stack noise [$bad]: $installClean" } }

    # (5b) v0.3.1：CDK 仅在实际 Mirror酱 + 通过前置检查后保存；损坏内置 node 显示异常态
    $saveIdx = $checkUpdateText.LastIndexOf('Save-CdkForRoot')
    $nodeNeedIdx = $checkUpdateText.IndexOf('$nodePath = Resolve-NodePath')
    $scriptNeedIdx = $checkUpdateText.IndexOf('找不到 maaend-check-update.js')
    if ($saveIdx -lt 0 -or $saveIdx -le $nodeNeedIdx -or $saveIdx -le $scriptNeedIdx) {
        throw "Invoke-CheckUpdate must save CDK only after Node/script checks (save=$saveIdx node=$nodeNeedIdx script=$scriptNeedIdx)"
    }
    if ($checkUpdateText.LastIndexOf("`$sourceArg -eq 'mirror'") -lt 0) { throw 'Invoke-CheckUpdate must gate CDK saving on Mirror source' }
    if ($checkUpdateText.IndexOf('未使用 Mirror酱（CDK）方式，未保存 CDK') -lt 0) { throw 'Invoke-CheckUpdate must log non-Mirror CDK not saved' }
    $brokenTool = Join-Path $tmp 'BrokenNodeTool'
    New-Item -ItemType Directory -Path (Join-Path $brokenTool 'runtime') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $brokenTool 'runtime\node.exe'), 'not a real node binary', $utf8NoBom)
    $brokenInfo = Get-NodeRuntimeInfo -ToolRoot $brokenTool
    if ($brokenInfo.Present) { throw 'Corrupt bundled node.exe must not be reported Present' }
    if ($brokenInfo.Label -notlike '*内置文件异常*') { throw "Corrupt bundled node label wrong: $($brokenInfo.Label)" }
    if ($brokenInfo.ButtonText -notlike '*一键修复*') { throw "Corrupt bundled node button wrong: $($brokenInfo.ButtonText)" }
    if ($brokenInfo.ConfirmText.IndexOf('官方') -lt 0 -or $brokenInfo.ConfirmText.IndexOf('SHA-256') -lt 0) { throw 'Corrupt bundled node confirmation must explain official download/verification' }

    # (6) v0.3.1 回归：以真实 launcher 方式（& ([ScriptBlock]::Create(...)) 子作用域）无窗口构造窗体，
    # 验证精简包/完整包下 Update-NodeRuntimeUi 均能更新 Node 标签/按钮/tooltip（v0.3.0 真实入口 bug）。
    $guiHeadEnd = $guiText.IndexOf("`n# 事件`n")
    if ($guiHeadEnd -lt 0) { throw 'GUI event-section marker not found for launcher-scope regression' }
    $guiHead = $guiText.Substring(0, $guiHeadEnd)
    $launcherInputPath = Join-Path $tmp 'gui-launcher-code.ps1'
    $launcherWrapperPath = Join-Path $tmp 'gui-launcher-wrapper.ps1'
    $launcherSwitchRoot = Join-Path $tmp 'LauncherSlimTool'
    New-Item -ItemType Directory -Path (Join-Path $launcherSwitchRoot 'runtime') -Force | Out-Null
    $launcherTail = @(
        '',
        'Update-NodeRuntimeUi',
        'Write-Output ("LAUNCHER_NODE_LABEL=" + $script:lblNodeRuntime.Text)',
        'Write-Output ("LAUNCHER_NODE_BUTTON=" + $script:btnNodeInstall.Text)',
        'Write-Output ("LAUNCHER_NODE_TOOLTIP=" + $script:toolTipNode.GetToolTip($script:btnNodeInstall))',
        '$form.Dispose()',
        'if ($script:GuiLockStream) { $script:GuiLockStream.Dispose(); $script:GuiLockStream = $null }'
    ) -join "`n"
    [IO.File]::WriteAllText($launcherInputPath, ($guiHead + "`n" + $launcherTail), $utf8NoBom)
    $launcherWrapper = @'
param([string]$CodePath)
$ErrorActionPreference = 'Stop'
$code = [IO.File]::ReadAllText($CodePath, [Text.Encoding]::UTF8)
& ([ScriptBlock]::Create($code))
'@
    [IO.File]::WriteAllText($launcherWrapperPath, $launcherWrapper, $utf8NoBom)
    $launcherPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $fullLauncherLabel = "Node.js 运行时：完整包内置 $($realNodeInfo.Version)"
    $savedToolHome = $env:MAAEND_PATCHER_TOOL_HOME
    $savedGuiEnv = $env:MAAEND_PATCHER_GUI
    $savedEap = $ErrorActionPreference
    try {
        $launcherCases = @(
            @{ Name = 'slim'; Root = $launcherSwitchRoot; Label = 'Node.js 运行时：未安装（精简包）'; Button = '一键安装 Node.js 依赖（官方下载）'; TooltipNeedle = 'nodejs.org' },
            @{ Name = 'full'; Root = $projectRoot; Label = $fullLauncherLabel; Button = '全局安装 Node.js（使用内置版本）'; TooltipNeedle = '完整包内置' }
        )
        foreach ($launcherCase in $launcherCases) {
            $env:MAAEND_PATCHER_TOOL_HOME = $launcherCase.Root
            $env:MAAEND_PATCHER_GUI = Join-Path $launcherCase.Root 'runtime\MaaEndPatcherGUI.dat'
            $ErrorActionPreference = 'Continue'
            $launcherOut = (& $launcherPs -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File $launcherWrapperPath $launcherInputPath 2>&1 | Out-String)
            $launcherExit = $LASTEXITCODE
            $ErrorActionPreference = $savedEap
            if ($launcherExit -ne 0) { throw "Launcher-scope probe ($($launcherCase.Name)) failed (exit=$launcherExit): $launcherOut" }
            if ($launcherOut.IndexOf("LAUNCHER_NODE_LABEL=$($launcherCase.Label)") -lt 0) { throw "Launcher-scope Node label not updated ($($launcherCase.Name)): expected [$($launcherCase.Label)], output: $launcherOut" }
            if ($launcherOut.IndexOf("LAUNCHER_NODE_BUTTON=$($launcherCase.Button)") -lt 0) { throw "Launcher-scope Node button not updated ($($launcherCase.Name)): expected [$($launcherCase.Button)], output: $launcherOut" }
            if ($launcherOut.IndexOf('LAUNCHER_NODE_TOOLTIP=') -lt 0 -or $launcherOut.IndexOf($launcherCase.TooltipNeedle) -lt 0) { throw "Launcher-scope Node tooltip not updated ($($launcherCase.Name)): $launcherOut" }
            if ($launcherOut.IndexOf('检测中...') -ge 0 -or $launcherOut.IndexOf('检查 Node.js 运行时...') -ge 0) { throw "Launcher-scope Node row still shows placeholder text ($($launcherCase.Name)): $launcherOut" }
        }
    } finally {
        $ErrorActionPreference = $savedEap
        if ($null -eq $savedToolHome) { Remove-Item Env:MAAEND_PATCHER_TOOL_HOME -ErrorAction SilentlyContinue } else { $env:MAAEND_PATCHER_TOOL_HOME = $savedToolHome }
        if ($null -eq $savedGuiEnv) { Remove-Item Env:MAAEND_PATCHER_GUI -ErrorAction SilentlyContinue } else { $env:MAAEND_PATCHER_GUI = $savedGuiEnv }
    }

    Write-Output '[OK] GUI settings: lastRoot round-trip and official-compatible CDK storage'
    Write-Output '[OK] GUI settings: per-root cache-block persistence (auto/manual, restart, multi-root, save failures)'
    Write-Output '[OK] GUI settings: assets/config status, actual cfg basename hotkey backup, CDK tooltip/dead-code checks'
    Write-Output '[OK] GUI settings: three-level patch summary (Patched / PartialApplied / not applied) and Start-MaaEndApp stop-before-sync'
    Write-Output '[OK] GUI settings: N-01 mixed config priority, N-02 ConnectDelayApplied/one-click, N-05 dead branch, unreadable-path process guard'
    Write-Output '[OK] GUI settings: R-02 missing-hotkeys backup boundary, R-03 official preview auto-update label'
    Write-Output '[OK] GUI settings: v0.3.0 CDK explicit authorization, keep-version, stable/beta channels, honest cache limit, event-driven network, persistent logs'
    Write-Output '[OK] GUI settings: v0.3.0 Node.js runtime status + dynamic install button (bundled/slim), plain-text install errors'
    Write-Output '[OK] GUI settings: v0.3.1 real-launcher ScriptBlock scope — Node label/button/tooltip updated (slim/full) + $script: audit'
    Write-Output '[OK] GUI settings: v0.3.1 CDK save gating (Mirror + post-checks) and corrupt bundled node detection'
} finally {
    if ($null -eq $originalLocalAppData) { Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue } else { $env:LOCALAPPDATA = $originalLocalAppData }
    if ($null -eq $originalAppData) { Remove-Item Env:APPDATA -ErrorAction SilentlyContinue } else { $env:APPDATA = $originalAppData }
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

# 缓存阻止脚本的隔离测试（真实 icacls / junction，仅使用 %TEMP% 下的临时 MaaEnd 目录）。
$cacheTest = Join-Path $PSScriptRoot 'cache-block.test.ps1'
if (-not (Test-Path -LiteralPath $cacheTest)) { throw "Missing cache block test script: $cacheTest" }
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $psExe)) { $psExe = 'powershell.exe' }
& $psExe -NoProfile -ExecutionPolicy Bypass -File $cacheTest
if ($LASTEXITCODE -ne 0) { throw "cache-block.test.ps1 failed (exit code $LASTEXITCODE)" }
Write-Output '[OK] GUI settings: cache-block isolated tests invoked'
