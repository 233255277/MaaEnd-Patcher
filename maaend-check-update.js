#!/usr/bin/env node
/**
 * MaaEnd 外置检查更新工具
 *
 * 用途：
 *   当 interface.json 被补丁成调试版本（-custom）后，MXU 会隐藏内置的“检查更新”区域。
 *   本工具优先使用 GitHub Releases API（免费）检查 MaaEnd 是否有新版本，
 *   从而在保持自动更新被禁用的同时，仍然可以手动检测更新。
 *
 * 说明：
 *   - GitHub Releases API 无需付费/CDK；
 *   - 如果 GitHub 不可用，会回退到 MirrorChyan API（该 API 需要 CDK 才能拿到下载链接）。
 *
 * 用法：
 *   runtime\node.exe maaend-check-update.js [MaaEnd安装目录] [stable|beta]
 * 不传目录时使用脚本所在目录；频道不传时根据原始版本自动选择。
 */
'use strict';

const fs = require('fs');
const path = require('path');

const ROOT = __dirname;

const GITHUB_API = 'https://api.github.com/repos/MaaEnd/MaaEnd/releases?per_page=30';
const MIRRORCHYAN_API_BASES = [
  'https://mirrorchyan.com/api/resources',
  'https://mirrorchyan.net/api/resources',
];

function formatError(err) {
  if (!err) return '未知错误';
  const message = err.message ? err.message : String(err);
  const cause = err.cause;
  if (cause && typeof cause === 'object') {
    const detail = [cause.code, cause.message].filter(Boolean).join(' ');
    if (detail && !message.includes(detail)) return `${message}（${detail}）`;
  }
  return message;
}

function readJson(file) {
  try {
    // 部分编辑器会在 UTF-8 文件开头写入 BOM，JSON.parse 不接受它。
    const text = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
    return JSON.parse(text);
  } catch (err) {
    throw new Error(`无法读取或解析 ${file}: ${err.message}`);
  }
}

function getVersionFromData(data) {
  if (!data || typeof data !== 'object' || Array.isArray(data)) return null;
  const raw = data.version;
  if (typeof raw !== 'string' && typeof raw !== 'number') return null;
  const version = String(raw).trim();
  return version || null;
}

function readInterfaceMetadata(root) {
  const candidates = [
    path.join(root, 'interface.json'),
    path.join(root, 'assets', 'interface.json'),
  ];
  for (const file of candidates) {
    try {
      const data = readJson(file);
      if (data && typeof data === 'object' && !Array.isArray(data)) return data;
    } catch (_) {
      // 尝试下一个候选路径
    }
  }
  return {};
}

function validateSource(value) {
  if (value === undefined || value === null) return 'auto';
  const raw = String(value).trim().toLowerCase();
  if (!raw || raw === 'auto') return 'auto';
  if (raw === 'mirrorchyan' || raw === 'mirror-chyan') return 'mirror';
  if (raw === 'github' || raw === 'official' || raw === 'mirror') return raw;
  throw new Error(`无效的更新方式 "${value}"：仅支持 auto、github、official、mirror`);
}

function redactSecret(text, secret) {
  const message = String(text === undefined || text === null ? '' : text);
  const value = String(secret || '');
  if (!value) return message;
  return message.split(value).join('***');
}

function describeMirrorChyanError(code, msg, cdk) {
  const messages = {
    1001: '请求参数不正确',
    7001: 'CDK 已过期，请更换或续费 CDK',
    7002: 'CDK 错误，请检查输入的 CDK',
    7003: 'CDK 今日下载次数已达上限，请明日再试或使用其他下载方式',
    7004: 'CDK 类型与当前资源不匹配，请使用适用于 MaaEnd 的 CDK',
    7005: 'CDK 已被封禁，请联系 Mirror酱用户售后',
    8001: '当前平台或更新通道暂无可用资源',
    8002: '系统参数错误（os）',
    8003: '架构参数错误（arch）',
    8004: '更新通道参数错误（channel）',
  };
  const codeNumeric = Number(code);
  let message = Object.prototype.hasOwnProperty.call(messages, codeNumeric)
    ? messages[codeNumeric]
    : 'Mirror酱返回错误';
  const safeServerMessage = redactSecret(String(msg || '').trim(), cdk);
  if (safeServerMessage) {
    message += `（code=${codeNumeric}，${safeServerMessage}）`;
  } else {
    message += `（code=${codeNumeric}）`;
  }
  return message;
}

