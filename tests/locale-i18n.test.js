'use strict';

/*
 * 多语言注入与一键还原的独立边界测试。
 *
 * 运行方式：
 *   node --test tests/locale-i18n.test.js
 *   runtime\node.exe --test tests/locale-i18n.test.js
 *
 * 说明：
 *  - 本文件只使用临时目录里的模拟 MaaEnd 安装，不读取真实 MaaEnd 安装目录。
 *  - 当前所有用例均为普通断言（仅 Windows 只读语义用例在非 Windows 上 skip）；F1/F2/F3/F3b/F4 回归均已转绿。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const patcherModule = require('../maaend-patcher.js');
const {
  runCli,
  parseJsonc,
  buildLaunchTasks,
  buildLegacyTasks,
  buildLaunchRegionOption,
  LAUNCH_TASK_FILE,
  LEGACY_TASK_FILE,
  LAUNCH_PIPELINE_FILE,
  LEGACY_PIPELINE_FILE,
  LEGACY_ADB_PIPELINE_FILE,
  LAUNCH_HELPER_FILE,
  LAUNCH_HELPER_VBS,
  LAUNCH_REGION_OPTION,
} = patcherModule;

// ---------------------------------------------------------------------------
// 独立常量（故意不从源码内部读取 PATCHER_LOCALE_KEYS / PATCHER_LOCALE_MESSAGES）
// ---------------------------------------------------------------------------

const LAUNCH_KEYS = [
  'task.PatcherLaunchGamePC.label',
  'task.PatcherLaunchGamePC.description',
  'task.PatcherLaunchCloudWeb.label',
  'task.PatcherLaunchCloudWeb.description',
  'option.MaaEndPatcherLaunchGamePCRegion.label',
  'option.MaaEndPatcherLaunchGamePCRegion.description',
];

const LEGACY_KEYS = [
  'task.LegacyCrafting.label',
  'task.LegacyCrafting.description',
  'task.SimpleProductionBatchStart.label',
  'task.SimpleProductionBatchStart.description',
];

const ALL_KEYS = [...LAUNCH_KEYS, ...LEGACY_KEYS];

const TOOL_KEY_RE =
  /^(?:task\.(?:PatcherLaunchGamePC|PatcherLaunchCloudWeb|LegacyCrafting|SimpleProductionBatchStart)\.(?:label|description)|option\.MaaEndPatcherLaunchGamePCRegion\.(?:label|description))$/;

const LAUNCH_IMPORT = 'tasks/MaaEndPatcherLaunchTasks.json';
const LEGACY_IMPORT = 'tasks/MaaEndPatcherLegacyCrafting.json';

// 五种内置语言的界面文案（独立抄录自产品文案，用于发现语言映射/键名错配）。
const EXPECTED_LABELS = Object.freeze({
  zh_cn: [
    '🚀启动游戏（PC·任务链）',
    '🚀启动游戏（网页·任务链）',
    '🧪简易制作（旧版·通用）',
    '🔨批量简易制作（旧版·通用）',
    '启动区服（任务链）',
  ],
  zh_tw: [
    '🚀啟動遊戲（PC·任務鏈）',
    '🚀啟動遊戲（網頁·任務鏈）',
    '🧪簡易製作（舊版·通用）',
    '🔨批量簡易製作（舊版·通用）',
    '啟動區服（任務鏈）',
  ],
  en_us: [
    '🚀 Launch Game (PC · Task List)',
    '🚀 Launch Game (Web · Task List)',
    '🧪Simple Crafting (Legacy · Universal)',
    '🔨Batch Simple Crafting (Legacy · Universal)',
    'Launch Region (Task List)',
  ],
  ja_jp: [
    '🚀 ゲーム起動（PC・タスク一覧）',
    '🚀 ゲーム起動（Web・タスク一覧）',
    '🧪簡易製作（旧版・汎用）',
    '🔨一括簡易製作（旧版・汎用）',
    '起動先サーバー（タスク一覧）',
  ],
  ko_kr: [
    '🚀 게임 실행 (PC · 작업 목록)',
    '🚀 게임 실행 (웹 · 작업 목록)',
    '🧪간편 제작 (구버전 · 범용)',
    '🔨일괄 간편 제작 (구버전 · 범용)',
    '실행할 서버 (작업 목록)',
  ],
});

// 内置中文回退文案（没有多语言注入时任务文件里应直接出现这些文本，而不是 $task.*）。
const BUILTIN = Object.freeze({
  launchPcLabel: '🚀启动游戏（PC·任务链）',
  launchCloudLabel: '🚀启动游戏（网页·任务链）',
  legacyCraftLabel: '🧪简易制作（旧版·通用）',
  legacyBatchLabel: '🔨批量简易制作（旧版·通用）',
  regionLabel: '启动区服（任务链）',
});

const OFFICIAL_NATIVE_LABEL = Object.freeze({
  zh_cn: '🧪简易制作',
  zh_tw: '🧪簡易製作',
  en_us: '🧪Simple Crafting',
  ja_jp: '🧪簡易製作',
  ko_kr: '🧪간편 제작',
});

const FIVE_LANGUAGES = Object.freeze({
  zh_cn: 'locales/interface/zh_cn.json',
  zh_tw: 'locales/interface/zh_tw.json',
  en_us: 'locales/interface/en_us.json',
  ja_jp: 'locales/interface/ja_jp.json',
  ko_kr: 'locales/interface/ko_kr.json',
});
const FIVE_LANG_CODES = Object.keys(FIVE_LANGUAGES);

// ---------------------------------------------------------------------------
// 基础工具
// ---------------------------------------------------------------------------

function writeJson(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify(data, null, 4) + '\n', 'utf8');
}

function readJson(file) {
  return JSON.parse(stripBom(readText(file)));
}

function readText(file) {
  return fs.readFileSync(file, 'utf8');
}

function stripBom(text) {
  return text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
}

function parseLocaleText(text) {
  return JSON.parse(stripBom(text));
}

function parseLocaleFile(file) {
  return parseLocaleText(readText(file));
}

function makeLogger() {
  const lines = [];
  const push = (...args) => lines.push(args.join(' '));
  return { lines, info: push, warn: push, error: push };
}

function run(root, args) {
  const logger = makeLogger();
  const code = runCli([root, ...args], { logger });
  return { code, log: logger.lines.join('\n') };
}

function runOk(root, args, label) {
  const result = run(root, args);
  assert.equal(result.code, 0, `${label || args.join(' ')} 应返回 0，实际日志:\n${result.log}`);
  return result;
}

function freshRoot(t, factory = createReleaseFixture) {
  const root = factory();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  return root;
}

function toolKeysIn(data) {
  return Object.keys(data || {})
    .filter((key) => TOOL_KEY_RE.test(key))
    .sort();
}

// ---------------------------------------------------------------------------
// 模拟 MaaEnd 安装
// ---------------------------------------------------------------------------

function makeInterface() {
  return {
    interface_version: 2,
    name: 'MaaEnd',
    version: 'v3.6.0-beta.3',
    controller: [
      {
        name: 'Win32-Front',
        type: 'Win32',
        win32: { class_regex: 'UnityWndClass', window_regex: 'Endfield' },
      },
      {
        name: 'CloudWeb',
        type: 'Win32',
        win32: { class_regex: '^MaaEnd\\.CloudShell$', window_regex: '^MaaEnd CloudShell' },
      },
    ],
    task: [],
    import: [
      'tasks/pretasks/LaunchGamePC.json',
      'tasks/pretasks/LaunchCloudWeb.json',
      'tasks/Crafting.json',
      'tasks/ItemTransfer.json',
    ],
  };
}

function makePretaskPc() {
  return {
    pretask: {
      controller: ['Win32-Front'],
      exec: 'agent/go-service',
      args: ['--pretask', 'LaunchGamePC'],
      name: 'LaunchGamePC',
      label: '$pretask.LaunchGamePC.label',
      option: ['LaunchGamePCRegion'],
    },
    option: {
      LaunchGamePCRegion: {
        type: 'select',
        label: '区服',
        cases: [
          { name: 'CN', label: '国服' },
          { name: 'Global', label: '国际服' },
          { name: 'Steam', label: 'Steam' },
        ],
        default_case: 'CN',
      },
    },
  };
}

function makePretaskCloud() {
  return {
    pretask: {
      controller: ['CloudWeb'],
      exec: 'agent/go-service',
      args: ['--pretask', 'LaunchCloudWeb'],
      name: 'LaunchCloudWeb',
      label: '$pretask.LaunchCloudWeb.label',
      option: [],
    },
  };
}

function makeCraftingData() {
  return {
    task: [
      {
        name: 'Crafting',
        label: '$task.Crafting.label',
        entry: 'CraftingStart',
        description: '$task.Crafting.description',
        controller: ['Win32-Front', 'ADB'],
        group: ['backpack'],
        option: ['CraftingCategory'],
      },
    ],
    option: {
      CraftingCategory: {
        type: 'select',
        label: '制作类别',
        cases: [{ name: 'Emergency', label: '应急食药' }],
        default_case: 'Emergency',
      },
    },
  };
}

function makeItemTransferData() {
  return {
    task: [{ name: 'ItemTransfer', entry: 'ItemTransfer', option: ['WhatToTransfer'] }],
    option: { WhatToTransfer: { type: 'select', cases: [{ name: 'All' }] } },
  };
}

function makeSharedNodes() {
  return {
    CraftingStart: { next: ['CraftingEnterMenu'] },
    CraftingEnterMenu: {},
    InCrafting: { recognition: { type: 'OCR', param: { expected: ['简易制作'] } } },
    SceneNoticeRewardsConfirmWithAnchor: { next: ['SceneNoticeRewardsConfirmWithAnchorClick'] },
    SceneNoticeRewardsConfirmWithAnchorClick: {},
    SceneAnyEnterWorld: {},
    ItemTransfer: { next: ['ItemTransferStart', 'ItemTransferAfterStart'] },
    ItemTransferStart: {},
    ItemTransferAfterStart: {},
    ItemTransferInBackpack: {},
  };
}

function makeMxuConfig() {
  return {
    settings: {
      theme: 'dark',
      hotkeys: { globalEnabled: true, screenshot: 'F8' },
      preActionConnectDelaySec: 12,
    },
    instances: [{ id: 'instance-1', name: '日常' }],
  };
}

function createReleaseFixture() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'maaend-locale-release-'));
  writeJson(path.join(root, 'interface.json'), makeInterface());
  writeJson(path.join(root, 'tasks', 'pretasks', 'LaunchGamePC.json'), makePretaskPc());
  writeJson(path.join(root, 'tasks', 'pretasks', 'LaunchCloudWeb.json'), makePretaskCloud());
  writeJson(path.join(root, 'tasks', 'Crafting.json'), makeCraftingData());
  writeJson(path.join(root, 'tasks', 'ItemTransfer.json'), makeItemTransferData());
  writeJson(path.join(root, 'resource', 'pipeline', 'nodes.json'), makeSharedNodes());
  writeJson(path.join(root, 'resource_adb', 'pipeline', 'nodes.json'), {});
  writeJson(path.join(root, 'config', 'mxu-MaaEnd.json'), makeMxuConfig());
  fs.mkdirSync(path.join(root, 'agent'), { recursive: true });
  fs.writeFileSync(path.join(root, 'agent', 'go-service.exe'), '', 'utf8');
  return root;
}

// 源码/资源分离布局：interface.json 在 assets 下、pipeline 为多个独立文件（没有 nodes.json）。
function createSourceFixture() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'maaend-locale-source-'));
  const assets = path.join(root, 'assets');
  writeJson(path.join(assets, 'interface.json'), makeInterface());
  writeJson(path.join(assets, 'tasks', 'pretasks', 'LaunchGamePC.json'), makePretaskPc());
  writeJson(path.join(assets, 'tasks', 'pretasks', 'LaunchCloudWeb.json'), makePretaskCloud());
  writeJson(path.join(assets, 'tasks', 'Crafting.json'), makeCraftingData());
  writeJson(path.join(assets, 'tasks', 'ItemTransfer.json'), makeItemTransferData());
  writeJson(path.join(assets, 'resource', 'pipeline', 'Crafting.json'), {
    CraftingStart: {},
    CraftingEnterMenu: {},
  });
  writeJson(path.join(assets, 'resource', 'pipeline', 'Shared.json'), makeSharedNodes());
  writeJson(path.join(assets, 'resource_adb', 'pipeline', 'Crafting.json'), {});
  writeJson(path.join(root, 'config', 'mxu-MaaEnd.json'), makeMxuConfig());
  return root;
}

function interfaceFile(root) {
  const direct = path.join(root, 'interface.json');
  return fs.existsSync(direct) ? direct : path.join(root, 'assets', 'interface.json');
}

function localeDir(root) {
  return path.join(path.dirname(interfaceFile(root)), 'locales', 'interface');
}

function localeFile(root, lang) {
  return path.join(localeDir(root), lang + '.json');
}

function setLanguages(root, languages, files = {}) {
  const file = interfaceFile(root);
  const intf = readJson(file);
  intf.languages = languages;
  writeJson(file, intf);
  fs.mkdirSync(localeDir(root), { recursive: true });
  for (const [lang, text] of Object.entries(files)) {
    fs.writeFileSync(localeFile(root, lang), text, 'utf8');
  }
}

// 生成一个“官方自带内容”的 locale 文件原文（默认 4 空格缩进、LF、末尾换行）。
function officialLocaleText(lang, options = {}) {
  const nl = options.crlf ? '\r\n' : '\n';
  const data = {
    'task.Crafting.label': OFFICIAL_NATIVE_LABEL[lang],
    'task.Crafting.description': `Native ${lang} description`,
    'option.LaunchGamePCRegion.cases.CN.label': `国服 (${lang})`,
    ...(options.extra || {}),
  };
  const text = JSON.stringify(data, null, 4).split('\n').join(nl) + nl;
  return (options.bom ? '\uFEFF' : '') + text;
}

// 在工具追加块的最后一行之后、根对象结束前，按“独立行”追加官方新增键。
function appendOfficialAfterLastKey(file, entries) {
  const text = readText(file);
  const nl = text.includes('\r\n') ? '\r\n' : '\n';
  const block = entries
    .map(([key, value]) => `${JSON.stringify(key)}: ${JSON.stringify(value)}`)
    .join(',' + nl + '    ');
  const next = text.replace(/(\r?\n)([ \t]*)}(\s*)$/, (m, lead, indent, tail) => {
    return `,${nl}${indent}${block}${nl}${indent}}${tail}`;
  });
  assert.notEqual(next, text, 'appendOfficialAfterLastKey 未能定位根对象结尾');
  fs.writeFileSync(file, next, 'utf8');
  return next;
}

// ---------------------------------------------------------------------------
// 任务 / 语言 / 清理断言
// ---------------------------------------------------------------------------

function assertImports(root, expected) {
  const intf = readJson(interfaceFile(root));
  const actual = (intf.import || [])
    .filter((item) => /MaaEndPatcher/i.test(String(item)))
    .sort();
  assert.deepEqual(actual, [...expected].sort(), 'interface 中本工具导入项集合不符');
}

function assertLaunchLocalized(root, lang) {
  const data = readJson(path.join(root, 'tasks', LAUNCH_TASK_FILE));
  assert.deepEqual(
    data.task.map((item) => item.label),
    ['$task.PatcherLaunchGamePC.label', '$task.PatcherLaunchCloudWeb.label']
  );
  assert.deepEqual(
    data.task.map((item) => item.description),
    ['$task.PatcherLaunchGamePC.description', '$task.PatcherLaunchCloudWeb.description']
  );
  const option = data.option && data.option[LAUNCH_REGION_OPTION];
  assert.ok(option, '应生成启动区服选项');
  assert.equal(option.label, '$option.MaaEndPatcherLaunchGamePCRegion.label');
  assert.equal(option.description, '$option.MaaEndPatcherLaunchGamePCRegion.description');
  assert.deepEqual(
    option.cases.map((item) => item.label),
    ['国服', '国际服', 'Steam']
  );

  // 任务引用的每个翻译键都必须在语言文件中真实存在且是本工具文案，不能是原始键名。
  const locale = parseLocaleFile(localeFile(root, lang));
  for (const key of LAUNCH_KEYS) {
    assert.equal(typeof locale[key], 'string', `${lang} 缺少 ${key}`);
    assert.notEqual(locale[key], key);
  }
  assert.equal(locale['task.PatcherLaunchGamePC.label'], EXPECTED_LABELS[lang][0]);
  assert.equal(locale['task.PatcherLaunchCloudWeb.label'], EXPECTED_LABELS[lang][1]);
  assert.equal(locale['option.MaaEndPatcherLaunchGamePCRegion.label'], EXPECTED_LABELS[lang][4]);
}

function assertLegacyLocalized(root, lang) {
  const data = readJson(path.join(root, 'tasks', LEGACY_TASK_FILE));
  assert.deepEqual(
    data.task.map((item) => item.label),
    ['$task.LegacyCrafting.label', '$task.SimpleProductionBatchStart.label']
  );
  assert.deepEqual(
    data.task.map((item) => item.description),
    ['$task.LegacyCrafting.description', '$task.SimpleProductionBatchStart.description']
  );
  const locale = parseLocaleFile(localeFile(root, lang));
  for (const key of LEGACY_KEYS) {
    assert.equal(typeof locale[key], 'string', `${lang} 缺少 ${key}`);
    assert.notEqual(locale[key], key);
  }
  assert.equal(locale['task.LegacyCrafting.label'], EXPECTED_LABELS[lang][2]);
  assert.equal(locale['task.SimpleProductionBatchStart.label'], EXPECTED_LABELS[lang][3]);
}

function assertNoDollarLookup(data, label) {
  assert.doesNotMatch(JSON.stringify(data), /\$(?:task|option)\./, `${label} 不应出现未解析的 $task/$option 引用`);
}

function assertLaunchBuiltin(root) {
  const data = readJson(path.join(root, 'tasks', LAUNCH_TASK_FILE));
  assert.deepEqual(
    data.task.map((item) => item.label),
    [BUILTIN.launchPcLabel, BUILTIN.launchCloudLabel],
    '语言注入不可用时应保留内置中文启动任务文案'
  );
  for (const item of data.task) {
    assert.equal(typeof item.description, 'string');
    assert.ok(item.description.length > 20, '应保留完整的中文描述而非键名');
    assert.ok(!item.description.startsWith('$'), '描述不应是 $task 原始键');
  }
  const option = data.option && data.option[LAUNCH_REGION_OPTION];
  assert.ok(option, '即使回退中文也应生成启动区服选项');
  assert.equal(option.label, BUILTIN.regionLabel);
  assert.equal(typeof option.description, 'string');
  assert.ok(option.description.length > 20);
  assert.ok(!option.description.startsWith('$'));
  assert.deepEqual(
    option.cases.map((item) => item.label),
    ['国服', '国际服', 'Steam']
  );
  assertNoDollarLookup(data, '启动任务 JSON');
}

function assertLegacyBuiltin(root) {
  const data = readJson(path.join(root, 'tasks', LEGACY_TASK_FILE));
  assert.deepEqual(
    data.task.map((item) => item.label),
    [BUILTIN.legacyCraftLabel, BUILTIN.legacyBatchLabel],
    '语言注入不可用时应保留内置中文旧版制作任务文案'
  );
  for (const item of data.task) {
    assert.equal(typeof item.description, 'string');
    assert.ok(item.description.length > 20);
    assert.ok(!item.description.startsWith('$'), '描述不应是 $task 原始键');
  }
  assertNoDollarLookup(data, '旧版制作任务 JSON');
}

// 断言某个语言文件中的工具键集合恰好等于所启用的分组，并校验关键标签。
function assertLocaleGroups(root, lang, groups) {
  const expectedKeys = [
    ...(groups.includes('launch') ? LAUNCH_KEYS : []),
    ...(groups.includes('legacy') ? LEGACY_KEYS : []),
  ].sort();
  const data = parseLocaleFile(localeFile(root, lang));
  assert.deepEqual(toolKeysIn(data), expectedKeys, `${lang} 中本工具键集合应恰为 [${groups.join('+') || '无'}]`);
  for (const key of expectedKeys) {
    assert.equal(typeof data[key], 'string', `${lang}: ${key} 应为非空字符串`);
    assert.ok(data[key].length > 0);
    assert.notEqual(data[key], key);
  }
  if (groups.includes('launch')) {
    assert.equal(data['task.PatcherLaunchGamePC.label'], EXPECTED_LABELS[lang][0]);
    assert.equal(data['task.PatcherLaunchCloudWeb.label'], EXPECTED_LABELS[lang][1]);
    assert.equal(data['option.MaaEndPatcherLaunchGamePCRegion.label'], EXPECTED_LABELS[lang][4]);
  }
  if (groups.includes('legacy')) {
    assert.equal(data['task.LegacyCrafting.label'], EXPECTED_LABELS[lang][2]);
    assert.equal(data['task.SimpleProductionBatchStart.label'], EXPECTED_LABELS[lang][3]);
  }
  return data;
}

function assertNoToolLocaleKeys(root, languages) {
  for (const lang of languages) {
    const data = parseLocaleFile(localeFile(root, lang));
    assert.deepEqual(toolKeysIn(data), [], `${lang} 不应残留本工具语言键`);
  }
}

function assertGeneratedTasksAbsent(root, base = root) {
  assert.equal(fs.existsSync(path.join(base, 'tasks', LAUNCH_TASK_FILE)), false, '启动任务文件应已删除');
  assert.equal(fs.existsSync(path.join(base, 'tasks', LEGACY_TASK_FILE)), false, '旧版制作任务文件应已删除');
}

function assertNoLaunchHelper(root, base = root) {
  assert.equal(fs.existsSync(path.join(base, 'resource', LAUNCH_HELPER_FILE)), false, 'ps1 辅助脚本应已删除');
  assert.equal(fs.existsSync(path.join(base, 'resource', LAUNCH_HELPER_VBS)), false, 'VBS 外壳应已删除');
}

function assertNoSeparatePipelines(root, base = root) {
  assert.equal(
    fs.existsSync(path.join(base, 'resource', 'pipeline', LAUNCH_PIPELINE_FILE)),
    false,
    '独立启动 pipeline 应已删除'
  );
  assert.equal(
    fs.existsSync(path.join(base, 'resource', 'pipeline', LEGACY_PIPELINE_FILE)),
    false,
    '独立旧版制作 pipeline 应已删除'
  );
  assert.equal(
    fs.existsSync(path.join(base, 'resource_adb', 'pipeline', LEGACY_ADB_PIPELINE_FILE)),
    false,
    '独立 ADB 覆盖 pipeline 应已删除'
  );
}

function assertNoPatcherNodes(nodesFile) {
  if (!fs.existsSync(nodesFile)) return;
  const data = readJson(nodesFile);
  const toolNodes = Object.keys(data).filter((key) => /^MaaEndPatcher/.test(key));
  assert.deepEqual(toolNodes, [], `${path.basename(nodesFile)} 不应残留本工具节点`);
}

function assertNoPatcherMeta(root) {
  assert.equal(fs.existsSync(path.join(root, 'cache', 'maaend-patcher-version.json')), false, '版本元数据应已删除');
}

function assertNoPatcherImports(root) {
  assertImports(root, []);
}

function backupNames(root) {
  const dir = path.join(root, 'cache', 'maaend-patcher-backup');
  return fs.existsSync(dir) ? fs.readdirSync(dir).sort() : [];
}

// 工作区快照（跳过 cache，因为备份本来就会保留/增加）。
function snapshotTree(root) {
  const result = {};
  const walk = (dir) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        if (dir === root && entry.name === 'cache') continue;
        walk(full);
      } else {
        result[path.relative(root, full)] = fs.readFileSync(full).toString('base64');
      }
    }
  };
  walk(root);
  return result;
}

// 用公开的生成器推导内置中文文案，用来模拟“工具键已由上一次运行写入”的 locale 文件。
function zhBuiltinMessages() {
  const launch = buildLaunchTasks({ pcAvailable: true, cloudAvailable: true, useLocaleKeys: false });
  const legacy = buildLegacyTasks([], [], false);
  const region = buildLaunchRegionOption(undefined, undefined, false);
  return {
    'task.PatcherLaunchGamePC.label': launch.task[0].label,
    'task.PatcherLaunchGamePC.description': launch.task[0].description,
    'task.PatcherLaunchCloudWeb.label': launch.task[1].label,
    'task.PatcherLaunchCloudWeb.description': launch.task[1].description,
    'task.LegacyCrafting.label': legacy.task[0].label,
    'task.LegacyCrafting.description': legacy.task[0].description,
    'task.SimpleProductionBatchStart.label': legacy.task[1].label,
    'task.SimpleProductionBatchStart.description': legacy.task[1].description,
    'option.MaaEndPatcherLaunchGamePCRegion.label': region.label,
    'option.MaaEndPatcherLaunchGamePCRegion.description': region.description,
  };
}

// ===========================================================================
// 1. interface.languages 的形态与 locale 文件格式边界
// ===========================================================================

test('未配置或非对象 interface.languages：launch/legacy 均回退内置中文，不写 $ 原始键', (t) => {
  const variants = [
    ['缺少 languages 字段', undefined],
    ['空对象 {}', {}],
    ['空数组 []', []],
    ['null', null],
    ['字符串 "zh_cn"', 'zh_cn'],
  ];
  for (const [name, languages] of variants) {
    const root = freshRoot(t);
    const intfFile = path.join(root, 'interface.json');
    const intf = readJson(intfFile);
    if (languages === undefined) delete intf.languages;
    else intf.languages = languages;
    writeJson(intfFile, intf);

    const res = runOk(root, ['--launch-order', '--legacy-crafting'], name);
    assertLaunchBuiltin(root);
    assertLegacyBuiltin(root);
    assert.equal(fs.existsSync(path.join(root, 'locales')), false, `${name}: 不应创建语言目录`);
    assert.deepEqual(readJson(intfFile).languages, languages, `${name}: languages 字段不应被改写`);

    const rr = runOk(root, ['--restore-all'], name);
    assertGeneratedTasksAbsent(root);
    assertImports(root, []);
    assert.deepEqual(readJson(intfFile).languages, languages);
    assert.equal(fs.existsSync(path.join(root, 'locales')), false);
    assert.match(res.log + '\n' + rr.log, /保留内置中文|未内置|无需|还原/);
  }
});

test('未知语言 fr_fr（文件存在或缺失）：全部回退内置中文，且不改写任何已配置语言文件', (t) => {
  const frText = '{\n    "task.Crafting.label": "🧪Création simple"\n}\n';
  const zhText = '{\n    "task.Crafting.label": "🧪简易制作"\n}\n';
  const cases = [
    { name: '仅 fr_fr（文件存在）', langs: { fr_fr: 'locales/interface/fr_fr.json' }, files: { fr_fr: frText } },
    { name: 'zh_cn + fr_fr', langs: { zh_cn: FIVE_LANGUAGES.zh_cn, fr_fr: 'locales/interface/fr_fr.json' }, files: { zh_cn: zhText, fr_fr: frText } },
    { name: '仅 fr_fr（文件缺失）', langs: { fr_fr: 'locales/interface/fr_fr.json' }, files: {} },
  ];
  for (const item of cases) {
    const root = freshRoot(t);
    setLanguages(root, item.langs, item.files);
    const before = {};
    for (const lang of Object.keys(item.files)) before[lang] = readText(localeFile(root, lang));

    const res = runOk(root, ['--launch-order', '--legacy-crafting'], item.name);
    assertLaunchBuiltin(root);
    assertLegacyBuiltin(root);
    assert.match(res.log, /未内置|unsupported|保留内置中文/);
    assert.match(res.log, /fr_fr/);
    for (const lang of Object.keys(item.files)) {
      assert.equal(readText(localeFile(root, lang)), before[lang], `${item.name}: ${lang} 不应被部分注入`);
    }
    assert.equal(fs.existsSync(localeFile(root, 'fr_fr')), Object.prototype.hasOwnProperty.call(item.files, 'fr_fr'));
    assertImports(root, [LAUNCH_IMPORT, LEGACY_IMPORT]);

    runOk(root, ['--restore-all'], item.name);
    for (const lang of Object.keys(item.files)) {
      assert.equal(readText(localeFile(root, lang)), before[lang], `${item.name}: 还原后 ${lang} 仍应逐字节不变`);
    }
    assertGeneratedTasksAbsent(root);
    assertImports(root, []);
  }
});

test('部分语言文件缺失：可写语言仅补键、任务回退中文；补齐缺失文件后重试切换翻译键并逐字节还原', (t) => {
  const root = freshRoot(t);
  const zhOriginal =
    '{\n    "task.Crafting.label": "🧪简易制作",\n    "task.Crafting.description": "原生描述",\n    "task.OfficialKeep": "keep"\n}\n';
  const enOriginal = '{\n    "task.Crafting.label": "🧪Simple Crafting",\n    "task.OfficialKeep": "keep"\n}\n';
  setLanguages(
    root,
    { zh_cn: FIVE_LANGUAGES.zh_cn, en_us: FIVE_LANGUAGES.en_us },
    { zh_cn: zhOriginal }
  );
  const zhFile = localeFile(root, 'zh_cn');
  const enFile = localeFile(root, 'en_us');

  const first = runOk(root, ['--launch-order', '--legacy-crafting']);
  assert.equal(fs.existsSync(enFile), false, '缺失的 en_us 文件不应被凭空创建');
  // 只要有一个语言失败，所有新增任务都必须回退内置中文，不能出现半个 $task 原始键。
  assertLaunchBuiltin(root);
  assertLegacyBuiltin(root);
  assert.match(first.log, /en_us/);
  assert.match(first.log, /保留内置中文/);
  // 现有实现仍会向可写的 zh_cn 追加上两组键（仅未被任务引用）；还原时必须能清掉。
  assertLocaleGroups(root, 'zh_cn', ['launch', 'legacy']);
  const zhAfterFirst = readText(zhFile);
  assert.notEqual(zhAfterFirst, zhOriginal);
  assert.deepEqual(JSON.parse(zhAfterFirst)['task.OfficialKeep'], 'keep');
  assertImports(root, [LAUNCH_IMPORT, LEGACY_IMPORT]);

  // 补齐缺失文件后重试：任务切换为翻译键，已注入的 zh_cn 不重复写入/重排。
  fs.writeFileSync(enFile, enOriginal, 'utf8');
  runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchLocalized(root, 'zh_cn');
  assertLaunchLocalized(root, 'en_us');
  assertLegacyLocalized(root, 'zh_cn');
  assertLegacyLocalized(root, 'en_us');
  assertLocaleGroups(root, 'zh_cn', ['launch', 'legacy']);
  assertLocaleGroups(root, 'en_us', ['launch', 'legacy']);
  assert.equal(readText(zhFile), zhAfterFirst, 'zh_cn 已含全部键时不应再次改写');
  const enPatched = parseLocaleFile(enFile);
  assert.equal(enPatched['task.Crafting.label'], '🧪Simple Crafting');
  assert.equal(enPatched['task.OfficialKeep'], 'keep');

  runOk(root, ['--restore-all']);
  assert.equal(readText(zhFile), zhOriginal, 'zh_cn 应逐字节恢复');
  assert.equal(readText(enFile), enOriginal, 'en_us 应逐字节恢复');
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherMeta(root);
  assertImports(root, []);
});

test('空文件、仅空白、仅 BOM、截断或损坏 JSON：注入回退中文且不改写原文件', (t) => {
  const variants = [
    ['空文件', ''],
    ['仅空白', '  \n\t\n'],
    ['仅 BOM', '\uFEFF'],
    ['截断 JSON', '{ "task.Crafting.label": "x"'],
    ['BOM + 坏 JSON', '\uFEFF{"a": }'],
  ];
  for (const [name, content] of variants) {
    const root = freshRoot(t);
    setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: content });
    const file = localeFile(root, 'zh_cn');

    const res = runOk(root, ['--launch-order', '--legacy-crafting'], name);
    assertLaunchBuiltin(root);
    assertLegacyBuiltin(root);
    assert.equal(readText(file), content, `${name}: 不应改写无法解析的文件`);
    assert.match(res.log, /invalid-json|保留内置中文/);
    assert.deepEqual(
      fs.readdirSync(localeDir(root)).filter((item) => item.includes('.tmp')),
      [],
      `${name}: 不应残留写入临时文件`
    );

    runOk(root, ['--restore-all'], name);
    assert.equal(readText(file), content, `${name}: 还原后仍保持原字节`);
    assertGeneratedTasksAbsent(root);
    assertImports(root, []);
  }
});

test('合法但非对象的 JSON（数组/null/字符串/数字）：回退中文且不改写文件', (t) => {
  for (const content of ['[]', 'null', '"text"', '42', 'true']) {
    const root = freshRoot(t);
    setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: content });
    const file = localeFile(root, 'zh_cn');

    const res = runOk(root, ['--launch-order', '--legacy-crafting'], `locale=${content}`);
    assertLaunchBuiltin(root);
    assertLegacyBuiltin(root);
    assert.equal(readText(file), content);
    assert.match(res.log, /not-object|保留内置中文/);
    assert.match(res.log, /invalid-json|保留内置中文/);
    runOk(root, ['--restore-all']);
    assert.equal(readText(file), content);
    assertGeneratedTasksAbsent(root);
  }
});

test('损坏 locale 修复后重试：任务从内置中文切换到翻译键，还原恢复修复后的原文件', (t) => {
  const root = freshRoot(t);
  const broken = '{\n    "task.Crafting.label": "🧪简易制作",\n    "task.Broken":\n';
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: broken });
  const file = localeFile(root, 'zh_cn');

  runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchBuiltin(root);
  assertLegacyBuiltin(root);

  // 仍是坏文件时重复应用：保持中文回退且不改坏文件。
  const again = runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchBuiltin(root);
  assertLegacyBuiltin(root);
  assert.equal(readText(file), broken);
  assert.match(again.log, /已存在且为最新|跳过|保留内置中文/);

  const fixed = '{\n    "task.Crafting.label": "🧪简易制作"\n}\n';
  fs.writeFileSync(file, fixed, 'utf8');
  const retry = runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchLocalized(root, 'zh_cn');
  assertLegacyLocalized(root, 'zh_cn');
  assertLocaleGroups(root, 'zh_cn', ['launch', 'legacy']);
  assert.match(retry.log, /已补充 zh_cn 任务文案/);
  assert.notEqual(readText(file), fixed);

  runOk(root, ['--restore-all']);
  assert.equal(readText(file), fixed, '修复后的原文件应逐字节恢复');
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherMeta(root);
  assertImports(root, []);
});

test('JSONC 注释或尾随逗号的 locale：注入安全回退中文、不改写文件，还原不破坏文件', (t) => {
  const variants = [
    ['行注释', '{\n    // 官方注释\n    "task.Crafting.label": "x"\n}\n'],
    ['块注释', '{\n    /* 官方注释 */\n    "task.Crafting.label": "x"\n}\n'],
    ['尾随逗号', '{\n    "task.Crafting.label": "x",\n}\n'],
  ];
  for (const [name, content] of variants) {
    const root = freshRoot(t);
    setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: content });
    const file = localeFile(root, 'zh_cn');
    const res = runOk(root, ['--launch-order', '--legacy-crafting'], name);
    assertLaunchBuiltin(root);
    assertLegacyBuiltin(root);
    assert.equal(readText(file), content, `${name}: 语言文件只接受严格 JSON，不应改写`);
    assert.match(res.log, /invalid-json|保留内置中文/);
    runOk(root, ['--restore-all']);
    assert.equal(readText(file), content);
    assertGeneratedTasksAbsent(root);
    assertImports(root, []);
  }
});

