# MaaEnd-Patcher Node.js 运行时依赖安装脚本
# 用法:
#   powershell -NoProfile -ExecutionPolicy Bypass -File runtime\MaaEndInstallNode.ps1 -ToolRoot <工具根> -Mode Auto
#
# 模式:
#   Auto      runtime\node.exe 存在且可运行 -> Bundled；缺失或损坏 -> Download（修复/安装官方版本）
#   Bundled   完整包：把内置 Node.js 复制到当前用户全局目录并加入用户 PATH
#   Download  精简包：从 Node.js 官方站点 nodejs.org 下载固定版本 win-x64 zip，
#             用官方 SHASUMS256.txt 校验 SHA-256、检查 Authenticode 签名与版本后，
#             安装到本工具 runtime 与当前用户全局目录，并加入用户 PATH
#
# 安全说明:
# - 只从 https://nodejs.org/dist/<固定版本>/ 下载，SHA-256 同时对比官方 SHASUMS256.txt
#   与脚本内置固定值（v26.15.1），再检查数字签名和实际 --version；
# - 只安装 node.exe（本工具仅需要 Node.js 运行时，不安装 npm/npx 或其它包）；
# - 只修改当前用户 PATH（HKCU\Environment），保留原始注册表类型（REG_EXPAND_SZ/REG_SZ）与 %变量%，
#   不修改系统级 PATH、不需要管理员；
# - -GlobalDir / -NoPathUpdate / -UserPathRegistryKey / -ZipPath / -ShaSumsPath 仅用于测试或自定义位置，正常 GUI 使用默认值。
param(
    [string]$ToolRoot = '',
    [ValidateSet('Auto', 'Bundled', 'Download')]
    [string]$Mode = 'Auto',
    [string]$NodeVersion = 'v26.15.1',
    [string]$GlobalDir = '',
    [switch]$NoPathUpdate,
    [string]$ZipPath = '',
    [string]$ShaSumsPath = '',
    [string]$UserPathRegistryKey = 'Environment'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$script:PinVersion = 'v26.15.1'
$script:PinZipSha256 = 'd2547f11d5f9b9d227c73ae32ce7c47ea9acfdf1fe77421268909c5e0c37de1e'
$script:PinNodeExeSha256 = 'b1ace379282a421fdd144e7b4b6870bec23daba268f8919e3405b307d7c5500e'

function Get-NodeVersion {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $out = & $Path --version 2>$null
        $code = $LASTEXITCODE
        if ($code -ne 0 -or -not $out) { return $null }
        return ([string]($out | Select-Object -First 1)).Trim()
    } catch {
        return $null
    } finally {
        $ErrorActionPreference = $previous
    }
}

function Get-TrustedNodeInfo {
    # 只有官方 v26.15.1 的 node.exe（固定 SHA-256 + Authenticode Valid + --version）才允许被全局安装。
    # 这样即使 -ToolRoot 指向任意目录，Bundled 模式也不会把伪造/旧版/未签名 exe 写入用户 PATH。
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @{ Valid = $false; Reason = '文件不存在' } }
    # 先比对固定 SHA-256，再执行/检查签名：损坏或被替换的 node.exe 不会被运行，
    # 避免 Windows 对无效 exe 弹出“打开文件 - 安全警告”阻塞自动化/安装流程。
    $sha = (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
    if ($sha -ne $script:PinNodeExeSha256) { return @{ Valid = $false; Reason = 'SHA-256 与官方 v26.15.1 node.exe 不符' } }
    $version = Get-NodeVersion $Path
    if (-not $version) { return @{ Valid = $false; Reason = '无法运行或版本未知' } }
    if ($version -cne $script:PinVersion) { return @{ Valid = $false; Reason = "版本不符（$version，期望 $($script:PinVersion)）" } }
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid') { return @{ Valid = $false; Reason = "Authenticode 签名无效（$($signature.Status)）" } }
    return @{ Valid = $true; Version = $version; Sha256 = $sha }
}

