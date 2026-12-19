'use strict';

/**
 * MaaEnd-Patcher 对抗性 QA 测试（独立于现有测试套件）
 *
 * 范围：
 *  - 同名备份 20 份上限与“恢复原值”交互（connect-delay / hotkey / teleport / interface 版本）
 *  - 版本元数据 officialFingerprint 与版本切换、官方同号/异号更新、备份清理、update-check 的交互
 *  - locale 多语言注入/清理与备份上限、只读、混合语言、工具命名空间键冲突
 *  - GUI ConnectDelayApplied / one-click hasApplied 的边界（从 runtime/MaaEndPatcherGUI.dat 的 AST
 *    提取纯函数做无窗口测试，不加载 WinForms、不启动 GUI）
 *  - CLI 重复/冲突/help 组合、备份失败中止、恢复部分失败后的重试、损坏配置/meta 容错
 *
 * 约束：只读写系统 TEMP 下的临时 fixture；不触碰真实 MaaEnd 安装；不启动任何 GUI/MaaEnd/MXU 进程；
 *       不修改核心/GUI/现有测试。
 *
 * 运行：node --test tests/adversarial-qa.test.js
 *
 * 本文件首轮在 v0.2.4（core 7C786227…）上发现并报告了 BUG-1..BUG-6（各用例名与注释保留编号/最小复现）；
 * root 修复后这些用例已全部转为普通回归断言，不再使用 todo。修复点：
 *  BUG-1 revertTeleport 跳过与当前内容相同的补丁态备份；失败重试可还原
 *  BUG-2 isLocalHotkeyPatchedByUs 识别原始配置缺 settings/hotkeys 的备份（restore 撤销/移除工具写入的 hotkeys）
 *  BUG-3 getValidVersionMeta 指纹校验（apply/switch/restore 不沿用失效 meta；官方同号/变版本/preview 均不回退）
 *  BUG-4 interface-revert 失败时 cleanupRestoreArtifacts 保留版本 meta，重试可恢复最初版本
 *  BUG-5 revertInterface 兜底改用最早的非禁用备份（原始快照）
 *  BUG-6 --help/-h//? 在任意位置优先返回帮助，忽略其它参数/冲突
 * 已记录的残余风险见文件末尾“残余风险”说明与各用例注释（不作为失败断言）。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const patcherModule = require('../maaend-patcher.js');
const updateCheck = require('../maaend-check-update.js');
const { runCli, Patcher } = patcherModule;

const PROJECT_ROOT = path.resolve(__dirname, '..');
const GUI_DAT = path.join(PROJECT_ROOT, 'runtime', 'MaaEndPatcherGUI.dat');
const IS_WIN = process.platform === 'win32';
const TOOL_VERSION = 'v0.2.4 工作区';

// ---------------------------------------------------------------------------
// 基础辅助
// ---------------------------------------------------------------------------

function writeJson(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify(data, null, 4) + '\n', 'utf8');
}

function readJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function readText(file) {
  return fs.readFileSync(file, 'utf8');
}

function makeLogger() {
  const lines = [];
  const push = (...args) => lines.push(args.join(' '));
  return { lines, info: push, warn: push, error: push };
}

function run(root, argv) {
  const logger = makeLogger();
  const code = runCli([root, ...argv], { logger, toolRoot: root });
  return { code, log: logger.lines.join('\n') };
}

function runOk(root, argv) {
  const result = run(root, argv);
  assert.equal(result.code, 0, `命令 ${argv.join(' ')} 应返回 0，日志:\n${result.log}`);
  return result;
}

function makeWritableRecursive(target) {
  let stat;
  try {
    stat = fs.lstatSync(target);
  } catch (_) {
    return;
  }
  try {
    if (stat.isSymbolicLink()) return;
    if (stat.isDirectory()) {
      for (const name of fs.readdirSync(target)) makeWritableRecursive(path.join(target, name));
      fs.chmodSync(target, 0o777);
    } else {
      fs.chmodSync(target, 0o666);
    }
  } catch (_) {
    // 清理时尽力恢复权限，忽略失败
  }
}

function tmpRoot(t, prefix) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), `maaend-adv-qa-${prefix}-`));
  t.after(() => {
    try {
      makeWritableRecursive(dir);
    } catch (_) {
      // ignore
    }
    fs.rmSync(dir, { recursive: true, force: true });
  });
  return dir;
}

function baseInterface(version = 'v3.6.0-beta.3', extra = {}) {
  return {
    interface_version: 2,
    name: 'MaaEnd',
    version,
    controller: [
      { name: 'Win32-Front', type: 'Win32', win32: { class_regex: 'UnityWndClass', window_regex: 'Endfield' } },
      { name: 'CloudWeb', type: 'Win32', win32: { class_regex: '^MaaEnd\\.CloudShell$', window_regex: '^MaaEnd CloudShell' } },
    ],
    task: [],
    import: [],
    ...extra,
  };
}

function writeBaseInterface(root, version = 'v3.6.0-beta.3', extra = {}) {
  const file = path.join(root, 'interface.json');
  writeJson(file, baseInterface(version, extra));
  return file;
}

function configFile(root) {
  return path.join(root, 'config', 'mxu-MaaEnd.json');
}

function metaFile(root) {
  return path.join(root, 'cache', 'maaend-patcher-version.json');
}

function backupDir(root) {
  return path.join(root, 'cache', 'maaend-patcher-backup');
}

function listBackupFiles(root, basename) {
  const dir = backupDir(root);
  if (!fs.existsSync(dir)) return [];
  return fs
    .readdirSync(dir)
    .map((name) => {
      const m = /^(\d+)-(.+)$/.exec(name);
      if (!m || m[2] !== basename) return null;
      return { name, file: path.join(dir, name), timestamp: Number(m[1]) };
    })
    .filter(Boolean)
    .sort((a, b) => a.timestamp - b.timestamp || a.name.localeCompare(b.name));
}

function backupContents(root, basename) {
  return listBackupFiles(root, basename).map((entry) => readText(entry.file));
}

function writeRawBackup(root, name, content) {
  const dir = backupDir(root);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, name), content, 'utf8');
}

function makePatcher(root) {
  return new Patcher(root, { logger: makeLogger() });
}

/** 模拟官方发布并整体覆盖 interface.json（保留 version，改写/新增官方内容）。 */
function simulateOfficialInterfaceUpdate(root, version, fields = {}) {
  const file = path.join(root, 'interface.json');
  const data = readJson(file);
  data.version = version;
  Object.assign(data, fields);
  writeJson(file, data);
}

/** 最小 teleport 夹具：未补丁的 ItemTransfer + nodes（保留原生字段用于校验不丢内容）。 */
function createTeleportFixture(root) {
  writeBaseInterface(root);
  const itemFile = path.join(root, 'tasks', 'ItemTransfer.json');
  const nodeFile = path.join(root, 'resource', 'pipeline', 'nodes.json');
  const originalItem = {
    task: [{ name: 'ItemTransfer', entry: 'ItemTransfer', option: ['WhatToTransfer'] }],
    option: { WhatToTransfer: { type: 'select', cases: [{ name: 'All' }] } },
    nativeField: 'keep-me',
  };
  const originalNodes = {
    ItemTransfer: { next: ['ItemTransferStart', 'ItemTransferAfterStart'], desc: 'native' },
    ItemTransferStart: {},
    ItemTransferAfterStart: {},
    ItemTransferInBackpack: {},
    NativeNode: { next: [] },
  };
  writeJson(itemFile, originalItem);
  writeJson(nodeFile, originalNodes);
  return { itemFile, nodeFile, originalItem, originalNodes };
}

/** 能真实应用 launch-order / legacy-crafting 的最小夹具（用于注入 locale 键、写 imports、改 nodes）。 */
function createLocaleFixture(root, languages) {
  writeBaseInterface(root, 'v3.6.0-beta.3', { languages });
  writeJson(path.join(root, 'tasks', 'Crafting.json'), {
    task: [{ name: 'Crafting', controller: ['Win32-Front'], option: [] }],
  });
  writeJson(path.join(root, 'resource', 'pipeline', 'nodes.json'), {
    Crafting: { next: [] },
    InCrafting: {},
  });
  const originals = {};
  for (const [lang, rel] of Object.entries(languages)) {
    const file = path.join(root, rel);
    writeJson(file, { 'task.Crafting.label': `crafting-${lang}`, 'task.Old': 'keep' });
    originals[lang] = { text: readText(file), rel };
  }
  return originals;
}

