'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const patcherModule = require('../maaend-patcher.js');
const {
  runCli,
  parseJsonc,
  unblockZoneIdentifiers,
  buildLegacyCraftingNodes,
  buildLegacyBatchNodes,
  buildLaunchNodes,
  LEGACY_TASK_FILE,
  LEGACY_PIPELINE_FILE,
  LEGACY_ADB_PIPELINE_FILE,
  LEGACY_CRAFT_PREFIX,
  LEGACY_BATCH_PREFIX,
  LAUNCH_TASK_FILE,
  LAUNCH_PIPELINE_FILE,
  LAUNCH_HELPER_FILE,
  LAUNCH_HELPER_VBS,
  LAUNCH_PC_PREFIX,
  LAUNCH_CLOUD_PREFIX,
  LAUNCH_REGION_OPTION,
} = patcherModule;

function writeJson(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify(data, null, 4) + '\n', 'utf8');
}

function readJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function makeLogger() {
  const lines = [];
  const push = (...args) => lines.push(args.join(' '));
  return { lines, info: push, warn: push, error: push };
}

function closeLogs(logger) {
  return logger.lines.join('\n');
}

function makeInterface(version = 'v3.6.0-beta.3', imports = null) {
  return {
    interface_version: 2,
    name: 'MaaEnd',
    version,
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
    import:
      imports ||
      [
        'tasks/pretasks/LaunchGamePC.json',
        'tasks/pretasks/LaunchCloudWeb.json',
        'tasks/CloseGamePC.json',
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
        controller: [
          'ADB',
          'CloudADB',
          'Linux-Gamescope',
          'Linux-ScreenCast',
          'Linux-Wlroots',
          'MacOS-Background',
          'MacOS-Front',
          'PlayCover',
          'Win32-Front',
        ],
        group: ['backpack'],
        option: ['CraftingCategory', 'CraftingRounds'],
      },
    ],
    option: {
      CraftingCategory: {
        type: 'select',
        label: '制作类别',
        cases: [
          { name: 'Emergency', label: '应急食药' },
          { name: 'Device', label: '随身装置' },
        ],
        default_case: 'Emergency',
      },
      CraftingRounds: {
        type: 'input',
        label: '制作轮数',
        inputs: [{ name: 'Rounds', default: '1' }],
      },
    },
  };
}

function makeCraftingNodes() {
  return {
    CraftingStart: { next: ['CraftingEnterMenu'] },
    CraftingEnterMenu: { next: ['CraftingEnterInMenu'] },
    CraftingEnterInMenu: { next: ['CraftingSelectCategory'] },
    CraftingSelectCategory: { next: ['CraftingCategorySelected'] },
    CraftingCategorySelected: { next: ['CraftingTaskSearchItem'] },
    CraftingTaskSearchItem: { next: ['CraftingTaskFindItem'] },
    CraftingTaskFindItem: { next: ['CraftingTaskItemSelected'] },
    CraftingTaskItemSelected: { next: ['CraftingTaskRound'] },
    CraftingTaskRound: { next: ['CraftingTaskClickMax', 'CraftingTaskClickProduce'] },
    CraftingTaskClickMax: { next: ['CraftingTaskClickProduce'] },
    CraftingTaskClickProduce: { next: ['SceneNoticeRewardsConfirmWithAnchor'] },
    CraftingTaskProduceDone: { next: ['CraftingTaskRound'] },
    CraftingTaskFinish: {},
  };
}

function createReleaseFixture(options = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'maaend-patcher-test-'));
  const version = options.version || 'v3.6.0-beta.3';
  writeJson(path.join(root, 'interface.json'), makeInterface(version));
  writeJson(path.join(root, 'tasks', 'pretasks', 'LaunchGamePC.json'), makePretaskPc());
  if (!options.withoutCloud) {
    writeJson(path.join(root, 'tasks', 'pretasks', 'LaunchCloudWeb.json'), makePretaskCloud());
  }
  writeJson(path.join(root, 'tasks', 'CloseGamePC.json'), {
    task: [{ name: 'CloseGamePC', entry: 'CloseGamePC', controller: ['Win32-Front'] }],
  });
  writeJson(path.join(root, 'tasks', 'Crafting.json'), makeCraftingData());
  writeJson(path.join(root, 'tasks', 'ItemTransfer.json'), {
    task: [{ name: 'ItemTransfer', entry: 'ItemTransfer', option: ['WhatToTransfer'] }],
    option: { WhatToTransfer: { type: 'select', cases: [{ name: 'All' }] } },
  });
  const sharedNodes = {
    ...makeCraftingNodes(),
    InCrafting: { recognition: { type: 'OCR', param: { expected: ['简易制作'] } } },
    SceneEnterMenuBackpackWithDepot: {},
    SceneAnyEnterWorld: {},
    SceneNoticeRewardsConfirmWithAnchor: { next: ['SceneNoticeRewardsConfirmWithAnchorClick'] },
    SceneNoticeRewardsConfirmWithAnchorClick: {
      next: ['[Anchor]SceneNoticeRewardsConfirmNextAnchor'],
    },
    ItemTransfer: { next: ['ItemTransferStart', 'ItemTransferAfterStart'] },
    ItemTransferStart: {},
    ItemTransferAfterStart: {},
    ItemTransferInBackpack: {},
  };
  writeJson(path.join(root, 'resource', 'pipeline', 'nodes.json'), sharedNodes);
  writeJson(path.join(root, 'resource_adb', 'pipeline', 'nodes.json'), {});
  writeJson(path.join(root, 'config', 'mxu-MaaEnd.json'), {
    settings: { hotkeys: { globalEnabled: true, screenshot: 'F8' }, theme: 'dark' },
  });
  fs.mkdirSync(path.join(root, 'agent'), { recursive: true });
  fs.writeFileSync(path.join(root, 'agent', 'go-service.exe'), '');
  return root;
}

function createSourceFixture() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'maaend-patcher-source-test-'));
  const interfaceText = JSON.stringify(makeInterface('v3.6.0-beta.3'), null, 4)
    .split('\n')
    .join('\n');
  fs.mkdirSync(path.join(root, 'assets'), { recursive: true });
  // 源码布局典型的带注释/尾逗号 JSONC
  fs.writeFileSync(
    path.join(root, 'assets', 'interface.json'),
    '// comment\n' + interfaceText.replace('"task": []', '"task": [], // tasks imported below'),
    'utf8'
  );
  writeJson(path.join(root, 'assets', 'tasks', 'pretasks', 'LaunchGamePC.json'), makePretaskPc());
  writeJson(path.join(root, 'assets', 'tasks', 'pretasks', 'LaunchCloudWeb.json'), makePretaskCloud());
  writeJson(path.join(root, 'assets', 'tasks', 'Crafting.json'), makeCraftingData());
  writeJson(path.join(root, 'assets', 'tasks', 'ItemTransfer.json'), {
    task: [{ name: 'ItemTransfer', entry: 'ItemTransfer', option: ['WhatToTransfer'] }],
    option: { WhatToTransfer: { type: 'select', cases: [{ name: 'All' }] } },
  });
  const pipelineDir = path.join(root, 'assets', 'resource', 'pipeline');
  writeJson(path.join(pipelineDir, 'Crafting.json'), makeCraftingNodes());
  writeJson(path.join(pipelineDir, 'Shared.json'), {
    InCrafting: {},
    SceneEnterMenuBackpackWithDepot: {},
    SceneAnyEnterWorld: {},
    SceneNoticeRewardsConfirmWithAnchor: {},
    SceneNoticeRewardsConfirmWithAnchorClick: {},
    ItemTransfer: { next: ['ItemTransferStart'] },
    ItemTransferStart: {},
    ItemTransferInBackpack: {},
  });
  writeJson(path.join(root, 'assets', 'resource_adb', 'pipeline', 'Crafting.json'), {});
  writeJson(path.join(root, 'config', 'mxu-MaaEnd.json'), {
    settings: { hotkeys: { globalEnabled: true } },
  });
  return root;
}

function listNodeNames() {
  return new Set([
    'InCrafting',
    'SceneEnterMenuBackpackWithDepot',
    'SceneAnyEnterWorld',
    'SceneNoticeRewardsConfirmWithAnchor',
    'SceneNoticeRewardsConfirmWithAnchorClick',
  ]);
}

test('parseJsonc 支持 BOM、行/块注释、字符串中的注释符号和尾随逗号', () => {
  const parsed = parseJsonc(
    '\uFEFF{\n' +
      '  // line comment\n' +
      '  "url": "https://example.com/a//b", /* inline */\n' +
      '  "escaped": "quote \\" // still string",\n' +
      '  "arr": [1, 2, 3,],\n' +
      '  "obj": {"a": 1,},\n' +
      '}\n'
  );
  assert.deepEqual(parsed, {
    url: 'https://example.com/a//b',
    escaped: 'quote " // still string',
    arr: [1, 2, 3],
    obj: { a: 1 },
  });
});

