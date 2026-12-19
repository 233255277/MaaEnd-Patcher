'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const {
  compareVersions,
  getOriginalVersion,
  findWindowsAsset,
  parseArgs,
  validateChannel,
} = require('../maaend-check-update.js');

const projectRoot = path.resolve(__dirname, '..');
const scriptPath = path.join(projectRoot, 'maaend-check-update.js');
const GITHUB_API = 'https://api.github.com/repos/MaaEnd/MaaEnd/releases?per_page=100';
const MAAEND_SITE = 'https://maaend.com/';

function makeTempDir(t, prefix = 'maaend-update-check-') {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function writeJsonFile(file, value, options = {}) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const body = typeof value === 'string' ? value : JSON.stringify(value, null, 2);
  fs.writeFileSync(file, (options.bom ? '\uFEFF' : '') + body, 'utf8');
}

function writeInterface(root, value, options = {}) {
  writeJsonFile(path.join(root, 'interface.json'), value, options);
}

function writeBackup(root, timestamp, value, options = {}) {
  const backupDir = path.join(root, 'cache', 'maaend-patcher-backup');
  const file = path.join(backupDir, `${timestamp}-interface.json`);
  writeJsonFile(file, value, options);
  return file;
}

const githubReleases = [
  {
    tag_name: 'v2.0.0',
    prerelease: false,
    body: '稳定版更新说明',
    assets: [
      {
        name: 'MaaEnd-android-x86_64-v2.0.0.apk',
        browser_download_url: 'https://example.invalid/android.apk',
        size: 10,
      },
      {
        name: 'MaaEnd-darwin-x64-v2.0.0.zip',
        browser_download_url: 'https://example.invalid/darwin.zip',
        size: 20,
      },
      {
        name: 'MaaEnd-win-aarch64-v2.0.0.zip',
        browser_download_url: 'https://example.invalid/win-arm.zip',
        size: 30,
      },
      {
        name: 'MaaEnd-win-x86_64-v2.0.0.exe',
        browser_download_url: 'https://example.invalid/win.exe',
        size: 40,
      },
      {
        name: 'MaaEnd-win-x86_64-v2.0.0.zip',
        browser_download_url: 'https://example.invalid/MaaEnd-win-x86_64-v2.0.0.zip',
        size: 123456,
      },
    ],
  },
  {
    tag_name: 'v2.1.0-beta.1',
    prerelease: true,
    body: '公测版更新说明',
    assets: [
      {
        name: 'MaaEnd-win-x86_64-v2.1.0-beta.1.zip',
        browser_download_url: 'https://example.invalid/MaaEnd-win-x86_64-v2.1.0-beta.1.zip',
        size: 234567,
      },
    ],
  },
];

/**
 * 在子进程的 --require 预加载脚本中替换 fetch，所有响应都来自本地桩。
 * 调用日志用于确认“参数校验失败/仅 require”路径完全没有发起请求。
 */
function createFetchStub(t, scenario) {
  const dir = makeTempDir(t, 'maaend-update-fetch-stub-');
  const preload = path.join(dir, 'stub-fetch.cjs');
  const logFile = path.join(dir, 'fetch-calls.log');
  const source = [
    "'use strict';",
    "const fs = require('node:fs');",
    `const scenario = ${JSON.stringify(scenario)};`,
    `const logFile = ${JSON.stringify(logFile)};`,
    'globalThis.fetch = async (url) => {',
    '  const target = String(url);',
    "  fs.appendFileSync(logFile, target + String.fromCharCode(10), 'utf8');",
    '  let key = null;',
    "  if (target.startsWith('https://api.github.com/')) key = 'github';",
    "  else if (target.startsWith('https://maaend.com/')) key = 'official';",
    "  else if (target.startsWith('https://mirrorchyan.com/')) key = 'mirrorCom';",
    "  else if (target.startsWith('https://mirrorchyan.net/')) key = 'mirrorNet';",
    "  const response = key && scenario[key] ? scenario[key] : { status: 599, body: 'unexpected fetch: ' + target };",
    '  if (response.throw) throw new Error(String(response.throw));',
    "  const body = typeof response.body === 'string' ? response.body : JSON.stringify(response.body);",
    "  return new Response(body, { status: response.status || 200, headers: { 'content-type': response.contentType || 'application/json' } });",
    '};',
    '',
  ];
  fs.writeFileSync(preload, source.join('\n'), 'utf8');

  let spawnSequence = 0;
  const spawnNode = (nodeArgs) => {
    const id = ++spawnSequence;
    const stdoutFile = path.join(dir, `stdout-${id}.log`);
    const stderrFile = path.join(dir, `stderr-${id}.log`);
    const stdoutFd = fs.openSync(stdoutFile, 'w');
    const stderrFd = fs.openSync(stderrFile, 'w');
    let result;
    try {
      // 用临时文件而不是管道捕获输出：在 DSH 的 Windows 沙箱中，Node 创建管道会报 EPERM。
      result = spawnSync(process.execPath, nodeArgs, {
        cwd: projectRoot,
        stdio: ['ignore', stdoutFd, stderrFd],
        // 给首次启动内置 Node.js 的机器留足余量，避免杀毒/磁盘抖动造成偶发超时。
        timeout: 30000,
        windowsHide: true,
      });
    } finally {
      fs.closeSync(stdoutFd);
      fs.closeSync(stderrFd);
    }
    assert.ifError(result.error);
    return {
      status: result.status,
      signal: result.signal,
      stdout: fs.readFileSync(stdoutFile, 'utf8'),
      stderr: fs.readFileSync(stderrFile, 'utf8'),
    };
  };
  const runCli = (args) => spawnNode(['--require', preload, scriptPath, ...args]);
  const calls = () => {
    if (!fs.existsSync(logFile)) return [];
    return fs.readFileSync(logFile, 'utf8').split(/\r?\n/).filter(Boolean);
  };

  return { preload, logFile, spawnNode, runCli, calls };
}

const expectedOutputKeys = [
  'current',
  'latest',
  'hasUpdate',
  'channel',
  'releaseNote',
  'downloadUrl',
  'fileSize',
  'updateType',
  'downloadSource',
  'errorCode',
  'errorMessage',
  'note',
];

