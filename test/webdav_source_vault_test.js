/**
 * WebDAV 多源存储 + HUKS 密码加密保管专项守卫。
 *
 * 用 Node 侧等价 stub 驱动真实 SecretVault / WebDavSourceStore 代码做往返：
 *   · 模拟 HUKS 设备级 AES-128 密钥 + AES/CBC/PKCS7 加解密；
 *   · 模拟 AppPrefs 内存 Map；
 *   · 断言明文密码绝不落盘、随机 IV 保证同密码不同密文、多源增删覆盖稳定键、
 *     损坏密文安全降级为空串。
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const nodeCrypto = require('crypto');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

let pass = 0;
let fail = 0;
const ok = (name, cond, extra) => {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`);
  }
};
const eq = (actual, expected, name) => {
  ok(name, actual === expected, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
};

/* ── 平台 stub ── */
const prefStore = new Map();
const huksKeys = new Map();
let keyGenerateCount = 0;

const HUKS_TAG_ALGORITHM = 1;
const HUKS_TAG_KEY_SIZE = 2;
const HUKS_TAG_PURPOSE = 3;
const HUKS_TAG_PADDING = 4;
const HUKS_TAG_BLOCK_MODE = 5;
const HUKS_TAG_IV = 6;
const ENCRYPT = 2;
const DECRYPT = 4;

const huksStub = {
  HuksTag: {
    HUKS_TAG_ALGORITHM, HUKS_TAG_KEY_SIZE, HUKS_TAG_PURPOSE,
    HUKS_TAG_PADDING, HUKS_TAG_BLOCK_MODE, HUKS_TAG_IV
  },
  HuksKeyAlg: { HUKS_ALG_AES: 3 },
  HuksKeySize: { HUKS_AES_KEY_SIZE_128: 128 },
  HuksKeyPurpose: { HUKS_KEY_PURPOSE_ENCRYPT: ENCRYPT, HUKS_KEY_PURPOSE_DECRYPT: DECRYPT },
  HuksKeyPadding: { HUKS_PADDING_PKCS7: 2 },
  HuksCipherMode: { HUKS_MODE_CBC: 3 },
  generateKeyItem: async (alias) => {
    keyGenerateCount++;
    if (huksKeys.has(alias)) {
      const err = new Error('key exists');
      err.code = 12000017;
      throw err;
    }
    huksKeys.set(alias, Buffer.from('0123456789abcdef', 'utf8'));
  },
  initSession: async (alias, options) => {
    if (!huksKeys.has(alias)) {
      throw new Error('key missing');
    }
    return { handle: alias, options };
  },
  finishSession: async (handle, options) => {
    const key = huksKeys.get(handle);
    const props = options.properties;
    const ivBuf = Buffer.from(props.find((p) => p.tag === HUKS_TAG_IV).value);
    const purpose = props.find((p) => p.tag === HUKS_TAG_PURPOSE).value;
    const input = Buffer.from(options.inData);
    if (purpose === ENCRYPT) {
      const c = nodeCrypto.createCipheriv('aes-128-cbc', key, ivBuf);
      return { outData: new Uint8Array(Buffer.concat([c.update(input), c.final()])) };
    }
    const d = nodeCrypto.createDecipheriv('aes-128-cbc', key, ivBuf);
    return { outData: new Uint8Array(Buffer.concat([d.update(input), d.final()])) };
  },
};

const cryptoFrameworkStub = {
  createRandom: () => ({
    generateRandomSync: (n) => ({ data: new Uint8Array(nodeCrypto.randomBytes(n)) })
  }),
  createMd: (alg) => {
    let acc = Buffer.alloc(0);
    return {
      updateSync: (blob) => { acc = Buffer.concat([acc, Buffer.from(blob.data)]); },
      digestSync: () => ({ data: new Uint8Array(nodeCrypto.createHash(alg.toLowerCase()).update(acc).digest()) })
    };
  }
};

const utilStub = {
  Type: { BASIC: 0, BASIC_URL_SAFE: 1, MIME: 2 },
  TextEncoder: class {
    encodeInto(text) { return new Uint8Array(Buffer.from(text, 'utf8')); }
  },
  TextDecoder: {
    create: () => ({ decodeToString: (bytes) => Buffer.from(bytes).toString('utf8') })
  },
  Base64Helper: class {
    encodeToStringSync(bytes) { return Buffer.from(bytes).toString('base64'); }
    decodeSync(text, type) {
      const s = type === 1 ? text.replace(/-/g, '+').replace(/_/g, '/') : text;
      return new Uint8Array(Buffer.from(s, 'base64'));
    }
  }
};