function normalizeNumericString(value) {
  return String(value).replace(/^0+(?=\d)/, '');
}

// 按数值比较非负整数字符串，避免 Number 精度丢失，也不受前导零影响。
function compareNumericStrings(a, b) {
  const na = normalizeNumericString(a);
  const nb = normalizeNumericString(b);
  if (na.length !== nb.length) return na.length < nb.length ? -1 : 1;
  if (na === nb) return 0;
  return na < nb ? -1 : 1;
}

function getOriginalVersion(root = ROOT) {
  const baseDir = path.resolve(root);
  const backupDir = path.join(baseDir, 'cache', 'maaend-patcher-backup');
  const versionMetaFile = path.join(baseDir, 'cache', 'maaend-patcher-version.json');

  // 读取当前 interface.json 版本，供版本状态切换记录校验使用。
  let currentInterfaceVersion = '';
  for (const intfFile of [
    path.join(baseDir, 'interface.json'),
    path.join(baseDir, 'assets', 'interface.json'),
  ]) {
    try {
      const version = getVersionFromData(readJson(intfFile));
      if (version) {
        currentInterfaceVersion = version;
        break;
      }
    } catch (_) {
      // 尝试下一个候选路径
    }
  }

  // 版本状态切换（正式版/公测版/调试版）会记录来源版本；
  // 调试版（-custom）下用它还原原始版本，其它状态直接以当前版本为准。
  try {
    const meta = readJson(versionMetaFile);
    if (
      meta &&
      (meta.currentVersion === currentInterfaceVersion ||
        meta.sourceVersion === currentInterfaceVersion)
    ) {
      const normalized = currentInterfaceVersion.replace(/^v/i, '');
      const match = /^\d+\.\d+\.\d+-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)$/.exec(normalized);
      const isPreview =
        normalized === 'DEBUG_VERSION' ||
        (match &&
          !match[1]
            .split('.')
            .some((tag) => tag.toLowerCase() === 'beta' || tag.toLowerCase() === 'rc'));
      if (!isPreview) return currentInterfaceVersion;
      if (typeof meta.sourceVersion === 'string' && meta.sourceVersion.trim()) {
        return meta.sourceVersion.trim();
      }
    }
  } catch (_) {
    // 没有记录或记录损坏时继续走备份扫描
  }

  let files = [];
  try {
    files = fs.readdirSync(backupDir);
  } catch (_) {
    // 没有备份目录或目录不可读时，回退到 interface.json。
  }

  const backups = files
    .map((name) => {
      const match = /^(\d+)-interface\.json$/.exec(name);
      return match ? { name, timestamp: match[1] } : null;
    })
    .filter(Boolean)
    .sort((a, b) => {
      // 时间戳是数字，不能按文件名字典序排（例如 999 会排在 1000 后面）。
      const byTimestamp = compareNumericStrings(b.timestamp, a.timestamp);
      if (byTimestamp !== 0) return byTimestamp;
      return a.name < b.name ? -1 : a.name > b.name ? 1 : 0;
    });

  let patchedBackupFallback = null;
  for (const backup of backups) {
    try {
      const version = getVersionFromData(readJson(path.join(backupDir, backup.name)));
      if (!version) continue;
      // 旧版/异常情况下可能产生“已改成 -custom 之后”的 interface 备份；
      // 它们不是原始版本，继续向前找，只有实在没有时才退回去掉后缀的版本。
      const isPatchedVersion = /-custom\.\d+$/i.test(version) || version === 'DEBUG_VERSION';
      if (isPatchedVersion) {
        if (!patchedBackupFallback && /-custom\.\d+$/i.test(version)) {
          patchedBackupFallback = version.replace(/-custom\.\d+$/i, '');
        }
        continue;
      }
      return version;
    } catch (_) {
      // 损坏的备份不会阻断继续查找更早的有效备份。
    }
  }

  // 发布布局在根目录；源码/部分整合包在 assets/interface.json，两者都尝试。
  const intfCandidates = [
    path.join(baseDir, 'interface.json'),
    path.join(baseDir, 'assets', 'interface.json'),
  ];
  for (const intfFile of intfCandidates) {
    try {
      const version = getVersionFromData(readJson(intfFile));
      if (!version) continue;
      const cleaned = version.replace(/-custom\.\d+$/, '');
      if (cleaned) return cleaned;
    } catch (_) {
      // 尝试下一个候选路径
    }
  }
  return patchedBackupFallback || null;
}