test('--zipline-always 解锁官方隐藏的 Always 选项，并可安全撤销', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const file = path.join(root, 'tasks', 'setting', 'Zipline.json');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(
    file,
    [
      '{',
      '  // 官方原始文件带有隐藏选项的注释',
      '  "option": {',
      '    "ZiplineRouting": {',
      '      "type": "select",',
      '      "cases": [',
      '        { "name": "Auto", "label": "$option.ZiplineRouting.cases.Auto.label", "pipeline_override": { "X": { "attach": { "zipline": "auto" } } } },',
      '        // 隐藏“始终启用”。',
      '        // { "name": "Always", "label": "$option.ZiplineRouting.cases.Always.label" },',
      '        { "name": "Never", "label": "$option.ZiplineRouting.cases.Never.label", "pipeline_override": { "X": { "attach": { "zipline": "never" } } } }',
      '      ],',
      '      "default_case": "Auto"',
      '    }',
      '  },',
      '  "global_option": ["ZiplineRouting"],',
      '  "extraField": { "keep": true },',
      '}',
    ].join('\n'),
    'utf8'
  );

  assert.equal(runCli([root, '--zipline-always'], { logger: makeLogger() }), 0);
  let data = readJson(file);
  assert.deepEqual(
    data.option.ZiplineRouting.cases.map((item) => item.name),
    ['Auto', 'Always', 'Never']
  );
  assert.deepEqual(data.option.ZiplineRouting.cases[1], {
    name: 'Always',
    label: '$option.ZiplineRouting.cases.Always.label',
    pipeline_override: {
      MapNavigatorZiplinePreference: { attach: { zipline: 'always' } },
    },
  });
  assert.equal(data.option.ZiplineRouting.default_case, 'Auto');
  assert.deepEqual(data.extraField, { keep: true });
  assert.ok(
    fs
      .readdirSync(path.join(root, 'cache', 'maaend-patcher-backup'))
      .some((name) => name.endsWith('-Zipline.json')),
    '应保留原始 Zipline.json 备份'
  );

  // 幂等
  assert.equal(runCli([root, '--zipline-always'], { logger: makeLogger() }), 0);
  assert.equal(readJson(file).option.ZiplineRouting.cases.length, 3);

  assert.equal(runCli([root, '--revert-zipline-always'], { logger: makeLogger() }), 0);
  data = readJson(file);
  assert.deepEqual(
    data.option.ZiplineRouting.cases.map((item) => item.name),
    ['Auto', 'Never']
  );
  assert.deepEqual(data.extraField, { keep: true });
});

test('--zipline-always 不重复添加，也不删除非本工具添加的 Always 选项', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const file = path.join(root, 'tasks', 'setting', 'Zipline.json');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  writeJson(file, {
    option: {
      ZiplineRouting: {
        type: 'select',
        cases: [
          { name: 'Auto' },
          { name: 'Always', label: 'native or custom', pipeline_override: { X: true } },
          { name: 'Never' },
        ],
      },
    },
  });
  const before = fs.readFileSync(file, 'utf8');
  assert.equal(runCli([root, '--zipline-always'], { logger: makeLogger() }), 0);
  assert.equal(readJson(file).option.ZiplineRouting.cases.length, 3);
  assert.equal(fs.readFileSync(file, 'utf8'), before);
  assert.equal(runCli([root, '--revert-zipline-always'], { logger: makeLogger() }), 0);
  assert.equal(fs.readFileSync(file, 'utf8'), before);
});

test('--connect-delay 设置/恢复 MXU 隐藏连接等待，并保留其它配置', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
  writeJson(configFile, {
    settings: { theme: 'dark', hotkeys: { globalEnabled: true } },
    instances: [{ id: 'instance-1', name: '日常' }],
  });
  const beforeVersion = readJson(path.join(root, 'interface.json')).version;

  assert.equal(runCli([root, '--connect-delay=10'], { logger: makeLogger() }), 0);
  let config = readJson(configFile);
  assert.equal(config.settings.preActionConnectDelaySec, 10);
  assert.equal(config.settings.theme, 'dark');
  assert.equal(config.settings.hotkeys.globalEnabled, true);
  assert.deepEqual(config.instances, [{ id: 'instance-1', name: '日常' }]);
  assert.equal(readJson(path.join(root, 'interface.json')).version, beforeVersion);

  // 幂等
  assert.equal(runCli([root, '--connect-delay', '10'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 10);

  // 设回 5 秒等同默认：移除覆盖字段，但保留其它设置
  assert.equal(runCli([root, '--connect-delay=5'], { logger: makeLogger() }), 0);
  config = readJson(configFile);
  assert.equal(config.settings.preActionConnectDelaySec, undefined);
  assert.equal(config.settings.theme, 'dark');
  assert.equal(config.settings.hotkeys.globalEnabled, true);
  assert.ok(
    fs
      .readdirSync(path.join(root, 'cache', 'maaend-patcher-backup'))
      .some((name) => name.endsWith('-mxu-MaaEnd.json')),
    '应保留原始 MXU 配置备份'
  );
});

test('--connect-delay 参数范围、撤销标志和 --revert-connect-delay 行为正确', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
  writeJson(configFile, { settings: { preActionConnectDelaySec: 12, theme: 'light' } });
  // 没有本工具备份时不能证明该值由本工具写入，应跳过且保留用户原值。
  assert.equal(runCli([root, '--revert-connect-delay'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 12);
  assert.equal(readJson(configFile).settings.theme, 'light');
  assert.equal(runCli([root, '--revert-connect-delay'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 12);

  assert.equal(runCli([root, '--connect-delay=-1'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--connect-delay=61'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--connect-delay=abc'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--connect-delay=1.5'], { logger: makeLogger() }), 1);
  assert.equal(
    runCli([root, '--connect-delay=10', '--revert-connect-delay'], { logger: makeLogger() }),
    1
  );
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 12);

  // 原始配置没有该字段时，设置后再撤销应删除覆盖值。
  const root2 = createReleaseFixture();
  t.after(() => fs.rmSync(root2, { recursive: true, force: true }));
  const configFile2 = path.join(root2, 'config', 'mxu-MaaEnd.json');
  writeJson(configFile2, { settings: { theme: 'light' } });
  assert.equal(runCli([root2, '--connect-delay=10'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile2).settings.preActionConnectDelaySec, 10);
  assert.equal(runCli([root2, '--revert-connect-delay'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile2).settings.preActionConnectDelaySec, undefined);

  // 缺少 MXU 配置文件时跳过而非失败
  const noConfigRoot = createReleaseFixture();
  t.after(() => fs.rmSync(noConfigRoot, { recursive: true, force: true }));
  assert.equal(runCli([noConfigRoot, '--connect-delay=10'], { logger: makeLogger() }), 0);
});

test('--restore-all 一键撤销全部补丁并清理生成文件，保留原始 MXU 配置', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
  writeJson(configFile, {
    settings: {
      theme: 'dark',
      hotkeys: { globalEnabled: true, screenshot: 'F8' },
      preActionConnectDelaySec: 12,
    },
    instances: [{ id: 'instance-1', name: '日常' }],
  });
  const ziplineFile = path.join(root, 'tasks', 'setting', 'Zipline.json');
  writeJson(ziplineFile, {
    option: {
      ZiplineRouting: {
        type: 'select',
        cases: [
          { name: 'Auto', label: '$option.ZiplineRouting.cases.Auto.label' },
          { name: 'Never', label: '$option.ZiplineRouting.cases.Never.label' },
        ],
        default_case: 'Auto',
      },
    },
    global_option: ['ZiplineRouting'],
  });

  assert.equal(runCli([root, '--all', '--connect-delay=10'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-custom.3');
  assert.equal(readJson(configFile).settings.hotkeys.globalEnabled, false);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 10);
  assert.ok(readJson(ziplineFile).option.ZiplineRouting.cases.some((item) => item.name === 'Always'));
  assert.ok(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)));
  assert.ok(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)));

  assert.equal(runCli([root, '--restore-all'], { logger: makeLogger() }), 0);
  const intf = readJson(path.join(root, 'interface.json'));
  assert.equal(intf.version, 'v3.6.0-beta.3');
  assert.ok(!(intf.import || []).some((item) => item.includes('MaaEndPatcher')));
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), false);
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), false);
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_FILE)), false);
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_VBS)), false);
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_VBS)), false);
  assert.equal(fs.existsSync(path.join(root, 'cache', 'maaend-patcher-version.json')), false);

  const nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assert.deepEqual(nodes.ItemTransfer.next, ['ItemTransferStart', 'ItemTransferAfterStart']);
  assert.ok(!Object.keys(nodes).some((key) => key.startsWith('MaaEndPatcher')));
  const item = readJson(path.join(root, 'tasks', 'ItemTransfer.json'));
  assert.equal(item.option.AutoTeleport, undefined);
  assert.deepEqual(item.task[0].option, ['WhatToTransfer']);

  const config = readJson(configFile);
  assert.equal(config.settings.theme, 'dark');
  assert.equal(config.settings.hotkeys.globalEnabled, true);
  assert.equal(config.settings.hotkeys.screenshot, 'F8');
  assert.equal(config.settings.preActionConnectDelaySec, 12, '应恢复连接前等待的原始值');
  assert.deepEqual(config.instances, [{ id: 'instance-1', name: '日常' }]);
  assert.deepEqual(
    readJson(ziplineFile).option.ZiplineRouting.cases.map((item) => item.name),
    ['Auto', 'Never']
  );
  assert.ok(
    fs.readdirSync(path.join(root, 'cache', 'maaend-patcher-backup')).some((name) => /^\d+-nodes\.json$/.test(name)),
    '备份应保留'
  );

  // 再点一次“一键还原”应为无操作且仍然成功
  const before = fs.readFileSync(path.join(root, 'interface.json'), 'utf8');
  assert.equal(runCli([root, '--restore-all'], { logger: makeLogger() }), 0);
  assert.equal(fs.readFileSync(path.join(root, 'interface.json'), 'utf8'), before);
});