const fakeAppPrefs = {
  AppPrefs: {
    getString: async (_ctx, key, def) => (prefStore.has(key) ? prefStore.get(key) : def),
    setString: async (_ctx, key, value) => { prefStore.set(key, value); },
  },
};

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (spec === '@kit.UniversalKeystoreKit') return { huks: huksStub };
    if (spec === '@kit.CryptoArchitectureKit') return { cryptoFramework: cryptoFrameworkStub };
    if (spec === '@kit.BasicServicesKit') return {};
    if (spec === '@kit.ArkTS') return { util: utilStub };
    if (spec.endsWith('utils/AppPrefs')) return fakeAppPrefs;
    if (!spec.startsWith('.')) return require(spec);
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    return loadEts(p);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const Vault = loadEts(path.join(ETS, 'utils/SecretVault.ets'));
const Store = loadEts(path.join(ETS, 'net/WebDavSourceStore.ets'));

(async () => {
  /* ═══════════ 1. SecretVault 加解密往返 ═══════════ */
  {
    const plain = 'Jianguoyun-App-Password!2026';
    const token1 = await Vault.encryptSecret(plain);
    const token2 = await Vault.encryptSecret(plain);
    ok('密文 token 含 IV 与密文两段', token1.split('|').length === 2);
    ok('密文不含明文密码', token1.indexOf(plain) < 0);
    ok('随机 IV 使同密码两次密文不同', token1 !== token2);
    eq(await Vault.decryptSecret(token1), plain, '解密还原明文密码');
    eq(await Vault.decryptSecret(token2), plain, '第二次密文同样还原');
    eq(keyGenerateCount, 1, '设备级密钥只生成一次（单飞）');
    eq(await Vault.encryptSecret(''), '', '空密码返回空串');
    eq(await Vault.decryptSecret(''), '', '空密文返回空串');
    eq(await Vault.decryptSecret('not-a-valid-token'), '', '损坏密文安全降级为空串');
  }

  /* ═══════════ 2. WebDavSourceStore 多源持久化与密码加密 ═══════════ */
  {
    prefStore.clear();
    const ctx = {};
    const plain = 'SuperSecret-Pwd-987';
    const s1 = new Store.WebDavSource('坚果云', 'https://dav.jianguoyun.com/dav/', 'me@example.com',
      'books', await Vault.encryptSecret(plain));
    const s2 = new Store.WebDavSource('本地 NAS', 'https://nas.local/dav', 'admin',
      'novel', '');

    let list = await Store.WebDavSourceStore.upsert(ctx, s1);
    list = await Store.WebDavSourceStore.upsert(ctx, s2);
    eq(list.length, 2, '保存两个 WebDAV 源');

    const raw = prefStore.get(Store.PREF_WEBDAV_SOURCES);
    ok('持久化内容不含明文密码', raw.indexOf(plain) < 0);
    ok('持久化内容含 pwdEnc 密文字段', raw.indexOf('pwdEnc') >= 0);

    const reloaded = await Store.WebDavSourceStore.load(ctx);
    eq(reloaded.length, 2, '模拟重启后两个源都还原');
    eq(reloaded[0].name, '坚果云', '源名称还原');
    eq(reloaded[0].dir, 'books', '源目录还原');
    ok(reloaded[0].hasSavedPassword(), '源 1 标记已加密保存密码');
    ok(!reloaded[1].hasSavedPassword(), '源 2 标记未保存密码');
    eq(reloaded[0].id, Store.WebDavSource.keyOf('https://dav.jianguoyun.com/dav/', 'me@example.com'),
      '源稳定键由地址+账号归一化计算');
    eq(await Store.WebDavSourceStore.passwordOf(reloaded[0]), plain, '点源进入时解密还原密码');
    eq(await Store.WebDavSourceStore.passwordOf(reloaded[1]), '', '未保存密码的源返回空串');

    // 同 url+账号覆盖更新；改目录/名称不产生重复源
    const s1Updated = new Store.WebDavSource('坚果云书库', s1.url, s1.username, 'novels', s1.pwdEnc);
    list = await Store.WebDavSourceStore.upsert(ctx, s1Updated);
    eq(list.length, 2, '同一稳定键覆盖更新，不重复添加');
    eq(list[0].name, '坚果云书库', '覆盖更新后名称生效');

    list = await Store.WebDavSourceStore.remove(ctx, s2.id);
    eq(list.length, 1, '删除一个源');
    eq((await Store.WebDavSourceStore.load(ctx)).length, 1, '删除后重启仍只有 1 个源');
  }

  /* ═══════════ 3. 编解码容错 ═══════════ */
  {
    eq(Store.WebDavSourceStore.decode('').length, 0, '空串解码为空列表');
    eq(Store.WebDavSourceStore.decode('not json').length, 0, '坏 JSON 解码为空列表');
    eq(Store.WebDavSourceStore.decode('{}').length, 0, '非数组 JSON 解码为空列表');
    eq(Store.WebDavSourceStore.decode(JSON.stringify([{ 'url': 'ftp://bad' }])).length, 0,
      '非法协议地址被跳过');
    eq(Store.WebDavSourceStore.decode(JSON.stringify([{ 'url': 'https://a.com/dav' }])).length, 1,
      '缺省字段的源可安全补全');
  }

  console.log(`\n通过 ${pass}，失败 ${fail}`);
  process.exit(fail === 0 ? 0 : 1);
})();