const SEMVER_RE =
  /^[vV]?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$/;

function compareVersions(a, b) {
  const parse = (value) => {
    const text = String(value);
    const match = SEMVER_RE.exec(text);
    // 必须整串匹配；JS 的 $ 可匹配末尾换行前，额外核对长度。
    if (!match || match[0].length !== text.length) return null;
    return {
      core: [match[1], match[2], match[3]],
      pre: match[4] ? match[4].split('.') : [],
    };
  };

  const pa = parse(a);
  const pb = parse(b);
  // 非标准版本号无法解析时视为相同，避免误判更新。
  if (!pa || !pb) return 0;

  for (let i = 0; i < 3; i++) {
    const compared = compareNumericStrings(pa.core[i], pb.core[i]);
    if (compared !== 0) return compared;
  }

  if (pa.pre.length === 0 && pb.pre.length === 0) return 0;
  if (pa.pre.length === 0) return 1;
  if (pb.pre.length === 0) return -1;

  const commonLength = Math.min(pa.pre.length, pb.pre.length);
  for (let i = 0; i < commonLength; i++) {
    const x = pa.pre[i];
    const y = pb.pre[i];
    if (x === y) continue;

    const xIsNumeric = /^\d+$/.test(x);
    const yIsNumeric = /^\d+$/.test(y);
    if (xIsNumeric && yIsNumeric) {
      const compared = compareNumericStrings(x, y);
      if (compared !== 0) return compared;
      continue;
    }
    if (xIsNumeric) return -1;
    if (yIsNumeric) return 1;
    return x < y ? -1 : 1;
  }

  // 所有公共标识均相同：标识更少的一方优先级更低（beta < beta.1）。
  if (pa.pre.length === pb.pre.length) return 0;
  return pa.pre.length < pb.pre.length ? -1 : 1;
}

function findWindowsAsset(assets) {
  if (!Array.isArray(assets)) return null;
  const isWindowsName = (name) =>
    /(?:^|[^a-z0-9])win(?:dows?)?(?:32|64)?(?=[^a-z0-9]|$)/i.test(name);
  const isX64Name = (name) =>
    /(?:^|[^a-z0-9])(?:x64|x86[_-]?64|amd64)(?=[^a-z0-9]|$)/i.test(name);
  const isArchiveName = (name) => /\.(?:zip|7z|exe)$/i.test(name);

  const candidates = assets.filter((asset) => {
    if (!asset || typeof asset !== 'object') return false;
    const name = String(asset.name || '');
    return isWindowsName(name) && isX64Name(name) && isArchiveName(name);
  });
  if (candidates.length === 0) return null;
  // 优先 zip；没有 zip 时保持发布接口给出的顺序。
  const zip = candidates.find((asset) => /\.zip$/i.test(String(asset.name || '')));
  return zip || candidates[0];
}