/** 能真实应用 launch-order 的最小夹具（PC 预任务 + nodes + controllers）。 */
function createLaunchFixture(root) {
  writeBaseInterface(root);
  writeJson(path.join(root, 'tasks', 'pretasks', 'LaunchGamePC.json'), {
    pretask: { name: 'LaunchGamePC', controller: ['Win32-Front'], option: [] },
  });
  writeJson(path.join(root, 'tasks', 'Crafting.json'), {
    task: [{ name: 'Crafting', controller: ['Win32-Front'], option: [] }],
  });
  writeJson(path.join(root, 'resource', 'pipeline', 'nodes.json'), {});
  return { interfaceFile: path.join(root, 'interface.json') };
}

// ---------------------------------------------------------------------------
// GUI 纯函数无窗口测试（从 dat AST 提取；输出仅 ASCII 布尔/数字，避免控制台编码差异）
// ---------------------------------------------------------------------------

const GUI_STATUS_PS = [
  'param([string]$Manifest, [string]$Dat)',
  "$ErrorActionPreference = 'Stop'",
  '$tokens = $null',
  '$errors = $null',
  '$ast = [System.Management.Automation.Language.Parser]::ParseFile($Dat, [ref]$tokens, [ref]$errors)',
  'if ($errors.Count -gt 0) { throw "GUI dat parse errors: $($errors.Count)" }',
  '$names = @(',
  "    'Test-DirectoryPath', 'Test-FilePath', 'Find-InterfacePath', 'Get-JsonFile',",
  "    'ConvertTo-NormalizedImportPath', 'Test-ImportContains', 'Get-ProjectNameForRoot',",
  "    'Get-MxuConfigFileForRoot', 'Get-ConnectDelayFieldInfo', 'Test-ConnectDelayChangedFromBackup',",
  "    'Test-HasAppliedPatch', 'Get-PatchStatus', 'Get-PatchSummaryDisplay'",
  ')',
  'foreach ($name in $names) {',
  '    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)',
  '    if (-not $fn) { throw "missing GUI function: $name" }',
  '    Invoke-Expression $fn.Extent.Text',
  '}',
  '$parsedRoots = Get-Content -LiteralPath $Manifest -Raw -Encoding UTF8 | ConvertFrom-Json',
  '$roots = @()',
  'foreach ($item in $parsedRoots) { $roots += [string]$item }',
  '$index = 0',
  'foreach ($root in $roots) {',
  '    $s = Get-PatchStatus -Root ([string]$root)',
  '    $summary = Get-PatchSummaryDisplay -Status $s',
  '    [ordered]@{',
  '        idx = $index',
  '        delay = [int]$s.ConnectDelay',
  '        configured = [bool]$s.ConnectDelayConfigured',
  '        applied = [bool]$s.ConnectDelayApplied',
  "        hotkeyApplied = ($s.LocalHotkey -eq '仅前台（已应用）')",
  "        hotkeyNative = ($s.LocalHotkey -eq '仅前台（原生默认）')",
  "        hotkeyGlobal = ($s.LocalHotkey -eq '全局')",
  '        partial = [bool]$s.PartialApplied',
  '        patched = [bool]$s.Patched',
  '        hasApplied = [bool](Test-HasAppliedPatch -Status $s)',
  "        summaryApplied = ($summary.Text -eq '补丁状态：已应用（部分功能）')",
  "        summaryClean = ($summary.Text -eq '补丁状态：尚未应用')",
  '    } | ConvertTo-Json -Compress',
  '    $index++',
  '}',
].join('\n');

let guiScriptCounter = 0;

/** 用 Windows PowerShell 5.1 从 GUI dat 提取无窗口状态函数并批量返回 Get-PatchStatus/Test-HasAppliedPatch 结果。 */
function getGuiStatuses(roots) {
  assert.ok(IS_WIN, 'GUI AST 无窗口测试仅支持 Windows PowerShell 5.1');
  assert.ok(fs.existsSync(GUI_DAT), `缺少 GUI 脚本: ${GUI_DAT}`);
  const tag = `${process.pid}-${++guiScriptCounter}`;
  const script = path.join(os.tmpdir(), `maaend-adv-qa-gui-${tag}.ps1`);
  const manifest = path.join(os.tmpdir(), `maaend-adv-qa-gui-${tag}.json`);
  fs.writeFileSync(script, '\uFEFF' + GUI_STATUS_PS, 'utf8');
  fs.writeFileSync(manifest, JSON.stringify(roots), 'utf8');
  try {
    const result = spawnSync(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script, '-Manifest', manifest, '-Dat', GUI_DAT],
      { encoding: 'utf8', timeout: 60000, windowsHide: true }
    );
    assert.equal(
      result.status,
      0,
      `GUI 无窗口状态脚本失败 (status=${result.status}):\nstdout=${result.stdout}\nstderr=${result.stderr}`
    );
    const text = String(result.stdout || '').replace(/^\uFEFF/, '').trim();
    const rows = text
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter((line) => line.startsWith('{'))
      .map((line) => JSON.parse(line))
      .sort((a, b) => a.idx - b.idx);
    assert.equal(rows.length, roots.length, `GUI 无窗口状态脚本输出条数不匹配: ${text}`);
    return rows;
  } finally {
    for (const file of [script, manifest]) {
      try {
        fs.unlinkSync(file);
      } catch (_) {
        // ignore
      }
    }
  }
}

/** 单个 root 的 GUI 无窗口状态。 */
function getGuiStatus(root) {
  return getGuiStatuses([root])[0];
}

// ===========================================================================
// 一、备份 20 份上限与原始快照保留
// ===========================================================================

test('备份上限：同名 25 份时保留最早原始快照与最新 19 份，只淘汰第二早的中间备份；其它名字不参与', (t) => {
  const root = tmpRoot(t, 'cap-order');
  const patcher = makePatcher(root);
  fs.mkdirSync(backupDir(root), { recursive: true });
  // 干扰项：旧版遗留 before-restore-* 与其它文件名的备份，都不应被计数/删除
  writeRawBackup(root, 'before-restore-20260101000000-source.json', '{"legacy":true}');
  writeRawBackup(root, '1700000000000-other.json', '{"other":true}');

  const source = path.join(root, 'source.json');
  for (let i = 0; i < 25; i++) {
    fs.writeFileSync(source, String(i), 'utf8');
    patcher.backupFile(source);
  }

  const entries = listBackupFiles(root, 'source.json');
  assert.equal(entries.length, 20, '同名备份最多保留 20 份');
  const kept = entries.map((entry) => readText(entry.file));
  // 第 21 份起每次淘汰“第二早”的中间态：最终 = 原始 0 + 最新的 6..24。
  assert.deepEqual(
    kept,
    ['0', ...Array.from({ length: 19 }, (_, index) => String(index + 6))],
    `应只淘汰第二早的中间备份；实际保留: ${kept.join(',')}`
  );
  assert.equal(kept.filter((content) => content === '0').length, 1, '最早原始快照只保留一份');
  assert.equal(readText(patcher.listBackups('source.json')[0].file), '0', 'listBackups 最早项应是原始快照');
  assert.equal(readText(patcher.listBackups('source.json')[19].file), '24', 'listBackups 最新项应是最新备份');
  assert.equal(readText(patcher.findBackup('source.json')), '24', 'findBackup 仍返回最新备份');
  assert.ok(fs.existsSync(path.join(backupDir(root), 'before-restore-20260101000000-source.json')), 'before-restore-* 不得被清理');
  assert.equal(readText(path.join(backupDir(root), '1700000000000-other.json')), '{"other":true}');
  assert.equal(patcher.listBackups('other.json').length, 1);
});