test('compareVersions 按 SemVer 逐项比较预发布标识', () => {
  const ordered = [
    '1.0.0-1',
    '1.0.0-2',
    '1.0.0-10',
    '1.0.0-alpha',
    '1.0.0-alpha.1',
    '1.0.0-alpha.beta',
    '1.0.0-beta',
    '1.0.0-beta.2',
    '1.0.0-beta.10',
    '1.0.0-beta.alpha',
    '1.0.0-rc.1',
    '1.0.0',
  ];

  for (let i = 0; i < ordered.length - 1; i++) {
    const lower = ordered[i];
    const higher = ordered[i + 1];
    assert.equal(compareVersions(lower, higher), -1, `${lower} 应低于 ${higher}`);
    assert.equal(compareVersions(higher, lower), 1, `${higher} 应高于 ${lower}`);
  }
  for (const version of ordered) {
    assert.equal(compareVersions(version, version), 0, `${version} 应等于自身`);
  }

  assert.equal(compareVersions('1.0.0-beta', '1.0.0-beta.1'), -1);
  assert.equal(compareVersions('1.0.0-alpha', '1.0.0-alpha.beta'), -1);
  assert.equal(compareVersions('1.0.0-beta.2', '1.0.0-beta.10'), -1);
  assert.equal(compareVersions('1.0.0', '1.0.0-rc.1'), 1);
  assert.equal(compareVersions('1.0.0-beta.1', '1.0.0-beta.alpha'), -1);
});

test('compareVersions 按数值比较数字标识并容忍前导零和超长数字', () => {
  assert.equal(compareVersions('1.0.0-beta.2', '1.0.0-beta.10'), -1);
  assert.equal(compareVersions('1.0.0-beta.01', '1.0.0-beta.1'), 0);
  assert.equal(compareVersions('1.0.0-beta.002', '1.0.0-beta.10'), -1);
  assert.equal(compareVersions('1.0.0-beta.0', '1.0.0-beta.00'), 0);
  assert.equal(compareVersions('1.0.0-1', '1.0.0-alpha'), -1);
  assert.equal(compareVersions('1.0.0-alpha', '1.0.0-1'), 1);
  assert.equal(compareVersions('01.002.0003', '1.2.3'), 0);
  assert.equal(
    compareVersions(
      '1.0.0-beta.999999999999999999999999999999',
      '1.0.0-beta.1000000000000000000000000000000'
    ),
    -1
  );
  assert.equal(
    compareVersions('9007199254740993.0.0', '9007199254740992.0.0'),
    1
  );
});

test('compareVersions 忽略 build metadata、支持可选 v 前缀并安全处理非法版本', () => {
  assert.equal(compareVersions('1.0.0+build.1', '1.0.0+build.2'), 0);
  assert.equal(compareVersions('1.0.0-beta.1+sha.aaa', '1.0.0-beta.1+sha.bbb'), 0);
  assert.equal(compareVersions('1.0.0-beta+meta', '1.0.0-beta'), 0);
  assert.equal(compareVersions('2.0.0+zzz', '1.0.0+aaa'), 1);
  assert.equal(compareVersions('1.0.0-beta.2+zzz', '1.0.0-beta.10+aaa'), -1);
  assert.equal(compareVersions('v1.2.3', '1.2.3'), 0);
  assert.equal(compareVersions('V1.2.3', '1.2.3'), 0);
  assert.equal(compareVersions('v1.0.0-rc.1+build.5', '1.0.0-rc.1'), 0);

  const invalid = [
    '1.0',
    '1.0.0.0',
    '1.0.0-beta..1',
    '1.0.0-',
    '1.0.0+',
    '1.0.0+meta_bad',
    '1.0.0 trailing',
    '1.0.0\n',
    ' 1.0.0',
    'vv1.0.0',
    'not-a-version',
    '',
  ];
  for (const value of invalid) {
    assert.equal(compareVersions(value, '1.0.0'), 0, `${JSON.stringify(value)} 应被视为无法解析`);
    assert.equal(compareVersions('1.0.0', value), 0, `${JSON.stringify(value)} 应被视为无法解析`);
  }
  assert.equal(compareVersions('bad', 'worse'), 0);
});

test('getOriginalVersion 当前为官方版本时以当前版本为准，不被旧备份覆盖', (t) => {
  const root = makeTempDir(t);
  writeBackup(root, '999', { version: 'v1.0.0' });
  writeBackup(root, '1000', { version: 'v2.0.0' });
  writeInterface(root, { version: 'v3.7.0' });

  const backupDir = path.join(root, 'cache', 'maaend-patcher-backup');
  fs.writeFileSync(
    path.join(backupDir, 'manual-interface.json'),
    JSON.stringify({ version: '9.9.9-ignored' }),
    'utf8'
  );

  assert.equal(getOriginalVersion(root), 'v3.7.0');
  writeInterface(root, { version: 'v3.8.0-beta.2' });
  assert.equal(getOriginalVersion(root), 'v3.8.0-beta.2');
  writeInterface(root, { version: 'v3.8.0-rc.1' });
  assert.equal(getOriginalVersion(root), 'v3.8.0-rc.1');
});

test('getOriginalVersion 跳过损坏、无 version 的备份，取最新有效备份并支持备份 BOM', (t) => {
  const root = makeTempDir(t);
  writeBackup(root, '2001', { version: '   ' });
  writeBackup(root, '2000', '{ not valid json');
  writeBackup(root, '1999', { version: '' });
  writeBackup(root, '1998', { name: 'missing version' });
  writeBackup(root, '1997', { version: 'v3.2.1-beta.4' }, { bom: true });
  writeBackup(root, '1500', { version: 'v1.0.0' });
  writeInterface(root, { version: 'v3.2.1-custom.1' });

  assert.equal(getOriginalVersion(root), 'v3.2.1-beta.4');
});

test('getOriginalVersion 当前为调试版时优先同 base 来源，缺失 interface 时按数字时间戳取最新备份', (t) => {
  const debugRoot = makeTempDir(t);
  // 状态切换会留下更新的正式版备份；原始公测版备份更早，但仍应作为来源。
  writeBackup(debugRoot, '1000', { version: 'v3.6.0-beta.5' });
  writeBackup(debugRoot, '2000', { version: 'v3.6.0' });
  writeBackup(debugRoot, '1500', { version: 'v3.5.0' });
  writeInterface(debugRoot, { version: 'v3.6.0-custom.1' });
  assert.equal(getOriginalVersion(debugRoot), 'v3.6.0-beta.5');

  const fallbackRoot = makeTempDir(t);
  writeBackup(fallbackRoot, '999', { version: 'v1.0.0' });
  writeBackup(fallbackRoot, '1000', { version: 'v2.0.0' });
  assert.equal(getOriginalVersion(fallbackRoot), 'v2.0.0');
});