test('interface.languages 中非字符串/空路径条目被忽略，有效 zh_cn 仍正常注入', (t) => {
  const root = freshRoot(t);
  const original = officialLocaleText('zh_cn');
  setLanguages(
    root,
    {
      zh_cn: FIVE_LANGUAGES.zh_cn,
      en_us: null,
      ja_jp: '',
      ko_kr: 42,
      zh_tw: { path: 'locales/interface/zh_tw.json' },
    },
    { zh_cn: original }
  );
  runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchLocalized(root, 'zh_cn');
  assertLegacyLocalized(root, 'zh_cn');
  assertLocaleGroups(root, 'zh_cn', ['launch', 'legacy']);
  assert.equal(fs.existsSync(localeFile(root, 'en_us')), false);
  assert.equal(fs.existsSync(localeFile(root, 'ja_jp')), false);
  assert.equal(fs.existsSync(localeFile(root, 'ko_kr')), false);
  runOk(root, ['--restore-all']);
  assert.equal(readText(localeFile(root, 'zh_cn')), original);
});

test('空对象 {} 与紧凑单行 JSON：注入有效且保留官方键，还原后语义完全一致', (t) => {
  // 空对象
  {
    const root = freshRoot(t);
    setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: '{}' });
    const file = localeFile(root, 'zh_cn');
    runOk(root, ['--launch-order', '--legacy-crafting']);
    assertLaunchLocalized(root, 'zh_cn');
    assertLegacyLocalized(root, 'zh_cn');
    assertLocaleGroups(root, 'zh_cn', ['launch', 'legacy']);
    runOk(root, ['--restore-all']);
    assert.deepEqual(parseLocaleFile(file), {}, '空对象还原后应仍为空对象');
    assert.deepEqual(toolKeysIn(parseLocaleFile(file)), []);
    assertGeneratedTasksAbsent(root);
  }
  // 紧凑单行 + 嵌套对象 + 值里含 } 与 //（不能误判为注释/结尾）
  {
    const root = freshRoot(t);
    const original =
      '{"task.Crafting.label":"🧪简易制作","nested":{"v":"} in string","url":"https://example.com/a//b","quote":"\\"q\\""},"count":3}';
    const expected = JSON.parse(original);
    setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
    const file = localeFile(root, 'zh_cn');
    runOk(root, ['--launch-order', '--legacy-crafting']);
    assertLaunchLocalized(root, 'zh_cn');
    assertLegacyLocalized(root, 'zh_cn');
    const patched = parseLocaleFile(file);
    assert.equal(patched['task.Crafting.label'], '🧪简易制作');
    assert.deepEqual(patched.nested, expected.nested);
    assert.equal(patched.count, 3);
    assert.equal(toolKeysIn(patched).length, ALL_KEYS.length);
    const afterPatch = readText(file);
    assert.ok(afterPatch.startsWith('{"task.Crafting.label":"🧪简易制作",'), '官方紧凑前缀应保留');

    runOk(root, ['--restore-all']);
    const restored = parseLocaleFile(file);
    assert.deepEqual(restored, expected, '紧凑 JSON 还原后语义应与原文完全一致');
    assert.deepEqual(toolKeysIn(restored), []);
    assertGeneratedTasksAbsent(root);
  }
});