function Install-NodeExe {
    param([string]$Source, [string]$DestDir)
    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) {
        throw "找不到 Node.js 可执行文件：$Source"
    }
    if (Test-Path -LiteralPath $DestDir -PathType Leaf) {
        throw "安装目录不是文件夹：$DestDir（请先移走同名文件或改用其它安装位置）"
    }
    if (-not (Test-Path -LiteralPath $DestDir -PathType Container)) {
        New-Item -ItemType Directory -Path $DestDir -Force | Out-Null
    }
    $dest = Join-Path $DestDir 'node.exe'
    $tmp = Join-Path $DestDir ("node.exe.tmp-" + [guid]::NewGuid().ToString('N'))
    $backup = $null
    if (Test-Path -LiteralPath $dest -PathType Leaf) {
        $backup = Join-Path $DestDir ("node.exe.bak-" + [guid]::NewGuid().ToString('N'))
        Copy-Item -LiteralPath $dest -Destination $backup -Force
    }
    try {
        Copy-Item -LiteralPath $Source -Destination $tmp -Force
        Move-Item -LiteralPath $tmp -Destination $dest -Force
        $version = Get-NodeVersion $dest
        if (-not $version) { throw "安装后的 Node.js 无法运行：$dest" }
        if ($backup -and (Test-Path -LiteralPath $backup)) { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue; $backup = $null }
        return @{ Path = $dest; Version = $version }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        if ($backup -and (Test-Path -LiteralPath $backup)) {
            try { Copy-Item -LiteralPath $backup -Destination $dest -Force } catch { }
        }
        throw "写入 $dest 失败（可能 node.exe 正在运行或被占用）：$($_.Exception.Message)"
    } finally {
        if ($backup -and (Test-Path -LiteralPath $backup)) { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue }
    }
}