async function checkWithGitHub(current, channel) {
  let resp;
  try {
    resp = await fetch(GITHUB_API, {
      headers: {
        'User-Agent': 'MaaEnd-Patcher',
        Accept: 'application/vnd.github+json',
      },
      signal: AbortSignal.timeout(20000),
    });
  } catch (err) {
    throw new Error(`GitHub API 请求失败：${formatError(err)}`);
  }
  if (!resp.ok) {
    if (resp.status === 403) {
      throw new Error('GitHub API 调用频率超限（403），请稍后再试');
    }
    throw new Error(`GitHub API HTTP ${resp.status}`);
  }
  let releases;
  try {
    releases = await resp.json();
  } catch (err) {
    throw new Error(`GitHub API 返回的 JSON 无效：${formatError(err)}`);
  }
  if (!Array.isArray(releases) || releases.length === 0) {
    throw new Error('GitHub 上没有可用 release');
  }

  const pickNewest = (list) =>
    list.reduce((best, item) => {
      if (!best) return item;
      return compareVersions(item.tag_name, best.tag_name) > 0 ? item : best;
    }, null);
  const validReleases = releases.filter(
    (r) => r && !r.draft && typeof r.tag_name === 'string' && SEMVER_RE.test(r.tag_name)
  );
  let release = null;
  if (channel === 'beta') {
    // 公测频道取“最新发布”，包括正式版（与 MirrorChyan 的 beta 频道一致）：
    // 正式版发布后，不应继续把更旧的 beta 当成最新版。
    release = pickNewest(validReleases) || releases.find((r) => r.prerelease === true) || releases[0];
  } else {
    release =
      pickNewest(validReleases.filter((r) => r.prerelease !== true)) ||
      releases.find((r) => r.prerelease === false) ||
      releases[0];
  }

  const latest = String(release.tag_name || '');
  const asset = findWindowsAsset(release.assets);
  return {
    latest,
    releaseNote: release.body || '',
    downloadUrl: asset ? asset.browser_download_url : '',
    fileSize: asset ? asset.size : 0,
    updateType: 'full',
    downloadSource: 'github',
  };
}

async function checkWithOfficialSite(current, channel) {
  let resp;
  try {
    resp = await fetch('https://maaend.com/', {
      headers: { 'User-Agent': 'Mozilla/5.0' },
      signal: AbortSignal.timeout(15000),
    });
  } catch (err) {
    throw new Error(`官网请求失败：${formatError(err)}`);
  }
  if (!resp.ok) {
    throw new Error(`官网 HTTP ${resp.status}`);
  }
  let html;
  try {
    html = await resp.text();
  } catch (err) {
    throw new Error(`读取官网响应失败：${formatError(err)}`);
  }
  // 尝试从官网页面中提取版本号，要求附近有版本/下载/发布等上下文，避免误匹配
  const versionPattern = /v?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?/g;
  let latest = '';
  for (const match of html.matchAll(versionPattern)) {
    const start = Math.max(0, match.index - 60);
    const end = Math.min(html.length, match.index + match[0].length + 60);
    const ctx = html.slice(start, end);
    if (/version|latest|下载|release|MaaEnd/i.test(ctx)) {
      latest = match[0].startsWith('v') ? match[0] : `v${match[0]}`;
      break;
    }
  }
  if (!latest) {
    throw new Error('官网页面未找到版本号');
  }
  return {
    latest,
    releaseNote: '',
    downloadUrl: 'https://maaend.com/',
    fileSize: 0,
    updateType: 'full',
    downloadSource: 'official-site',
  };
}

async function checkWithMirrorChyan(current, channel, cdk = '', rid = 'MaaEnd') {
  const params = new URLSearchParams({
    current_version: current,
    user_agent: 'MXU',
    channel,
    os: 'windows',
    arch: 'amd64',
    // 按 Mirror酱文档始终传入 cdk：未填写时为空值（cdk=），仍可检查版本；
    // 填写有效 CDK 后，有新版本时响应会同时返回带时效的下载链接。
    cdk: cdk || '',
  });

  let data = null;
  let lastError = null;

  for (const base of MIRRORCHYAN_API_BASES) {
    const url = `${base}/${encodeURIComponent(rid)}/latest?${params.toString()}`;
    let resp;
    try {
      resp = await fetch(url, {
        headers: { 'User-Agent': 'MXU' },
        signal: AbortSignal.timeout(15000),
      });
    } catch (err) {
      lastError = new Error(`MirrorChyan 请求失败（${base}）：${formatError(err)}`);
      continue;
    }
    let json = null;
    let jsonError = null;
    try {
      json = await resp.json();
    } catch (err) {
      jsonError = err;
    }
    // 官方文档要求 HTTP 非 2xx 时也尝试解析 JSON 业务错误码；只有 2xx 且 code=0 才接受。
    if (resp.ok && json && json.code === 0) {
      if (!json.data || typeof json.data.version_name !== 'string' || !json.data.version_name.trim()) {
        lastError = new Error(`MirrorChyan 返回数据缺少 version_name（${base}）`);
        continue;
      }
      data = json;
      break;
    }
    if (json && typeof json.code === 'number' && json.code !== 0) {
      // CDK 等业务错误不是域名故障，换备用域名重试没有意义，直接给出脱敏后的明确提示。
      throw new Error(
        `MirrorChyan API 错误（${base}）：${describeMirrorChyanError(json.code, json.msg, cdk)}`
      );
    }
    if (!resp.ok) {
      lastError = new Error(`MirrorChyan HTTP ${resp.status}（${base}）`);
      continue;
    }
    if (jsonError) {
      lastError = new Error(`MirrorChyan 返回的 JSON 无效（${base}）：${formatError(jsonError)}`);
      continue;
    }
    lastError = new Error(
      `MirrorChyan API 错误（${base}）：code=${json && json.code}, msg=${redactSecret(
        json && json.msg,
        cdk
      )}`
    );
  }

  if (!data) {
    throw lastError || new Error('MirrorChyan API 不可用');
  }

  return {
    latest: (data.data && data.data.version_name) || '',
    releaseNote: (data.data && data.data.release_note) || '',
    downloadUrl: (data.data && data.data.url) || '',
    fileSize: (data.data && data.data.filesize) || 0,
    updateType: (data.data && data.data.update_type) || 'full',
    downloadSource: 'mirrorchyan',
    errorCode: 0,
    errorMessage: '',
  };
}