// F3 回归（2026-12-19 修复）：空对象与无末尾换行的单行紧凑 JSON 在 apply 时保持单行（mergeLocaleKeys 紧凑分支），
// restore 时由 removeLocalePropertyFromText 精准删属性，最终逐字节恢复。
test('紧凑单行 JSON 与空对象：apply 保持单行，restore 后逐字节恢复', (t) => {
  const cases = ['{}', '{"task.Crafting.label":"x"}'];
  for (const original of cases) {
    const root = freshRoot(t);
    setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
    const file = localeFile(root, 'zh_cn');
    runOk(root, ['--launch-order']);
    const patchedText = readText(file);
    assert.equal(
      patchedText.includes('\n'),
      false,
      `紧凑 JSON apply 后应保持单行: ${JSON.stringify(patchedText.slice(0, 120))}`
    );
    assert.equal(toolKeysIn(parseLocaleFile(file)).length, LAUNCH_KEYS.length);
    runOk(root, ['--restore-all']);
    assert.equal(readText(file), original, `紧凑 JSON 还原后应逐字节一致: ${JSON.stringify(original)}`);
    assertGeneratedTasksAbsent(root);
  }
});

// F3b 回归（2026-12-19 修复）：mergeLocaleKeys 改为按根对象 {...} 内是否含换行判断紧凑单行，
// 因此带末尾 LF/CRLF（以及 BOM）的单行紧凑 JSON 也能保持单行，restore 后逐字节恢复。
test('单行紧凑 JSON 带末尾换行（LF/CRLF/BOM）：apply 保持单行，restore 后逐字节恢复', (t) => {
    const cases = [
      '{"task.Crafting.label":"x"}\n',
      '{"task.Crafting.label":"x"}\r\n',
      '{}\n',
      '{}\r\n',
      '\uFEFF{"task.Crafting.label":"x"}\n',
    ];
    const observed = [];
    for (const original of cases) {
      const root = freshRoot(t);
      setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
      const file = localeFile(root, 'zh_cn');
      runOk(root, ['--launch-order']);
      const patched = readText(file);
      assert.equal(
        (patched.match(/\n/g) || []).length,
        (original.match(/\n/g) || []).length,
        `紧凑 JSON apply 后换行数应保持: ${JSON.stringify(patched.slice(0, 160))}`
      );
      runOk(root, ['--restore-all']);
      const after = readText(file);
      observed.push({
        original: JSON.stringify(original),
        appliedNewlines: (patched.match(/\n/g) || []).length,
        after: JSON.stringify(after),
        bytesEqual: after === original,
        parsedOriginal: JSON.stringify(parseLocaleText(original)),
        parsedAfter: JSON.stringify(parseLocaleText(after)),
      });
    }
    assert.deepEqual(
      observed.filter((item) => !item.bytesEqual),
      [],
      `带末尾换行的紧凑 JSON 还原后格式漂移: ${JSON.stringify(observed)}`
    );
  });