test('备份上限按 basename 分桶：两个同名文件各自 20 份、互不挤占；时间戳递增不覆盖同毫秒备份', (t) => {
  const root = tmpRoot(t, 'cap-bucket');
  const patcher = makePatcher(root);
  const fileA = path.join(root, 'a.json');
  const fileB = path.join(root, 'b.json');
  for (let i = 0; i < 22; i++) {
    fs.writeFileSync(fileA, `a${i}`, 'utf8');
    fs.writeFileSync(fileB, `b${i}`, 'utf8');
    patcher.backupFile(fileA);
    patcher.backupFile(fileB);
  }
  const keptA = backupContents(root, 'a.json');
  const keptB = backupContents(root, 'b.json');
  assert.equal(keptA.length, 20, 'a.json 独立上限 20');
  assert.equal(keptB.length, 20, 'b.json 独立上限 20');
  assert.deepEqual(keptA, ['a0', ...Array.from({ length: 19 }, (_, i) => `a${i + 3}`)]);
  assert.deepEqual(keptB, ['b0', ...Array.from({ length: 19 }, (_, i) => `b${i + 3}`)]);
  // 同毫秒内连续备份依赖“时间戳递增直到不冲突”，不能丢份数
  const names = fs.readdirSync(backupDir(root));
  assert.equal(new Set(names).size, names.length);
});

test('高压备份后恢复原值：connect-delay 12→10、hotkey true→false，25 份同名备份 + 清理后再次 apply/备份/restore', (t) => {
  const root = tmpRoot(t, 'stress-12-true');
  writeBaseInterface(root);
  const file = configFile(root);
  const original = {
    settings: {
      preActionConnectDelaySec: 12,
      hotkeys: { globalEnabled: true, screenshot: 'F8' },
      theme: 'dark',
    },
    instances: [{ id: 'x', name: '日常' }],
  };
  writeJson(file, original);

  runOk(root, ['--connect-delay=10', '--local-hotkey']);
  assert.equal(readJson(file).settings.preActionConnectDelaySec, 10);
  assert.equal(readJson(file).settings.hotkeys.globalEnabled, false);

  const patcher = makePatcher(root);
  for (let i = 0; i < 25; i++) patcher.backupFile(file);
  const backups = listBackupFiles(root, 'mxu-MaaEnd.json');
  assert.equal(backups.length, 20);
  const earliest = readJson(backups[0].file);
  assert.equal(earliest.settings.preActionConnectDelaySec, 12, '最早快照必须保留原始延迟 12');
  assert.equal(earliest.settings.hotkeys.globalEnabled, true, '最早快照必须保留原始快捷键 true');

  runOk(root, ['--restore-all']);
  assert.deepEqual(readJson(file), original, '25 份高压备份后 restore-all 必须完整恢复原始 config');

  // 备份被淘汰过一轮后再次 apply + 再制造备份，再 restore：原始快照仍应保留并恢复
  runOk(root, ['--connect-delay=8']);
  assert.equal(readJson(file).settings.preActionConnectDelaySec, 8);
  for (let i = 0; i < 25; i++) patcher.backupFile(file);
  assert.equal(listBackupFiles(root, 'mxu-MaaEnd.json').length, 20);
  assert.equal(readJson(listBackupFiles(root, 'mxu-MaaEnd.json')[0].file).settings.preActionConnectDelaySec, 12);
  runOk(root, ['--restore-all']);
  assert.deepEqual(readJson(file), original, '清理后的后续 apply/备份/restore 仍必须恢复原始 config');
});

test('高压备份后恢复原值：connect-delay 原值 0、字段缺省、以及 --connect-delay=5 移除覆盖值三条路径', (t) => {
  // A) 原值 0（不能被当成 falsy 跳过）
  {
    const root = tmpRoot(t, 'delay-zero');
    writeBaseInterface(root);
    const file = configFile(root);
    writeJson(file, { settings: { preActionConnectDelaySec: 0, hotkeys: { globalEnabled: true } } });
    runOk(root, ['--connect-delay=10']);
    assert.equal(readJson(file).settings.preActionConnectDelaySec, 10);
    const patcher = makePatcher(root);
    for (let i = 0; i < 25; i++) patcher.backupFile(file);
    runOk(root, ['--restore-all']);
    assert.equal(readJson(file).settings.preActionConnectDelaySec, 0, '原值 0 必须恢复为 0');
    assert.equal(readJson(file).settings.hotkeys.globalEnabled, true);
  }
  // B) 原配置没有该字段：restore 应删除覆盖值，回到默认 5
  {
    const root = tmpRoot(t, 'delay-absent');
    writeBaseInterface(root);
    const file = configFile(root);
    writeJson(file, { settings: { hotkeys: { globalEnabled: true } } });
    runOk(root, ['--connect-delay=10']);
    assert.equal(readJson(file).settings.preActionConnectDelaySec, 10);
    const patcher = makePatcher(root);
    for (let i = 0; i < 25; i++) patcher.backupFile(file);
    runOk(root, ['--restore-all']);
    const after = readJson(file);
    assert.equal(Object.prototype.hasOwnProperty.call(after.settings, 'preActionConnectDelaySec'), false, '原字段缺省时还原应删除覆盖值');
    assert.deepEqual(after, { settings: { hotkeys: { globalEnabled: true } } });
  }
  // C) 原值 12，--connect-delay=5 删除覆盖值；再制造 25 份备份后 restore 应恢复 12（不是默认 5）
  {
    const root = tmpRoot(t, 'delay-default5');
    writeBaseInterface(root);
    const file = configFile(root);
    writeJson(file, { settings: { preActionConnectDelaySec: 12, hotkeys: { globalEnabled: true } } });
    runOk(root, ['--connect-delay=5']);
    assert.equal(Object.prototype.hasOwnProperty.call(readJson(file).settings, 'preActionConnectDelaySec'), false, '值 5 应移除覆盖值');
    const patcher = makePatcher(root);
    for (let i = 0; i < 25; i++) patcher.backupFile(file);
    const restore = runOk(root, ['--restore-all']);
    assert.equal(readJson(file).settings.preActionConnectDelaySec, 12, '原值 12 在应用 5 并高压备份后仍应恢复');
    assert.match(restore.log, /恢复为原备份中的 12 秒/);
  }
});

test('高压备份后 interface 版本恢复：beta.3→stable→debug，25 份补丁态备份，restore-all 仍回 beta.3', (t) => {
  const root = tmpRoot(t, 'stress-version');
  const intf = writeBaseInterface(root);
  runOk(root, ['--version-status=stable']);
  runOk(root, ['--version-status=debug']);
  assert.equal(readJson(intf).version, 'v3.6.0-custom.3');

  const patcher = makePatcher(root);
  for (let i = 0; i < 25; i++) patcher.backupFile(intf);
  const backups = listBackupFiles(root, 'interface.json');
  assert.equal(backups.length, 20);
  assert.equal(readJson(backups[0].file).version, 'v3.6.0-beta.3', '最早 interface 备份应是原始 beta.3');
  assert.equal(readJson(backups[19].file).version, 'v3.6.0-custom.3', '最新备份应是当前补丁态');

  runOk(root, ['--restore-all']);
  assert.equal(readJson(intf).version, 'v3.6.0-beta.3', '高压备份后版本应恢复为最初来源版本');
  assert.equal(fs.existsSync(metaFile(root)), false);
});

// ===========================================================================
// 二、teleport 与备份 / 部分失败重试
// ===========================================================================

test(
  'BUG-1 高压力：补丁态 ItemTransfer 备份占多数时，restore-all 仍应还原原始 ItemTransfer（不得残留 AutoTeleport）',
  (t) => {
    const root = tmpRoot(t, 'bug1-stress');
    const { itemFile, nodeFile, originalItem, originalNodes } = createTeleportFixture(root);
    runOk(root, ['--teleport']);
    assert.ok(readJson(itemFile).task[0].option.includes('AutoTeleport'), '前置：teleport 已应用');

    // 模拟长期使用：同名备份很多，且当前（补丁态）内容被重复备份。
    const patcher = makePatcher(root);
    for (let i = 0; i < 25; i++) {
      patcher.backupFile(itemFile);
      patcher.backupFile(nodeFile);
    }
    assert.equal(listBackupFiles(root, 'ItemTransfer.json').length, 20);
    assert.deepEqual(readJson(listBackupFiles(root, 'ItemTransfer.json')[0].file), originalItem, '最早备份仍是原始 ItemTransfer');

    const restore = runOk(root, ['--restore-all']);
    assert.match(restore.log, /已撤销库存转移 AutoTeleport 补丁/, '日志应报告已撤销');
    assert.deepEqual(readJson(itemFile), originalItem, 'restore-all 后 ItemTransfer 必须回到原始结构（AutoTeleport 不得残留）');
    assert.deepEqual(readJson(nodeFile), originalNodes, 'restore-all 后 nodes 应还原');
  }
);

