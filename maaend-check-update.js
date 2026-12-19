#!/usr/bin/env node
/**
 * MaaEnd 外置检查更新工具
 *
 * 用途：
 *   当 interface.json 被补丁成调试版本（-custom）后，MXU 会隐藏内置的“检查更新”区域。
 *   本工具提供独立的手动更新检查：自动（GitHub → MaaEnd 官网 → MirrorChyan）、
 *   GitHub、MaaEnd 官网、MirrorChyan（CDK）四种方式。
 *
 * 说明：
 *   - GitHub Releases API 无需付费/CDK；
 *   - 官网页面只提供版本号，不区分 stable/beta 频道；
 *   - 回退到 MirrorChyan 时必填 CDK 仅对显式 mirror 方式生效，自动方式未填 CDK 仍可查询版本；
 *   - CDK 只在内存与本次请求中使用，不在输出或日志中泄露。
 *
 * 用法：
 *   runtime\node.exe maaend-check-update.js [MaaEnd安装目录] [stable|beta]
 * 不传目录时使用脚本所在目录；频道不传时默认 stable（正式版）；不再提供“自动频道”。
 */
'use strict';

const fs = require('fs');
const path = require('path');
const { parseJsonc, getInterfaceOfficialFingerprint } = require('./maaend-patcher.js');

const ROOT = __dirname;

const GITHUB_API = 'https://api.github.com/repos/MaaEnd/MaaEnd/releases?per_page=100';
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
    // 与补丁核心一致，兼容 BOM、JSONC 注释和尾随逗号。
    const text = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
    return parseJsonc(text);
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
  const variants = new Set([value]);
  try {
    variants.add(encodeURIComponent(value));
    variants.add(encodeURIComponent(value).replace(/%20/g, '+'));
  } catch (_) {
    // 无法编码时只替换原文
  }
  let result = message;
  for (const variant of variants) {
    if (variant) result = result.split(variant).join('***');
  }
  return result;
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

const CUSTOM_SUFFIX_RE = /-custom\.\d+$/i;

function parseVersionCore(value) {
  const text = String(value || '').trim();
  const match = SEMVER_RE.exec(text);
  if (!match || match[0].length !== text.length) return null;
  return {
    base: `${match[1]}.${match[2]}.${match[3]}`,
    prerelease: match[4] || '',
  };
}

// 与 MXU / 补丁核心一致：只有正式版以及 beta/rc 官方预发布版属于可自动更新的版本。
function isUpdateableVersion(value) {
  const text = String(value || '').trim();
  if (text === 'DEBUG_VERSION') return false;
  const parsed = parseVersionCore(text);
  if (!parsed) return false;
  if (!parsed.prerelease) return true;
  return parsed.prerelease
    .split('.')
    .some((tag) => tag.toLowerCase() === 'beta' || tag.toLowerCase() === 'rc');
}