test('BOM + CRLF + 含 } 与 // 的字符串：注入保留 BOM/CRLF 与官方内容，还原逐字节一致', (t) => {
  const root = freshRoot(t);
  const original =
    '\uFEFF' +
    [
      '{',
      '    "task.Crafting.label": "🧪简易制作",',
      '    "weird": { "text": "包含 } 与 // 与 \\"引号\\"", "url": "https://example.com/a//b" },',
      '    "n": 1',
      '}',
      '',
    ].join('\r\n');
  assert.doesNotThrow(() => JSON.parse(stripBom(original)));
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
  const file = localeFile(root, 'zh_cn');

  runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchLocalized(root, 'zh_cn');
  assertLegacyLocalized(root, 'zh_cn');
  const patchedText = readText(file);
  assert.equal(patchedText.charCodeAt(0), 0xfeff, 'BOM 应保留');
  assert.equal(patchedText.replace(/\r\n/g, '').includes('\n'), false, '不应混入裸 LF');
  const patched = parseLocaleText(patchedText);
  assert.equal(toolKeysIn(patched).length, ALL_KEYS.length);
  assert.deepEqual(patched.weird, {
    text: '包含 } 与 // 与 "引号"',
    url: 'https://example.com/a//b',
  });
  assert.equal(patched.n, 1);

  runOk(root, ['--restore-all']);
  assert.equal(readText(file), original, 'BOM+CRLF 原始文件应逐字节恢复');
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherMeta(root);
  assertImports(root, []);
});

test('BOM 文件的工具键值不匹配：重写修复译值、保留 BOM 与官方内容，还原后仅清除工具键', (t) => {
  const root = freshRoot(t);
  const original =
    '\uFEFF{\n    "task.Crafting.label": "🧪简易制作",\n    "task.LegacyCrafting.label": "旧的错误译值",\n    "task.OfficialKeep": "keep"\n}\n';
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
  const file = localeFile(root, 'zh_cn');

  const res = runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchLocalized(root, 'zh_cn');
  assertLegacyLocalized(root, 'zh_cn');
  const patchedText = readText(file);
  assert.equal(patchedText.charCodeAt(0), 0xfeff, '重写路径也应保留 BOM');
  assert.notEqual(patchedText.charCodeAt(1), 0xfeff, '不应重复写入 BOM');
  const patched = parseLocaleText(patchedText);
  assert.equal(patched['task.LegacyCrafting.label'], EXPECTED_LABELS.zh_cn[2], '错误译值应被修复');
  assert.equal(patched['task.Crafting.label'], '🧪简易制作');
  assert.equal(patched['task.OfficialKeep'], 'keep');
  assert.match(res.log, /已补充 zh_cn 任务文案/);

  runOk(root, ['--restore-all']);
  const restoredText = readText(file);
  assert.equal(restoredText.charCodeAt(0), 0xfeff);
  assert.notEqual(restoredText.charCodeAt(1), 0xfeff);
  const restored = parseLocaleText(restoredText);
  assert.deepEqual(toolKeysIn(restored), []);
  assert.equal(restored['task.Crafting.label'], '🧪简易制作');
  assert.equal(restored['task.OfficialKeep'], 'keep');
  assert.equal(restored['task.LegacyCrafting.label'], undefined, '被修复的工具键也应按工具键清除');
});