test(
  'BUG-1 部分失败重试：ItemTransfer 只读导致 restore-all 失败；解锁后重试仍应还原原始 ItemTransfer',
  (t) => {
    if (!IS_WIN) return t.skip('只读属性阻断写入的语义在 Windows 上验证');
    const root = tmpRoot(t, 'bug1-retry');
    const { itemFile, nodeFile, originalItem, originalNodes } = createTeleportFixture(root);
    runOk(root, ['--teleport']);

    fs.chmodSync(itemFile, 0o444);
    const failed = run(root, ['--restore-all']);
    assert.equal(failed.code, 1, `只读 ItemTransfer 时 restore-all 应报告失败:\n${failed.log}`);
    assert.match(failed.log, /teleport-revert|EPERM|失败/);
    assert.ok(readJson(itemFile).task[0].option.includes('AutoTeleport'), '失败后 ItemTransfer 仍为补丁态');

    fs.chmodSync(itemFile, 0o666);
    const retry = runOk(root, ['--restore-all']);
    assert.match(retry.log, /已撤销库存转移 AutoTeleport 补丁/);
    assert.deepEqual(readJson(itemFile), originalItem, '解锁后重试 restore-all 必须还原原始 ItemTransfer');
    assert.deepEqual(readJson(nodeFile), originalNodes, '解锁后重试 restore-all 必须还原 nodes');
  }
);

// ===========================================================================
// 三、hotkey 原始配置缺失场景
// ===========================================================================

test(
  'BUG-2 原始配置缺 settings.hotkeys（或整个 settings）：--local-hotkey 后 restore-all 应撤销 globalEnabled:false',
  (t) => {
    const shapes = [
      { name: '缺 hotkeys', original: { settings: { theme: 'dark' } } },
      { name: '缺整个 settings', original: { instances: [] } },
    ];
    for (const { name, original } of shapes) {
      const root = tmpRoot(t, 'bug2-hotkeys-missing');
      writeBaseInterface(root);
      const file = configFile(root);
      writeJson(file, original);

      runOk(root, ['--local-hotkey']);
      assert.equal(readJson(file).settings.hotkeys.globalEnabled, false, `${name}: 前置 apply 生效`);

      const restore = runOk(root, ['--restore-all']);
      assert.doesNotMatch(restore.log, /没有需要还原的本工具补丁|already-clean/, `${name}: restore-all 不应把已应用的快捷键判为未应用`);
      const after = readJson(file);
      assert.notEqual(
        after.settings && after.settings.hotkeys && after.settings.hotkeys.globalEnabled,
        false,
        `${name}: restore-all 后 globalEnabled 不得仍为 false（应恢复为 true 或移除工具创建的 hotkeys）`
      );
    }
  }
);

// ===========================================================================
// 四、officialFingerprint 与版本切换 / 官方更新 / update-check
// ===========================================================================

test('officialFingerprint：官方同号 GA 覆盖 interface 后 restore-all 跳过版本回退并保留新版字段（含被覆盖的 patcher imports）', (t) => {
  const root = tmpRoot(t, 'fp-same-version');
  const { interfaceFile: intf } = createLaunchFixture(root);
  runOk(root, ['--version-status=stable']);
  runOk(root, ['--launch-order']);
  assert.ok(readJson(intf).import.some((entry) => entry.includes('MaaEndPatcherLaunchTasks')), '前置：launch-order 已写入 patcher import');
  const meta = readJson(metaFile(root));
  assert.equal(meta.currentVersion, 'v3.6.0');
  assert.equal(meta.sourceVersion, 'v3.6.0-beta.3');
  assert.equal(meta.officialFingerprint.length, 64, 'meta 应记录 SHA256 官方内容指纹');

  // 官方发布同号 GA，整体覆盖 interface.json（版本相同、内容新增、patcher imports 被覆盖掉）
  simulateOfficialInterfaceUpdate(root, 'v3.6.0', { officialNewField: 'from-3.6.0-ga' });

  const restore = runOk(root, ['--restore-all']);
  assert.match(restore.log, /检测到 interface\.json 在版本状态切换后被 MaaEnd 官方更新，跳过版本回退/);
  const after = readJson(intf);
  assert.equal(after.version, 'v3.6.0', '官方同号 GA 更新后版本应保持 v3.6.0，不得回退 beta.3');
  assert.equal(after.officialNewField, 'from-3.6.0-ga', '官方新增字段必须保留');
  assert.equal(fs.existsSync(metaFile(root)), false, '还原清理后 meta 应删除');
  assert.equal(fs.existsSync(path.join(root, 'tasks', 'MaaEndPatcherLaunchTasks.json')), false, '生成的启动任务应清理');
  assert.equal(fs.existsSync(path.join(root, 'resource', 'MaaEndPatcherLaunchTask.ps1')), false, '生成的 helper 应清理');
  assert.equal(fs.existsSync(path.join(root, 'resource', 'MaaEndPatcherLaunchTask.vbs')), false, '生成的 VBS 应清理');
});

test('officialFingerprint：仅 patcher imports 变化不应触发“官方更新”保护，正常回退 beta.3 并清掉 imports', (t) => {
  const root = tmpRoot(t, 'fp-patcher-imports');
  const { interfaceFile: intf } = createLaunchFixture(root);
  runOk(root, ['--version-status=stable']);
  runOk(root, ['--launch-order']);
  // 应用 launch-order 后 interface.import 多了本工具路径，但没有新增 interface 备份；
  // 指纹计算忽略 version 与 patcher imports，因此 restore 必须识别为“内容未变”，正常回退。
  assert.ok(readJson(intf).import.some((entry) => entry.includes('MaaEndPatcherLaunchTasks')));

  const restore = runOk(root, ['--restore-all']);
  assert.doesNotMatch(restore.log, /检测到 interface\.json 在版本状态切换后被 MaaEnd 官方更新/);
  const after = readJson(intf);
  assert.equal(after.version, 'v3.6.0-beta.3', '仅 patcher imports 变化时仍应恢复最初版本');
  assert.deepEqual(after.import, [], 'cleanup 应移除 patcher imports');
  assert.equal(fs.existsSync(metaFile(root)), false);
  assert.equal(fs.existsSync(path.join(root, 'tasks', 'MaaEndPatcherLaunchTasks.json')), false);
});

test(
  'BUG-3a 官方同号 GA 更新后重新 --auto-update：sourceVersion 应锚定到 v3.6.0，restore-all/update-check 不得回到旧 beta.3',
  (t) => {
    const root = tmpRoot(t, 'bug3a-reapply');
    const intf = writeBaseInterface(root);
    runOk(root, ['--version-status=stable']);
    assert.equal(readJson(intf).version, 'v3.6.0');
    assert.equal(readJson(metaFile(root)).officialFingerprint.length, 64);

    // 官方发布同号 GA：内容变化，version 仍 v3.6.0
    simulateOfficialInterfaceUpdate(root, 'v3.6.0', { officialNewField: 'from-3.6.0-ga' });

    // 用户重新运行默认补丁（含 --auto-update）
    runOk(root, ['--auto-update']);
    const metaAfterApply = readJson(metaFile(root));
    assert.equal(metaAfterApply.sourceVersion, 'v3.6.0', '官方内容已更新后重新 apply，sourceVersion 必须锚定当前官方版本 v3.6.0（不能沿用旧 beta.3）');
    assert.match(readJson(intf).version, /^v3\.6\.0-custom\.\d+$/, '新官方内容重新 apply 后应仍是 3.6.0 的调试版，不得借用旧 beta.3 的 base/序号语义');

    runOk(root, ['--restore-all']);
    const after = readJson(intf);
    assert.equal(after.version, 'v3.6.0', 'restore-all 应回到重新 apply 时的官方版本 v3.6.0，而不是旧 beta.3');
    assert.equal(after.officialNewField, 'from-3.6.0-ga', '官方 GA 字段应保留');
    assert.equal(updateCheck.getOriginalVersion(root), 'v3.6.0', 'update-check 识别的原始版本应为 v3.6.0');
  }
);

