/**
 * 用**真实的** WebDavClient 打一台本地假 WebDAV 服务器，把「远端备份解析失败」
 * 这条链从头跑一遍：PROPFIND 列表 → GET 下载 → BackupManager.parse。
 *
 * 之所以要真打：@ohos.net.http 的行为在 Node 里没有，但 WebDavClient 的
 * URL 拼接、XML 解析、状态码文案、parse 全是纯逻辑 —— 用 Node http 桥一层
 * 就能把它们全部跑到，比只读源码靠谱。
 *
 * 依赖：先起 python3 /tmp/fake_webdav.py 8899
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const http = require('http');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const PORT = Number(process.env.FAKE_WEBDAV_PORT || 8899);
const BASE = `http://127.0.0.1:${PORT}/dav/wyf/backup`;
const { spawn } = require('child_process');
let server = null;

/** 起假 WebDAV（已在跑就复用） */
async function ensureServer() {
  const net = require('net');
  const alive = await new Promise((resolve) => {
    const s = net.connect(PORT, '127.0.0.1');
    s.once('connect', () => { s.destroy(); resolve(true); });
    s.once('error', () => resolve(false));
    s.setTimeout(800, () => { s.destroy(); resolve(false); });
  });
  if (alive) {
    return;
  }
  const script = path.join(__dirname, 'fixtures/fake_webdav.py');
  server = spawn('python3', [script, String(PORT)], { stdio: 'ignore' });
  for (let i = 0; i < 50; i++) {
    await new Promise((r) => setTimeout(r, 100));
    const up = await new Promise((resolve) => {
      const s = net.connect(PORT, '127.0.0.1');
      s.once('connect', () => { s.destroy(); resolve(true); });
      s.once('error', () => resolve(false));
      s.setTimeout(500, () => { s.destroy(); resolve(false); });
    });
    if (up) {
      return;
    }
  }
  throw new Error('假 WebDAV 服务端起不来（' + script + '）');
}

function stopServer() {
  if (server !== null) {
    try { server.kill(); } catch (e) { /* 忽略 */ }
    server = null;
  }
}
const USER = 'wyf';
const PWD = 'secret';

let pass = 0, fail = 0;
function ok(cond, label, extra) {
  if (cond) { pass++; } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' :
      ' -> ' + (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}
function eq(a, b, label) { ok(a === b, label, `期望 ${JSON.stringify(b)}，实际 ${JSON.stringify(a)}`); }

/* ─── 把 @kit.NetworkKit / http 桥到 Node 的 http ─── */
function nodeHttpStub() {
  const RequestMethod = {
    OPTIONS: 'OPTIONS', GET: 'GET', HEAD: 'HEAD', POST: 'POST', PUT: 'PUT',
    DELETE: 'DELETE', TRACE: 'TRACE', CONNECT: 'CONNECT',
  };
  const HttpDataType = { STRING: 0, OBJECT: 1, ARRAY_BUFFER: 2 };
  return {
    RequestMethod,
    HttpDataType,
    createHttp() {
      return {
        destroy() {},
        request(url, options) {
          return new Promise((resolve, reject) => {
            const u = new URL(url);
            const method = options.customMethod || options.method || 'GET';
            const headers = Object.assign({}, options.header || {});
            const body = options.body || options.extraData || '';
            if (body && !headers['Content-Length']) {
              headers['Content-Length'] = Buffer.byteLength(body);
            }
            const req = http.request({
              hostname: u.hostname, port: u.port, path: u.pathname + u.search,
              method, headers,
            }, (res) => {
              const chunks = [];
              res.on('data', (c) => chunks.push(c));
              res.on('end', () => resolve({
                responseCode: res.statusCode,
                header: res.headers,
                result: Buffer.concat(chunks).toString('utf8'),
              }));
            });
            req.on('error', reject);
            req.setTimeout(4000, () => { req.destroy(new Error('timeout')); });
            if (body) req.write(body);
            req.end();
          });
        },
      };
    },
  };
}

const KIT = {
  '@kit.NetworkKit': () => ({ http: nodeHttpStub() }),
  '@kit.CoreFileKit': () => ({ fileIo: {} }),
  '@kit.ArkTS': () => ({ util: { TextDecoder: class {}, TextEncoder: class {} } }),
  '@kit.ArkData': () => ({ preferences: {} }),
};

const FILE_STUBS = {
  [path.join(ETS, 'utils/FileUtils.ets')]: () => ({ FileUtils: {} }),
  // 真实 Codec 用 @kit.ArkTS 的 util.Base64Helper，Node 里没有；这里用 Buffer 等价实现
  [path.join(ETS, 'utils/Codec.ets')]: () => ({
    Codec: {
      base64Encode: (t) => Buffer.from(String(t), 'utf8').toString('base64'),
      base64EncodeBytes: (b) => Buffer.from(b).toString('base64'),
      base64Decode: (t) => Buffer.from(String(t), 'base64').toString('utf8'),
      utf8Bytes: (t) => new Uint8Array(Buffer.from(String(t), 'utf8')),
      utf8String: (b) => Buffer.from(b).toString('utf8'),
    },
  }),
  [path.join(ETS, 'data/dao/BookSourceDao.ets')]: () => ({ BookSourceDao: class {} }),
  [path.join(ETS, 'data/dao/BookDao.ets')]: () => ({ BookDao: class {} }),
  [path.join(ETS, 'data/dao/ReplaceRuleDao.ets')]: () => ({
    ReplaceRuleDao: class {}, ReplaceRuleRow: class {}, REPLACE_RULE_DEFAULT_TIMEOUT: 60,
  }),
  [path.join(ETS, 'data/dao/BookmarkDao.ets')]: () => ({ BookmarkDao: class {} }),
  [path.join(ETS, 'data/dao/RssSourceDao.ets')]: () => ({ RssSourceDao: class {} }),
  [path.join(ETS, 'data/dao/ReadRecordDao.ets')]: () => ({
    ReadRecordDao: class {}, ReadRecordDetailRow: class {},
  }),
};

const cache = new Map();

function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (typeof spec === 'string' && !spec.startsWith('.')) {
      const stub = KIT[spec];
      return stub ? stub() : {};
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (FILE_STUBS[target] !== undefined) return FILE_STUBS[target]();
    return loadEts(target);
  };
  const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
  new Function('exports', 'module', 'require', js)(mod.exports, mod, req);
  return mod.exports;
}