test('locale 已含全部正确工具键：直接使用翻译键、零改写零备份；还原仅删工具键', (t) => {
  const root = freshRoot(t);
  const messages = zhBuiltinMessages();
  // 校验生成器的内置中文与 zh_cn 译文一致（不一致会导致每次运行都重写语言文件）。
  assert.equal(toolKeysIn(messages).length, ALL_KEYS.length);
  const originalData = {
    'task.Crafting.label': '🧪简易制作',
    'task.OfficialKeep': 'keep',
    ...messages,
  };
  const original = JSON.stringify(originalData, null, 4) + '\n';
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
  const file = localeFile(root, 'zh_cn');

  const res = runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchLocalized(root, 'zh_cn');
  assertLegacyLocalized(root, 'zh_cn');
  assert.equal(readText(file), original, '已含正确键时不应改写语言文件');
  assert.deepEqual(
    backupNames(root).filter((name) => name.endsWith('zh_cn.json')),
    [],
    '不应为未改写的语言文件创建备份'
  );
  assert.doesNotMatch(res.log, /已补充 zh_cn 任务文案/);

  runOk(root, ['--restore-all']);
  const expectedAfter = JSON.stringify(
    { 'task.Crafting.label': '🧪简易制作', 'task.OfficialKeep': 'keep' },
    null,
    4
  ) + '\n';
  assert.equal(readText(file), expectedAfter, '只移除了本工具键，官方键与格式保留');
  assertGeneratedTasksAbsent(root);
});

// ===========================================================================
// 2. 官方更新与分组增删 / 幂等
// ===========================================================================

test('仅应用 launch：只增 launch 键与启动产物；撤销后语言文件逐字节恢复，不留 legacy 痕迹', (t) => {
  const root = freshRoot(t);
  const originalByLang = {
    zh_cn: officialLocaleText('zh_cn'),
    en_us: officialLocaleText('en_us'),
  };
  setLanguages(
    root,
    { zh_cn: FIVE_LANGUAGES.zh_cn, en_us: FIVE_LANGUAGES.en_us },
    originalByLang
  );

  runOk(root, ['--launch-order']);
  for (const lang of ['zh_cn', 'en_us']) {
    assertLaunchLocalized(root, lang);
    assertLocaleGroups(root, lang, ['launch']);
    assert.equal(parseLocaleFile(localeFile(root, lang))['task.Crafting.label'], OFFICIAL_NATIVE_LABEL[lang]);
  }
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), true);
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_FILE)), true);
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_VBS)), true);
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), false, '不应生成旧版制作任务');
  assert.equal(fs.existsSync(path.join(root, 'resource_adb', 'pipeline', LEGACY_ADB_PIPELINE_FILE)), false);
  assertImports(root, [LAUNCH_IMPORT]);
  const nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assert.ok(nodes.MaaEndPatcherLaunchGamePCStart, '应写入启动节点');
  assert.equal(
    Object.keys(nodes).some((key) => key.startsWith('MaaEndPatcherLegacy')),
    false,
    '不应写入旧版制作节点'
  );

  runOk(root, ['--revert-launch-order']);
  for (const lang of ['zh_cn', 'en_us']) {
    assert.equal(readText(localeFile(root, lang)), originalByLang[lang], `${lang} 应逐字节恢复`);
  }
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherNodes(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assertImports(root, []);
});

test('仅应用 legacy：只增 legacy 键与旧版任务；撤销后逐字节恢复，不创建启动产物', (t) => {
  const root = freshRoot(t);
  const originalByLang = {
    zh_cn: officialLocaleText('zh_cn'),
    ja_jp: officialLocaleText('ja_jp'),
  };
  setLanguages(
    root,
    { zh_cn: FIVE_LANGUAGES.zh_cn, ja_jp: FIVE_LANGUAGES.ja_jp },
    originalByLang
  );

  runOk(root, ['--legacy-crafting']);
  for (const lang of ['zh_cn', 'ja_jp']) {
    assertLegacyLocalized(root, lang);
    assertLocaleGroups(root, lang, ['legacy']);
    assert.equal(parseLocaleFile(localeFile(root, lang))['task.Crafting.label'], OFFICIAL_NATIVE_LABEL[lang]);
  }
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), true);
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), false, '不应生成启动任务');
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_FILE)), false, '不应生成 ps1');
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_VBS)), false, '不应生成 VBS');
  assertImports(root, [LEGACY_IMPORT]);
  const nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assert.ok(nodes.MaaEndPatcherLegacyCrafting_Start);
  assert.equal(
    Object.keys(nodes).some((key) => key.startsWith('MaaEndPatcherLaunch')),
    false,
    '不应写入启动节点'
  );

  runOk(root, ['--revert-legacy-crafting']);
  for (const lang of ['zh_cn', 'ja_jp']) {
    assert.equal(readText(localeFile(root, lang)), originalByLang[lang], `${lang} 应逐字节恢复`);
  }
  assertGeneratedTasksAbsent(root);
  assertNoPatcherNodes(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assertImports(root, []);
});

test('分组交替增删：revert 一个功能不删另一功能文案，反复应用/撤销后最终逐字节恢复', (t) => {
  const root = freshRoot(t);
  const originalByLang = {
    zh_cn: officialLocaleText('zh_cn'),
    en_us: officialLocaleText('en_us'),
  };
  setLanguages(
    root,
    { zh_cn: FIVE_LANGUAGES.zh_cn, en_us: FIVE_LANGUAGES.en_us },
    originalByLang
  );
  const both = ['zh_cn', 'en_us'];

  // 1) 仅 launch
  runOk(root, ['--launch-order']);
  for (const lang of both) {
    assertLaunchLocalized(root, lang);
    assertLocaleGroups(root, lang, ['launch']);
  }
  // 2) 追加 legacy
  runOk(root, ['--legacy-crafting']);
  for (const lang of both) {
    assertLaunchLocalized(root, lang);
    assertLegacyLocalized(root, lang);
    assertLocaleGroups(root, lang, ['launch', 'legacy']);
  }
  // 3) 只撤销 launch：legacy 文案与任务必须继续可用
  runOk(root, ['--revert-launch-order']);
  for (const lang of both) {
    assertLegacyLocalized(root, lang);
    assertLocaleGroups(root, lang, ['legacy']);
    const data = parseLocaleFile(localeFile(root, lang));
    for (const key of LAUNCH_KEYS) assert.equal(data[key], undefined, `${lang}: launch 键应被移除`);
    assert.equal(data['task.Crafting.label'], OFFICIAL_NATIVE_LABEL[lang]);
  }
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), true, 'legacy 任务应保留');
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), false);
  assertNoLaunchHelper(root);
  assertImports(root, [LEGACY_IMPORT]);
  // 4) 重新应用 launch（此时文件里只有 legacy 键在末尾）
  runOk(root, ['--launch-order']);
  for (const lang of both) {
    assertLaunchLocalized(root, lang);
    assertLegacyLocalized(root, lang);
    assertLocaleGroups(root, lang, ['launch', 'legacy']);
  }
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), true);
  assertImports(root, [LAUNCH_IMPORT, LEGACY_IMPORT]);
  // 5) 只撤销 legacy：launch 文案与任务必须继续可用
  runOk(root, ['--revert-legacy-crafting']);
  for (const lang of both) {
    assertLaunchLocalized(root, lang);
    assertLocaleGroups(root, lang, ['launch']);
    const data = parseLocaleFile(localeFile(root, lang));
    for (const key of LEGACY_KEYS) assert.equal(data[key], undefined, `${lang}: legacy 键应被移除`);
  }
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), true, 'launch 任务应保留');
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), false);
  assertImports(root, [LAUNCH_IMPORT]);
  // 6) 最后撤销 launch：两个语言文件都应逐字节恢复
  runOk(root, ['--revert-launch-order']);
  for (const lang of both) {
    assert.equal(readText(localeFile(root, lang)), originalByLang[lang], `${lang} 应逐字节恢复`);
  }
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherNodes(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assertImports(root, []);
});

test('重复应用幂等：5 语言下第二次不改任何文件、不增备份、不重复键', (t) => {
  const root = freshRoot(t);
  const originalByLang = {};
  for (const lang of FIVE_LANG_CODES) originalByLang[lang] = officialLocaleText(lang);
  setLanguages(root, FIVE_LANGUAGES, originalByLang);

  const first = runOk(root, ['--launch-order', '--legacy-crafting']);
  for (const lang of FIVE_LANG_CODES) {
    assertLocaleGroups(root, lang, ['launch', 'legacy']);
    assert.equal(parseLocaleFile(localeFile(root, lang))['task.Crafting.label'], OFFICIAL_NATIVE_LABEL[lang]);
  }
  const backupDir = path.join(root, 'cache', 'maaend-patcher-backup');
  const backupsBefore = backupNames(root);
  const snapshotBefore = snapshotTree(root);
  assert.ok(backupsBefore.length > 0);
  assert.match(first.log, /已补充 zh_cn 任务文案/);

  const second = runOk(root, ['--launch-order', '--legacy-crafting']);
  assert.match(second.log, /已存在且为最新|already-patched|无需修改/);
  assert.deepEqual(snapshotTree(root), snapshotBefore, '第二次应用不应改动任何工作区文件');
  assert.deepEqual(backupNames(root), backupsBefore, '第二次应用不应新增备份');
  for (const lang of FIVE_LANG_CODES) {
    const data = parseLocaleFile(localeFile(root, lang));
    assert.equal(Object.keys(data).filter((key) => TOOL_KEY_RE.test(key)).length, ALL_KEYS.length, '不应重复键');
  }

  runOk(root, ['--restore-all']);
  for (const lang of FIVE_LANG_CODES) {
    assert.equal(readText(localeFile(root, lang)), originalByLang[lang], `${lang} 应逐字节恢复`);
  }
  assert.ok(fs.readdirSync(backupDir).length >= backupsBefore.length, '备份目录应保留');
});

test('官方更新：新增独立行键、改原生键并追加到工具键之后；revert-launch 只删 launch 组，restore-all 清尽并保留更新', (t) => {
  const root = freshRoot(t);
  const original = officialLocaleText('zh_cn', { extra: { 'task.OfficialExisting': 'official old' } });
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
  const file = localeFile(root, 'zh_cn');

  runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchLocalized(root, 'zh_cn');
  assertLegacyLocalized(root, 'zh_cn');

  // 模拟官方更新：在工具追加块之后（独立行）新增键、追加另一个键，并修改原生键。
  let text = appendOfficialAfterLastKey(file, [
    ['task.OfficialNew', '官方新增 } 值'],
    ['task.Crafting.newKey', 'Native update'],
  ]);
  text = text.replace('"task.Crafting.label": "🧪简易制作"', '"task.Crafting.label": "🧪官方新版"');
  assert.doesNotThrow(() => JSON.parse(text), '模拟官方更新后的文件必须合法');
  fs.writeFileSync(file, text, 'utf8');

  // 只撤销 launch：launch 键应消失，legacy 键、官方新增键与原生更新都应保留。
  runOk(root, ['--revert-launch-order']);
  let data = parseLocaleFile(file);
  assert.deepEqual(toolKeysIn(data), [...LEGACY_KEYS].sort(), '应只剩 legacy 组键');
  assert.equal(data['task.OfficialNew'], '官方新增 } 值');
  assert.equal(data['task.Crafting.newKey'], 'Native update');
  assert.equal(data['task.Crafting.label'], '🧪官方新版');
  assert.equal(data['task.OfficialExisting'], 'official old');
  assertLegacyLocalized(root, 'zh_cn');
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), true);
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), false);

  // 一键还原：legacy 键清除，全部官方更新保留。
  runOk(root, ['--restore-all']);
  data = parseLocaleFile(file);
  assert.deepEqual(toolKeysIn(data), []);
  assert.equal(data['task.OfficialNew'], '官方新增 } 值');
  assert.equal(data['task.Crafting.newKey'], 'Native update');
  assert.equal(data['task.Crafting.label'], '🧪官方新版');
  assert.equal(data['task.OfficialExisting'], 'official old');
  assert.equal(data['task.Crafting.description'], 'Native zh_cn description');
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherMeta(root);
  assertImports(root, []);
});