test('--restore-all 恢复状态切换前的版本，但不会回滚 MaaEnd 官网更新', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--version-status=stable'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0');
  assert.equal(runCli([root, '--restore-all'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
  assert.equal(fs.existsSync(path.join(root, 'cache', 'maaend-patcher-version.json')), false);

  const updatedRoot = createReleaseFixture();
  t.after(() => fs.rmSync(updatedRoot, { recursive: true, force: true }));
  assert.equal(runCli([updatedRoot, '--version-status=stable'], { logger: makeLogger() }), 0);
  const intfFile = path.join(updatedRoot, 'interface.json');
  const intf = readJson(intfFile);
  intf.version = 'v3.7.0';
  writeJson(intfFile, intf);
  assert.equal(runCli([updatedRoot, '--restore-all'], { logger: makeLogger() }), 0);
  assert.equal(readJson(intfFile).version, 'v3.7.0', '官方更新后的版本不能被旧记录回滚');
  assert.equal(fs.existsSync(path.join(updatedRoot, 'cache', 'maaend-patcher-version.json')), false);
});

test('--revert-connect-delay 恢复原始配置值，而不是一律删除', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
  writeJson(configFile, { settings: { preActionConnectDelaySec: 12, theme: 'dark' } });
  assert.equal(runCli([root, '--connect-delay=10'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 10);
  assert.equal(runCli([root, '--revert-connect-delay'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 12);
  assert.equal(readJson(configFile).settings.theme, 'dark');
  assert.equal(runCli([root, '--revert-connect-delay'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 12);

  assert.equal(runCli([root, '--connect-delay=5'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, undefined);
  assert.equal(runCli([root, '--revert-connect-delay'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 12);
});

test('--restore-all 拒绝与其它参数混用', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const before = fs.readFileSync(path.join(root, 'interface.json'), 'utf8');
  assert.equal(runCli([root, '--restore-all', '--teleport'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--restore-all', '--version-status=stable'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--restore-all', '--connect-delay=10'], { logger: makeLogger() }), 1);
  assert.equal(fs.readFileSync(path.join(root, 'interface.json'), 'utf8'), before);
});

test('旧版制作节点使用独立前缀，不与新版 Crafting 节点冲突', () => {
  const simple = buildLegacyCraftingNodes();
  const batch = buildLegacyBatchNodes();
  const all = { ...simple, ...batch };
  const names = Object.keys(all);
  assert.ok(names.length >= 15);
  for (const name of names) {
    assert.ok(name.startsWith(LEGACY_CRAFT_PREFIX) || name.startsWith(LEGACY_BATCH_PREFIX), name);
  }
  const allowedShared = listNodeNames();
  for (const [name, node] of Object.entries(all)) {
    for (const rawNext of node.next || []) {
      const target = rawNext.replace(/^\[(?:JumpBack|Anchor)\]/, '');
      if (target.startsWith('MaaEndPatcher')) {
        assert.ok(Object.prototype.hasOwnProperty.call(all, target), `${name} -> ${target} 未定义`);
      } else {
        assert.ok(allowedShared.has(target), `${name} -> 共享节点 ${target} 不在预期集合`);
      }
    }
  }
  assert.equal(simple[`${LEGACY_CRAFT_PREFIX}ClickProduceBtn`].anchor.SceneNoticeRewardsConfirmNextAnchor, `${LEGACY_CRAFT_PREFIX}Done`);
  assert.equal(simple[`${LEGACY_CRAFT_PREFIX}ClickProduceBtn`].next[0], 'SceneNoticeRewardsConfirmWithAnchor');
  assert.equal(batch[`${LEGACY_BATCH_PREFIX}ClickProduce`].anchor.SceneNoticeRewardsConfirmNextAnchor, `${LEGACY_BATCH_PREFIX}Loop`);
  assert.equal(batch[`${LEGACY_BATCH_PREFIX}ClickProduce`].next[0], 'SceneNoticeRewardsConfirmWithAnchor');
  assert.equal(batch[`${LEGACY_BATCH_PREFIX}ClickMax`].template, 'Crafting/MaxProductionBtn.png');
  assert.equal(batch[`${LEGACY_BATCH_PREFIX}CheckInPage`].recognition, 'And');
  assert.deepEqual(batch[`${LEGACY_BATCH_PREFIX}CheckInPage`].all_of, ['InCrafting']);
  assert.ok(all[`${LEGACY_BATCH_PREFIX}ClickProduce`].expected.includes('(?i)Craft'));
  // 这些旧节点名都是新版已有的，绝不能被旧版节点覆盖
  assert.ok(!names.includes('CraftingStart'));
  assert.ok(!names.includes('CraftingClickProduceBtn'));
  assert.ok(!names.includes('SimpleProductionBatchStart'));
});

test('--legacy-crafting 在发布布局中把旧任务与节点并入，同时保持新版 Crafting 不变', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const craftingBefore = fs.readFileSync(path.join(root, 'tasks', 'Crafting.json'), 'utf8');
  const nodesBefore = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  const logger = makeLogger();
  assert.equal(runCli([root, '--legacy-crafting'], { logger }), 0, closeLogs(logger));

  const intf = readJson(path.join(root, 'interface.json'));
  assert.ok(intf.import.filter((x) => x === 'tasks/MaaEndPatcherLegacyCrafting.json').length === 1);
  assert.equal(fs.readFileSync(path.join(root, 'tasks', 'Crafting.json'), 'utf8'), craftingBefore);
  const tasks = readJson(path.join(root, 'tasks', LEGACY_TASK_FILE)).task;
  assert.deepEqual(tasks.map((x) => x.name), ['LegacyCrafting', 'SimpleProductionBatchStart']);
  assert.equal(tasks[0].entry, `${LEGACY_CRAFT_PREFIX}Start`);
  assert.equal(tasks[1].entry, `${LEGACY_BATCH_PREFIX}Start`);
  assert.ok(tasks[0].description.includes('当前选中'));
  assert.ok(tasks[1].description.includes('批量'));

  const nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  for (const [name, value] of Object.entries(nodesBefore)) assert.deepEqual(nodes[name], value, name);
  for (const name of Object.keys(buildLegacyCraftingNodes())) assert.ok(nodes[name], name);
  assert.equal(nodes.CraftingStart.next[0], 'CraftingEnterMenu');
  assert.equal(nodes.CraftingTaskClickProduce.next[0], 'SceneNoticeRewardsConfirmWithAnchor');
  // release 布局只读 nodes.json，不应额外创建单独的 pipeline 文件
  assert.equal(fs.existsSync(path.join(root, 'resource', 'pipeline', LEGACY_PIPELINE_FILE)), false);
  const adb = readJson(path.join(root, 'resource_adb', 'pipeline', 'nodes.json'));
  assert.deepEqual(adb[`${LEGACY_BATCH_PREFIX}ClickMax`], { roi: [1190, 545, 80, 60] });
  assert.equal(fs.existsSync(path.join(root, 'resource_adb', 'pipeline', LEGACY_ADB_PIPELINE_FILE)), false);

  // 重复应用应幂等，不重复 import，也不改文件
  const nodesAfter = fs.readFileSync(path.join(root, 'resource', 'pipeline', 'nodes.json'), 'utf8');
  const logger2 = makeLogger();
  assert.equal(runCli([root, '--legacy-crafting'], { logger: logger2 }), 0, closeLogs(logger2));
  assert.equal(fs.readFileSync(path.join(root, 'resource', 'pipeline', 'nodes.json'), 'utf8'), nodesAfter);
  assert.equal(
    readJson(path.join(root, 'interface.json')).import.filter((x) => x.includes('MaaEndPatcherLegacyCrafting')).length,
    1
  );
  assert.match(closeLogs(logger2), /legacy-crafting.*already-patched|旧版简易制作与批量简易制作已存在/);
});

test('--launch-order 生成可排序的 PC/网页启动任务，保留顶部 pretask，并覆盖区服参数', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const pretaskBefore = fs.readFileSync(path.join(root, 'tasks', 'pretasks', 'LaunchGamePC.json'), 'utf8');
  const logger = makeLogger();
  assert.equal(runCli([root, '--launch-order'], { logger }), 0, closeLogs(logger));

  const intf = readJson(path.join(root, 'interface.json'));
  assert.ok(intf.import.includes('tasks/MaaEndPatcherLaunchTasks.json'));
  assert.ok(intf.import.includes('tasks/pretasks/LaunchGamePC.json'));
  assert.ok(intf.import.includes('tasks/pretasks/LaunchCloudWeb.json'));
  assert.equal(fs.readFileSync(path.join(root, 'tasks', 'pretasks', 'LaunchGamePC.json'), 'utf8'), pretaskBefore);

  const taskData = readJson(path.join(root, 'tasks', LAUNCH_TASK_FILE));
  assert.deepEqual(taskData.task.map((x) => x.name), ['PatcherLaunchGamePC', 'PatcherLaunchCloudWeb']);
  assert.deepEqual(taskData.task[0].group, ['game_launch']);
  assert.deepEqual(taskData.task[0].controller, ['Win32-Front']);
  assert.deepEqual(taskData.task[1].controller, ['CloudWeb']);
  assert.deepEqual(taskData.task[0].option, [LAUNCH_REGION_OPTION]);
  const regionOption = taskData.option[LAUNCH_REGION_OPTION];
  assert.equal(regionOption.type, 'select');
  assert.equal(regionOption.default_case, 'CN');
  assert.deepEqual(regionOption.cases.map((x) => x.name), ['CN', 'Global', 'Steam']);
  for (const regionCase of regionOption.cases) {
    const args = regionCase.pipeline_override[`${LAUNCH_PC_PREFIX}Start`].args;
    assert.equal(args[args.length - 1], regionCase.name);
    assert.equal(args[args.length - 2], 'PC');
    assert.ok(args.includes(`{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_VBS}`));
  }

  const nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  const pcStart = nodes[`${LAUNCH_PC_PREFIX}Start`];
  assert.equal(pcStart.action, 'Command');
  assert.equal(pcStart.exec, 'wscript.exe');
  assert.deepEqual(pcStart.args, [
    '//B',
    '//NoLogo',
    `{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_VBS}`,
    'PC',
    'CN',
  ]);
  assert.equal(pcStart.next[0], `${LAUNCH_PC_PREFIX}Bind`);
  assert.equal(nodes[`${LAUNCH_PC_PREFIX}Bind`].action, 'BindTarget');
  assert.equal(nodes[`${LAUNCH_PC_PREFIX}Bind`].win32.class_regex, 'UnityWndClass');
  assert.equal(nodes[`${LAUNCH_PC_PREFIX}Bind`].bind_timeout, 30000);
  assert.equal(nodes[`${LAUNCH_CLOUD_PREFIX}Start`].action, 'Command');
  const cloudArgs = nodes[`${LAUNCH_CLOUD_PREFIX}Start`].args;
  assert.equal(nodes[`${LAUNCH_CLOUD_PREFIX}Start`].exec, 'wscript.exe');
  assert.deepEqual(cloudArgs, [
    '//B',
    '//NoLogo',
    `{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_VBS}`,
    'CloudWeb',
  ]);
  assert.equal(nodes[`${LAUNCH_CLOUD_PREFIX}Bind`].win32.class_regex, '^MaaEnd\\.CloudShell$');
  assert.equal(nodes[`${LAUNCH_CLOUD_PREFIX}Bind`].win32.window_regex, '^MaaEnd CloudShell');

  const helperPath = path.join(root, 'resource', LAUNCH_HELPER_FILE);
  const helper = fs.readFileSync(helperPath, 'utf8');
  assert.equal(helper.charCodeAt(0), 0xfeff);
  assert.match(helper, /--pretask/);
  assert.match(helper, /LaunchGamePC/);
  assert.match(helper, /LaunchCloudWeb/);
  assert.match(helper, /go-service\.exe/);
  // Windows PowerShell 5.1 直接传含双引号的 JSON 给原生 exe 会丢引号，必须走转义后的 ProcessStartInfo
  assert.match(helper, /ProcessStartInfo/);
  assert.match(helper, /\.Replace\('"', '\\"'\)/);
  assert.match(helper, /Get-Process -Name \$waitProcessName/);
  assert.match(helper, /\$shouldWaitForExit/);
  assert.match(helper, /MainWindowHandle/);
  assert.match(helper, /\$waitDeadline = \[DateTime\]::UtcNow\.AddSeconds\(6\)/);

  const helperVbsPath = path.join(root, 'resource', LAUNCH_HELPER_VBS);
  const helperVbs = fs.readFileSync(helperVbsPath, 'utf8');
  assert.match(helperVbs, /WScript\.Shell/);
  assert.match(helperVbs, /Run\(cmd, 0, True\)/);
  assert.match(helperVbs, /-WindowStyle Hidden/);
  assert.match(helperVbs, /MaaEndPatcherLaunchTask\.ps1/);

  const logger2 = makeLogger();
  assert.equal(runCli([root, '--launch-order'], { logger: logger2 }), 0, closeLogs(logger2));
  assert.equal(
    readJson(path.join(root, 'interface.json')).import.filter((x) => x.includes('MaaEndPatcherLaunchTasks')).length,
    1
  );
  assert.match(closeLogs(logger2), /launch-order.*already-patched|任务链启动任务已存在/);
});

test('旧版 PowerShell 启动节点可被 --launch-order 升级为隐藏 wscript 外壳', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--launch-order'], { logger: makeLogger() }), 0);
  const nodesFile = path.join(root, 'resource', 'pipeline', 'nodes.json');
  const nodes = readJson(nodesFile);
  nodes[`${LAUNCH_PC_PREFIX}Start`].exec = 'powershell.exe';
  nodes[`${LAUNCH_PC_PREFIX}Start`].args = [
    '-NoProfile',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    `{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_FILE}`,
    '-Mode',
    'PC',
    '-Region',
    'CN',
  ];
  nodes[`${LAUNCH_CLOUD_PREFIX}Start`].exec = 'powershell.exe';
  nodes[`${LAUNCH_CLOUD_PREFIX}Start`].args = [
    '-NoProfile',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    `{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_FILE}`,
    '-Mode',
    'CloudWeb',
  ];
  writeJson(nodesFile, nodes);
  fs.rmSync(path.join(root, 'resource', LAUNCH_HELPER_VBS), { force: true });

  const logger = makeLogger();
  assert.equal(runCli([root, '--launch-order'], { logger }), 0, closeLogs(logger));
  const upgraded = readJson(nodesFile);
  assert.equal(upgraded[`${LAUNCH_PC_PREFIX}Start`].exec, 'wscript.exe');
  assert.equal(upgraded[`${LAUNCH_CLOUD_PREFIX}Start`].exec, 'wscript.exe');
  assert.ok(upgraded[`${LAUNCH_PC_PREFIX}Start`].args.includes(
    `{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_VBS}`
  ));
  assert.ok(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_VBS)));

  const logger2 = makeLogger();
  assert.equal(runCli([root, '--launch-order'], { logger: logger2 }), 0, closeLogs(logger2));
  assert.match(closeLogs(logger2), /already-patched|任务链启动任务已存在/);
});

test('存在 interface.languages 时补充多语言文案，撤销后语言文件逐字节恢复', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const intfFile = path.join(root, 'interface.json');
  const intf = readJson(intfFile);
  intf.languages = {
    zh_cn: 'locales/interface/zh_cn.json',
    en_us: 'locales/interface/en_us.json',
  };
  writeJson(intfFile, intf);
  const localeDir = path.join(root, 'locales', 'interface');
  fs.mkdirSync(localeDir, { recursive: true });
  const zhFile = path.join(localeDir, 'zh_cn.json');
  const enFile = path.join(localeDir, 'en_us.json');
  const zhOriginal =
    '{\n    "task.Crafting.label": "🧪简易制作",\n    "task.Crafting.description": "原生描述",\n    "option.LaunchGamePCRegion.cases.CN.label": "国服 (官方启动器)"\n}\n';
  const enOriginal =
    '{\n    "task.Crafting.label": "🧪Simple Crafting",\n    "task.Crafting.description": "Native description",\n    "option.LaunchGamePCRegion.cases.CN.label": "CN Server"\n}\n';
  fs.writeFileSync(zhFile, zhOriginal, 'utf8');
  fs.writeFileSync(enFile, enOriginal, 'utf8');

  assert.equal(
    runCli([root, '--launch-order', '--legacy-crafting'], { logger: makeLogger() }),
    0
  );
  const launchTasks = readJson(path.join(root, 'tasks', LAUNCH_TASK_FILE)).task;
  assert.deepEqual(
    launchTasks.map((item) => item.label),
    ['$task.PatcherLaunchGamePC.label', '$task.PatcherLaunchCloudWeb.label']
  );
  assert.equal(launchTasks[0].description, '$task.PatcherLaunchGamePC.description');
  assert.equal(launchTasks[1].description, '$task.PatcherLaunchCloudWeb.description');
  const regionOption = readJson(path.join(root, 'tasks', LAUNCH_TASK_FILE)).option[LAUNCH_REGION_OPTION];
  assert.equal(regionOption.label, '$option.MaaEndPatcherLaunchGamePCRegion.label');
  assert.equal(regionOption.description, '$option.MaaEndPatcherLaunchGamePCRegion.description');
  assert.deepEqual(
    regionOption.cases.map((item) => item.label),
    ['国服', '国际服', 'Steam']
  );
  const legacyTasks = readJson(path.join(root, 'tasks', LEGACY_TASK_FILE)).task;
  assert.deepEqual(
    legacyTasks.map((item) => item.label),
    ['$task.LegacyCrafting.label', '$task.SimpleProductionBatchStart.label']
  );
  assert.equal(legacyTasks[0].description, '$task.LegacyCrafting.description');
  assert.equal(legacyTasks[1].description, '$task.SimpleProductionBatchStart.description');

  const zhPatched = JSON.parse(fs.readFileSync(zhFile, 'utf8'));
  const enPatched = JSON.parse(fs.readFileSync(enFile, 'utf8'));
  assert.equal(zhPatched['task.Crafting.label'], '🧪简易制作');
  assert.equal(enPatched['task.Crafting.label'], '🧪Simple Crafting');
  assert.equal(zhPatched['task.PatcherLaunchGamePC.label'], '🚀启动游戏（PC·任务链）');
  assert.equal(zhPatched['task.LegacyCrafting.label'], '🧪简易制作（旧版·通用）');
  assert.equal(enPatched['task.PatcherLaunchGamePC.label'], '🚀 Launch Game (PC · Task List)');
  assert.equal(enPatched['task.SimpleProductionBatchStart.label'], '🔨Batch Simple Crafting (Legacy · Universal)');
  assert.equal(enPatched['task.SimpleProductionBatchStart.description'].includes('backpack'), true);
  assert.equal(zhPatched['option.MaaEndPatcherLaunchGamePCRegion.label'], '启动区服（任务链）');
  assert.ok(fs.readFileSync(zhFile, 'utf8').includes('"task.Crafting.label": "🧪简易制作"'));

  // 仅撤销启动补丁：只删除 launch 组键，旧版制作键与任务保持
  assert.equal(runCli([root, '--revert-launch-order'], { logger: makeLogger() }), 0);
  const zhAfterLaunchRevert = JSON.parse(fs.readFileSync(zhFile, 'utf8'));
  assert.equal(zhAfterLaunchRevert['task.PatcherLaunchGamePC.label'], undefined);
  assert.equal(zhAfterLaunchRevert['option.MaaEndPatcherLaunchGamePCRegion.label'], undefined);
  assert.equal(zhAfterLaunchRevert['task.LegacyCrafting.label'], '🧪简易制作（旧版·通用）');
  assert.ok(readJson(path.join(root, 'tasks', LEGACY_TASK_FILE)).task[0].label.startsWith('$task.'));
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), false);

  assert.equal(runCli([root, '--revert-legacy-crafting'], { logger: makeLogger() }), 0);
  assert.equal(fs.readFileSync(zhFile, 'utf8'), zhOriginal, '中文语言文件应逐字节恢复');
  assert.equal(fs.readFileSync(enFile, 'utf8'), enOriginal, '英文语言文件应逐字节恢复');

  // 再次应用后用一键还原，同样只移除本工具键
  assert.equal(runCli([root, '--launch-order', '--legacy-crafting'], { logger: makeLogger() }), 0);
  assert.ok(fs.readFileSync(enFile, 'utf8').includes('Launch Game (PC'));
  assert.equal(runCli([root, '--restore-all'], { logger: makeLogger() }), 0);
  assert.equal(fs.readFileSync(zhFile, 'utf8'), zhOriginal);
  assert.equal(fs.readFileSync(enFile, 'utf8'), enOriginal);
});

test('语言文件缺失或存在未内置语言时回退内置中文，不写坏语言文件', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const intfFile = path.join(root, 'interface.json');
  const intf = readJson(intfFile);
  intf.languages = {
    zh_cn: 'locales/interface/zh_cn.json',
    fr_fr: 'locales/interface/fr_fr.json',
  };
  writeJson(intfFile, intf);
  const localeDir = path.join(root, 'locales', 'interface');
  fs.mkdirSync(localeDir, { recursive: true });
  const zhText = '{\n    "task.Crafting.label": "🧪简易制作"\n}\n';
  const frText = '{\n    "task.Crafting.label": "🧪Création simple"\n}\n';
  fs.writeFileSync(path.join(localeDir, 'zh_cn.json'), zhText, 'utf8');
  fs.writeFileSync(path.join(localeDir, 'fr_fr.json'), frText, 'utf8');

  assert.equal(runCli([root, '--launch-order'], { logger: makeLogger() }), 0);
  const tasks = readJson(path.join(root, 'tasks', LAUNCH_TASK_FILE)).task;
  assert.deepEqual(tasks.map((item) => item.label), ['🚀启动游戏（PC·任务链）', '🚀启动游戏（网页·任务链）']);
  assert.equal(fs.readFileSync(path.join(localeDir, 'zh_cn.json'), 'utf8'), zhText);
  assert.equal(fs.readFileSync(path.join(localeDir, 'fr_fr.json'), 'utf8'), frText);

  assert.equal(runCli([root, '--revert-launch-order'], { logger: makeLogger() }), 0);
  assert.equal(fs.readFileSync(path.join(localeDir, 'zh_cn.json'), 'utf8'), zhText);
  assert.equal(fs.readFileSync(path.join(localeDir, 'fr_fr.json'), 'utf8'), frText);
});