async function main() {
  await ensureServer();
  const BM = loadEts(path.join(ETS, 'backup/BackupManager.ets'));
  const { WebDavClient, WebDavConfig, BackupManager } = BM;

  function makeClient(pwd) {
    const cfg = new WebDavConfig();
    cfg.baseUrl = BASE;
    cfg.username = USER;
    cfg.password = pwd === undefined ? PWD : pwd;
    cfg.remoteDir = '';
    return new WebDavClient(cfg);
  }

  /* ── 1. 列表 ── */
  console.log('\n[1] PROPFIND 列表（href 百分号编码 + displayname 时有时无）');
  const names = [];
  {
    const entries = await makeClient().listBackups();
    for (const e of entries) names.push(e.name);
    ok(entries.length >= 2, '至少列出 2 个备份（' + entries.length + '）', names);
    ok(names.indexOf('legado-backup-v2-20261203-190000.json') >= 0, '列出新命名文件', names);
    ok(names.indexOf('legado_backup_1764000000000.json') >= 0, '列出下划线老文件', names);
    ok(names.indexOf('broken.json') < 0, '内容坏的文件不是备份（按名字筛掉的）');
    // 两种 displayname 情况都必须能下载（名字不能带引号/编码残留）
    ok(names.every((n) => n.indexOf('%') < 0), '名字里没有残留的百分号编码', names);
  }

  /* ── 2. 下载 + 解析 ── */
  console.log('\n[2] GET 下载 → parse');
  {
    const r2 = await makeClient().downloadSnapshot('legado-backup-v2-20261203-190000.json');
    ok(r2.ok === true, 'v2 备份解析成功', r2.error);
    eq(r2.version, 2, '版本 2');
    ok(r2.snapshot !== null && r2.snapshot.books.length === 1, '书架读出来了',
      r2.snapshot ? r2.snapshot.books.length : null);
    ok(r2.snapshot !== null && r2.snapshot.bookmarks.length === 1, '书签读出来了（v2 新键）');

    const r1 = await makeClient().downloadSnapshot('legado_backup_1764000000000.json');
    ok(r1.ok === true, 'v1 老备份也能解析（迁移路径通）', r1.error);
    eq(r1.version, 1, '老备份版本 1');
  }

  /* ── 3. 坏内容 / 认证失败 的错误文案 ── */
  console.log('\n[3] 失败时错误文案必须说清楚');
  {
    const bad = await makeClient().downloadSnapshot('broken.json');
    ok(bad.ok === false, '非 JSON 内容判失败');
    ok(bad.error.length > 0, '失败必须带文案（空文案会让界面只能显示「解析失败」）', bad.error);
    ok(/JSON|json/.test(bad.error), '文案指出不是合法 JSON', bad.error);

    const denied = await makeClient('wrong-password').downloadSnapshot('legado-backup-v2-20261203-190000.json');
    ok(denied.ok === false, '密码错判失败');
    ok(denied.error.indexOf('401') >= 0, '文案带状态码 401', denied.error);

    const missing = await makeClient().downloadSnapshot('nope.json');
    ok(missing.ok === false, '文件不存在判失败');
    ok(missing.error.indexOf('404') >= 0, '文案带 404', missing.error);
  }

  /* ── 3b. 解析失败必须带服务端回执（否则界面只能显示「解析失败」）── */
  console.log('\n[3b] 解析失败附带回执摘要');
  {
    const bad = await makeClient().downloadSnapshot('broken.json');
    ok(/HTTP 200/.test(bad.error), '文案带 HTTP 状态码', bad.error);
    ok(/字节/.test(bad.error), '文案带响应字节数', bad.error);
    ok(/502 Bad Gateway|<html/i.test(bad.error), '文案带响应体开头（能看出是错误页）', bad.error);

    const empty = await makeClient().downloadSnapshot('empty.json');
    ok(empty.ok === false, '空响应判失败');
    ok(empty.error.indexOf('响应体为空') >= 0, '文案明说响应体为空', empty.error);

    const gz = await makeClient().downloadSnapshot('gzip.json');
    ok(gz.ok === false, 'gzip 内容在不解压时会解析失败（现状）');
    ok(/gzip/.test(gz.error), '文案点出 gzip 压缩（不是内容坏了）', gz.error);
  }

  /* ── 4. 不存在的目录 ── */
  console.log('\n[4] 路径不对时列表为空但不是崩');
  {
    const cfg = new WebDavConfig();
    cfg.baseUrl = 'http://127.0.0.1:8899/dav/wyf/no-such-dir';
    cfg.username = USER; cfg.password = PWD;
    const list = await new WebDavClient(cfg).listBackups();
    eq(list.length, 0, '路径不存在 → 空列表');
  }
}

main().then(() => {
  stopServer();
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}, (err) => {
  stopServer();
  console.log('\n脚本异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
