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
if ($cdkTip -match '不保存') { throw "CDK tooltip still claims the CDK is not saved: $cdkTip" }
if ($cdkTip -notmatch 'settings\.json' -or $cdkTip -notmatch 'XOR\+Base64' -or $cdkTip -notmatch '不写入日志') { throw "CDK tooltip does not match the actual obfuscated-save behavior: $cdkTip" }
if ($cdkTip -notmatch '清空' -or $cdkTip -notmatch '不是强加密') { throw "CDK tooltip is missing the clear/security caveat: $cdkTip" }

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

$names = @(
    'Normalize-RootPath', 'Get-PatcherSettingsPath', 'Read-PatcherSettings', 'Write-PatcherSettings',
    'Get-SavedRootInfo', 'Save-RootPath', 'Test-DirectoryPath', 'Test-FilePath', 'Find-InterfacePath',
    'Get-JsonFile', 'Get-ProjectNameForRoot', 'ConvertTo-ObfuscatedSecret', 'ConvertFrom-ObfuscatedSecret',
    'Get-MxuConfigFileForRoot', 'Get-CdkForRoot', 'Save-CdkForRoot', 'Clear-StoredCdkForRoot',
    'Write-CacheBlockLog', 'Get-CacheBlockKey', 'ConvertTo-CacheBlockMap', 'Get-CacheBlockState',
    'Set-CacheBlockState', 'Clear-CacheBlockState', 'Sync-BlockStateForRoot', 'Get-AutoBlockDecision',
    'ConvertTo-NormalizedImportPath', 'Test-ImportContains', 'Get-PatchStatus', 'Get-PatchSummaryDisplay'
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
    [IO.File]::WriteAllText((Join-Path $assetsRoot 'cache\maaend-patcher-backup\1001-mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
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
    [IO.File]::WriteAllText((Join-Path $legacyRoot 'cache\maaend-patcher-backup\2001-mxu.json'), '{"settings":{"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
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
    [IO.File]::WriteAllText((Join-Path $summaryDelay 'cache\maaend-patcher-backup\3000-mxu-MaaEnd.json'), '{"settings":{"hotkeys":{"globalEnabled":true}}}', $utf8NoBom)
    $s = Get-PatchStatus -Root $summaryDelay
    if ($s.LocalHotkey -ne '仅前台（已应用）') { throw "hotkey-only fixture: LocalHotkey should be 已应用, got $($s.LocalHotkey)" }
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

    Write-Output '[OK] GUI settings: lastRoot round-trip and official-compatible CDK storage'
    Write-Output '[OK] GUI settings: per-root cache-block persistence (auto/manual, restart, multi-root, save failures)'
    Write-Output '[OK] GUI settings: assets/config status, actual cfg basename hotkey backup, CDK tooltip/dead-code checks'
    Write-Output '[OK] GUI settings: three-level patch summary (Patched / PartialApplied / not applied) and Start-MaaEndApp stop-before-sync'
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