test('撤销补丁时保留 MaaEnd 后续对语言文件的更新', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const intfFile = path.join(root, 'interface.json');
  const intf = readJson(intfFile);
  intf.languages = { en_us: 'locales/interface/en_us.json' };
  writeJson(intfFile, intf);
  const localeDir = path.join(root, 'locales', 'interface');
  fs.mkdirSync(localeDir, { recursive: true });
  const enFile = path.join(localeDir, 'en_us.json');
  fs.writeFileSync(enFile, '{\n    "task.Crafting.label": "🧪Simple Crafting"\n}\n', 'utf8');
  assert.equal(runCli([root, '--launch-order'], { logger: makeLogger() }), 0);
  const patched = JSON.parse(fs.readFileSync(enFile, 'utf8'));
  patched['task.Crafting.label'] = '🧪Simple Crafting v2';
  patched['task.Crafting.newKey'] = 'Native update';
  fs.writeFileSync(enFile, JSON.stringify(patched, null, 4) + '\n', 'utf8');

  assert.equal(runCli([root, '--revert-launch-order'], { logger: makeLogger() }), 0);
  const updated = JSON.parse(fs.readFileSync(enFile, 'utf8'));
  assert.equal(updated['task.Crafting.label'], '🧪Simple Crafting v2');
  assert.equal(updated['task.Crafting.newKey'], 'Native update');
  assert.equal(updated['task.PatcherLaunchGamePC.label'], undefined);
  assert.equal(updated['option.MaaEndPatcherLaunchGamePCRegion.label'], undefined);
  assert.equal(updated['task.Crafting.description'], undefined);
});