test('getOriginalVersion 官方非 beta/rc 预发布版与指纹失效的 meta 不会回退到旧 beta', (t) => {
  const root = makeTempDir(t);
  writeBackup(root, '1000', { version: 'v3.6.0-beta.3' });
  writeInterface(root, { version: 'v3.6.0-preview.1', officialPreviewField: 'from-official' });
  writeJsonFile(path.join(root, 'cache', 'maaend-patcher-version.json'), {
    sourceVersion: 'v3.6.0-beta.3',
    baseVersion: '3.6.0',
    preNum: 3,
    status: 'stable',
    currentVersion: 'v3.6.0',
    officialFingerprint: 'old-official-content-fingerprint',
  });
  assert.equal(getOriginalVersion(root), 'v3.6.0-preview.1');

  // custom 版本 + 官方内容已变化（meta 指纹失效）：应回退当前基版本，而不是旧 beta.3。
  const customRoot = makeTempDir(t);
  writeBackup(customRoot, '1000', { version: 'v3.6.0-beta.3' });
  writeInterface(customRoot, { version: 'v3.6.0-custom.3', officialNewField: 'from-ga' });
  writeJsonFile(path.join(customRoot, 'cache', 'maaend-patcher-version.json'), {
    sourceVersion: 'v3.6.0-beta.3',
    baseVersion: '3.6.0',
    preNum: 3,
    status: 'debug',
    currentVersion: 'v3.6.0-custom.3',
    officialFingerprint: 'stale-fingerprint',
  });
  assert.equal(getOriginalVersion(customRoot), 'v3.6.0');
});

test('getOriginalVersion 调试版 meta 缺失时取最早同 base 备份（与 restore-all 一致）', (t) => {
  const root = makeTempDir(t);
  // stable → beta → debug 的备份顺序：原始 stable 最早，随后是中间 beta。
  writeBackup(root, '1000', { version: 'v3.6.0' });
  writeBackup(root, '1500', { version: 'v3.6.0-beta.1' });
  writeInterface(root, { version: 'v3.6.0-custom.3' });
  assert.equal(getOriginalVersion(root), 'v3.6.0');
});

test('getOriginalVersion 官方升级后旧备份与旧状态记录不会把当前版本误报成旧 beta', (t) => {
  const root = makeTempDir(t);
  writeBackup(root, '1000', { version: 'v3.6.0-beta.3' });
  writeInterface(root, { version: 'v3.6.0-custom.3' });
  fs.writeFileSync(
    path.join(root, 'cache', 'maaend-patcher-version.json'),
    JSON.stringify({
      sourceVersion: 'v3.6.0-beta.3',
      baseVersion: '3.6.0',
      preNum: 3,
      status: 'debug',
      currentVersion: 'v3.6.0-custom.3',
    }),
    'utf8'
  );
  assert.equal(getOriginalVersion(root), 'v3.6.0-beta.3');

  // 官方更新覆盖 interface.json 后，当前已是正式版，必须直接使用当前版本。
  writeInterface(root, { version: 'v3.7.0' });
  assert.equal(getOriginalVersion(root), 'v3.7.0');
});

test('getOriginalVersion 没有有效备份时回退 interface.json 并处理 BOM 与 -custom.N', (t) => {
  const root = makeTempDir(t);
  writeBackup(root, '1000', '{ broken backup');
  writeInterface(root, { version: 'v2.8.1-beta.2-custom.17' }, { bom: true });
  assert.equal(getOriginalVersion(root), 'v2.8.1-beta.2');

  const plainRoot = makeTempDir(t);
  writeInterface(plainRoot, { version: '2.5.0' });
  assert.equal(getOriginalVersion(plainRoot), '2.5.0');
});

test('getOriginalVersion 在目录缺失、interface.json 损坏或无 version 时返回 null', (t) => {
  const base = makeTempDir(t);
  assert.equal(getOriginalVersion(path.join(base, 'missing')), null);

  const missingInterface = makeTempDir(t);
  assert.equal(getOriginalVersion(missingInterface), null);

  const invalidInterface = makeTempDir(t);
  writeInterface(invalidInterface, '{ broken json');
  assert.equal(getOriginalVersion(invalidInterface), null);

  const noVersion = makeTempDir(t);
  writeInterface(noVersion, { name: 'MaaEnd without version' });
  assert.equal(getOriginalVersion(noVersion), null);

  const emptyVersion = makeTempDir(t);
  writeInterface(emptyVersion, { version: '   ' });
  assert.equal(getOriginalVersion(emptyVersion), null);
});

test('getOriginalVersion 按版本状态记录区分正式版、公测版与调试版', (t) => {
  const root = makeTempDir(t);
  writeBackup(root, '1000', { version: 'v3.6.0-beta.3' });
  const metaPath = path.join(root, 'cache', 'maaend-patcher-version.json');
  const writeMeta = (status, currentVersion) => {
    fs.writeFileSync(
      metaPath,
      JSON.stringify({
        sourceVersion: 'v3.6.0-beta.3',
        baseVersion: '3.6.0',
        preNum: 3,
        status,
        currentVersion,
      }),
      'utf8'
    );
  };

  writeInterface(root, { version: 'v3.6.0' });
  writeMeta('stable', 'v3.6.0');
  assert.equal(getOriginalVersion(root), 'v3.6.0');

  writeInterface(root, { version: 'v3.6.0-beta.3' });
  writeMeta('beta', 'v3.6.0-beta.3');
  assert.equal(getOriginalVersion(root), 'v3.6.0-beta.3');

  writeInterface(root, { version: 'v3.6.0-custom.3' });
  writeMeta('debug', 'v3.6.0-custom.3');
  assert.equal(getOriginalVersion(root), 'v3.6.0-beta.3');

  // 状态切换过程可能留下中间正式版备份；撤销后当前版本回到记录里的来源版本时，
  // 应直接使用当前版本，而不是被更新的中间备份误导。
  writeBackup(root, '2000', { version: 'v3.6.0' });
  writeInterface(root, { version: 'v3.6.0-beta.3' });
  assert.equal(getOriginalVersion(root), 'v3.6.0-beta.3');

  // 当前 interface 已是可比较的正式版时，直接以当前版本为准（例如官方升级覆盖）。
  writeInterface(root, { version: 'v9.9.9' });
  assert.equal(getOriginalVersion(root), 'v9.9.9');
});