test(
  'BUG-3b 官方同号 GA 更新后切换版本（beta/debug）再 restore-all：最终应回到 v3.6.0，不得把旧 beta.3 写在 GA 内容上',
  (t) => {
    for (const status of ['beta', 'debug']) {
      const root = tmpRoot(t, `bug3b-${status}`);
      const intf = writeBaseInterface(root);
      runOk(root, ['--version-status=stable']);
      simulateOfficialInterfaceUpdate(root, 'v3.6.0', { officialNewField: 'from-3.6.0-ga' });

      runOk(root, [`--version-status=${status}`]);
      const metaAfterSwitch = readJson(metaFile(root));
      assert.equal(
        metaAfterSwitch.sourceVersion,
        'v3.6.0',
        `${status}: 官方内容已更新后切换状态，sourceVersion 不应仍是旧 beta.3`
      );

      runOk(root, ['--restore-all']);
      const after = readJson(intf);
      assert.equal(after.officialNewField, 'from-3.6.0-ga', `${status}: 官方 GA 字段应保留`);
      assert.equal(after.version, 'v3.6.0', `${status}: restore-all 后版本应为 v3.6.0，而非旧 beta.3`);
    }
  }
);

test(
  'BUG-3c 官方更新到非 beta/rc 预发布版本（如 v3.6.0-preview.1，MXU 视为调试版）：restore-all 不得把旧 beta.3 回写到官方新内容',
  (t) => {
    for (const variant of ['stable-first', 'debug-first']) {
      const root = tmpRoot(t, `bug3c-${variant}`);
      const intf = writeBaseInterface(root);
      runOk(root, ['--version-status=stable']);
      if (variant === 'debug-first') runOk(root, ['--version-status=debug']);

      // 官方发布同 base 的非 beta/rc 预发布版本（isAutoUpdateDisabled 判定为调试版），内容已变化
      simulateOfficialInterfaceUpdate(root, 'v3.6.0-preview.1', {
        officialPreviewField: 'from-official-preview',
      });

      const restore = runOk(root, ['--restore-all']);
      const after = readJson(intf);
      assert.equal(after.officialPreviewField, 'from-official-preview', `${variant}: 官方 preview 字段应保留`);
      assert.equal(
        after.version,
        'v3.6.0-preview.1',
        `${variant}: 官方 preview 更新后 restore-all 不应误回退到旧 beta.3（日志:\n${restore.log}）`
      );
    }
  }
);

test('版本 meta 无 officialFingerprint（旧版记录）时保持向后兼容：正常回退到 sourceVersion', (t) => {
  const root = tmpRoot(t, 'fp-legacy-meta');
  const intf = writeBaseInterface(root);
  runOk(root, ['--version-status=stable']);
  const meta = readJson(metaFile(root));
  delete meta.officialFingerprint;
  writeJson(metaFile(root), meta);

  runOk(root, ['--restore-all']);
  assert.equal(readJson(intf).version, 'v3.6.0-beta.3', '旧 meta 无指纹时仍按 sourceVersion 回退');
  assert.equal(fs.existsSync(metaFile(root)), false);
});

test(
  'BUG-5 损坏 meta + 多次切换：restore-all 应回到最早原始版本 beta.3，而不是中间 stable v3.6.0',
  (t) => {
    const root = tmpRoot(t, 'bug5-corrupt-meta');
    const intf = writeBaseInterface(root);
    runOk(root, ['--version-status=stable']);
    runOk(root, ['--version-status=debug']);
    assert.equal(readJson(intf).version, 'v3.6.0-custom.3');
    assert.equal(readJson(listBackupFiles(root, 'interface.json')[0].file).version, 'v3.6.0-beta.3', '最早备份仍是 beta.3');

    // 模拟 meta 写入被截断/外部损坏
    fs.writeFileSync(metaFile(root), '{"sourceVersion":', 'utf8');
    runOk(root, ['--restore-all']);
    assert.equal(
      readJson(intf).version,
      'v3.6.0-beta.3',
      'meta 损坏时 restore-all 应优先回到最早原始快照 beta.3（至少不得停在中间 stable v3.6.0）'
    );
  }
);

// ===========================================================================
// 五、locale 注入/清理与备份上限、混合语言、键冲突
// ===========================================================================

test('locale 高压：12 轮 apply/revert 达 20 份备份上限后官方更新 locale，restore-all 清尽工具键并保留官方更新', (t) => {
  const root = tmpRoot(t, 'locale-stress');
  const languages = { zh_cn: 'assets/locale/zh_cn.json', en_us: 'assets/locale/en_us.json' };
  const originals = createLocaleFixture(root, languages);

  for (let i = 0; i < 12; i++) {
    runOk(root, ['--legacy-crafting']);
    runOk(root, ['--revert-legacy-crafting']);
  }
  const backups = listBackupFiles(root, 'zh_cn.json');
  assert.equal(backups.length, 20, '同名 locale 备份应受 20 份上限约束');
  assert.equal(readText(backups[0].file), originals.zh_cn.text, '最早 locale 备份应保持原始文件（未被上限淘汰）');
  assert.deepEqual(Object.keys(readJson(backups[0].file)), ['task.Crafting.label', 'task.Old'], '最早备份不含任何工具键');

  // 再 apply 一次（在 20 份已满的状态下），然后模拟官方更新两份 locale
  runOk(root, ['--legacy-crafting']);
  for (const lang of ['zh_cn', 'en_us']) {
    const file = path.join(root, languages[lang]);
    const data = readJson(file);
    data['task.Crafting.label'] = `official-${lang}-new`;
    data['task.OfficialNew'] = 'new';
    writeJson(file, data);
  }

  const restore = runOk(root, ['--restore-all']);
  assert.match(restore.log, /已移除 zh_cn 的补丁任务文案/);
  assert.match(restore.log, /已移除 en_us 的补丁任务文案/);
  for (const lang of ['zh_cn', 'en_us']) {
    const file = path.join(root, languages[lang]);
    const data = readJson(file);
    assert.deepEqual(
      data,
      { 'task.Crafting.label': `official-${lang}-new`, 'task.Old': 'keep', 'task.OfficialNew': 'new' },
      `${lang}: 工具键应清尽、官方更新与原生键应保留`
    );
    assert.equal(
      Object.keys(data).filter((key) => /Legacy|Patcher|SimpleProductionBatchStart/.test(key)).length,
      0,
      `${lang}: 不应残留任何工具键`
    );
  }
  assert.equal(listBackupFiles(root, 'zh_cn.json').length, 20, 'restore 不应再新增/删除 locale 备份');
  assert.equal(fs.existsSync(path.join(root, 'tasks', 'MaaEndPatcherLegacyCrafting.json')), false);
});

test('locale 混合语言：en_us 只读时 zh_cn 已注入但任务回退中文；修复权限后重试切回翻译键；restore-all 后两份逐字节还原', (t) => {
  if (!IS_WIN) return t.skip('只读属性阻断写入的语义在 Windows 上验证');
  const root = tmpRoot(t, 'locale-mixed-ro');
  const languages = { zh_cn: 'assets/locale/zh_cn.json', en_us: 'assets/locale/en_us.json' };
  const originals = createLocaleFixture(root, languages);
  const zhFile = path.join(root, languages.zh_cn);
  const enFile = path.join(root, languages.en_us);
  const taskFile = path.join(root, 'tasks', 'MaaEndPatcherLegacyCrafting.json');

  fs.chmodSync(enFile, 0o444);
  const first = runOk(root, ['--legacy-crafting']);
  assert.match(first.log, /未能补充 en_us 任务文案|补充 en_us 任务文案失败|英文|en_us/, '应告警 en_us 写入失败');
  const zhAfterFirst = readJson(zhFile);
  assert.deepEqual(
    Object.keys(zhAfterFirst).filter((key) => key.startsWith('task.LegacyCrafting') || key.startsWith('task.SimpleProductionBatchStart')).sort(),
    ['task.LegacyCrafting.description', 'task.LegacyCrafting.label', 'task.SimpleProductionBatchStart.description', 'task.SimpleProductionBatchStart.label'],
    'zh_cn 应已注入 legacy 文案键'
  );
  assert.deepEqual(Object.keys(readJson(enFile)).sort(), ['task.Crafting.label', 'task.Old'], '只读 en_us 不得被改写');
  assert.equal(readJson(taskFile).task[0].label, '🧪简易制作（旧版·通用）', '任一语言未成功时任务应回退内置中文，不得暴露 $ 原始键');
  assert.ok(!readText(taskFile).includes('$task.LegacyCrafting.label'), '回退中文时不得使用 $ 翻译键');

  fs.chmodSync(enFile, 0o666);
  runOk(root, ['--legacy-crafting']);
  assert.ok(
    Object.keys(readJson(enFile)).includes('task.LegacyCrafting.label'),
    '修复权限后重试应补上 en_us 文案键'
  );
  assert.equal(readJson(taskFile).task[0].label, '$task.LegacyCrafting.label', '所有语言成功重试后任务应切回翻译键');

  runOk(root, ['--restore-all']);
  assert.equal(readText(zhFile), originals.zh_cn.text, 'zh_cn 应逐字节还原');
  assert.equal(readText(enFile), originals.en_us.text, 'en_us 应逐字节还原（重试产生的备份不干扰）');
  assert.equal(fs.existsSync(taskFile), false);
});