test('默认应用同时落地全部新功能且不自动开启 local-hotkey；二次运行无变化', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const logger = makeLogger();
  assert.equal(runCli([root], { logger }), 0, closeLogs(logger));

  const intf = readJson(path.join(root, 'interface.json'));
  assert.equal(intf.version, 'v3.6.0-custom.3');
  assert.ok(intf.import.includes('tasks/MaaEndPatcherLaunchTasks.json'));
  assert.ok(intf.import.includes('tasks/MaaEndPatcherLegacyCrafting.json'));
  const item = readJson(path.join(root, 'tasks', 'ItemTransfer.json'));
  assert.equal(item.task[0].option[0], 'AutoTeleport');
  assert.equal(item.option.AutoTeleport.default_case, 'No');
  const nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assert.deepEqual(nodes.ItemTransfer.next, [
    'ItemTransferStart',
    'ItemTransferInBackpack',
    'ItemTransferAfterStart',
  ]);
  assert.ok(nodes.MaaEndPatcherLegacyCrafting_Start);
  assert.ok(nodes.MaaEndPatcherLaunchGamePCStart);
  const config = readJson(path.join(root, 'config', 'mxu-MaaEnd.json'));
  assert.equal(config.settings.hotkeys.globalEnabled, true);
  assert.equal(config.settings.hotkeys.screenshot, 'F8');
  assert.equal(config.settings.theme, 'dark');

  const snapshot = {};
  const walk = (dir) => {
    for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, ent.name);
      if (ent.isDirectory()) {
        if (ent.name === 'cache') continue;
        walk(full);
      } else {
        snapshot[path.relative(root, full)] = fs.readFileSync(full, 'utf8');
      }
    }
  };
  walk(root);
  const backupDir = path.join(root, 'cache', 'maaend-patcher-backup');
  const backupCount = fs.readdirSync(backupDir).length;
  const logger2 = makeLogger();
  assert.equal(runCli([root], { logger: logger2 }), 0, closeLogs(logger2));
  assert.equal(fs.readdirSync(backupDir).length, backupCount);
  for (const [rel, content] of Object.entries(snapshot)) {
    assert.equal(fs.readFileSync(path.join(root, rel), 'utf8'), content, rel);
  }
});

test('各功能可独立撤销且不会破坏其它补丁或新版任务', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const logger = makeLogger();
  assert.equal(runCli([root, '--all'], { logger }), 0, closeLogs(logger));

  // 先撤销启动：旧版任务、传送补丁和自动更新补丁都应保留
  assert.equal(runCli([root, '--revert-launch-order'], { logger: makeLogger() }), 0);
  let intf = readJson(path.join(root, 'interface.json'));
  assert.ok(!intf.import.some((x) => x.includes('MaaEndPatcherLaunchTasks')));
  assert.ok(intf.import.some((x) => x.includes('MaaEndPatcherLegacyCrafting')));
  assert.equal(intf.version, 'v3.6.0-custom.3');
  assert.equal(fs.existsSync(path.join(root, 'tasks', LAUNCH_TASK_FILE)), false);
  assert.equal(fs.existsSync(path.join(root, 'resource', LAUNCH_HELPER_FILE)), false);
  let nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assert.equal(nodes.MaaEndPatcherLaunchGamePCStart, undefined);
  assert.ok(nodes.MaaEndPatcherLegacyCrafting_Start);
  assert.ok(nodes.ItemTransfer.next.includes('ItemTransferInBackpack'));

  // 再撤销旧版制作：新版 Crafting 与传送、自动更新仍旧保留
  assert.equal(runCli([root, '--revert-legacy-crafting'], { logger: makeLogger() }), 0);
  intf = readJson(path.join(root, 'interface.json'));
  assert.ok(!intf.import.some((x) => x.includes('MaaEndPatcherLegacyCrafting')));
  assert.equal(intf.version, 'v3.6.0-custom.3');
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), false);
  nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assert.equal(nodes.MaaEndPatcherLegacyCrafting_Start, undefined);
  assert.equal(nodes.MaaEndPatcherLegacyBatch_ClickMax, undefined);
  assert.ok(nodes.CraftingStart && nodes.CraftingTaskClickProduce);
  assert.deepEqual(
    Object.keys(readJson(path.join(root, 'resource_adb', 'pipeline', 'nodes.json'))),
    []
  );
  assert.ok(nodes.ItemTransfer.next.includes('ItemTransferInBackpack'));

  // 撤销传送：从 next 精确移除插入项，ItemTransfer 选项恢复原始；不能抹掉其它节点
  assert.equal(runCli([root, '--revert-teleport'], { logger: makeLogger() }), 0);
  const item = readJson(path.join(root, 'tasks', 'ItemTransfer.json'));
  assert.equal(item.option.AutoTeleport, undefined);
  assert.deepEqual(item.task[0].option, ['WhatToTransfer']);
  nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assert.deepEqual(nodes.ItemTransfer.next, ['ItemTransferStart', 'ItemTransferAfterStart']);

  // 撤销自动更新只还原 version，保留本工具以外的 import/字段
  intf.version = 'v3.6.0-custom.3';
  intf.import.push('tasks/Crafting.json');
  writeJson(path.join(root, 'interface.json'), intf);
  assert.equal(runCli([root, '--revert-auto-update'], { logger: makeLogger() }), 0);
  intf = readJson(path.join(root, 'interface.json'));
  assert.equal(intf.version, 'v3.6.0-beta.3');
  assert.ok(intf.import.includes('tasks/Crafting.json'));

  // 撤销快捷键必须真正恢复原始的 globalEnabled=true 与其它热键字段
  assert.equal(runCli([root, '--revert-local-hotkey'], { logger: makeLogger() }), 0);
  const config = readJson(path.join(root, 'config', 'mxu-MaaEnd.json'));
  assert.equal(config.settings.hotkeys.globalEnabled, true);
  assert.equal(config.settings.hotkeys.screenshot, 'F8');
  assert.equal(config.settings.theme, 'dark');
});

test('--version-status 在正式版、公测版、调试版之间切换并保留版本序号', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const metaPath = path.join(root, 'cache', 'maaend-patcher-version.json');

  assert.equal(runCli([root, '--version-status=stable'], { logger: makeLogger() }), 0);
  let intf = readJson(path.join(root, 'interface.json'));
  assert.equal(intf.version, 'v3.6.0');
  let meta = readJson(metaPath);
  assert.equal(meta.sourceVersion, 'v3.6.0-beta.3');
  assert.equal(meta.preNum, 3);
  assert.equal(meta.status, 'stable');
  assert.equal(meta.currentVersion, 'v3.6.0');

  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  intf = readJson(path.join(root, 'interface.json'));
  assert.equal(intf.version, 'v3.6.0-beta.3');
  assert.equal(readJson(metaPath).status, 'beta');

  assert.equal(runCli([root, '--version-status=debug'], { logger: makeLogger() }), 0);
  intf = readJson(path.join(root, 'interface.json'));
  assert.equal(intf.version, 'v3.6.0-custom.3');
  meta = readJson(metaPath);
  assert.equal(meta.status, 'debug');
  assert.equal(meta.currentVersion, 'v3.6.0-custom.3');

  // 切回正式版后再次切到调试版，应仍保留原始序号 3
  assert.equal(runCli([root, '--version-status=stable'], { logger: makeLogger() }), 0);
  assert.equal(runCli([root, '--version-status=debug'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-custom.3');
  // 再切回公测版，应恢复原始的公测版本号
  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
  // 状态已一致时幂等
  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
});

test('--version-status 能从旧版 -custom.N 补丁恢复原始公测版，并拒绝非法参数', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--auto-update'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-custom.3');
  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');

  const before = readJson(path.join(root, 'interface.json')).version;
  assert.equal(runCli([root, '--version-status=alpha'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--version-status', 'stable', '--auto-update'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--version-status'], { logger: makeLogger() }), 1);
  assert.equal(readJson(path.join(root, 'interface.json')).version, before);
});

