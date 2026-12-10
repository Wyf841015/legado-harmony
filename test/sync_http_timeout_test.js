/**
 * 同步 HTTP（书源 jsLib / java.ajax）的主线程阻塞守卫。
 *
 * 背景（2026-12-10 真机 AppFreeze）：
 *   全量书源搜索跑到后半段时进程被杀，hisysevent 的 APP_FREEZE 事件给出
 *   Reason=THREAD_BLOCK_6S，主线程栈停在
 *       libentry.so(mbedtls_net_connect+196)
 *       libentry.so(legado::HttpsRequest(...)+1060)
 *
 *   根因不是 JS 死循环，而是这一层同步 HTTPS 的**连接阶段没有任何超时**：
 *     · mbedtls_net_connect 内部是阻塞 connect，目标不可达/弱网时要等内核
 *       TCP 重传结束（75s 起）；
 *     · TLS 握手用无超时 BIO（mbedtls_net_recv），同样会挂住；
 *     · mbedtls_ssl_conf_read_timeout 只对握手后的 ssl_read 生效。
 *   同步调用点在 ArkTS 解释器里，必然跑在 UI 主线程 —— 一挂就是 AppFreeze。
 *
 * 修复分两层，这个测试把它们钉住：
 *   native：① connect 改非阻塞 + poll 超时；
 *           ② 握手循环加时间闸；
 *           ③ 整条请求（含 5 跳重定向）共享一个 5s 预算。
 *   ArkTS ：④ 单次求值的同步 HTTP 累计预算 4s，超了就快速失败返回空串。
 *
 * 跑法：node test/sync_http_timeout_test.js
 */
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const TLS = path.join(ROOT, 'entry/src/main/cpp/tls_http.cpp');
const SYNC = path.join(ROOT, 'entry/src/main/cpp/sync_http.cpp');
const INTERP = path.join(ROOT, 'entry/src/main/ets/rule/js/interp/JsInterp.ets');

let pass = 0;
let fail = 0;
function ok(name, cond, detail) {
  if (cond) {
    pass += 1;
    console.log(`  ✓ ${name}`);
  } else {
    fail += 1;
    console.log(`  ✗ ${name}${detail === undefined ? '' : ' — ' + detail}`);
  }
}

const tls = fs.readFileSync(TLS, 'utf8');
const sync = fs.readFileSync(SYNC, 'utf8');
const interp = fs.readFileSync(INTERP, 'utf8');

/** 去掉 // 行注释与 /* *\/ 块注释，避免注释里的调用被误判 */
function stripComments(src) {
  return src
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/(^|[^:])\/\/[^\n]*/g, '$1');
}

const tlsCode = stripComments(tls);
const syncCode = stripComments(sync);