function getOriginalVersion(root = ROOT) {
  const baseDir = path.resolve(root);
  const backupDir = path.join(baseDir, 'cache', 'maaend-patcher-backup');
  const versionMetaFile = path.join(baseDir, 'cache', 'maaend-patcher-version.json');

  // 读取当前 interface.json 版本。
  let currentInterfaceVersion = '';
  let currentInterfaceData = null;
  for (const intfFile of [
    path.join(baseDir, 'interface.json'),
    path.join(baseDir, 'assets', 'interface.json'),
  ]) {
    try {
      const data = readJson(intfFile);
      const version = getVersionFromData(data);
      if (version) {
        currentInterfaceVersion = version;
        currentInterfaceData = data;
        break;
      }
    } catch (_) {
      // 尝试下一个候选路径
    }
  }

  const currentParsed = parseVersionCore(currentInterfaceVersion);
  const currentHasCustomSuffix = CUSTOM_SUFFIX_RE.test(currentInterfaceVersion);
  const currentIsDebug =
    currentInterfaceVersion === 'DEBUG_VERSION' ||
    currentHasCustomSuffix ||
    (currentParsed ? !isUpdateableVersion(currentInterfaceVersion) : false);

  // 官方发布的 preview/alpha/nightly 等非 beta/rc 预发布版：当前版本就是官方版本，
  // 不能因为 MXU 不自动更新就回退成旧的 beta/备份版本。
  if (
    currentParsed &&
    !currentHasCustomSuffix &&
    currentInterfaceVersion !== 'DEBUG_VERSION' &&
    !isUpdateableVersion(currentInterfaceVersion)
  ) {
    return currentInterfaceVersion;
  }

  // 当前已是正式版或公测版/rc 时，interface.json 就是可靠来源。
  // 旧备份只在当前版本被改成调试后缀（或当前版本不可用）时才用于还原。
  if (currentInterfaceVersion && currentParsed && !currentIsDebug) {
    return currentInterfaceVersion;
  }

  // 版本状态切换记录优先：既支持当前=-custom.N 的记录命中，也支持
  // 旧版 --auto-update 未同步更新 currentVersion 时按同 base 的 sourceVersion 还原。
  let metaFingerprintInvalid = false;
  try {
    let meta = readJson(versionMetaFile);
    if (
      meta &&
      typeof meta.officialFingerprint === 'string' &&
      meta.officialFingerprint &&
      currentInterfaceData
    ) {
      const currentFingerprint = getInterfaceOfficialFingerprint(currentInterfaceData);
      if (!currentFingerprint || currentFingerprint !== meta.officialFingerprint) {
        meta = null;
        metaFingerprintInvalid = true;
      }
    }
    if (meta && typeof meta.sourceVersion === 'string' && meta.sourceVersion.trim()) {
      const source = meta.sourceVersion.trim();
      const parsedSource = parseVersionCore(source);
      const sameBase =
        !currentParsed ||
        !parsedSource ||
        currentParsed.base === parsedSource.base ||
        meta.baseVersion === currentParsed.base;
      const matched =
        meta.currentVersion === currentInterfaceVersion ||
        meta.sourceVersion === currentInterfaceVersion ||
        (currentIsDebug && sameBase);
      if (matched && parsedSource && isUpdateableVersion(source)) {
        return source;
      }
    }
  } catch (_) {
    // 没有记录或记录损坏时继续走备份扫描
  }

  if (metaFingerprintInvalid && currentHasCustomSuffix) {
    const stripped = currentInterfaceVersion.replace(CUSTOM_SUFFIX_RE, '');
    if (parseVersionCore(stripped)) return stripped;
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

  const candidates = [];
  let patchedBackupFallback = null;
  for (const backup of backups) {
    try {
      const version = getVersionFromData(readJson(path.join(backupDir, backup.name)));
      if (!version) continue;
      if (CUSTOM_SUFFIX_RE.test(version) || version === 'DEBUG_VERSION') {
        // 旧版/异常情况下可能产生“已改成 -custom 之后”的 interface 备份；
        // 它们不是原始版本，只有实在没有其它来源时才退回去掉后缀的版本。
        if (!patchedBackupFallback && CUSTOM_SUFFIX_RE.test(version)) {
          const stripped = version.replace(CUSTOM_SUFFIX_RE, '');
          if (parseVersionCore(stripped)) patchedBackupFallback = stripped;
        }
        continue;
      }
      const parsed = parseVersionCore(version);
      if (parsed && isUpdateableVersion(version)) {
        candidates.push({ version, parsed });
      }
    } catch (_) {
      // 损坏的备份不会阻断继续查找更早的有效备份。
    }
  }

  if (currentIsDebug) {
    if (currentParsed) {
      const sameBase = candidates.filter((c) => c.parsed.base === currentParsed.base);
      // 与 restore-all 的 meta 损坏/丢失兜底一致：取最早的 same-base 非禁用备份（原始版本）。
      // candidates 按时间戳从新到旧排列；原实现优先“最新预发布”可能取到中间态（如 stable→beta→debug 的 beta）。
      if (sameBase.length) return sameBase[sameBase.length - 1].version;
      if (currentHasCustomSuffix) {
        const stripped = currentInterfaceVersion.replace(CUSTOM_SUFFIX_RE, '');
        if (parseVersionCore(stripped)) return stripped;
      }
      return `v${currentParsed.base}`;
    }
    if (candidates.length) return candidates[0].version;
    if (patchedBackupFallback) return patchedBackupFallback;
    return currentInterfaceVersion || null;
  }

  // 当前 interface 不可解析或缺失：回退最新的官方版本备份。
  if (candidates.length) return candidates[0].version;
  if (patchedBackupFallback) return patchedBackupFallback;
  if (currentInterfaceVersion) return currentInterfaceVersion.replace(CUSTOM_SUFFIX_RE, '');
  return null;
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
  const MAX_PAGES = 5;
  const pickNewest = (list) =>
    list.reduce((best, item) => {
      if (!best) return item;
      return compareVersions(item.tag_name, best.tag_name) > 0 ? item : best;
    }, null);

  const releases = [];
  let eligible = [];
  for (let page = 1; page <= MAX_PAGES; page++) {
    const url = page === 1 ? GITHUB_API : `${GITHUB_API}&page=${page}`;
    let resp;
    try {
      resp = await fetch(url, {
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
    let pageReleases;
    try {
      pageReleases = await resp.json();
    } catch (err) {
      throw new Error(`GitHub API 返回的 JSON 无效：${formatError(err)}`);
    }
    if (!Array.isArray(pageReleases)) {
      throw new Error('GitHub API 返回的 release 列表格式无效');
    }
    if (pageReleases.length === 0) break;
    releases.push(...pageReleases);

    // 以 tag 本身的 SemVer 结构为准，而不是只信 GitHub 的 prerelease 标志：
    // 正式频道绝不接受带预发布后缀的版本；公测频道仅接受正式版、beta 与 rc，
    // 不把 nightly/alpha/custom 等调试预发布误当成公测版。
    eligible = releases.filter((release) => {
      if (!release || release.draft || typeof release.tag_name !== 'string') return false;
      const parsed = parseVersionCore(release.tag_name);
      if (!parsed) return false;
      if (!parsed.prerelease) return true;
      if (channel !== 'beta') return false;
      return parsed.prerelease
        .split('.')
        .some((tag) => tag.toLowerCase() === 'beta' || tag.toLowerCase() === 'rc');
    });
    if (eligible.length > 0 || pageReleases.length < 100) break;
  }

  if (eligible.length === 0) {
    throw new Error(
      channel === 'beta'
        ? 'GitHub 上没有可用的正式版、beta 或 rc 发布'
        : 'GitHub 上没有可用的正式版发布'
    );
  }
  const release = pickNewest(eligible);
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
      lastError = new Error(
        redactSecret(`MirrorChyan 请求失败（${base}）：${formatError(err)}`, cdk)
      );
      continue;
    }
    let json = null;
    let jsonError = null;
    try {
      json = await resp.json();
    } catch (_) {
      // 不保留底层 JSON.parse 错误：Node 的错误文本可能内嵌响应正文，从而把回显的 CDK 带入日志。
      jsonError = new Error('响应正文不是有效 JSON');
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
      lastError = new Error(`MirrorChyan 返回的 JSON 无效（${base}）`);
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
    latest: redactSecret((data.data && data.data.version_name) || '', cdk),
    releaseNote: redactSecret((data.data && data.data.release_note) || '', cdk),
    downloadUrl: redactSecret((data.data && data.data.url) || '', cdk),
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
  throw new Error(`无效的更新频道 "${value}"：仅支持 stable 或 beta（留空则默认 stable 正式版）`);
}

function parseArgs(argv = process.argv.slice(2), defaultRoot = ROOT) {
  if (!Array.isArray(argv)) throw new TypeError('argv 必须是字符串数组');
  const args = argv.map((arg) => String(arg));
  // 帮助优先：任意位置出现 --help/-h//? 时直接返回用法，不校验其它参数。
  if (args.some((arg) => arg === '--help' || arg === '-h' || arg === '/?')) return { help: true };
  const positionals = [];
  let sourceValue = 'auto';
  let cdkValue = null;
  let cdkSpecified = false;
  let help = false;

  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === '--help' || arg === '-h' || arg === '/?') {
      help = true;
      continue;
    }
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

  if (help) return { help: true };

  if (positionals.length > 2) {
    throw new Error(
      '参数过多：用法为 runtime\\node.exe maaend-check-update.js [MaaEnd安装目录] [stable|beta]（默认 stable） [--source auto|github|official|mirror] [--cdk <CDK>]'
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
  if (!parseVersionCore(current)) {
    throw new Error(
      `当前版本号「${current}」不是可比较的 SemVer 版本，无法判断是否有更新；请检查 interface.json 的 version 字段或版本状态记录。`
    );
  }

  // 删除原先按当前版本自动选择频道的逻辑：未指定频道时默认正式版（stable）。
  const channel = channelArg || 'stable';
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

  const result = {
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
  // 统一在输出边界脱敏：第三方响应、错误正文或异常文本即使回显 CDK，也不会进入 GUI 日志/标准输出。
  for (const key of Object.keys(result)) {
    if (typeof result[key] === 'string') result[key] = redactSecret(result[key], cdk);
  }
  return result;
}

function printUsage() {
  console.log(
    [
      '用法: runtime\\node.exe maaend-check-update.js [MaaEnd安装目录] [stable|beta]（默认 stable 正式版） [--source auto|github|official|mirror] [--cdk <CDK>]',
      '说明: 外置更新检查核心（供 GUI 调用，内部脚本）；--cdk 仅用于 Mirror酱，也可用环境变量 MIRRORCHYAN_CDK；不写入日志或标准输出。',
      '帮助: --help / -h / /?',
    ].join('\n')
  );
}

// parseArgs 抛错时拿不到解析后的 cdk；从原始 argv 尽力提取，保证入口级错误也不回显 CDK。
function extractCdkForRedaction(argv) {
  if (!Array.isArray(argv)) return '';
  let cdk = '';
  for (let i = 0; i < argv.length; i++) {
    const arg = String(argv[i]);
    if (arg === '--cdk' && i + 1 < argv.length) {
      cdk = String(argv[++i] || '');
      continue;
    }
    // 也覆盖拼写错误：--cdk:<secret>、-cdk=<secret>、--cdk<secret>。
    const match = arg.match(/^--?cdk(?:\s*[:=]\s*|)(.+)$/i);
    if (match) cdk = match[1];
  }
  return cdk;
}

function redactCdkTokens(text) {
  return String(text)
    .replace(/(--?cdk)\s*[:=]\s*([^\s"',;]+)/gi, '$1:***')
    .replace(/(--?cdk)([A-Za-z0-9_\-.]{4,})/gi, '$1:***');
}

async function main(argv = process.argv.slice(2)) {
  let cdkForRedaction = '';
  try {
    cdkForRedaction = extractCdkForRedaction(argv);
    const parsed = parseArgs(argv);
    if (parsed.help) {
      printUsage();
      return;
    }
    const { root, channel, source = 'auto', cdk = '' } = parsed;
    cdkForRedaction = cdk;
    const result = await checkUpdate(root, channel, { source, cdk });
    // 成功时 stdout 只能出现这一份 JSON，GUI 会直接 ConvertFrom-Json。
    console.log(JSON.stringify(result, null, 2));
  } catch (err) {
    throw new Error(redactCdkTokens(redactSecret(formatError(err), cdkForRedaction)));
  }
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
