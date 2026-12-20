# Node.js 依赖安装脚本测试（全部在临时目录 + -NoPathUpdate，不修改用户 PATH、不触碰真实 MaaEnd）
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$scriptPath = Join-Path $projectRoot 'runtime\MaaEndInstallNode.ps1'
$psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path -LiteralPath $scriptPath)) { throw "找不到安装脚本：$scriptPath" }
$scriptText = [IO.File]::ReadAllText($scriptPath)
foreach ($needle in @('https://nodejs.org/dist/', 'SHASUMS256.txt', 'd2547f11d5f9b9d227c73ae32ce7c47ea9acfdf1fe77421268909c5e0c37de1e', 'Get-AuthenticodeSignature', 'Add-UserPathEntry', 'node.exe')) {
    if ($scriptText.IndexOf($needle) -lt 0) { throw "安装脚本缺少关键安全/功能内容：$needle" }
}
$bundledNode = Join-Path $projectRoot 'runtime\node.exe'
if (-not (Test-Path -LiteralPath $bundledNode)) { throw "缺少完整包内置 node.exe：$bundledNode" }
$bundledVersion = ([string](& $bundledNode --version 2>$null)).Trim()

function Invoke-Installer {
    param([string[]]$Arguments)
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $psExe -NoProfile -ExecutionPolicy Bypass -File $scriptPath @Arguments 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { $_.ToString() }
        } | Out-String
    } finally {
        $ErrorActionPreference = $previousEap
    }
    return [PSCustomObject]@{ ExitCode = $LASTEXITCODE; Output = ([string]$output).Trim() }
}