test('locale 既有工具命名空间键冲突：apply 覆盖为工具译文，restore 按工具键清除并保留其它官方键（记录既知语义）', (t) => {
  const root = tmpRoot(t, 'locale-conflict');
  const languages = { zh_cn: 'assets/locale/zh_cn.json' };
  createLocaleFixture(root, languages);
  const file = path.join(root, languages.zh_cn);
  // 模拟旧版 MaaEnd / 用户自定义在工具命令空间里已有同名键。现有设计将工具命名空间键视为本工具所有：
  // apply 时修复为工具译文，restore 时整体清除（不会恢复同名旧值）——这是已记录的残余风险，不是本次回归的缺陷。
  writeJson(file, {
    'task.Crafting.label': 'crafting-zh_cn',
    'task.LegacyCrafting.label': '旧版官方译文',
    'task.LegacyCrafting.description': '旧版官方描述',
    'task.SimpleProductionBatchStart.label': '旧版批量官方译文',
    'task.OfficialKeep': 'keep',
  });

  runOk(root, ['--legacy-crafting']);
  const patched = readJson(file);
  assert.notEqual(patched['task.LegacyCrafting.label'], '旧版官方译文', '冲突的工具键应被修复为工具译文');
  assert.equal(patched['task.SimpleProductionBatchStart.label'], '🔨批量简易制作（旧版·通用）');
  assert.equal(patched['task.OfficialKeep'], 'keep', '非工具键应原样保留');

  runOk(root, ['--restore-all']);
  const after = readJson(file);
  assert.deepEqual(
    Object.keys(after).filter((key) => /Legacy|SimpleProductionBatchStart|Patcher/.test(key)),
    [],
    '工具命名空间键按设计整体清除（同名旧值不恢复）'
  );
  assert.equal(after['task.OfficialKeep'], 'keep');
  assert.equal(after['task.Crafting.label'], 'crafting-zh_cn');
});

// ===========================================================================
// 六、GUI 纯函数边界（无窗口 AST）
// ===========================================================================

test('GUI 无窗口：25 份同名备份后 ConnectDelayApplied/LocalHotkey/hasApplied 仍识别为已应用；restore-all 后归零', (t) => {
  if (!IS_WIN) return t.skip('仅 Windows PowerShell 5.1');
  const root = tmpRoot(t, 'gui-stress');
  writeBaseInterface(root);
  const file = configFile(root);
  writeJson(file, {
    settings: { preActionConnectDelaySec: 12, hotkeys: { globalEnabled: true, screenshot: 'F8' } },
  });
  runOk(root, ['--connect-delay=10', '--local-hotkey']);
  const patcher = makePatcher(root);
  for (let i = 0; i < 25; i++) patcher.backupFile(file);
  assert.equal(listBackupFiles(root, 'mxu-MaaEnd.json').length, 20);

  const applied = getGuiStatus(root);
  assert.equal(applied.delay, 10);
  assert.equal(applied.configured, true);
  assert.equal(applied.applied, true, '最早原始快照 12 仍在：ConnectDelayApplied 必须为 true（备份上限回归）');
  assert.equal(applied.hotkeyApplied, true, '最早备份 globalEnabled=true：快捷键应显示仅前台（已应用）');
  assert.equal(applied.hasApplied, true, 'one-click hasApplied 应触发');
  assert.equal(applied.partial, true);
  assert.equal(applied.patched, false, '未应用 auto-update/teleport 时 Patched 仍为 false');
  assert.equal(applied.summaryApplied, true);

  runOk(root, ['--restore-all']);
  const restored = getGuiStatus(root);
  assert.equal(restored.delay, 12);
  assert.equal(restored.applied, false, '还原后 ConnectDelayApplied 必须归零');
  assert.equal(restored.hotkeyApplied, false);
  assert.equal(restored.hotkeyGlobal, true);
  assert.equal(restored.hasApplied, false);
  assert.equal(restored.partial, false);
  assert.equal(restored.summaryClean, true);
});

test('GUI 无窗口：ConnectDelayApplied/hasApplied 边界——最早备份损坏跳过、原值 0、备份缺字段、无备份、settings 非对象', (t) => {
  if (!IS_WIN) return t.skip('仅 Windows PowerShell 5.1');
  const makeRoot = (name, configData, backups) => {
    const root = tmpRoot(t, `gui-edge-${name}`);
    writeBaseInterface(root);
    writeJson(configFile(root), configData);
    for (const [backupName, content] of Object.entries(backups || {})) writeRawBackup(root, backupName, content);
    return root;
  };
  const config = (delay) => ({
    settings: { preActionConnectDelaySec: delay, hotkeys: { globalEnabled: true } },
  });
  const cases = [];
  const addCase = (name, configData, backups, check) => {
    cases.push({ name, root: makeRoot(name, configData, backups), check });
  };

  // 1) 最早备份损坏 → 跳过，用下一份有效的 12：应识别为已应用
  addCase('corrupt-earliest', config(10), {
      '1700000000000-mxu-MaaEnd.json': '{broken',
      '1700000000001-mxu-MaaEnd.json': '{"settings":{"preActionConnectDelaySec":12}}',
  }, (s) => {
    assert.equal(s.applied, true, '损坏的最早备份应被跳过，使用下一份有效备份 12');
    assert.equal(s.hasApplied, true);
    assert.equal(s.delay, 10);
    assert.equal(s.configured, true);
  });
  // 2) 原始值 0（有效整数边界）→ 当前 10：应识别为已应用
  addCase('zero', config(10), {
      '1700000000000-mxu-MaaEnd.json': '{"settings":{"preActionConnectDelaySec":0}}',
  }, (s) => {
    assert.equal(s.applied, true, '备份原值 0 是有效值，与当前 10 不同应识别为已应用');
    assert.equal(s.hasApplied, true);
  });
  // 3) 无备份且 delay 非默认：仅 ConnectDelayConfigured，不应算作已应用（不误触发一键还原）
  addCase('no-backup', config(10), {}, (s) => {
    assert.equal(s.delay, 10);
    assert.equal(s.configured, true);
    assert.equal(s.applied, false, '无备份时 ConnectDelayConfigured 不应等同于已应用');
    assert.equal(s.hasApplied, false);
    assert.equal(s.partial, false);
    assert.equal(s.summaryClean, true);
  });
  // 4) 最早备份有意缺字段、当前有 10：字段从无到有 → 已应用
  addCase('field-added', config(10), {
      '1700000000000-mxu-MaaEnd.json': '{"settings":{"hotkeys":{"globalEnabled":true}}}',
  }, (s) => {
    assert.equal(s.applied, true, '备份缺字段而当前有值，应视为本工具添加了覆盖值');
    assert.equal(s.hasApplied, true);
  });
  // 5) 最早备份 settings 非对象（字符串）→ 跳过，使用下一份有效 12
  addCase('nonobject-settings', config(10), {
      '1700000000000-mxu-MaaEnd.json': '{"settings":"oops"}',
      '1700000000001-mxu-MaaEnd.json': '{"settings":{"preActionConnectDelaySec":12}}',
  }, (s) => {
    assert.equal(s.applied, true, 'settings 非对象的备份应跳过，使用下一份有效备份');
    assert.equal(s.hasApplied, true);
  });
  // 6) 当前值非法（"oops"）：GUI 回退默认 5 且 configured=false；备份 12 仍应识别为已应用
  addCase(
      'invalid-current',
      { settings: { preActionConnectDelaySec: 'oops', hotkeys: { globalEnabled: true } } },
      { '1700000000000-mxu-MaaEnd.json': '{"settings":{"preActionConnectDelaySec":12}}' },
      (s) => {
        assert.equal(s.delay, 5);
        assert.equal(s.configured, false);
        assert.equal(s.applied, true);
        assert.equal(s.hasApplied, true);
      }
    );

  const statuses = getGuiStatuses(cases.map((entry) => entry.root));
  cases.forEach((entry, index) => {
    try {
      entry.check(statuses[index]);
    } catch (err) {
      err.message = `[${entry.name}] ${err.message}`;
      throw err;
    }
  });
});

