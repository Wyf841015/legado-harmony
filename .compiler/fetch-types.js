#!/usr/bin/env node
/**
 * 按项目实际 import 拉取真实的鸿蒙 API 类型声明（.d.ts）。
 *
 * 来源：OpenHarmony 官方 interface_sdk-js（Apache-2.0）
 *    kits/@kit.Xxx.d.ts    ← 聚合入口（import 多个 @ohos.yyy 再 export）
 *    api/@ohos.yyy.d.ts    ← 具体模块声明
 *
 * 只拉项目真正用到的模块及其依赖，因此体积是完整 SDK（3.4GB）的千分之一。
 * 解析不了的三方包（如 @ohos/webrtc）在 types/stub/ 下由手写声明兜底。
 */
const fs = require('fs');
const path = require('path');
const https = require('https');

const ROOT = __dirname;
const TYPES = path.join(ROOT, 'types');
const RAW = 'https://raw.githubusercontent.com/openharmony/interface_sdk-js/master';
const API = 'https://api.github.com/repos/openharmony/interface_sdk-js/contents';
// 两条通道：raw 直取；失败退到 GitHub contents API（base64），两者域名不同、互不影响
const MIRRORS = [
  (p) => `${RAW}/${p}`,                                                        // GitHub raw
  (p) => `https://gitee.com/openharmony/interface_sdk-js/raw/master/${p}`,     // Gitee 镜像（比 raw 稳）
  (p) => `${API}/${p.split('/').map(encodeURIComponent).join('/')}?ref=master`, // Contents API（Base64）
];

// 项目实际 import 的模块（由 scan-imports 得出，硬编码便于复查）
const ENTRY_MODULES = [
  '@kit.AbilityKit', '@kit.ArkData', '@kit.ArkTS', '@kit.ArkUI', '@kit.ArkWeb', '@kit.AudioKit',
  '@kit.BasicServicesKit', '@kit.CameraKit', '@kit.CoreFileKit',
  '@kit.CryptoArchitectureKit', '@kit.ImageKit', '@kit.MediaLibraryKit',
  '@kit.NetworkKit', '@kit.PerformanceAnalysisKit',
  '@ohos.multimedia.media',
];

// 三方包/非官方仓库模块：只写 stub，不去官方仓库找
const THIRD_PARTY = new Set(['@ohos/webrtc', '@ohos/hypium']);

function get(url, retries = 3) {
  return new Promise((resolve, reject) => {
    const req = https.get(url, { timeout: 25000 }, (res) => {
      if (res.statusCode >= 301 && res.statusCode <= 308) {
        res.resume();
        return resolve(get(res.headers.location, retries));
      }
      if (res.statusCode !== 200) {
        res.resume();
        return reject(new Error(`HTTP ${res.statusCode} ${url}`));
      }
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const body = Buffer.concat(chunks).toString('utf8');
        // contents API 返回 JSON（content 为 base64），raw 返回源码原文
        if (body.startsWith('{')) {
          try {
            const j = JSON.parse(body);
            if (j && typeof j.content === 'string') {
              return resolve(Buffer.from(j.content, 'base64').toString('utf8'));
            }
          } catch (e) { /* 不是 JSON，按原文处理 */ }
        }
        resolve(body);
      });
    });
    req.on('timeout', () => { req.destroy(new Error('timeout')); });
    req.on('error', reject);
  });
}

async function fetchWithMirror(relPath) {
  let lastErr = null;
  for (let attempt = 0; attempt < 3; attempt++) {
    for (const mk of MIRRORS) {
      try { return await get(mk(relPath)); } catch (e) { lastErr = e; }
    }
  }
  throw lastErr || new Error('unknown');
}

/** 从 kit 的 d.ts 里解析它重导出了哪些 @ohos 模块 */
function parseKitDeps(src) {
  const out = new Set();
  const re = /from\s+['"](@ohos\.[^'"]+|@arkts\.[^'"]+)['"]/g;
  let m;
  while ((m = re.exec(src)) !== null) out.add(m[1]);
  return [...out];
}

/**
 * 解析 d.ts 里的相对依赖。两类都要：
 *   from './@ohos.base'            → 同目录模块
 *   from './application/BaseContext' → 子目录文件（漏了会让整个声明退化成 any）
 *   from '../xxx'                  → 上级目录
 * 返回 { repoPath } 形式的仓库相对路径（api/... 或 kits/...）。
 */
function parseRelativeDeps(src, currentRelPath) {
  const out = new Set();
  const re = /from\s+['"](\.{1,2}\/[^'"]+)['"]/g;
  let m;
  const curDir = currentRelPath.split('/').slice(0, -1);   // 去掉文件名
  while ((m = re.exec(src)) !== null) {
    const parts = curDir.slice();
    for (const seg of m[1].split('/')) {
      if (seg === '.' || seg === '') continue;
      if (seg === '..') { parts.pop(); continue; }
      parts.push(seg);
    }
    let p = parts.join('/');
    if (!p.endsWith('.d.ts')) p += '.d.ts';
    out.add(p);
  }
  return [...out];
}

function moduleToRelPath(mod) {
  // @kit.NetworkKit → kits/@kit.NetworkKit.d.ts
  // @ohos.net.socket → api/@ohos.net.socket.d.ts
  if (mod.startsWith('@kit.')) return `kits/${mod}.d.ts`;
  return `api/${mod}.d.ts`;
}

(async () => {
  fs.mkdirSync(path.join(TYPES, 'kits'), { recursive: true });
  fs.mkdirSync(path.join(TYPES, 'api'), { recursive: true });

  const done = new Set();
  // 队列元素：{ rel } —— 统一用仓库相对路径，模块名先映射成路径
  const queue = ENTRY_MODULES.map((m) => ({ rel: moduleToRelPath(m) }));
  let ok = 0, fail = [];

  while (queue.length > 0) {
    const batch = queue.splice(0, 6);
    await Promise.all(batch.map(async (item) => {
      const rel = item.rel;
      if (done.has(rel)) return;
      done.add(rel);
      const dest = path.join(TYPES, rel);

      let src;
      if (fs.existsSync(dest)) {
        src = fs.readFileSync(dest, 'utf8');
      } else {
        try {
          src = await fetchWithMirror(rel);
          fs.mkdirSync(path.dirname(dest), { recursive: true });
          fs.writeFileSync(dest, src);
          ok++;
        } catch (e) {
          fail.push(`${rel}: ${e.message}`);
          return;
        }
      }
      // 递归：模块名依赖（kit 用）+ 相对路径依赖（api 用）
      if (rel.startsWith('kits/')) {
        for (const m of parseKitDeps(src)) queue.push({ rel: moduleToRelPath(m) });
      }
      for (const p of parseRelativeDeps(src, rel)) queue.push({ rel: p });
    }));
  }

  console.log(`✓ 下载 ${ok} 个声明文件 → types/`);
  if (fail.length > 0) {
    console.log(`✗ 失败 ${fail.length} 个（按预期可忽略：@arkts.* 等边缘模块）`);
    fail.slice(0, 10).forEach((f) => console.log('   ' + f));
  }
  const count = (d) => fs.existsSync(d) ? fs.readdirSync(d).length : 0;
  console.log(`   kits=${count(path.join(TYPES, 'kits'))}  api=${count(path.join(TYPES, 'api'))}`);
})();
