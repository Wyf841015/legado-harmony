/**
 * 宿主对象与加密便捷 API 单测。
 *
 * 覆盖 2026-12-09 补齐的「4083 个真实书源里用到、但本工程没实现」的接口：
 *   [A] cookie.getKey / getCookie / setCookie / removeCookie
 *   [B] cache.get / put / delete / getFromMemory / putMemory
 *   [C] source.getLoginHeaderMap().get(...) / getLoginInfoMap() / getVariable / putVariable
 *   [D] 加密便捷别名：aesBase64DecodeToString / desEncodeToBase64String /
 *       tripleDESEncodeBase64Str / HMacBase64
 *
 * 加密用「加密→解密回原文」自洽验证，不依赖外部固定向量；
 * 宿主对象用桩实现，不发真网络。
 */
'use strict';
const nodeCrypto = require('crypto');
const U = require('./rule_test_util');
const { loadEts, ok, eq, report, stub } = U;

/* ─────────── 给 utils/Crypto 打桩（必须早于加载 JsInterp）───────────
 * 真实 Crypto 依赖 @kit.CryptoArchitectureKit，Node 里没有。
 * 这里用 Node 原生 crypto 实现同一套签名，好处是：既验证参数传递
 * （transformation→mode、iv 位置、key 长度选算法），也真实验证密码学结果。
 */
function nodeAlgForDes(keyBuf) {
  if (keyBuf.length === 24) return 'des-ede3';
  if (keyBuf.length === 16) return 'des-ede';
  return 'des';
}
function nodeIv(mode, iv) {
  return (mode || '').toUpperCase() === 'CBC' ? Buffer.from(iv || '', 'utf8') : null;
}
/** BytesLike（Uint8Array）或 base64 字符串 → Buffer */
function toBuf(v, enc) {
  if (v && typeof v === 'object' && v.buffer) {
    return Buffer.from(v);
  }
  return Buffer.from(String(v), enc || 'base64');
}
stub('utils/Crypto.ets', {
  Crypto: {
    aesDecryptToBytes(dataStr, key, mode, iv) {
      const kb = Buffer.from(String(key), 'utf8');
      const alg = `aes-${kb.length * 8}-${(mode || 'ECB').toLowerCase()}`;
      const d = nodeCrypto.createDecipheriv(alg, kb, nodeIv(mode, iv));
      return Buffer.concat([d.update(toBuf(dataStr)), d.final()]);
    },
    aesEncryptBytes(plain, key, mode, iv) {
      const kb = Buffer.from(String(key), 'utf8');
      const alg = `aes-${kb.length * 8}-${(mode || 'ECB').toLowerCase()}`;
      const c = nodeCrypto.createCipheriv(alg, kb, nodeIv(mode, iv));
      return Buffer.concat([c.update(Buffer.from(String(plain), 'utf8')), c.final()]);
    },
    desEncryptBytes(plain, key, mode, iv) {
      const kb = Buffer.from(String(key), 'utf8');
      const c = nodeCrypto.createCipheriv(nodeAlgForDes(kb), kb, nodeIv(mode, iv));
      return Buffer.concat([c.update(Buffer.from(String(plain), 'utf8')), c.final()]);
    },
    desDecryptBytes(data, key, mode, iv) {
      const kb = Buffer.from(String(key), 'utf8');
      const d = nodeCrypto.createDecipheriv(nodeAlgForDes(kb), kb, nodeIv(mode, iv));
      return Buffer.concat([d.update(toBuf(data)), d.final()]);
    },
    hmacBase64(algorithm, key, data) {
      // 'HmacMD5' → 'md5'，'HmacSHA256' → 'sha256'
      const alg = String(algorithm || 'HmacMD5').replace(/^hmac/i, '').toLowerCase();
      return nodeCrypto.createHmac(alg, Buffer.from(String(key), 'utf8'))
        .update(Buffer.from(String(data), 'utf8')).digest('base64');
    },
  },
});

const { evalJsSync } = loadEts('rule/js/interp/JsInterp.ets');
const { Crypto } = loadEts('utils/Crypto.ets');