function validateChannel(value) {
  if (value === undefined || value === null) return null;
  const channel = String(value).trim().toLowerCase();
  if (!channel) return null;
  if (channel === 'stable' || channel === 'beta') return channel;
  throw new Error(`无效的更新频道 "${value}"：仅支持 stable 或 beta（留空则自动选择）`);
}

function parseArgs(argv = process.argv.slice(2), defaultRoot = ROOT) {
  if (!Array.isArray(argv)) throw new TypeError('argv 必须是字符串数组');
  const args = argv.map((arg) => String(arg));
  const positionals = [];
  let sourceValue = 'auto';
  let cdkValue = null;
  let cdkSpecified = false;

  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === '--source' || arg === '--cdk') {
      if (i + 1 >= args.length) throw new Error(`${arg} 缺少参数值`);
      const value = args[++i];
      if (arg === '--source') sourceValue = value;
      else {
        cdkValue = value;
        cdkSpecified = true;
      }
      continue;
    }
    if (arg.startsWith('--source=')) {
      sourceValue = arg.slice('--source='.length);
      continue;
    }
    if (arg.startsWith('--cdk=')) {
      cdkValue = arg.slice('--cdk='.length);
      cdkSpecified = true;
      continue;
    }
    if (arg.startsWith('-') && arg !== '-') {
      throw new Error(`未知参数：${arg}`);
    }
    positionals.push(arg);
  }

  if (positionals.length > 2) {
    throw new Error(
      '参数过多：用法为 runtime\\node.exe maaend-check-update.js [MaaEnd安装目录] [stable|beta] [--source auto|github|official|mirror] [--cdk <CDK>]'
    );
  }
  const rootArg = positionals[0];
  const root = rootArg ? path.resolve(rootArg) : path.resolve(defaultRoot);
  const channel = validateChannel(positionals[1]);
  const source = validateSource(sourceValue);
  let cdk = cdkSpecified ? String(cdkValue || '').trim() : '';
  if (!cdkSpecified && process.env.MIRRORCHYAN_CDK) {
    cdk = String(process.env.MIRRORCHYAN_CDK).trim();
  }
  cdk = cdk || '';

  if (source === 'mirror' && !cdk) {
    throw new Error(
      'Mirror酱检查方式需要提供 CDK：请使用 --cdk、环境变量 MIRRORCHYAN_CDK，或在 GUI 的 CDK 输入框填写。'
    );
  }

  const result = { root, channel };
  if (source !== 'auto') result.source = source;
  if (cdk) result.cdk = cdk;
  return result;
}

function ensureRootDirectory(root) {
  let stat;
  try {
    stat = fs.statSync(root);
  } catch (err) {
    throw new Error(`MaaEnd 安装目录不存在或无法访问：${root}（${formatError(err)}）`);
  }
  if (!stat.isDirectory()) {
    throw new Error(`MaaEnd 安装目录不是文件夹：${root}`);
  }
}