console.log('\n[1] native：https 连接与握手都必须有硬超时');
ok('tls_http 定义了带超时的连接实现', /int\s+ConnectWithTimeout\s*\(/.test(tlsCode));
ok('不再直接调用无超时的 mbedtls_net_connect',
  !/=\s*mbedtls_net_connect\s*\(/.test(tlsCode),
  '连接必须走 ConnectWithTimeout，mbedTLS 自带实现没有超时');
ok('连接阶段用非阻塞 + poll 等可写', /O_NONBLOCK/.test(tlsCode) && /\bpoll\s*\(/.test(tlsCode));
ok('握手前把连接结果交给 mbedtls_net_context',
  /\.fd\s*=\s*fd/.test(tlsCode) || /->fd\s*=\s*fd/.test(tlsCode));
ok('握手循环里有时间闸（防无超时 BIO 挂死）',
  /handshakeDeadline/.test(tlsCode) && /NowMs\(\)\s*>=/.test(tlsCode));
ok('读循环也有时间闸（防 SO_RCVTIMEO 触发的 WANT_READ 空转）',
  /totalDeadline/.test(tlsCode));
ok('ssl_read 收到数据也查 deadline（防持续吐数据把主线程占死）',
  /while\s*\(true\)\s*\{[\s\S]{0,120}NowMs\(\)\s*>=\s*totalDeadline[\s\S]{0,120}mbedtls_ssl_read/.test(tlsCode));
ok('ssl_write 循环也有时间闸',
  /while\s*\(sent\s*<\s*req\.size\(\)\)\s*\{[\s\S]{0,120}NowMs\(\)\s*>=\s*totalDeadline/.test(tlsCode));
ok('整请求预算常量小于系统 6s 判死阈值',
  /kTotalCapMs\s*=\s*5000/.test(tls));

console.log('\n[2] native：明文 http 的 raw socket 连接同样要超时');
ok('RawHttpGetOnce 里 connect 前设了非阻塞', /O_NONBLOCK/.test(syncCode));
ok('raw socket 的 connect 用 poll 限时', /\bpoll\s*\(/.test(syncCode));
ok('连接失败时关闭 fd 并释放 addrinfo',
  /if\s*\(crc\s*!=\s*0\)\s*\{[\s\S]{0,200}close\(fd\);[\s\S]{0,80}freeaddrinfo\(res\);/.test(syncCode));
ok('raw socket 超时统一用剩余预算（不再有原始 timeoutMs 变量）',
  !/RawHttpGetOnce\s*\([^)]*,\s*int\s+timeoutMs\)/.test(syncCode));
ok('recv 循环用绝对 deadline 封住（12-10 第二次 AppFreeze 的堆栈位置）',
  /while\s*\(true\)\s*\{[\s\S]{0,80}NowMs\(\)\s*>=\s*deadlineMs[\s\S]{0,120}recv\s*\(/.test(syncCode));
ok('socket 级超时下限至少 1ms（0 = 永不超时）',
  /leftForConnect\s*>\s*1\s*\?\s*leftForConnect\s*:\s*1/.test(syncCode));

console.log('\n[3] native：重定向不能让超时预算翻倍');
ok('SyncRequest 有整条请求的剩余预算',
  /remainingMs\s*\(\s*\)/.test(syncCode) && /budgetMs/.test(syncCode));
ok('https 每跳只拿剩余预算', /hopOpt\.timeoutMs\s*=\s*static_cast<int>\(left\)/.test(syncCode));
ok('curl 分支用总预算而非原始 timeoutMs',
  /CURLOPT_TIMEOUT_MS_ID,\s*\(long\)\s*budgetMs/.test(syncCode));
ok('raw 分支用共享绝对 deadline', /RawHttpGet\(opt\.url, opt\.userAgent,\s*startedAt\s*\+\s*budgetMs\)/.test(syncCode));
ok('https 掉明文重定向也用共享 deadline（不抹掉已用时间）',
  /RawHttpGet\(loc, opt\.userAgent,\s*startedAt\s*\+\s*budgetMs\)/.test(syncCode));
ok('RawHttpGet 每跳先查 deadline 再发请求',
  /for\s*\(int\s+hop[\s\S]{0,120}NowMs\(\)\s*>=\s*deadlineMs/.test(syncCode));

console.log('\n[4] ArkTS：单次求值的同步 HTTP 累计预算');
ok('定义了 SYNC_HTTP_EVAL_BUDGET_MS', /const\s+SYNC_HTTP_EVAL_BUDGET_MS\s*:\s*number\s*=\s*(\d+)/.test(interp));
ok('单次请求上限仍是 4s', /const\s+SYNC_HTTP_TIMEOUT_MS\s*:\s*number\s*=\s*4000/.test(interp));
ok('runInScope 重置预算起点',
  /runInScope\([\s\S]{0,900}httpEvalStartedAt\s*=\s*Date\.now\(\)/.test(interp));
ok('httpGetRaw 走预算检查', /syncHttpBudgetLeft\(url\)/.test(interp));
ok('java.post 也走预算检查', /syncHttpBudgetLeft\(url\)/.test(interp) &&
  /impl\.syncPost\(url, body, headers, Math\.min\(SYNC_HTTP_TIMEOUT_MS, left\)\)/.test(interp));
ok('预算耗尽时返回空串降级（不抛异常、不再发请求）',
  /if\s*\(left\s*<=\s*0\)\s*\{[\s\S]{0,60}return '';/.test(interp));
ok('预算告警只打一次（同步落盘日志本身也是主线程开销）',
  /httpBudgetWarned/.test(interp));

console.log(`\n合计：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail === 0 ? 0 : 1);
