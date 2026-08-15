#!/usr/bin/env node
/**
 * MaaEnd 外置补丁工具
 *
 * 功能（可独立开关）：
 *  1. --auto-update
 *     将 interface.json 的版本号改为 -custom 预发布版，让 MXU 跳过“启动时自动检查并下载更新”，
 *     从而把自动更新从强制改为非强制（设置中的手动检查更新仍可用）。
 *  2. --teleport
 *     恢复 ItemTransfer 的“自动传送至推荐地点 (AutoTeleport)”开关，默认关闭，
 *     关闭时跳过自动传送/进入会客室，由玩家手动定位并打开背包；
 *     同时修改 resource/pipeline/nodes.json，使流程支持直接进入背包分支。
 *
 * 用法：
 *    node maaend-patcher.js [MaaEnd安装目录] [--auto-update] [--teleport]
 * 不带功能参数时，默认同时应用以上两个功能。
 * 不传目录时，默认使用脚本所在目录。
 */
'use strict';

const fs = require('fs');
const path = require('path');

function parseArgs(argv) {
  let root = null;
  const flags = new Set();
  for (const arg of argv) {
    if (arg.startsWith('--')) {
      flags.add(arg.slice(2).toLowerCase());
    } else if (!root) {
      root = arg;
    }
  }
  return { root: root ? path.resolve(root) : __dirname, flags };
}

const { root: ROOT, flags: FLAGS } = parseArgs(process.argv.slice(2));
const BACKUP_DIR = path.join(ROOT, 'cache', 'maaend-patcher-backup');

const log = {
  info: (...args) => console.log('[maaend-patcher]', ...args),
  warn: (...args) => console.warn('[maaend-patcher]', ...args),
  error: (...args) => console.error('[maaend-patcher]', ...args),
};

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (err) {
    throw new Error(`无法读取或解析 ${file}: ${err.message}`);
  }
}

function writeJson(file, data) {
  // 写临时文件后重命名，避免进程中断导致目标文件损坏
  const tmp = file + '.tmp';
  const content = JSON.stringify(data, null, 4) + '\n';
  fs.writeFileSync(tmp, content, 'utf8');
  try {
    fs.renameSync(tmp, file);
  } catch (err) {
    // 跨文件系统或权限导致 rename 失败时，回退为直接写入
    fs.writeFileSync(file, content, 'utf8');
    try {
      fs.unlinkSync(tmp);
    } catch (_) {
      // 忽略清理失败
    }
  }
}

function backup(file) {
  if (!fs.existsSync(file)) return;
  try {
    fs.mkdirSync(BACKUP_DIR, { recursive: true });
    const base = path.basename(file);
    const dest = path.join(BACKUP_DIR, `${Date.now()}-${base}`);
    fs.copyFileSync(file, dest);
    log.info('已备份:', path.relative(ROOT, file), '->', path.relative(ROOT, dest));

    // 清理同名旧备份，最多保留 20 份，避免目录无限增长
    const same = fs
      .readdirSync(BACKUP_DIR)
      .filter((f) => f.endsWith(`-${base}`))
      .sort();
    while (same.length > 20) {
      const oldest = same.shift();
      try {
        fs.unlinkSync(path.join(BACKUP_DIR, oldest));
      } catch (_) {
        // 忽略清理失败
      }
    }
  } catch (err) {
    log.warn('备份失败（继续）:', err.message);
  }
}

/**
 * 判断当前 interface.json 是否已经处于“不自动更新”状态。
 * 逻辑与 MXU isDebugVersion 保持一致：
 * 版本带有预发布标签，且标签不是 beta/rc 时，MXU 会跳过自动更新。
 */