test(
  'BUG-2 GUI 无窗口：原始配置无 hotkeys 时 apply 后应显示“仅前台（已应用）”，restore-all 后不应继续报告已应用',
  (t) => {
    if (!IS_WIN) return t.skip('仅 Windows PowerShell 5.1');
    const root = tmpRoot(t, 'bug2-gui');
    writeBaseInterface(root);
    writeJson(configFile(root), { settings: { theme: 'dark' } });
    runOk(root, ['--local-hotkey']);

    const afterApply = getGuiStatus(root);
    assert.equal(afterApply.hotkeyApplied, true, 'apply 后 GUI 应显示仅前台（已应用）');
    assert.equal(afterApply.hasApplied, true, 'apply 后 one-click hasApplied 应为 true');

    runOk(root, ['--restore-all']);
    const afterRestore = getGuiStatus(root);
    assert.equal(afterRestore.hotkeyApplied, false, 'restore-all 后 GUI 不应仍显示仅前台（已应用）');
    assert.equal(afterRestore.hasApplied, false, 'restore-all 后 one-click hasApplied 应为 false');
  }
);

// ===========================================================================
// 七、CLI 组合、备份失败、部分失败重试、损坏配置
// ===========================================================================

test('CLI 重复与冲突：重复 flag 去重/后者生效、应用与撤销冲突返回 1 且不改文件、--restore-all 不能与其它参数同用', (t) => {
  const root = tmpRoot(t, 'cli-conflicts');
  const intf = writeBaseInterface(root);
  const file = configFile(root);
  const original = { settings: { preActionConnectDelaySec: 12, hotkeys: { globalEnabled: true, screenshot: 'F8' } } };
  writeJson(file, original);

  // 重复 --connect-delay：后者生效（20），且只产生 1 次修改
  runOk(root, ['--connect-delay=10', '--connect-delay=20']);
  assert.equal(readJson(file).settings.preActionConnectDelaySec, 20);

  // 同时设置与撤销连接等待：参数校验失败、返回 1、文件不变
  let r = run(root, ['--connect-delay=10', '--revert-connect-delay']);
  assert.equal(r.code, 1);
  assert.match(r.log, /不能同时设置和撤销连接前等待/);
  assert.equal(readJson(file).settings.preActionConnectDelaySec, 20);
  assert.equal(readJson(intf).version, 'v3.6.0-beta.3');

  // --version-status 与 --auto-update 冲突
  r = run(root, ['--version-status=stable', '--auto-update']);
  assert.equal(r.code, 1);
  assert.match(r.log, /--version-status 不能与 --auto-update/);
  assert.equal(readJson(intf).version, 'v3.6.0-beta.3');

  // --all 与 --revert-local-hotkey 冲突
  r = run(root, ['--all', '--revert-local-hotkey']);
  assert.equal(r.code, 1);
  assert.match(r.log, /不能同时应用和撤销同一功能/);
  assert.equal(readJson(file).settings.preActionConnectDelaySec, 20);

  // --restore-all 与其它功能参数/版本状态/连接等待冲突
  for (const args of [
    ['--restore-all', '--teleport'],
    ['--restore-all', '--version-status=stable'],
    ['--restore-all', '--connect-delay=10'],
    ['--restore-all', '--restore-all', '--teleport'],
  ]) {
    r = run(root, args);
    assert.equal(r.code, 1, `${args.join(' ')} 应返回 1`);
    assert.match(r.log, /--restore-all 不能与其它功能参数同时使用/);
    assert.equal(readJson(file).settings.preActionConnectDelaySec, 20, '参数校验失败时不得修改文件');
  }

  // 未知/拼错参数与越界值：返回 1 且不改文件
  for (const args of [['--auto_update'], ['--connect-delay=61'], ['--connect-delay=-1'], ['--version-status=nightly']]) {
    r = run(root, args);
    assert.equal(r.code, 1, `${args.join(' ')} 应返回 1`);
    assert.equal(readJson(file).settings.preActionConnectDelaySec, 20);
    assert.equal(readJson(intf).version, 'v3.6.0-beta.3');
  }

  // 重复 --restore-all 去重后合法：执行一次还原，恢复原始 12/true
  runOk(root, ['--restore-all', '--restore-all']);
  assert.deepEqual(readJson(file), original, '重复 --restore-all 应去重并正常还原');

  // 重复 --version-status：最后一个生效（debug）
  runOk(root, ['--version-status=stable', '--version-status=debug']);
  assert.equal(readJson(intf).version, 'v3.6.0-custom.3', '重复 --version-status 应以后者为准');
});

test(
  'BUG-6 CLI --help 与非法/冲突参数同在时应优先打印用法并返回 0（回归：--help 任意位置优先）',
  (t) => {
    const root = tmpRoot(t, 'cli-help');
    writeBaseInterface(root);
    // 对照：纯 help 以及“语法合法但与撤销冲突”的组合目前已经返回 0 并打印用法
    for (const args of [['--help'], ['-h'], ['/?'], ['--help', '--restore-all'], ['--help', '--teleport', '--revert-teleport']]) {
      const logger = makeLogger();
      const code = runCli([root, ...args], { logger, toolRoot: root });
      assert.equal(code, 0, `${args.join(' ')} 应返回 0`);
      assert.match(logger.lines.join('\n'), /用法: /);
    }
    // 以下组合在 parseArgs 阶段抛错，--help 没有短路，导致只显示错误并返回 1
    for (const args of [
      ['--help', '--restore-all', '--all'],
      ['--help', '--connect-delay=abc'],
      ['--help', '--version-status=bogus'],
      ['--help', '--unknown'],
      ['--help', 'extra-root'],
    ]) {
      const logger = makeLogger();
      const code = runCli([root, ...args], { logger, toolRoot: root });
      const log = logger.lines.join('\n');
      assert.equal(code, 0, `${args.join(' ')}：--help 在任意位置应优先返回 0；实际 ${code}\n${log}`);
      assert.match(log, /用法: /, `${args.join(' ')}：应打印用法\n${log}`);
    }
  }
);

test('备份失败中止：备份目录不可用时 --version-status / --connect-delay 返回 1、原文件与 meta 不变；restore-all 失败不破坏当前配置', (t) => {
  // A) 版本切换：备份失败 → 不改 interface，不写 meta
  {
    const root = tmpRoot(t, 'bkfail-version');
    const intf = writeBaseInterface(root);
    fs.mkdirSync(path.join(root, 'cache'), { recursive: true });
    fs.writeFileSync(backupDir(root), 'not-a-directory', 'utf8');
    const r = run(root, ['--version-status=stable']);
    assert.equal(r.code, 1);
    assert.match(r.log, /备份失败/);
    assert.match(r.log, /未修改该文件/);
    assert.equal(readJson(intf).version, 'v3.6.0-beta.3');
    assert.equal(fs.existsSync(metaFile(root)), false, '备份失败不得写入版本 meta');
  }
  // B) connect-delay：备份失败 → 不改 config
  {
    const root = tmpRoot(t, 'bkfail-delay');
    writeBaseInterface(root);
    const file = configFile(root);
    const original = { settings: { preActionConnectDelaySec: 12, hotkeys: { globalEnabled: true } } };
    writeJson(file, original);
    fs.mkdirSync(path.join(root, 'cache'), { recursive: true });
    fs.writeFileSync(backupDir(root), 'not-a-directory', 'utf8');
    const r = run(root, ['--connect-delay=10']);
    assert.equal(r.code, 1);
    assert.match(r.log, /备份失败/);
    assert.deepEqual(readJson(file), original, '备份失败不得修改 config');
  }
  // C) 已应用后备份目录不可用（模拟被占用/损坏）时 restore-all 应失败且不覆盖当前配置
  {
    const root = tmpRoot(t, 'bkfail-restore');
    writeBaseInterface(root);
    const file = configFile(root);
    const original = { settings: { preActionConnectDelaySec: 12, hotkeys: { globalEnabled: true } } };
    writeJson(file, original);
    runOk(root, ['--connect-delay=10']);
    fs.renameSync(backupDir(root), path.join(root, 'saved-backups'));
    fs.writeFileSync(backupDir(root), 'not-a-directory', 'utf8');

    const r = run(root, ['--restore-all']);
    assert.equal(r.code, 1, '备份目录不可用时 restore-all 应返回 1');
    assert.match(r.log, /失败|ENOTDIR|EEXIST/);
    assert.equal(readJson(file).settings.preActionConnectDelaySec, 10, '失败的 restore-all 不得把配置改成半成品状态');
    assert.equal(readJson(file).settings.hotkeys.globalEnabled, true);
  }
});