test('官方 rc 预发布版归类为公测版，切回时保留原 rc 版本号', (t) => {
  const root = createReleaseFixture({ version: 'v3.6.0-rc.1' });
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(patcherModule.getVersionStatus('v3.6.0-rc.1'), 'beta');
  assert.equal(patcherModule.getVersionStatus('v3.6.0-beta.2'), 'beta');
  assert.equal(patcherModule.getVersionStatus('v3.6.0-custom.2'), 'debug');
  assert.equal(patcherModule.getVersionStatus('v3.6.0'), 'stable');
  assert.equal(runCli([root, '--version-status=stable'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0');
  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-rc.1');
});

test('切到调试版后旧版撤销自动更新仍恢复最初来源版本号', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--version-status=stable'], { logger: makeLogger() }), 0);
  assert.equal(runCli([root, '--version-status=debug'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-custom.3');
  assert.equal(runCli([root, '--revert-auto-update'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
});

test('状态切换与旧版 --auto-update 穿插后仍保留原始序号', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--version-status=stable'], { logger: makeLogger() }), 0);
  assert.equal(runCli([root, '--auto-update'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-custom.3');
  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
});

test('beta.0 的序号 0 可在状态切换中保留', (t) => {
  const root = createReleaseFixture({ version: 'v3.6.0-beta.0' });
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--version-status=debug'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-custom.0');
  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.0');
});

test('BETA/RC 大小写不影响自动更新判定与状态切换', (t) => {
  const root = createReleaseFixture({ version: 'v3.6.0-BETA.3' });
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(patcherModule.isAutoUpdateDisabled({ version: 'v3.6.0-BETA.3' }), false);
  assert.equal(patcherModule.isAutoUpdateDisabled({ version: 'v3.6.0-RC.1' }), false);
  assert.equal(patcherModule.getVersionStatus('v3.6.0-BETA.3'), 'beta');
  assert.equal(runCli([root, '--version-status=stable'], { logger: makeLogger() }), 0);
  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-BETA.3');
});

test('备份失败时中止写入并返回非零，不破坏原文件', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'cache'), { recursive: true });
  fs.writeFileSync(path.join(root, 'cache', 'maaend-patcher-backup'), 'not a directory');
  const before = fs.readFileSync(path.join(root, 'interface.json'), 'utf8');
  const logger = makeLogger();
  assert.equal(runCli([root, '--auto-update'], { logger }), 1);
  assert.equal(fs.readFileSync(path.join(root, 'interface.json'), 'utf8'), before);
  assert.match(closeLogs(logger), /备份失败/);
});

test('版本状态元数据写入失败时回滚 interface.json 并返回非零', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'cache', 'maaend-patcher-version.json'), { recursive: true });
  const before = fs.readFileSync(path.join(root, 'interface.json'), 'utf8');
  const logger = makeLogger();
  assert.equal(runCli([root, '--version-status=stable'], { logger }), 1);
  assert.equal(fs.readFileSync(path.join(root, 'interface.json'), 'utf8'), before);
  assert.match(closeLogs(logger), /切换版本状态失败/);
});

test('MaaEnd 更新传送相关文件结构后，撤销传送不会覆盖新版字段或删原生分支', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--teleport'], { logger: makeLogger() }), 0);

  const itemFile = path.join(root, 'tasks', 'ItemTransfer.json');
  const item = readJson(itemFile);
  item.nativeField = 'new-native-value';
  item.option.NativeNewOption = { type: 'switch' };
  item.task[0].option.push('NativeNewOption');
  writeJson(itemFile, item);

  const nodesFile = path.join(root, 'resource', 'pipeline', 'nodes.json');
  const nodes = readJson(nodesFile);
  nodes.NativeNewNode = { next: [] };
  nodes.ItemTransfer.description = 'native-updated';
  writeJson(nodesFile, nodes);

  assert.equal(runCli([root, '--revert-teleport'], { logger: makeLogger() }), 0);
  const afterItem = readJson(itemFile);
  assert.equal(afterItem.nativeField, 'new-native-value');
  assert.ok(afterItem.option.NativeNewOption);
  assert.ok(afterItem.task[0].option.includes('NativeNewOption'));
  assert.ok(afterItem.option.AutoTeleport, '新版文件不匹配补丁后结构时应保持不动');
  const afterNodes = readJson(nodesFile);
  assert.ok(afterNodes.NativeNewNode);
  assert.equal(afterNodes.ItemTransfer.description, 'native-updated');
  assert.ok(afterNodes.ItemTransfer.next.includes('ItemTransferInBackpack'));
});

test('默认应用后最新 interface 备份仍为原始版本，供外置更新检查读取', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--all'], { logger: makeLogger() }), 0);
  const backupDir = path.join(root, 'cache', 'maaend-patcher-backup');
  const interfaceBackups = fs
    .readdirSync(backupDir)
    .map((name) => ({ name, m: /^(\d+)-interface\.json$/.exec(name) }))
    .filter((x) => x.m)
    .sort((a, b) => Number(a.m[1]) - Number(b.m[1]));
  assert.ok(interfaceBackups.length >= 1);
  const latest = interfaceBackups[interfaceBackups.length - 1];
  assert.equal(readJson(path.join(backupDir, latest.name)).version, 'v3.6.0-beta.3');
});

test('revert-local-hotkey 修复“先备份再找备份”导致撤不掉的缺陷，并支持 mxu.json 回退配置', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'maaend-patcher-hotkey-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  writeJson(path.join(root, 'interface.json'), makeInterface());
  writeJson(path.join(root, 'config', 'mxu.json'), {
    settings: { hotkeys: { globalEnabled: true, screenshot: 'F9' } },
  });
  assert.equal(runCli([root, '--local-hotkey'], { logger: makeLogger() }), 0);
  let cfg = readJson(path.join(root, 'config', 'mxu.json'));
  assert.equal(cfg.settings.hotkeys.globalEnabled, false);
  assert.equal(cfg.settings.hotkeys.screenshot, 'F9');
  assert.equal(runCli([root, '--revert-local-hotkey'], { logger: makeLogger() }), 0);
  cfg = readJson(path.join(root, 'config', 'mxu.json'));
  assert.equal(cfg.settings.hotkeys.globalEnabled, true);
  assert.equal(cfg.settings.hotkeys.screenshot, 'F9');

  // 原始配置完全没有 hotkeys 时：撤销应移除本工具写入的 hotkeys，恢复原始结构并保留其它配置
  const root2 = fs.mkdtempSync(path.join(os.tmpdir(), 'maaend-patcher-hotkey-test2-'));
  t.after(() => fs.rmSync(root2, { recursive: true, force: true }));
  writeJson(path.join(root2, 'interface.json'), makeInterface());
  writeJson(path.join(root2, 'config', 'mxu-MaaEnd.json'), { settings: { theme: 'light' } });
  assert.equal(runCli([root2, '--local-hotkey'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root2, 'config', 'mxu-MaaEnd.json')).settings.hotkeys.globalEnabled, false);
  assert.equal(runCli([root2, '--revert-local-hotkey'], { logger: makeLogger() }), 0);
  const cfg2 = readJson(path.join(root2, 'config', 'mxu-MaaEnd.json'));
  assert.equal(cfg2.settings.hotkeys, undefined);
  assert.equal(cfg2.settings.theme, 'light');
});

test('缺 hotkeys 备份 + 后来 MXU 原生写入带 screenshot 的仅前台模式：不误删原生快捷键', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
  writeJson(configFile, { settings: { theme: 'dark', preActionConnectDelaySec: 12 } });
  assert.equal(runCli([root, '--connect-delay=10'], { logger: makeLogger() }), 0);

  // 模拟 MXU/用户后来写入原生仅前台模式及自定义截图键；此前只有 connect-delay 的无 hotkeys 备份。
  const cfg = readJson(configFile);
  cfg.settings.hotkeys = { globalEnabled: false, screenshot: 'F8' };
  writeJson(configFile, cfg);

  assert.equal(runCli([root, '--restore-all'], { logger: makeLogger() }), 0);
  let after = readJson(configFile);
  assert.equal(after.settings.preActionConnectDelaySec, 12);
  assert.equal(after.settings.theme, 'dark');
  assert.deepEqual(after.settings.hotkeys, { globalEnabled: false, screenshot: 'F8' }, 'restore-all 不应误删原生快捷键');

  // 显式撤销快捷键时，原始无 hotkeys 但当前含其它键：只恢复全局开关并保留其它键。
  assert.equal(runCli([root, '--revert-local-hotkey'], { logger: makeLogger() }), 0);
  after = readJson(configFile);
  assert.deepEqual(after.settings.hotkeys, { globalEnabled: true, screenshot: 'F8' });
});

test('版本元数据丢失时版本还原优先最早同 base 备份，避免旧 base 降级', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--version-status=stable'], { logger: makeLogger() }), 0);
  assert.equal(runCli([root, '--version-status=beta'], { logger: makeLogger() }), 0);
  assert.equal(runCli([root, '--version-status=debug'], { logger: makeLogger() }), 0);
  const backupDir = path.join(root, 'cache', 'maaend-patcher-backup');
  // 构造一个更早的旧 base 备份，不能因为“最早”就把 v3.6 降级到 v3.5。
  fs.writeFileSync(path.join(backupDir, '1-interface.json'), JSON.stringify({ name: 'MaaEnd', version: 'v3.5.0', import: [] }));
  fs.rmSync(path.join(root, 'cache', 'maaend-patcher-version.json'), { force: true });

  assert.equal(runCli([root, '--restore-all'], { logger: makeLogger() }), 0);
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
});

