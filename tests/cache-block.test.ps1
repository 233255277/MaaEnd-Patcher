# MaaEndCacheBlock.ps1 隔离测试
# 仅在系统 TEMP 下创建临时 MaaEnd 目录与 junction；不接触任何真实 MaaEnd 安装或真实 cache。
# 需要管理员权限才能覆盖真实 icacls / junction 的 Block→校验→Unblock 行为；
# 非管理员环境下会明确输出 [SKIP]（只做参数校验）。
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$scriptPath = Join-Path $projectRoot 'runtime\MaaEndCacheBlock.ps1'
if (-not (Test-Path -LiteralPath $scriptPath)) { throw "未找到缓存阻止脚本：$scriptPath" }

$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $psExe)) { $psExe = 'powershell.exe' }
$user = whoami
$currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$isAdmin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$cacheSubDirs = @('config_backup', 'maaend-patcher-backup', 'webview_data', 'record')

$script:Assertions = 0
$script:SkippedGroups = 0
$script:FixtureRoots = New-Object System.Collections.ArrayList
$script:ManualJunctions = New-Object System.Collections.ArrayList
$testBase = Join-Path $env:TEMP ('maaend-cache-block-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testBase -Force | Out-Null

# ---------- 测试工具 ----------

function Write-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host "--- $Title ---"
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "断言失败：$Message" }
    $script:Assertions++
    Write-Host "  [PASS] $Message"
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -ne $Actual) { throw "断言失败：$Message（期望：$Expected；实际：$Actual）" }
    $script:Assertions++
    Write-Host "  [PASS] $Message"
}

function Assert-Contains {
    param([string]$Text, [string]$Needle, [string]$Message)
    if ([string]::IsNullOrEmpty($Text) -or -not $Text.Contains($Needle)) {
        throw "断言失败：$Message（输出中未找到「$Needle」；实际输出：$Text）"
    }
    $script:Assertions++
    Write-Host "  [PASS] $Message"
}

function Get-NormalizedSddl {
    param([string]$Sddl)
    $value = ([string]$Sddl).Trim()
    $match = [regex]::Match($value, 'D:([A-Z]*)(?=\()')
    if (-not $match.Success) { return $value }
    $flags = $match.Groups[1].Value -replace 'AI|AR|SE', ''
    return $value.Substring(0, $match.Index) + 'D:' + $flags + $value.Substring($match.Index + $match.Length)
}

function Get-Sddl {
    param([string]$Path)
    return (Get-Acl -LiteralPath $Path).Sddl
}