/** RuleHost 桩：只记录调用、返回预置值 */
function makeHost(cfg) {
  const c = Object.assign({
    cookieValue: 'csrf=abc123; token=xyz',
    loginHeaders: ['x-csrftoken: tok-1', 'cookie: a=1'],
    loginInfo: ['user: alice'],
    cache: new Map(),
    calls: [],
  }, cfg || {});
  const host = {
    hostGetString: () => '',
    hostGetElements: () => [],
    hostSetContent: () => {},
    hostPut: (k, v) => v,
    hostGet: (k) => '',
    hostGetCookie: () => c.cookieValue,
    hostClearCookie: () => {},
    hostRemoveCookie: () => {},
    hostDeviceId: () => 'dev-1',
    hostGetHeaderMap: () => [],
    hostUserAgent: () => 'UA',
    hostInitUrl: () => {},
    hostRequestRefresh: (kind) => {
      c.calls.push('refresh:' + kind);
      return '';
    },
    hostOpenBrowser: (url, title) => {
      c.calls.push('browser:' + url);
    },
    hostGetLoginHeaderMap: () => c.loginHeaders,
    hostGetLoginInfoMap: () => c.loginInfo,
    hostCookieGetKey: (url, name) => {
      c.calls.push('cookieGet:' + url + ':' + name);
      const m = new Map();
      c.cookieValue.split(';').forEach((s) => {
        const t = s.trim();
        const i = t.indexOf('=');
        if (i > 0) m.set(t.substring(0, i), t.substring(i + 1));
      });
      return m.get(name) || '';
    },
    hostCookieSet: (url, v) => {
      c.calls.push('cookieSet:' + url + ':' + v);
      c.cookieValue = v;
    },
    hostCookieRemove: (url, name) => {
      c.calls.push('cookieRemove:' + name);
    },
    hostCacheGet: (k) => c.cache.get(k) || '',
    hostCachePut: (k, v) => {
      c.cache.set(k, v);
      c.calls.push('cachePut:' + k);
    },
    hostCacheDelete: (k) => {
      c.cache.delete(k);
      c.calls.push('cacheDel:' + k);
    },
    hostCacheGetFile: (k) => c.cache.get(k) || '',
    hostCachePutFile: (k, v) => {
      c.cache.set(k, v);
    },
  };
  return { host, cfg: c };
}

/** 带 host 求值 */
function run(code, hostInfo, vars) {
  const shared = new Map(Object.entries(vars || {}));
  return evalJsSync(code, new Map([['result', '']]), hostInfo.host, null, shared);
}

