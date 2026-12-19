#!/usr/bin/env node
/**
 * MaaEnd 外置补丁工具
 *
 * 功能（可独立开关）：
 *  1. --auto-update / --version-status
 *     --auto-update 保留旧行为：改为 -custom.N，让 MXU 跳过自动更新；
 *     --version-status 在正式版（vX.Y.Z）、公测版（vX.Y.Z-beta.N）与
 *     调试版（vX.Y.Z-custom.N）之间切换，并记录来源版本号。
 *  2. --teleport
 *     恢复 ItemTransfer 的“自动传送至推荐地点 (AutoTeleport)”开关，默认关闭。
 *  3. --local-hotkey
 *     将快捷键改为仅在 MaaEnd 前台生效。
 *  4. --launch-order
 *     保留原有置顶预任务（用于首次连接控制器），额外加入可放在任务链任意位置的启动游戏任务，
 *     从而允许“关闭游戏（并写入设置）→ 启动游戏”等排序，不再只能使用列表顶部的前置任务启动。
 *  5. --legacy-crafting
 *     在新版 Crafting 之外，恢复旧版“直接制作游戏当前选中物品”的简易制作与批量简易制作。
 *
 * 用法：
 *   runtime\node.exe maaend-patcher.js [MaaEnd安装目录] [功能参数...]
 * 不带功能参数时，默认应用 auto-update、teleport、launch-order、legacy-crafting。
 * 不传目录时，默认使用脚本所在目录。
 */
'use strict';

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const DEFAULT_ROOT = __dirname;
const BACKUP_RELATIVE = path.join('cache', 'maaend-patcher-backup');
const VERSION_META_RELATIVE = path.join('cache', 'maaend-patcher-version.json');

const LEGACY_TASK_FILE = 'MaaEndPatcherLegacyCrafting.json';
const LEGACY_PIPELINE_FILE = 'MaaEndPatcherLegacyCrafting.json';
const LEGACY_ADB_PIPELINE_FILE = 'MaaEndPatcherLegacyBatchCrafting.adb.json';
const LEGACY_CRAFT_PREFIX = 'MaaEndPatcherLegacyCrafting_';
const LEGACY_BATCH_PREFIX = 'MaaEndPatcherLegacyBatch_';

const LAUNCH_TASK_FILE = 'MaaEndPatcherLaunchTasks.json';
const LAUNCH_PIPELINE_FILE = 'MaaEndPatcherLaunchTasks.json';
const LAUNCH_HELPER_FILE = 'MaaEndPatcherLaunchTask.ps1';
const LAUNCH_HELPER_VBS = 'MaaEndPatcherLaunchTask.vbs';
const LAUNCH_PC_PREFIX = 'MaaEndPatcherLaunchGamePC';
const LAUNCH_CLOUD_PREFIX = 'MaaEndPatcherLaunchCloudWeb';
const LAUNCH_REGION_OPTION = 'MaaEndPatcherLaunchGamePCRegion';

const LEGACY_CRAFT_TASK_NAME = 'LegacyCrafting';
const LEGACY_BATCH_TASK_NAME = 'SimpleProductionBatchStart';

const DEFAULT_PC_REGIONS = [
  { name: 'CN', label: '国服 (官方启动器)' },
  { name: 'Global', label: '国际服 (官方启动器)' },
  { name: 'Bilibili', label: 'B服' },
  { name: 'TapTap', label: 'TapTap' },
  { name: 'Steam', label: 'Steam' },
  { name: 'Epic', label: 'Epic' },
];

// 通过 interface.languages 指向的原生语言文件补充本工具任务文案。
// 只追加以 Patcher/本工具选项命名的键；撤销时只删除这些键，不覆盖 MaaEnd 自带翻译。
const PATCHER_LOCALE_KEYS = {
  launch: [
    'task.PatcherLaunchGamePC.label',
    'task.PatcherLaunchGamePC.description',
    'task.PatcherLaunchCloudWeb.label',
    'task.PatcherLaunchCloudWeb.description',
    'option.MaaEndPatcherLaunchGamePCRegion.label',
    'option.MaaEndPatcherLaunchGamePCRegion.description',
  ],
  legacy: [
    'task.LegacyCrafting.label',
    'task.LegacyCrafting.description',
    'task.SimpleProductionBatchStart.label',
    'task.SimpleProductionBatchStart.description',
  ],
};

const PATCHER_LOCALE_MESSAGES = {
  zh_cn: {
    'task.PatcherLaunchGamePC.label': '🚀启动游戏（PC·任务链）',
    'task.PatcherLaunchGamePC.description':
      '可放在任务链任意位置的 PC 启动游戏任务。保留顶部预任务用于首次连接控制器后，可把本任务放在“关闭游戏（PC）”之后实现“关游戏→写设置→再启动”；启动完成后会重新绑定游戏窗口。',
    'task.PatcherLaunchCloudWeb.label': '🚀启动游戏（网页·任务链）',
    'task.PatcherLaunchCloudWeb.description':
      '可放在任务链任意位置的云游戏启动任务。可与“关闭游戏（网页）”任意排序：先关闭外壳，再在任务链中重新打开并绑定云游戏窗口（默认隐藏悬浮球与延迟角标）。',
    'task.LegacyCrafting.label': '🧪简易制作（旧版·通用）',
    'task.LegacyCrafting.description':
      '旧版通用简易制作：进入简易制作界面后直接制作游戏当前选中的物品，不切换类别、不搜索物品，因此可制作随身装置、种植调配及游戏新增物品。请先在游戏内选好要制作的道具。',
    'task.SimpleProductionBatchStart.label': '🔨批量简易制作（旧版·通用）',
    'task.SimpleProductionBatchStart.description':
      '旧版通用批量简易制作：对游戏当前选中的物品循环点击最大数量并制作，直到材料不足或背包已满。不切换类别、不搜索物品；请在简易制作界面中先选好要制作的道具再启动。',
    'option.MaaEndPatcherLaunchGamePCRegion.label': '启动区服（任务链）',
    'option.MaaEndPatcherLaunchGamePCRegion.description':
      '仅用于可放在任务链任意位置的“启动游戏（PC·任务链）”。自动检测启动器路径并跳过启动前设置；需要修改显示设置时请先放置“关闭游戏（PC）”并启用其“关闭后设置游戏”。',
  },
  zh_tw: {
    'task.PatcherLaunchGamePC.label': '🚀啟動遊戲（PC·任務鏈）',
    'task.PatcherLaunchGamePC.description':
      '可放在任務鏈任意位置的 PC 啟動遊戲任務。保留頂部預任務用於首次連接控制器後，可把本任務放在「關閉遊戲（PC）」之後實現「關遊戲→寫設定→再啟動」；啟動完成後會重新綁定遊戲視窗。',
    'task.PatcherLaunchCloudWeb.label': '🚀啟動遊戲（網頁·任務鏈）',
    'task.PatcherLaunchCloudWeb.description':
      '可放在任務鏈任意位置的雲遊戲啟動任務。可與「關閉遊戲（網頁）」任意排序：先關閉外殼，再在任務鏈中重新開啟並綁定雲遊戲視窗（預設隱藏懸浮球與延遲角標）。',
    'task.LegacyCrafting.label': '🧪簡易製作（舊版·通用）',
    'task.LegacyCrafting.description':
      '舊版通用簡易製作：進入簡易製作介面後直接製作遊戲目前選取的物品，不切換類別、不搜尋物品，因此可製作隨身裝置、種植調配及遊戲新增物品。請先在遊戲內選好要製作的道具。',
    'task.SimpleProductionBatchStart.label': '🔨批量簡易製作（舊版·通用）',
    'task.SimpleProductionBatchStart.description':
      '舊版通用批量簡易製作：對遊戲目前選取的物品循環點擊最大數量並製作，直到材料不足或背包已滿。不切換類別、不搜尋物品；請在簡易製作介面中先選好要製作的道具再啟動。',
    'option.MaaEndPatcherLaunchGamePCRegion.label': '啟動區服（任務鏈）',
    'option.MaaEndPatcherLaunchGamePCRegion.description':
      '僅用於可放在任務鏈任意位置的「啟動遊戲（PC·任務鏈）」。自動偵測啟動器路徑並跳過啟動前設定；需要修改顯示設定時請先放置「關閉遊戲（PC）」並啟用其「關閉後設定遊戲」。',
  },
  en_us: {
    'task.PatcherLaunchGamePC.label': '🚀 Launch Game (PC · Task List)',
    'task.PatcherLaunchGamePC.description':
      'A task that launches the PC game and can be placed anywhere in the task list. Keep the top pretask for the first controller connection, then place this task after "Close Game (PC)" to close the game, apply game settings, and relaunch. The controller reconnects to the game window after launch.',
    'task.PatcherLaunchCloudWeb.label': '🚀 Launch Game (Web · Task List)',
    'task.PatcherLaunchCloudWeb.description':
      'A task that launches the cloud game and can be placed anywhere in the task list. It can be placed before or after "Close Game (Web)" as needed; to restart, close the shell, then reopen it from the task list and reconnect the controller to the cloud game window (the floating ball and latency badge are hidden by default).',
    'task.LegacyCrafting.label': '🧪Simple Crafting (Legacy · Universal)',
    'task.LegacyCrafting.description':
      'Legacy universal simple crafting: enters the simple crafting screen and directly crafts the item currently selected in the game, without switching categories or searching for items. It can therefore craft Personal Devices, Planting items, and items newly added to the game. Select the target item in-game first.',
    'task.SimpleProductionBatchStart.label': '🔨Batch Simple Crafting (Legacy · Universal)',
    'task.SimpleProductionBatchStart.description':
      'Legacy universal batch simple crafting: repeatedly crafts the currently selected item at maximum quantity until materials run out or the backpack is full. It does not switch categories or search for items; select the target item in the simple crafting screen before starting.',
    'option.MaaEndPatcherLaunchGamePCRegion.label': 'Launch Region (Task List)',
    'option.MaaEndPatcherLaunchGamePCRegion.description':
      'Used only by "Launch Game (PC · Task List)", which can be placed anywhere in the task list. The launcher path is auto-detected and pre-launch game settings are skipped; to change display settings, place "Close Game (PC)" first and enable its "Apply game settings after close" option.',
  },
  ja_jp: {
    'task.PatcherLaunchGamePC.label': '🚀 ゲーム起動（PC・タスク一覧）',
    'task.PatcherLaunchGamePC.description':
      'タスク一覧の任意の位置に置ける PC ゲームの起動タスクです。初回のコントローラー接続用に最上部のプリタスクを残したうえで、本タスクを「ゲーム終了（PC）」の後に置くと「終了→設定の適用→再起動」ができます。起動後はコントローラーをゲームウィンドウに再接続します。',
    'task.PatcherLaunchCloudWeb.label': '🚀 ゲーム起動（Web・タスク一覧）',
    'task.PatcherLaunchCloudWeb.description':
      'タスク一覧の任意の位置に置ける、クラウド終末地のWeb版を起動するタスクです。「ゲーム終了（Web）」と自由に順序を入れ替えられます：シェルを閉じてから、本タスクで再度開き、コントローラーをクラウドゲームのウィンドウに再接続します（フローティングボタンと遅延表示は既定で非表示です）。',
    'task.LegacyCrafting.label': '🧪簡易製作（旧版・汎用）',
    'task.LegacyCrafting.description':
      '旧版の汎用簡易製作：簡易製作画面に入り、ゲーム内で現在選択中のアイテムを直接製作します。カテゴリの切り替えやアイテム検索を行わないため、携帯アイテムや栽培用のアイテム、ゲームに新たに追加されたアイテムも製作できます。先にゲーム内で製作したいアイテムを選択してください。',
    'task.SimpleProductionBatchStart.label': '🔨一括簡易製作（旧版・汎用）',
    'task.SimpleProductionBatchStart.description':
      '旧版の汎用一括簡易製作：ゲーム内で現在選択中のアイテムを、素材不足またはバックパックがいっぱいになるまで最大数で繰り返し製作します。カテゴリの切り替えやアイテム検索は行いません。開始前に簡易製作画面で製作したいアイテムを選択してください。',
    'option.MaaEndPatcherLaunchGamePCRegion.label': '起動先サーバー（タスク一覧）',
    'option.MaaEndPatcherLaunchGamePCRegion.description':
      'タスク一覧の任意の位置に置ける「ゲーム起動（PC・タスク一覧）」専用のサーバー選択です。ランチャーのパスを自動検出し、起動前のゲーム設定はスキップします。表示設定を変更する場合は「ゲーム終了（PC）」を先に置き、その「終了後にゲーム設定を適用」を有効にしてください。',
  },
  ko_kr: {
    'task.PatcherLaunchGamePC.label': '🚀 게임 실행 (PC · 작업 목록)',
    'task.PatcherLaunchGamePC.description':
      '작업 목록의 어느 위치에나 배치할 수 있는 PC 게임 실행 작업입니다. 첫 컨트롤러 연결을 위해 상단 사전 작업은 유지하고, 이 작업을 "게임 종료 (PC)" 뒤에 배치하면 게임 종료 → 설정 적용 → 재실행을 수행합니다. 실행 후 컨트롤러를 게임 창에 다시 연결합니다.',
    'task.PatcherLaunchCloudWeb.label': '🚀 게임 실행 (웹 · 작업 목록)',
    'task.PatcherLaunchCloudWeb.description':
      '작업 목록의 어느 위치에나 배치할 수 있는 클라우드 게임 실행 작업입니다. "게임 종료 (웹)"와 자유롭게 순서를 바꿀 수 있습니다: 셸을 닫은 뒤 이 작업으로 다시 열고 컨트롤러를 클라우드 게임 창에 다시 연결합니다 (플로팅 버튼과 지연 배지는 기본적으로 숨겨집니다).',
    'task.LegacyCrafting.label': '🧪간편 제작 (구버전 · 범용)',
    'task.LegacyCrafting.description':
      '구버전 범용 간편 제작: 간편 제작 화면에 들어가 게임에서 현재 선택한 아이템을 바로 제작합니다. 카테고리 전환이나 아이템 검색을 하지 않으므로 휴대 장치, 논배미 제작, 게임에 새로 추가된 아이템도 제작할 수 있습니다. 먼저 게임에서 제작할 아이템을 선택하세요.',
    'task.SimpleProductionBatchStart.label': '🔨일괄 간편 제작 (구버전 · 범용)',
    'task.SimpleProductionBatchStart.description':
      '구버전 범용 일괄 간편 제작: 게임에서 현재 선택한 아이템을 재료가 부족하거나 배낭이 가득 찰 때까지 최대 수량으로 반복 제작합니다. 카테고리 전환이나 아이템 검색을 하지 않습니다. 시작 전에 간편 제작 화면에서 제작할 아이템을 선택하세요.',
    'option.MaaEndPatcherLaunchGamePCRegion.label': '실행할 서버 (작업 목록)',
    'option.MaaEndPatcherLaunchGamePCRegion.description':
      '작업 목록의 어느 위치에나 배치할 수 있는 "게임 실행 (PC · 작업 목록)" 전용 서버 선택입니다. 런처 경로를 자동 감지하고 실행 전 게임 설정은 건너뜁니다. 표시 설정을 변경하려면 "게임 종료 (PC)"를 먼저 배치하고 "종료 후 게임 설정 적용"을 활성화하세요.',
  },
};

const APPLY_FEATURE_FLAGS = [
  'auto-update',
  'teleport',
  'local-hotkey',
  'launch-order',
  'legacy-crafting',
  'zipline-always',
  'restore-all',
  'unblock-files',
  'all',
];
const REVERT_FEATURE_FLAGS = [
  'revert-auto-update',
  'revert-teleport',
  'revert-local-hotkey',
  'revert-launch-order',
  'revert-legacy-crafting',
  'revert-zipline-always',
  'revert-connect-delay',
];
const KNOWN_FLAGS = new Set([...APPLY_FEATURE_FLAGS, ...REVERT_FEATURE_FLAGS, 'help']);

const log = {
  info: (...args) => console.log('[maaend-patcher]', ...args),
  warn: (...args) => console.warn('[maaend-patcher]', ...args),
  error: (...args) => console.error('[maaend-patcher]', ...args),
};

function createLogger(sink = console) {
  return {
    info: (...args) => sink.log('[maaend-patcher]', ...args),
    warn: (...args) => sink.warn('[maaend-patcher]', ...args),
    error: (...args) => sink.error('[maaend-patcher]', ...args),
  };
}

