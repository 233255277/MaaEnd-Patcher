$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$dat = Join-Path $projectRoot 'runtime\MaaEndPatcherGUI.dat'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($dat, [ref]$tokens, [ref]$errors)
if ($errors.Count -gt 0) { throw "GUI script parse errors: $($errors.Count)" }

$names = @(
    'Normalize-RootPath', 'Get-PatcherSettingsPath', 'Read-PatcherSettings', 'Write-PatcherSettings',
    'Get-SavedRootInfo', 'Save-RootPath', 'Test-DirectoryPath', 'Test-FilePath', 'Find-InterfacePath',
    'Get-JsonFile', 'Get-ProjectNameForRoot', 'ConvertTo-ObfuscatedSecret', 'ConvertFrom-ObfuscatedSecret',
    'Get-MxuConfigFileForRoot', 'Get-CdkForRoot', 'Save-CdkForRoot', 'Clear-StoredCdkForRoot'
)
foreach ($name in $names) {
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    if (-not $fn) { throw "Missing GUI function: $name" }
    Invoke-Expression $fn.Extent.Text
}

$originalLocalAppData = $env:LOCALAPPDATA
$originalAppData = $env:APPDATA
$tmp = Join-Path $env:TEMP ('maaend-gui-settings-test-' + [guid]::NewGuid().ToString('N'))
$root = Join-Path $tmp 'MaaEnd'
try {
    New-Item -ItemType Directory -Path (Join-Path $root 'config') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $root 'interface.json'), '{"name":"MaaEnd","version":"v3.6.0-beta.5"}', (New-Object System.Text.UTF8Encoding($false)))
    $env:LOCALAPPDATA = Join-Path $tmp 'LocalAppData'
    $env:APPDATA = Join-Path $tmp 'AppData'
    $script:ToolRoot = $projectRoot
    $script:LastSavedRoot = $null

    if (-not (Save-RootPath -Root $root)) { throw 'Save-RootPath failed' }
    $info = Get-SavedRootInfo
    if ($info.Path -ne $root) { throw "Saved root mismatch: $($info.Path)" }
    $settingsPath = Get-PatcherSettingsPath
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
        (New-Object System.Text.UTF8Encoding($false))
    )
    $cdk = Get-CdkForRoot -Root $root
    if ($cdk.Source -ne 'mxu' -or $cdk.Cdk -ne 'TEST-CDK-123') { throw 'Official MXU CDK was not preferred/decrypted' }

    [void](Clear-StoredCdkForRoot)
    $after = Read-PatcherSettings
    if ($after.ContainsKey('mirrorChyanCdkEncrypted')) { throw 'CDK was not cleared from settings' }
    if ($after['lastRoot'] -ne $root) { throw 'lastRoot was lost when clearing CDK' }
    Remove-Item -LiteralPath (Join-Path $root 'config\mxu-MaaEnd.json') -Force
    $cdk = Get-CdkForRoot -Root $root
    if ($cdk.Cdk) { throw 'CDK was still returned after clearing both sources' }
    Write-Output '[OK] GUI settings: lastRoot round-trip and official-compatible CDK storage'
} finally {
    if ($null -eq $originalLocalAppData) { Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue } else { $env:LOCALAPPDATA = $originalLocalAppData }
    if ($null -eq $originalAppData) { Remove-Item Env:APPDATA -ErrorAction SilentlyContinue } else { $env:APPDATA = $originalAppData }
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