function main() {
  /* ─────────── [A] cookie 对象 ─────────── */
  console.log('\n[A] cookie.*');
  {
    const h = makeHost();
    eq(run('cookie.getKey("https://qidian.com", "csrf")', h), 'abc123', 'cookie.getKey 取值');
    eq(run('cookie.getKey("https://qidian.com", "nope")', h), '', 'cookie.getKey 取不到 → 空串');
    ok(h.cfg.calls.some((c) => c.indexOf('cookieGet:https://qidian.com:csrf') === 0),
      'cookie.getKey 走到宿主', h.cfg.calls);
  }
  {
    const h = makeHost();
    run('cookie.setCookie("https://a.com", "k=v")', h);
    ok(h.cfg.calls.some((c) => c.indexOf('cookieSet:https://a.com:k=v') === 0),
      'cookie.setCookie 写回宿主', h.cfg.calls);
  }
  {
    const h = makeHost();
    run('cookie.removeCookie("https://a.com", "csrf")', h);
    ok(h.cfg.calls.some((c) => c.indexOf('cookieRemove:csrf') === 0),
      'cookie.removeCookie 走宿主', h.cfg.calls);
  }
  {
    // 书源会写 `var x = cookie && cookie.get ? cookie.get('k') : ''`
    const h = makeHost({ cache: new Map() });
    eq(run("cache && cache.get ? 'yes' : 'no'", h), 'yes', 'cache 对象恒存在（存在性判断）');
    eq(run("cookie && cookie.getKey ? 'yes' : 'no'", h), 'yes', 'cookie 对象恒存在');
  }

  /* ─────────── [B] cache 对象 ─────────── */
  console.log('\n[B] cache.*');
  {
    const h = makeHost();
    eq(run('cache.get("md_qd_device")', h), '', '未写入时 get → 空串');
    eq(run('cache.put("md_qd_device", "dev-9")', h), 'dev-9', 'put 返回写入值（上游语义）');
    eq(run('cache.get("md_qd_device")', h), 'dev-9', 'put 后 get 拿到值');
    eq(h.cfg.cache.get('md_qd_device'), 'dev-9', '值落到宿主存储');
    run('cache.delete("md_qd_device")', h);
    eq(run('cache.get("md_qd_device")', h), '', 'delete 后 get → 空串');
  }
  {
    const h = makeHost();
    run('cache.putMemory("t", "1")', h);
    eq(run('cache.getFromMemory("t")', h), '1', 'putMemory/getFromMemory 别名可用');
  }
  {
    const h = makeHost();
    eq(run('cache.get("")', h), '', '空键返回空串（不写宿主）');
  }
  {
    // 上游 CacheManager 能存对象：`cache.getFromMemory('x').ruleContent.replaceRegex`
    // 是真实书源（西幻次元）的写法，读回来必须仍是对象而不是 JSON 字符串
    const h = makeHost();
    run('cache.put("cfg", { ruleContent: { replaceRegex: "##abc##" } })', h);
    eq(run('cache.get("cfg").ruleContent.replaceRegex', h), '##abc##',
      '存对象 → 取出仍是对象（可链式取字段）');
    eq(run('typeof cache.get("cfg")', h), 'object', '取回类型是 object');
    // 纯文本仍按字符串
    run('cache.put("plain", "hello")', h);
    eq(run('cache.get("plain")', h), 'hello', '纯文本按字符串存取');
  }

  /* ─────────── [C] source 宿主对象 ─────────── */
  console.log('\n[C] source.*');
  {
    const h = makeHost();
    eq(run('source.getLoginHeaderMap().get("x-csrftoken")', h), 'tok-1',
      'getLoginHeaderMap().get(...) 链式可用');
    eq(run('source.getLoginHeaderMap().get("不存在")', h), '', '取不到的键 → undefined');
    eq(run('source.getLoginInfoMap().get("user")', h), 'alice', 'getLoginInfoMap().get(...)');
    eq(run('source.getLoginHeaderMap().size()', h), '2', 'Map.size() 可用');
    eq(run('source.getLoginHeaderMap().has("cookie")', h), 'true', 'Map.has() 可用');
  }
  {
    const h = makeHost({ loginHeaders: [] });
    eq(run('source.getLoginHeaderMap().get("x")', h), '', '无登录头时返回空 Map（不抛错）');
  }
  {
    const h = makeHost();
    run('source.setVariable("k1", "v1")', h, {});
    eq(run('source.getVariable("k1")', h, { k1: 'v1' }), 'v1', 'getVariable 读共享变量表');
    eq(run('book.putVariable("k2", "v2")', h, {}), 'v2', 'book.putVariable 可用');
    eq(run('chapter.putVariable("k3", "v3")', h, {}), 'v3', 'chapter.putVariable 可用');
  }

  /* ─────────── [D] 加密 ─────────── */
  console.log('\n[D] 加密便捷 API');
  {
    // AES：先加密再解，回到原文
    const key = '1234567890123456';
    const iv = '0000000000000000';
    const plain = 'payload-中文-123';
    const enc = run(
      `java.createSymmetricCrypto("AES/CBC/PKCS5Padding", "${key}", "${iv}").encryptBase64("${plain}")`,
      makeHost());
    ok(enc.length > 0, 'AES 加密产出 base64', enc);
    const dec = run(
      `java.aesBase64DecodeToString("${enc}", "${key}", "AES/CBC/PKCS5Padding", "${iv}")`,
      makeHost());
    eq(dec, plain, 'aesBase64DecodeToString 解回原文');
  }
  {
    const key = '1234567890123456';
    const plain = 'hello-des';
    const enc = run(`java.desEncodeToBase64String("${plain}", "${key}")`, makeHost());
    ok(enc.length > 0, 'desEncodeToBase64String 产出', enc);
    const dec = run(
      `java.createSymmetricCrypto("DES/ECB/PKCS5Padding", "${key}", "").decryptStr("${enc}")`,
      makeHost());
    eq(dec, plain, 'DES 密文能被 createSymmetricCrypto 解开');
  }
  {
    const key = '123456789012345678901234';
    const plain = 'triple-des-payload';
    const enc = run(`java.tripleDESEncodeBase64Str("${plain}", "${key}", "ECB", "PKCS5Padding", "")`,
      makeHost());
    ok(enc.length > 0, 'tripleDESEncodeBase64Str 产出', enc);
    const dec = run(
      `java.createSymmetricCrypto("DESede/ECB/PKCS5Padding", "${key}", "").decryptStr("${enc}")`,
      makeHost());
    eq(dec, plain, '3DES 密文能被 createSymmetricCrypto 解开');
  }
  {
    // HMacBase64 参数顺序是 (data, algorithm, key)，与 HMacHex(algorithm,key,data) 相反
    const viaJs = run('java.HMacBase64("abc", "HmacMD5", "secret")', makeHost());
    const viaNative = Crypto.hmacBase64('HmacMD5', 'secret', 'abc');
    eq(viaJs, viaNative, 'HMacBase64 与原生实现一致（参数顺序 data,algorithm,key）');
  }
  {
    // 坏密文：与 createSymmetricCrypto 一致 —— 抛错让上层感知，不静默返回空串
    // （静默吞掉会让书源正文变空却查不出原因）
    let threw = false;
    try {
      run('java.aesBase64DecodeToString("!!!bad!!!", "1234567890123456")', makeHost());
    } catch (e) {
      threw = String(e.message).indexOf('aesBase64DecodeToString') >= 0;
    }
    ok(threw, '坏密文抛 JsEvalError（与 createSymmetricCrypto 同语义）');
  }

  /* ─────────── [E] 小项 ─────────── */
  console.log('\n[E] startBrowserDp / refreshBookUrl / 数据字段回归');
  {
    const h = makeHost();
    run('java.startBrowserDp("https://a.com", "登录", 300, 400)', h);
    ok(h.cfg.calls.some((c) => c.indexOf('browser:https://a.com') === 0),
      'startBrowserDp 打开浏览器', h.cfg.calls);
  }
  {
    const h = makeHost();
    run('java.refreshBookUrl()', h);
    ok(h.cfg.calls.indexOf('refresh:bookUrl') >= 0, 'refreshBookUrl 记录刷新请求', h.cfg.calls);
  }
  {
    // 关键回归：source/book/chapter 通过 bindings 注入 JSON 后会还原成对象，
    // 此时**数据字段**必须仍是值，不能被「方法挂载」覆盖成函数
    const h = makeHost();
    const b = new Map([
      ['source', JSON.stringify({ bookSourceName: '测试源', bookSourceUrl: 'https://a.com' })],
      ['book', JSON.stringify({ name: '书A', author: '作者B', isVip: false })],
      ['chapter', JSON.stringify({ title: '第一章', index: 3, isVip: true })],
    ]);
    const ev = (code) => evalJsSync(code, b, h.host, null, new Map());
    eq(ev('source.bookSourceName'), '测试源', 'source 字段读取正常');
    eq(ev('book.name'), '书A', 'book 字段读取正常');
    eq(ev('typeof book.name'), 'string', 'book.name 不是函数');
    eq(ev('chapter.isVip'), 'true', 'chapter.isVip 仍是字段值');
    eq(ev('chapter.isVip()'), 'true', 'chapter.isVip() 方法形式也可用');
    eq(ev('source.getLoginHeaderMap().get("x-csrftoken")'), 'tok-1',
      '注入后 source.getLoginHeaderMap() 可用（之前只有 6 个方法被挂载）');
    eq(ev('book.putVariable("k9", "v9")'), 'v9', '注入后 book.putVariable 可用');
  }

  report('宿主对象与加密');
}

main();