test('findWindowsAsset 优先 zip，并过滤非 Windows 或非 x64 资产', () => {
  const macZip = { name: 'MaaEnd-darwin-x64-v3.0.0.zip' };
  const linuxZip = { name: 'MaaEnd-linux-x64-v3.0.0.zip' };
  const windowsArmZip = { name: 'MaaEnd-win-aarch64-v3.0.0.zip' };
  const windowsX86Zip = { name: 'MaaEnd-win-x86-v3.0.0.zip' };
  const windowsExe = { name: 'MaaEnd-win32-x64-v3.0.0.exe' };
  const windows7z = { name: 'MaaEnd-win-amd64-v3.0.0.7z' };
  const windowsZip = { name: 'MaaEnd-win-x86_64-v3.0.0.zip' };
  const androidApk = { name: 'MaaEnd-android-x86_64-v3.0.0.apk' };

  assert.equal(
    findWindowsAsset([
      macZip,
      linuxZip,
      windowsArmZip,
      windowsX86Zip,
      androidApk,
      windowsExe,
      windows7z,
      windowsZip,
    ]),
    windowsZip
  );
  assert.equal(findWindowsAsset([windowsZip, windowsExe]), windowsZip);
  assert.equal(findWindowsAsset([windowsExe, windowsZip]), windowsZip);
  assert.equal(findWindowsAsset([null, windowsZip]), windowsZip);
  assert.equal(findWindowsAsset([windowsExe, windows7z]), windowsExe);
  assert.equal(findWindowsAsset([windows7z, windowsExe]), windows7z);
  assert.equal(findWindowsAsset([{ name: 'MaaEnd-win-x86-64.7z' }]).name, 'MaaEnd-win-x86-64.7z');
});

test('findWindowsAsset 对无匹配或非法输入返回 null', () => {
  const nonMatches = [
    'MaaEnd-linux-x64.zip',
    'MaaEnd-macos-x86_64.zip',
    'MaaEnd-darwin-x64.zip',
    'MaaEnd-android-x86_64.zip',
    'MaaEnd-win-aarch64.zip',
    'MaaEnd-win-arm64.exe',
    'MaaEnd-win-x86.zip',
    'MaaEnd-win-ia64.zip',
    'MaaEnd-win-x64.apk',
    'MaaEnd-win-x64.tar.gz',
    'MaaEnd-win-x64.zip.sig',
    'MaaEnd-win-x64',
  ];
  for (const name of nonMatches) {
    assert.equal(findWindowsAsset([{ name }]), null, name);
  }
  assert.equal(findWindowsAsset([]), null);
  assert.equal(findWindowsAsset(null), null);
  assert.equal(findWindowsAsset(undefined), null);
  assert.equal(findWindowsAsset('not-an-array'), null);
});

test('validateChannel 与 parseArgs 仅接受 stable/beta，留空自动，多余参数报错', () => {
  assert.equal(validateChannel(undefined), null);
  assert.equal(validateChannel(null), null);
  assert.equal(validateChannel(''), null);
  assert.equal(validateChannel('   '), null);
  assert.equal(validateChannel('stable'), 'stable');
  assert.equal(validateChannel('beta'), 'beta');
  assert.equal(validateChannel(' BETA '), 'beta');
  for (const invalid of ['nightly', 'rc', 'auto', 'stable beta']) {
    assert.throws(() => validateChannel(invalid), (err) => {
      assert.match(err.message, /无效的更新频道/);
      assert.match(err.message, /stable/);
      assert.match(err.message, /beta/);
      return true;
    });
  }

  const fallbackRoot = path.join(os.tmpdir(), 'maaend-default-root-for-test');
  assert.deepEqual(parseArgs([], fallbackRoot), {
    root: path.resolve(fallbackRoot),
    channel: null,
  });
  assert.equal(parseArgs([]).root, projectRoot);

  assert.deepEqual(parseArgs([fallbackRoot]), {
    root: path.resolve(fallbackRoot),
    channel: null,
  });
  assert.deepEqual(parseArgs([fallbackRoot, 'BETA']), {
    root: path.resolve(fallbackRoot),
    channel: 'beta',
  });
  assert.deepEqual(parseArgs([fallbackRoot, '']), {
    root: path.resolve(fallbackRoot),
    channel: null,
  });
  assert.throws(() => parseArgs([fallbackRoot, 'nightly']), /无效的更新频道/);
  assert.throws(() => parseArgs([fallbackRoot, 'stable', 'extra']), /参数过多/);
  assert.throws(() => parseArgs('not-an-array'), TypeError);
});

test('CLI --help/-h//? 返回用法且不请求网络；入口级参数错误也不回显 CDK', (t) => {
  const stub = createFetchStub(t, {});
  for (const arg of ['--help', '-h', '/?']) {
    const result = stub.runCli([arg]);
    assert.equal(result.status, 0, `${arg}: ${result.stderr}`);
    assert.equal(result.stderr, '');
    assert.match(result.stdout, /用法:/);
    assert.match(result.stdout, /--cdk/);
    assert.match(result.stdout, /帮助:/);
  }
  assert.deepEqual(stub.calls(), []);
  assert.deepEqual(parseArgs(['--help']), { help: true });
  assert.deepEqual(parseArgs(['-h']), { help: true });
  assert.deepEqual(parseArgs(['/?']), { help: true });

  const secret = 'ENTRY-REDACT-CDK-123';
  let result = stub.runCli(['--cdk', secret, '--unknown-flag']);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /未知参数/);
  assert.ok(!result.stderr.includes(secret), '入口级未知参数错误不得回显 CDK');

  result = stub.runCli(['--cdk=' + secret, 'stable', 'extra', 'extra2']);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /参数过多/);
  assert.ok(!result.stderr.includes(secret), '入口级参数过多错误不得回显 CDK');
  for (const typoArgs of [
    ['--cdk:' + secret, '--unknown-flag'],
    ['-cdk=' + secret, '--unknown-flag'],
    ['--cdk' + secret, '--unknown-flag'],
  ]) {
    const typoResult = stub.runCli(typoArgs);
    assert.equal(typoResult.status, 1, typoArgs.join(' '));
    assert.equal(typoResult.stdout, '');
    assert.match(typoResult.stderr, /未知参数/);
    assert.ok(!typoResult.stderr.includes(secret), `拼写错误参数不得回显 CDK: ${typoArgs[0]}`);
  }
  for (const embeddedArg of [
    '--bad=--cdk:' + secret,
    '--bad=-cdk=' + secret,
    '--bad=--cdk' + secret,
  ]) {
    const embeddedResult = stub.runCli([embeddedArg]);
    assert.equal(embeddedResult.status, 1, embeddedArg);
    assert.equal(embeddedResult.stdout, '');
    assert.match(embeddedResult.stderr, /未知参数/);
    assert.ok(!embeddedResult.stderr.includes(secret), `未知参数值内嵌 CDK 也不得回显: ${embeddedArg}`);
  }
  assert.deepEqual(stub.calls(), []);
});

