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
 *   node maaend-check-update.js [MaaEnd安装目录] [stable|beta]
 * 不传目录时使用脚本所在目录；频道不传时根据原始版本自动选择。
 */
'use strict';

const fs = require('fs');
const path = require('path');

const ROOT = process.argv[2] ? path.resolve(process.argv[2]) : __dirname;
const CHANNEL_ARG = process.argv[3] ? process.argv[3].toLowerCase() : null;

const GITHUB_API = 'https://api.github.com/repos/MaaEnd/MaaEnd/releases?per_page=30';
const MIRRORCHYAN_API_BASES = [
  'https://mirrorchyan.com/api/resources',
  'https://mirrorchyan.net/api/resources',
];

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (err) {
    throw new Error(`无法读取或解析 ${file}: ${err.message}`);
  }
}

function getOriginalVersion() {
  const backupDir = path.join(ROOT, 'cache', 'maaend-patcher-backup');
  if (fs.existsSync(backupDir)) {
    const files = fs
      .readdirSync(backupDir)
      .filter((f) => f.endsWith('-interface.json'))
      .sort();
    if (files.length > 0) {
      try {
        // 取最新的备份（时间戳最大）
        const data = readJson(path.join(backupDir, files[files.length - 1]));
        if (data.version) return String(data.version);
      } catch (_) {
        // ignore
      }
    }
  }

  const intfFile = path.join(ROOT, 'interface.json');
  if (fs.existsSync(intfFile)) {
    try {
      const intf = readJson(intfFile);
      const v = String(intf.version || '');
      const cleaned = v.replace(/-custom\.\d+$/, '');
      if (cleaned && cleaned !== v) return cleaned;
      return v;
    } catch (_) {
      // ignore
    }
  }

  return null;
}

function compareVersions(a, b) {
  const parse = (s) => {
    const m = String(s).replace(/^v/i, '').match(/^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?/);
    if (!m) return null;
    return {
      major: Number(m[1]),
      minor: Number(m[2]),
      patch: Number(m[3]),
      pre: m[4] ? m[4].split('.') : [],
    };
  };

  const pa = parse(a);
  const pb = parse(b);
  // 非标准版本号无法解析时视为相同，避免误判更新
  if (!pa || !pb) return 0;

  for (const key of ['major', 'minor', 'patch']) {
    if (pa[key] !== pb[key]) return pa[key] > pb[key] ? 1 : -1;
  }

  if (pa.pre.length === 0 && pb.pre.length > 0) return 1;
  if (pa.pre.length > 0 && pb.pre.length === 0) return -1;

  const len = Math.max(pa.pre.length, pb.pre.length);
  for (let i = 0; i < len; i++) {
    const x = pa.pre[i] || '';
    const y = pb.pre[i] || '';
    if (x === y) continue;
    const xn = /^\d+$/.test(x) ? Number(x) : x;
    const yn = /^\d+$/.test(y) ? Number(y) : y;
    if (typeof xn === 'number' && typeof yn === 'number') return xn > yn ? 1 : -1;
    if (typeof xn === 'number') return -1;
    if (typeof yn === 'number') return 1;
    return x > y ? 1 : -1;
  }
  return 0;
}

function findWindowsAsset(assets) {
  if (!Array.isArray(assets)) return null;
  const candidates = assets.filter((a) => {
    const name = String(a.name || '');
    const isWindows =
      /win/i.test(name) && /x86_64|x64|amd64/i.test(name);
    const isArchive = /\.(zip|7z|exe)$/i.test(name);
    return isWindows && isArchive;
  });
  if (candidates.length === 0) return null;
  // 优先 zip
  const zip = candidates.find((a) => /\.zip$/i.test(a.name));
  return zip || candidates[0];
}

async function checkWithGitHub(current, channel) {
  const resp = await fetch(GITHUB_API, {
    headers: {
      'User-Agent': 'MaaEnd-Patcher',
      Accept: 'application/vnd.github+json',
    },
    signal: AbortSignal.timeout(20000),
  });
  if (!resp.ok) {
    if (resp.status === 403) {
      throw new Error('GitHub API 调用频率超限（403），请稍后再试');
    }
    throw new Error(`GitHub API HTTP ${resp.status}`);
  }
  const releases = await resp.json();
  if (!Array.isArray(releases) || releases.length === 0) {
    throw new Error('GitHub 上没有可用 release');
  }

  let release = null;
  if (channel === 'beta') {
    release = releases.find((r) => r.prerelease === true) || releases[0];
  } else {
    release = releases.find((r) => r.prerelease === false) || releases[0];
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
  const resp = await fetch('https://maaend.com/', {
    headers: { 'User-Agent': 'Mozilla/5.0' },
    signal: AbortSignal.timeout(15000),
  });
  if (!resp.ok) {
    throw new Error(`官网 HTTP ${resp.status}`);
  }
  const html = await resp.text();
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

async function checkWithMirrorChyan(current, channel) {
  const params = new URLSearchParams({
    current_version: current,
    user_agent: 'MXU',
    channel,
    os: 'windows',
    arch: 'amd64',
  });

  let data = null;
  let lastError = null;

  for (const base of MIRRORCHYAN_API_BASES) {
    const url = `${base}/MaaEnd/latest?${params.toString()}`;
    try {
      const resp = await fetch(url, {
        headers: { 'User-Agent': 'MXU' },
        signal: AbortSignal.timeout(15000),
      });
      const json = await resp.json();
      if (json && json.code === 0) {
        data = json;
        break;
      }
      lastError = new Error(`API error: code=${json && json.code}, msg=${json && json.msg}`);
    } catch (err) {
      lastError = err;
    }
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
    errorCode: data.code,
    errorMessage: data.msg || '',
  };
}

async function checkUpdate() {
  const current = getOriginalVersion();
  if (!current) {
    console.error('无法确定原始正式版本号。');
    process.exit(1);
  }

  const channel = CHANNEL_ARG || (/beta|rc/i.test(current) ? 'beta' : 'stable');

  let info = null;
  let usedFallback = null;

  // 优先 GitHub（免费）
  try {
    info = await checkWithGitHub(current, channel);
  } catch (githubErr) {
    // 其次尝试 MaaEnd 官网（若页面能解析出版本号）
    try {
      info = await checkWithOfficialSite(current, channel);
      usedFallback = 'official-site';
    } catch (siteErr) {
      // 最后回退 MirrorChyan（下载链接可能需要 CDK）
      try {
        info = await checkWithMirrorChyan(current, channel);
        usedFallback = 'mirrorchyan';
      } catch (mirrorErr) {
        console.error(
          `检查更新失败：GitHub 不可用（${githubErr.message}），官网不可用（${siteErr.message}），MirrorChyan 也不可用（${mirrorErr.message}）`
        );
        process.exit(1);
      }
    }
  }

  const hasUpdate = info.latest ? compareVersions(info.latest, current) > 0 : false;

  const notes = {
    'official-site': 'GitHub 不可用，已从 MaaEnd 官网获取版本号',
    mirrorchyan: 'GitHub 与官网均不可用，已回退到 MirrorChyan API（下载链接可能需要 CDK）',
  };

  console.log(
    JSON.stringify(
      {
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
      },
      null,
      2
    )
  );
}

checkUpdate().catch((err) => {
  console.error('检查更新失败：', err && err.message ? err.message : err);
  process.exit(1);
});