$userPathBefore = [Environment]::GetEnvironmentVariable('Path', 'User')
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('maaend-node-install-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
try {
    # 1) 完整包：Auto -> Bundled；把内置 node.exe 安装到临时“全局”目录，不写用户 PATH
    $global1 = Join-Path $tmp 'global1'
    $r1 = Invoke-Installer @('-ToolRoot', $projectRoot, '-Mode', 'Auto', '-GlobalDir', $global1, '-NoPathUpdate')
    if ($r1.ExitCode -ne 0) { throw "Bundled 安装失败（exit $($r1.ExitCode)）：$($r1.Output)" }
    $installed = Join-Path $global1 'node.exe'
    if (-not (Test-Path -LiteralPath $installed)) { throw 'Bundled 安装未生成全局 node.exe' }
    $v1 = ([string](& $installed --version 2>$null)).Trim()
    if ($v1 -ne $bundledVersion) { throw "Bundled 安装版本不符：$v1 != $bundledVersion" }
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $installed).Hash -ne (Get-FileHash -Algorithm SHA256 -LiteralPath $bundledNode).Hash) { throw 'Bundled 安装的 node.exe 哈希与内置文件不一致' }
    if ($r1.Output -notmatch 'Node\.js 全局安装完成') { throw 'Bundled 安装输出缺少完成说明' }
    if ($r1.Output -match 'powershell\.exe|所在位置|CategoryInfo') { throw 'Bundled 安装输出混入 PowerShell 调用栈' }
    Write-Output "[OK] node-install: bundled Auto -> global install ($v1), isolated GlobalDir/NoPathUpdate"

    # 2) 非法版本：必须在修改前明确拒绝，且输出干净
    $global2 = Join-Path $tmp 'global2'
    $r2 = Invoke-Installer @('-ToolRoot', $projectRoot, '-Mode', 'Bundled', '-GlobalDir', $global2, '-NoPathUpdate', '-NodeVersion', 'v1.0.0')
    if ($r2.ExitCode -eq 0) { throw '非法 Node 版本不应成功' }
    if ($r2.Output -notmatch '固定校验') { throw "非法版本错误信息不清晰：$($r2.Output)" }
    if ($r2.Output -match 'powershell\.exe|所在位置|CategoryInfo') { throw '非法版本错误混入 PowerShell 调用栈' }
    if (Test-Path -LiteralPath (Join-Path $global2 'node.exe')) { throw '非法版本失败后不应生成 node.exe' }
    Write-Output '[OK] node-install: invalid pinned version rejected cleanly'

    # 2b) 伪造/被替换的内置 node.exe：显式 Bundled 必须由固定 SHA-256/签名/版本校验拒绝（不信任任意 -ToolRoot）
    $fakeRoot = Join-Path $tmp 'fake-bundled'
    $fakeTool = Join-Path $fakeRoot 'MaaEnd'
    $fakeGlobal = Join-Path $fakeRoot 'global'
    New-Item -ItemType Directory -Path (Join-Path $fakeTool 'runtime') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\where.exe') -Destination (Join-Path $fakeTool 'runtime\node.exe') -Force
    $rFake = Invoke-Installer @('-ToolRoot', $fakeTool, '-Mode', 'Bundled', '-GlobalDir', $fakeGlobal, '-NoPathUpdate')
    if ($rFake.ExitCode -eq 0) { throw '伪造 bundled node.exe 不应通过校验/安装' }
    if ($rFake.Output -notmatch '校验失败') { throw "伪造 bundled node 错误信息不符：$($rFake.Output)" }
    if ($rFake.Output -match 'powershell\.exe|所在位置|CategoryInfo') { throw '伪造 bundled 错误输出混入 PowerShell 调用栈' }
    if (Test-Path -LiteralPath (Join-Path $fakeGlobal 'node.exe')) { throw '伪造 bundled 失败后不应生成全局 node.exe' }
    Write-Output '[OK] node-install: tampered bundled node.exe rejected by official SHA-256/signature/version checks'

    # 3) 用户 PATH 写入：使用测试注册表子键（不触碰真实 HKCU\Environment），验证 REG_EXPAND_SZ 与 %变量% 保留、带空格/中文目录、幂等
    $testRegSubKey = 'Software\MaaEndPatcherNodeInstallTest-' + [guid]::NewGuid().ToString('N')
    $realUserPathBeforeReg = [Environment]::GetEnvironmentVariable('Path', 'User')
    $testRegKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($testRegSubKey)
    try {
        $testRegKey.SetValue('Path', '%TEMP%;C:\SentinelPath', [Microsoft.Win32.RegistryValueKind]::ExpandString)
    } finally { $testRegKey.Close() }
    try {
        $global3 = Join-Path $tmp 'global space 中文'
        $r3 = Invoke-Installer @('-ToolRoot', $projectRoot, '-Mode', 'Bundled', '-GlobalDir', $global3, '-UserPathRegistryKey', $testRegSubKey)
        if ($r3.ExitCode -ne 0) { throw "PATH 注册表测试安装失败（exit $($r3.ExitCode)）：$($r3.Output)" }
        $readKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($testRegSubKey)
        try {
            $kind = $readKey.GetValueKind('Path')
            $value = [string]$readKey.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        } finally { $readKey.Close() }
        if ([string]$kind -ne 'ExpandString') { throw "用户 PATH 写入未保留 REG_EXPAND_SZ（实际 $kind）" }
        if ($value.IndexOf('%TEMP%') -lt 0 -or $value.IndexOf('C:\SentinelPath') -lt 0) { throw "用户 PATH 写入破坏了原有 %变量% 或既有条目：$value" }
        if ($value.IndexOf($global3, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { throw '用户 PATH 未追加新的全局目录' }
        $r3b = Invoke-Installer @('-ToolRoot', $projectRoot, '-Mode', 'Bundled', '-GlobalDir', $global3, '-UserPathRegistryKey', $testRegSubKey)
        if ($r3b.ExitCode -ne 0) { throw '重复全局安装失败' }
        $readKey2 = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($testRegSubKey)
        try { $value2 = [string]$readKey2.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } finally { $readKey2.Close() }
        $occurrences = ([regex]::Matches($value2, [regex]::Escape($global3), [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)).Count
        if ($occurrences -ne 1) { throw "重复安装不应重复追加 PATH 条目（出现 $occurrences 次）" }
        if ([Environment]::GetEnvironmentVariable('Path', 'User') -ne $realUserPathBeforeReg) { throw '测试意外修改了真实 HKCU 用户 PATH' }
        Write-Output '[OK] node-install: user PATH registry writes preserve REG_EXPAND_SZ/%variables%, spaces/unicode dir, idempotent'
    } finally {
        try { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($testRegSubKey) } catch { }
    }

    # 4) 可选：使用本地缓存的官方包测试 Download/Auto（精简包/损坏内置修复）与 SHA-256 失败
    $cachedZip = $env:MAAEND_NODE_OFFICIAL_ZIP
    $cachedSha = $env:MAAEND_NODE_SHASUMS
    $envSet = ($cachedZip -or $cachedSha)
    if ($envSet -and (-not $cachedZip -or -not $cachedSha -or -not (Test-Path -LiteralPath $cachedZip) -or -not (Test-Path -LiteralPath $cachedSha))) {
        throw '已设置 MAAEND_NODE_OFFICIAL_ZIP/MAAEND_NODE_SHASUMS，但文件缺失或只设置了一个；拒绝静默 SKIP'
    }
    if ($cachedZip -and $cachedSha) {
        $badDir = Join-Path $tmp 'bad'
        $badGlobal = Join-Path $badDir 'global'
        $badTool = Join-Path $badDir 'tool'
        New-Item -ItemType Directory -Path (Join-Path $badTool 'runtime') -Force | Out-Null
        $badZip = Join-Path $badDir 'not-official.zip'
        [IO.File]::WriteAllBytes($badZip, [byte[]](1..64))
        $rBad = Invoke-Installer @('-ToolRoot', $badTool, '-Mode', 'Auto', '-GlobalDir', $badGlobal, '-NoPathUpdate', '-ZipPath', $badZip, '-ShaSumsPath', $cachedSha)
        if ($rBad.ExitCode -eq 0) { throw '伪造 zip 不应通过 SHA-256 校验' }
        if ($rBad.Output -notmatch 'SHA-256 校验失败') { throw "伪造 zip 错误信息不符：$($rBad.Output)" }
        if ($rBad.Output -match 'powershell\.exe|所在位置|CategoryInfo') { throw 'SHA-256 失败输出混入 PowerShell 调用栈' }
        if (Test-Path -LiteralPath (Join-Path $badTool 'runtime\node.exe')) { throw 'SHA-256 失败后不应安装 node.exe' }
        Write-Output '[OK] node-install: corrupted official zip rejected before install'

        $liteRoot = Join-Path $tmp 'lite'
        $liteTool = Join-Path $liteRoot 'MaaEnd'
        $liteGlobal = Join-Path $liteRoot 'global'
        New-Item -ItemType Directory -Path (Join-Path $liteTool 'runtime') -Force | Out-Null
        $rLite = Invoke-Installer @('-ToolRoot', $liteTool, '-Mode', 'Auto', '-GlobalDir', $liteGlobal, '-NoPathUpdate', '-ZipPath', $cachedZip, '-ShaSumsPath', $cachedSha)
        if ($rLite.ExitCode -ne 0) { throw "精简包 Auto->Download 安装失败（exit $($rLite.ExitCode)）：$($rLite.Output)" }
        $liteRuntime = Join-Path $liteTool 'runtime\node.exe'
        $liteGlobalNode = Join-Path $liteGlobal 'node.exe'
        if (-not (Test-Path -LiteralPath $liteRuntime) -or -not (Test-Path -LiteralPath $liteGlobalNode)) { throw '精简包安装后 runtime/global 缺少 node.exe' }
        $vLite = ([string](& $liteRuntime --version 2>$null)).Trim()
        if ($vLite -ne $bundledVersion) { throw "精简包安装版本不符：$vLite != $bundledVersion" }
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $liteRuntime).Hash -ne (Get-FileHash -Algorithm SHA256 -LiteralPath $bundledNode).Hash) { throw '精简包安装的 node.exe 与完整包内置版本不一致' }
        if ($rLite.Output -notmatch '官方渠道下载并校验') { throw '精简包安装输出缺少官方校验说明' }
        if ($rLite.Output -match 'powershell\.exe|所在位置|CategoryInfo') { throw '精简包安装输出混入 PowerShell 调用栈' }
        Write-Output "[OK] node-install: lite package Auto -> official download-mode install ($vLite, local official zip verified)"

        # 损坏的内置 node.exe：Auto 应改走官方下载修复（不再报“完整包内置 v版本未知”）
        $brokenRoot = Join-Path $tmp 'broken'
        $brokenTool = Join-Path $brokenRoot 'MaaEnd'
        $brokenGlobal = Join-Path $brokenRoot 'global'
        New-Item -ItemType Directory -Path (Join-Path $brokenTool 'runtime') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $brokenTool 'runtime\node.exe'), 'this is not a node binary')
        $rBroken = Invoke-Installer @('-ToolRoot', $brokenTool, '-Mode', 'Auto', '-GlobalDir', $brokenGlobal, '-NoPathUpdate', '-ZipPath', $cachedZip, '-ShaSumsPath', $cachedSha)
        if ($rBroken.ExitCode -ne 0) { throw "损坏内置 node 的 Auto 修复失败（exit $($rBroken.ExitCode)）：$($rBroken.Output)" }
        $brokenRuntime = Join-Path $brokenTool 'runtime\node.exe'
        if (-not (Test-Path -LiteralPath $brokenRuntime)) { throw '损坏内置修复后 runtime\node.exe 不存在' }
        $vBroken = ([string](& $brokenRuntime --version 2>$null)).Trim()
        if ($vBroken -ne $bundledVersion) { throw "损坏内置修复后版本不符：$vBroken != $bundledVersion" }
        if ($rBroken.Output -notmatch '官方渠道下载并校验') { throw '损坏内置修复未走官方下载路径' }
        Write-Output "[OK] node-install: broken bundled node -> Auto official repair ($vBroken)"
    } else {
        Write-Output '[SKIP] node-install: download-mode tests (set MAAEND_NODE_OFFICIAL_ZIP and MAAEND_NODE_SHASUMS to cached official files to run)'
    }

    $userPathAfter = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ($userPathAfter -ne $userPathBefore) { throw '测试模式意外修改了当前用户 PATH' }
    Write-Output '[OK] node-install tests passed'
} finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