test('CLI 成功时 stdout 只有约定字段的 JSON（本地 fetch 桩）', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0-custom.7' });
  const stub = createFetchStub(t, {
    github: { status: 200, body: githubReleases },
  });

  const result = stub.runCli([root]);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');

  const info = JSON.parse(result.stdout);
  const expected = {
    current: '1.0.0',
    latest: 'v2.0.0',
    hasUpdate: true,
    channel: 'stable',
    releaseNote: '稳定版更新说明',
    downloadUrl: 'https://example.invalid/MaaEnd-win-x86_64-v2.0.0.zip',
    fileSize: 123456,
    updateType: 'full',
    downloadSource: 'github',
    errorCode: 0,
    errorMessage: '',
    note: '',
  };
  assert.deepEqual(info, expected);
  assert.deepEqual(Object.keys(info), expectedOutputKeys);
  assert.deepEqual(stub.calls(), [GITHUB_API]);
});

test('CLI 未传频道时根据去除 custom 后的预发布版本自动选择 beta', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '2.0.0-beta.1-custom.3' });
  const stub = createFetchStub(t, {
    github: { status: 200, body: githubReleases },
  });

  const result = stub.runCli([root]);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  const info = JSON.parse(result.stdout);
  assert.deepEqual(info, {
    current: '2.0.0-beta.1',
    latest: 'v2.1.0-beta.1',
    hasUpdate: true,
    channel: 'beta',
    releaseNote: '公测版更新说明',
    downloadUrl: 'https://example.invalid/MaaEnd-win-x86_64-v2.1.0-beta.1.zip',
    fileSize: 234567,
    updateType: 'full',
    downloadSource: 'github',
    errorCode: 0,
    errorMessage: '',
    note: '',
  });
  assert.deepEqual(Object.keys(info), expectedOutputKeys);
  assert.deepEqual(stub.calls(), [GITHUB_API]);
});

test('CLI 公测频道在正式版已发布时选择更新的正式版，不再推荐旧 beta', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: 'v3.6.0-beta.5' });
  const releases = [
    {
      tag_name: 'v3.6.0-beta.5',
      prerelease: true,
      body: '旧的公测版',
      assets: [
        {
          name: 'MaaEnd-win-x86_64-v3.6.0-beta.5.zip',
          browser_download_url: 'https://example.invalid/beta5.zip',
          size: 100,
        },
      ],
    },
    {
      tag_name: 'v3.6.0',
      prerelease: false,
      body: '正式版发布说明',
      assets: [
        {
          name: 'MaaEnd-win-x86_64-v3.6.0.zip',
          browser_download_url: 'https://example.invalid/stable360.zip',
          size: 200,
        },
      ],
    },
    {
      tag_name: 'v3.5.1',
      prerelease: false,
      body: '旧正式版',
      assets: [
        {
          name: 'MaaEnd-win-x86_64-v3.5.1.zip',
          browser_download_url: 'https://example.invalid/stable351.zip',
          size: 50,
        },
      ],
    },
  ];
  const stub = createFetchStub(t, { github: { status: 200, body: releases } });
  const result = stub.runCli([root, 'beta']);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  const info = JSON.parse(result.stdout);
  assert.equal(info.channel, 'beta');
  assert.equal(info.latest, 'v3.6.0');
  assert.equal(info.hasUpdate, true);
  assert.equal(info.releaseNote, '正式版发布说明');
  assert.equal(info.downloadUrl, 'https://example.invalid/stable360.zip');
  assert.match(info.note, /^$/);
});

test('GitHub 正式频道不接受仅有 beta 或被误标为正式版的预发布 tag', (t) => {
  for (const prereleaseFlag of [true, false]) {
    const root = makeTempDir(t);
    writeInterface(root, { version: 'v3.6.0' });
    const stub = createFetchStub(t, {
      github: {
        status: 200,
        body: [
          {
            tag_name: 'v3.7.0-beta.1',
            prerelease: prereleaseFlag,
            draft: false,
            body: '',
            assets: [],
          },
        ],
      },
    });
    const result = stub.runCli([root, 'stable', '--source', 'github']);
    assert.equal(result.status, 1, result.stderr);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, /正式版/);
  }
});

test('GitHub 公测频道只接受正式版、beta 与 rc，不把 nightly/alpha/custom 当公测', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: 'v1.0.0' });
  const stub = createFetchStub(t, {
    github: {
      status: 200,
      body: [
        { tag_name: 'v3.7.0-nightly.1', prerelease: true, draft: false, body: '', assets: [] },
        { tag_name: 'v3.7.0-alpha.1', prerelease: true, draft: false, body: '', assets: [] },
        { tag_name: 'v3.7.0-custom.1', prerelease: true, draft: false, body: '', assets: [] },
        { tag_name: 'v3.6.0', prerelease: false, draft: false, body: '正式版', assets: [] },
      ],
    },
  });
  const result = stub.runCli([root, 'beta', '--source', 'github']);
  assert.equal(result.status, 0, result.stderr);
  const info = JSON.parse(result.stdout);
  assert.equal(info.latest, 'v3.6.0');
  assert.equal(info.channel, 'beta');
});

test('CLI 在 interface.json 缺失但存在有效备份时仍能完成检查', (t) => {
  const root = makeTempDir(t);
  writeBackup(root, '1000', { version: '1.0.0' });
  const stub = createFetchStub(t, {
    github: { status: 200, body: githubReleases },
  });

  const result = stub.runCli([root]);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  const info = JSON.parse(result.stdout);
  assert.equal(info.current, '1.0.0');
  assert.equal(info.latest, 'v2.0.0');
  assert.deepEqual(stub.calls(), [GITHUB_API]);
});

test('CLI 拒绝非法频道：退出 1、错误清晰且不调用 fetch', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });
  const stub = createFetchStub(t, {
    github: { status: 200, body: githubReleases },
  });

  const result = stub.runCli([root, 'nightly']);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /无效的更新频道/);
  assert.match(result.stderr, /nightly/);
  assert.match(result.stderr, /stable/);
  assert.match(result.stderr, /beta/);
  assert.deepEqual(stub.calls(), []);
});

test('CLI 拒绝多余位置参数：退出 1 且不调用 fetch', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });
  const stub = createFetchStub(t, {
    github: { status: 200, body: githubReleases },
  });

  const result = stub.runCli([root, 'stable', 'extra']);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /参数过多/);
  assert.deepEqual(stub.calls(), []);
});

test('CLI 根目录不存在：退出 1、指出目录且不调用 fetch', (t) => {
  const base = makeTempDir(t);
  const missingRoot = path.join(base, 'missing-install');
  const stub = createFetchStub(t, {
    github: { status: 200, body: githubReleases },
  });

  const result = stub.runCli([missingRoot]);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /MaaEnd 安装目录不存在/);
  assert.ok(result.stderr.includes(missingRoot));
  assert.deepEqual(stub.calls(), []);
});

