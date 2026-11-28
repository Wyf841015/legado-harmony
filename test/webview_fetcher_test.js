/**
 * WebViewFetcher 纯逻辑测试（Node 跑，不依赖 ArkTS 运行时）。
 * 覆盖：宿主未就绪降级 / 渲染成功 / 渲染失败 / 超时 / 并发 id。
 */
const assert = require('node:assert/strict');

// ── 与 .ets 同构的轻量实现（剥掉 ArkTS 类型） ──
class Fetcher {
  constructor() {
    this.renderer = null;
    this.pending = new Map();
    this.nextId = 1;
    this.timeoutMs = 15000;
    this.currentRequest = null;
  }
  registerRenderer(r) { this.renderer = r; }
  hasRenderer() { return this.renderer !== null; }
  setTimeoutMs(ms) { this.timeoutMs = ms > 0 ? ms : 15000; }
  fetch(url, headers) {
    return new Promise((resolve) => {
      if (this.renderer === null) {
        resolve({ ok: false, html: '', finalUrl: '', error: 'no renderer' });
        return;
      }
      const id = this.nextId++;
      const timer = setTimeout(() => {
        this.pending.delete(id);
        resolve({ ok: false, html: '', finalUrl: '', error: 'timeout' });
      }, this.timeoutMs);
      this.pending.set(id, { resolve, timer });
      try { this.renderer({ requestId: id, url, headers: new Map(headers) }); }
      catch (e) {
        this.pending.delete(id);
        clearTimeout(timer);
        resolve({ ok: false, html: '', finalUrl: '', error: 'throw: ' + e.message });
      }
    });
  }
  setPendingRequest(id, url) { this.currentRequest = { requestId: id, url }; }
  currentPendingRequest() { return this.currentRequest; }
  resolveRender(id, html, finalUrl, error) {
    const entry = this.pending.get(id);
    if (!entry) return;
    this.pending.delete(id);
    this.currentRequest = null;
    clearTimeout(entry.timer);
    entry.resolve({ ok: error.length === 0 && html.length > 0, html, finalUrl, error });
  }
}

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; } else { fail++; console.log('✗', name); }
}

(async () => {
  // 1. 未注册宿主 → 降级失败，不挂起
  const f = new Fetcher();
  const r0 = await f.fetch('http://x', new Map());
  ok('未注册宿主立即返回失败', r0.ok === false && r0.error.length > 0);

  // 2. 渲染成功
  f.registerRenderer((req) => {
    f.setPendingRequest(req.requestId, req.url);
    f.resolveRender(req.requestId, '<html>books</html>', req.url + '#final', '');
  });
  const r1 = await f.fetch('http://a', new Map([['Cookie', 'x=1']]));
  ok('渲染成功 ok=true', r1.ok === true);
  ok('渲染成功 html 正确', r1.html === '<html>books</html>');
  ok('渲染成功 finalUrl 正确', r1.finalUrl.endsWith('#final'));

  // 3. 渲染失败（error 非空）
  f.registerRenderer((req) => f.resolveRender(req.requestId, '', '', 'HTTP 404'));
  const r2 = await f.fetch('http://b', new Map());
  ok('渲染失败 ok=false', r2.ok === false && r2.error === 'HTTP 404');

  // 4. 空 html 也算失败
  f.registerRenderer((req) => f.resolveRender(req.requestId, '', 'http://c', ''));
  const r3 = await f.fetch('http://c', new Map());
  ok('空正文算失败', r3.ok === false);

  // 5. 渲染器抛错 → 不挂起
  f.registerRenderer(() => { throw new Error('boom'); });
  const r4 = await f.fetch('http://d', new Map());
  ok('渲染器抛错立即返回', r4.ok === false && r4.error.indexOf('boom') >= 0);

  // 6. 超时兜底（短超时）
  const g = new Fetcher();
  g.setTimeoutMs(20);
  g.registerRenderer(() => { /* 故意不 resolve */ });
  const r5 = await g.fetch('http://e', new Map());
  ok('超时兜底', r5.ok === false && r5.error === 'timeout');

  // 7. 并发请求 id 递增 + resolve 只兑现对应请求
  const h = new Fetcher();
  const ids = [];
  h.registerRenderer((req) => { ids.push(req.requestId); });
  const p1 = h.fetch('http://1', new Map());
  const p2 = h.fetch('http://2', new Map());
  ok('并发 id 递增', ids[0] === 1 && ids[1] === 2);
  h.resolveRender(2, '<html>2</html>', '', '');
  h.resolveRender(1, '<html>1</html>', '', '');
  const [h1, h2] = await Promise.all([p1, p2]);
  ok('并发 resolve 对应正确', h1.html === '<html>1</html>' && h2.html === '<html>2</html>');

  // 8. 重复 resolve 幂等（第二次无 pending 不改结果）
  h.resolveRender(1, '<html>WRONG</html>', '', '');
  ok('重复 resolve 幂等', h1.html === '<html>1</html>');

  console.log(`═════ webview-fetcher: ${pass} 通过 / ${fail} 失败 ═════`);
  if (fail > 0) process.exit(1);
})();