async function checkUpdate(root, channelArg, options = {}) {
  ensureRootDirectory(root);
  const current = getOriginalVersion(root);
  if (!current) {
    throw new Error(
      `无法确定 MaaEnd 原始版本号：${root} 下缺少有效的 interface.json，且 cache/maaend-patcher-backup 中没有包含 version 的有效备份`
    );
  }

  const channel = channelArg || (/beta|rc/i.test(current) ? 'beta' : 'stable');
  const source = validateSource(options.source);
  const cdk = String(options.cdk || '').trim();
  if (source === 'mirror' && !cdk) {
    throw new Error(
      'Mirror酱检查方式需要提供 CDK：请使用 --cdk、环境变量 MIRRORCHYAN_CDK，或在 GUI 的 CDK 输入框填写。'
    );
  }
  const metadata = readInterfaceMetadata(root);
  const rawRid = metadata.mirrorchyan_rid;
  const rid =
    typeof rawRid === 'string' && /^[A-Za-z0-9_.-]+$/.test(rawRid.trim())
      ? rawRid.trim()
      : 'MaaEnd';

  let info = null;
  let usedFallback = null;

  if (source === 'mirror') {
    info = await checkWithMirrorChyan(current, channel, cdk, rid);
    usedFallback = 'mirrorchyan';
  } else if (source === 'github') {
    info = await checkWithGitHub(current, channel);
  } else if (source === 'official') {
    info = await checkWithOfficialSite(current, channel);
    usedFallback = 'official-site';
  } else {
    // 自动方式：GitHub → MaaEnd 官网 → MirrorChyan（有 CDK 时一并带上）
    try {
      info = await checkWithGitHub(current, channel);
    } catch (githubErr) {
      // 其次尝试 MaaEnd 官网（若页面能解析出版本号）
      try {
        info = await checkWithOfficialSite(current, channel);
        usedFallback = 'official-site';
      } catch (siteErr) {
        // 最后回退 MirrorChyan；未填写 CDK 时仍可查版本，但通常没有下载链接。
        try {
          info = await checkWithMirrorChyan(current, channel, cdk, rid);
          usedFallback = 'mirrorchyan';
        } catch (mirrorErr) {
          throw new Error(
            `GitHub 不可用（${githubErr.message}），官网不可用（${siteErr.message}），MirrorChyan 也不可用（${mirrorErr.message}）`
          );
        }
      }
    }
  }

  const hasUpdate = info.latest ? compareVersions(info.latest, current) > 0 : false;

  const notes = {
    'official-site':
      source === 'official'
        ? '已通过 MaaEnd 官网获取版本号'
        : 'GitHub 不可用，已从 MaaEnd 官网获取版本号',
    mirrorchyan:
      source === 'mirror'
        ? '已通过 MirrorChyan API 与用户提供的 CDK 检查更新'
        : cdk
          ? 'GitHub 与官网均不可用，已回退到 MirrorChyan API（使用用户提供的 CDK）'
          : 'GitHub 与官网均不可用，已回退到 MirrorChyan API（下载链接可能需要 CDK）',
  };

  return {
    current,
    latest: info.latest,
    hasUpdate,
    channel,
    releaseNote: info.releaseNote || '',
    downloadUrl: info.downloadUrl || '',
    fileSize: info.fileSize || 0,
    updateType: info.updateType || 'full',
    downloadSource: info.downloadSource || usedFallback || 'github',
    errorCode: info.errorCode || 0,
    errorMessage: info.errorMessage || '',
    note: notes[usedFallback] || '',
  };
}

async function main(argv = process.argv.slice(2)) {
  const { root, channel, source = 'auto', cdk = '' } = parseArgs(argv);
  const result = await checkUpdate(root, channel, { source, cdk });
  // 成功时 stdout 只能出现这一份 JSON，GUI 会直接 ConvertFrom-Json。
  console.log(JSON.stringify(result, null, 2));
}

if (require.main === module) {
  main().catch((err) => {
    console.error(`检查更新失败：${formatError(err)}`);
    process.exitCode = 1;
  });
}

module.exports = {
  compareVersions,
  getOriginalVersion,
  findWindowsAsset,
  parseArgs,
  validateChannel,
};