test('CLI 缺少 interface.json 且无备份：退出 1 并给出清晰错误且不调用 fetch', (t) => {
  const root = makeTempDir(t);
  const stub = createFetchStub(t, {
    github: { status: 200, body: githubReleases },
  });

  const result = stub.runCli([root, 'stable']);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /无法确定 MaaEnd 原始版本号/);
  assert.match(result.stderr, /interface\.json/);
  assert.match(result.stderr, /cache\/maaend-patcher-backup/);
  assert.deepEqual(stub.calls(), []);
});

test('require 入口不执行 CLI、不发起网络且只导出辅助函数', (t) => {
  const stub = createFetchStub(t, {
    github: { status: 200, body: githubReleases },
  });
  const probe = [
    `const mod = require(${JSON.stringify(scriptPath)});`,
    'process.stdout.write(JSON.stringify(Object.keys(mod).sort()));',
  ].join('\n');

  const result = stub.spawnNode(['--require', stub.preload, '-e', probe]);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  assert.deepEqual(JSON.parse(result.stdout), [
    'compareVersions',
    'findWindowsAsset',
    'getOriginalVersion',
    'parseArgs',
    'validateChannel',
  ]);
  assert.deepEqual(stub.calls(), []);
});

test('CLI GitHub 失败后按顺序回退官网，并保持输出字段', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });
  const stub = createFetchStub(t, {
    github: { status: 500, body: 'GitHub upstream unavailable', contentType: 'text/plain' },
    official: {
      status: 200,
      contentType: 'text/html; charset=utf-8',
      body: '<html><body><h1>MaaEnd</h1><p>Latest version: v2.3.0</p><a href="/download">下载</a></body></html>',
    },
  });

  const result = stub.runCli([root]);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  const info = JSON.parse(result.stdout);
  assert.deepEqual(info, {
    current: '1.0.0',
    latest: 'v2.3.0',
    hasUpdate: true,
    channel: 'stable',
    releaseNote: '',
    downloadUrl: 'https://maaend.com/',
    fileSize: 0,
    updateType: 'full',
    downloadSource: 'official-site',
    errorCode: 0,
    errorMessage: '',
    note: 'GitHub 不可用，已从 MaaEnd 官网获取版本号',
  });
  assert.deepEqual(Object.keys(info), expectedOutputKeys);
  assert.deepEqual(stub.calls(), [GITHUB_API, MAAEND_SITE]);
});

test('CLI 按 GitHub -> 官网 -> MirrorChyan 顺序回退，并拒绝非 2xx 伪成功响应', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });
  const stub = createFetchStub(t, {
    github: { status: 200, body: 'this is not JSON', contentType: 'text/plain' },
    official: { status: 503, body: 'site unavailable', contentType: 'text/plain' },
    mirrorCom: {
      status: 500,
      body: {
        code: 0,
        msg: '',
        data: {
          version_name: 'v9.9.9-must-be-rejected',
          release_note: '错误响应',
          url: 'https://example.invalid/wrong.zip',
          filesize: 1,
          update_type: 'full',
        },
      },
    },
    mirrorNet: {
      status: 200,
      body: {
        code: 0,
        msg: '',
        data: {
          version_name: 'v2.4.0',
          release_note: '镜像说明',
          url: 'https://example.invalid/MaaEnd-win-x86_64-v2.4.0.zip',
          filesize: 777,
          update_type: 'full',
        },
      },
    },
  });

  const result = stub.runCli([root]);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  const info = JSON.parse(result.stdout);
  assert.deepEqual(info, {
    current: '1.0.0',
    latest: 'v2.4.0',
    hasUpdate: true,
    channel: 'stable',
    releaseNote: '镜像说明',
    downloadUrl: 'https://example.invalid/MaaEnd-win-x86_64-v2.4.0.zip',
    fileSize: 777,
    updateType: 'full',
    downloadSource: 'mirrorchyan',
    errorCode: 0,
    errorMessage: '',
    note: 'GitHub 与官网均不可用，已回退到 MirrorChyan API（下载链接可能需要 CDK）',
  });
  assert.deepEqual(Object.keys(info), expectedOutputKeys);

  const calls = stub.calls();
  assert.equal(calls.length, 4);
  assert.equal(calls[0], GITHUB_API);
  assert.equal(calls[1], MAAEND_SITE);
  assert.ok(calls[2].startsWith('https://mirrorchyan.com/api/resources/MaaEnd/latest?'));
  assert.ok(calls[3].startsWith('https://mirrorchyan.net/api/resources/MaaEnd/latest?'));
  assert.match(calls[2], /channel=stable/);
});

test('CLI 所有来源失败时退出 1、stdout 为空并保留各来源错误信息', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });
  const stub = createFetchStub(t, {
    github: { throw: 'offline-github' },
    official: { status: 503, body: 'down', contentType: 'text/plain' },
    mirrorCom: { status: 500, body: 'down', contentType: 'text/plain' },
    mirrorNet: { throw: 'offline-mirror' },
  });

  const result = stub.runCli([root]);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /检查更新失败/);
  assert.match(result.stderr, /GitHub API 请求失败：offline-github/);
  assert.match(result.stderr, /官网 HTTP 503/);
  assert.match(result.stderr, /MirrorChyan 请求失败/);
  assert.equal(stub.calls().length, 4);
});

test('getOriginalVersion 在源码布局下回退读取 assets/interface.json', (t) => {
  const root = makeTempDir(t);
  writeJsonFile(path.join(root, 'assets', 'interface.json'), { version: 'v3.6.0-custom.2' });
  assert.equal(getOriginalVersion(root), 'v3.6.0');
});

test('getOriginalVersion 跳过已改成 -custom 的 interface 备份，优先取更早的原始版本备份', (t) => {
  const root = makeTempDir(t);
  writeBackup(root, 1000, { version: 'v3.6.0-beta.3' });
  writeBackup(root, 2000, { version: 'v3.6.0-custom.3' });
  assert.equal(getOriginalVersion(root), 'v3.6.0-beta.3');
});

