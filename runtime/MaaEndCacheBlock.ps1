# MaaEnd 缓存重定向 + 限制缓存写入（实验性；仅减少落盘缓存，不保证阻止 MaaEnd 联网或节省流量）
# 用法:
#   powershell -ExecutionPolicy Bypass -File MaaEndCacheBlock.ps1 -Action Block -MaaEndDir "D:\MaaEnd"
#   powershell -ExecutionPolicy Bypass -File MaaEndCacheBlock.ps1 -Action Unblock -MaaEndDir "D:\MaaEnd"
#
# 安全说明:
# - cache 目录本身、temp 重定向根、重定向目标目录都不能是重解析点（junction/符号链接）；
#   已有子目录链接只允许指向预期的 temp\<name>，否则在任何修改前中止。
# - Block 前把 cache 目录原始 ACL（SDDL，O/G/D 部分）保存到 temp\maaend-cache-block.acl.json；
#   Unblock 优先按快照精确恢复；快照缺失/失效/恢复失败时回退到 remove:d（必要时 grant），
#   并在最后实际验证当前用户可写，避免目录被锁死。
# - 不递归删除任何目录：只删除确认过目标的重解析点本身，或确认非重解析的空目录。
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Block', 'Unblock')]
    [string]$Action,

    [Parameter(Mandatory = $true)]
    [string]$MaaEndDir
)

$ErrorActionPreference = 'Stop'

$subDirs = @('config_backup', 'maaend-patcher-backup', 'webview_data', 'record')
$aclStateFileName = 'maaend-cache-block.acl.json'

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-Native {
    param([string]$FilePath, [string[]]$Arguments)
    $ErrorActionPreference = 'Continue'
    $output = & $FilePath @Arguments 2>&1 | Out-String
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "$FilePath 执行失败（退出码 $exitCode）: $output"
    }
    return $output
}

function Get-FullPathNormalized {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
    } catch {
        return $null
    }
    $root = [System.IO.Path]::GetPathRoot($full)
    if ($root -and $full.Length -gt $root.Length) {
        $full = $full.TrimEnd('\', '/')
    }
    return $full
}

