# MaaEnd 缓存重定向 + 阻止更新下载
# 用法:
#   powershell -ExecutionPolicy Bypass -File MaaEndCacheBlock.ps1 -Action Block -MaaEndDir "D:\MaaEnd"
#   powershell -ExecutionPolicy Bypass -File MaaEndCacheBlock.ps1 -Action Unblock -MaaEndDir "D:\MaaEnd"
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Block', 'Unblock')]
    [string]$Action,

    [Parameter(Mandatory = $true)]
    [string]$MaaEndDir
)

$ErrorActionPreference = 'Stop'

$cacheDir = Join-Path $MaaEndDir 'cache'
$redirectRoot = Join-Path $MaaEndDir 'temp'
$subDirs = @('config_backup', 'maaend-patcher-backup', 'webview_data', 'record')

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
    $targetArg = $TargetPath
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        # Windows PowerShell 5.1 的 New-Item -Target 会按通配符解析目标，[] 等字符需要转义。
        $targetArg = [System.Management.Automation.WildcardPattern]::Escape($TargetPath)
    }
    New-Item -ItemType Junction -Path $LinkPath -Target $targetArg -ErrorAction Stop | Out-Null
    $item = Get-EntryItem $LinkPath
    if (-not $item -or -not (Test-IsReparsePoint $item)) {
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
    # Directory.Delete(path, $false) 只移除 junction / 目录符号链接本身，不递归进入目标目录。
    if ($item.PSIsContainer) {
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
        }
        if (Test-Path -LiteralPath $dst -PathType Leaf) {
            throw "重定向目标位置已存在同名文件：$dst"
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
        if (-not $item -or (Test-IsReparsePoint $item) -or -not (Test-DirectoryPath $dst)) {
            continue
        }
        foreach ($entry in @(Get-ChildItem -LiteralPath $src -Force -ErrorAction SilentlyContinue)) {
            $conflict = Join-Path $dst $entry.Name
            if (Get-EntryItem $conflict) {
                throw "合并冲突：$name/$($entry.Name) 同时存在于 cache 与重定向目录。为避免覆盖已有数据，已中止且未修改任何文件；请先手动确认并移走其中一个后再试。"
            }
        }
    }
}

function Invoke-CacheBlock {
    # 先做完整预检：任何已有重解析点目标不符都会在修改文件/ACL 前中止。
    Assert-RedirectLinksMatch
    Assert-NoMergeConflicts

    # 1. 创建外部重定向根目录
    New-Item -ItemType Directory -Path $redirectRoot -Force | Out-Null

    # 2. 逐个重定向子目录
    foreach ($name in $subDirs) {
        $src = Join-Path $cacheDir $name
        $dst = Join-Path $redirectRoot $name

        $item = Get-EntryItem $src
        if ($item) {
            if (Test-IsReparsePoint $item) {
                # 预检已确认该链接确实指向预期 $dst；目标目录若被删则补建，保持幂等。
                if (-not (Test-DirectoryPath $dst)) {
                    New-Item -ItemType Directory -Path $dst -Force | Out-Null
                }
                Write-Host "已重定向: $name"
                continue
            }

            if (-not (Get-EntryItem $dst)) {
                Move-Item -LiteralPath $src -Destination $dst -Force
                Write-Host "已移动: $name -> $dst"
            } else {
                # 外部已存在：将原目录内容合并到外部，避免数据丢失
                Get-ChildItem -LiteralPath $src -Force | ForEach-Object {
                    Move-Item -LiteralPath $_.FullName -Destination $dst -Force
                }
                $remaining = @(Get-ChildItem -LiteralPath $src -Force -ErrorAction SilentlyContinue)
                if ($remaining.Count -eq 0) {
                    Remove-Item -LiteralPath $src -Force
                    Write-Host "外部已存在，已合并原目录内容: $name"
                } else {
                    Write-Warning "目录 $name 合并后仍有 $($remaining.Count) 项无法移动，跳过该目录的重定向。"
                    continue
                }
            }
        }

        if (-not (Get-EntryItem $src)) {
            New-Item -ItemType Directory -Path $dst -Force | Out-Null
            New-DirectoryJunction -LinkPath $src -TargetPath $dst
            Write-Host "已创建 junction: $name"
        }
    }

    # 3. 拒绝当前用户对 cache 目录写入/创建/删除子项
    Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/deny', "$user`:(WD,AD,DC)") | Out-Null
    Write-Host "已禁止 cache 目录写入。"
    Write-Host "更新下载已被阻止。重定向数据保存在: $redirectRoot"
}

function Invoke-CacheUnblock {
    # 预检同样适用于 Unblock：未知/目标不符的链接不会被删除或当作已重定向。
    Assert-RedirectLinksMatch

    # 1. 移除 cache 的拒绝 ACL，并恢复当前用户完全控制，避免目录被锁死
    Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/remove:d', $user) 2>$null | Out-Null
    Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/grant', "$user`:(OI)(CI)F") 2>$null | Out-Null
    Write-Host "已移除 cache 目录写入限制并恢复完全控制。"

    # 2. 删除 junction 并把外部目录移回
    foreach ($name in $subDirs) {
        $src = Join-Path $cacheDir $name
        $dst = Join-Path $redirectRoot $name

        $item = Get-EntryItem $src
        if ($item -and (Test-IsReparsePoint $item)) {
            Remove-ReparsePointSafely -LinkPath $src -ExpectedTarget $dst
            Write-Host "已删除 junction: $name"
        }

        if (-not (Get-EntryItem $src) -and (Test-DirectoryPath $dst)) {
            Move-Item -LiteralPath $dst -Destination $src -Force
            Write-Host "已移回: $name"
        }
        if (-not (Get-EntryItem $src)) {
            New-Item -ItemType Directory -Path $src -Force | Out-Null
        }
    }

    Write-Host "已恢复下载功能。"
}

try {
    if (-not (Test-IsAdministrator)) {
        throw '需要以管理员身份运行本脚本。'
    }

    if (-not (Test-Path -LiteralPath $cacheDir -PathType Container)) {
        throw "未找到 cache 目录: $cacheDir"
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