test('parseArgs 支持 Mirror 更新方式与 --cdk / 环境变量，并校验参数', () => {
  const fallbackRoot = path.join(os.tmpdir(), 'maaend-default-root-for-mirror-test');
  const previousCdk = process.env.MIRRORCHYAN_CDK;
  try {
    delete process.env.MIRRORCHYAN_CDK;
    assert.deepEqual(parseArgs([fallbackRoot, 'stable', '--source', 'mirror', '--cdk', 'TEST-CDK']), {
      root: path.resolve(fallbackRoot),
      channel: 'stable',
      source: 'mirror',
      cdk: 'TEST-CDK',
    });
    assert.deepEqual(parseArgs([fallbackRoot, '--source=mirror', '--cdk=ABC']), {
      root: path.resolve(fallbackRoot),
      channel: null,
      source: 'mirror',
      cdk: 'ABC',
    });
    assert.throws(() => parseArgs([fallbackRoot, '--source', 'mirror']), /需要提供 CDK/);
    assert.throws(() => parseArgs([fallbackRoot, '--source', 'mirrorx']), /无效的更新方式/);
    assert.throws(() => parseArgs([fallbackRoot, '--cdk']), /缺少参数值/);
    assert.throws(() => parseArgs([fallbackRoot, '--unknown-flag']), /未知参数/);

    process.env.MIRRORCHYAN_CDK = 'ENV-CDK';
    assert.deepEqual(parseArgs([fallbackRoot, '--source', 'mirror']), {
      root: path.resolve(fallbackRoot),
      channel: null,
      source: 'mirror',
      cdk: 'ENV-CDK',
    });
    // 命令行显式传入空 --cdk 应覆盖环境变量
    assert.deepEqual(parseArgs([fallbackRoot, '--cdk', '']), {
      root: path.resolve(fallbackRoot),
      channel: null,
    });
  } finally {
    if (previousCdk === undefined) delete process.env.MIRRORCHYAN_CDK;
    else process.env.MIRRORCHYAN_CDK = previousCdk;
  }
});

test('CLI Mirror 方式携带 CDK 请求并返回下载链接，输出不泄露 CDK', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });
  const stub = createFetchStub(t, {
    mirrorCom: {
      status: 200,
      body: {
        code: 0,
        msg: 'success',
        data: {
          version_name: 'v2.4.0',
          release_note: '镜像说明',
          url: 'https://example.invalid/MaaEnd-mirror-v2.4.0.zip',
          filesize: 777,
          update_type: 'full',
        },
      },
    },
  });
  const secret = 'SUPER-SECRET-CDK';
  const result = stub.runCli([root, 'stable', '--source', 'mirror', '--cdk', secret]);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  assert.ok(!result.stdout.includes(secret));
  const info = JSON.parse(result.stdout);
  assert.deepEqual(info, {
    current: '1.0.0',
    latest: 'v2.4.0',
    hasUpdate: true,
    channel: 'stable',
    releaseNote: '镜像说明',
    downloadUrl: 'https://example.invalid/MaaEnd-mirror-v2.4.0.zip',
    fileSize: 777,
    updateType: 'full',
    downloadSource: 'mirrorchyan',
    errorCode: 0,
    errorMessage: '',
    note: '已通过 MirrorChyan API 与用户提供的 CDK 检查更新',
  });
  assert.deepEqual(Object.keys(info), expectedOutputKeys);
  const calls = stub.calls();
  assert.equal(calls.length, 1);
  const url = new URL(calls[0]);
  assert.equal(url.origin + url.pathname, 'https://mirrorchyan.com/api/resources/MaaEnd/latest');
  assert.equal(url.searchParams.get('current_version'), '1.0.0');
  assert.equal(url.searchParams.get('channel'), 'stable');
  assert.equal(url.searchParams.get('user_agent'), 'MXU');
  assert.equal(url.searchParams.get('os'), 'windows');
  assert.equal(url.searchParams.get('arch'), 'amd64');
  assert.equal(url.searchParams.get('cdk'), secret);
});

test('CLI Mirror 方式缺少 CDK 时直接失败且不发起请求', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });
  const stub = createFetchStub(t, { mirrorCom: { status: 200, body: { code: 0, data: { version_name: 'v2.0.0' } } } });
  const previousCdk = process.env.MIRRORCHYAN_CDK;
  delete process.env.MIRRORCHYAN_CDK;
  try {
    const result = stub.runCli([root, '--source', 'mirror']);
    assert.equal(result.status, 1);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, /需要提供 CDK/);
    assert.deepEqual(stub.calls(), []);
  } finally {
    if (previousCdk !== undefined) process.env.MIRRORCHYAN_CDK = previousCdk;
  }
});

test('CLI Mirror 方式支持环境变量 CDK、无更新无链接不算失败，并使用 interface 的 RID', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: 'v1.0.0', mirrorchyan_rid: 'MaaEnd_exec' });
  const stub = createFetchStub(t, {
    mirrorCom: {
      status: 200,
      body: {
        code: 0,
        msg: 'current resource latest version is v1.0.0',
        data: { version_name: 'v1.0.0', release_note: '', update_type: 'full', filesize: 0 },
      },
    },
  });
  const previousCdk = process.env.MIRRORCHYAN_CDK;
  process.env.MIRRORCHYAN_CDK = 'ENV-SECRET';
  try {
    const result = stub.runCli([root, '--source=mirror']);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stderr, '');
    assert.ok(!result.stdout.includes('ENV-SECRET'));
    const info = JSON.parse(result.stdout);
    assert.equal(info.current, 'v1.0.0');
    assert.equal(info.latest, 'v1.0.0');
    assert.equal(info.hasUpdate, false);
    assert.equal(info.downloadUrl, '');
    assert.equal(info.downloadSource, 'mirrorchyan');
    assert.equal(info.note, '已通过 MirrorChyan API 与用户提供的 CDK 检查更新');
    const calls = stub.calls();
    assert.equal(calls.length, 1);
    const url = new URL(calls[0]);
    assert.equal(url.pathname, '/api/resources/MaaEnd_exec/latest');
    assert.equal(url.searchParams.get('cdk'), 'ENV-SECRET');
  } finally {
    if (previousCdk === undefined) delete process.env.MIRRORCHYAN_CDK;
    else process.env.MIRRORCHYAN_CDK = previousCdk;
  }
});

test('CLI Mirror 方式对过期/错误/不匹配 CDK 给出明确中文提示并脱敏、不重试备用域名', (t) => {
  const cases = [
    [7001, /CDK 已过期/],
    [7002, /CDK 错误/],
    [7003, /今日下载次数已达上限|明日再试/],
    [7004, /类型与当前资源不匹配/],
    [7005, /已被封禁/],
  ];
  const secret = 'SECRET-FOR-ERROR-TEST';
  for (const [code, pattern] of cases) {
    const root = makeTempDir(t);
    writeInterface(root, { version: '1.0.0' });
    const stub = createFetchStub(t, {
      mirrorCom: {
        status: 403,
        body: { code, msg: `invalid ${secret}` },
      },
      mirrorNet: {
        status: 200,
        body: { code: 0, data: { version_name: 'v9.9.9', update_type: 'full', filesize: 1 } },
      },
    });
    const result = stub.runCli([root, '--source', 'mirror', '--cdk', secret]);
    assert.equal(result.status, 1, `code ${code}`);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, pattern, `code ${code}`);
    assert.match(result.stderr, new RegExp(`code=${code}`));
    assert.ok(!result.stderr.includes(secret), '错误信息必须脱敏 CDK');
    assert.ok(result.stderr.includes('***'), '被回显的 CDK 应替换为 ***');
    assert.equal(stub.calls().length, 1, '业务错误不应在备用域名重复请求');
  }
});