test('官方更新整文件重写（排序美化或压缩单行）：restore-all 清除工具键并保留所有官方键值', (t) => {
  const modes = ['sorted-pretty', 'minified'];
  for (const mode of modes) {
    const root = freshRoot(t);
    const original = officialLocaleText('zh_cn', { extra: { 'task.OfficialExisting': 'official old' } });
    setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
    const file = localeFile(root, 'zh_cn');
    runOk(root, ['--launch-order', '--legacy-crafting']);

    const data = parseLocaleFile(file);
    data['task.Crafting.label'] = '🧪官方新版';
    data['task.Crafting.newKey'] = 'Native update';
    data['task.OfficialNew'] = '官方新增';
    if (mode === 'sorted-pretty') {
      const sorted = {};
      for (const key of Object.keys(data).sort()) sorted[key] = data[key];
      fs.writeFileSync(file, JSON.stringify(sorted, null, 4) + '\n', 'utf8');
    } else if (mode === 'minified') {
      fs.writeFileSync(file, JSON.stringify(data), 'utf8');
    }
    const updated = parseLocaleFile(file);
    assert.equal(toolKeysIn(updated).length, ALL_KEYS.length, '更新后工具键仍在（保证测试的是清除逻辑）');

    runOk(root, ['--restore-all'], mode);
    const after = parseLocaleFile(file);
    assert.deepEqual(toolKeysIn(after), [], `${mode}: 工具键应清除`);
    assert.equal(after['task.Crafting.label'], '🧪官方新版');
    assert.equal(after['task.Crafting.newKey'], 'Native update');
    assert.equal(after['task.OfficialNew'], '官方新增');
    assert.equal(after['task.OfficialExisting'], 'official old');
    assert.equal(after['task.Crafting.description'], 'Native zh_cn description');
    assertGeneratedTasksAbsent(root);
    assertNoLaunchHelper(root);
    assertNoPatcherMeta(root);
    assertImports(root, []);
  }
});

test('官方修改本工具键的值：restore-all 仍按工具键清除，且保留其它官方更新', (t) => {
  const root = freshRoot(t);
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: officialLocaleText('zh_cn') });
  const file = localeFile(root, 'zh_cn');
  runOk(root, ['--launch-order', '--legacy-crafting']);

  const data = parseLocaleFile(file);
  data['task.LegacyCrafting.label'] = '官方改译的旧版制作';
  data['task.OfficialNew'] = '官方新增';
  data['task.Crafting.label'] = '🧪官方新版';
  fs.writeFileSync(file, JSON.stringify(data, null, 4) + '\n', 'utf8');

  runOk(root, ['--restore-all']);
  const after = parseLocaleFile(file);
  assert.deepEqual(toolKeysIn(after), [], '名字属于本工具命名空间的键应整体清除');
  assert.equal(after['task.Crafting.label'], '🧪官方新版');
  assert.equal(after['task.OfficialNew'], '官方新增');
  assert.equal(after['task.Crafting.description'], 'Native zh_cn description');
});

// F1 回归（2026-12-19 修复）：官方在某个工具键所在行后面同一行追加新官方键，或多键一行的紧凑格式让工具键排在行首时，
// removeLocaleKeys 通过 removeLocalePropertyFromText 精准删除属性，不再整行吞掉同行官方键。
test('官方在工具键同一行后追加官方键时，restore 精准清除工具键并保留同行官方键', (t) => {
    const scenarios = [
      {
        name: '同行追加到最后一个工具键之后',
        mutate(file) {
          const text = readText(file);
          const next = text.replace(/(\r?\n)([ \t]*)}(\s*)$/, (m, lead, indent, tail) => {
            return `, "task.OfficialNew": "官方新增"${lead}${indent}}${tail}`;
          });
          assert.notEqual(next, text);
          fs.writeFileSync(file, next, 'utf8');
        },
      },
      {
        name: '多键一行的官方重排（工具键在行首，同一行后面是官方键）',
        mutate(file) {
          const text = readText(file);
          const next = text.replace(
            /(\r?\n)([ \t]*)("task\.LegacyCrafting\.label": [^\r\n]+),/,
            '$1$2$3, "task.OfficialNew": "官方新增",'
          );
          assert.notEqual(next, text);
          fs.writeFileSync(file, next, 'utf8');
        },
      },
    ];
    const observed = [];
    for (const scenario of scenarios) {
      const root = freshRoot(t);
      setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: officialLocaleText('zh_cn') });
      const file = localeFile(root, 'zh_cn');
      runOk(root, ['--launch-order', '--legacy-crafting']);
      scenario.mutate(file);
      // 前置条件：模拟官方更新后的 locale 是合法 JSON，且确实包含新官方键。
      assert.doesNotThrow(() => JSON.parse(readText(file)), `${scenario.name}: 变异文件应合法`);
      assert.equal(parseLocaleFile(file)['task.OfficialNew'], '官方新增');
      const res = runOk(root, ['--restore-all'], scenario.name);
      assert.doesNotMatch(res.log, /移除 zh_cn 任务文案失败|存在失败项/, `${scenario.name}: 不应有清理警告/失败`);
      const after = parseLocaleFile(file);
      observed.push({
        name: scenario.name,
        code: res.code,
        toolKeysLeft: toolKeysIn(after),
        officialNew: after['task.OfficialNew'],
        afterText: readText(file),
      });
    }
    assert.deepEqual(
      observed.map((item) => ({ name: item.name, officialNew: item.officialNew, toolKeysLeft: item.toolKeysLeft })),
      scenarios.map((scenario) => ({ name: scenario.name, officialNew: '官方新增', toolKeysLeft: [] })),
      `同行官方键应保留且工具键应清除。实际: ${JSON.stringify(observed)}`
    );
  });

// F2 回归（2026-12-19 修复）：官方更新给 locale 加入 JSONC 注释后，removeLocaleKeys 用 parseJsonc 解析并精准删属性，
// 保留官方键与注释；成功日志包含“（JSONC，保留注释）”。彻底不可解析的损坏文件会 warn（见后面的破坏文件用例）。
// 注：mergeLocaleKeys 仍只接受严格 JSON；注释在 apply 前存在时安全回退中文且不改写文件（已有前面的通过用例）。
test('官方更新向 locale 加入 JSONC 注释后，restore 清除工具键并保留官方键与注释', (t) => {
    const root = freshRoot(t);
    const original = officialLocaleText('zh_cn', { extra: { 'task.OfficialExisting': 'official old' } });
    setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
    const file = localeFile(root, 'zh_cn');
    runOk(root, ['--launch-order', '--legacy-crafting']);

    // 模拟官方更新：新增官方键，并在根对象结束前加入一行官方注释（合法 JSONC）。
    let text = readText(file);
    text = text.replace(/(\r?\n)([ \t]*)}(\s*)$/, (m, lead, indent, tail) => {
      return `,\n${indent}"task.OfficialNew": "官方新增"\n${indent}// 官方新增注释\n${indent}}${tail}`;
    });
    assert.doesNotThrow(() => parseJsonc(text), '模拟官方更新后的文件应能被 JSONC 解析器解析');
    fs.writeFileSync(file, text, 'utf8');

    const res = runOk(root, ['--restore-all']);
    const afterText = readText(file);
    const parsed = parseJsonc(afterText);
    const jsoncLogged = res.log.includes('已移除 zh_cn 的补丁任务文案（JSONC，保留注释）');
    assert.doesNotMatch(res.log, /移除 zh_cn 任务文案失败|存在失败项/);
    assert.deepEqual(
      {
        toolKeysLeft: toolKeysIn(parsed),
        officialNew: parsed['task.OfficialNew'],
        commentKept: afterText.includes('// 官方新增注释'),
        jsoncLogged,
      },
      { toolKeysLeft: [], officialNew: '官方新增', commentKept: true, jsoncLogged: true },
      `JSONC 注释 locale 的还原结果不符。实际: ${JSON.stringify({
        toolKeysLeft: toolKeysIn(parsed),
        officialNew: parsed['task.OfficialNew'],
        commentKept: afterText.includes('// 官方新增注释'),
        jsoncLogged,
      })}；afterText=${JSON.stringify(afterText.slice(-500))}`
    );
    assert.equal(parsed['task.OfficialExisting'], 'official old', '官方原有键值应保留');
    assert.equal(parsed['task.Crafting.description'], 'Native zh_cn description');
    assertGeneratedTasksAbsent(root);
    assertNoLaunchHelper(root);
    assertNoPatcherMeta(root);
    assertImports(root, []);
  });

test('BOM + CRLF 文件经官方更新新增键/改值后：restore-all 保留更新、清除工具键并保持 BOM/CRLF', (t) => {
  const root = freshRoot(t);
  const original = officialLocaleText('zh_cn', {
    bom: true,
    crlf: true,
    extra: { 'task.OfficialExisting': 'official old' },
  });
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
  const file = localeFile(root, 'zh_cn');
  runOk(root, ['--launch-order', '--legacy-crafting']);

  appendOfficialAfterLastKey(file, [['task.OfficialNew', '官方新增 } 值']]);
  let text = readText(file);
  text = text.replace('"task.Crafting.label": "🧪简易制作"', '"task.Crafting.label": "🧪官方新版"');
  assert.doesNotThrow(() => JSON.parse(stripBom(text)), '官方更新后的 CRLF 文件应合法');
  fs.writeFileSync(file, text, 'utf8');
  const updatedBytes = readText(file);

  runOk(root, ['--restore-all']);
  const restoredText = readText(file);
  assert.notEqual(restoredText, updatedBytes);
  assert.equal(restoredText.charCodeAt(0), 0xfeff, 'BOM 应保留');
  assert.equal(restoredText.replace(/\r\n/g, '').includes('\n'), false, '不应混入裸 LF');
  const data = parseLocaleText(restoredText);
  assert.deepEqual(toolKeysIn(data), []);
  assert.equal(data['task.OfficialNew'], '官方新增 } 值');
  assert.equal(data['task.Crafting.label'], '🧪官方新版');
  assert.equal(data['task.OfficialExisting'], 'official old');
  assert.equal(data['task.Crafting.description'], 'Native zh_cn description');
  assertGeneratedTasksAbsent(root);
  assertNoPatcherMeta(root);
  assertImports(root, []);
});

// ===========================================================================
// 3. 语言注入失败与重试
// ===========================================================================