test('未应用传送补丁时一键还原不误报“已不是本工具补丁后的状态”', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const logger = makeLogger();
  assert.equal(runCli([root, '--restore-all'], { logger }), 0, closeLogs(logger));
  const log = closeLogs(logger);
  assert.match(log, /tasks\/ItemTransfer\.json 已是原始状态/);
  assert.match(log, /Pipeline 中不存在 ItemTransferInBackpack 分支，已是原始状态/);
  assert.doesNotMatch(log, /已不是本工具补丁后的状态/);
});

test('旧版制作已在原生版本存在时跳过，不产生重复任务', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  // 模拟重构前的原生旧版：Crafting 无 option，且存在 SimpleProductionBatchStart.json
  const craft = makeCraftingData();
  delete craft.option;
  delete craft.task[0].option;
  craft.task[0].entry = 'CraftingStart';
  writeJson(path.join(root, 'tasks', 'Crafting.json'), craft);
  writeJson(path.join(root, 'tasks', 'SimpleProductionBatchStart.json'), {
    task: [{ name: 'SimpleProductionBatchStart', entry: 'SimpleProductionBatchStart' }],
    option: {},
  });
  const nativeIntf = readJson(path.join(root, 'interface.json'));
  nativeIntf.import.push('tasks/SimpleProductionBatchStart.json');
  writeJson(path.join(root, 'interface.json'), nativeIntf);
  const logger = makeLogger();
  assert.equal(runCli([root, '--legacy-crafting'], { logger }), 0, closeLogs(logger));
  assert.match(closeLogs(logger), /already-supported|已原生包含/);
  const intf = readJson(path.join(root, 'interface.json'));
  assert.ok(!intf.import.some((x) => x.includes('MaaEndPatcherLegacyCrafting')));
  assert.equal(fs.existsSync(path.join(root, 'tasks', LEGACY_TASK_FILE)), false);
});

test('仅存在 PC 预任务时，仅为可用模式生成任务并使用预任务默认区服', (t) => {
  const root = createReleaseFixture({ withoutCloud: true });
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const intf = readJson(path.join(root, 'interface.json'));
  intf.import = intf.import.filter((x) => !x.includes('LaunchCloudWeb'));
  writeJson(path.join(root, 'interface.json'), intf);
  const pc = makePretaskPc();
  pc.option.LaunchGamePCRegion.cases = [
    { name: 'CN', label: '国服' },
    { name: 'Steam', label: 'Steam' },
  ];
  pc.option.LaunchGamePCRegion.default_case = 'Steam';
  writeJson(path.join(root, 'tasks', 'pretasks', 'LaunchGamePC.json'), pc);

  assert.equal(runCli([root, '--launch-order'], { logger: makeLogger() }), 0);
  const taskData = readJson(path.join(root, 'tasks', LAUNCH_TASK_FILE));
  assert.deepEqual(taskData.task.map((x) => x.name), ['PatcherLaunchGamePC']);
  assert.deepEqual(taskData.option[LAUNCH_REGION_OPTION].cases.map((x) => x.name), ['CN', 'Steam']);
  assert.equal(taskData.option[LAUNCH_REGION_OPTION].default_case, 'Steam');
  const nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  const baseArgs = nodes[`${LAUNCH_PC_PREFIX}Start`].args;
  assert.equal(baseArgs[baseArgs.length - 1], 'Steam');
  assert.equal(baseArgs[baseArgs.length - 2], 'PC');
  assert.deepEqual(baseArgs.slice(0, 3), [
    '//B',
    '//NoLogo',
    `{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_VBS}`,
  ]);
  assert.equal(nodes[`${LAUNCH_CLOUD_PREFIX}Start`], undefined);
});

test('源码/资源分离布局：interface.json 在 assets 下时写入独立 pipeline 文件并可完整撤销', (t) => {
  const root = createSourceFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const logger = makeLogger();
  assert.equal(runCli([root, '--launch-order', '--legacy-crafting'], { logger }), 0, closeLogs(logger));
  const intf = readJson(path.join(root, 'assets', 'interface.json'));
  assert.ok(intf.import.includes('tasks/MaaEndPatcherLaunchTasks.json'));
  assert.ok(intf.import.includes('tasks/MaaEndPatcherLegacyCrafting.json'));
  assert.ok(fs.existsSync(path.join(root, 'assets', 'resource', 'pipeline', LEGACY_PIPELINE_FILE)));
  assert.ok(fs.existsSync(path.join(root, 'assets', 'resource', 'pipeline', LAUNCH_PIPELINE_FILE)));
  const adbFile = path.join(root, 'assets', 'resource_adb', 'pipeline', LEGACY_ADB_PIPELINE_FILE);
  assert.ok(fs.existsSync(adbFile));
  assert.ok(readJson(adbFile)[`${LEGACY_BATCH_PREFIX}ClickMax`]);
  assert.equal(fs.existsSync(path.join(root, 'assets', 'resource', 'pipeline', 'nodes.json')), false);

  assert.equal(runCli([root, '--revert-launch-order', '--revert-legacy-crafting'], { logger: makeLogger() }), 0);
  assert.equal(fs.existsSync(path.join(root, 'assets', 'resource', 'pipeline', LEGACY_PIPELINE_FILE)), false);
  assert.equal(fs.existsSync(path.join(root, 'assets', 'resource', 'pipeline', LAUNCH_PIPELINE_FILE)), false);
  assert.equal(fs.existsSync(adbFile), false);
  const finalIntf = readJson(path.join(root, 'assets', 'interface.json'));
  assert.ok(!finalIntf.import.some((x) => x.includes('MaaEndPatcher')));
});

test('旧流程兼容降级：缺少新版奖励锚点/InCrafting 时仍生成旧版节点集合', () => {
  const simple = buildLegacyCraftingNodes({ modernRewardFlow: false });
  assert.equal(simple[`${LEGACY_CRAFT_PREFIX}Done`], undefined);
  assert.equal(simple[`${LEGACY_CRAFT_PREFIX}ClickProduceBtn`].anchor, undefined);
  assert.deepEqual(simple[`${LEGACY_CRAFT_PREFIX}ClickProduceBtn`].next, [
    `${LEGACY_CRAFT_PREFIX}MaterialInsufficient`,
    `${LEGACY_CRAFT_PREFIX}CheckMaterialEnough`,
    `${LEGACY_CRAFT_PREFIX}CloseProductPopup`,
  ]);
  assert.deepEqual(simple[`${LEGACY_CRAFT_PREFIX}EnterInMenu`].next, [
    `${LEGACY_CRAFT_PREFIX}MaterialInsufficient`,
    `${LEGACY_CRAFT_PREFIX}ClickProduceBtn`,
  ]);
  const batch = buildLegacyBatchNodes({ hasInCrafting: false, modernRewardFlow: false });
  assert.equal(batch[`${LEGACY_BATCH_PREFIX}CheckInPage`].recognition, 'OCR');
  assert.equal(batch[`${LEGACY_BATCH_PREFIX}ClickProduce`].anchor, undefined);
  assert.equal(batch[`${LEGACY_BATCH_PREFIX}ClickProduce`].next[0], `${LEGACY_BATCH_PREFIX}CheckMaterialEnough`);
});

test('参数校验：未知参数/多目录/同一功能同时应用和撤销/不存在目录均返回 1', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--auto_update'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, root], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--auto-update', '--revert-auto-update'], { logger: makeLogger() }), 1);
  assert.equal(runCli([root, '--all', '--revert-launch-order'], { logger: makeLogger() }), 1);
  assert.equal(runCli([path.join(root, 'missing-dir')], { logger: makeLogger() }), 1);
  for (const helpArg of ['--help', '-h', '/?']) {
    const helpLogger = makeLogger();
    assert.equal(runCli([helpArg], { logger: helpLogger }), 0);
    const helpText = closeLogs(helpLogger);
    assert.match(helpText, /帮助: --help \/ -h \/ \/\?/);
    assert.match(helpText, /一键还原: --restore-all/);
    assert.match(helpText, /不能与其它功能参数同时使用/);
  }
  const restoreConflictLogger = makeLogger();
  assert.equal(runCli([root, '--restore-all', '--teleport'], { logger: restoreConflictLogger }), 1);
  assert.match(closeLogs(restoreConflictLogger), /--restore-all 不能与其它功能参数同时使用/);
  // 失败的参数校验不应修改文件
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
});

test('支持同一次调用中混合应用与撤销不同功能（GUI 同步场景）', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.equal(runCli([root, '--all'], { logger: makeLogger() }), 0);
  // 模拟 GUI：用户取消“解除启动游戏置顶限制”和“快捷键仅前台生效”，
  // 同时重新应用版本后缀相关的自动更新补丁（先撤销，再应用回来）。
  const logger = makeLogger();
  assert.equal(
    runCli(
      [root, '--revert-launch-order', '--revert-local-hotkey', '--auto-update'],
      { logger }
    ),
    0,
    closeLogs(logger)
  );
  const intf = readJson(path.join(root, 'interface.json'));
  assert.equal(intf.version, 'v3.6.0-custom.3');
  assert.ok(!intf.import.some((x) => x.includes('MaaEndPatcherLaunchTasks')));
  assert.ok(intf.import.some((x) => x.includes('MaaEndPatcherLegacyCrafting')));
  assert.equal(readJson(path.join(root, 'config', 'mxu-MaaEnd.json')).settings.hotkeys.globalEnabled, true);
  const nodes = readJson(path.join(root, 'resource', 'pipeline', 'nodes.json'));
  assert.equal(nodes.MaaEndPatcherLaunchGamePCStart, undefined);
  assert.ok(nodes.MaaEndPatcherLegacyCrafting_Start);
  assert.ok(nodes.ItemTransfer.next.includes('ItemTransferInBackpack'));
});

test('revert 操作在未应用时是幂等的并返回成功', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  for (const flag of [
    '--revert-auto-update',
    '--revert-teleport',
    '--revert-local-hotkey',
    '--revert-launch-order',
    '--revert-legacy-crafting',
  ]) {
    const logger = makeLogger();
    assert.equal(runCli([root, flag], { logger }), 0, `${flag}: ${closeLogs(logger)}`);
  }
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
});

