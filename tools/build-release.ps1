param(
    [string]$OutputDir = '',
    [string]$Version = 'v0.2.5'
)
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
if (-not $OutputDir) { $OutputDir = Split-Path -Parent $projectRoot }
$OutputDir = [IO.Path]::GetFullPath($OutputDir)

# 1. 编译无控制台 GUI 启动器
$cscCandidates = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw '找不到 .NET Framework C# 编译器（csc.exe）。' }
$launcherSource = Join-Path $projectRoot 'runtime\launcher.cs'
$launcherExe = Join-Path $projectRoot 'MaaEndPatcherGUI.exe'
& $csc /nologo /target:winexe /optimize+ /r:System.Windows.Forms.dll "/out:$launcherExe" $launcherSource
if ($LASTEXITCODE -ne 0) { throw "启动器编译失败（exit $LASTEXITCODE）。" }

# 2. 用随包 Node.js 运行完整测试
$node = Join-Path $projectRoot 'runtime\node.exe'
if (-not (Test-Path -LiteralPath $node)) { throw '未找到 runtime\node.exe。' }
Push-Location -LiteralPath $projectRoot
try {
    & $node 'tests\patcher.test.js'
    if ($LASTEXITCODE -ne 0) { throw 'patcher.test.js 测试失败。' }
    & $node --test 'tests\locale-i18n.test.js'
    if ($LASTEXITCODE -ne 0) { throw 'locale-i18n.test.js 测试失败。' }
    & $node 'tests\update-check.test.js'
    if ($LASTEXITCODE -ne 0) { throw 'update-check.test.js 测试失败。' }
    & $node --test 'tests\adversarial-qa.test.js'
    if ($LASTEXITCODE -ne 0) { throw 'adversarial-qa.test.js 测试失败。' }
    & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File 'tests\gui-settings.test.ps1'
    if ($LASTEXITCODE -ne 0) { throw 'gui-settings.test.ps1 测试失败。' }
} finally {
    Pop-Location
}

# 3. 组装并压缩发布包（不含 tests、README、根目录 LICENSE 与开发脚本）
$stage = Join-Path ([IO.Path]::GetTempPath()) ('MaaEnd-Patcher-stage-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path (Join-Path $stage 'runtime') -Force | Out-Null
    foreach ($name in @('maaend-patcher.js', 'maaend-check-update.js', 'MaaEndPatcherGUI.exe', 'MaaEnd-Patcher-LICENSE.txt', '使用说明.txt')) {
        Copy-Item -LiteralPath (Join-Path $projectRoot $name) -Destination (Join-Path $stage $name) -Force
    }
    foreach ($name in @('node.exe', 'LICENSE', 'README.txt', 'launch-gui.vbs', 'MaaEndPatcherGUI.dat', 'MaaEndCacheBlock.ps1')) {
        Copy-Item -LiteralPath (Join-Path $projectRoot "runtime\$name") -Destination (Join-Path $stage "runtime\$name") -Force
    }
    $outZip = Join-Path $OutputDir "MaaEnd-Patcher-$Version.zip"
    if (Test-Path -LiteralPath $outZip) { Remove-Item -LiteralPath $outZip -Force }
    if (-not (Test-Path -LiteralPath $OutputDir)) { New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null }
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $outZip -CompressionLevel Optimal

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($outZip)
    try {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
    } finally {
        $zip.Dispose()
    }
    $forbidden = @($names | Where-Object { $_ -match '(^|\\)tests(\\|$)|^README\.md$|^LICENSE$|^tools\\|MaaEndPatcherGUI\.cmd$|MaaEndPatcherGUI\.ps1$|MaaEndPatcherGUI\.vbs$|launcher\.cs$' })
    if ($forbidden.Count -gt 0) { throw "发布包包含不应分发的文件：$($forbidden -join ', ')" }
    if ($names -notcontains 'MaaEndPatcherGUI.exe' -or $names -notcontains 'runtime\node.exe') {
        throw '发布包缺少必要入口或内置 Node.js。'
    }
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $outZip).Hash
    Write-Output "Release: $outZip"
    Write-Output ("Entries: {0}; Size: {1} bytes" -f $names.Count, (Get-Item -LiteralPath $outZip).Length)
    Write-Output "SHA256: $hash"
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