test('只读 locale（Windows）：注入失败回退中文、不改只读文件、无 tmp 残留；恢复权限后重试成功并还原', (t) => {
  if (process.platform !== 'win32') return t.skip('Windows 文件只读属性语义测试');
  const root = createReleaseFixture();
  const originalByLang = {
    zh_cn: officialLocaleText('zh_cn'),
    en_us: officialLocaleText('en_us'),
  };
  setLanguages(
    root,
    { zh_cn: FIVE_LANGUAGES.zh_cn, en_us: FIVE_LANGUAGES.en_us },
    originalByLang
  );
  const zhFile = localeFile(root, 'zh_cn');
  const enFile = localeFile(root, 'en_us');
  t.after(() => {
    try {
      fs.chmodSync(enFile, 0o666);
    } catch (_) {
      // 已可写
    }
    fs.rmSync(root, { recursive: true, force: true });
  });
  fs.chmodSync(enFile, 0o444);

  // 只读文件在 Windows 上 rename 覆盖失败 → 整个语言注入视为失败 → 任务回退中文。
  const res = runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLaunchBuiltin(root);
  assertLegacyBuiltin(root);
  assert.equal(readText(enFile), originalByLang.en_us, '只读文件不应被改写');
  assert.match(res.log, /en_us/);
  assert.match(res.log, /保留内置中文/);
  assert.match(res.log, /EPERM|EACCES|失败/);
  // 可写的 zh_cn 仍会补入两组键（未使用，等待重试）；还原时必须能清除。
  assertLocaleGroups(root, 'zh_cn', ['launch', 'legacy']);
  assert.deepEqual(
    fs.readdirSync(localeDir(root)).filter((name) => name.includes('.tmp')),
    [],
    '失败的原子写入不应留下临时文件'
  );
  assertImports(root, [LAUNCH_IMPORT, LEGACY_IMPORT]);

  // 恢复写权限后重试：任务切换为翻译键，两份语言文件均补齐。
  fs.chmodSync(enFile, 0o666);
  const retry = runOk(root, ['--launch-order', '--legacy-crafting']);
  assert.match(retry.log, /已补充 en_us 任务文案/);
  for (const lang of ['zh_cn', 'en_us']) {
    assertLaunchLocalized(root, lang);
    assertLegacyLocalized(root, lang);
    assertLocaleGroups(root, lang, ['launch', 'legacy']);
  }

  runOk(root, ['--restore-all']);
  assert.equal(readText(zhFile), originalByLang.zh_cn, 'zh_cn 应逐字节恢复');
  assert.equal(readText(enFile), originalByLang.en_us, 'en_us 应逐字节恢复');
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherMeta(root);
  assertImports(root, []);
});

test('apply 后 locale 变只读：restore-all 保留原文件并告警（尽力而为）；恢复权限后重试可清理并还原', (t) => {
  if (process.platform !== 'win32') return t.skip('Windows 文件只读属性语义测试');
  const root = createReleaseFixture();
  const original = officialLocaleText('zh_cn');
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
  const file = localeFile(root, 'zh_cn');
  t.after(() => {
    try {
      fs.chmodSync(file, 0o666);
    } catch (_) {
      // 已可写
    }
    fs.rmSync(root, { recursive: true, force: true });
  });
  runOk(root, ['--launch-order', '--legacy-crafting']);
  const patched = readText(file);
  assert.equal(toolKeysIn(parseLocaleText(patched)).length, ALL_KEYS.length);
  fs.chmodSync(file, 0o444);

  // 当前实现把语言清理当作尽力而为：任务/脚本/导入仍被清理，但无法删键，只打 warn 并仍报“已还原”。
  const first = runOk(root, ['--restore-all']);
  assert.match(first.log, /移除 zh_cn 任务文案失败/);
  assert.match(first.log, /\[已还原\] restore-all/);
  assert.equal(readText(file), patched, '只读 locale 不应被破坏或截断');
  assert.equal(toolKeysIn(parseLocaleText(readText(file))).length, ALL_KEYS.length, '只读期间工具键暂时残留');
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherMeta(root);
  assertImports(root, []);

  // 恢复权限后再次一键还原：残留键应被清除，文件逐字节恢复。
  fs.chmodSync(file, 0o666);
  const second = runOk(root, ['--restore-all']);
  assert.match(second.log, /\[已还原\] restore-all/);
  assert.equal(readText(file), original, '恢复权限后再次还原应逐字节恢复语言文件');
  assertGeneratedTasksAbsent(root);
  assertImports(root, []);
});

test('apply 后 locale 被破坏为不可解析文本：restore-all 发出警告、保留损坏文件并仍清理其它产物', (t) => {
  const root = freshRoot(t);
  const original = officialLocaleText('zh_cn');
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: original });
  const file = localeFile(root, 'zh_cn');
  runOk(root, ['--launch-order', '--legacy-crafting']);
  const patched = readText(file);
  const corrupt = patched.slice(0, Math.max(0, patched.length - 40));
  assert.throws(() => parseJsonc(corrupt), '测试构造的损坏文本应无法被 JSON/JSONC 解析');
  assert.ok(corrupt.includes('task.PatcherLaunchGamePC.label'), '损坏文件应仍含工具键文本，确保不是空文件场景');
  fs.writeFileSync(file, corrupt, 'utf8');

  const res = runOk(root, ['--restore-all']);
  assert.match(res.log, /移除 zh_cn 任务文案失败: 语言文件不是可解析的 JSON\/JSONC/);
  assert.equal(readText(file), corrupt, '不可解析的 locale 不应被覆盖或截断');
  assert.match(res.log, /\[已还原\] restore-all/);
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoPatcherMeta(root);
  assertImports(root, []);
});

// ===========================================================================
// 4. 一键还原全链路（release / 源码分离布局 / MaaEnd 官方更新）
// ===========================================================================

test('一键还原全链路（release 合并 nodes 布局）：5 语言、VBS/ps1、任务、nodes、imports、meta、版本、延迟 12→10→12', (t) => {
  const root = freshRoot(t);
  const originalByLang = {};
  for (const lang of FIVE_LANG_CODES) {
    originalByLang[lang] =
      lang === 'zh_tw' ? officialLocaleText(lang, { bom: true, crlf: true }) : officialLocaleText(lang);
  }
  setLanguages(root, FIVE_LANGUAGES, originalByLang);
  const intfFile = interfaceFile(root);
  const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
  const nodesFile = path.join(root, 'resource', 'pipeline', 'nodes.json');
  const itemFile = path.join(root, 'tasks', 'ItemTransfer.json');
  const originalIntf = readJson(intfFile);
  const originalConfig = readJson(configFile);
  const originalNodes = readJson(nodesFile);
  const originalItem = readJson(itemFile);

  runOk(root, ['--all', '--connect-delay=10']);
  // ---- 应用后的完整状态 ----
  let intf = readJson(intfFile);
  assert.equal(intf.version, 'v3.6.0-custom.3');
  assertImports(root, [LAUNCH_IMPORT, LEGACY_IMPORT]);
  for (const lang of FIVE_LANG_CODES) {
    assertLaunchLocalized(root, lang);
    assertLegacyLocalized(root, lang);
    assertLocaleGroups(root, lang, ['launch', 'legacy']);
  }
  let config = readJson(configFile);
  assert.equal(config.settings.preActionConnectDelaySec, 10, '连接延迟应被设为 10');
  assert.equal(config.settings.hotkeys.globalEnabled, false, '--all 应关闭全局快捷键');
  assert.equal(config.settings.hotkeys.screenshot, 'F8');
  assert.deepEqual(config.instances, originalConfig.instances);
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), true);
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), true);
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_FILE)), true);
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_VBS)), true);
  assert.equal(readText(path.join(root, 'resource', LAUNCH_HELPER_FILE)).charCodeAt(0), 0xfeff, 'ps1 应带 BOM');
  assert.match(readText(path.join(root, 'resource', LAUNCH_HELPER_VBS)), /WScript\.Shell|wscript|Scripting\.FileSystemObject/);
  assert.equal(fs.existsSync(path.join(root, 'cache', 'maaend-patcher-version.json')), true, '应用后应存在版本元数据');
  let nodes = readJson(nodesFile);
  assert.ok(Object.keys(nodes).some((key) => key.startsWith('MaaEndPatcherLaunch')));
  assert.ok(Object.keys(nodes).some((key) => key.startsWith('MaaEndPatcherLegacy')));
  assert.ok(Array.isArray(nodes.ItemTransfer.next) && nodes.ItemTransfer.next.includes('ItemTransferInBackpack'));
  assert.equal(readJson(itemFile).option.AutoTeleport.default_case, 'No');

  // ---- 一键还原 ----
  const restore = runOk(root, ['--restore-all']);
  assert.doesNotMatch(restore.log, /\[失败\]|存在失败项/);
  intf = readJson(intfFile);
  assert.deepEqual(intf, originalIntf, 'interface.json 应恢复（版本、imports、languages 均保留）');
  config = readJson(configFile);
  assert.deepEqual(config, originalConfig, 'MXU 配置应恢复：连接延迟 12、全局快捷键 true、其它字段保留');
  assert.deepEqual(originalConfig.settings.preActionConnectDelaySec, 12);
  assert.equal(config.settings.preActionConnectDelaySec, 12, '连接延迟应恢复为原值 12 而不是删除/保留 10');
  for (const lang of FIVE_LANG_CODES) {
    assert.equal(readText(localeFile(root, lang)), originalByLang[lang], `${lang} 语言文件应逐字节恢复`);
  }
  assertGeneratedTasksAbsent(root);
  assertNoLaunchHelper(root);
  assertNoSeparatePipelines(root);
  assertNoPatcherMeta(root);
  assertNoPatcherImports(root);
  nodes = readJson(nodesFile);
  assert.deepEqual(nodes, originalNodes, 'nodes.json 应恢复为原始结构（无工具节点、无传送分支）');
  assert.deepEqual(Object.keys(nodes).filter((key) => key.startsWith('MaaEndPatcher')), []);
  assert.deepEqual(readJson(itemFile), originalItem, 'ItemTransfer.json 应恢复（无 AutoTeleport）');
  assert.ok(
    backupNames(root).length > 0 && fs.existsSync(path.join(root, 'cache', 'maaend-patcher-backup')),
    '备份目录与备份文件应保留'
  );

  // ---- 二次一键还原应幂等无改动 ----
  const beforeSecond = snapshotTree(root);
  const second = runOk(root, ['--restore-all']);
  assert.equal(second.code, 0);
  assert.match(second.log, /没有需要还原|已是|跳过|无需/);
  assert.deepEqual(snapshotTree(root), beforeSecond, '第二次一键还原不应改动任何工作区文件');
});

test('MaaEnd 更新 interface 到新版本后 restore-all 不回滚版本，并清理生成的启动/旧版任务与脚本', (t) => {
  const modes = ['保留本工具 imports 的官方更新', '官方整份覆盖 interface（imports 已无工具项）'];
  for (const mode of modes) {
    const root = freshRoot(t);
    const originalByLang = {
      zh_cn: officialLocaleText('zh_cn'),
      en_us: officialLocaleText('en_us'),
    };
    setLanguages(
      root,
      { zh_cn: FIVE_LANGUAGES.zh_cn, en_us: FIVE_LANGUAGES.en_us },
      originalByLang
    );
    const intfFile = interfaceFile(root);
    const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
    const originalConfig = readJson(configFile);
    const originalIntf = readJson(intfFile);

    runOk(root, ['--all', '--connect-delay=10']);
    assert.equal(readJson(intfFile).version, 'v3.6.0-custom.3');

    // 模拟 MaaEnd 官方发布 v3.7.0 并写入新版本：版本号变化、新增官方字段、官方 locale 更新。
    const updated = readJson(intfFile);
    updated.version = 'v3.7.0';
    updated.officialNewField = 'from-3.7.0';
    if (mode === modes[1]) updated.import = originalIntf.import.slice();
    writeJson(intfFile, updated);
    for (const lang of ['zh_cn', 'en_us']) {
      if (mode === modes[0]) {
        const data = parseLocaleFile(localeFile(root, lang));
        data['task.Crafting.label'] = `官方 3.7.0 文案 (${lang})`;
        data['task.OfficialNew'] = '官方新增';
        fs.writeFileSync(localeFile(root, lang), JSON.stringify(data, null, 4) + '\n', 'utf8');
      } else {
        const text = officialLocaleText(lang, {
          extra: {
            'task.Crafting.label': `官方 3.7.0 文案 (${lang})`,
            'task.OfficialNew': '官方新增',
          },
        });
        fs.writeFileSync(localeFile(root, lang), text, 'utf8');
      }
    }

    const res = runOk(root, ['--restore-all'], mode);
    assert.doesNotMatch(res.log, /\[失败\]|存在失败项/);
    const afterIntf = readJson(intfFile);
    assert.equal(afterIntf.version, 'v3.7.0', `${mode}: 官方更新后的版本号不能被回退`);
    assert.equal(afterIntf.officialNewField, 'from-3.7.0', `${mode}: 官方新增字段应保留`);
    assert.equal(afterIntf.name, 'MaaEnd');
    assert.deepEqual(afterIntf.languages, originalIntf.languages, `${mode}: languages 配置应保留`);
    assertNoPatcherImports(root);
    assertGeneratedTasksAbsent(root);
    assertNoLaunchHelper(root);
    assertNoSeparatePipelines(root);
    assertNoPatcherMeta(root);
    const afterConfig = readJson(configFile);
    assert.deepEqual(afterConfig, originalConfig, `${mode}: MXU 配置应还原（延迟 10→12、快捷键恢复）`);
    for (const lang of ['zh_cn', 'en_us']) {
      const data = parseLocaleFile(localeFile(root, lang));
      assert.deepEqual(toolKeysIn(data), [], `${mode}/${lang}: 工具键应清除`);
      assert.equal(data['task.Crafting.label'], `官方 3.7.0 文案 (${lang})`, `${mode}/${lang}: 官方译文更新应保留`);
      assert.equal(data['task.OfficialNew'], '官方新增', `${mode}/${lang}: 官方新增键应保留`);
      assert.equal(data['task.Crafting.description'], `Native ${lang} description`);
    }
  }
});