test('部分失败重试（config）：config 只读致 restore-all 失败；解除只读后重试应恢复 connect-delay 12 与快捷键 true', (t) => {
  if (!IS_WIN) return t.skip('只读属性阻断 rename 的语义在 Windows 上验证');
  const root = tmpRoot(t, 'retry-config');
  writeBaseInterface(root);
  const file = configFile(root);
  const original = {
    settings: { preActionConnectDelaySec: 12, hotkeys: { globalEnabled: true, screenshot: 'F8' }, theme: 'dark' },
  };
  writeJson(file, original);
  runOk(root, ['--connect-delay=10', '--local-hotkey']);

  fs.chmodSync(file, 0o444);
  const failed = run(root, ['--restore-all']);
  assert.equal(failed.code, 1, `只读 config 时 restore-all 应返回 1:\n${failed.log}`);
  assert.match(failed.log, /connect-delay-revert|local-hotkey-revert|EPERM/);
  assert.equal(readJson(file).settings.preActionConnectDelaySec, 10, '失败的 restore-all 不应改动只读 config');
  assert.equal(readJson(file).settings.hotkeys.globalEnabled, false);

  fs.chmodSync(file, 0o666);
  const retry = runOk(root, ['--restore-all']);
  assert.match(retry.log, /已一键撤销本工具补丁/);
  assert.deepEqual(readJson(file), original, '解锁后重试 restore-all 应完整恢复原始 config（12/true/screenshot/theme）');
  assert.equal(fs.existsSync(metaFile(root)), false);
});

test(
  'BUG-4 部分失败重试（版本）：interface 只读致 restore-all 失败时不得删除 meta；解锁后重试应恢复最初 beta.3',
  (t) => {
    if (!IS_WIN) return t.skip('只读属性阻断 rename 的语义在 Windows 上验证');
    const scenarios = [
      {
        name: '单次切换 beta→stable',
        prep: (root) => runOk(root, ['--version-status=stable']),
        current: 'v3.6.0',
      },
      {
        name: '两次切换 beta→stable→debug',
        prep: (root) => {
          runOk(root, ['--version-status=stable']);
          runOk(root, ['--version-status=debug']);
        },
        current: 'v3.6.0-custom.3',
      },
    ];
    for (const scenario of scenarios) {
      const root = tmpRoot(t, 'bug4-readonly-interface');
      const intf = writeBaseInterface(root);
      scenario.prep(root);
      assert.equal(readJson(intf).version, scenario.current, `${scenario.name}: 前置版本`);
      const metaBefore = readJson(metaFile(root));
      assert.equal(metaBefore.sourceVersion, 'v3.6.0-beta.3');

      fs.chmodSync(intf, 0o444);
      const failed = run(root, ['--restore-all']);
      assert.equal(failed.code, 1, `${scenario.name}: interface 只读时 restore-all 应返回 1\n${failed.log}`);
      assert.match(failed.log, /interface-revert|EPERM/);
      assert.equal(readJson(intf).version, scenario.current, `${scenario.name}: 失败后 interface 版本应保持补丁态`);
      fs.chmodSync(intf, 0o666);

      assert.equal(
        fs.existsSync(metaFile(root)),
        true,
        `${scenario.name}: 版本还原失败后不得删除版本 meta（否则重试无法恢复最初版本）`
      );
      const retry = runOk(root, ['--restore-all']);
      assert.match(retry.log, /已恢复初始版本状态|已撤销自动更新补丁/);
      assert.equal(
        readJson(intf).version,
        'v3.6.0-beta.3',
        `${scenario.name}: 解除只读后重试 restore-all 应恢复最初版本 beta.3（不能卡在/停在中间版本）`
      );
    }
  }
);

test('损坏 config 容错：--connect-delay 与 --restore-all 返回 1、不改写损坏文件、不残留临时文件', (t) => {
  const root = tmpRoot(t, 'corrupt-config');
  writeBaseInterface(root);
  const file = configFile(root);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, '{broken', 'utf8');

  const apply = run(root, ['--connect-delay=10']);
  assert.equal(apply.code, 1);
  assert.match(apply.log, /无法读取或解析|失败/);
  assert.equal(readText(file), '{broken', '损坏配置不得被覆盖或清空');

  const restore = run(root, ['--restore-all']);
  assert.equal(restore.code, 1);
  assert.match(restore.log, /connect-delay-revert/);
  assert.equal(readText(file), '{broken', 'restore-all 也不得改写损坏配置');
  assert.deepEqual(fs.readdirSync(path.dirname(file)), ['mxu-MaaEnd.json'], '失败后不应残留 .tmp 临时文件');
});

// ===========================================================================
// 残余风险 / 未作为失败断言的边界（供发布说明或后续迭代参考）
// ===========================================================================
//
// 1) locale 工具命名空间冲突：任务键（task.LegacyCrafting.* / task.SimpleProductionBatchStart.* /
//    task.PatcherLaunchGamePC.* / option.MaaEndPatcherLaunchGamePCRegion.*）按设计归本工具所有。
//    若官方/旧版 MaaEnd 的 locale 文件在 apply 前就存在同名键，apply 会覆盖为工具译文，restore 会整体
//    删除而不是恢复同名旧值；其它官方键与译文不受影响。现有 locale-i18n.test.js 也按此语义断言。
// 2) 极小概率的备份时间戳位数差异：备份文件名由 Date.now()（13 位毫秒）生成；核心 listBackups 按数值排序，
//    GUI Get-PatchStatus 用 Sort-Object Name 排序。正常机器上长度一致无影响；只有在人工构造 <13 位时间戳
//    的历史备份时才可能出现核心/GUI 选择不同。未在测试中制造此非真实场景。
// 3) 只读/被占用文件导致 restore-all 部分失败时，仍返回 1 并保留失败项；需要用户解除占用/只读后重试。
//    重试链路已覆盖 config（成功）与 interface 版本（保留 meta 后成功）；teleport/locale 的同类失败重试
//    由现有 locale 只读用例与本次 BUG-1 重试用例覆盖。
// 4) 旧版版本 meta 没有 officialFingerprint 字段时仍按 sourceVersion 回退（向后兼容，已测）；
//    此时无法识别“官方同号更新”，属于旧版本遗留记录的固有限制。
// 5) --connect-delay 原值为数字字符串（如 "12"）时：GUI 的 Get-ConnectDelayFieldInfo 视为有效 12，
//    核心 revertConnectDelay 只接受 0–60 的 JSON 整数，会按“无字段”删除覆盖值（回到默认 5）。
//    MXU 正常写 JSON 数字，不构成现实路径；手工改配置者需知悉。
// 6) 并发运行多个 patch CLI 进程修改同一真安装目录不在支持范围（GUI 串行调用）；备份上限只在单进程
//    串行路径下验证。建议用户不要在 GUI 操作期间同时用 CLI 写同一目录。
// 7) 版本 meta 损坏/丢失且期间官方又更新过 interface 时，revertInterface 的兜底只能按“最早非禁用备份”
//    推断原始版本，无法判断该备份是否属于旧 base；正常路径（meta 完整或指纹可校验）不受影响。
// 8) update-check 的 getOriginalVersion 不读取/校验 officialFingerprint：官方若发布非 beta/rc 的预发布
//    版本（如 v3.6.0-preview.1，MXU 视为调试版），核心 restore-all 已会保留 preview 版本，但 update-check
//    仍会按旧 meta/备份报告原始版本为 beta.3（已实测）。官方惯例 beta/rc 下不触发，记录为残余风险。