function Test-SamePath {
    param([string]$PathA, [string]$PathB)
    $a = Get-FullPathNormalized $PathA
    $b = Get-FullPathNormalized $PathB
    if (-not $a -or -not $b) { return $false }
    return [string]::Equals($a, $b, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-EntryItem {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try {
        return Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    } catch {
        return $null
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

function Test-IsReparsePoint {
    param($Item)
    return [bool]($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

# ---------- 重解析点 / 目录安全预检 ----------

function Assert-CacheDirSafe {
    # cache 目录本身必须是真实目录：不能缺失、不能是文件、不能是 junction / 符号链接 / 挂载点。
    $item = Get-EntryItem $cacheDir
    if (-not $item -or -not $item.PSIsContainer) {
        throw "未找到 cache 目录: $cacheDir"
    }
    if (Test-IsReparsePoint $item) {
        throw "cache 目录本身是重解析点（junction/符号链接），为避免误删或跟随链接已拒绝操作：$cacheDir"
    }
    return $item
}

function Assert-RedirectRootSafe {
    # temp 重定向根若已存在，必须是真实目录；是重解析点或文件时拒绝任何操作。
    $item = Get-EntryItem $redirectRoot
    if (-not $item) { return $null }
    if (Test-IsReparsePoint $item) {
        throw "重定向根目录（temp）是重解析点（junction/符号链接），已拒绝操作：$redirectRoot"
    }
    if (-not $item.PSIsContainer) {
        throw "重定向根路径已存在但不是目录，已拒绝操作：$redirectRoot"
    }
    return $item
}

function Get-SafeRedirectTargetItem {
    # 取重定向目标目录项：不存在返回 $null；存在则必须是真实目录（不能是文件或重解析点）。
    param([string]$TargetPath)
    $item = Get-EntryItem $TargetPath
    if (-not $item) { return $null }
    if (Test-IsReparsePoint $item) {
        throw "重定向目标目录是重解析点（junction/符号链接），已中止：$TargetPath"
    }
    if (-not $item.PSIsContainer) {
        throw "重定向目标位置已存在同名文件，已中止：$TargetPath"
    }
    return $item
}

function Get-LinkTargetPath {
    param($Item)
    if (-not $Item) { return $null }
    try {
        $targets = @()
        if ($Item.PSObject.Properties['Target']) {
            $targets = @($Item.Target | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        }
        if ($targets.Count -ne 1) { return $null }
        $raw = ([string]$targets[0]).Trim()
        # Windows PowerShell 5.1 读取 junction 目标时可能带 Global\ 或 \??\ 前缀，统一还原为实际路径。
        $raw = $raw -replace '^\\\\\?\\', ''
        $raw = $raw -replace '^\\\?\?\\', ''
        $raw = $raw -replace '^Global\\(?=[A-Za-z]:\\)', ''
        if (-not [System.IO.Path]::IsPathRooted($raw)) {
            $raw = Join-Path (Split-Path -Parent $Item.FullName) $raw
        }
        return (Get-FullPathNormalized $raw)
    } catch {
        return $null
    }
}

function New-DirectoryJunction {
    param(
        [string]$LinkPath,
        [string]$TargetPath
    )
    if (Get-EntryItem $LinkPath) {
        throw "无法创建 junction：路径已存在：$LinkPath"
    }
    # 创建前再次确认目标真实存在且不是重解析点/文件，避免把 junction 指向链接。
    $targetItem = Get-EntryItem $TargetPath
    if (-not $targetItem -or -not $targetItem.PSIsContainer -or (Test-IsReparsePoint $targetItem)) {
        throw "重定向目标不是普通目录，无法创建 junction：$TargetPath"
    }
    $targetArg = $TargetPath
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        # Windows PowerShell 5.1 的 New-Item -Target 会按通配符解析目标，[] 等字符需要转义。
        $targetArg = [System.Management.Automation.WildcardPattern]::Escape($TargetPath)
    }
    New-Item -ItemType Junction -Path $LinkPath -Target $targetArg -ErrorAction Stop | Out-Null
    $item = Get-EntryItem $LinkPath
    if (-not $item -or -not (Test-IsReparsePoint $item) -or -not $item.PSIsContainer) {
        throw "创建 junction 失败：$LinkPath"
    }
    $actual = Get-LinkTargetPath $item
    if (-not (Test-SamePath $actual $TargetPath)) {
        try { [System.IO.Directory]::Delete($LinkPath, $false) } catch { }
        throw "创建的 junction 目标不符：$LinkPath -> $actual（预期：$TargetPath）"
    }
}

function Remove-ReparsePointSafely {
    param(
        [string]$LinkPath,
        [string]$ExpectedTarget
    )
    $item = Get-EntryItem $LinkPath
    if (-not $item) { return }
    if (-not (Test-IsReparsePoint $item)) {
        throw "拒绝删除非重解析点路径：$LinkPath"
    }
    $actual = Get-LinkTargetPath $item
    if (-not $actual -or -not (Test-SamePath $actual $ExpectedTarget)) {
        throw "拒绝删除目标不符的重解析点：$LinkPath -> $actual（预期：$ExpectedTarget）"
    }
    # 删除前重新读取一次属性，减少检查后被替换的窗口。
    $confirm = Get-EntryItem $LinkPath
    if (-not $confirm -or -not (Test-IsReparsePoint $confirm)) {
        throw "删除前重解析点状态发生变化，已中止：$LinkPath"
    }
    # Directory.Delete(path, $false) 只移除 junction / 目录符号链接本身，不递归进入目标目录。
    if ($confirm.PSIsContainer) {
        [System.IO.Directory]::Delete($LinkPath, $false)
    } else {
        [System.IO.File]::Delete($LinkPath)
    }
    if (Get-EntryItem $LinkPath) {
        throw "删除重解析点后路径仍然存在：$LinkPath"
    }
}

function Assert-RedirectLinksMatch {
    foreach ($name in $subDirs) {
        $src = Join-Path $cacheDir $name
        $dst = Join-Path $redirectRoot $name

        # 目标目录（若存在）必须是真实目录：是重解析点/文件时在修改任何内容前中止。
        $dstItem = Get-SafeRedirectTargetItem -TargetPath $dst

        $item = Get-EntryItem $src
        if (-not $item) { continue }
        if (Test-IsReparsePoint $item) {
            if (-not $item.PSIsContainer) {
                throw "缓存目录位置存在非目录重解析点，无法确认重定向目标，已中止：$src"
            }
            $target = Get-LinkTargetPath $item
            if (-not $target) {
                throw "无法读取已有重解析点的目标，已中止：$src（预期指向 $dst）"
            }
            if (-not (Test-SamePath $target $dst)) {
                throw "已有重解析点指向了非预期目标，已中止：$src -> $target（预期：$dst）"
            }
        } elseif (-not $item.PSIsContainer) {
            throw "缓存条目不是目录，无法安全重定向：$src"
        } elseif ($dstItem) {
            # 源目录与目标目录都是真实目录，后续会做合并；这里只做预检，具体冲突检查在 Assert-NoMergeConflicts。
            continue
        }
    }
}

function Assert-NoMergeConflicts {
    # 源目录与重定向目录都存在且需要合并时，先检查同名项；
    # 有任何冲突就在修改任何文件前中止，避免 Move-Item -Force 覆盖已有数据或半途失败。
    foreach ($name in $subDirs) {
        $src = Join-Path $cacheDir $name
        $dst = Join-Path $redirectRoot $name
        $item = Get-EntryItem $src
        $dstItem = Get-EntryItem $dst
        if (-not $item -or (Test-IsReparsePoint $item) -or -not $dstItem -or (Test-IsReparsePoint $dstItem) -or -not $dstItem.PSIsContainer) {
            continue
        }
        foreach ($entry in @(Get-ChildItem -LiteralPath $src -Force -ErrorAction SilentlyContinue)) {
            # 合并源里出现重解析点时不能安全 Move-Item / 删除，先中止。
            if (Test-IsReparsePoint $entry) {
                throw "合并源目录包含重解析点，无法安全移动，已中止且未修改任何文件：$($entry.FullName)"
            }
            $conflict = Join-Path $dst $entry.Name
            if (Get-EntryItem $conflict) {
                throw "合并冲突：$name/$($entry.Name) 同时存在于 cache 与重定向目录。为避免覆盖已有数据，已中止且未修改任何文件；请先手动确认并移走其中一个后再试。"
            }
        }
    }
}

# ---------- ACL 快照与恢复 ----------

function Get-AclSddl {
    param([string]$Path)
    try {
        $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    } catch {
        throw "无法读取目录 ACL：$Path（$($_.Exception.Message)）"
    }
    $sddl = [string]$acl.Sddl
    if ([string]::IsNullOrWhiteSpace($sddl)) {
        throw "读取到的 ACL SDDL 为空：$Path"
    }
    return $sddl
}

function Get-NormalizedAclSddl {
    # 仅忽略 DACL 控制位 AI/AR/SE（自动继承等派生标记），保留 ACE 顺序、内容与继承保护位 P。
    param([string]$Sddl)
    $value = ([string]$Sddl).Trim()
    if (-not $value) { return '' }
    $match = [regex]::Match($value, 'D:([A-Z]*)(?=\()')
    if (-not $match.Success) { return $value }
    $flags = $match.Groups[1].Value -replace 'AI|AR|SE', ''
    return $value.Substring(0, $match.Index) + 'D:' + $flags + $value.Substring($match.Index + $match.Length)
}

function Test-AclEquivalent {
    param([string]$ExpectedSddl, [string]$ActualSddl)
    $expected = Get-NormalizedAclSddl $ExpectedSddl
    $actual = Get-NormalizedAclSddl $ActualSddl
    if (-not $expected -or -not $actual) { return $false }
    return [string]::Equals($expected, $actual, [System.StringComparison]::OrdinalIgnoreCase)
}

function Read-AclState {
    # 读取并校验 ACL 快照。任何异常/不匹配都返回 $null（由 Unblock 走回退恢复）。
    $item = Get-EntryItem $aclStateFile
    if (-not $item -or $item.PSIsContainer -or (Test-IsReparsePoint $item)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($aclStateFile, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        $data = $raw | ConvertFrom-Json
        if (-not $data) { return $null }
        if ([int]$data.version -ne 1) { return $null }
        if (-not (Test-SamePath ([string]$data.cacheDir) $cacheDir)) { return $null }
        $sddl = [string]$data.sddl
        if ([string]::IsNullOrWhiteSpace($sddl)) { return $null }
        # 只接受 O/G/D 形式的安全描述符：拒绝包含 SACL 或其它附加部分的快照。
        if ($sddl -match 'S:') { return $null }
        if (-not ($sddl -match '^O:' -and $sddl -match 'D:')) { return $null }
        $probe = New-Object System.Security.AccessControl.DirectorySecurity
        $probe.SetSecurityDescriptorSddlForm($sddl)
        if ([string]::IsNullOrWhiteSpace([string]$probe.Sddl)) { return $null }
        return @{
            CacheDir   = (Get-FullPathNormalized ([string]$data.cacheDir))
            Sddl       = $sddl
            CapturedAt = [string]$data.capturedAt
        }
    } catch {
        return $null
    }
}

function Write-AclState {
    param([string]$Sddl)
    $payload = [ordered]@{
        version    = 1
        cacheDir   = (Get-FullPathNormalized $cacheDir)
        sddl       = $Sddl
        capturedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
    }
    $json = $payload | ConvertTo-Json -Depth 4
    $tempFile = "$aclStateFile.tmp"

    # 状态文件/临时文件只能是普通文件或不存在，不能通过链接覆盖其它位置。
    foreach ($candidate in @($aclStateFile, $tempFile)) {
        $existing = Get-EntryItem $candidate
        if ($existing -and ((Test-IsReparsePoint $existing) -or $existing.PSIsContainer)) {
            throw "ACL 状态文件路径不是普通文件，已拒绝写入：$candidate"
        }
    }
    if (Get-EntryItem $tempFile) {
        try { [System.IO.File]::Delete($tempFile) } catch { }
    }
    [System.IO.File]::WriteAllText($tempFile, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tempFile -Destination $aclStateFile -Force

    $verify = Read-AclState
    if (-not $verify -or -not (Test-AclEquivalent $Sddl $verify.Sddl)) {
        throw "ACL 状态文件写入后校验失败：$aclStateFile"
    }
}

function Remove-AclStateFile {
    $item = Get-EntryItem $aclStateFile
    if (-not $item) { return }
    if ($item.PSIsContainer -or (Test-IsReparsePoint $item)) {
        Write-Host "提示：ACL 状态文件路径不是普通文件，未删除：$aclStateFile"
        return
    }
    try {
        [System.IO.File]::Delete($aclStateFile)
    } catch {
        Write-Host "提示：ACL 状态文件清理失败：$aclStateFile（$($_.Exception.Message)）"
        return
    }
    if (Get-EntryItem $aclStateFile) {
        Write-Host "提示：ACL 状态文件仍存在：$aclStateFile"
    }
}

function Test-CurrentUserDeniedOnCacheDir {
    # 判断 cache 目录上是否存在针对当前用户、包含写数据/追加数据权限的显式拒绝规则。
    try {
        $acl = Get-Acl -LiteralPath $cacheDir -ErrorAction Stop
        $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $writeBits = ([int][System.Security.AccessControl.FileSystemRights]::WriteData) -bor ([int][System.Security.AccessControl.FileSystemRights]::AppendData)
        foreach ($rule in $acl.Access) {
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Deny) { continue }
            $ruleSid = ''
            try {
                $ruleSid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
            } catch {
                continue
            }
            if ($ruleSid -ne $currentSid) { continue }
            if (([int]$rule.FileSystemRights -band $writeBits) -ne 0) { return $true }
        }
        return $false
    } catch {
        return $false
    }
}

function Test-CurrentUserCanWriteCacheDir {
    # 用真实写入探针确认目录未锁死；探针带随机名且用后即删，不递归、不触碰已有数据。
    $probe = Join-Path $cacheDir ('.maaend-write-probe-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [System.IO.File]::WriteAllText($probe, 'probe')
        [System.IO.File]::Delete($probe)
        return $true
    } catch {
        try { if ([System.IO.File]::Exists($probe)) { [System.IO.File]::Delete($probe) } } catch { }
        return $false
    }
}

function Save-PreBlockAclSnapshot {
    # 在添加拒绝规则之前保存原始 ACL。特别处理“已有快照 / 当前已被拒绝”的情况，绝不能把 deny 后的 ACL 当成原始 ACL。
    $current = Get-AclSddl $cacheDir
    $existing = Read-AclState
    $denied = Test-CurrentUserDeniedOnCacheDir
    if ($existing) {
        if (Test-AclEquivalent $current $existing.Sddl) {
            # 当前 ACL 与快照一致（例如上次已恢复但状态文件未清理）：用当前值覆盖，保持等价。
            Write-AclState -Sddl $current
            return
        }
        if ($denied) {
            # 已处于限制状态（例如上次 Block 后异常退出）：保留最早的原始快照，避免把 deny 保存成原始 ACL。
            Write-Host '沿用已有 ACL 快照（当前 cache 目录已处于拒绝写入状态）。'
            return
        }
        # 快照存在、当前未被拒绝但与快照不同（用户之后手动调整过 ACL）：以当前 ACL 为准重新保存。
        Write-AclState -Sddl $current
        Write-Host '已更新原始 cache 目录 ACL 快照。'
        return
    }
    if ($denied) {
        # 没有快照且当前已被拒绝写入：不能把 deny 后的 ACL 当原始快照保存（否则 Unblock 会恢复出被锁死的 ACL）。
        # 不写快照，Unblock 将走 remove:d（必要时 grant）回退恢复。
        Write-Host '未找到可用的 ACL 快照，且当前 cache 目录已被拒绝写入；不写入快照，解除时将使用回退方式恢复权限。'
        return
    }
    Write-AclState -Sddl $current
    Write-Host '已保存原始 cache 目录 ACL 快照。'
}

function Invoke-AclFallback {
    # 回退恢复：只移除当前用户的拒绝项；仅当目录仍不可写时才授予完全控制，避免无必要地扩大权限。
    try {
        Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/remove:d', $user) | Out-Null
    } catch {
        Write-Host "回退恢复：移除拒绝项失败（$($_.Exception.Message)）。"
    }
    if (-not (Test-CurrentUserCanWriteCacheDir)) {
        try {
            Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/grant', "$user`:(OI)(CI)F") | Out-Null
            Write-Host '回退恢复：已授予完全控制（当前用户）以确保 cache 目录可写。'
        } catch {
            Write-Host "回退恢复：授予完全控制失败（$($_.Exception.Message)）。"
        }
    }
}

function Restore-CacheDirAcl {
    # 优先按保存的原始 ACL 快照精确恢复；快照不可用或恢复后不一致时回退 remove:d（必要时 grant）。
    # 无论走哪条路径，最后都用真实写入探针确认目录未被锁死。
    $snapshot = Read-AclState
    $restored = $false
    $reason = ''
    if ($snapshot) {
        try {
            $security = New-Object System.Security.AccessControl.DirectorySecurity
            $security.SetSecurityDescriptorSddlForm($snapshot.Sddl)
            Set-Acl -LiteralPath $cacheDir -AclObject $security -ErrorAction Stop
            $actual = Get-AclSddl $cacheDir
            if ((Test-AclEquivalent $snapshot.Sddl $actual) -and (-not (Test-CurrentUserDeniedOnCacheDir))) {
                $restored = $true
                Write-Host '已按保存的 ACL 快照恢复 cache 目录权限。'
            } else {
                $reason = '恢复后的 ACL 与快照不一致，或仍存在拒绝写入规则'
            }
        } catch {
            $reason = $_.Exception.Message
        }
    } else {
        $reason = '未找到可用的 ACL 快照'
    }

    if (-not $restored) {
        Write-Host "提示：$reason；将回退为移除拒绝项并确认可写。"
        Invoke-AclFallback
    }

    if (-not (Test-CurrentUserCanWriteCacheDir)) {
        # 最后保障：再次回退（remove:d + grant），仍失败则明确报错，不静默留下锁死目录。
        Write-Host '提示：cache 目录仍不可写，正在重试回退恢复...'
        Invoke-AclFallback
    }
    if (-not (Test-CurrentUserCanWriteCacheDir)) {
        throw "无法确认 cache 目录已恢复可写，请手动检查权限：$cacheDir"
    }
    return $restored
}

# ---------- 主流程 ----------

function Invoke-CacheBlock {
    # 0. 完整预检：任何重解析点/链接目标异常都在修改前中止。
    Assert-CacheDirSafe | Out-Null
    Assert-RedirectRootSafe | Out-Null
    Assert-RedirectLinksMatch
    Assert-NoMergeConflicts

    # 1. 确保重定向根存在并保存原始 ACL 快照（必须在写入拒绝规则之前）
    if (-not (Get-EntryItem $redirectRoot)) {
        New-Item -ItemType Directory -Path $redirectRoot -Force | Out-Null
    }
    Assert-RedirectRootSafe | Out-Null
    Save-PreBlockAclSnapshot

    # 2. 逐个重定向子目录
    foreach ($name in $subDirs) {
        $src = Join-Path $cacheDir $name
        $dst = Join-Path $redirectRoot $name

        $item = Get-EntryItem $src
        if ($item) {
            if (Test-IsReparsePoint $item) {
                # 预检已确认该链接确实指向预期 $dst；目标目录若被删则补建，保持幂等。
                $dstItem = Get-SafeRedirectTargetItem -TargetPath $dst
                if (-not $dstItem) {
                    New-Item -ItemType Directory -Path $dst -Force | Out-Null
                    $dstItem = Get-SafeRedirectTargetItem -TargetPath $dst
                    if (-not $dstItem) { throw "无法补建重定向目标目录：$dst" }
                }
                Write-Host "已重定向: $name"
                continue
            }

            $dstItem = Get-SafeRedirectTargetItem -TargetPath $dst
            if (-not $dstItem) {
                Move-Item -LiteralPath $src -Destination $dst -Force
                Write-Host "已移动: $name -> $dst"
            } else {
                # 外部已存在：将原目录内容合并到外部，避免数据丢失
                foreach ($entry in @(Get-ChildItem -LiteralPath $src -Force)) {
                    if (Test-IsReparsePoint $entry) {
                        throw "合并源目录包含重解析点，无法安全移动，已中止：$($entry.FullName)"
                    }
                    Move-Item -LiteralPath $entry.FullName -Destination $dst -Force
                }
                $remaining = @(Get-ChildItem -LiteralPath $src -Force -ErrorAction SilentlyContinue)
                if ($remaining.Count -eq 0) {
                    # 只删除确认过的空真实目录；不使用递归删除，避免误删链接目标。
                    $srcItem = Get-EntryItem $src
                    if (-not $srcItem -or (Test-IsReparsePoint $srcItem) -or -not $srcItem.PSIsContainer) {
                        throw "合并后源路径状态异常，已中止清理：$src"
                    }
                    [System.IO.Directory]::Delete($src, $false)
                    Write-Host "外部已存在，已合并原目录内容: $name"
                } else {
                    Write-Warning "目录 $name 合并后仍有 $($remaining.Count) 项无法移动，跳过该目录的重定向。"
                    continue
                }
            }
        }

        if (-not (Get-EntryItem $src)) {
            $dstItem = Get-SafeRedirectTargetItem -TargetPath $dst
            if (-not $dstItem) {
                New-Item -ItemType Directory -Path $dst -Force | Out-Null
                $dstItem = Get-SafeRedirectTargetItem -TargetPath $dst
            }
            if (-not $dstItem) { throw "无法创建重定向目标目录：$dst" }
            New-DirectoryJunction -LinkPath $src -TargetPath $dst
            Write-Host "已创建 junction: $name"
        }
    }

    # 3. 拒绝当前用户对 cache 目录写入/创建/删除子项
    Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/deny', "$user`:(WD,AD,DC)") | Out-Null
    # 4. 校验写入限制确实生效：拒绝规则存在，且实际写入失败。未确认生效则返回失败，GUI 不会写入持久化状态。
    if (-not (Test-CurrentUserDeniedOnCacheDir)) {
        throw "已执行拒绝写入，但未能确认拒绝规则生效：$cacheDir"
    }
    if (Test-CurrentUserCanWriteCacheDir) {
        throw "已添加拒绝规则，但 cache 目录仍可写入，未能确认写入限制生效：$cacheDir"
    }
    Write-Host "已限制 cache 目录写入（实验性：仅减少落盘缓存，不能保证阻止 MaaEnd 联网或节省流量）。"
    Write-Host "缓存写入限制已生效；重定向数据保存在: $redirectRoot"
}

function Invoke-CacheUnblock {
    # 预检同样适用于 Unblock：未知/目标不符的链接、重定向目标异常都会在修改前中止。
    Assert-CacheDirSafe | Out-Null
    Assert-RedirectRootSafe | Out-Null
    Assert-RedirectLinksMatch

    # 1. 恢复 cache 的 ACL：优先原始快照，失败回退；最后验证当前用户确实可写，避免目录被锁死。
    Restore-CacheDirAcl | Out-Null

    # 2. 删除 junction 并把外部目录移回
    foreach ($name in $subDirs) {
        $src = Join-Path $cacheDir $name
        $dst = Join-Path $redirectRoot $name

        $item = Get-EntryItem $src
        if ($item -and (Test-IsReparsePoint $item)) {
            Remove-ReparsePointSafely -LinkPath $src -ExpectedTarget $dst
            Write-Host "已删除 junction: $name"
        }

        if (-not (Get-EntryItem $src)) {
            $dstItem = Get-SafeRedirectTargetItem -TargetPath $dst
            if ($dstItem) {
                Move-Item -LiteralPath $dst -Destination $src -Force
                Write-Host "已移回: $name"
            }
        }
        if (-not (Get-EntryItem $src)) {
            New-Item -ItemType Directory -Path $src -Force | Out-Null
        }
    }

    # 3. 全部成功后清理 ACL 快照；清理失败只提示，不影响恢复结果。
    Remove-AclStateFile
    Write-Host "已恢复 cache 写入（缓存写入限制已解除）。"
}

try {
    $MaaEndDir = Get-FullPathNormalized $MaaEndDir
    if ([string]::IsNullOrWhiteSpace($MaaEndDir)) {
        throw 'MaaEnd 目录无效。'
    }
    $cacheDir = Join-Path $MaaEndDir 'cache'
    $redirectRoot = Join-Path $MaaEndDir 'temp'
    $aclStateFile = Join-Path $redirectRoot $aclStateFileName

    if (-not (Test-IsAdministrator)) {
        throw '需要以管理员身份运行本脚本。'
    }

    $user = whoami

    if ($Action -eq 'Block') {
        Invoke-CacheBlock
    } elseif ($Action -eq 'Unblock') {
        Invoke-CacheUnblock
    }
    exit 0
} catch {
    [Console]::Error.WriteLine("错误: $($_.Exception.Message)")
    exit 1
}