// F4 回归（2026-12-19 修复）：版本 meta 新增 officialFingerprint（canonical interface 去掉 version 与 Patcher imports 的 SHA256）。
// 若用户先把 beta 切成 stable（v3.6.0），随后 MaaEnd 官方真正发布同号 v3.6.0 并覆盖 interface.json，
// 指纹变化使 restore-all 跳过版本回退并 warn，保留官方正式版；指纹一致时仍正常恢复到切换前版本。
test('MaaEnd 官方发布与已切换版本同号的正式版后，restore-all 跳过版本回退；正常场景仍恢复原版本', (t) => {
  // 1) 同号官方 GA 更新：interface 官方内容变化 → 指纹不匹配 → 跳过并保留官方 v3.6.0。
  const root = freshRoot(t);
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: officialLocaleText('zh_cn') });
  const intfFile = interfaceFile(root);
  const locale = localeFile(root, 'zh_cn');
  const metaFile = path.join(root, 'cache', 'maaend-patcher-version.json');

  runOk(root, ['--version-status=stable']);
  assert.equal(readJson(intfFile).version, 'v3.6.0');
  const meta = readJson(metaFile);
  assert.equal(meta.currentVersion, 'v3.6.0');
  assert.equal(typeof meta.officialFingerprint, 'string');
  assert.equal(meta.officialFingerprint.length, 64, 'meta 应记录 SHA256 官方内容指纹');

  // 模拟官方 v3.6.0 正式版覆盖：版本号相同，但新增官方字段/译文（说明 interface 确实被官方更新过）。
  const intf = readJson(intfFile);
  intf.version = 'v3.6.0';
  intf.officialNewField = 'from-3.6.0-ga';
  writeJson(intfFile, intf);
  const data = parseLocaleFile(locale);
  data['task.Crafting.label'] = '官方 GA 文案';
  data['task.NewInGA'] = 'GA new';
  fs.writeFileSync(locale, JSON.stringify(data, null, 4) + '\n', 'utf8');

  const res = runOk(root, ['--restore-all']);
  assert.match(
    res.log,
    /检测到 interface\.json 在版本状态切换后被 MaaEnd 官方更新，跳过版本回退以保留新版内容/,
    '应明确警告因官方更新而跳过版本回退'
  );
  const after = readJson(intfFile);
  assert.equal(after.officialNewField, 'from-3.6.0-ga', '官方字段应保留');
  assert.equal(parseLocaleFile(locale)['task.Crafting.label'], '官方 GA 文案', '官方译文应保留');
  assert.equal(parseLocaleFile(locale)['task.NewInGA'], 'GA new');
  assert.equal(after.version, 'v3.6.0', `官方同号正式版更新后版本应保持 v3.6.0；实际=${after.version}`);
  assert.equal(fs.existsSync(metaFile), false, '还原清理后版本元数据应删除');
  assertGeneratedTasksAbsent(root);
  assertImports(root, []);

  // 2) 指纹一致（接口内容未被官方改动）：正常恢复切换前版本。
  const normalRoot = freshRoot(t);
  setLanguages(normalRoot, { zh_cn: FIVE_LANGUAGES.zh_cn }, { zh_cn: officialLocaleText('zh_cn') });
  const normalIntfFile = interfaceFile(normalRoot);
  const normalMetaFile = path.join(normalRoot, 'cache', 'maaend-patcher-version.json');
  runOk(normalRoot, ['--version-status=stable']);
  assert.equal(readJson(normalIntfFile).version, 'v3.6.0');
  assert.equal(readJson(normalMetaFile).officialFingerprint.length, 64);
  const normal = runOk(normalRoot, ['--restore-all']);
  assert.doesNotMatch(normal.log, /检测到 interface\.json 在版本状态切换后被 MaaEnd 官方更新/);
  assert.equal(
    readJson(normalIntfFile).version,
    'v3.6.0-beta.3',
    '指纹一致时应恢复为切换前版本'
  );
  assert.equal(fs.existsSync(normalMetaFile), false);
});

test('源码/资源分离布局：一键还原清理独立 pipeline、ADB 覆盖、helper/VBS、任务、locale、meta 与延迟，并保留官方文件', (t) => {
  const root = freshRoot(t, createSourceFixture);
  const base = path.join(root, 'assets');
  const originalByLang = {
    zh_cn: officialLocaleText('zh_cn'),
    en_us: officialLocaleText('en_us'),
  };
  setLanguages(root, { zh_cn: FIVE_LANGUAGES.zh_cn, en_us: FIVE_LANGUAGES.en_us }, originalByLang);
  const intfFile = interfaceFile(root);
  const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
  const originalIntf = readJson(intfFile);
  const originalConfig = readJson(configFile);
  const officialPipeline = {
    crafting: readText(path.join(base, 'resource', 'pipeline', 'Crafting.json')),
    shared: readText(path.join(base, 'resource', 'pipeline', 'Shared.json')),
    adb: readText(path.join(base, 'resource_adb', 'pipeline', 'Crafting.json')),
  };

  runOk(root, ['--all', '--connect-delay=10']);
  // 独立 pipeline 模式：没有 nodes.json，工具把节点写进独立文件。
  assert.equal(fs.existsSync(path.join(base, 'resource', 'pipeline', 'nodes.json')), false);
  assert.equal(fs.existsSync(path.join(base, 'resource', 'pipeline', LAUNCH_PIPELINE_FILE)), true);
  assert.equal(fs.existsSync(path.join(base, 'resource', 'pipeline', LEGACY_PIPELINE_FILE)), true);
  assert.equal(fs.existsSync(path.join(base, 'resource_adb', 'pipeline', LEGACY_ADB_PIPELINE_FILE)), true);
  assert.equal(fs.existsSync(path.join(base, 'tasks', LAUNCH_TASK_FILE)), true);
  assert.equal(fs.existsSync(path.join(base, 'tasks', LEGACY_TASK_FILE)), true);
  assert.equal(fs.existsSync(path.join(base, 'resource', LAUNCH_HELPER_FILE)), true);
  assert.equal(fs.existsSync(path.join(base, 'resource', LAUNCH_HELPER_VBS)), true);
  assertLocaleGroups(root, 'zh_cn', ['launch', 'legacy']);
  assertLocaleGroups(root, 'en_us', ['launch', 'legacy']);
  assert.equal(readJson(intfFile).version, 'v3.6.0-custom.3');
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 10);
  assert.equal(fs.existsSync(path.join(root, 'cache', 'maaend-patcher-version.json')), true);

  const res = runOk(root, ['--restore-all']);
  assert.doesNotMatch(res.log, /\[失败\]|存在失败项/);
  assertGeneratedTasksAbsent(root, base);
  assertNoLaunchHelper(root, base);
  assertNoSeparatePipelines(root, base);
  assertNoPatcherMeta(root);
  assertNoPatcherImports(root);
  assert.deepEqual(readJson(intfFile), originalIntf, '源码布局 interface.json 应还原（版本与 imports）');
  assert.deepEqual(readJson(configFile), originalConfig, 'MXU 配置应还原（延迟 12、快捷键）');
  for (const lang of ['zh_cn', 'en_us']) {
    assert.equal(readText(localeFile(root, lang)), originalByLang[lang], `${lang} 应逐字节恢复`);
  }
  // 官方独立 pipeline 文件必须原样保留，不能被“一键还原清理”误删/改写。
  assert.equal(readText(path.join(base, 'resource', 'pipeline', 'Crafting.json')), officialPipeline.crafting);
  assert.equal(readText(path.join(base, 'resource', 'pipeline', 'Shared.json')), officialPipeline.shared);
  assert.equal(readText(path.join(base, 'resource_adb', 'pipeline', 'Crafting.json')), officialPipeline.adb);
  assert.equal(fs.existsSync(path.join(base, 'resource', 'pipeline', 'nodes.json')), false);
});

// ===========================================================================
// 5. 其它可能被问到的边界：先作为通过用例记录当前行为
// ===========================================================================

test('官方更新语言列表后：仅仍列出的语言会被清理，旧语言文件中的工具键残留（残余风险记录）', (t) => {
  const root = freshRoot(t);
  const zhOriginal = officialLocaleText('zh_cn');
  const enOriginal = officialLocaleText('en_us');
  setLanguages(
    root,
    { zh_cn: FIVE_LANGUAGES.zh_cn, en_us: FIVE_LANGUAGES.en_us },
    { zh_cn: zhOriginal, en_us: enOriginal }
  );
  const zhFile = localeFile(root, 'zh_cn');
  const enFile = localeFile(root, 'en_us');
  runOk(root, ['--launch-order', '--legacy-crafting']);
  assertLocaleGroups(root, 'zh_cn', ['launch', 'legacy']);
  assertLocaleGroups(root, 'en_us', ['launch', 'legacy']);

  // 官方更新 interface.languages：只保留 en_us，并把 zh_cn 从语言列表移除（旧 zh_cn 文件仍留在磁盘）。
  const intf = readJson(interfaceFile(root));
  intf.languages = { en_us: FIVE_LANGUAGES.en_us };
  intf.version = 'v3.7.0';
  writeJson(interfaceFile(root), intf);

  runOk(root, ['--restore-all']);
  assert.equal(readText(enFile), enOriginal, '仍列出的 en_us 应恢复');
  // 已知限制：removeLocaleKeys 只遍历当前 interface.languages；被移出列表的旧语言文件不会被扫描，
  // 因此 zh_cn 中的 10 个工具键成为孤儿键。若后续修复为清理历史语言文件，请同步更新本用例。
  const zhData = parseLocaleFile(zhFile);
  assert.deepEqual(toolKeysIn(zhData), [...ALL_KEYS].sort(), '旧 zh_cn 文件中的工具键应仍残留（当前限制）');
  assert.equal(zhData['task.Crafting.label'], '🧪简易制作', '官方原生内容不应被破坏');
  assert.equal(zhData['task.Crafting.description'], 'Native zh_cn description');
  assertGeneratedTasksAbsent(root);
  assertImports(root, []);
});