function isAutoUpdateDisabled(interfaceData) {
  const raw = String(interfaceData.version || '');
  if (raw === 'DEBUG_VERSION') return true;
  const m = raw.replace(/^v/i, '').match(/^(\d+\.\d+\.\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$/);
  if (!m) return false;
  const prerelease = m[2] || '';
  if (!prerelease) return false;
  const tags = prerelease.split('.');
  const updateable = tags.some((t) => t === 'beta' || t === 'rc');
  return !updateable;
}

/**
 * 从预发布版本号中提取数字序号，例如：
 *   v2.25.0-beta.1 -> 1
 *   v2.25.0-beta.6 -> 6
 *   v2.25.0-rc.2   -> 2
 *   v2.25.0        -> 1（默认）
 */
function getPreReleaseNumber(versionStr) {
  const m = String(versionStr || '')
    .replace(/^v/i, '')
    .match(/^(\d+\.\d+\.\d+)(?:-([0-9A-Za-z.-]+))?/);
  if (!m) return 1;
  const pre = m[2] || '';
  if (!pre) return 1;
  const parts = pre.split('.');
  for (let i = parts.length - 1; i >= 0; i--) {
    if (/^\d+$/.test(parts[i])) return Number(parts[i]);
  }
  return 1;
}

function patchInterface() {
  const file = path.join(ROOT, 'interface.json');
  if (!fs.existsSync(file)) {
    log.warn('未找到 interface.json，跳过自动更新补丁');
    return { name: 'interface', skipped: true, reason: 'missing' };
  }

  const data = readJson(file);
  if (isAutoUpdateDisabled(data)) {
    log.info('自动更新已是非强制（version=' + data.version + '），跳过');
    return { name: 'interface', skipped: true, reason: 'already-patched' };
  }

  const m = String(data.version || '').replace(/^v/i, '').match(/^(\d+\.\d+\.\d+)/);
  if (!m) {
    log.warn('无法识别版本号，跳过 interface 补丁:', data.version);
    return { name: 'interface', skipped: true, reason: 'bad-version' };
  }

  backup(file);
  const oldVersion = data.version;
  const preNum = getPreReleaseNumber(data.version);
  data.version = `v${m[1]}-custom.${preNum}`;
  writeJson(file, data);
  log.info(`自动更新已改为非强制: ${oldVersion} -> ${data.version}`);
  return { name: 'interface', patched: true, oldVersion, newVersion: data.version };
}

const AUTO_TELEPORT_OPTION = {
  type: 'switch',
  label: '自动传送至推荐地点',
  description:
    '<span style="color: #C62828">开启后</span>将自动传送至帝江号会客室并调整视角，<span style="color: #C62828">仅`电脑端-前台`可用</span>；\n<span style="color: #C62828">关闭后</span>跳过传送直接开始搬运，需<span style="color: #C62828">手动在会客室抬头并打开背包</span>。',
  controller: ['Win32-Front'],
  default_case: 'No',
  cases: [
    {
      name: 'No',
      pipeline_override: {
        // 关闭自动传送：禁用 ItemTransferStart，入口 next 会继续走到
        // ItemTransferInBackpack，同时保留 SkipSameRegion / SkipSameItem 等前置检查。
        ItemTransferStart: { enabled: false },
      },
    },
    {
      name: 'Yes',
      pipeline_override: {
        // 开启自动传送：恢复 ItemTransferStart，自动进入帝江号会客室并打开背包。
        ItemTransferStart: { enabled: true },
      },
    },
  ],
};

function patchItemTransfer() {
  const file = path.join(ROOT, 'tasks', 'ItemTransfer.json');
  if (!fs.existsSync(file)) {
    log.warn('未找到 tasks/ItemTransfer.json，跳过库存转移补丁');
    return { name: 'itemtransfer', skipped: true, reason: 'missing' };
  }

  const data = readJson(file);
  const task = Array.isArray(data.task) ? data.task[0] : null;
  if (!task || !Array.isArray(task.option) || !data.option) {
    log.warn('tasks/ItemTransfer.json 结构异常，跳过');
    return { name: 'itemtransfer', skipped: true, reason: 'bad-structure' };
  }

  if (task.option.includes('AutoTeleport')) {
    const existing = data.option.AutoTeleport;
    const needUpdate =
      existing &&
      ((typeof existing.label === 'string' && existing.label.startsWith('$option.')) ||
        (typeof existing.description === 'string' &&
          !existing.description.includes('#C62828')));
    if (needUpdate) {
      backup(file);
      data.option.AutoTeleport = AUTO_TELEPORT_OPTION;
      writeJson(file, data);
      log.info('已覆盖现有 AutoTeleport 配置并更新显示文案（修复 key 或颜色丢失）');
      return { name: 'itemtransfer', patched: true };
    }
    log.info('ItemTransfer 已包含 AutoTeleport 选项，跳过');
    return { name: 'itemtransfer', skipped: true, reason: 'already-patched' };
  }

  backup(file);
  task.option.unshift('AutoTeleport');
  data.option.AutoTeleport = AUTO_TELEPORT_OPTION;
  writeJson(file, data);
  log.info('已恢复 ItemTransfer 的 AutoTeleport 开关（默认关闭 = 移除强制传送）');
  return { name: 'itemtransfer', patched: true };
}

function patchNodes() {
  const candidates = [
    path.join(ROOT, 'resource', 'pipeline', 'nodes.json'),
    path.join(ROOT, 'assets', 'resource', 'pipeline', 'nodes.json'),
  ];
  const file = candidates.find((p) => fs.existsSync(p));
  if (!file) {
    log.warn('未找到 resource/pipeline/nodes.json，跳过 pipeline 补丁');
    return { name: 'nodes', skipped: true, reason: 'missing' };
  }

  const data = readJson(file);
  const itemTransfer = data.ItemTransfer;
  if (!itemTransfer || !Array.isArray(itemTransfer.next)) {
    log.warn('nodes.json 中未找到 ItemTransfer.next，跳过');
    return { name: 'nodes', skipped: true, reason: 'bad-structure' };
  }

  if (itemTransfer.next.includes('ItemTransferInBackpack')) {
    log.info('ItemTransfer.next 已包含 ItemTransferInBackpack，跳过');
    return { name: 'nodes', skipped: true, reason: 'already-patched' };
  }

  if (!data.ItemTransferInBackpack) {
    log.warn('nodes.json 中未定义 ItemTransferInBackpack 节点，跳过插入（可能版本不匹配）');
    return { name: 'nodes', skipped: true, reason: 'missing-node' };
  }

  backup(file);
  const idx = itemTransfer.next.indexOf('ItemTransferStart');
  if (idx >= 0) {
    itemTransfer.next.splice(idx + 1, 0, 'ItemTransferInBackpack');
  } else {
    log.warn('ItemTransfer.next 中未找到 ItemTransferStart，跳过插入（可能版本不匹配）');
    return { name: 'nodes', skipped: true, reason: 'missing-start' };
  }
  writeJson(file, data);
  log.info('已为 ItemTransfer 增加直接进入背包的分支（配合 AutoTeleport=No 使用）');
  return { name: 'nodes', patched: true };
}

function findBackup(originalName) {
  if (!fs.existsSync(BACKUP_DIR)) return null;
  const files = fs
    .readdirSync(BACKUP_DIR)
    .filter((f) => f.endsWith(`-${originalName}`))
    .sort();
  if (files.length === 0) return null;
  // 取最新的备份（时间戳最大）
  return path.join(BACKUP_DIR, files[files.length - 1]);
}

function revertInterface() {
  const file = path.join(ROOT, 'interface.json');
  const backupFile = findBackup('interface.json');
  if (!backupFile) {
    log.warn('没有找到 interface.json 的备份，无法撤销自动更新补丁');
    return { name: 'interface-revert', skipped: true, reason: 'no-backup' };
  }
  fs.copyFileSync(backupFile, file);
  log.info('已撤销自动更新补丁（还原 interface.json）');
  return { name: 'interface-revert', patched: true };
}

function revertTeleport() {
  const results = [];

  const itemFile = path.join(ROOT, 'tasks', 'ItemTransfer.json');
  const itemBackup = findBackup('ItemTransfer.json');
  if (itemBackup && fs.existsSync(itemFile)) {
    fs.copyFileSync(itemBackup, itemFile);
    log.info('已撤销库存转移 AutoTeleport 补丁（还原 tasks/ItemTransfer.json）');
    results.push({ name: 'itemtransfer-revert', patched: true });
  } else {
    results.push({ name: 'itemtransfer-revert', skipped: true, reason: 'no-backup-or-missing' });
  }

  const nodeCandidates = [
    path.join(ROOT, 'resource', 'pipeline', 'nodes.json'),
    path.join(ROOT, 'assets', 'resource', 'pipeline', 'nodes.json'),
  ];
  const nodeFile = nodeCandidates.find((p) => fs.existsSync(p));
  const nodeBackup = findBackup('nodes.json');
  if (nodeFile && nodeBackup) {
    fs.copyFileSync(nodeBackup, nodeFile);
    log.info('已撤销 Pipeline 补丁（还原 nodes.json）');
    results.push({ name: 'nodes-revert', patched: true });
  } else {
    results.push({ name: 'nodes-revert', skipped: true, reason: 'no-backup-or-missing' });
  }

  return results;
}

function getHotkeyConfigFile() {
  const candidates = [
    path.join(ROOT, 'config', 'mxu-MaaEnd.json'),
    path.join(ROOT, 'config', 'mxu.json'),
  ];
  return candidates.find((p) => fs.existsSync(p)) || null;
}

function patchLocalHotkey() {
  const file = getHotkeyConfigFile();
  if (!file) {
    log.warn('未找到 MaaEnd 配置文件（config/mxu-MaaEnd.json），跳过快捷键补丁');
    return { name: 'local-hotkey', skipped: true, reason: 'missing-config' };
  }
  const data = readJson(file);
  if (!data.settings) data.settings = {};
  if (!data.settings.hotkeys) {
    // 不硬编码默认快捷键，只创建空对象并关闭全局快捷键
    data.settings.hotkeys = {};
  }
  if (data.settings.hotkeys.globalEnabled === false) {
    log.info('快捷键已设为仅 MaaEnd 前台生效，跳过');
    return { name: 'local-hotkey', skipped: true, reason: 'already-patched' };
  }
  backup(file);
  data.settings.hotkeys.globalEnabled = false;
  writeJson(file, data);
  log.info('已将快捷键改为仅 MaaEnd 前台生效（关闭全局快捷键）');
  return { name: 'local-hotkey', patched: true };
}

function revertLocalHotkey() {
  const file = getHotkeyConfigFile();
  if (!file) {
    log.warn('未找到 MaaEnd 配置文件，无法撤销快捷键补丁');
    return { name: 'local-hotkey-revert', skipped: true, reason: 'missing-config' };
  }
  const data = readJson(file);
  if (!data.settings || !data.settings.hotkeys || data.settings.hotkeys.globalEnabled !== false) {
    log.info('快捷键当前不是仅 MaaEnd 前台模式，跳过');
    return { name: 'local-hotkey-revert', skipped: true, reason: 'not-patched' };
  }
  backup(file);

  // 优先从备份恢复原始快捷键设置，避免覆盖用户原本的配置
  const backupFile = findBackup('mxu-MaaEnd.json');
  if (backupFile) {
    try {
      const backupData = readJson(backupFile);
      if (backupData.settings && backupData.settings.hotkeys) {
        data.settings.hotkeys = backupData.settings.hotkeys;
        writeJson(file, data);
        log.info('已从备份恢复原始快捷键设置');
        return { name: 'local-hotkey-revert', patched: true };
      }
    } catch (err) {
      log.warn('读取备份失败，回退为启用全局快捷键:', err.message);
    }
  }

  data.settings.hotkeys.globalEnabled = true;
  writeJson(file, data);
  log.info('已恢复全局快捷键');
  return { name: 'local-hotkey-revert', patched: true };
}


function main() {
  log.info('MaaEnd 外置补丁工具');
  log.info('目标目录:', ROOT);
  if (!fs.existsSync(ROOT)) {
    log.error('目录不存在:', ROOT);
    process.exit(1);
  }

  const doRevertAutoUpdate = FLAGS.has('revert-auto-update');
  const doRevertTeleport = FLAGS.has('revert-teleport');
  const doRevertLocalHotkey = FLAGS.has('revert-local-hotkey');

  if (doRevertAutoUpdate || doRevertTeleport || doRevertLocalHotkey) {
    const results = [];
    if (doRevertAutoUpdate) results.push(revertInterface());
    if (doRevertTeleport) results.push(...revertTeleport());
    if (doRevertLocalHotkey) results.push(revertLocalHotkey());
    log.info('---- 撤销结果 ----');
    for (const r of results) {
      if (r.failed) {
        log.info(`[失败] ${r.name} (${r.reason || '未知错误'})`);
      } else if (r.patched || r.patched > 0) {
        log.info(`[已撤销] ${r.name}`);
      } else {
        log.info(`[跳过] ${r.name} (${r.reason || '无需修改'})`);
      }
    }
    if (results.some((r) => r.failed)) process.exit(1);
    return;
  }

  const hasFeatureFlags =
    FLAGS.has('auto-update') ||
    FLAGS.has('teleport') ||
    FLAGS.has('local-hotkey') ||
    FLAGS.has('all');
  const defaultApply = !hasFeatureFlags;
  const doAutoUpdate = FLAGS.has('all') || defaultApply || FLAGS.has('auto-update');
  const doTeleport = FLAGS.has('all') || defaultApply || FLAGS.has('teleport');
  // 以下功能默认不随“无参数”应用，只有显式指定或 --all 时才修改
  const doLocalHotkey = FLAGS.has('all') || FLAGS.has('local-hotkey');

  const results = [];
  if (doAutoUpdate) {
    results.push(patchInterface());
  }
  if (doTeleport) {
    results.push(patchItemTransfer());
    results.push(patchNodes());
  }
  if (doLocalHotkey) {
    results.push(patchLocalHotkey());
  }

  if (results.length === 0) {
    log.warn('未选择任何补丁功能。可用参数: --auto-update, --teleport, --local-hotkey, --all');
    return;
  }

  const patched = results.filter((r) => r.patched);
  const failed = results.filter((r) => r.failed);
  log.info('---- 补丁结果 ----');
  for (const r of results) {
    if (r.failed) {
      log.info(`[失败] ${r.name} (${r.reason || '未知错误'})`);
    } else if (r.patched || r.patched > 0) {
      log.info(`[已应用] ${r.name}`);
    } else {
      log.info(`[跳过] ${r.name} (${r.reason || '无需修改'})`);
    }
  }

  if (failed.length > 0) {
    log.info('存在失败的补丁，请根据上方提示处理。');
    process.exit(1);
  }

  if (patched.length > 0) {
    log.info('补丁应用完成。如果之后 MaaEnd 更新覆盖了这些文件，请重新运行本工具。');
  } else {
    log.info('所选补丁均已是最新状态，无需修改。');
  }
}

main();
