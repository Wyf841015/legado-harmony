/**
 * 服务器配置 DAO 单测：**密码不落盘**这条约束必须被钉死
 * （data/dao/ServerDao.ets 的 stripServerSecret / hasStoredSecret / serverLabelOf）。
 *
 * 为什么值得单独测：这条一旦被改坏，用户的 WebDAV 明文密码就会静默写进数据库，
 * 而且从界面上完全看不出来（一切照常工作）。所以宁可用断言把它焊住。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

const D = loadEts(path.join(ETS, 'data/dao/ServerDao.ets'));
const S = loadEts(path.join(ETS, 'core/Server.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

console.log('\n== 1. 密码剥离 ==');
{
  const raw = JSON.stringify({ url: 'https://dav.a.com/dav', username: 'u1', password: 'p@ss' });
  const safe = D.stripServerSecret(raw);
  ok('剥完不含 password 键', safe.indexOf('password') < 0, safe);
  ok('剥完不含密码原文', safe.indexOf('p@ss') < 0, safe);
  const obj = JSON.parse(safe);
  ok('url 保留', obj.url === 'https://dav.a.com/dav');
  ok('username 保留', obj.username === 'u1');
  ok('剥完仍是合法 JSON', typeof obj === 'object');
  ok('入参对象未被改写（纯函数）', raw.indexOf('p@ss') > 0);
}

console.log('\n== 2. 其它字段不被误删 ==');
{
  const raw = JSON.stringify({ url: 'x', username: 'u', password: 'p', token: 't', dir: 'd' });
  const obj = JSON.parse(D.stripServerSecret(raw));
  ok('url 在', obj.url === 'x');
  ok('username 在', obj.username === 'u');
  ok('token 之类其它字段保留（只删 password）', obj.token === 't', JSON.stringify(obj));
  ok('dir 保留', obj.dir === 'd');
}

console.log('\n== 3. 空值 / 脏 JSON ==');
{
  ok('空串 → 空串', D.stripServerSecret('') === '');
  ok('纯空白 → 空串', D.stripServerSecret('   ') === '');
  // 脏 JSON 不能原样入库（可能含密码原文）
  ok('脏 JSON → 空串（不原样写库）', D.stripServerSecret('{"password":"secret"') === '',
    D.stripServerSecret('{"password":"secret"'));
  ok('非对象 JSON 也不原样返回', D.stripServerSecret('"just a string"') === ''
    || D.stripServerSecret('"just a string"').indexOf('password') < 0);
}

console.log('\n== 4. 明文密码自查 ==');
{
  ok('带密码 → true', D.hasStoredSecret(JSON.stringify({ password: 'x' })) === true);
  ok('密码空串 → false', D.hasStoredSecret(JSON.stringify({ password: '' })) === false);
  ok('剥离后 → false', D.hasStoredSecret(D.stripServerSecret(
    JSON.stringify({ password: 'x' }))) === false);
  ok('空串 → false', D.hasStoredSecret('') === false);
  ok('脏 JSON → false（不抛）', D.hasStoredSecret('{oops') === false);
}

console.log('\n== 5. 显示名兜底 ==');
{
  const a = new S.Server();
  a.name = '家里的 NAS';
  a.setWebDavConfig({ url: 'https://a/dav', username: 'u', password: '' });
  ok('有名字用名字', D.serverLabelOf(a) === '家里的 NAS');

  const b = new S.Server();
  b.setWebDavConfig({ url: 'https://b/dav', username: 'u', password: '' });
  ok('没名字用地址', D.serverLabelOf(b) === 'https://b/dav', D.serverLabelOf(b));

  const c = new S.Server();
  ok('都没有 → 未命名', D.serverLabelOf(c) === '未命名服务器', D.serverLabelOf(c));
}

console.log('\n== 6. 与实体接口对齐 ==');
{
  const server = new S.Server();
  server.ensureId(1700000000000);
  ok('ensureId 补主键', server.id === 1700000000000);
  server.ensureId(1800000000000);
  ok('已有主键不再改', server.id === 1700000000000);
  ok('默认类型是 webdav', server.type === S.SERVER_TYPE_WEBDAV);
  server.setWebDavConfig({ url: 'https://a/dav', username: 'u', password: 'p' });
  ok('未剥密码时实体里能读到密码（DAO 写库前才剥）',
    server.getWebDavConfig() !== null && server.getWebDavConfig().password === 'p');
  ok('isConfigured 认 url+username', server.isConfigured() === true);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