function Add-UserPathEntry {
    param([string]$Dir)
    $normalized = ([IO.Path]::GetFullPath($Dir)).TrimEnd('\')
    $currentProcess = [Environment]::GetEnvironmentVariable('Path', 'Process')
    if (-not $currentProcess) {
        $env:Path = $normalized
    } elseif (($currentProcess -split ';') -notcontains $normalized) {
        $env:Path = (($currentProcess.TrimEnd(';')) + ';' + $normalized).TrimStart(';')
    }
    if ($NoPathUpdate) { return $false }
    # 直接读写 HKCU 注册表并保留原始值类型，避免 [Environment]::SetEnvironmentVariable 把
    # REG_EXPAND_SZ 退化为 REG_SZ（用户 PATH 中若有 %USERPROFILE% 等变量会被破坏）。
    $regKeyPath = $UserPathRegistryKey.Trim().Trim('\')
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($regKeyPath, $true)
    $valueKind = [Microsoft.Win32.RegistryValueKind]::ExpandString
    $userPath = ''
    if ($key) {
        try {
            if (@($key.GetValueNames()) -contains 'Path') {
                $valueKind = $key.GetValueKind('Path')
                $userPath = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            } else {
                $valueKind = [Microsoft.Win32.RegistryValueKind]::ExpandString
            }
        } finally { $key.Close() }
    } else {
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($regKeyPath)
        if (-not $key) { throw "无法打开或创建用户环境注册表键：HKCU\$regKeyPath" }
        $key.Close()
    }
    $parts = @()
    if ($userPath) { $parts = @($userPath -split ';' | Where-Object { $_ -and $_.Trim() }) }
    $exists = $false
    foreach ($part in $parts) {
        try {
            if (([IO.Path]::GetFullPath($part.Trim().Trim('"'))).TrimEnd('\') -ieq $normalized) { $exists = $true; break }
        } catch {
            if ($part.Trim().Trim('"').TrimEnd('\') -ieq $normalized) { $exists = $true; break }
        }
    }
    if (-not $exists) {
        $parts += $normalized
        $newValue = ($parts -join ';')
        $writeKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($regKeyPath, $true)
        if (-not $writeKey) { throw "无法打开用户环境注册表键：HKCU\$regKeyPath" }
        try {
            $writeKey.SetValue('Path', $newValue, $valueKind)
        } finally { $writeKey.Close() }
        return $true
    }
    return $false
}

function Get-OfficialShaForVersion {
    param([string]$Version, [string]$LocalShaSumsPath)
    if ($LocalShaSumsPath) {
        if (-not (Test-Path -LiteralPath $LocalShaSumsPath -PathType Leaf)) { throw "找不到本地校验文件：$LocalShaSumsPath" }
        $text = Get-Content -LiteralPath $LocalShaSumsPath -Raw -Encoding UTF8
    } else {
        $shaUrl = "https://nodejs.org/dist/$Version/SHASUMS256.txt"
        $text = $null
        if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
            $prev = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $text = (& curl.exe -sS -L --fail --retry 3 --connect-timeout 20 --max-time 90 $shaUrl) -join "`n"
                if ($LASTEXITCODE -ne 0 -or -not $text) { $text = $null }
            } finally { $ErrorActionPreference = $prev }
        }
        if (-not $text) {
            $text = (Invoke-WebRequest -Uri $shaUrl -UseBasicParsing -TimeoutSec 90).Content
        }
    }
    $expectedName = "node-$Version-win-x64.zip"
    $line = @($text -split "`r?`n" | Where-Object { $_ -match ("\s+" + [regex]::Escape($expectedName) + "$") } | Select-Object -First 1)
    if (-not $line -or -not $line[0]) { throw "官方 SHASUMS256.txt 中未找到 $expectedName" }
    $hash = (($line[0].Trim() -split '\s+')[0]).ToLowerInvariant()
    if ($hash -notmatch '^[0-9a-f]{64}$') { throw "官方 SHASUMS256.txt 中的哈希格式无效：$hash" }
    return $hash
}

function Get-OfficialZip {
    param([string]$Version, [string]$DestZip)
    if ($ZipPath) {
        if (-not (Test-Path -LiteralPath $ZipPath -PathType Leaf)) { throw "找不到本地 Node.js 包：$ZipPath" }
        Copy-Item -LiteralPath $ZipPath -Destination $DestZip -Force
        return
    }
    $url = "https://nodejs.org/dist/$Version/node-$Version-win-x64.zip"
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & curl.exe -sS -L --fail --retry 4 --retry-delay 2 --connect-timeout 20 --max-time 900 -o $DestZip $url | Out-Null
            $code = $LASTEXITCODE
        } finally { $ErrorActionPreference = $prev }
        if ($code -ne 0) { throw "下载 Node.js 官方包失败（curl 退出码 $code）；请检查网络后重试。" }
    } else {
        Invoke-WebRequest -Uri $url -OutFile $DestZip -UseBasicParsing -TimeoutSec 900
    }
}

$tmpDir = $null
try {
    if (-not $ToolRoot) {
        if ($PSScriptRoot -and ((Split-Path -Leaf $PSScriptRoot) -ieq 'runtime')) {
            $ToolRoot = Split-Path -Parent $PSScriptRoot
        } elseif ($PSScriptRoot) {
            $ToolRoot = $PSScriptRoot
        } else {
            $ToolRoot = (Get-Location).Path
        }
    }
    $toolRootFull = [IO.Path]::GetFullPath($ToolRoot)
    $runtimeDir = Join-Path $toolRootFull 'runtime'
    $bundledNode = Join-Path $runtimeDir 'node.exe'
    if (-not $GlobalDir) { $GlobalDir = Join-Path $env:LOCALAPPDATA 'Programs\nodejs' }
    $globalDirFull = [IO.Path]::GetFullPath($GlobalDir)

    $NodeVersion = $NodeVersion.Trim()
    if ($NodeVersion -cne $script:PinVersion) {
        throw "当前脚本固定校验 $($script:PinVersion)，不支持指定其它版本：$NodeVersion"
    }
    $regKeyPathCheck = $UserPathRegistryKey.Trim().Trim('\')
    if (-not $regKeyPathCheck -or $regKeyPathCheck -match '(^|\\)\.\.(\\|$)' -or $regKeyPathCheck.StartsWith('\') -or $regKeyPathCheck.Contains(':')) {
        throw "无效的用户 PATH 注册表键（应为 HKCU 下的相对键名）：$UserPathRegistryKey"
    }
    $resolvedMode = $Mode
    if ($resolvedMode -eq 'Auto') {
        # 内置 node 必须通过官方 SHA-256/签名/版本校验；损坏或被替换时走官方下载修复。
        $bundledWorks = $false
        if (Test-Path -LiteralPath $bundledNode -PathType Leaf) {
            $trustedBundled = Get-TrustedNodeInfo $bundledNode
            $bundledWorks = [bool]$trustedBundled.Valid
        }
        $resolvedMode = if ($bundledWorks) { 'Bundled' } else { 'Download' }
    }

    if ($resolvedMode -eq 'Bundled') {
        $trustedBundled = Get-TrustedNodeInfo $bundledNode
        if (-not $trustedBundled.Valid) {
            throw "完整包内置 Node.js 校验失败（$($trustedBundled.Reason)）：$bundledNode；请重新解压完整包，或改用官方下载修复。"
        }
        $installed = Install-NodeExe -Source $bundledNode -DestDir $globalDirFull
        $pathAdded = Add-UserPathEntry -Dir $globalDirFull
        Write-Output "Node.js 全局安装完成：$($installed.Version)"
        Write-Output "来源：完整包内置 runtime\node.exe"
        Write-Output "全局位置：$($installed.Path)"
        if ($NoPathUpdate) {
            Write-Output '已加入当前进程 PATH（测试模式 -NoPathUpdate：未写入当前用户 PATH）。'
        } elseif ($pathAdded) {
            Write-Output '已加入当前用户 PATH（重新打开终端后可运行 node）。'
        } else {
            Write-Output '当前用户 PATH 中已包含该目录（未重复添加）。'
        }
        exit 0
    }

    # Download 模式：官方下载 + 官方 SHA-256 + 签名 + 版本校验后安装
    Write-Output "正在从 Node.js 官方渠道获取 $NodeVersion（win-x64）..."
    $tmpDir = Join-Path ([IO.Path]::GetTempPath()) ('maaend-node-install-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
    $zip = Join-Path $tmpDir "node-$NodeVersion-win-x64.zip"
    $officialSha = Get-OfficialShaForVersion -Version $NodeVersion -LocalShaSumsPath $ShaSumsPath
    if ($officialSha -ne $script:PinZipSha256) {
        throw "官方校验值与脚本固定值不一致，已中止安装（脚本固定 $($script:PinZipSha256)，官方 $officialSha）。请确认脚本来源可信并更新脚本后再试。"
    }
    Get-OfficialZip -Version $NodeVersion -DestZip $zip
    $actualSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash.ToLowerInvariant()
    if ($actualSha -ne $script:PinZipSha256) {
        throw "Node.js 官方包 SHA-256 校验失败（期望 $($script:PinZipSha256)，实际 $actualSha），已中止安装。"
    }
    # 只从官方 zip 中提取 node.exe，避免解压整个 npm/node_modules 耗时很久。
    $extractDir = Join-Path $tmpDir 'extract'
    New-Item -ItemType Directory -Path $extractDir -Force | Out-Null
    $sourceNode = Join-Path $extractDir 'node.exe'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($zip)
    try {
        $entryName = "node-$NodeVersion-win-x64/node.exe"
        $entry = @($archive.Entries | Where-Object { $_.FullName -eq $entryName }) | Select-Object -First 1
        if (-not $entry) { throw "官方压缩包内未找到 $entryName" }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $sourceNode, $true)
    } finally {
        $archive.Dispose()
    }
    $trustedDownload = Get-TrustedNodeInfo $sourceNode
    if (-not $trustedDownload.Valid) {
        throw "下载的 Node.js 官方文件校验失败（$($trustedDownload.Reason)），已中止安装。"
    }

    if (-not (Test-Path -LiteralPath $runtimeDir -PathType Container)) { New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null }
    $runtimeInstalled = Install-NodeExe -Source $sourceNode -DestDir $runtimeDir
    $globalInstalled = Install-NodeExe -Source $sourceNode -DestDir $globalDirFull
    $pathAdded = Add-UserPathEntry -Dir $globalDirFull

    Write-Output "已从 Node.js 官方渠道下载并校验 $NodeVersion（官方 SHA-256 匹配、签名有效）。"
    Write-Output "工具 runtime：$($runtimeInstalled.Path)"
    Write-Output "全局位置：$($globalInstalled.Path)"
    if ($NoPathUpdate) {
        Write-Output '已加入当前进程 PATH（测试模式 -NoPathUpdate：未写入当前用户 PATH）。'
    } elseif ($pathAdded) {
        Write-Output '已加入当前用户 PATH（重新打开终端后可运行 node）。'
    } else {
        Write-Output '当前用户 PATH 中已包含该目录（未重复添加）。'
    }
    exit 0
} catch {
    [Console]::Error.WriteLine('错误: ' + $_.Exception.Message)
    exit 1
} finally {
    if ($tmpDir -and (Test-Path -LiteralPath $tmpDir)) {
        try { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
