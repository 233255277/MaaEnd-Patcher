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
    $output = & $FilePath @Arguments 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw "$FilePath 执行失败: $output"
    }
    return $output
}

if (-not (Test-IsAdministrator)) {
    Write-Error '需要以管理员身份运行本脚本。'
    exit 1
}

if (-not (Test-Path -LiteralPath $cacheDir)) {
    Write-Error "未找到 cache 目录: $cacheDir"
    exit 1
}

$user = whoami

if ($Action -eq 'Block') {
    # 1. 创建外部重定向根目录
    New-Item -ItemType Directory -Path $redirectRoot -Force | Out-Null

    # 2. 逐个重定向子目录
    foreach ($name in $subDirs) {
        $src = Join-Path $cacheDir $name
        $dst = Join-Path $redirectRoot $name

        if (Test-Path -LiteralPath $src) {
            $item = Get-Item -LiteralPath $src -Force
            $isJunction = $item.Attributes -band [IO.FileAttributes]::ReparsePoint
            if ($isJunction) {
                Write-Host "已重定向: $name"
                continue
            }

            if (-not (Test-Path -LiteralPath $dst)) {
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

        if (-not (Test-Path -LiteralPath $src)) {
            New-Item -ItemType Directory -Path $dst -Force | Out-Null
            Invoke-Native -FilePath 'cmd.exe' -Arguments @('/c', 'mklink', '/J', $src, $dst) | Out-Null
            Write-Host "已创建 junction: $name"
        }
    }

    # 3. 拒绝当前用户对 cache 目录写入/创建/删除子项
    Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/deny', "$user`:(WD,AD,DC)") | Out-Null
    Write-Host "已禁止 cache 目录写入。"
    Write-Host "更新下载已被阻止。重定向数据保存在: $redirectRoot"
}
elseif ($Action -eq 'Unblock') {
    # 1. 移除 cache 的拒绝 ACL，并恢复当前用户完全控制，避免目录被锁死
    Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/remove:d', $user) 2>$null | Out-Null
    Invoke-Native -FilePath 'icacls.exe' -Arguments @($cacheDir, '/grant', "$user`:(OI)(CI)F") 2>$null | Out-Null
    Write-Host "已移除 cache 目录写入限制并恢复完全控制。"

    # 2. 删除 junction 并把外部目录移回
    foreach ($name in $subDirs) {
        $src = Join-Path $cacheDir $name
        $dst = Join-Path $redirectRoot $name

        if (Test-Path -LiteralPath $src) {
            $item = Get-Item -LiteralPath $src -Force
            $isJunction = $item.Attributes -band [IO.FileAttributes]::ReparsePoint
            if ($isJunction) {
                Invoke-Native -FilePath 'cmd.exe' -Arguments @('/c', 'rmdir', $src) | Out-Null
                Write-Host "已删除 junction: $name"
            }
        }

        if (-not (Test-Path -LiteralPath $src) -and (Test-Path -LiteralPath $dst)) {
            Move-Item -LiteralPath $dst -Destination $src -Force
            Write-Host "已移回: $name"
        }
    }

    Write-Host "已恢复下载功能。"
}