function Test-SameFullPath {
    param([string]$PathA, [string]$PathB)
    if (-not $PathA -or -not $PathB) { return $false }
    try {
        $a = ([IO.Path]::GetFullPath($PathA)).TrimEnd('\')
        $b = ([IO.Path]::GetFullPath($PathB)).TrimEnd('\')
        return [string]::Equals($a, $b, [StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

function Test-ReparsePath {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

function Get-DirLinkTarget {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $targets = @($item.Target | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($targets.Count -ne 1) { return $null }
    $raw = [string]$targets[0]
    $raw = $raw -replace '^\\\\\?\\', ''
    $raw = $raw -replace '^\\\?\?\\', ''
    $raw = $raw -replace '^Global\\(?=[A-Za-z]:\\)', ''
    return $raw
}

function Test-UserCanWrite {
    param([string]$Dir)
    $probe = Join-Path $Dir ('.cache-test-probe-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($probe, 'probe')
        [IO.File]::Delete($probe)
        return $true
    } catch {
        try { if ([IO.File]::Exists($probe)) { [IO.File]::Delete($probe) } } catch { }
        return $false
    }
}

function Test-HasUserWriteDeny {
    param([string]$Dir)
    $acl = Get-Acl -LiteralPath $Dir
    $writeBits = ([int][Security.AccessControl.FileSystemRights]::WriteData) -bor ([int][Security.AccessControl.FileSystemRights]::AppendData)
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Deny) { continue }
        $sid = ''
        try { $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { continue }
        if ($sid -ne $currentSid) { continue }
        if (([int]$rule.FileSystemRights -band $writeBits) -ne 0) { return $true }
    }
    return $false
}

function Invoke-CacheScript {
    param([string]$Action, [string]$Root, [switch]$OmitRoot)
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($OmitRoot) {
            $output = & $psExe -NoProfile -ExecutionPolicy Bypass -File $scriptPath -Action $Action 2>&1 | Out-String
        } else {
            $output = & $psExe -NoProfile -ExecutionPolicy Bypass -File $scriptPath -Action $Action -MaaEndDir $Root 2>&1 | Out-String
        }
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    return @{ ExitCode = $code; Output = ([string]$output).Trim() }
}

function New-SafeJunction {
    param([string]$LinkPath, [string]$TargetPath)
    New-Item -ItemType Junction -Path $LinkPath -Target $TargetPath -ErrorAction Stop | Out-Null
    [void]$script:ManualJunctions.Add($LinkPath)
}

function New-CacheFixture {
    param([string]$Name)
    $root = Join-Path $testBase $Name
    foreach ($name in $cacheSubDirs) {
        $dir = Join-Path $root "cache\$name"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir "keep-$name.txt"), "data-$name")
    }
    [void]$script:FixtureRoots.Add($root)
    return $root
}

function New-ExternalDir {
    param([string]$Name, [string]$FileName, [string]$Content)
    $dir = Join-Path $testBase $Name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    if ($FileName) { [IO.File]::WriteAllText((Join-Path $dir $FileName), $Content) }
    return $dir
}

function Get-StatePath {
    param([string]$Root)
    return (Join-Path $Root 'temp\maaend-cache-block.acl.json')
}

function Read-StateFile {
    param([string]$Root)
    $path = Get-StatePath $Root
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Remove-AllFixtures {
    foreach ($junctionPath in $script:ManualJunctions) {
        try { if (Test-ReparsePath $junctionPath) { [IO.Directory]::Delete($junctionPath, $false) } } catch { }
    }
    foreach ($root in $script:FixtureRoots) {
        try {
            $cache = Join-Path $root 'cache'
            if (Test-Path -LiteralPath $cache) {
                $cacheItem = Get-Item -LiteralPath $cache -Force -ErrorAction SilentlyContinue
                if ($cacheItem -and [bool]($cacheItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    [IO.Directory]::Delete($cache, $false)
                } else {
                    try { & icacls.exe $cache /remove:d $user 2>$null | Out-Null } catch { }
                    try { & icacls.exe $cache /grant "$user`:(OI)(CI)F" 2>$null | Out-Null } catch { }
                }
            }
            $temp = Join-Path $root 'temp'
            if (Test-Path -LiteralPath $temp) {
                $tempItem = Get-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
                if ($tempItem -and [bool]($tempItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    [IO.Directory]::Delete($temp, $false)
                }
            }
            # 清理可能残留的 junction（只删链接本身，不进入目标）。
            foreach ($name in $cacheSubDirs) {
                foreach ($candidate in @((Join-Path $root "cache\$name"), (Join-Path $root "temp\$name"))) {
                    try { if (Test-ReparsePath $candidate) { [IO.Directory]::Delete($candidate, $false) } } catch { }
                }
            }
        } catch { }
    }
    if (Test-Path -LiteralPath $testBase) {
        Remove-Item -LiteralPath $testBase -Recurse -Force -ErrorAction SilentlyContinue
    }
}

try {
    # ---------- 参数校验（无需管理员） ----------
    Write-Section '参数校验'
    $r = Invoke-CacheScript -Action 'Invalid' -Root (Join-Path $testBase 'param-test')
    Assert-True ($r.ExitCode -ne 0) '非法 -Action 被参数校验拒绝（非 0 退出码）'

    $r = Invoke-CacheScript -Action 'Block' -Root '' -OmitRoot
    Assert-True ($r.ExitCode -ne 0) '缺少 -MaaEndDir 被参数校验拒绝（非 0 退出码）'

    if (-not $isAdmin) {
        Write-Host '[SKIP] 当前进程不是管理员：跳过需要 icacls / junction 的缓存阻止测试。'
        Write-Host '       如需完整覆盖，请以管理员身份运行 tests\cache-block.test.ps1。'
        $script:SkippedGroups++
    } else {
        # ---------- 预检：cache 目录缺失 ----------
        Write-Section '预检：cache 目录缺失时不修改任何内容'
        $root = Join-Path $testBase 'no-cache'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        [void]$script:FixtureRoots.Add($root)
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -ne 0) 'cache 目录缺失时 Block 失败'
        Assert-Contains $r.Output '未找到 cache 目录' '错误信息明确指出未找到 cache 目录'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'temp'))) 'cache 目录缺失时不会创建 temp 目录'

        # ---------- 预检：cacheDir 本身是 junction ----------
        Write-Section 'reparse 防护：cache 目录本身是 junction 时拒绝 Block 与 Unblock'
        $realCache = Join-Path $testBase 'real-cache-target'
        foreach ($name in $cacheSubDirs) {
            $dir = Join-Path $realCache $name
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $dir "keep-$name.txt"), "data-$name")
        }
        $root = Join-Path $testBase 'cache-is-junction'
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        [void]$script:FixtureRoots.Add($root)
        New-SafeJunction -LinkPath (Join-Path $root 'cache') -TargetPath $realCache
        $sddlBefore = Get-Sddl $realCache
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -ne 0) 'cache 目录为 junction 时 Block 被拒绝'
        Assert-Contains $r.Output 'cache 目录本身是重解析点' '拒绝原因明确指出 cache 目录本身是重解析点'
        Assert-True (Test-ReparsePath (Join-Path $root 'cache')) '拒绝后 cache junction 仍然保留'
        Assert-True (Test-SameFullPath (Get-DirLinkTarget (Join-Path $root 'cache')) $realCache) '拒绝后 cache junction 目标未被改动'
        Assert-Equal $sddlBefore (Get-Sddl $realCache) '拒绝后 junction 目标目录 ACL 未变'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'temp'))) '拒绝后不会创建 temp 目录或 ACL 快照'
        Assert-True (Test-Path -LiteralPath (Join-Path $realCache 'record\keep-record.txt')) '拒绝后目标目录数据保持完整'
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -ne 0) 'cache 目录为 junction 时 Unblock 也被拒绝'
        Assert-Contains $r.Output 'cache 目录本身是重解析点' 'Unblock 拒绝原因同样明确'
        Assert-True (Test-ReparsePath (Join-Path $root 'cache')) 'Unblock 被拒绝后 cache junction 仍然保留'
        Assert-Equal $sddlBefore (Get-Sddl $realCache) 'Unblock 被拒绝后目标目录 ACL 未变'

        # ---------- 预检：temp 重定向根是 junction ----------
        Write-Section 'reparse 防护：temp 重定向根是 junction 时拒绝 Block 与 Unblock'
        $root = New-CacheFixture 'temp-is-junction'
        $extTemp = New-ExternalDir -Name 'external-temp-dir' -FileName 'outside.txt' -Content 'outside'
        $sddlBefore = Get-Sddl (Join-Path $root 'cache')
        New-SafeJunction -LinkPath (Join-Path $root 'temp') -TargetPath $extTemp
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -ne 0) 'temp 根为 junction 时 Block 被拒绝'
        Assert-Contains $r.Output '重定向根目录（temp）是重解析点' '拒绝原因明确指出 temp 重定向根是重解析点'
        Assert-Equal $sddlBefore (Get-Sddl (Join-Path $root 'cache')) '拒绝后 cache ACL 未变（未添加拒绝）'
        Assert-True (-not (Test-ReparsePath (Join-Path $root 'cache\config_backup'))) '拒绝后 cache 子目录未变成 junction'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'cache\config_backup\keep-config_backup.txt')) '拒绝后 cache 子目录数据未被移动'
        Assert-True (Test-Path -LiteralPath (Join-Path $extTemp 'outside.txt')) '拒绝后 temp junction 的目标内容未被改动'
        Assert-Equal 1 (@(Get-ChildItem -LiteralPath $extTemp -Force).Count) '拒绝后不会向 temp 目标写入 ACL 快照（仅原有 1 个文件）'
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -ne 0) 'temp 根为 junction 时 Unblock 也被拒绝'
        Assert-Contains $r.Output '重定向根目录（temp）是重解析点' 'Unblock 拒绝原因明确'
        Assert-Equal $sddlBefore (Get-Sddl (Join-Path $root 'cache')) 'Unblock 被拒绝后 cache ACL 未变'

        # ---------- 预检：目标目录是 junction / 文件 ----------
        Write-Section 'reparse 防护：重定向目标目录是 junction 或文件时先中止'
        $root = New-CacheFixture 'target-is-junction'
        $extTarget = New-ExternalDir -Name 'external-target-dir' -FileName 'outside.txt' -Content 'outside'
        New-Item -ItemType Directory -Path (Join-Path $root 'temp') -Force | Out-Null
        New-SafeJunction -LinkPath (Join-Path $root 'temp\config_backup') -TargetPath $extTarget
        $sddlBefore = Get-Sddl (Join-Path $root 'cache')
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -ne 0) '重定向目标目录是 junction 时 Block 被拒绝'
        Assert-Contains $r.Output '重定向目标目录是重解析点' '拒绝原因明确指出目标目录是重解析点'
        Assert-Equal $sddlBefore (Get-Sddl (Join-Path $root 'cache')) '拒绝后 cache ACL 未变'
        Assert-True (-not (Test-Path -LiteralPath (Get-StatePath $root))) '拒绝后未写入 ACL 快照'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'cache\config_backup\keep-config_backup.txt')) '拒绝后 cache 子目录数据未被移动'
        Assert-True (Test-Path -LiteralPath (Join-Path $extTarget 'outside.txt')) '拒绝后 junction 目标内容未被改动'
        Assert-True (-not (Test-ReparsePath (Join-Path $root 'cache\config_backup'))) '拒绝后 cache 子目录未被替换为链接'
        Assert-True (-not (Test-ReparsePath (Join-Path $root 'cache\record'))) '拒绝后其它 cache 子目录未被重定向'

        $root = New-CacheFixture 'target-is-file'
        New-Item -ItemType Directory -Path (Join-Path $root 'temp') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $root 'temp\record'), 'i am a file')
        $sddlBefore = Get-Sddl (Join-Path $root 'cache')
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -ne 0) '重定向目标位置是文件时 Block 被拒绝'
        Assert-Contains $r.Output '重定向目标位置已存在同名文件' '拒绝原因明确指出目标位置已存在同名文件'
        Assert-Equal $sddlBefore (Get-Sddl (Join-Path $root 'cache')) '拒绝后 cache ACL 未变'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'cache\record\keep-record.txt')) '拒绝后 cache 数据未被移动'
        Assert-True (-not (Test-Path -LiteralPath (Get-StatePath $root))) '拒绝后未写入 ACL 快照'

        $root = New-CacheFixture 'temp-is-file'
        [IO.File]::WriteAllText((Join-Path $root 'temp'), 'i am a file')
        $sddlBefore = Get-Sddl (Join-Path $root 'cache')
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -ne 0) 'temp 根路径是文件时 Block 被拒绝'
        Assert-Contains $r.Output '重定向根路径已存在但不是目录' '拒绝原因明确指出 temp 根路径不是目录'
        Assert-Equal $sddlBefore (Get-Sddl (Join-Path $root 'cache')) '拒绝后 cache ACL 未变'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'cache\record\keep-record.txt')) '拒绝后 cache 数据未被移动'

        # ---------- 预检：已有 cache 子目录 junction 指向非预期目标 ----------
        Write-Section 'reparse 防护：已有 cache 子目录 junction 指向非预期目标时拒绝'
        $root = New-CacheFixture 'wrong-link'
        $elsewhere = Join-Path $testBase 'elsewhere-dir'
        Move-Item -LiteralPath (Join-Path $root 'cache\config_backup') -Destination $elsewhere
        New-SafeJunction -LinkPath (Join-Path $root 'cache\config_backup') -TargetPath $elsewhere
        $sddlBefore = Get-Sddl (Join-Path $root 'cache')
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -ne 0) '已有链接指向非预期目标时 Block 被拒绝'
        Assert-Contains $r.Output '已有重解析点指向了非预期目标' '拒绝原因明确指出已有链接目标不符'
        Assert-True (Test-ReparsePath (Join-Path $root 'cache\config_backup')) '拒绝后原链接未被删除'
        Assert-True (Test-SameFullPath (Get-DirLinkTarget (Join-Path $root 'cache\config_backup')) $elsewhere) '拒绝后原链接目标未被改动'
        Assert-True (Test-Path -LiteralPath (Join-Path $elsewhere 'keep-config_backup.txt')) '拒绝后链接目标数据保持完整'
        Assert-Equal $sddlBefore (Get-Sddl (Join-Path $root 'cache')) '拒绝后 cache ACL 未变'
        Assert-True (-not (Test-Path -LiteralPath (Get-StatePath $root))) '拒绝后未写入 ACL 快照'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'temp'))) '拒绝后未创建 temp 目录'

        # ---------- 预检：合并冲突 ----------
        Write-Section '预检：合并冲突时在修改任何文件前中止'
        $root = New-CacheFixture 'merge-conflict'
        New-Item -ItemType Directory -Path (Join-Path $root 'temp\config_backup') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $root 'cache\config_backup\same.txt'), 'from-cache')
        [IO.File]::WriteAllText((Join-Path $root 'temp\config_backup\same.txt'), 'from-temp')
        $sddlBefore = Get-Sddl (Join-Path $root 'cache')
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -ne 0) '存在同名合并冲突时 Block 被拒绝'
        Assert-Contains $r.Output '合并冲突' '错误信息明确指出合并冲突'
        Assert-Equal $sddlBefore (Get-Sddl (Join-Path $root 'cache')) '冲突中止后 cache ACL 未变'
        Assert-Equal 'from-cache' ([IO.File]::ReadAllText((Join-Path $root 'cache\config_backup\same.txt'))) '冲突中止后 cache 文件未被覆盖'
        Assert-Equal 'from-temp' ([IO.File]::ReadAllText((Join-Path $root 'temp\config_backup\same.txt'))) '冲突中止后 temp 文件未被覆盖'
        Assert-True (-not (Test-ReparsePath (Join-Path $root 'cache\config_backup'))) '冲突中止后 cache 子目录未变成链接'
        Assert-True (-not (Test-ReparsePath (Join-Path $root 'cache\record'))) '冲突中止后其它子目录未先被移动（无半途修改）'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'cache\record\keep-record.txt')) '冲突中止后其它 cache 数据保持原位'
        Assert-True (-not (Test-Path -LiteralPath (Get-StatePath $root))) '冲突中止后未写入 ACL 快照'

        # ---------- 正常合并（无冲突） ----------
        Write-Section '正常路径：与已有 temp 数据合并，不覆盖且保留无关文件'
        $root = New-CacheFixture 'merge-ok'
        New-Item -ItemType Directory -Path (Join-Path $root 'temp\record') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $root 'temp\record\old.txt'), 'old-temp-data')
        [IO.File]::WriteAllText((Join-Path $root 'temp\unrelated.txt'), 'keep-me')
        $origSddl = Get-Sddl (Join-Path $root 'cache')
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '无冲突合并时 Block 成功'
        Assert-True (Test-ReparsePath (Join-Path $root 'cache\record')) '合并后 cache\record 变为 junction'
        Assert-True (Test-ReparsePath (Join-Path $root 'cache\config_backup')) '无冲突的其它子目录也完成重定向'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'temp\record\old.txt')) '合并后 temp 中原有数据保留'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'temp\record\keep-record.txt')) '合并后 cache 原数据移动到 temp'
        Assert-Equal 'old-temp-data' ([IO.File]::ReadAllText((Join-Path $root 'temp\record\old.txt'))) '合并后 temp 原有内容未被覆盖'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'temp\unrelated.txt')) 'temp 中无关文件未被删除'
        Assert-True ((Get-NormalizedSddl (Read-StateFile $root).sddl) -eq (Get-NormalizedSddl $origSddl)) '快照保存的是阻塞前原始 ACL'
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '合并后 Unblock 成功'
        Assert-True (-not (Test-ReparsePath (Join-Path $root 'cache\record'))) 'Unblock 后 cache\record 恢复为真实目录'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'cache\record\old.txt')) 'Unblock 后 temp 原有数据随目录移回'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'cache\record\keep-record.txt')) 'Unblock 后原 cache 数据移回'
        Assert-True (Test-Path -LiteralPath (Join-Path $root 'temp\unrelated.txt')) 'Unblock 后 temp 中无关文件仍保留'
        Assert-True (Test-UserCanWrite (Join-Path $root 'cache')) 'Unblock 后 cache 目录可写'

        # ---------- 主流程：Block → 校验 → 幂等 Block → Unblock → 再次循环 ----------
        Write-Section '主流程：Block → 校验 → 幂等 Block → Unblock → 再次 Block/Unblock'
        $root = New-CacheFixture 'main-cycle'
        $cache = Join-Path $root 'cache'
        $temp = Join-Path $root 'temp'
        $statePath = Get-StatePath $root
        $origSddl = Get-Sddl $cache
        $origNorm = Get-NormalizedSddl $origSddl

        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) 'Block 退出码为 0'
        Assert-Contains $r.Output '缓存写入限制已生效' 'Block 输出包含成功提示（诚实措辞，不宣称阻止下载）'
        Assert-Contains $r.Output '不能保证阻止 MaaEnd 联网或节省流量' 'Block 输出明确能力边界'
        Assert-True (Test-Path -LiteralPath $statePath -PathType Leaf) 'Block 成功后写入 ACL 快照文件'
        $state = Read-StateFile $root
        Assert-True (Test-SameFullPath $state.cacheDir $cache) 'ACL 快照记录了当前 cache 目录'
        Assert-Equal $origSddl $state.sddl 'ACL 快照精确保存了阻塞前的 SDDL'
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$state.capturedAt)) 'ACL 快照包含捕获时间'

        foreach ($name in $cacheSubDirs) {
            $src = Join-Path $cache $name
            $dst = Join-Path $temp $name
            Assert-True (Test-ReparsePath $src) "Block 后 cache\$name 是 junction"
            Assert-True (Test-SameFullPath (Get-DirLinkTarget $src) $dst) "cache\$name 指向 temp\$name"
            Assert-True (-not (Test-ReparsePath $dst)) "temp\$name 是真实目录（非重解析点）"
            Assert-Equal "data-$name" ([IO.File]::ReadAllText((Join-Path $dst "keep-$name.txt"))) "temp\$name 中保留原 cache 数据"
            Assert-True (Test-UserCanWrite $dst) "temp\$name 真实目录仍可写"
        }
        Assert-True (Test-HasUserWriteDeny $cache) 'Block 后 cache 目录存在当前用户的写入拒绝 ACE'
        Assert-True (-not (Test-UserCanWrite $cache)) 'Block 后向 cache 目录写入探针失败（写入限制生效）'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $cache 'blocked-probe.txt'))) 'Block 后无残留写入探针'

        $deniedSddl = Get-Sddl $cache
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '已阻止状态下再次 Block 幂等成功'
        $state2 = Read-StateFile $root
        Assert-Equal $origSddl $state2.sddl '再次 Block 不会把拒绝后的 ACL 覆盖成快照（仍保留原始 SDDL）'
        Assert-Equal $deniedSddl (Get-Sddl $cache) '再次 Block 后 cache ACL 保持拒绝状态'
        Assert-True (Test-Path -LiteralPath (Join-Path $temp 'record\keep-record.txt')) '再次 Block 后数据仍完整'

        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) 'Unblock 退出码为 0'
        Assert-Contains $r.Output '已按保存的 ACL 快照恢复' 'Unblock 优先按保存的 ACL 快照恢复'
        Assert-True (-not (Test-Path -LiteralPath $statePath)) 'Unblock 成功后清理 ACL 快照文件'
        $afterSddl = Get-Sddl $cache
        Assert-Equal $origNorm (Get-NormalizedSddl $afterSddl) 'Unblock 后 ACL 与原始 ACL 等价（仅自动继承标志 AI 差异）'
        Assert-True (-not (Test-HasUserWriteDeny $cache)) 'Unblock 后不再存在当前用户写入拒绝 ACE'
        Assert-True (Test-UserCanWrite $cache) 'Unblock 后当前用户可向 cache 写入（目录未锁死）'
        foreach ($name in $cacheSubDirs) {
            $src = Join-Path $cache $name
            Assert-True (-not (Test-ReparsePath $src)) "Unblock 后 cache\$name 恢复为真实目录"
            Assert-Equal "data-$name" ([IO.File]::ReadAllText((Join-Path $src "keep-$name.txt"))) "Unblock 后 cache\$name 数据完整移回"
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $temp $name))) "Unblock 后 temp\$name 已移回（不再残留）"
        }

        # 第二次完整循环：验证 ACL 快照可以重新建立并在恢复后清理
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '第二次循环 Block 成功'
        Assert-True (Test-Path -LiteralPath $statePath -PathType Leaf) '第二次循环重新写入 ACL 快照'
        $state3 = Read-StateFile $root
        Assert-Equal $origNorm (Get-NormalizedSddl $state3.sddl) '第二次循环快照与原始 ACL 等价'
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '第二次循环 Unblock 成功'
        Assert-Equal $origNorm (Get-NormalizedSddl (Get-Sddl $cache)) '第二次循环后 ACL 仍与原始 ACL 等价'
        Assert-True (-not (Test-HasUserWriteDeny $cache)) '第二次循环后无写入拒绝 ACE'
        Assert-True (Test-UserCanWrite $cache) '第二次循环后 cache 可写'
        Assert-True (-not (Test-Path -LiteralPath $statePath)) '第二次循环后 ACL 快照已清理'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'config_backup\keep-config_backup.txt')) '第二次循环后数据完整'

        # ---------- 回退：快照缺失 ----------
        Write-Section '回退恢复：ACL 快照缺失时 remove:d 并验证可写'
        $root = New-CacheFixture 'fallback-missing'
        $cache = Join-Path $root 'cache'
        $origNorm = Get-NormalizedSddl (Get-Sddl $cache)
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '回退场景：Block 成功'
        Remove-Item -LiteralPath (Get-StatePath $root) -Force
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '快照缺失时 Unblock 仍成功'
        Assert-Contains $r.Output '未找到可用的 ACL 快照' '输出说明未找到可用快照并回退'
        Assert-Contains $r.Output '回退' '输出说明走回退恢复'
        Assert-True (Test-UserCanWrite $cache) '快照缺失回退后 cache 可写'
        Assert-True (-not (Test-HasUserWriteDeny $cache)) '快照缺失回退后无写入拒绝 ACE'
        Assert-Equal $origNorm (Get-NormalizedSddl (Get-Sddl $cache)) '快照缺失回退后 ACL 仍与原始 ACL 等价'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'record\keep-record.txt')) '快照缺失回退后数据完整移回'
        Assert-True (-not (Test-ReparsePath (Join-Path $cache 'record'))) '快照缺失回退后 cache 子目录恢复为真实目录'
        Assert-True (-not (Test-Path -LiteralPath (Get-StatePath $root))) '回退成功后状态文件不存在'

        # ---------- 回退：快照损坏 / 不属于当前目录 ----------
        Write-Section '回退恢复：ACL 快照损坏或 cacheDir 不匹配时忽略并回退'
        $root = New-CacheFixture 'fallback-corrupt'
        $cache = Join-Path $root 'cache'
        $origNorm = Get-NormalizedSddl (Get-Sddl $cache)
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '损坏快照场景：Block 成功'
        [IO.File]::WriteAllText((Get-StatePath $root), '{not valid json')
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '快照损坏时 Unblock 仍成功（回退）'
        Assert-Contains $r.Output '回退' '快照损坏时输出说明走回退恢复'
        Assert-True (Test-UserCanWrite $cache) '快照损坏回退后 cache 可写'
        Assert-Equal $origNorm (Get-NormalizedSddl (Get-Sddl $cache)) '快照损坏回退后 ACL 与原始 ACL 等价'
        Assert-True (-not (Test-ReparsePath (Join-Path $cache 'record'))) '快照损坏回退后子目录恢复为真实目录'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'record\keep-record.txt')) '快照损坏回退后数据完整'
        Assert-True (-not (Test-Path -LiteralPath (Get-StatePath $root))) '快照损坏回退成功后损坏文件被清理'

        $root = New-CacheFixture 'fallback-mismatch'
        $cache = Join-Path $root 'cache'
        $origNorm = Get-NormalizedSddl (Get-Sddl $cache)
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '快照路径不匹配场景：Block 成功'
        $statePath = Get-StatePath $root
        $state = Read-StateFile $root
        $state.cacheDir = 'C:\Definitely-Not-This-MaaEnd\cache'
        [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 4))
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '快照 cacheDir 不匹配时 Unblock 仍成功（回退）'
        Assert-Contains $r.Output '回退' '快照 cacheDir 不匹配时输出说明走回退恢复'
        Assert-True (Test-UserCanWrite $cache) '快照不匹配回退后 cache 可写'
        Assert-True (-not (Test-HasUserWriteDeny $cache)) '快照不匹配回退后无写入拒绝 ACE'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'record\keep-record.txt')) '快照不匹配回退后数据完整'

        # ---------- 防止锁死：快照本身含写入拒绝时回退 ----------
        Write-Section '防止锁死：快照若包含写入拒绝 ACE，回退 remove:d 而不是恢复出锁死 ACL'
        $root = New-CacheFixture 'fallback-denied-snapshot'
        $cache = Join-Path $root 'cache'
        $origNorm = Get-NormalizedSddl (Get-Sddl $cache)
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '拒绝快照场景：Block 成功'
        $deniedSddl = Get-Sddl $cache
        $statePath = Get-StatePath $root
        $state = Read-StateFile $root
        $state.sddl = $deniedSddl
        [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 4))
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '快照含拒绝 ACE 时 Unblock 仍成功'
        Assert-Contains $r.Output '回退' '检测到快照会锁死目录时走回退恢复'
        Assert-True (Test-UserCanWrite $cache) '快照含拒绝 ACE 时 Unblock 后 cache 可写（未锁死）'
        Assert-True (-not (Test-HasUserWriteDeny $cache)) '回退后不再残留写入拒绝 ACE'
        Assert-Equal $origNorm (Get-NormalizedSddl (Get-Sddl $cache)) '回退后 ACL 与原始 ACL 等价'
        Assert-True (-not (Test-ReparsePath (Join-Path $cache 'config_backup'))) '回退后 cache 子目录恢复为真实目录'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'config_backup\keep-config_backup.txt')) '回退后数据完整'
        Assert-True (-not (Test-Path -LiteralPath $statePath)) '回退成功后状态文件被清理'

        # ---------- 防止锁死：快照丢失但目录仍被拒绝时再次 Block ----------
        Write-Section '防止锁死：快照丢失但目录已被拒绝时再次 Block 不会把拒绝 ACL 存成快照'
        $root = New-CacheFixture 'blocked-without-snapshot'
        $cache = Join-Path $root 'cache'
        $origNorm = Get-NormalizedSddl (Get-Sddl $cache)
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '场景准备：首次 Block 成功'
        Remove-Item -LiteralPath (Get-StatePath $root) -Force
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '快照丢失后再次 Block 仍成功（幂等）'
        Assert-True (-not (Test-Path -LiteralPath (Get-StatePath $root))) '再次 Block 不会把已拒绝的 ACL 保存为原始快照'
        Assert-True (-not (Test-UserCanWrite $cache)) '再次 Block 后写入限制仍然生效'
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '无快照且已被阻止时 Unblock 成功'
        Assert-Contains $r.Output '回退' '无快照时走回退恢复'
        Assert-True (Test-UserCanWrite $cache) '回退后 cache 可写'
        Assert-True (-not (Test-HasUserWriteDeny $cache)) '回退后无写入拒绝 ACE'
        Assert-Equal $origNorm (Get-NormalizedSddl (Get-Sddl $cache)) '回退后 ACL 与原始 ACL 等价'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'webview_data\keep-webview_data.txt')) '回退后数据完整'

        # ---------- Unblock 预检：链接被篡改时不先恢复 ACL ----------
        Write-Section 'Unblock 预检：cache 子目录链接被篡改时先中止，不恢复 ACL 也不删链接'
        $root = New-CacheFixture 'unblock-wrong-link'
        $cache = Join-Path $root 'cache'
        $temp = Join-Path $root 'temp'
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '场景准备：Block 成功'
        # 布置“链接被外部篡改”的场景：临时解除 deny 才能替换 cache 下的链接，替换后立即恢复同样的 deny。
        & icacls.exe $cache /remove:d $user | Out-Null
        [IO.Directory]::Delete((Join-Path $cache 'config_backup'), $false)
        $extWrong = New-ExternalDir -Name 'wrong-unblock-target' -FileName 'evil.txt' -Content 'do-not-delete'
        New-SafeJunction -LinkPath (Join-Path $cache 'config_backup') -TargetPath $extWrong
        & icacls.exe $cache /deny "$user`:(WD,AD,DC)" | Out-Null
        $deniedSddl = Get-Sddl $cache
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -ne 0) '链接目标不符时 Unblock 被拒绝'
        Assert-Contains $r.Output '已有重解析点指向了非预期目标' 'Unblock 拒绝原因明确指出链接目标不符'
        Assert-Equal $deniedSddl (Get-Sddl $cache) '预检失败时 ACL 未被修改（仍保持拒绝）'
        Assert-True (Test-ReparsePath (Join-Path $cache 'config_backup')) '预检失败时篡改的链接未被删除'
        Assert-True (Test-SameFullPath (Get-DirLinkTarget (Join-Path $cache 'config_backup')) $extWrong) '预检失败时篡改链接目标未变'
        Assert-True (Test-Path -LiteralPath (Join-Path $extWrong 'evil.txt')) '预检失败时链接目标内容未被删除'
        Assert-True (Test-Path -LiteralPath (Join-Path $temp 'config_backup\keep-config_backup.txt')) '预检失败时 temp 中数据仍保留'
        Assert-True (Test-Path -LiteralPath (Get-StatePath $root)) '预检失败时 ACL 快照仍保留'
        # 还原正确链接后重试 Unblock 应成功（同样临时解除 deny 以替换链接，再恢复 deny）
        & icacls.exe $cache /remove:d $user | Out-Null
        [IO.Directory]::Delete((Join-Path $cache 'config_backup'), $false)
        New-SafeJunction -LinkPath (Join-Path $cache 'config_backup') -TargetPath (Join-Path $temp 'config_backup')
        & icacls.exe $cache /deny "$user`:(WD,AD,DC)" | Out-Null
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '还原正确链接后 Unblock 成功'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'config_backup\keep-config_backup.txt')) '重试 Unblock 后数据完整移回'
        Assert-True (Test-UserCanWrite $cache) '重试 Unblock 后 cache 可写'

        # ---------- Unblock 预检：temp 根被替换为 junction 时先中止 ----------
        Write-Section 'Unblock 预检：temp 根被替换为 junction 时先中止（不恢复 ACL）'
        $root = New-CacheFixture 'unblock-temp-junction'
        $cache = Join-Path $root 'cache'
        $temp = Join-Path $root 'temp'
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '场景准备：Block 成功'
        $deniedSddl = Get-Sddl $cache
        $movedTemp = Join-Path $root 'temp-real-data'
        Move-Item -LiteralPath $temp -Destination $movedTemp
        $extTemp = New-ExternalDir -Name 'unblock-external-temp' -FileName 'outside.txt' -Content 'outside'
        New-SafeJunction -LinkPath $temp -TargetPath $extTemp
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -ne 0) 'temp 根为 junction 时 Unblock 被拒绝'
        Assert-Contains $r.Output '重定向根目录（temp）是重解析点' 'Unblock 拒绝原因明确'
        Assert-Equal $deniedSddl (Get-Sddl $cache) '预检失败时 ACL 未被恢复（仍保持拒绝）'
        Assert-True (Test-ReparsePath $temp) '预检失败时 temp junction 未被删除'
        Assert-True (Test-ReparsePath (Join-Path $cache 'config_backup')) '预检失败时 cache 子目录链接未被删除'
        Assert-True (Test-Path -LiteralPath (Join-Path $movedTemp 'config_backup\keep-config_backup.txt')) '预检失败时原 temp 数据未被改动'
        Assert-True (Test-Path -LiteralPath (Join-Path $extTemp 'outside.txt')) '预检失败时 junction 目标内容未被改动'
        # 还原 temp 后重试
        [IO.Directory]::Delete($temp, $false)
        Move-Item -LiteralPath $movedTemp -Destination $temp
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '还原 temp 后 Unblock 成功'
        Assert-True (Test-UserCanWrite $cache) '还原 temp 重试 Unblock 后 cache 可写'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'record\keep-record.txt')) '还原 temp 重试 Unblock 后数据完整'

        # ---------- 精确恢复：原有 ACL 为显式（非继承）设置时优先按快照还原 ----------
        Write-Section '精确恢复：非继承（显式）ACL 也按快照原样恢复'
        $root = New-CacheFixture 'explicit-acl'
        $cache = Join-Path $root 'cache'
        & icacls.exe $cache /inheritance:r /grant:r "$user`:(OI)(CI)F" | Out-Null
        $explicitSddl = Get-Sddl $cache
        $explicitNorm = Get-NormalizedSddl $explicitSddl
        if ($explicitSddl -notmatch 'D:P') { throw '测试准备失败：未能构造受保护的显式 ACL' }
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) '显式 ACL 场景：Block 成功'
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '显式 ACL 场景：Unblock 成功'
        Assert-Contains $r.Output '已按保存的 ACL 快照恢复' '显式 ACL 场景优先按快照恢复（未走回退）'
        Assert-Equal $explicitNorm (Get-NormalizedSddl (Get-Sddl $cache)) '显式 ACL 恢复后与阻塞前 SDDL 等价（含继承保护 P）'
        Assert-True (Test-UserCanWrite $cache) '显式 ACL 恢复后 cache 可写'
        Assert-True (-not (Test-HasUserWriteDeny $cache)) '显式 ACL 恢复后无写入拒绝 ACE'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'record\keep-record.txt')) '显式 ACL 恢复后数据完整'
        # ---------- 回退 grant：恢复后仍不可写时授予完全控制 ----------
        Write-Section '回退 grant：恢复出的 ACL 若导致当前用户不可写，则授予完全控制并验证'
        $root = New-CacheFixture 'fallback-grant'
        $cache = Join-Path $root 'cache'
        $r = Invoke-CacheScript -Action 'Block' -Root $root
        Assert-True ($r.ExitCode -eq 0) 'grant 回退场景：Block 成功'
        $origSddl = (Read-StateFile $root).sddl
        # 构造一个受继承保护、仅允许 SYSTEM 的目录 ACL（owner 仍是 Administrators，管理员可改回权限，不会真的锁死）：
        # 用 P（protected）阻止父目录 ACE 自动继承回来；作为快照与当前 ACL，模拟“恢复出的 ACL 仍不可写”。
        $noAccessSddl = $origSddl.Substring(0, $origSddl.IndexOf('D:')) + 'D:P(A;OICI;FA;;;SY)'
        $sec = New-Object System.Security.AccessControl.DirectorySecurity
        $sec.SetSecurityDescriptorSddlForm($noAccessSddl)
        Set-Acl -LiteralPath $cache -AclObject $sec -ErrorAction Stop
        $statePath = Get-StatePath $root
        $state = Read-StateFile $root
        $state.sddl = $noAccessSddl
        [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 4))
        Assert-True (-not (Test-UserCanWrite $cache)) '测试准备：当前用户对构造的 ACL 确实不可写'
        $r = Invoke-CacheScript -Action 'Unblock' -Root $root
        Assert-True ($r.ExitCode -eq 0) '恢复后仍不可写时 Unblock 通过 grant 回退成功'
        Assert-Contains $r.Output '授予完全控制' '输出说明回退时授予了完全控制'
        Assert-True (Test-UserCanWrite $cache) 'grant 回退后 cache 可写'
        Assert-True (-not (Test-HasUserWriteDeny $cache)) 'grant 回退后无写入拒绝 ACE'
        Assert-True (Test-Path -LiteralPath (Join-Path $cache 'config_backup\keep-config_backup.txt')) 'grant 回退后数据完整移回'
        Assert-True (-not (Test-ReparsePath (Join-Path $cache 'config_backup'))) 'grant 回退后子目录恢复为真实目录'
        Assert-True (-not (Test-Path -LiteralPath $statePath)) 'grant 回退成功后状态文件被清理'
    }

    Write-Host ''
    Write-Host ("[OK] cache-block tests: {0} assertions passed, {1} group(s) skipped" -f $script:Assertions, $script:SkippedGroups)
} finally {
    Remove-AllFixtures
}