test('CLI 自动方式带 --cdk 时重试到 MirrorChyan 会传递 CDK；显式 github 模式不自动回退', (t) => {
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });
  const secret = 'AUTO-FALLBACK-CDK';
  const stub = createFetchStub(t, {
    github: { status: 500, body: 'github down', contentType: 'text/plain' },
    official: { status: 503, body: 'site down', contentType: 'text/plain' },
    mirrorCom: {
      status: 200,
      body: {
        code: 0,
        msg: '',
        data: {
          version_name: 'v2.5.0',
          release_note: '自动回退镜像',
          url: 'https://example.invalid/auto-mirror.zip',
          filesize: 888,
          update_type: 'full',
        },
      },
    },
  });
  const result = stub.runCli([root, '--cdk', secret]);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  assert.ok(!result.stdout.includes(secret));
  const info = JSON.parse(result.stdout);
  assert.equal(info.downloadSource, 'mirrorchyan');
  assert.equal(info.downloadUrl, 'https://example.invalid/auto-mirror.zip');
  assert.equal(info.note, 'GitHub 与官网均不可用，已回退到 MirrorChyan API（使用用户提供的 CDK）');
  const calls = stub.calls();
  assert.equal(calls.length, 3);
  const mirrorUrl = new URL(calls[2]);
  assert.equal(mirrorUrl.searchParams.get('cdk'), secret);

  const stub2 = createFetchStub(t, {
    github: { status: 500, body: 'github down', contentType: 'text/plain' },
    official: { status: 200, contentType: 'text/html', body: 'MaaEnd latest v9.9.9' },
    mirrorCom: { status: 200, body: { code: 0, data: { version_name: 'v9.9.9' } } },
  });
  const result2 = stub2.runCli([root, '--source', 'github']);
  assert.equal(result2.status, 1);
  assert.equal(result2.stdout, '');
  assert.match(result2.stderr, /GitHub/);
  assert.equal(stub2.calls().length, 1);
});

test('CDK 即使回显在成功响应字段、非 JSON 正文或 fetch 异常中也不会泄露', (t) => {
  const secret = 'SUPER-SECRET-CDK';
  const root = makeTempDir(t);
  writeInterface(root, { version: '1.0.0' });

  const echoStub = createFetchStub(t, {
    mirrorCom: {
      status: 200,
      body: {
        code: 0,
        msg: `echo ${secret}`,
        data: {
          version_name: 'v2.4.0',
          release_note: `更新说明回显 ${secret}`,
          url: `https://example.invalid/download?cdk=${encodeURIComponent(secret)}`,
          filesize: 10,
        },
      },
    },
  });
  const echoResult = echoStub.runCli([root, '--source', 'mirror', '--cdk', secret]);
  assert.equal(echoResult.status, 0, echoResult.stderr);
  assert.ok(!echoResult.stdout.includes(secret), '成功输出不得包含 CDK');
  assert.ok(!echoResult.stderr.includes(secret), 'stderr 不得包含 CDK');
  assert.ok(!echoResult.stdout.includes(encodeURIComponent(secret)), 'URL 编码后的 CDK 也不得输出');
  const echoInfo = JSON.parse(echoResult.stdout);
  assert.match(echoInfo.releaseNote, /\*\*\*/);
  assert.match(echoInfo.downloadUrl, /\*\*\*/);

  const badJsonStub = createFetchStub(t, {
    mirrorCom: { status: 200, body: `<html>not json ${secret}</html>`, contentType: 'text/html' },
    mirrorNet: { status: 200, body: `<html>not json ${secret}</html>`, contentType: 'text/html' },
  });
  const badJsonResult = badJsonStub.runCli([root, '--source', 'mirror', '--cdk', secret]);
  assert.equal(badJsonResult.status, 1);
  assert.equal(badJsonResult.stdout, '');
  assert.ok(!badJsonResult.stderr.includes(secret), 'JSON 解析失败信息不得回显 CDK');
  assert.match(badJsonResult.stderr, /JSON 无效/);

  const throwMessage = `request failed https://mirrorchyan.com/api/resources/MaaEnd/latest?cdk=${encodeURIComponent(secret)}`;
  const throwStub = createFetchStub(t, {
    mirrorCom: { throw: throwMessage },
    mirrorNet: { throw: throwMessage },
  });
  const throwResult = throwStub.runCli([root, '--source', 'mirror', '--cdk', secret]);
  assert.equal(throwResult.status, 1);
  assert.equal(throwResult.stdout, '');
  assert.ok(!throwResult.stderr.includes(secret), 'fetch 异常信息不得回显 CDK');
  assert.ok(!throwResult.stderr.includes(encodeURIComponent(secret)), 'URL 编码 CDK 也不得输出');
});

test('更新检查支持 JSONC interface 与自定义 mirrorchyan_rid', (t) => {
  const root = makeTempDir(t);
  writeJsonFile(
    path.join(root, 'assets', 'interface.json'),
    '{\n  // 源码布局允许 JSONC 注释\n  "version": "v1.0.0",\n  "mirrorchyan_rid": "MaaEnd_exec",\n}\n'
  );
  assert.equal(getOriginalVersion(root), 'v1.0.0');

  const stub = createFetchStub(t, {
    mirrorCom: {
      status: 200,
      body: { code: 0, data: { version_name: 'v1.0.0', update_type: 'full', filesize: 0 } },
    },
  });
  const result = stub.runCli([root, '--source', 'mirror', '--cdk', 'TEST-CDK']);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(JSON.parse(result.stdout).current, 'v1.0.0');
  const url = new URL(stub.calls()[0]);
  assert.equal(url.pathname, '/api/resources/MaaEnd_exec/latest');
});

test('当前版本为 DEBUG_VERSION 或非法版本时明确报错且不发起更新请求', (t) => {
  for (const version of ['DEBUG_VERSION', 'not-a-version']) {
    const root = makeTempDir(t);
    writeInterface(root, { version });
    const stub = createFetchStub(t, {
      github: { status: 200, body: githubReleases },
    });
    const result = stub.runCli([root, '--source', 'github']);
    assert.equal(result.status, 1, version);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, /无法比较|不是可比较|当前版本号/);
    assert.deepEqual(stub.calls(), [], `${version} 不应发起网络请求`);
  }
});