test('ItemTransfer.next 原生已包含 ItemTransferInBackpack 时，撤销传送补丁不得误删该分支', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nodesFile = path.join(root, 'resource', 'pipeline', 'nodes.json');
  const nodes = readJson(nodesFile);
  nodes.ItemTransfer.next = ['ItemTransferStart', 'ItemTransferInBackpack', 'ItemTransferAfterStart'];
  writeJson(nodesFile, nodes);

  assert.equal(runCli([root, '--teleport'], { logger: makeLogger() }), 0);
  let now = readJson(nodesFile);
  assert.deepEqual(now.ItemTransfer.next, ['ItemTransferStart', 'ItemTransferInBackpack', 'ItemTransferAfterStart']);
  assert.equal(readJson(path.join(root, 'tasks', 'ItemTransfer.json')).option.AutoTeleport.default_case, 'No');

  assert.equal(runCli([root, '--revert-teleport'], { logger: makeLogger() }), 0);
  now = readJson(nodesFile);
  assert.deepEqual(now.ItemTransfer.next, ['ItemTransferStart', 'ItemTransferInBackpack', 'ItemTransferAfterStart']);
});

test('ItemTransfer.next 为字符串时 patchNodes 也能正确插入分支', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nodesFile = path.join(root, 'resource', 'pipeline', 'nodes.json');
  const nodes = readJson(nodesFile);
  nodes.ItemTransfer.next = 'ItemTransferStart';
  writeJson(nodesFile, nodes);
  assert.equal(runCli([root, '--teleport'], { logger: makeLogger() }), 0);
  let now = readJson(nodesFile);
  assert.deepEqual(now.ItemTransfer.next, ['ItemTransferStart', 'ItemTransferInBackpack']);
  assert.equal(runCli([root, '--revert-teleport'], { logger: makeLogger() }), 0);
  now = readJson(nodesFile);
  assert.deepEqual(now.ItemTransfer.next, ['ItemTransferStart']);
});

test('--unblock-files 清除 Windows Mark-of-the-Web，不修改文件内容也不打其它补丁', (t) => {
  if (process.platform !== 'win32') return t.skip('仅 Windows NTFS 附加数据流');
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const agentFile = path.join(root, 'agent', 'go-service.exe');
  const nodesFile = path.join(root, 'resource', 'pipeline', 'nodes.json');
  fs.writeFileSync(agentFile, 'fake-agent-binary', 'utf8');
  fs.writeFileSync(`${agentFile}:Zone.Identifier`, '[ZoneTransfer]\r\nZoneId=3\r\n');
  fs.writeFileSync(`${nodesFile}:Zone.Identifier`, '[ZoneTransfer]\r\nZoneId=3\r\n');
  assert.equal(fs.statSync(`${agentFile}:Zone.Identifier`).isFile(), true);

  const logger = makeLogger();
  assert.equal(runCli([root, '--unblock-files'], { logger }), 0, closeLogs(logger));
  assert.throws(() => fs.statSync(`${agentFile}:Zone.Identifier`), { code: 'ENOENT' });
  assert.throws(() => fs.statSync(`${nodesFile}:Zone.Identifier`), { code: 'ENOENT' });
  assert.equal(fs.readFileSync(agentFile, 'utf8'), 'fake-agent-binary');
  assert.equal(readJson(path.join(root, 'interface.json')).version, 'v3.6.0-beta.3');
  assert.equal(readJson(path.join(root, 'tasks', 'ItemTransfer.json')).option.AutoTeleport, undefined);
  assert.match(closeLogs(logger), /Windows 下载来源阻止标记：扫描 \d+ 个文件，解除 2 个/);

  // 直接调用也应幂等：没有标记时不报错
  const again = unblockZoneIdentifiers(root, { logger: makeLogger() });
  assert.equal(again.removed, 0);
  assert.equal(again.failed, 0);
});

test('--unblock-files 同时清除补丁工具自身目录的 Mark-of-the-Web', (t) => {
  if (process.platform !== 'win32') return t.skip('仅 Windows NTFS 附加数据流');
  const root = createReleaseFixture();
  const toolRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'maaend-tool-self-unblock-'));
  t.after(() => {
    fs.rmSync(root, { recursive: true, force: true });
    fs.rmSync(toolRoot, { recursive: true, force: true });
  });
  const ownRuntime = path.join(toolRoot, 'runtime');
  fs.mkdirSync(ownRuntime, { recursive: true });
  const ownFile = path.join(ownRuntime, 'node.exe');
  fs.writeFileSync(ownFile, 'tool-own-file', 'utf8');
  fs.writeFileSync(`${ownFile}:Zone.Identifier`, '[ZoneTransfer]\r\nZoneId=3\r\n');
  const target = path.join(root, 'resource', 'pipeline', 'nodes.json');
  fs.writeFileSync(`${target}:Zone.Identifier`, '[ZoneTransfer]\r\nZoneId=3\r\n');

  const logger = makeLogger();
  assert.equal(
    runCli([root, '--unblock-files'], { logger, toolRoot }),
    0,
    closeLogs(logger)
  );
  assert.throws(() => fs.statSync(`${ownFile}:Zone.Identifier`), { code: 'ENOENT' });
  assert.equal(fs.readFileSync(ownFile, 'utf8'), 'tool-own-file');
  assert.throws(() => fs.statSync(`${target}:Zone.Identifier`), { code: 'ENOENT' });
  const output = closeLogs(logger);
  const unblockLines = output.split('\n').filter((line) => line.includes('Windows 下载来源阻止标记：扫描'));
  assert.equal(unblockLines.length, 2);
  assert.match(unblockLines.join('\n'), /解除 1 个/);
});

test('默认应用同时清除 Windows Mark-of-the-Web', (t) => {
  if (process.platform !== 'win32') return t.skip('仅 Windows NTFS 附加数据流');
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const target = path.join(root, 'resource', 'pipeline', 'nodes.json');
  fs.writeFileSync(`${target}:Zone.Identifier`, '[ZoneTransfer]\r\nZoneId=3\r\n');
  const logger = makeLogger();
  assert.equal(runCli([root], { logger }), 0, closeLogs(logger));
  assert.throws(() => fs.statSync(`${target}:Zone.Identifier`), { code: 'ENOENT' });
  assert.match(closeLogs(logger), /\[已应用\] unblock-files/);
});

test('备份按数字时间戳保留和查找，并清理超过上限的旧备份', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const { Patcher } = patcherModule;
  const p = new patcherModule.Patcher(root, { logger: makeLogger() });
  fs.mkdirSync(p.backupDir, { recursive: true });
  const base = 'sample.json';
  for (const ts of ['999', '1000', '1000000000000', '1000000000001']) {
    fs.writeFileSync(path.join(p.backupDir, `${ts}-${base}`), '{}');
  }
  assert.equal(path.basename(p.findBackup(base)), '1000000000001-sample.json');
  // 创建 21 份真实备份后只保留 20 份，且不会误删 before-restore-* 文件
  fs.writeFileSync(path.join(p.backupDir, `before-restore-20260101000000-${base}`), '{}');
  const source = path.join(root, 'source.json');
  for (let i = 0; i < 25; i++) {
    fs.writeFileSync(source, String(i));
    p.backupFile(source);
  }
  const kept = fs.readdirSync(p.backupDir).filter((x) => /^\d+-source\.json$/.test(x));
  assert.equal(kept.length, 20);
  const keptContents = kept.map((name) => fs.readFileSync(path.join(p.backupDir, name), 'utf8'));
  assert.ok(keptContents.includes('0'), '最早的一份原始快照必须保留');
  assert.ok(keptContents.includes('24'), '最新备份必须保留');
  assert.equal(keptContents.filter((x) => x === '0').length, 1, '原始快照只保留一份');
  assert.ok(fs.existsSync(path.join(p.backupDir, `before-restore-20260101000000-${base}`)));
  assert.ok(new Set(kept).size === 20);
});

test('备份上限不淘汰最早原始快照：高压力备份后一键还原仍恢复连接等待与快捷键原值', (t) => {
  const root = createReleaseFixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const configFile = path.join(root, 'config', 'mxu-MaaEnd.json');
  writeJson(configFile, {
    settings: {
      preActionConnectDelaySec: 12,
      hotkeys: { globalEnabled: true, screenshot: 'F8' },
      theme: 'dark',
    },
    instances: [{ id: 'x', name: '日常' }],
  });
  assert.equal(runCli([root, '--connect-delay=10', '--local-hotkey'], { logger: makeLogger() }), 0);
  assert.equal(readJson(configFile).settings.preActionConnectDelaySec, 10);
  assert.equal(readJson(configFile).settings.hotkeys.globalEnabled, false);

  // 模拟长时间使用：同名配置备份远超 20 份上限（当前值均为 10/false）。
  const p = new patcherModule.Patcher(root, { logger: makeLogger() });
  for (let i = 0; i < 25; i++) p.backupFile(configFile);
  const backupNames = fs.readdirSync(p.backupDir).filter((name) => /^\d+-mxu-MaaEnd\.json$/.test(name));
  assert.equal(backupNames.length, 20);
  const earliest = p.listBackups('mxu-MaaEnd.json')[0];
  const earliestData = readJson(earliest.file);
  assert.equal(earliestData.settings.preActionConnectDelaySec, 12, '最早的原始连接等待值应保留');
  assert.equal(earliestData.settings.hotkeys.globalEnabled, true, '最早的原始快捷键值应保留');

  assert.equal(runCli([root, '--restore-all'], { logger: makeLogger() }), 0);
  const after = readJson(configFile);
  assert.equal(after.settings.preActionConnectDelaySec, 12, '高压力备份后仍应恢复连接等待原始值 12');
  assert.equal(after.settings.hotkeys.globalEnabled, true, '高压力备份后仍应恢复快捷键原始值 true');
  assert.equal(after.settings.hotkeys.screenshot, 'F8');
  assert.equal(after.settings.theme, 'dark');
  assert.deepEqual(after.instances, [{ id: 'x', name: '日常' }]);
});