function escapeRegExp(text) {
  return String(text).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function normalizeImportPath(value) {
  return String(value || '')
    .replace(/\\/g, '/')
    .replace(/^\.\//, '');
}

/**
 * 解析 JSON / JSONC（允许 //、/* *\/ 注释和尾随逗号，以及 UTF-8 BOM）。
 * MaaEnd 开发/源码目录中的任务文件使用了 JSON5 风格注释，发布目录通常是严格 JSON；
 * 两种格式都兼容可以避免读取任务配置时因注释直接失败。
 */
function parseJsonc(text) {
  const source = String(text).replace(/^\uFEFF/, '');
  let withoutComments = '';
  let inString = false;
  for (let i = 0; i < source.length; i++) {
    const ch = source[i];
    const next = source[i + 1];
    if (inString) {
      withoutComments += ch;
      if (ch === '\\') {
        if (i + 1 < source.length) {
          withoutComments += source[i + 1];
          i++;
        }
      } else if (ch === '"') {
        inString = false;
      }
      continue;
    }
    if (ch === '"') {
      inString = true;
      withoutComments += ch;
      continue;
    }
    if (ch === '/' && next === '/') {
      i += 2;
      while (i < source.length && source[i] !== '\n' && source[i] !== '\r') i++;
      if (i < source.length) withoutComments += source[i];
      continue;
    }
    if (ch === '/' && next === '*') {
      i += 2;
      while (i < source.length && !(source[i] === '*' && source[i + 1] === '/')) {
        if (source[i] === '\n' || source[i] === '\r') withoutComments += source[i];
        i++;
      }
      i++; // 跳过结束的 '/'
      continue;
    }
    withoutComments += ch;
  }

  let cleaned = '';
  inString = false;
  for (let i = 0; i < withoutComments.length; i++) {
    const ch = withoutComments[i];
    if (inString) {
      cleaned += ch;
      if (ch === '\\') {
        if (i + 1 < withoutComments.length) {
          cleaned += withoutComments[i + 1];
          i++;
        }
      } else if (ch === '"') {
        inString = false;
      }
      continue;
    }
    if (ch === '"') {
      inString = true;
      cleaned += ch;
      continue;
    }
    if (ch === ',') {
      let j = i + 1;
      while (j < withoutComments.length && /\s/.test(withoutComments[j])) j++;
      if (withoutComments[j] === '}' || withoutComments[j] === ']') continue;
    }
    cleaned += ch;
  }
  return JSON.parse(cleaned);
}

function readJsonText(file) {
  try {
    return parseJsonc(fs.readFileSync(file, 'utf8'));
  } catch (err) {
    throw new Error(`无法读取或解析 ${file}: ${err.message}`);
  }
}

function writeJsonText(file, data) {
  return JSON.stringify(data, null, 4) + '\n';
}

function canonicalJson(value) {
  if (Array.isArray(value)) return '[' + value.map(canonicalJson).join(',') + ']';
  if (value && typeof value === 'object') {
    return (
      '{' +
      Object.keys(value)
        .sort()
        .map((key) => JSON.stringify(key) + ':' + canonicalJson(value[key]))
        .join(',') +
      '}'
    );
  }
  return JSON.stringify(value);
}

// interface.json 的“官方内容指纹”：忽略版本号与本工具会增删的任务导入。
// 若官方发布了同号版本并改写了 interface.json 的其它内容，指纹会变化，restore 就不会回退版本号。
function getInterfaceOfficialFingerprint(data) {
  if (!data || typeof data !== 'object' || Array.isArray(data)) return '';
  let copy;
  try {
    copy = JSON.parse(JSON.stringify(data));
  } catch (_) {
    return '';
  }
  delete copy.version;
  if (Array.isArray(copy.import)) {
    const patcherImports = new Set([
      'tasks/maaendpatcherlaunchtasks.json',
      'tasks/maaendpatcherlegacycrafting.json',
    ]);
    copy.import = copy.import.filter((entry) => {
      if (typeof entry !== 'string') return true;
      return !patcherImports.has(normalizeImportPath(entry).toLowerCase());
    });
  }
  return crypto.createHash('sha256').update(canonicalJson(copy)).digest('hex');
}

function writeFileAtomic(file, content) {
  // 同目录唯一临时文件 + rename，避免固定 .tmp 文件被并发运行互相覆盖或写到一半损坏。
  const dir = path.dirname(file);
  fs.mkdirSync(dir, { recursive: true });
  const tmp = path.join(
    dir,
    `.${path.basename(file)}.${process.pid}.${Date.now()}.${Math.random().toString(16).slice(2)}.tmp`
  );
  try {
    fs.writeFileSync(tmp, content, 'utf8');
    fs.renameSync(tmp, file);
  } catch (err) {
    try {
      if (fs.existsSync(tmp)) fs.unlinkSync(tmp);
    } catch (_) {
      // 忽略临时文件清理失败，保留原始错误
    }
    throw err;
  }
}

/**
 * 清除 Windows 下载来源阻止标记（Mark of the Web / Zone.Identifier）。
 * 从浏览器或聊天软件下载的压缩包被解压后，NTFS 会在大量文件上保留
 * “来自其他计算机”的 Zone.Identifier；Windows/PowerShell/Explorer 可能因此
 * 将文件视为不受信任。此函数只删除附加数据流，不修改文件内容。
 */
function unblockZoneIdentifiers(root, options = {}) {
  const logger = options.logger || log;
  let checked = 0;
  let removed = 0;
  let failed = 0;
  const failures = [];

  if (process.platform !== 'win32') {
    return { checked, removed, failed, failures };
  }

  const walk = (dir) => {
    let names;
    try {
      names = fs.readdirSync(dir);
    } catch (err) {
      failed++;
      failures.push({ path: dir, error: err.message });
      return;
    }
    for (const name of names) {
      const full = path.join(dir, name);
      let stat;
      try {
        stat = fs.lstatSync(full);
      } catch (err) {
        failed++;
        failures.push({ path: full, error: err.message });
        continue;
      }
      // 不跟随符号链接/junction，避免进入缓存重定向目录或未知位置。
      if (stat.isSymbolicLink()) continue;
      if (stat.isDirectory()) {
        walk(full);
        continue;
      }
      if (!stat.isFile()) continue;
      checked++;
      try {
        fs.unlinkSync(`${full}:Zone.Identifier`);
        removed++;
      } catch (err) {
        // 大多数文件本来就没有附加数据流，ENOENT 属于正常情况。
        if (err && (err.code === 'ENOENT' || err.code === 'ENOTSUP' || err.code === 'EINVAL')) continue;
        failed++;
        failures.push({ path: full, error: err.message });
      }
    }
  };

  walk(path.resolve(root));
  if (removed > 0 || failed > 0) {
    logger.info(`Windows 下载来源阻止标记：扫描 ${checked} 个文件，解除 ${removed} 个${failed ? `，失败 ${failed} 个` : ''}`);
  }
  return { checked, removed, failed, failures };
}

/**
 * 判断当前 interface.json 是否已经处于“不自动更新”状态。
 * 逻辑与 MXU isDebugVersion 保持一致：
 * 版本带有预发布标签，且标签不是 beta/rc 时，MXU 会跳过自动更新。
 */
function isAutoUpdateDisabled(interfaceData) {
  const raw = String((interfaceData && interfaceData.version) || '');
  if (raw === 'DEBUG_VERSION') return true;
  const m = raw.replace(/^v/i, '').match(/^(\d+\.\d+\.\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$/);
  if (!m) return false;
  const prerelease = m[2] || '';
  if (!prerelease) return false;
  const tags = prerelease.split('.');
  const updateable = tags.some((t) => {
    const lower = t.toLowerCase();
    return lower === 'beta' || lower === 'rc';
  });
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

function parseVersionForStatus(value) {
  const raw = String(value || '').trim();
  if (raw === 'DEBUG_VERSION') return { base: '', prerelease: null, debug: true };
  const m = raw
    .replace(/^v/i, '')
    .match(/^(\d+\.\d+\.\d+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z.-]+)?$/);
  if (!m) return null;
  return { base: m[1], prerelease: m[2] || null, debug: false };
}

function getVersionStatus(value) {
  const parsed = parseVersionForStatus(value);
  if (!parsed) return null;
  if (parsed.debug) return 'debug';
  if (!parsed.prerelease) return 'stable';
  const tags = parsed.prerelease.split('.');
  if (tags.some((tag) => tag.toLowerCase() === 'beta' || tag.toLowerCase() === 'rc')) return 'beta';
  return 'debug';
}

function normalizeVersionStatus(value) {
  const raw = String(value === undefined || value === null ? '' : value).trim().toLowerCase();
  if (raw === 'stable' || raw === '正式版') return 'stable';
  if (raw === 'beta' || raw === '公测版') return 'beta';
  if (raw === 'debug' || raw === 'prerelease' || raw === 'pre-release' || raw === 'custom') {
    return 'debug';
  }
  throw new Error(
    `无效的版本状态 "${value}"：仅支持 stable（正式版）、beta（公测版）、debug（调试版）`
  );
}

function versionStatusLabel(status) {
  if (status === 'stable') return '正式版';
  if (status === 'beta') return '公测版';
  if (status === 'debug') return '调试版';
  return status;
}

function normalizeConnectDelay(value) {
  const raw = String(value === undefined || value === null ? '' : value).trim();
  if (!/^\d+$/.test(raw)) {
    throw new Error(`无效的连接前等待秒数 "${value}"：请填写 0–60 的整数`);
  }
  const seconds = Number(raw);
  if (!Number.isInteger(seconds) || seconds < 0 || seconds > 60) {
    throw new Error(`无效的连接前等待秒数 "${value}"：请填写 0–60 的整数`);
  }
  return seconds;
}

function deepEqualJson(a, b) {
  if (a === b) return true;
  if (a === null || b === null || typeof a !== 'object' || typeof b !== 'object') return false;
  if (Array.isArray(a) !== Array.isArray(b)) return false;
  if (Array.isArray(a)) {
    if (a.length !== b.length) return false;
    return a.every((item, index) => deepEqualJson(item, b[index]));
  }
  const keysA = Object.keys(a);
  const keysB = Object.keys(b);
  if (keysA.length !== keysB.length) return false;
  return keysA.every(
    (key) => Object.prototype.hasOwnProperty.call(b, key) && deepEqualJson(a[key], b[key])
  );
}

function cloneJson(value) {
  return JSON.parse(JSON.stringify(value));
}

// 用备份内容推断“若当初应用传送补丁，文件应是什么样”，用于撤销前确认当前文件仍处于补丁状态。
function simulateTeleportItemPatch(source) {
  try {
    const data = cloneJson(source);
    const task = Array.isArray(data.task) ? data.task[0] : null;
    if (!task || !Array.isArray(task.option) || !data.option) return null;
    if (task.option.includes('AutoTeleport')) {
      const existing = data.option.AutoTeleport;
      const needUpdate =
        existing &&
        ((typeof existing.label === 'string' && existing.label.startsWith('$option.')) ||
          (typeof existing.description === 'string' && !existing.description.includes('#C62828')));
      if (needUpdate) data.option.AutoTeleport = cloneJson(AUTO_TELEPORT_OPTION);
      return data;
    }
    task.option.unshift('AutoTeleport');
    data.option.AutoTeleport = cloneJson(AUTO_TELEPORT_OPTION);
    return data;
  } catch (_) {
    return null;
  }
}

function simulateTeleportNodesPatch(source) {
  try {
    const data = cloneJson(source);
    const itemTransfer = data.ItemTransfer;
    if (!itemTransfer || !itemTransfer.next || !data.ItemTransferInBackpack) return null;
    const next = itemTransfer.next;
    const alreadyPatched = Array.isArray(next)
      ? next.includes('ItemTransferInBackpack')
      : typeof next === 'string' && next.includes('ItemTransferInBackpack');
    if (alreadyPatched) return data;
    if (Array.isArray(next)) {
      const idx = next.indexOf('ItemTransferStart');
      if (idx < 0) return null;
      next.splice(idx + 1, 0, 'ItemTransferInBackpack');
      return data;
    }
    if (next !== 'ItemTransferStart') return null;
    itemTransfer.next = ['ItemTransferStart', 'ItemTransferInBackpack'];
    return data;
  } catch (_) {
    return null;
  }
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

// ---------------------------------------------------------------------------
// 旧版制作（issue #7796）与任务链启动（issue #7944）的 Pipeline / 任务生成器
// ---------------------------------------------------------------------------

const MATERIAL_INSUFFICIENT_EXPECTED = [
  '当前材料不足',
  '目前材料不足',
  '(?i)Insufficient',
  '素材が不足しています',
  '肥料数量不足',
  '肥料數量不足',
  '肥料が足りません',
  'Not enough',
  '재료\\s*부족',
];

function buildLegacyCraftingNodes(options = {}) {
  const modernRewardFlow = options.modernRewardFlow !== false;
  const S = LEGACY_CRAFT_PREFIX;
  const nodes = {
    [`${S}Start`]: {
      desc: '旧版通用简易制作入口（制作游戏当前选中的物品）',
      pre_delay: 0,
      post_delay: 0,
      next: [`${S}EnterMenu`, '[JumpBack]SceneEnterMenuBackpackWithDepot'],
    },
    [`${S}EnterMenu`]: {
      desc: '进入简易制作界面',
      recognition: {
        type: 'OCR',
        param: {
          roi: [900, 100, 349, 160],
          expected: ['简易制作', '簡易製作', '(?i)Crafting', '道具製作', '간편 제작'],
        },
      },
      action: { type: 'Click' },
      post_wait_freezes: { time: 400, target: [0, 0, 200, 100] },
      next: [`${S}EnterInMenu`],
    },
    [`${S}EnterInMenu`]: {
      desc: '确认处于简易制作界面',
      recognition: 'And',
      all_of: ['InCrafting'],
      next: [`${S}MaterialInsufficient`, `${S}ClickProduceBtn`],
    },
    [`${S}MaterialInsufficient`]: {
      desc: '材料不足，直接结束旧版单次制作',
      recognition: 'OCR',
      roi: [986, 616, 294, 104],
      expected: MATERIAL_INSUFFICIENT_EXPECTED.slice(),
    },
    [`${S}ClickProduceBtn`]: {
      desc: '直接点击制作（不切换类别、不搜索物品）',
      recognition: 'OCR',
      roi: [1134, 614, 139, 95],
      expected: ['制作', '製作', '(?i)Craft', '確定'],
      action: 'Click',
      next: [`${S}MaterialInsufficient`, `${S}CheckMaterialEnough`, `${S}CloseProductPopup`],
    },
    [`${S}CheckMaterialEnough`]: {
      desc: '检测背包是否已满，背包已满则结束',
      recognition: 'OCR',
      roi: [409, 81, 439, 82],
      expected: ['空间已满', '空間已滿', '可销毁或丢弃部分', '可銷毀或丟棄部分'],
      next: [`${S}CreationFinish`, '[JumpBack]SceneAnyEnterWorld'],
    },
    [`${S}CloseProductPopup`]: {
      desc: '制作成功确认，奖励界面交给 SceneAnyEnterWorld 记录后关闭',
      recognition: {
        type: 'TemplateMatch',
        param: {
          roi: [590, 573, 100, 117],
          template: 'Common/Button/CloseRewardButton.png',
          threshold: 0.9,
        },
      },
      next: [`${S}CreationFinish`, '[JumpBack]SceneAnyEnterWorld'],
    },
    [`${S}CreationFinish`]: {
      recognition: {
        type: 'TemplateMatch',
        param: {
          roi: [-200, 0, 200, 200],
          template: ['SceneManager/WorldMenu.png'],
          green_mask: true,
        },
      },
      pre_delay: 0,
      post_delay: 0,
    },
  };
  if (modernRewardFlow) {
    nodes[`${S}Done`] = {
      desc: '新版奖励确认已关闭，旧版单次简易制作完成',
      pre_delay: 0,
      post_delay: 0,
    };
    nodes[`${S}ClickProduceBtn`].anchor = {
      SceneNoticeRewardsConfirmNextAnchor: `${S}Done`,
    };
    nodes[`${S}ClickProduceBtn`].next = [
      'SceneNoticeRewardsConfirmWithAnchor',
      `${S}MaterialInsufficient`,
      `${S}CheckMaterialEnough`,
      `${S}CloseProductPopup`,
    ];
  }
  return nodes;
}

function buildLegacyBatchNodes(options = {}) {
  const hasInCrafting = options.hasInCrafting !== false;
  const modernRewardFlow = options.modernRewardFlow !== false;
  const B = LEGACY_BATCH_PREFIX;

  const pageRecognition = hasInCrafting
    ? { desc: '确认处于简易制作页面（跟随游戏当前选中物品）', recognition: 'And', all_of: ['InCrafting'] }
    : {
        desc: '检测是否处于简易制作页面（兼容旧版标题识别）',
        recognition: 'OCR',
        roi: [0, 0, 263, 117],
        expected: ['应急食药', '緊急食藥', 'Emergency', 'Ration'],
      };

  const nodes = {
    [`${B}Start`]: {
      desc: '旧版通用批量简易制作入口（假设已在简易制作界面选好要制作的道具）',
      next: [`${B}CheckInPage`, `${B}End`],
    },
    [`${B}End`]: {
      desc: '不是简易制作页面，结束并提示',
      focus: {
        'Node.Action.Succeeded': '请在简易制作界面中先选好要制作的道具，再启动此任务。',
      },
    },
    [`${B}Loop`]: {
      desc: '旧版批量制作循环：回到制作页则继续，直到材料不足或背包已满',
      next: [`${B}CheckInPage`, `${B}Success1`, `${B}Success2`],
    },
    [`${B}MaterialInsufficient`]: {
      desc: '材料不足，结束批量制作',
      recognition: 'OCR',
      roi: [986, 616, 294, 104],
      expected: MATERIAL_INSUFFICIENT_EXPECTED.slice(),
    },
    [`${B}CheckMaterialEnough`]: {
      desc: '检测背包是否已满，背包已满则结束',
      recognition: 'OCR',
      roi: [409, 81, 439, 82],
      expected: [
        '已充满',
        '已充滿',
        '(?i)Full',
        '空间已满',
        '空間已滿',
        '可销毁或丢弃部分',
        '可銷毀或丟棄部分',
        'Discard',
      ],
    },
    [`${B}CheckInPage`]: {
      ...pageRecognition,
      next: [`${B}MaterialInsufficient`, `${B}ClickMax`, `${B}ClickProduce`],
    },
    [`${B}ClickMax`]: {
      desc: '点击最大份数按钮',
      recognition: 'TemplateMatch',
      roi: [1192, 562, 81, 80],
      template: 'Crafting/MaxProductionBtn.png',
      threshold: 0.95,
      pre_delay: 0,
      action: 'Click',
      post_delay: 100,
      next: [`${B}ClickProduce`],
    },
    [`${B}ClickProduce`]: {
      desc: '点击制作按钮',
      recognition: 'OCR',
      roi: [1134, 614, 139, 95],
      expected: ['制作', '製作', '(?i)Craft', '確定'],
      pre_delay: 0,
      action: 'Click',
      post_delay: 0,
      next: [`${B}CheckMaterialEnough`, `${B}Success1`, `${B}Success2`],
    },
    [`${B}Success1`]: {
      desc: '识别制作成功提示（上方位置）',
      recognition: 'OCR',
      roi: [570, 55, 142, 84],
      expected: ['制作成功', '製作成功', '(?i)Crafting\\s*Successful', 'Success', 'Crafted'],
      next: [`${B}ClickRightDown`],
    },
    [`${B}Success2`]: {
      desc: '识别制作成功提示（中部位置）',
      recognition: 'OCR',
      roi: [559, 335, 161, 102],
      expected: ['制作成功', '製作成功', '(?i)Crafting\\s*Successful', 'Success', 'Crafted'],
      next: [`${B}ClickRightDown`],
    },
    [`${B}ClickRightDown`]: {
      desc: '点击右下角空白区域关闭旧版制作成功提示并继续循环',
      pre_delay: 0,
      action: 'Click',
      target: [937, 556, 203, 117],
      post_delay: 0,
      next: [`${B}Loop`],
    },
  };

  if (modernRewardFlow) {
    nodes[`${B}ClickProduce`].anchor = {
      SceneNoticeRewardsConfirmNextAnchor: `${B}Loop`,
    };
    nodes[`${B}ClickProduce`].next = [
      'SceneNoticeRewardsConfirmWithAnchor',
      `${B}MaterialInsufficient`,
      `${B}CheckMaterialEnough`,
      `${B}Success1`,
      `${B}Success2`,
    ];
  }
  return nodes;
}

function buildLegacyBatchAdbOverrides() {
  return {
    [`${LEGACY_BATCH_PREFIX}ClickMax`]: {
      roi: [1190, 545, 80, 60],
    },
  };
}

function buildLegacyTasks(controllers, group, useLocaleKeys = false) {
  const validControllers =
    Array.isArray(controllers) && controllers.length > 0
      ? controllers
      : [
          'ADB',
          'CloudADB',
          'Linux-Gamescope',
          'Linux-ScreenCast',
          'Linux-Wlroots',
          'MacOS-Background',
          'MacOS-Front',
          'PlayCover',
          'Win32-Front',
        ];
  const validGroup = Array.isArray(group) && group.length > 0 ? group : ['backpack'];
  return {
    task: [
      {
        name: LEGACY_CRAFT_TASK_NAME,
        label: useLocaleKeys ? '$task.LegacyCrafting.label' : '🧪简易制作（旧版·通用）',
        entry: `${LEGACY_CRAFT_PREFIX}Start`,
        description: useLocaleKeys
          ? '$task.LegacyCrafting.description'
          : '旧版通用简易制作：进入简易制作界面后直接制作游戏当前选中的物品，不切换类别、不搜索物品，因此可制作随身装置、种植调配及游戏新增物品。请先在游戏内选好要制作的道具。',
        group: validGroup,
        controller: validControllers,
      },
      {
        name: LEGACY_BATCH_TASK_NAME,
        label: useLocaleKeys ? '$task.SimpleProductionBatchStart.label' : '🔨批量简易制作（旧版·通用）',
        entry: `${LEGACY_BATCH_PREFIX}Start`,
        description: useLocaleKeys
          ? '$task.SimpleProductionBatchStart.description'
          : '旧版通用批量简易制作：对游戏当前选中的物品循环点击最大数量并制作，直到材料不足或背包已满。不切换类别、不搜索物品；请在简易制作界面中先选好要制作的道具再启动。',
        group: validGroup,
        controller: validControllers,
      },
    ],
  };
}

function launchPcArgs(region) {
  return [
    '//B',
    '//NoLogo',
    // {RESOURCE_DIR} 是最后加载的资源目录：PC 为 resource，CloudWeb 为 resource_cloud_web。
    // 统一通过 ../resource 回到存放辅助脚本的基座 resource 目录。
    `{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_VBS}`,
    'PC',
    String(region),
  ];
}

function launchCloudArgs() {
  return [
    '//B',
    '//NoLogo',
    `{RESOURCE_DIR}/../resource/${LAUNCH_HELPER_VBS}`,
    'CloudWeb',
  ];
}

function normalizeRegions(regions) {
  const source = Array.isArray(regions) && regions.length > 0 ? regions : DEFAULT_PC_REGIONS;
  const seen = new Set();
  const result = [];
  for (const item of source) {
    if (!item || typeof item.name !== 'string' || !/^[A-Za-z0-9_-]+$/.test(item.name)) continue;
    if (seen.has(item.name)) continue;
    seen.add(item.name);
    result.push({ name: item.name, label: typeof item.label === 'string' && item.label ? item.label : item.name });
  }
  return result.length > 0 ? result : DEFAULT_PC_REGIONS;
}

function buildLaunchNodes(options = {}) {
  const pcAvailable = options.pcAvailable !== false;
  const cloudAvailable = options.cloudAvailable !== false;
  const regions = normalizeRegions(options.regions);
  const defaultRegion = regions.some((r) => r.name === options.defaultRegion)
    ? options.defaultRegion
    : regions[0].name;
  const pcController = options.pcController || {};
  const cloudController = options.cloudController || {};
  const pcWin32 = pcController.win32 || {};
  const cloudWin32 = cloudController.win32 || {};
  const nodes = {};

  if (pcAvailable) {
    nodes[`${LAUNCH_PC_PREFIX}Start`] = {
      desc: '任务链内启动游戏（PC）：调用 MaaEnd 自带 go-service 预任务处理区服、启动器、设置与窗口等待',
      action: 'Command',
      // 使用 GUI 子系统的 wscript 静默承载 PowerShell，避免弹出可见的空白管理员控制台。
      exec: 'wscript.exe',
      args: launchPcArgs(defaultRegion),
      next: [`${LAUNCH_PC_PREFIX}Bind`],
    };
    nodes[`${LAUNCH_PC_PREFIX}Bind`] = {
      desc: '将当前 Win32 控制器重新绑定到启动后的终末地游戏窗口',
      recognition: 'DirectHit',
      action: 'BindTarget',
      win32: {
        class_regex: pcWin32.class_regex || 'UnityWndClass',
        window_regex: pcWin32.window_regex || 'Endfield',
      },
      // MaaFramework 的 Command 动作不会因 helper 非零退出码自动失败；
      // go-service 预任务返回时窗口本应已就绪，这里无需再等 5 分钟。
      bind_timeout: 30000,
    };
  }

  if (cloudAvailable) {
    nodes[`${LAUNCH_CLOUD_PREFIX}Start`] = {
      desc: '任务链内启动游戏（网页）：调用 MaaEnd 自带 go-service 预任务打开云终末地外壳',
      action: 'Command',
      exec: 'wscript.exe',
      args: launchCloudArgs(),
      next: [`${LAUNCH_CLOUD_PREFIX}Bind`],
    };
    nodes[`${LAUNCH_CLOUD_PREFIX}Bind`] = {
      desc: '将当前 Win32 控制器重新绑定到云游戏外壳窗口',
      recognition: 'DirectHit',
      action: 'BindTarget',
      win32: {
        class_regex: cloudWin32.class_regex || '^MaaEnd\\.CloudShell$',
        window_regex: cloudWin32.window_regex || '^MaaEnd CloudShell',
      },
      bind_timeout: 30000,
    };
  }
  return nodes;
}

function buildLaunchRegionOption(regions, defaultRegion, useLocaleKeys = false) {
  const normalized = normalizeRegions(regions);
  const selectedDefault = normalized.some((r) => r.name === defaultRegion)
    ? defaultRegion
    : normalized[0].name;
  return {
    type: 'select',
    label: useLocaleKeys ? '$option.MaaEndPatcherLaunchGamePCRegion.label' : '启动区服（任务链）',
    description: useLocaleKeys
      ? '$option.MaaEndPatcherLaunchGamePCRegion.description'
      : '仅用于可放在任务链任意位置的“启动游戏（PC·任务链）”。自动检测启动器路径并跳过启动前设置；需要修改显示设置时请先放置“关闭游戏（PC）”并启用其“关闭后设置游戏”。',
    controller: ['Win32-Front'],
    cases: normalized.map((region) => ({
      name: region.name,
      label: region.label,
      pipeline_override: {
        [`${LAUNCH_PC_PREFIX}Start`]: {
          args: launchPcArgs(region.name),
        },
      },
    })),
    default_case: selectedDefault,
  };
}

function buildLaunchTasks(options = {}) {
  const pcAvailable = options.pcAvailable !== false;
  const cloudAvailable = options.cloudAvailable !== false;
  const useLocaleKeys = options.useLocaleKeys === true;
  const tasks = [];
  if (pcAvailable) {
    tasks.push({
      name: 'PatcherLaunchGamePC',
      label: useLocaleKeys ? '$task.PatcherLaunchGamePC.label' : '🚀启动游戏（PC·任务链）',
      entry: `${LAUNCH_PC_PREFIX}Start`,
      description: useLocaleKeys
        ? '$task.PatcherLaunchGamePC.description'
        : '可放在任务链任意位置的 PC 启动游戏任务。保留顶部预任务用于首次连接控制器后，可把本任务放在“关闭游戏（PC）”之后实现“关游戏→写设置→再启动”；启动完成后会重新绑定游戏窗口。',
      group: ['game_launch'],
      controller: ['Win32-Front'],
      option: [LAUNCH_REGION_OPTION],
    });
  }
  if (cloudAvailable) {
    tasks.push({
      name: 'PatcherLaunchCloudWeb',
      label: useLocaleKeys ? '$task.PatcherLaunchCloudWeb.label' : '🚀启动游戏（网页·任务链）',
      entry: `${LAUNCH_CLOUD_PREFIX}Start`,
      description: useLocaleKeys
        ? '$task.PatcherLaunchCloudWeb.description'
        : '可放在任务链任意位置的云游戏启动任务。可与“关闭游戏（网页）”任意排序：先关闭外壳，再在任务链中重新打开并绑定云游戏窗口（默认隐藏悬浮球与延迟角标）。',
      group: ['game_launch'],
      controller: ['CloudWeb'],
    });
  }
  return { task: tasks };
}

function buildLaunchHelperScript() {
  return [
    '# MaaEnd 补丁工具：普通任务链内的启动游戏辅助脚本',
    '# 由 MaaEnd-Patcher 生成并管理；请勿手动修改，撤销 --launch-order 时会删除。',
    '# 该脚本调用 MaaEnd 自带 go-service 的 LaunchGamePC / LaunchCloudWeb 预任务，',
    '# 从而复用游戏路径检测、启动器界面自动化、启动前设置和窗口等待逻辑。',
    '[CmdletBinding()]',
    'param(',
    "    [Parameter(Mandatory = $true)]",
    "    [ValidateSet('PC', 'CloudWeb')]",
    '    [string]$Mode,',
    "    [string]$Region = 'CN'",
    ')',
    '',
    "$ErrorActionPreference = 'Stop'",
    '$resourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path',
    '$root = Split-Path -Parent $resourceDir',
    '$agentCandidates = @(',
    "    (Join-Path $root 'agent\\go-service.exe'),",
    "    (Join-Path (Split-Path -Parent $root) 'agent\\go-service.exe')",
    ')',
    '$agent = $agentCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1',
    'if (-not $agent) {',
    "    [Console]::Error.WriteLine('找不到 MaaEnd 的 agent\\go-service.exe，无法在任务链中启动游戏。')",
    '    exit 1',
    '}',
    '',
    "$agentRoot = Split-Path -Parent (Split-Path -Parent $agent)",
    '# CloseGame 的等待上限是 5 秒；离开后给旧进程一点收尾时间，避免 go-service 误判',
    '# “游戏仍在运行”而跳过启动，或绑定到尚未销毁的旧窗口/旧外壳。',
    '# 但目标已经正常运行（存在可见主窗口）时不再空等 6 秒，直接交给 go-service 判断“已在运行”。',
    "$waitProcessName = if ($Mode -eq 'CloudWeb') { 'maaend-cloud' } else { 'Endfield' }",
    '$waitProcesses = @(Get-Process -Name $waitProcessName -ErrorAction SilentlyContinue)',
    '$hasVisibleMainWindow = [bool]($waitProcesses | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1)',
    '$shouldWaitForExit = ($waitProcesses.Count -gt 0) -and (-not $hasVisibleMainWindow)',
    'if ($shouldWaitForExit) {',
    '    $waitDeadline = [DateTime]::UtcNow.AddSeconds(6)',
    '    while ((Get-Process -Name $waitProcessName -ErrorAction SilentlyContinue) -and [DateTime]::UtcNow -lt $waitDeadline) {',
    '        Start-Sleep -Milliseconds 300',
    '    }',
    '}',
    '',
    'if ($Mode -eq \'CloudWeb\') {',
    "    $taskName = 'LaunchCloudWeb'",
    "    $options = @{ LaunchCloudWebHideFloatingBall = 'Yes' }",
    '} else {',
    "    $taskName = 'LaunchGamePC'",
    "    $options = @{ LaunchGamePCRegion = $Region; LaunchGamePCLauncherPath = 'Auto'; LaunchGamePCGameSetting = 'No' }",
    '}',
    '$optionJson = $options | ConvertTo-Json -Compress',
    '',
    '# Windows PowerShell 5.1 直接把包含双引号的字符串传给原生 exe 会丢掉引号，',
    '# 导致 go-service 收到非法 JSON 并退回默认区服。这里手动构造命令行并转义引号。',
    "$escapedJson = $optionJson.Replace('\"', '\\\"')",
    '$psi = New-Object System.Diagnostics.ProcessStartInfo',
    '$psi.FileName = $agent',
    '$psi.Arguments = \'--pretask \' + $taskName + \' "\' + $escapedJson + \'"\'',
    '$psi.WorkingDirectory = $agentRoot',
    '$psi.UseShellExecute = $false',
    '$process = [System.Diagnostics.Process]::Start($psi)',
    '$process.WaitForExit()',
    'exit $process.ExitCode',
    '',
  ].join('\r\n');
}

/**
 * 启动游戏的静默外壳：MaaFramework 以 wscript.exe 执行本 VBS，VBS 再以隐藏窗口运行 PowerShell 辅助脚本。
 * 这样任务链启动游戏时不会弹出可见的空白管理员控制台，同时保留原来同步等待的语义。
 */
function buildLaunchHelperVbs() {
  return [
    'Option Explicit',
    'On Error Resume Next',
    'Dim fso, shell, scriptDir, psScript, psExe, modeArg, regionArg, cmd, rc, re',
    'Set fso = CreateObject("Scripting.FileSystemObject")',
    'Set shell = CreateObject("WScript.Shell")',
    'If WScript.Arguments.Count < 1 Then WScript.Quit 3',
    'modeArg = WScript.Arguments(0)',
    'If modeArg <> "PC" And modeArg <> "CloudWeb" Then WScript.Quit 3',
    'regionArg = "CN"',
    'If WScript.Arguments.Count >= 2 Then regionArg = WScript.Arguments(1)',
    'Set re = New RegExp',
    're.Pattern = "^[A-Za-z0-9_-]{1,16}$"',
    'If Not re.Test(regionArg) Then regionArg = "CN"',
    'scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)',
    'psScript = fso.BuildPath(scriptDir, "' + LAUNCH_HELPER_FILE + '")',
    'If Not fso.FileExists(psScript) Then WScript.Quit 2',
    'psExe = fso.BuildPath(shell.ExpandEnvironmentStrings("%SystemRoot%"), "System32\\WindowsPowerShell\\v1.0\\powershell.exe")',
    'If Not fso.FileExists(psExe) Then psExe = "powershell.exe"',
    'cmd = """" & psExe & """ -NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & psScript & """ -Mode " & modeArg & " -Region " & regionArg',
    'rc = shell.Run(cmd, 0, True)',
    'If Err.Number <> 0 Then WScript.Quit 1',
    'WScript.Quit rc',
    '',
  ].join('\r\n');
}

// ---------------------------------------------------------------------------
// Patcher 核心
// ---------------------------------------------------------------------------

class Patcher {
  constructor(root, options = {}) {
    this.root = path.resolve(root || DEFAULT_ROOT);
    this.log = options.logger || log;
    this.backupDir = path.join(this.root, BACKUP_RELATIVE);
  }

  getVersionMetaFile() {
    return path.join(this.root, VERSION_META_RELATIVE);
  }

  readVersionMeta() {
    const file = this.getVersionMetaFile();
    if (!fs.existsSync(file)) return null;
    try {
      const data = this.readJson(file);
      if (!data || typeof data !== 'object') return null;
      return {
        sourceVersion: typeof data.sourceVersion === 'string' ? data.sourceVersion : '',
        baseVersion: typeof data.baseVersion === 'string' ? data.baseVersion : '',
        preNum: Number.isInteger(data.preNum) && data.preNum >= 0 ? data.preNum : 1,
        status: typeof data.status === 'string' ? data.status : '',
        currentVersion: typeof data.currentVersion === 'string' ? data.currentVersion : '',
        officialFingerprint: typeof data.officialFingerprint === 'string' ? data.officialFingerprint : '',
      };
    } catch (_) {
      return null;
    }
  }

  writeVersionMeta(meta) {
    const metaFile = this.getVersionMetaFile();
    fs.mkdirSync(path.dirname(metaFile), { recursive: true });
    this.writeJson(metaFile, meta);
  }

  // 读取版本元数据，并用“官方内容指纹”校验它是否仍对应当前 interface。
  // 若官方更新过 interface（同号 GA、preview、不同版本等），旧 meta 的来源版本不再可信，返回 null。
  getValidVersionMeta(currentData) {
    const meta = this.readVersionMeta();
    if (!meta) return null;
    if (meta.officialFingerprint) {
      const currentFingerprint = getInterfaceOfficialFingerprint(currentData);
      if (!currentFingerprint || meta.officialFingerprint !== currentFingerprint) return null;
    }
    return meta;
  }

  findStatusSourceVersion(file, baseVersion) {
    const backups = this.listBackups(path.basename(file)).slice().reverse();
    let stableCandidate = null;
    for (const backup of backups) {
      try {
        const data = this.readJson(backup.file);
        const parsed = parseVersionForStatus(data.version);
        if (!parsed || parsed.base !== baseVersion) continue;
        // 原始版本应是正式版、beta 或 rc，而不是旧工具写入的 custom/调试后缀。
        if (
          !parsed.prerelease ||
          parsed.prerelease
            .split('.')
            .some((tag) => tag.toLowerCase() === 'beta' || tag.toLowerCase() === 'rc')
        ) {
          if (parsed.prerelease) return String(data.version);
          if (!stableCandidate) stableCandidate = String(data.version);
        }
      } catch (_) {
        // 跳过损坏备份
      }
    }
    return stableCandidate || `v${baseVersion}`;
  }

  switchVersionStatus(status) {
    const file = this.resolveInterfaceFile();
    if (!file) {
      this.log.warn('未找到 interface.json，跳过版本状态切换');
      return { name: 'version-status', skipped: true, reason: 'missing' };
    }
    const targetStatus = normalizeVersionStatus(status);
    const data = this.readJson(file);
    const currentVersion = String(data.version || '');
    const parsed = parseVersionForStatus(currentVersion);
    if (!parsed || !parsed.base) {
      this.log.warn('无法识别版本号，跳过版本状态切换:', data.version);
      return { name: 'version-status', skipped: true, reason: 'bad-version' };
    }
    const currentStatus = getVersionStatus(currentVersion);
    if (currentStatus === targetStatus) {
      this.log.info(`版本状态已是「${versionStatusLabel(targetStatus)}」（version=${currentVersion}），跳过`);
      return { name: 'version-status', skipped: true, reason: 'already-status' };
    }

    const base = parsed.base;
    let meta = this.getValidVersionMeta(data);
    if (
      meta &&
      !(
        meta.baseVersion === base &&
        (meta.currentVersion === currentVersion ||
          meta.sourceVersion === currentVersion ||
          currentStatus === 'debug')
      )
    ) {
      meta = null;
    }

    let sourceVersion;
    let preNum;
    if (meta) {
      sourceVersion = meta.sourceVersion || currentVersion;
      preNum = Number.isInteger(meta.preNum) ? meta.preNum : getPreReleaseNumber(sourceVersion);
    } else if (currentStatus === 'debug') {
      sourceVersion = this.findStatusSourceVersion(file, base);
      const sourceParsed = parseVersionForStatus(sourceVersion);
      preNum =
        sourceParsed && sourceParsed.prerelease
          ? getPreReleaseNumber(sourceVersion)
          : getPreReleaseNumber(currentVersion);
    } else {
      sourceVersion = currentVersion;
      preNum = getPreReleaseNumber(currentVersion);
    }

    let targetVersion;
    if (targetStatus === 'stable') {
      targetVersion = `v${base}`;
    } else if (targetStatus === 'beta') {
      const sourceParsed = parseVersionForStatus(sourceVersion);
      if (
        sourceParsed &&
        sourceParsed.prerelease &&
        sourceParsed.prerelease
          .split('.')
          .some((tag) => tag.toLowerCase() === 'beta' || tag.toLowerCase() === 'rc')
      ) {
        targetVersion = sourceVersion;
      } else {
        targetVersion = `v${base}-beta.${preNum}`;
      }
    } else {
      const sourceParsed = parseVersionForStatus(sourceVersion);
      const sourceIsPreview =
        sourceParsed &&
        sourceParsed.prerelease &&
        !sourceParsed.prerelease
          .split('.')
          .some((tag) => tag.toLowerCase() === 'beta' || tag.toLowerCase() === 'rc');
      targetVersion = sourceIsPreview ? sourceVersion : `v${base}-custom.${preNum}`;
    }

    if (targetVersion === currentVersion) {
      this.log.info(`版本状态已是「${versionStatusLabel(targetStatus)}」（version=${currentVersion}），跳过`);
      return { name: 'version-status', skipped: true, reason: 'already-status' };
    }

    const backup = this.backupFile(file);
    data.version = targetVersion;
    try {
      this.writeJson(file, data);
      this.writeVersionMeta({
        sourceVersion,
        baseVersion: base,
        preNum,
        status: targetStatus,
        currentVersion: targetVersion,
        officialFingerprint: getInterfaceOfficialFingerprint(data),
      });
    } catch (err) {
      // 版本号与状态记录必须作为一个整体成功；元数据写入失败时恢复原 interface.json。
      try {
        fs.copyFileSync(backup, file);
      } catch (_) {
        // 恢复失败时保留原始异常，由上层报告失败
      }
      this.log.error('切换版本状态失败，已尝试恢复原 interface.json:', err.message);
      throw err;
    }
    this.log.info(
      `版本状态已切换为「${versionStatusLabel(targetStatus)}」: ${currentVersion} -> ${targetVersion}`
    );
    return {
      name: 'version-status',
      patched: true,
      oldVersion: currentVersion,
      newVersion: targetVersion,
      status: targetStatus,
    };
  }

  resolveInterfaceFile() {
    const candidates = [path.join(this.root, 'interface.json'), path.join(this.root, 'assets', 'interface.json')];
    return candidates.find((p) => fs.existsSync(p)) || null;
  }

  getBaseDir() {
    const intf = this.resolveInterfaceFile();
    return intf ? path.dirname(intf) : this.root;
  }

  getTasksDir() {
    const base = this.getBaseDir();
    const candidates = [path.join(base, 'tasks'), path.join(this.root, 'tasks')];
    return candidates.find((p) => fs.existsSync(p)) || candidates[0];
  }

  getResourceDir() {
    const base = this.getBaseDir();
    const candidates = [path.join(base, 'resource'), path.join(this.root, 'resource')];
    return candidates.find((p) => fs.existsSync(p)) || candidates[0];
  }

  getNodesFile() {
    const candidates = [
      path.join(this.root, 'resource', 'pipeline', 'nodes.json'),
      path.join(this.root, 'assets', 'resource', 'pipeline', 'nodes.json'),
    ];
    return candidates.find((p) => fs.existsSync(p)) || null;
  }

  getAdbNodesFile() {
    const candidates = [
      path.join(this.root, 'resource_adb', 'pipeline', 'nodes.json'),
      path.join(this.root, 'assets', 'resource_adb', 'pipeline', 'nodes.json'),
    ];
    return candidates.find((p) => fs.existsSync(p)) || null;
  }

  getZiplineFile() {
    const base = this.getBaseDir();
    const candidates = [
      path.join(base, 'tasks', 'setting', 'Zipline.json'),
      path.join(this.root, 'tasks', 'setting', 'Zipline.json'),
      path.join(this.root, 'assets', 'tasks', 'setting', 'Zipline.json'),
    ];
    return [...new Set(candidates)].find((p) => fs.existsSync(p)) || null;
  }

  readJson(file) {
    return readJsonText(file);
  }

  writeJson(file, data) {
    writeFileAtomic(file, writeJsonText(file, data));
  }

  writeFileIfChanged(file, content) {
    if (fs.existsSync(file)) {
      try {
        if (fs.readFileSync(file, 'utf8') === content) return false;
      } catch (_) {
        // 读取失败时按需要更新处理
      }
    }
    writeFileAtomic(file, content);
    return true;
  }

  listBackups(originalName) {
    if (!fs.existsSync(this.backupDir)) return [];
    const pattern = new RegExp(`^(\\d+)-${escapeRegExp(originalName)}$`);
    return fs
      .readdirSync(this.backupDir)
      .map((name) => {
        const m = name.match(pattern);
        if (!m) return null;
        return { name, file: path.join(this.backupDir, name), timestamp: Number(m[1]) };
      })
      .filter(Boolean)
      .sort((a, b) => a.timestamp - b.timestamp || a.name.localeCompare(b.name));
  }

  findBackup(originalName) {
    const backups = this.listBackups(originalName);
    return backups.length ? backups[backups.length - 1].file : null;
  }

  backupFile(file) {
    if (!fs.existsSync(file)) return null;
    try {
      fs.mkdirSync(this.backupDir, { recursive: true });
      const base = path.basename(file);
      let timestamp = Date.now();
      let dest;
      do {
        dest = path.join(this.backupDir, `${timestamp}-${base}`);
        timestamp++;
      } while (fs.existsSync(dest));
      fs.copyFileSync(file, dest);
      this.log.info('已备份:', path.relative(this.root, file), '->', path.relative(this.root, dest));

      const same = this.listBackups(base);
      while (same.length > 20) {
        // 始终保留最早的一份原始快照；只淘汰第二早的中间备份。
        // 否则多次应用/还原后，连接等待、快捷键等“原始值”会被 20 份上限挤掉，导致无法恢复原值。
        const victim = same.splice(1, 1)[0];
        try {
          fs.unlinkSync(victim.file);
        } catch (_) {
          // 忽略清理失败
        }
      }
      return dest;
    } catch (err) {
      this.log.error('备份失败，已中止本次修改:', err.message);
      throw new Error(`备份 ${path.relative(this.root, file)} 失败，未修改该文件：${err.message}`);
    }
  }

  getInterfaceData() {
    const file = this.resolveInterfaceFile();
    if (!file) return { file: null, data: null };
    return { file, data: this.readJson(file) };
  }

  getLocaleFiles() {
    const { file: interfaceFile, data } = this.getInterfaceData();
    if (
      !interfaceFile ||
      !data ||
      !data.languages ||
      typeof data.languages !== 'object' ||
      Array.isArray(data.languages)
    ) {
      return { configured: false, files: [] };
    }
    const baseDir = path.dirname(interfaceFile);
    const files = [];
    for (const [lang, relativePath] of Object.entries(data.languages)) {
      if (typeof relativePath !== 'string' || !relativePath) continue;
      files.push({ lang, file: path.resolve(baseDir, relativePath) });
    }
    return { configured: files.length > 0, files };
  }

  ensureLocaleKeys(group) {
    const keys = PATCHER_LOCALE_KEYS[group];
    if (!keys) return { ok: false, changed: false, reason: 'unknown-group' };
    const info = this.getLocaleFiles();
    if (!info.configured) return { ok: false, changed: false, reason: 'no-languages' };
    const unsupported = info.files.filter((entry) => !PATCHER_LOCALE_MESSAGES[entry.lang]);
    if (unsupported.length > 0) {
      this.log.warn(
        `当前界面包含未内置翻译的语言（${unsupported.map((entry) => entry.lang).join(', ')}），新增任务保留内置中文文案`
      );
      return { ok: false, changed: false, reason: 'unsupported-language' };
    }
    let changed = false;
    let ok = true;
    for (const { lang, file } of info.files) {
      try {
        const result = this.mergeLocaleKeys(file, PATCHER_LOCALE_MESSAGES[lang], keys);
        if (!result.ok) {
          ok = false;
          this.log.warn(
            `未能补充 ${lang} 任务文案（${result.reason || 'unknown'}），新增任务保留内置中文文案`
          );
          continue;
        }
        if (result.changed) {
          changed = true;
          this.log.info(`已补充 ${lang} 任务文案（${keys.length} 项）`);
        }
      } catch (err) {
        ok = false;
        this.log.warn(`补充 ${lang} 任务文案失败: ${err.message}；新增任务保留内置中文文案`);
      }
    }
    return { ok, changed, reason: ok ? undefined : 'incomplete' };
  }

  skipJsonWhitespaceAndComments(text, index) {
    let i = index;
    while (i < text.length) {
      const ch = text[i];
      if (/\s/.test(ch)) {
        i++;
        continue;
      }
      if (ch === '/' && text[i + 1] === '/') {
        i += 2;
        while (i < text.length && text[i] !== '\n' && text[i] !== '\r') i++;
        continue;
      }
      if (ch === '/' && text[i + 1] === '*') {
        i += 2;
        while (i < text.length && !(text[i] === '*' && text[i + 1] === '/')) i++;
        i += 2;
        continue;
      }
      break;
    }
    return i;
  }

  // 只删除指定顶层属性本身，不整行吞掉同一行的官方新增键；支持同行多键、紧凑 JSON 与 JSONC 注释。
  removeLocalePropertyFromText(text, key) {
    const pattern = new RegExp(`"${escapeRegExp(key)}"\\s*:\\s*"(?:[^"\\\\]|\\\\.)*"`, 'g');
    const matches = [];
    let match;
    while ((match = pattern.exec(text)) !== null) {
      matches.push({ start: match.index, end: match.index + match[0].length });
    }
    if (matches.length !== 1) return null;
    const { start, end } = matches[0];
    let prev = start - 1;
    while (prev >= 0 && /\s/.test(text[prev])) prev--;
    const prevChar = prev >= 0 ? text[prev] : '';
    if (prevChar !== '{' && prevChar !== ',') return null;
    const nextAfter = this.skipJsonWhitespaceAndComments(text, end);
    const nextChar = text[nextAfter] || '';
    if (nextChar !== ',' && nextChar !== '}') return null;

    const lineStart = text.lastIndexOf('\n', start - 1) + 1;
    const lineBreak = text.indexOf('\n', end);
    const lineEnd = lineBreak < 0 ? text.length : lineBreak + 1;
    let lineEndWithoutBreak = lineBreak < 0 ? text.length : lineBreak;
    if (lineBreak > 0 && text[lineEndWithoutBreak - 1] === '\r') lineEndWithoutBreak--;
    const beforeOnLine = text.slice(lineStart, start);
    const afterOnLine = text.slice(end, lineEndWithoutBreak);
    const propertyAloneOnLine =
      /^[ \t]*$/.test(beforeOnLine) && /^[ \t]*,?[ \t]*$/.test(afterOnLine);

    if (propertyAloneOnLine) {
      if (!afterOnLine.includes(',')) {
        let beforeLine = lineStart - 1;
        while (beforeLine >= 0 && /\s/.test(text[beforeLine])) beforeLine--;
        if (beforeLine >= 0 && text[beforeLine] === ',') {
          const afterRemoval = this.skipJsonWhitespaceAndComments(text, lineEnd);
          if (text[afterRemoval] === '}') {
            return (
              text.slice(0, beforeLine) +
              text.slice(beforeLine + 1, lineStart) +
              text.slice(lineEnd)
            );
          }
        }
      }
      return text.slice(0, lineStart) + text.slice(lineEnd);
    }

    if (nextChar === ',') {
      let removeEnd = nextAfter + 1;
      while (removeEnd < text.length && (text[removeEnd] === ' ' || text[removeEnd] === '\t')) removeEnd++;
      return text.slice(0, start) + text.slice(removeEnd);
    }
    if (prevChar === ',') {
      return text.slice(0, prev) + text.slice(end);
    }
    return text.slice(0, start) + text.slice(end);
  }

  mergeLocaleKeys(file, messages, keys) {
    if (!fs.existsSync(file)) return { ok: false, changed: false, reason: 'missing' };
    const raw = fs.readFileSync(file, 'utf8');
    const bom = raw.charCodeAt(0) === 0xfeff ? '\uFEFF' : '';
    const text = bom ? raw.slice(1) : raw;
    let data;
    try {
      data = JSON.parse(text);
    } catch (_) {
      return { ok: false, changed: false, reason: 'invalid-json' };
    }
    if (!data || typeof data !== 'object' || Array.isArray(data)) {
      return { ok: false, changed: false, reason: 'not-object' };
    }
    const missing = [];
    const mismatched = [];
    for (const key of keys) {
      if (!Object.prototype.hasOwnProperty.call(data, key)) missing.push(key);
      else if (data[key] !== messages[key]) mismatched.push(key);
    }
    if (missing.length === 0 && mismatched.length === 0) return { ok: true, changed: false };
    let newText;
    if (mismatched.length === 0) {
      // 正常路径：只在文件末尾追加本工具自己的键，不重排/重写 MaaEnd 原有翻译。
      const closeIndex = text.lastIndexOf('}');
      if (closeIndex < 0) return { ok: false, changed: false, reason: 'invalid-object' };
      const before = text.slice(0, closeIndex);
      const after = text.slice(closeIndex);
      const trimmed = before.replace(/\s+$/, '');
      const rootOpen = text.indexOf('{');
      const compactRoot =
        rootOpen >= 0 && rootOpen < closeIndex && !/[\r\n]/.test(text.slice(rootOpen, closeIndex + 1));
      if (compactRoot) {
        // 紧凑单行 JSON（允许文件末尾有换行）：保持根对象单行形态，避免 apply/restore 产生换行漂移。
        const entries = missing
          .map((key) => `${JSON.stringify(key)}: ${JSON.stringify(messages[key])}`)
          .join(',');
        if (trimmed === '{') newText = before + entries + after;
        else newText = (trimmed.endsWith(',') ? trimmed : trimmed + ',') + entries + after;
        try {
          JSON.parse(newText);
        } catch (_) {
          return { ok: false, changed: false, reason: 'insert-invalid' };
        }
        this.backupFile(file);
        writeFileAtomic(file, bom + newText);
        return { ok: true, changed: true };
      }
      const nl = text.includes('\r\n') ? '\r\n' : '\n';
      const block = missing
        .map((key) => `    ${JSON.stringify(key)}: ${JSON.stringify(messages[key])}`)
        .join(',' + nl);
      if (trimmed === '{') newText = trimmed + nl + block + nl + after;
      else newText = (trimmed.endsWith(',') ? trimmed : trimmed + ',') + nl + block + nl + after;
      try {
        JSON.parse(newText);
      } catch (_) {
        return { ok: false, changed: false, reason: 'insert-invalid' };
      }
    } else {
      for (const key of keys) data[key] = messages[key];
      newText = JSON.stringify(data, null, 4) + (text.endsWith('\n') ? '\n' : '');
      try {
        JSON.parse(newText);
      } catch (_) {
        return { ok: false, changed: false, reason: 'rewrite-invalid' };
      }
    }
    this.backupFile(file);
    writeFileAtomic(file, bom + newText);
    return { ok: true, changed: true };
  }

  removeLocaleKeys(group) {
    const keys = PATCHER_LOCALE_KEYS[group];
    if (!keys) return false;
    const info = this.getLocaleFiles();
    let changed = false;
    for (const { lang, file } of info.files) {
      try {
        if (!fs.existsSync(file)) continue;
        const raw = fs.readFileSync(file, 'utf8');
        const bom = raw.charCodeAt(0) === 0xfeff ? '\uFEFF' : '';
        const text = bom ? raw.slice(1) : raw;
        let data;
        let strictJson = true;
        try {
          data = JSON.parse(text);
        } catch (_) {
          strictJson = false;
          try {
            data = parseJsonc(text);
          } catch (_) {
            this.log.warn(`移除 ${lang} 任务文案失败: 语言文件不是可解析的 JSON/JSONC，已跳过（${file}）`);
            continue;
          }
        }
        if (!data || typeof data !== 'object' || Array.isArray(data)) {
          this.log.warn(`移除 ${lang} 任务文案失败: 语言文件不是 JSON 对象，已跳过（${file}）`);
          continue;
        }
        const present = keys.filter((key) => Object.prototype.hasOwnProperty.call(data, key));
        if (present.length === 0) continue;
        let newText = null;
        const messages = PATCHER_LOCALE_MESSAGES[lang] || {};
        if (present.every((key) => typeof data[key] === 'string' && data[key] === messages[key])) {
          // 正常路径：精准删除本工具自己的属性，保留 MaaEnd 后续更新形成的格式、注释与同行官方键。
          let candidate = text;
          for (const key of keys) {
            if (!present.includes(key)) continue;
            const next = this.removeLocalePropertyFromText(candidate, key);
            if (next === null) {
              candidate = null;
              break;
            }
            candidate = next;
          }
          if (candidate !== null) {
            try {
              const parsed = parseJsonc(candidate);
              if (
                parsed &&
                typeof parsed === 'object' &&
                !Array.isArray(parsed) &&
                !keys.some((key) => Object.prototype.hasOwnProperty.call(parsed, key))
              ) {
                newText = candidate;
              }
            } catch (_) {
              newText = null;
            }
          }
        }
        if (newText === null) {
          for (const key of present) delete data[key];
          newText = JSON.stringify(data, null, 4) + (text.endsWith('\n') ? '\n' : '');
        }
        try {
          const parsed = parseJsonc(newText);
          if (
            !parsed ||
            typeof parsed !== 'object' ||
            Array.isArray(parsed) ||
            keys.some((key) => Object.prototype.hasOwnProperty.call(parsed, key))
          ) {
            this.log.warn(`移除 ${lang} 任务文案失败: 清理后仍残留工具键或结构异常（${file}）`);
            continue;
          }
        } catch (_) {
          this.log.warn(`移除 ${lang} 任务文案失败: 清理结果不是合法 JSON/JSONC（${file}）`);
          continue;
        }
        this.backupFile(file);
        writeFileAtomic(file, bom + newText);
        changed = true;
        this.log.info(`已移除 ${lang} 的补丁任务文案${strictJson ? '' : '（JSONC，保留注释）'}`);
      } catch (err) {
        this.log.warn(`移除 ${lang} 任务文案失败: ${err.message}`);
      }
    }
    return changed;
  }

  ensureInterfaceImports(importPaths) {
    const { file, data } = this.getInterfaceData();
    if (!file || !data) throw new Error('未找到 interface.json，无法写入任务导入项');
    const imports = Array.isArray(data.import) ? data.import.slice() : [];
    const existing = new Set(imports.map((item) => normalizeImportPath(item).toLowerCase()));
    let changed = false;
    for (const rel of importPaths) {
      const normalized = normalizeImportPath(rel);
      if (!existing.has(normalized.toLowerCase())) {
        imports.push(normalized);
        existing.add(normalized.toLowerCase());
        changed = true;
      }
    }
    if (!changed) return false;
    data.import = imports;
    // 这里不做整文件备份：auto-update 的原始备份必须保持为最新 interface 备份，
    // 否则更新检查会把已改成 -custom 的版本当成原始版本；import 修改可通过撤销参数精确还原。
    this.writeJson(file, data);
    return true;
  }

  removeInterfaceImports(importPaths) {
    const { file, data } = this.getInterfaceData();
    if (!file || !data) return false;
    if (!Array.isArray(data.import)) return false;
    const targets = new Set(importPaths.map((item) => normalizeImportPath(item).toLowerCase()));
    const filtered = data.import.filter((item) => !targets.has(normalizeImportPath(item).toLowerCase()));
    if (filtered.length === data.import.length) return false;
    data.import = filtered;
    // 同 ensureInterfaceImports：避免生成新的 interface 备份覆盖 auto-update 的原始版本快照。
    this.writeJson(file, data);
    return true;
  }

  installPipelineNodes(nodes, separateFileName) {
    const nodesFile = this.getNodesFile();
    if (nodesFile) {
      const data = this.readJson(nodesFile);
      let changed = false;
      for (const [name, node] of Object.entries(nodes)) {
        if (JSON.stringify(data[name]) !== JSON.stringify(node)) {
          data[name] = node;
          changed = true;
        }
      }
      if (changed) {
        this.backupFile(nodesFile);
        this.writeJson(nodesFile, data);
      }
      return { ok: true, changed, mode: 'merged', file: nodesFile };
    }

    const pipelineDir = path.join(this.getResourceDir(), 'pipeline');
    if (!fs.existsSync(this.getResourceDir())) {
      return { ok: false, changed: false, reason: 'missing-resource-dir' };
    }
    const separateFile = path.join(pipelineDir, separateFileName);
    const content = writeJsonText(separateFile, nodes);
    const changed = this.writeFileIfChanged(separateFile, content);
    return { ok: true, changed, mode: 'separate', file: separateFile };
  }

  removePipelineNodes(nodeNames, separateFileName) {
    let changed = false;
    const nodesFile = this.getNodesFile();
    if (nodesFile) {
      const data = this.readJson(nodesFile);
      let mergedChanged = false;
      for (const name of nodeNames) {
        if (Object.prototype.hasOwnProperty.call(data, name)) {
          delete data[name];
          mergedChanged = true;
        }
      }
      if (mergedChanged) {
        this.backupFile(nodesFile);
        this.writeJson(nodesFile, data);
        changed = true;
      }
    }
    const separateCandidates = [
      path.join(this.getResourceDir(), 'pipeline', separateFileName),
      path.join(this.root, 'resource', 'pipeline', separateFileName),
      path.join(this.root, 'assets', 'resource', 'pipeline', separateFileName),
    ];
    for (const file of new Set(separateCandidates)) {
      if (fs.existsSync(file)) {
        fs.unlinkSync(file);
        changed = true;
      }
    }
    return changed;
  }

  installAdbOverrides(overrides, separateFileName) {
    const adbNodesFile = this.getAdbNodesFile();
    if (adbNodesFile) {
      const data = this.readJson(adbNodesFile);
      let changed = false;
      for (const [name, node] of Object.entries(overrides)) {
        if (JSON.stringify(data[name]) !== JSON.stringify(node)) {
          data[name] = node;
          changed = true;
        }
      }
      if (changed) {
        this.backupFile(adbNodesFile);
        this.writeJson(adbNodesFile, data);
      }
      return { ok: true, changed, mode: 'merged', file: adbNodesFile };
    }
    const adbPipelineDirCandidates = [
      path.join(this.getBaseDir(), 'resource_adb', 'pipeline'),
      path.join(this.root, 'resource_adb', 'pipeline'),
      path.join(this.root, 'assets', 'resource_adb', 'pipeline'),
    ];
    const adbDir = adbPipelineDirCandidates.find((p) => fs.existsSync(p));
    if (!adbDir) return { ok: true, changed: false, mode: 'absent' };
    const separateFile = path.join(adbDir, separateFileName);
    const changed = this.writeFileIfChanged(separateFile, writeJsonText(separateFile, overrides));
    return { ok: true, changed, mode: 'separate', file: separateFile };
  }

  removeAdbOverrides(nodeNames, separateFileName) {
    let changed = false;
    const adbNodesFile = this.getAdbNodesFile();
    if (adbNodesFile) {
      const data = this.readJson(adbNodesFile);
      let mergedChanged = false;
      for (const name of nodeNames) {
        if (Object.prototype.hasOwnProperty.call(data, name)) {
          delete data[name];
          mergedChanged = true;
        }
      }
      if (mergedChanged) {
        this.backupFile(adbNodesFile);
        this.writeJson(adbNodesFile, data);
        changed = true;
      }
    }
    const separateCandidates = [
      path.join(this.getBaseDir(), 'resource_adb', 'pipeline', separateFileName),
      path.join(this.root, 'resource_adb', 'pipeline', separateFileName),
      path.join(this.root, 'assets', 'resource_adb', 'pipeline', separateFileName),
    ];
    for (const file of new Set(separateCandidates)) {
      if (fs.existsSync(file)) {
        fs.unlinkSync(file);
        changed = true;
      }
    }
    return changed;
  }

  collectAvailablePipelineNodes() {
    const names = new Set();
    const nodesFile = this.getNodesFile();
    if (nodesFile) {
      try {
        Object.keys(this.readJson(nodesFile)).forEach((k) => names.add(k));
      } catch (_) {
        // 解析错误在具体安装步骤会给出更明确提示
      }
      return names;
    }
    const pipelineDirs = [
      path.join(this.getBaseDir(), 'resource', 'pipeline'),
      path.join(this.root, 'resource', 'pipeline'),
      path.join(this.root, 'assets', 'resource', 'pipeline'),
    ];
    const seenDirs = new Set();
    const scan = (dir) => {
      if (!fs.existsSync(dir) || seenDirs.has(dir)) return;
      seenDirs.add(dir);
      for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const full = path.join(dir, entry.name);
        if (entry.isDirectory()) scan(full);
        else if (entry.isFile() && entry.name.endsWith('.json')) {
          try {
            Object.keys(this.readJson(full)).forEach((k) => names.add(k));
          } catch (_) {
            // 忽略非 pipeline JSON 或暂时无法解析的文件
          }
        }
      }
    };
    pipelineDirs.forEach(scan);
    return names;
  }

  isNativeLegacySupported() {
    const tasksDir = this.getTasksDir();
    const craftFile = path.join(tasksDir, 'Crafting.json');
    const batchFile = path.join(tasksDir, 'SimpleProductionBatchStart.json');
    if (!fs.existsSync(craftFile) || !fs.existsSync(batchFile)) return false;
    try {
      const { data: intf } = this.getInterfaceData();
      const imported = new Set(
        (Array.isArray(intf?.import) ? intf.import : [])
          .map((item) => normalizeImportPath(item).toLowerCase())
          .map((item) => item.replace(/^assets\//, ''))
      );
      const inlineBatch =
        Array.isArray(intf?.task) && intf.task.some((t) => t && t.name === LEGACY_BATCH_TASK_NAME);
      const batchImported =
        inlineBatch || imported.has(`tasks/${LEGACY_BATCH_TASK_NAME}.json`.toLowerCase());
      if (!batchImported) return false;
      const craftData = this.readJson(craftFile);
      const batchData = this.readJson(batchFile);
      const craftTask = Array.isArray(craftData.task) ? craftData.task.find((t) => t.name === 'Crafting') : null;
      const hasBatchTask =
        Array.isArray(batchData.task) && batchData.task.some((t) => t.name === LEGACY_BATCH_TASK_NAME);
      const oldCraft = !!craftTask && (!Array.isArray(craftTask.option) || craftTask.option.length === 0);
      return hasBatchTask && oldCraft;
    } catch (_) {
      return false;
    }
  }

  getCurrentCraftingTask() {
    const file = path.join(this.getTasksDir(), 'Crafting.json');
    if (!fs.existsSync(file)) return null;
    try {
      const data = this.readJson(file);
      return Array.isArray(data.task) ? data.task.find((t) => t.name === 'Crafting') || null : null;
    } catch (_) {
      return null;
    }
  }

  patchInterface() {
    const file = this.resolveInterfaceFile();
    if (!file) {
      this.log.warn('未找到 interface.json，跳过自动更新补丁');
      return { name: 'interface', skipped: true, reason: 'missing' };
    }

    const data = this.readJson(file);
    if (isAutoUpdateDisabled(data)) {
      this.log.info('自动更新已是非强制（version=' + data.version + '），跳过');
      return { name: 'interface', skipped: true, reason: 'already-patched' };
    }

    const m = String(data.version || '').replace(/^v/i, '').match(/^(\d+\.\d+\.\d+)/);
    if (!m) {
      this.log.warn('无法识别版本号，跳过 interface 补丁:', data.version);
      return { name: 'interface', skipped: true, reason: 'bad-version' };
    }

    const oldVersion = data.version;
    const meta = this.getValidVersionMeta(data);
    let sourceVersion = oldVersion;
    let preNum = getPreReleaseNumber(oldVersion);
    if (
      meta &&
      meta.sourceVersion &&
      (meta.baseVersion === m[1] || (parseVersionForStatus(meta.sourceVersion) || {}).base === m[1])
    ) {
      sourceVersion = meta.sourceVersion;
      preNum = Number.isInteger(meta.preNum) ? meta.preNum : getPreReleaseNumber(sourceVersion);
    }
    const targetVersion = `v${m[1]}-custom.${preNum}`;
    const backup = this.backupFile(file);
    data.version = targetVersion;
    try {
      this.writeJson(file, data);
      this.writeVersionMeta({
        sourceVersion,
        baseVersion: m[1],
        preNum,
        status: 'debug',
        currentVersion: targetVersion,
        officialFingerprint: getInterfaceOfficialFingerprint(data),
      });
    } catch (err) {
      try {
        fs.copyFileSync(backup, file);
      } catch (_) {
        // 恢复失败时保留原始异常
      }
      this.log.error('自动更新补丁写入失败，已尝试恢复原 interface.json:', err.message);
      throw err;
    }
    this.log.info(`自动更新已改为非强制: ${oldVersion} -> ${data.version}`);
    return { name: 'interface', patched: true, oldVersion, newVersion: data.version };
  }

  patchItemTransfer() {
    const file = path.join(this.getTasksDir(), 'ItemTransfer.json');
    if (!fs.existsSync(file)) {
      this.log.warn('未找到 tasks/ItemTransfer.json，跳过库存转移补丁');
      return { name: 'itemtransfer', skipped: true, reason: 'missing' };
    }

    const data = this.readJson(file);
    const task = Array.isArray(data.task) ? data.task[0] : null;
    if (!task || !Array.isArray(task.option) || !data.option) {
      this.log.warn('tasks/ItemTransfer.json 结构异常，跳过');
      return { name: 'itemtransfer', skipped: true, reason: 'bad-structure' };
    }

    if (task.option.includes('AutoTeleport')) {
      const existing = data.option.AutoTeleport;
      const needUpdate =
        existing &&
        ((typeof existing.label === 'string' && existing.label.startsWith('$option.')) ||
          (typeof existing.description === 'string' && !existing.description.includes('#C62828')));
      if (needUpdate) {
        this.backupFile(file);
        data.option.AutoTeleport = AUTO_TELEPORT_OPTION;
        this.writeJson(file, data);
        this.log.info('已覆盖现有 AutoTeleport 配置并更新显示文案（修复 key 或颜色丢失）');
        return { name: 'itemtransfer', patched: true };
      }
      this.log.info('ItemTransfer 已包含 AutoTeleport 选项，跳过');
      return { name: 'itemtransfer', skipped: true, reason: 'already-patched' };
    }

    this.backupFile(file);
    task.option.unshift('AutoTeleport');
    data.option.AutoTeleport = AUTO_TELEPORT_OPTION;
    this.writeJson(file, data);
    this.log.info('已恢复 ItemTransfer 的 AutoTeleport 开关（默认关闭 = 移除强制传送）');
    return { name: 'itemtransfer', patched: true };
  }

  patchNodes() {
    const file = this.getNodesFile();
    if (!file) {
      this.log.warn('未找到 resource/pipeline/nodes.json，跳过 pipeline 补丁');
      return { name: 'nodes', skipped: true, reason: 'missing' };
    }

    const data = this.readJson(file);
    const itemTransfer = data.ItemTransfer;
    if (!itemTransfer || !itemTransfer.next) {
      this.log.warn('nodes.json 中未找到 ItemTransfer.next，跳过');
      return { name: 'nodes', skipped: true, reason: 'bad-structure' };
    }
    if (!Array.isArray(itemTransfer.next) && typeof itemTransfer.next !== 'string') {
      this.log.warn('nodes.json 中 ItemTransfer.next 结构异常，跳过');
      return { name: 'nodes', skipped: true, reason: 'bad-structure' };
    }

    const alreadyPatched = Array.isArray(itemTransfer.next)
      ? itemTransfer.next.includes('ItemTransferInBackpack')
      : itemTransfer.next.includes('ItemTransferInBackpack');
    if (alreadyPatched) {
      this.log.info('ItemTransfer.next 已包含 ItemTransferInBackpack，跳过');
      return { name: 'nodes', skipped: true, reason: 'already-patched' };
    }

    if (!data.ItemTransferInBackpack) {
      this.log.warn('nodes.json 中未定义 ItemTransferInBackpack 节点，跳过插入（可能版本不匹配）');
      return { name: 'nodes', skipped: true, reason: 'missing-node' };
    }

    if (Array.isArray(itemTransfer.next)) {
      const idx = itemTransfer.next.indexOf('ItemTransferStart');
      if (idx < 0) {
        this.log.warn('ItemTransfer.next 中未找到 ItemTransferStart，跳过插入（可能版本不匹配）');
        return { name: 'nodes', skipped: true, reason: 'missing-start' };
      }
      this.backupFile(file);
      itemTransfer.next.splice(idx + 1, 0, 'ItemTransferInBackpack');
    } else {
      if (itemTransfer.next !== 'ItemTransferStart') {
        this.log.warn('ItemTransfer.next 字符串不是 ItemTransferStart，跳过插入（可能版本不匹配）');
        return { name: 'nodes', skipped: true, reason: 'missing-start' };
      }
      this.backupFile(file);
      itemTransfer.next = ['ItemTransferStart', 'ItemTransferInBackpack'];
    }
    this.writeJson(file, data);
    this.log.info('已为 ItemTransfer 增加直接进入背包的分支（配合 AutoTeleport=No 使用）');
    return { name: 'nodes', patched: true };
  }

  buildZiplineAlwaysCase() {
    return {
      name: 'Always',
      label: '$option.ZiplineRouting.cases.Always.label',
      pipeline_override: {
        MapNavigatorZiplinePreference: {
          attach: {
            zipline: 'always',
          },
        },
      },
    };
  }

  patchZiplineAlways() {
    const file = this.getZiplineFile();
    if (!file) {
      this.log.warn('未找到 tasks/setting/Zipline.json，跳过解锁滑索始终启用选项');
      return { name: 'zipline-always', skipped: true, reason: 'missing' };
    }
    const data = this.readJson(file);
    const routing = data && data.option && data.option.ZiplineRouting;
    if (!routing || !Array.isArray(routing.cases)) {
      this.log.warn('Zipline.json 中未找到可用的 ZiplineRouting.cases 结构，跳过');
      return { name: 'zipline-always', skipped: true, reason: 'bad-structure' };
    }
    if (routing.cases.some((item) => item && item.name === 'Always')) {
      this.log.info('ZiplineRouting 已包含 Always（始终启用）选项，跳过');
      return { name: 'zipline-always', skipped: true, reason: 'already-patched' };
    }
    const alwaysCase = this.buildZiplineAlwaysCase();
    // 官方隐藏选项位于 Auto 与 Never 之间；按这个顺序插入，保持界面选择顺序自然。
    const autoIndex = routing.cases.findIndex((item) => item && item.name === 'Auto');
    const neverIndex = routing.cases.findIndex((item) => item && item.name === 'Never');
    const insertAt =
      autoIndex >= 0
        ? autoIndex + 1
        : neverIndex >= 0
          ? neverIndex
          : routing.cases.length;
    const backup = this.backupFile(file);
    routing.cases.splice(insertAt, 0, alwaysCase);
    try {
      this.writeJson(file, data);
    } catch (err) {
      try {
        fs.copyFileSync(backup, file);
      } catch (_) {
        // 恢复失败时保留原始异常
      }
      throw err;
    }
    this.log.info('已解锁隐藏的滑索寻路选项「始终启用」（Always）');
    return { name: 'zipline-always', patched: true };
  }

  revertZiplineAlways() {
    const file = this.getZiplineFile();
    if (!file) {
      this.log.warn('未找到 tasks/setting/Zipline.json，跳过撤销滑索始终启用选项');
      return { name: 'zipline-always-revert', skipped: true, reason: 'missing' };
    }
    const data = this.readJson(file);
    const routing = data && data.option && data.option.ZiplineRouting;
    if (!routing || !Array.isArray(routing.cases)) {
      return { name: 'zipline-always-revert', skipped: true, reason: 'bad-structure' };
    }
    const expected = this.buildZiplineAlwaysCase();
    const index = routing.cases.findIndex(
      (item) => item && item.name === 'Always' && deepEqualJson(item, expected)
    );
    if (index < 0) {
      this.log.info('未找到由本工具解锁的 Always 选项，跳过撤销');
      return { name: 'zipline-always-revert', skipped: true, reason: 'not-patched' };
    }
    this.backupFile(file);
    routing.cases.splice(index, 1);
    this.writeJson(file, data);
    this.log.info('已重新隐藏滑索寻路选项「始终启用」（Always）');
    return { name: 'zipline-always-revert', patched: true };
  }

  patchConnectDelay(seconds) {
    const value = normalizeConnectDelay(seconds);
    const file = this.getHotkeyConfigFile();
    if (!file) {
      this.log.warn('未找到 MXU 配置文件（config/mxu-MaaEnd.json 或 config/mxu.json），跳过连接前等待设置');
      return { name: 'connect-delay', skipped: true, reason: 'missing-config' };
    }
    const data = this.readJson(file);
    if (
      !data ||
      typeof data !== 'object' ||
      Array.isArray(data) ||
      !data.settings ||
      typeof data.settings !== 'object' ||
      Array.isArray(data.settings)
    ) {
      this.log.warn('MXU 配置文件缺少 settings 对象，跳过连接前等待设置');
      return { name: 'connect-delay', skipped: true, reason: 'bad-structure' };
    }
    const hasField = Object.prototype.hasOwnProperty.call(data.settings, 'preActionConnectDelaySec');
    const existing = hasField ? data.settings.preActionConnectDelaySec : undefined;
    if (value === 5) {
      if (!hasField || existing === null) {
        this.log.info('MXU 连接前等待已是默认 5 秒，跳过');
        return { name: 'connect-delay', skipped: true, reason: 'already-default' };
      }
    } else if (existing === value) {
      this.log.info(`MXU 连接前等待已是 ${value} 秒，跳过`);
      return { name: 'connect-delay', skipped: true, reason: 'already-set' };
    }

    const backup = this.backupFile(file);
    try {
      if (value === 5) delete data.settings.preActionConnectDelaySec;
      else data.settings.preActionConnectDelaySec = value;
      this.writeJson(file, data);
    } catch (err) {
      try {
        fs.copyFileSync(backup, file);
      } catch (_) {
        // 恢复失败时保留原始异常
      }
      throw err;
    }
    if (value === 5) {
      this.log.info('已移除 MXU 连接前等待覆盖值，恢复默认 5 秒（需重启 MXU 生效）');
    } else {
      this.log.info(`已将 MXU 连接前稳定等待设为 ${value} 秒（需重启 MXU 生效）`);
    }
    return { name: 'connect-delay', patched: true };
  }

  revertConnectDelay() {
    const file = this.getHotkeyConfigFile();
    if (!file) {
      this.log.warn('未找到 MXU 配置文件，跳过恢复连接前等待默认值');
      return { name: 'connect-delay-revert', skipped: true, reason: 'missing-config' };
    }
    const data = this.readJson(file);
    if (!data || typeof data !== 'object' || !data.settings || typeof data.settings !== 'object') {
      return { name: 'connect-delay-revert', skipped: true, reason: 'bad-structure' };
    }

    // 还原该字段时优先恢复最早一份配置备份中的原始值；没有备份才退回“删除覆盖值”。
    let originalFound = false;
    let originalHasField = false;
    let originalValue;
    for (const backupEntry of this.listBackups(path.basename(file))) {
      try {
        const backupData = this.readJson(backupEntry.file);
        if (backupData && typeof backupData === 'object' && backupData.settings && typeof backupData.settings === 'object') {
          originalFound = true;
          if (Object.prototype.hasOwnProperty.call(backupData.settings, 'preActionConnectDelaySec')) {
            const candidate = backupData.settings.preActionConnectDelaySec;
            if (Number.isInteger(candidate) && candidate >= 0 && candidate <= 60) {
              originalHasField = true;
              originalValue = candidate;
            }
          }
          break;
        }
      } catch (_) {
        // 跳过损坏备份，继续寻找最早的有效配置
      }
    }
    if (!originalFound) {
      this.log.info('没有找到原始 MXU 配置备份，跳过连接前等待还原（不改动现有值）');
      return { name: 'connect-delay-revert', skipped: true, reason: 'no-backup' };
    }
    const currentHasField = Object.prototype.hasOwnProperty.call(data.settings, 'preActionConnectDelaySec');
    const currentValue = data.settings.preActionConnectDelaySec;
    if (currentHasField === originalHasField && (!originalHasField || currentValue === originalValue)) {
      this.log.info('MXU 连接前等待已是备份中的原始状态，无需恢复');
      return { name: 'connect-delay-revert', skipped: true, reason: 'already-original' };
    }
    const backup = this.backupFile(file);
    try {
      if (originalHasField) data.settings.preActionConnectDelaySec = originalValue;
      else delete data.settings.preActionConnectDelaySec;
      this.writeJson(file, data);
    } catch (err) {
      try {
        fs.copyFileSync(backup, file);
      } catch (_) {
        // 恢复失败时保留原始异常
      }
      throw err;
    }
    if (originalHasField) {
      this.log.info(`已将 MXU 连接前等待恢复为原备份中的 ${originalValue} 秒（需重启 MXU 生效）`);
    } else {
      this.log.info('已移除 MXU 连接前等待覆盖值，恢复默认 5 秒（需重启 MXU 生效）');
    }
    return { name: 'connect-delay-revert', patched: true };
  }

  isLocalHotkeyPatchedByUs() {
    const file = this.getHotkeyConfigFile();
    if (!file) return false;
    let current;
    try {
      current = this.readJson(file);
    } catch (_) {
      return false;
    }
    if (!(current.settings && current.settings.hotkeys && current.settings.hotkeys.globalEnabled === false)) {
      return false;
    }
    // 工具写入的“仅前台”初始形状只有 globalEnabled:false 一个键。
    // 若当前还有 screenshot 等其它键（可能是用户/MXU 后来写入的原生配置），
    // 不能仅凭“某个备份缺少 hotkeys”就认定整个快捷键是本工具改的，否则还原会误删原生设置。
    const currentHotkeysToolShape = Object.keys(current.settings.hotkeys).length === 1;
    const backups = this.listBackups(path.basename(file)).slice().reverse();
    for (const backup of backups) {
      try {
        const data = this.readJson(backup.file);
        if (!data || typeof data !== 'object') continue;
        const hadSettings = !!(data.settings && typeof data.settings === 'object' && !Array.isArray(data.settings));
        const hotkeys = hadSettings ? data.settings.hotkeys : null;
        const hadHotkeys = !!(hotkeys && typeof hotkeys === 'object' && !Array.isArray(hotkeys));
        if (hadHotkeys) {
          if (hotkeys.globalEnabled !== false) return true;
        } else if (currentHotkeysToolShape) {
          // 原始配置可能完全没有 settings/hotkeys；仅当当前仍是工具创建的单一键形状时才归因本工具。
          return true;
        }
      } catch (_) {
        // 跳过损坏备份
      }
    }
    return false;
  }

  restoreOriginalInterfaceVersionForFullRestore() {
    const file = this.resolveInterfaceFile();
    if (!file) {
      this.log.warn('未找到 interface.json，跳过版本状态还原');
      return { name: 'interface-revert', skipped: true, reason: 'missing' };
    }
    const current = this.readJson(file);
    const rawMeta = this.readVersionMeta();
    const meta = this.getValidVersionMeta(current);
    const sourceParsed = meta ? parseVersionForStatus(meta.sourceVersion) : null;
    if (rawMeta && (!meta || rawMeta.currentVersion !== current.version)) {
      this.log.warn('检测到 interface.json 在版本状态切换后被 MaaEnd 官方更新，跳过版本回退以保留新版内容（或版本被外部修改）');
      return { name: 'interface-revert', skipped: true, reason: 'official-interface-updated' };
    }
    if (
      meta &&
      meta.currentVersion === current.version &&
      sourceParsed &&
      sourceParsed.base &&
      meta.sourceVersion !== current.version
    ) {
      this.backupFile(file);
      const oldVersion = current.version;
      current.version = meta.sourceVersion;
      this.writeJson(file, current);
      this.log.info(`已恢复初始版本状态: ${oldVersion} -> ${meta.sourceVersion}`);
      return { name: 'interface-revert', patched: true };
    }
    return this.revertInterface();
  }

  cleanupRestoreArtifacts(options = {}) {
    let changed = false;
    const taskDir = this.getTasksDir();
    for (const fileName of [LAUNCH_TASK_FILE, LEGACY_TASK_FILE]) {
      const file = path.join(taskDir, fileName);
      if (fs.existsSync(file)) {
        try {
          fs.unlinkSync(file);
          changed = true;
        } catch (_) {
          // 清理失败由后续状态提示
        }
      }
    }

    const { file: interfaceFile } = this.getInterfaceData();
    if (interfaceFile) {
      changed =
        this.removeInterfaceImports([
          'tasks/MaaEndPatcherLaunchTasks.json',
          'tasks/MaaEndPatcherLegacyCrafting.json',
        ]) || changed;
    }

    const base = this.getBaseDir();
    const resourceDirs = [
      ...new Set([
        this.getResourceDir(),
        path.join(base, 'resource'),
        path.join(this.root, 'resource'),
        path.join(this.root, 'assets', 'resource'),
      ]),
    ];
    for (const dir of resourceDirs) {
      for (const relative of [
        LAUNCH_HELPER_FILE,
        LAUNCH_HELPER_VBS,
        path.join('pipeline', LAUNCH_PIPELINE_FILE),
        path.join('pipeline', LEGACY_PIPELINE_FILE),
      ]) {
        const file = path.join(dir, relative);
        if (fs.existsSync(file)) {
          try {
            fs.unlinkSync(file);
            changed = true;
          } catch (_) {
            // 清理失败由后续状态提示
          }
        }
      }
    }
    const adbDirs = [
      ...new Set([
        path.join(base, 'resource_adb'),
        path.join(this.root, 'resource_adb'),
        path.join(this.root, 'assets', 'resource_adb'),
      ]),
    ];
    for (const dir of adbDirs) {
      const file = path.join(dir, 'pipeline', LEGACY_ADB_PIPELINE_FILE);
      if (fs.existsSync(file)) {
        try {
          fs.unlinkSync(file);
          changed = true;
        } catch (_) {
          // 清理失败由后续状态提示
        }
      }
    }

    // 极端情况下（上一次撤销中途失败等）清理遗留的自有节点前缀；不会动 MaaEnd 原生节点。
    for (const nodeFile of [this.getNodesFile(), this.getAdbNodesFile()].filter(Boolean)) {
      try {
        const data = this.readJson(nodeFile);
        let nodeChanged = false;
        for (const key of Object.keys(data)) {
          if (key.startsWith('MaaEndPatcherLaunch') || key.startsWith('MaaEndPatcherLegacy')) {
            delete data[key];
            nodeChanged = true;
          }
        }
        if (nodeChanged) {
          this.backupFile(nodeFile);
          this.writeJson(nodeFile, data);
          changed = true;
        }
      } catch (_) {
        // 结构异常时不强行修改
      }
    }

    // 还原时同时移除本工具补充的任务文案键，保留 MaaEnd 自带语言文件内容。
    try {
      this.removeLocaleKeys('launch');
      this.removeLocaleKeys('legacy');
    } catch (_) {
      // 语言文件缺失/损坏不应阻止补丁还原
    }

    const metaFile = this.getVersionMetaFile();
    // 若本次版本还原失败（例如 interface.json 只读/被占用），保留版本元数据，
    // 这样修复权限后重试 --restore-all 仍能恢复到最初版本；成功或确认官方已更新时才清理。
    if (!options.keepVersionMeta && fs.existsSync(metaFile)) {
      try {
        fs.unlinkSync(metaFile);
      } catch (_) {
        // 元数据清理失败不影响补丁撤销
      }
    }
    return changed;
  }

  restoreAllPatches() {
    const results = [];
    const run = (name, fn) => {
      try {
        const result = fn();
        if (Array.isArray(result)) results.push(...result);
        else if (result) results.push(result);
      } catch (err) {
        results.push({ name, failed: true, reason: err && err.message ? err.message : String(err) });
      }
    };

    // 顺序很重要：先移除启动/制作补丁，再让传送补丁的“补丁后结构”校验能匹配回原始状态。
    run('launch-order-revert', () => this.revertLaunchOrder());
    run('legacy-crafting-revert', () => this.revertLegacyCrafting());
    run('teleport-revert', () => this.revertTeleport());
    run('zipline-always-revert', () => this.revertZiplineAlways());
    run('connect-delay-revert', () => this.revertConnectDelay());
    if (this.isLocalHotkeyPatchedByUs()) {
      run('local-hotkey-revert', () => this.revertLocalHotkey());
    } else {
      results.push({ name: 'local-hotkey-revert', skipped: true, reason: 'not-patched-by-tool' });
    }
    run('interface-revert', () => this.restoreOriginalInterfaceVersionForFullRestore());
    const interfaceRevertFailed = results.some((r) => r.name === 'interface-revert' && r.failed);

    try {
      this.cleanupRestoreArtifacts({ keepVersionMeta: interfaceRevertFailed });
    } catch (err) {
      results.push({
        name: 'restore-cleanup',
        failed: true,
        reason: err && err.message ? err.message : String(err),
      });
    }

    const failed = results.filter((r) => r.failed);
    if (failed.length > 0) {
      this.log.error(
        '一键还原存在失败项:',
        failed.map((r) => `${r.name}: ${r.reason || '未知错误'}`).join('；')
      );
      return {
        name: 'restore-all',
        failed: true,
        reason: failed.map((r) => `${r.name}: ${r.reason || '未知错误'}`).join('；'),
        details: results,
      };
    }
    const patched = results.some((r) => r.patched || r.patched > 0);
    if (patched) {
      this.log.info('已一键撤销本工具补丁并清理生成文件（保留 MaaEnd 自身更新与备份目录）');
    } else {
      this.log.info('没有需要还原的本工具补丁（备份目录保留）');
    }
    return {
      name: 'restore-all',
      patched,
      skipped: !patched,
      reason: patched ? undefined : 'already-clean',
      details: results,
    };
  }

  revertInterface() {
    const file = this.resolveInterfaceFile();
    if (!file) {
      this.log.warn('未找到 interface.json，无法撤销自动更新补丁');
      return { name: 'interface-revert', skipped: true, reason: 'missing' };
    }
    const current = this.readJson(file);
    if (!isAutoUpdateDisabled(current)) {
      this.log.info('自动更新当前未被补丁禁用，跳过 interface 撤销');
      return { name: 'interface-revert', skipped: true, reason: 'not-patched' };
    }
    const rawMeta = this.readVersionMeta();
    const versionMeta = this.getValidVersionMeta(current);
    if (rawMeta && rawMeta.currentVersion && rawMeta.currentVersion !== current.version) {
      this.log.warn('检测到 interface.json 版本已被 MaaEnd 官方更新或外部修改，跳过自动更新补丁撤销以保留新版内容');
      return { name: 'interface-revert', skipped: true, reason: 'official-interface-updated' };
    }

    // 不能恢复整份备份：其它补丁（旧版制作兼容、任务链启动）也会向 interface.json 追加 import。
    // 回退时优先取最早的“尚未被禁用自动更新”的备份（最接近原始版本），保留其它修改。
    const backups = this.listBackups(path.basename(file));
    let originalVersion = null;
    const currentStatus = getVersionStatus(current.version);
    const sameBaseMeta =
      versionMeta &&
      versionMeta.sourceVersion &&
      currentStatus === 'debug' &&
      (versionMeta.baseVersion === (parseVersionForStatus(current.version) || {}).base ||
        versionMeta.sourceVersion === current.version);
    if (
      versionMeta &&
      versionMeta.sourceVersion &&
      (versionMeta.currentVersion === current.version ||
        versionMeta.sourceVersion === current.version ||
        sameBaseMeta)
    ) {
      originalVersion = versionMeta.sourceVersion;
    } else {
      const currentBase = (parseVersionForStatus(current.version) || {}).base || '';
      let earliestOtherBase = null;
      for (const backup of backups) {
        try {
          const data = this.readJson(backup.file);
          if (data.version && !isAutoUpdateDisabled(data)) {
            if (!currentBase) {
              originalVersion = data.version;
              break;
            }
            const backupBase = (parseVersionForStatus(data.version) || {}).base || '';
            if (backupBase === currentBase) {
              originalVersion = data.version;
              break;
            }
            if (!earliestOtherBase) earliestOtherBase = data.version;
          }
        } catch (_) {
          // 跳过损坏备份，继续找更新的有效备份
        }
      }
      // 与 update-check 的调试版兜底一致：优先最早的同 base 备份；没有同 base 时回到当前基版本，
      // 避免 meta 损坏/丢失时把很久以前其它 base 的备份当成原始版本而错误降级。
      if (!originalVersion && currentBase) originalVersion = `v${currentBase}`;
      if (!originalVersion) originalVersion = earliestOtherBase;
    }
    if (!originalVersion) {
      this.log.warn('没有找到可用的 interface.json 原始版本备份，无法撤销自动更新补丁');
      return { name: 'interface-revert', skipped: true, reason: 'no-backup' };
    }
    this.backupFile(file);
    current.version = originalVersion;
    this.writeJson(file, current);
    this.log.info(`已撤销自动更新补丁（version 恢复为 ${originalVersion}，保留其它任务导入）`);
    return { name: 'interface-revert', patched: true };
  }

  revertTeleport() {
    const results = [];

    const itemFile = path.join(this.getTasksDir(), 'ItemTransfer.json');
    if (fs.existsSync(itemFile)) {
      const currentItem = this.readJson(itemFile);
      const currentTask = Array.isArray(currentItem.task) ? currentItem.task[0] : null;
      const currentLooksPatched = !!(
        (currentTask && Array.isArray(currentTask.option) && currentTask.option.includes('AutoTeleport')) ||
        (currentItem.option && currentItem.option.AutoTeleport)
      );
      if (!currentLooksPatched) {
        this.log.info('tasks/ItemTransfer.json 已是原始状态（未发现 AutoTeleport 补丁），无需还原');
        results.push({ name: 'itemtransfer-revert', skipped: true, reason: 'already-clean' });
      } else {
      let matchingBackup = null;
      for (const backup of this.listBackups('ItemTransfer.json').slice().reverse()) {
        try {
          const backupData = this.readJson(backup.file);
          // 与当前文件内容完全相同的备份可能是补丁态副本（例如失败还原前刚创建的备份）；
          // 它不能作为原始备份，否则会“还原”回补丁态并误报成功。
          if (deepEqualJson(backupData, currentItem)) continue;
          const expected = simulateTeleportItemPatch(backupData);
          if (expected && deepEqualJson(expected, currentItem)) {
            matchingBackup = backup;
            break;
          }
        } catch (_) {
          // 跳过损坏或结构不匹配的旧备份
        }
      }
      if (matchingBackup) {
        // 当前文件仍与本工具补丁后的结构一致，才是安全还原；若 MaaEnd 已更新文件结构则不动它。
        this.backupFile(itemFile);
        fs.copyFileSync(matchingBackup.file, itemFile);
        this.log.info('已撤销库存转移 AutoTeleport 补丁（还原 tasks/ItemTransfer.json）');
        results.push({ name: 'itemtransfer-revert', patched: true });
      } else {
        this.log.warn(
          'tasks/ItemTransfer.json 已不是本工具补丁后的状态（可能已被 MaaEnd 更新），为避免覆盖新版内容跳过还原'
        );
        results.push({ name: 'itemtransfer-revert', skipped: true, reason: 'not-patched-or-updated' });
      }
      }
    } else {
      results.push({ name: 'itemtransfer-revert', skipped: true, reason: 'no-backup-or-missing' });
    }

    const nodeFile = this.getNodesFile();
    if (!nodeFile) {
      results.push({ name: 'nodes-revert', skipped: true, reason: 'missing' });
      return results;
    }
    try {
      const data = this.readJson(nodeFile);
      const next = data.ItemTransfer && data.ItemTransfer.next;
      const nextList = Array.isArray(next) ? next : typeof next === 'string' ? [next] : [];
      const hasBackpackBranch = nextList.includes('ItemTransferInBackpack');
      // 只有当前节点文件仍与本工具某次补丁后的结构一致时才移除分支；
      // 若 MaaEnd 已更新 pipeline（含原生分支或其它新字段），不动当前文件。
      let isStillOurPatch = false;
      if (hasBackpackBranch) {
        for (const backup of this.listBackups(path.basename(nodeFile)).slice().reverse()) {
          try {
            const expected = simulateTeleportNodesPatch(this.readJson(backup.file));
            if (expected && deepEqualJson(expected, data)) {
              isStillOurPatch = true;
              break;
            }
          } catch (_) {
            // 跳过损坏备份
          }
        }
      }
      let changed = false;
      if (isStillOurPatch && Array.isArray(next)) {
        const startIdx = next.indexOf('ItemTransferStart');
        if (startIdx >= 0 && next[startIdx + 1] === 'ItemTransferInBackpack') {
          next.splice(startIdx + 1, 1);
          changed = true;
        }
      }
      if (changed) {
        this.backupFile(nodeFile);
        this.writeJson(nodeFile, data);
        this.log.info('已撤销 Pipeline 补丁（从 ItemTransfer.next 移除新增的 ItemTransferInBackpack 分支）');
        results.push({ name: 'nodes-revert', patched: true });
      } else if (!hasBackpackBranch) {
        this.log.info('Pipeline 中不存在 ItemTransferInBackpack 分支，已是原始状态，无需还原');
        results.push({ name: 'nodes-revert', skipped: true, reason: 'already-clean' });
      } else {
        results.push({ name: 'nodes-revert', skipped: true, reason: 'not-patched-or-missing' });
      }
    } catch (err) {
      results.push({ name: 'nodes-revert', failed: true, reason: err.message });
    }

    return results;
  }

  getHotkeyConfigFile() {
    const base = this.getBaseDir();
    const candidates = [
      path.join(this.root, 'config', 'mxu-MaaEnd.json'),
      path.join(base, 'config', 'mxu-MaaEnd.json'),
      path.join(this.root, 'config', 'mxu.json'),
      path.join(base, 'config', 'mxu.json'),
    ];
    return candidates.find((p) => fs.existsSync(p)) || null;
  }

  patchLocalHotkey() {
    const file = this.getHotkeyConfigFile();
    if (!file) {
      this.log.warn('未找到 MaaEnd 配置文件（config/mxu-MaaEnd.json），跳过快捷键补丁');
      return { name: 'local-hotkey', skipped: true, reason: 'missing-config' };
    }
    const data = this.readJson(file);
    if (!data.settings) data.settings = {};
    if (!data.settings.hotkeys) {
      // 不硬编码默认快捷键，只创建空对象并关闭全局快捷键
      data.settings.hotkeys = {};
    }
    if (data.settings.hotkeys.globalEnabled === false) {
      this.log.info('快捷键已设为仅 MaaEnd 前台生效，跳过');
      return { name: 'local-hotkey', skipped: true, reason: 'already-patched' };
    }
    this.backupFile(file);
    data.settings.hotkeys.globalEnabled = false;
    this.writeJson(file, data);
    this.log.info('已将快捷键改为仅 MaaEnd 前台生效（关闭全局快捷键）');
    return { name: 'local-hotkey', patched: true };
  }

  revertLocalHotkey() {
    const file = this.getHotkeyConfigFile();
    if (!file) {
      this.log.warn('未找到 MaaEnd 配置文件，无法撤销快捷键补丁');
      return { name: 'local-hotkey-revert', skipped: true, reason: 'missing-config' };
    }
    const data = this.readJson(file);
    if (!data.settings || !data.settings.hotkeys || data.settings.hotkeys.globalEnabled !== false) {
      this.log.info('快捷键当前不是仅 MaaEnd 前台模式，跳过');
      return { name: 'local-hotkey-revert', skipped: true, reason: 'not-patched' };
    }

    // 先查找原始备份（globalEnabled 不为 false，或原始配置本来没有 settings/hotkeys），再备份当前文件；
    // 否则刚创建的备份会包含已补丁状态，被误当作原始配置恢复，导致撤销实际无效。
    const backups = this.listBackups(path.basename(file)).slice().reverse();
    let originalState = null;
    for (const backup of backups) {
      try {
        const backupData = this.readJson(backup.file);
        if (!backupData || typeof backupData !== 'object') continue;
        const hadSettings = !!(backupData.settings && typeof backupData.settings === 'object' && !Array.isArray(backupData.settings));
        const hotkeys = hadSettings ? backupData.settings.hotkeys : null;
        const hadHotkeys = !!(hotkeys && typeof hotkeys === 'object' && !Array.isArray(hotkeys));
        if (hadHotkeys && hotkeys.globalEnabled === false) continue; // 本工具写入的补丁态备份，不能当原始
        originalState = { hadSettings, hadHotkeys, hotkeys: hadHotkeys ? hotkeys : null };
        break;
      } catch (err) {
        this.log.warn('读取快捷键备份失败，继续查找更早备份:', err.message);
      }
    }

    this.backupFile(file);
    if (originalState && originalState.hadHotkeys) {
      data.settings.hotkeys = originalState.hotkeys;
      this.writeJson(file, data);
      this.log.info('已从备份恢复原始快捷键设置');
    } else if (originalState) {
      // 原始配置没有 hotkeys（或整个 settings）：只撤销本工具添加/修改的字段，保留其它用户配置。
      if (Object.keys(data.settings.hotkeys).length <= 1) {
        delete data.settings.hotkeys;
        if (!originalState.hadSettings && Object.keys(data.settings).length === 0) delete data.settings;
        this.writeJson(file, data);
        this.log.info('已撤销快捷键补丁（原始配置没有 hotkeys，已移除本工具写入的快捷键字段）');
      } else {
        // 当前 hotkeys 还包含 screenshot 等其它键，不能整体删除；只恢复全局开关并保留其它设置。
        data.settings.hotkeys.globalEnabled = true;
        this.writeJson(file, data);
        this.log.info('原始配置没有 hotkeys 但当前含其它快捷键设置，已恢复全局快捷键并保留其它键');
      }
    } else {
      data.settings.hotkeys.globalEnabled = true;
      this.writeJson(file, data);
      this.log.info('未找到包含原始快捷键配置的备份，已恢复全局快捷键');
    }
    return { name: 'local-hotkey-revert', patched: true };
  }

  patchLegacyCrafting() {
    if (this.isNativeLegacySupported()) {
      this.log.info('当前 MaaEnd 已原生包含旧版简易制作与批量简易制作，跳过旧版制作兼容补丁');
      return { name: 'legacy-crafting', skipped: true, reason: 'already-supported' };
    }
    const { file: interfaceFile } = this.getInterfaceData();
    if (!interfaceFile) {
      this.log.warn('未找到 interface.json，跳过旧版制作兼容补丁');
      return { name: 'legacy-crafting', skipped: true, reason: 'missing-interface' };
    }
    const nodesFile = this.getNodesFile();
    const pipelineDir = path.join(this.getResourceDir(), 'pipeline');
    if (!nodesFile && !fs.existsSync(pipelineDir)) {
      this.log.warn('未找到可用的 resource/pipeline，跳过旧版制作兼容补丁');
      return { name: 'legacy-crafting', skipped: true, reason: 'missing-pipeline' };
    }

    const currentCraftingTask = this.getCurrentCraftingTask();
    const controllers = currentCraftingTask && currentCraftingTask.controller;
    const group = currentCraftingTask && currentCraftingTask.group;
    const availableNodes = this.collectAvailablePipelineNodes();
    const hasInCrafting = availableNodes.has('InCrafting');
    const modernRewardFlow = availableNodes.has('SceneNoticeRewardsConfirmWithAnchor');

    const localeResult = this.ensureLocaleKeys('legacy');
    const useLocaleKeys = localeResult.ok === true;
    const tasksData = buildLegacyTasks(controllers, group, useLocaleKeys);
    const nodes = {
      ...buildLegacyCraftingNodes({ modernRewardFlow }),
      ...buildLegacyBatchNodes({ hasInCrafting, modernRewardFlow }),
    };
    const adbOverrides = buildLegacyBatchAdbOverrides();
    const taskFile = path.join(this.getTasksDir(), LEGACY_TASK_FILE);
    const importPath = normalizeImportPath(path.relative(path.dirname(interfaceFile), taskFile));

    const nodeInstall = this.installPipelineNodes(nodes, LEGACY_PIPELINE_FILE);
    if (!nodeInstall.ok) {
      this.log.warn('未能写入旧版制作 Pipeline，跳过旧版制作兼容补丁');
      return { name: 'legacy-crafting', skipped: true, reason: nodeInstall.reason || 'pipeline-write-failed' };
    }
    let changed = nodeInstall.changed || localeResult.changed;
    changed = this.writeFileIfChanged(taskFile, writeJsonText(taskFile, tasksData)) || changed;
    changed = this.ensureInterfaceImports([importPath]) || changed;

    let adbChanged = false;
    let adbKeys = [];
    if (hasInCrafting) {
      adbKeys = Object.keys(adbOverrides);
      const adbInstall = this.installAdbOverrides(adbOverrides, LEGACY_ADB_PIPELINE_FILE);
      adbChanged = !!adbInstall.changed;
      changed = changed || adbChanged;
    }

    if (!changed) {
      this.log.info('旧版简易制作与批量简易制作已存在且为最新，跳过');
      return { name: 'legacy-crafting', skipped: true, reason: 'already-patched' };
    }
    this.log.info('已恢复旧版通用简易制作与批量简易制作任务（新版 Crafting 保持不变，可同时使用）');
    return { name: 'legacy-crafting', patched: true, mode: nodeInstall.mode, adbKeys };
  }

  revertLegacyCrafting() {
    const { file: interfaceFile } = this.getInterfaceData();
    if (!interfaceFile) {
      this.log.warn('未找到 interface.json，跳过旧版制作兼容撤销');
      return { name: 'legacy-crafting-revert', skipped: true, reason: 'missing-interface' };
    }
    const taskFile = path.join(this.getTasksDir(), LEGACY_TASK_FILE);
    const importPath = normalizeImportPath(path.relative(path.dirname(interfaceFile), taskFile));
    let changed = this.removeInterfaceImports([importPath]);
    if (fs.existsSync(taskFile)) {
      fs.unlinkSync(taskFile);
      changed = true;
    }
    const nodeNames = [
      ...Object.keys(buildLegacyCraftingNodes({ modernRewardFlow: true })),
      ...Object.keys(buildLegacyCraftingNodes({ modernRewardFlow: false })),
      ...Object.keys(buildLegacyBatchNodes({ hasInCrafting: true, modernRewardFlow: true })),
      ...Object.keys(buildLegacyBatchNodes({ hasInCrafting: true, modernRewardFlow: false })),
      ...Object.keys(buildLegacyBatchNodes({ hasInCrafting: false, modernRewardFlow: true })),
      ...Object.keys(buildLegacyBatchNodes({ hasInCrafting: false, modernRewardFlow: false })),
    ];
    const uniqueNodeNames = [...new Set(nodeNames)];
    changed = this.removePipelineNodes(uniqueNodeNames, LEGACY_PIPELINE_FILE) || changed;
    changed =
      this.removeAdbOverrides(Object.keys(buildLegacyBatchAdbOverrides()), LEGACY_ADB_PIPELINE_FILE) || changed;
    changed = this.removeLocaleKeys('legacy') || changed;
    if (!changed) {
      this.log.info('未发现旧版制作兼容补丁，跳过');
      return { name: 'legacy-crafting-revert', skipped: true, reason: 'not-patched' };
    }
    this.log.info('已撤销旧版制作兼容补丁（移除旧版任务导入与相关节点，新版 Crafting 不受影响）');
    return { name: 'legacy-crafting-revert', patched: true };
  }

  getLaunchPretaskInfo() {
    const tasksDir = this.getTasksDir();
    const pcFile = path.join(tasksDir, 'pretasks', 'LaunchGamePC.json');
    const cloudFile = path.join(tasksDir, 'pretasks', 'LaunchCloudWeb.json');
    let pcAvailable = false;
    let cloudAvailable = false;
    let regions = DEFAULT_PC_REGIONS.slice();
    let defaultRegion = 'CN';
    if (fs.existsSync(pcFile)) {
      try {
        const data = this.readJson(pcFile);
        if (data.pretask) {
          pcAvailable = true;
          const def = data.option && data.option.LaunchGamePCRegion;
          if (def && Array.isArray(def.cases) && def.cases.length > 0) {
            regions = normalizeRegions(def.cases);
            if (def.default_case) defaultRegion = def.default_case;
          }
        }
      } catch (err) {
        this.log.warn('读取 LaunchGamePC 预任务定义失败:', err.message);
      }
    }
    if (fs.existsSync(cloudFile)) {
      try {
        const data = this.readJson(cloudFile);
        if (data.pretask) cloudAvailable = true;
      } catch (err) {
        this.log.warn('读取 LaunchCloudWeb 预任务定义失败:', err.message);
      }
    }
    return { pcAvailable, cloudAvailable, regions, defaultRegion };
  }

  patchLaunchOrder() {
    const { file: interfaceFile, data: interfaceData } = this.getInterfaceData();
    if (!interfaceFile || !interfaceData) {
      this.log.warn('未找到 interface.json，跳过任务链启动补丁');
      return { name: 'launch-order', skipped: true, reason: 'missing-interface' };
    }
    const info = this.getLaunchPretaskInfo();
    if (!info.pcAvailable && !info.cloudAvailable) {
      this.log.warn('当前 MaaEnd 未找到 LaunchGamePC / LaunchCloudWeb 预任务，跳过任务链启动补丁（可能版本过旧）');
      return { name: 'launch-order', skipped: true, reason: 'unsupported-version' };
    }
    const nodesFile = this.getNodesFile();
    const pipelineDir = path.join(this.getResourceDir(), 'pipeline');
    if (!nodesFile && !fs.existsSync(pipelineDir)) {
      this.log.warn('未找到可用的 resource/pipeline，跳过任务链启动补丁');
      return { name: 'launch-order', skipped: true, reason: 'missing-pipeline' };
    }

    const controllers = Array.isArray(interfaceData.controller) ? interfaceData.controller : [];
    const pcController = controllers.find((c) => c && c.name === 'Win32-Front');
    const cloudController = controllers.find((c) => c && c.name === 'CloudWeb');
    const pcAvailable = info.pcAvailable && !!pcController;
    const cloudAvailable = info.cloudAvailable && !!cloudController;
    if (!pcAvailable && !cloudAvailable) {
      this.log.warn('interface.json 缺少 Win32-Front / CloudWeb 控制器，跳过任务链启动补丁');
      return { name: 'launch-order', skipped: true, reason: 'missing-controller' };
    }
    const nodes = buildLaunchNodes({
      pcAvailable,
      cloudAvailable,
      regions: info.regions,
      defaultRegion: info.defaultRegion,
      pcController,
      cloudController,
    });
    // 只有全部已配置界面语言都能成功补充文案时才使用翻译键，否则回退内置中文，避免出现原始键名。
    const localeResult = this.ensureLocaleKeys('launch');
    const useLocaleKeys = localeResult.ok === true;
    const tasksData = buildLaunchTasks({ pcAvailable, cloudAvailable, useLocaleKeys });
    if (pcAvailable) {
      tasksData.option = {
        [LAUNCH_REGION_OPTION]: buildLaunchRegionOption(info.regions, info.defaultRegion, useLocaleKeys),
      };
    }
    const resourceDir = this.getResourceDir();
    const taskFile = path.join(this.getTasksDir(), LAUNCH_TASK_FILE);
    const helperFile = path.join(resourceDir, LAUNCH_HELPER_FILE);
    const helperVbsFile = path.join(resourceDir, LAUNCH_HELPER_VBS);
    const importPath = normalizeImportPath(path.relative(path.dirname(interfaceFile), taskFile));

    const nodeInstall = this.installPipelineNodes(nodes, LAUNCH_PIPELINE_FILE);
    if (!nodeInstall.ok) {
      this.log.warn('未能写入任务链启动 Pipeline，跳过任务链启动补丁');
      return { name: 'launch-order', skipped: true, reason: nodeInstall.reason || 'pipeline-write-failed' };
    }
    let changed = nodeInstall.changed || localeResult.changed;
    changed = this.writeFileIfChanged(taskFile, writeJsonText(taskFile, tasksData)) || changed;
    changed = this.writeFileIfChanged(helperFile, '\uFEFF' + buildLaunchHelperScript()) || changed;
    changed = this.writeFileIfChanged(helperVbsFile, buildLaunchHelperVbs()) || changed;
    changed = this.ensureInterfaceImports([importPath]) || changed;

    if (!changed) {
      this.log.info('任务链启动任务已存在且为最新，跳过');
      return { name: 'launch-order', skipped: true, reason: 'already-patched' };
    }
    this.log.info('已添加可放在任务链任意位置的启动游戏任务（原置顶预任务保留用于首次连接控制器）');
    return { name: 'launch-order', patched: true, mode: nodeInstall.mode };
  }

  revertLaunchOrder() {
    const { file: interfaceFile } = this.getInterfaceData();
    if (!interfaceFile) {
      this.log.warn('未找到 interface.json，跳过任务链启动撤销');
      return { name: 'launch-order-revert', skipped: true, reason: 'missing-interface' };
    }
    const taskFile = path.join(this.getTasksDir(), LAUNCH_TASK_FILE);
    const helperFile = path.join(this.getResourceDir(), LAUNCH_HELPER_FILE);
    const helperVbsFile = path.join(this.getResourceDir(), LAUNCH_HELPER_VBS);
    const importPath = normalizeImportPath(path.relative(path.dirname(interfaceFile), taskFile));
    let changed = this.removeInterfaceImports([importPath]);
    for (const file of [taskFile, helperFile, helperVbsFile]) {
      if (fs.existsSync(file)) {
        fs.unlinkSync(file);
        changed = true;
      }
    }
    const nodeNames = Object.keys(buildLaunchNodes({ pcAvailable: true, cloudAvailable: true }));
    changed = this.removePipelineNodes(nodeNames, LAUNCH_PIPELINE_FILE) || changed;
    changed = this.removeLocaleKeys('launch') || changed;
    if (!changed) {
      this.log.info('未发现任务链启动补丁，跳过');
      return { name: 'launch-order-revert', skipped: true, reason: 'not-patched' };
    }
    this.log.info('已撤销任务链启动补丁（原置顶预任务保持不变）');
    return { name: 'launch-order-revert', patched: true };
  }
}

// ---------------------------------------------------------------------------
// CLI
// ---------------------------------------------------------------------------

function parseArgs(argv) {
  // 帮助优先：只要出现帮助别名，就忽略其它参数/冲突并打印用法（避免 --help 组合误报错）。
  if (Array.isArray(argv) && argv.some((item) => ['--help', '-h', '/?'].includes(String(item)))) {
    return {
      root: DEFAULT_ROOT,
      flags: new Set(),
      versionStatus: null,
      connectDelay: null,
      restoreAll: false,
      help: true,
    };
  }
  let rootArg = null;
  const flags = [];
  let help = false;
  let versionStatus = null;
  let connectDelay = null;
  for (let index = 0; index < argv.length; index++) {
    const arg = String(argv[index]);
    if (arg === '--help' || arg === '-h' || arg === '/?') {
      help = true;
      continue;
    }
    if (arg === '--version-status') {
      if (index + 1 >= argv.length) throw new Error('--version-status 缺少状态值');
      versionStatus = normalizeVersionStatus(argv[++index]);
      continue;
    }
    if (arg.startsWith('--version-status=')) {
      versionStatus = normalizeVersionStatus(arg.slice('--version-status='.length));
      continue;
    }
    if (arg === '--connect-delay') {
      if (index + 1 >= argv.length) throw new Error('--connect-delay 缺少秒数');
      connectDelay = normalizeConnectDelay(argv[++index]);
      continue;
    }
    if (arg.startsWith('--connect-delay=')) {
      connectDelay = normalizeConnectDelay(arg.slice('--connect-delay='.length));
      continue;
    }
    if (arg.startsWith('--')) {
      const name = arg.slice(2).toLowerCase();
      if (!KNOWN_FLAGS.has(name)) throw new Error(`未知参数: ${arg}`);
      flags.push(name);
      continue;
    }
    if (arg.startsWith('-') && arg !== '-') throw new Error(`未知参数: ${arg}`);
    if (rootArg !== null) throw new Error(`只能指定一个 MaaEnd 目录，多余参数: ${arg}`);
    rootArg = arg;
  }
  if (versionStatus && (flags.includes('auto-update') || flags.includes('all'))) {
    throw new Error('--version-status 不能与 --auto-update 或 --all 同时使用');
  }
  if (connectDelay !== null && flags.includes('revert-connect-delay')) {
    throw new Error('不能同时设置和撤销连接前等待（--connect-delay / --revert-connect-delay）');
  }
  if (flags.includes('restore-all')) {
    const otherFlags = flags.filter((flag) => flag !== 'restore-all');
    if (otherFlags.length > 0 || versionStatus !== null || connectDelay !== null) {
      throw new Error('--restore-all 不能与其它功能参数同时使用');
    }
  }
  return {
    root: rootArg !== null ? path.resolve(rootArg) : DEFAULT_ROOT,
    flags: new Set(flags),
    versionStatus,
    connectDelay,
    restoreAll: flags.includes('restore-all'),
    help,
  };
}

function printUsage(logger = log) {
  logger.info(
    [
      '用法: runtime\\node.exe maaend-patcher.js [MaaEnd安装目录] [功能参数...]',
      '帮助: --help / -h / /?',
      '应用: --auto-update  --teleport  --local-hotkey  --launch-order  --legacy-crafting  --zipline-always  --unblock-files  --all',
      '版本状态: --version-status <stable|beta|debug>（正式版/公测版/调试版），不能与 --auto-update 同用',
      '隐藏设置: --connect-delay <0-60>（MXU 连接前稳定等待秒数，默认 5；5 会移除覆盖值）',
      '一键还原: --restore-all（撤销本工具全部补丁并清理生成文件，保留 MaaEnd 自身更新与备份；不能与其它功能参数同时使用）',
      '撤销: --revert-auto-update  --revert-teleport  --revert-local-hotkey  --revert-launch-order  --revert-legacy-crafting  --revert-zipline-always  --revert-connect-delay',
      '不带功能参数时默认应用 auto-update、teleport、launch-order、legacy-crafting，并清除 Windows 下载来源阻止标记（local-hotkey 需显式指定）。',
      '仅解除 Windows 文件阻止标记可单独运行: runtime\\node.exe maaend-patcher.js [MaaEnd安装目录] --unblock-files',
    ].join('\n')
  );
}

function safeInvoke(fn, fallbackName, logger) {
  try {
    return fn();
  } catch (err) {
    logger.error(`[${fallbackName}] 执行失败: ${err && err.message ? err.message : err}`);
    return { name: fallbackName, failed: true, reason: err && err.message ? err.message : String(err) };
  }
}

function runCli(argv, options = {}) {
  const logger = options.logger || log;
  let parsed;
  try {
    parsed = parseArgs(argv);
  } catch (err) {
    logger.error(err.message);
    printUsage(logger);
    return 1;
  }
  if (parsed.help) {
    printUsage(logger);
    return 0;
  }

  const flags = parsed.flags;
  const applyRequested =
    Boolean(parsed.versionStatus) ||
    parsed.connectDelay !== null ||
    [...flags].some((f) => APPLY_FEATURE_FLAGS.includes(f));
  const revertRequested = [...flags].some((f) => REVERT_FEATURE_FLAGS.includes(f));
  const wantAll = flags.has('all');
  const applyByFlag = {
    'auto-update': wantAll || flags.has('auto-update'),
    teleport: wantAll || flags.has('teleport'),
    'local-hotkey': wantAll || flags.has('local-hotkey'),
    'launch-order': wantAll || flags.has('launch-order'),
    'legacy-crafting': wantAll || flags.has('legacy-crafting'),
    'zipline-always': wantAll || flags.has('zipline-always'),
    'unblock-files': wantAll || flags.has('unblock-files'),
  };
  if (!applyRequested && !revertRequested) {
    // 无功能参数：默认应用建议补丁（local-hotkey 仍需显式启用）。
    applyByFlag['auto-update'] = true;
    applyByFlag.teleport = true;
    applyByFlag['launch-order'] = true;
    applyByFlag['legacy-crafting'] = true;
    applyByFlag['unblock-files'] = true;
  }
  if (parsed.versionStatus) applyByFlag['auto-update'] = false;
  const revertByFlag = {
    'revert-auto-update': 'auto-update',
    'revert-teleport': 'teleport',
    'revert-local-hotkey': 'local-hotkey',
    'revert-launch-order': 'launch-order',
    'revert-legacy-crafting': 'legacy-crafting',
    'revert-zipline-always': 'zipline-always',
    'revert-connect-delay': 'connect-delay',
  };
  const revertedFeatures = new Set();
  for (const [flag, feature] of Object.entries(revertByFlag)) {
    if (!flags.has(flag)) continue;
    if (applyByFlag[feature]) {
      logger.error(`不能同时应用和撤销同一功能（${feature}）。`);
      return 1;
    }
    revertedFeatures.add(feature);
  }

  const root = parsed.root;
  logger.info('MaaEnd 外置补丁工具');
  logger.info('目标目录:', root);
  if (!fs.existsSync(root) || !fs.statSync(root).isDirectory()) {
    logger.error('目录不存在:', root);
    return 1;
  }

  const patcher = new Patcher(root, { logger });

  const results = [];
  const appendResult = (result) => {
    if (Array.isArray(result)) results.push(...result);
    else results.push(result);
  };

  // GUI 同步时可能一次传入“应用某几项 + 撤销另几项”，逐项执行并保留全部结果。
  if (revertRequested) {
    const tasks = [
      ['revert-auto-update', 'interface-revert', () => patcher.revertInterface()],
      ['revert-teleport', 'teleport-revert', () => patcher.revertTeleport()],
      ['revert-local-hotkey', 'local-hotkey-revert', () => patcher.revertLocalHotkey()],
      ['revert-launch-order', 'launch-order-revert', () => patcher.revertLaunchOrder()],
      ['revert-legacy-crafting', 'legacy-crafting-revert', () => patcher.revertLegacyCrafting()],
      ['revert-zipline-always', 'zipline-always-revert', () => patcher.revertZiplineAlways()],
      ['revert-connect-delay', 'connect-delay-revert', () => patcher.revertConnectDelay()],
    ];
    for (const [flag, fallback, fn] of tasks) {
      if (!flags.has(flag)) continue;
      appendResult(safeInvoke(fn, fallback, logger));
    }

    logger.info('---- 撤销结果 ----');
    for (const r of results) {
      if (r.failed) {
        logger.info(`[失败] ${r.name} (${r.reason || '未知错误'})`);
      } else if (r.patched || r.patched > 0) {
        logger.info(`[已撤销] ${r.name}`);
      } else {
        logger.info(`[跳过] ${r.name} (${r.reason || '无需修改'})`);
      }
    }
  }

  const applyResults = [];
  const apply = (fallback, fn) => applyResults.push(safeInvoke(fn, fallback, logger));
  if (parsed.restoreAll) {
    apply('restore-all', () => patcher.restoreAllPatches());
  } else {
  if (applyByFlag['unblock-files']) {
    apply('unblock-files', () => {
      // 同时清理补丁工具自身目录（含内置 runtime、GUI 内部文件、使用说明等），
      // 避免工具位于独立目录时，其自身文件仍被 Windows 标记为来自网络。
      const targets = [path.resolve(root)];
      const toolRoot = path.resolve(options.toolRoot || __dirname);
      if (!targets.some((dir) => dir.toLowerCase() === toolRoot.toLowerCase())) {
        targets.push(toolRoot);
      }
      const stats = { checked: 0, removed: 0, failed: 0, failures: [] };
      for (const dir of targets) {
        const part = unblockZoneIdentifiers(dir, { logger });
        stats.checked += part.checked;
        stats.removed += part.removed;
        stats.failed += part.failed;
        stats.failures.push(...part.failures);
      }
      if (stats.failed > 0) {
        logger.warn(
          `有 ${stats.failed} 个文件的 Windows 下载来源阻止标记无法清除，例如：${
            stats.failures[0] ? `${stats.failures[0].path}（${stats.failures[0].error}）` : '未知路径'
          }`
        );
        return {
          name: 'unblock-files',
          failed: true,
          reason: `failed to unblock ${stats.failed} file(s)`,
        };
      }
      return {
        name: 'unblock-files',
        patched: stats.removed > 0,
        skipped: stats.removed === 0,
        reason: stats.removed === 0 ? 'no-zone-identifier' : undefined,
        removed: stats.removed,
      };
    });
  }
  if (parsed.versionStatus) {
    apply('version-status', () => patcher.switchVersionStatus(parsed.versionStatus));
  } else if (applyByFlag['auto-update']) {
    apply('interface', () => patcher.patchInterface());
  }
  if (applyByFlag.teleport) {
    apply('itemtransfer', () => patcher.patchItemTransfer());
    apply('nodes', () => patcher.patchNodes());
  }
  if (applyByFlag['launch-order']) apply('launch-order', () => patcher.patchLaunchOrder());
  if (applyByFlag['legacy-crafting']) apply('legacy-crafting', () => patcher.patchLegacyCrafting());
  if (applyByFlag['zipline-always']) apply('zipline-always', () => patcher.patchZiplineAlways());
  if (parsed.connectDelay !== null) {
    apply('connect-delay', () => patcher.patchConnectDelay(parsed.connectDelay));
  }
  if (applyByFlag['local-hotkey']) apply('local-hotkey', () => patcher.patchLocalHotkey());
  }

  if (applyResults.length > 0) {
    logger.info('---- 补丁结果 ----');
    for (const r of applyResults) {
      if (r.failed) {
        logger.info(`[失败] ${r.name} (${r.reason || '未知错误'})`);
      } else if (r.patched || r.patched > 0) {
        logger.info(`${parsed.restoreAll ? '[已还原]' : '[已应用]'} ${r.name}`);
      } else {
        logger.info(`[跳过] ${r.name} (${r.reason || '无需修改'})`);
      }
    }
  }

  const allResults = [...results, ...applyResults];
  const patched = applyResults.filter((r) => r.patched);
  const failed = allResults.filter((r) => r.failed);
  if (failed.length > 0) {
    logger.error('存在失败的操作，请根据上方提示处理。');
    return 1;
  }
  if (revertRequested && !applyRequested) return 0;
  if (patched.length > 0 || revertRequested) {
    logger.info(
      parsed.restoreAll
        ? '一键还原完成。'
        : '补丁应用完成。如果之后 MaaEnd 更新覆盖了这些文件，请重新运行本工具。'
    );
  } else {
    logger.info('所选补丁均已是最新状态，无需修改。');
  }
  return 0;
}

if (require.main === module) {
  process.exitCode = runCli(process.argv.slice(2));
}

module.exports = {
  // 核心类与 CLI
  Patcher,
  runCli,
  parseArgs,
  // 基础解析/读写
  parseJsonc,
  getInterfaceOfficialFingerprint,
  readJsonText,
  writeJsonText,
  unblockZoneIdentifiers,
  isAutoUpdateDisabled,
  getPreReleaseNumber,
  getVersionStatus,
  normalizeVersionStatus,
  // 制作相关生成器
  buildLegacyCraftingNodes,
  buildLegacyBatchNodes,
  buildLegacyBatchAdbOverrides,
  buildLegacyTasks,
  // 启动相关生成器
  buildLaunchNodes,
  buildLaunchRegionOption,
  buildLaunchTasks,
  buildLaunchHelperScript,
  buildLaunchHelperVbs,
  launchPcArgs,
  launchCloudArgs,
  normalizeRegions,
  // 常量
  AUTO_TELEPORT_OPTION,
  LEGACY_TASK_FILE,
  LEGACY_PIPELINE_FILE,
  LEGACY_ADB_PIPELINE_FILE,
  LEGACY_CRAFT_PREFIX,
  LEGACY_BATCH_PREFIX,
  LEGACY_CRAFT_TASK_NAME,
  LEGACY_BATCH_TASK_NAME,
  LAUNCH_TASK_FILE,
  LAUNCH_PIPELINE_FILE,
  LAUNCH_HELPER_FILE,
  LAUNCH_HELPER_VBS,
  LAUNCH_PC_PREFIX,
  LAUNCH_CLOUD_PREFIX,
  LAUNCH_REGION_OPTION,
  KNOWN_FLAGS,
};
