/**
 * 迁移自 legado（app/src/main/java/io/legado/app/help/crypto/）：
 *   · CryptoUtils.kt             → digest（摘要）/ hmac（HMAC）/ hex 通路
 *   · SymmetricCryptoAndroid.kt  → 对称加解密（AES、DESede；ECB / CBC，PKCS5=PKCS7 填充）
 *   · AsymmetricCrypto.kt        → RSA 加解密（含「数据超过一个模长」时的分段处理）
 *
 * 对应书源 JS 侧的能力（docs/P2.6-js-engine-design.md §5.4 列出的 java.* 方法）：
 *   java.digestHex          → digestHex
 *   java.HMacHex            → hmacHex
 *   java.aesEncodeToBase64Str → aesEncryptBase64
 *   java.aesBase64DecodeStr → aesDecryptBase64
 *   java.aesDecodeToByteArray → aesDecryptToBytes
 *   java.rsaEncode / rsaDecode → rsaEncryptBase64 / rsaDecryptBase64
 *   java.desDecodeToByteArray → desDecryptBytes
 *   md5Encode / md5Encode16 系列**不在这里**，留在 Codec.ets（本文件只复用它的 hex / base64 / UTF-8 通路）
 *
 * ────────────────────────── 与 Kotlin 侧的差异（都是平台能力换实现，不是功能省略） ──────────────────────────
 *
 * 1) java.security.MessageDigest / javax.crypto.Mac / javax.crypto.Cipher
 *    → @kit.CryptoArchitectureKit（createMd / createMac / createCipher / createSymKeyGenerator /
 *      createAsyKeyGenerator / createRandom），全部走 *Sync 同步通路。
 *    散列算法名与 JDK 基本一致（MD5 / SHA1 / SHA256 / SHA384 / SHA512），这里额外做名字归一化，
 *    以吃掉 'SHA-256' / 'sha_256' / 'HmacSHA256'（JS 侧 HMacHex 的写法）这些别名。
 *
 * 2) **HMAC-MD5 例外**：鸿蒙的 MAC 规格只覆盖 HMAC-SHA1/SHA224/SHA256/SHA384/SHA512/SM3，
 *    没有 HMAC-MD5；而书源里 `java.HMacHex("HmacMD5", ...)` 很常见。
 *    所以 MD5 走本文件里按 RFC 2104 手写的 HMAC（底层仍用系统 Md 算 MD5），其余算法走系统 Mac。
 *    这不是降级：结果与 JDK Mac.getInstance("HmacMD5") 逐字节一致。
 *
 * 3) **单 DES 不是原生能力**：鸿蒙密码框架只有 3DES（transformation 里的 `3DES192`），没有单 DES。
 *    这里用「3DES-EDE + K1=K2=K3」实现单 DES —— DES-EDE 三次变换在三个子密钥相同时数学上恒等于单 DES，
 *    所以 8 字节密钥的 `DES/ECB/PKCS5Padding` 语义是**真实现**，不是假装支持。
 *    密钥长度→形态的换算与 legado `SymmetricCryptoAndroid.normalizedKey()` 对齐：
 *      8 字节  → 单 DES（扩成 K1K2K3 相同，24 字节）      >24 字节 → 截断前 24 字节（legado 行为）
 *      16 字节 → 2-key 3DES（扩成 K1K2K1，24 字节）
 *      24 字节 → 3-key 3DES 原样
 *
 * 4) 默认 transformation 与 legado 一致：算法名里**没有 '/'** 时按 `算法/ECB/PKCS5Padding` 处理
 *    （见 SymmetricCryptoAndroid 构造函数）。本文件对应的规则：
 *      · mode 传 '' 时：给了 iv → CBC，没给 iv → ECB；padding 一律默认 PKCS7（与 PKCS5 同实现）
 *      · mode 可传 'CBC' / 'ECB'，也可直接传 Java 风格整串 'AES/CBC/PKCS7Padding'
 *
 * 5) **RSA 密钥的 PEM 解析自己实现**：Kotlin 那边 KeyFactory 吃 X509/PKCS8 的**DER**字节，
 *    书源 JS 却常传 PEM 文本。这里做容错解析：去 header/footer、去空白换行、base64 解码，
 *    并能自动识别四种形态：SPKI（BEGIN PUBLIC KEY）/ PKCS1 公钥（BEGIN RSA PUBLIC KEY）/
 *    PKCS8（BEGIN PRIVATE KEY）/ PKCS1 私钥（BEGIN RSA PRIVATE KEY）；后两者会现包一层
 *    PKCS8 / SPKI 的 DER 壳再交给系统（因为鸿蒙只吃 SPKI 与 PKCS8）。
 *    RSA 密钥位数从 DER 的模数字节里算出来，用于拼 transformation（'RSA2048|PKCS1' 这种串必须带位数）。
 *
 * 6) RSA 分段：legado 在明文超过「模长-11」时按块 doFinal 再拼接，这里照做
 *    （鸿蒙 doFinalSync 每次做完会清空 Cipher，所以每块前重新 initSync）。
 *    密文输入侧同样按模长切块，兼容 Java 那边分块产生的密文。
 *
 * 7) 不支持的能力明确报错，不静默降级：GCM/CTR/OFB/CFB（需要 AeadParamsSpec，本文件只做 block 模式）、
 *    ZeroPadding/ISO10126、SHA3 系列、用公钥做 RSA 解密（那是验签语义，不是解密）。
 *
 * ────────────────────────── 失败契约（全文件统一） ──────────────────────────
 *
 * 成功：直接返回结果值（string / Uint8Array / boolean）。
 * 失败：一律 `throw new Error(...)`，message 形如 `Crypto.<函数名>: <原因>（<上下文>）`，
 *       平台抛的 BusinessError 会被翻译成 `code=xxx, message` 拼在末尾。
 *       返回 null / 空串表示失败这种歧义写法在加密里最危险（密文空串和「算错」分不出来），一律不用。
 */

import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Codec } from './Codec';

/** 密钥/数据的入参形态：字符串按 UTF-8 转字节，或直接给字节数组 */
export type BytesLike = string | Uint8Array;

/** AES 分组长度（字节） */
const AES_BLOCK_SIZE: number = 16;
/** DES / 3DES 分组长度（字节） */
const DES_BLOCK_SIZE: number = 8;
/** RSA PKCS1 v1.5 加密的固定开销（11 字节），单块明文上限 = 模长 - 11 */
const RSA_PKCS1_OVERHEAD: number = 11;
/** RSA OAEP-SHA256 的固定开销（2*32 + 2 = 66 字节） */
const RSA_OAEP_SHA256_OVERHEAD: number = 66;
/** 鸿蒙 AsyKeyGenerator / createCipher 认识的 RSA 位长 */
const RSA_KEY_BITS: number[] = [1024, 2048, 3072, 4096, 8192];
/** 允许的摘要算法（鸿蒙 Md 规格内的子集，归一化后的名字） */
const DIGEST_NAMES: string[] = ['MD5', 'SHA1', 'SHA224', 'SHA256', 'SHA384', 'SHA512', 'SM3'];
/** 允许的 block 加密模式（CBC 需要 iv，ECB 不需要） */
const BLOCK_MODES: string[] = ['CBC', 'ECB'];
/** 需要明确报「不支持」的流/认证模式（需要 AeadParamsSpec 或额外计数器处理） */
const UNSUPPORTED_MODES: string[] = ['GCM', 'CCM', 'CTR', 'OFB', 'CFB', 'CTS', 'XTS'];

/** DER 里的 rsaEncryption OID：1.2.840.113549.1.1.1（含 tag/len） */
const DER_OID_RSA: number[] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01];
/** DER NULL */
const DER_NULL: number[] = [0x05, 0x00];
/** DER INTEGER 0（PKCS8 的 version 字段） */
const DER_INT_ZERO: number[] = [0x02, 0x01, 0x00];
/** DER 各 tag */
const DER_TAG_INTEGER: number = 0x02;
const DER_TAG_BIT_STRING: number = 0x03;
const DER_TAG_OCTET_STRING: number = 0x04;
const DER_TAG_SEQUENCE: number = 0x30;

/** 加密/解密方向：CBC 还是 ECB、要不要 PKCS7 填充 */
interface CipherModeSpec {
  /** 'CBC' | 'ECB' */
  mode: string;
  /** 'PKCS7' | 'NoPadding' */
  padding: string;
}

/** 对称密钥规格：鸿蒙的 SymKeyGenerator 名字里带位长，必须先根据密钥字节长度选生成器 */
interface SymKeySpec {
  /** 'AES128' | 'AES192' | 'AES256' | '3DES192' */
  genName: string;
  /** 归一化后的密钥字节（AES 必须 16/24/32；3DES 统一成 24） */
  bytes: Uint8Array;
}

/** DER TLV 元素在缓冲区里的位置 */
interface DerNode {
  /** tag 字节 */
  tag: number;
  /** 内容起始偏移（已跳过 tag 与长度域） */
  start: number;
  /** 内容长度 */
  length: number;
  /** 整个元素结束偏移（不含） */
  end: number;
}

/** 解析后的 RSA 密钥材料 */
interface ParsedRsaKey {
  /** 'public' | 'private' */
  kind: string;
  /** 'spki' | 'pkcs1pub' | 'pkcs8' | 'pkcs1pri' */
  form: string;
  /** 原始 DER（未改装） */
  der: Uint8Array;
  /** 模数位长（1024 / 2048 / 3072 …） */
  bits: number;
}

/** 系统密钥对象 + 位长 */
interface RsaKeyHandle {
  /** 转换后的公钥（解密封装里可能为 null） */
  pubKey: cryptoFramework.PubKey | null;
  /** 转换后的私钥（加密封装里可能为 null） */
  priKey: cryptoFramework.PriKey | null;
  /** 模数位长 */
  bits: number;
}

/**
 * 加密工具：摘要 / HMAC / AES / DES(3DES) / RSA / 随机数。
 * 全部为无状态静态方法（对应 Kotlin 里的 object / 顶层函数），不持有全局可变状态。
 */
export class Crypto {
  // ────────────────────────── 入参归一化 ──────────────────────────

  /** 密钥/数据入参统一转字节：string 按 UTF-8，Uint8Array 复制一份（避免调用方后续改动影响运算） */
  static toBytes(input: BytesLike): Uint8Array {
    if (typeof input === 'string') {
      return Codec.utf8Bytes(input);
    }
    const out: Uint8Array = new Uint8Array(input.length);
    for (let i = 0; i < input.length; i++) {
      out[i] = input[i];
    }
    return out;
  }

  /** 字符串或字节 → hex（调试/日志用；正式摘要见 digestHex） */
  static toHex(input: BytesLike): string {
    return Codec.toHex(Crypto.toBytes(input));
  }

  // ────────────────────────── 摘要（digestHex） ──────────────────────────

  /**
   * 摘要 → 十六进制串。algorithm 支持 MD5 / SHA1 / SHA224 / SHA256 / SHA384 / SHA512 / SM3
   * （大小写无关，'SHA-256'、'sha_256' 这类写法也能吃）。upper=true 返回大写 hex。
   * 对应 java.digestHex。
   */
  static digestHex(algorithm: string, data: BytesLike, upper: boolean = false): string {
    const bytes: Uint8Array = Crypto.digestBytes(algorithm, data);
    return upper ? Codec.toHexUpper(bytes) : Codec.toHex(bytes);
  }

  /** 摘要 → 字节数组（digestHex 的底层） */
  static digestBytes(algorithm: string, data: BytesLike): Uint8Array {
    const algName: string = Crypto.normalizeDigest('digestBytes', algorithm);
    const input: Uint8Array = Crypto.toBytes(data);
    return Crypto.mdDigest('digestBytes', algName, input);
  }

  /** 摘要 → base64（个别书源接口要 base64 而不是 hex） */
  static digestBase64(algorithm: string, data: BytesLike): string {
    return Codec.base64EncodeBytes(Crypto.digestBytes(algorithm, data));
  }

  // ────────────────────────── HMAC（hmacHex） ──────────────────────────

  /**
   * HMAC → 十六进制串。algorithm 支持 HmacMD5 / HmacSHA1 / HmacSHA256 / HmacSHA384 / HmacSHA512
   * （'HMAC-MD5'、'HmacSha1' 等别名均可）。对应 java.HMacHex。
   */
  static hmacHex(algorithm: string, key: BytesLike, data: BytesLike, upper: boolean = false): string {
    const bytes: Uint8Array = Crypto.hmacBytes(algorithm, key, data);
    return upper ? Codec.toHexUpper(bytes) : Codec.toHex(bytes);
  }

  /** HMAC → 字节数组 */
  static hmacBytes(algorithm: string, key: BytesLike, data: BytesLike): Uint8Array {
    const algName: string = Crypto.normalizeDigest('hmacBytes', algorithm);
    const keyBytes: Uint8Array = Crypto.toBytes(key);
    const input: Uint8Array = Crypto.toBytes(data);
    if (keyBytes.length === 0) {
      throw Crypto.err('hmacBytes', '密钥为空（HMAC 不允许多种空密钥语义，请显式给 key）');
    }
    if (algName === 'MD5') {
      // 鸿蒙 MAC 规格里没有 HMAC-MD5，走 RFC 2104 手写通路（底层仍是系统的 MD5）
      return Crypto.hmacRfc2104('hmacBytes', algName, keyBytes, input);
    }
    try {
      const mac: cryptoFramework.Mac = cryptoFramework.createMac(algName);
      const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('HMAC');
      const keyBlob: cryptoFramework.DataBlob = { data: keyBytes };
      const symKey: cryptoFramework.SymKey = gen.convertKeySync(keyBlob);
      mac.initSync(symKey);
      if (input.length > 0) {
        const inBlob: cryptoFramework.DataBlob = { data: input };
        mac.updateSync(inBlob);
      }
      const out: cryptoFramework.DataBlob = mac.doFinalSync();
      return out.data;
    } catch (e) {
      throw Crypto.errWithCause('hmacBytes', `HMAC-${algName} 计算失败`, e as Object);
    }
  }

  /** HMAC → base64 */
  static hmacBase64(algorithm: string, key: BytesLike, data: BytesLike): string {
    return Codec.base64EncodeBytes(Crypto.hmacBytes(algorithm, key, data));
  }

  // ────────────────────────── AES ──────────────────────────

  /**
   * AES 加密 → base64。对应 java.aesEncodeToBase64Str。
   * @param plain 明文（string 按 UTF-8；也可直接给字节）
   * @param key 密钥，16/24/32 字节（分别对应 AES-128/192/256）
   * @param mode '' 表示自动：有 iv → CBC，无 iv → ECB；也可传 'CBC'/'ECB' 或 'AES/CBC/PKCS7Padding'
   * @param iv CBC 的向量，必须 16 字节（ECB 会忽略）
   */
  static aesEncryptBase64(plain: BytesLike, key: BytesLike, mode: string = '', iv: BytesLike = ''): string {
    return Codec.base64EncodeBytes(Crypto.aesEncryptBytes(plain, key, mode, iv));
  }

  /** AES 解密 base64 密文 → 明文字符串（UTF-8）。对应 java.aesBase64DecodeStr */
  static aesDecryptBase64(cipher: string, key: BytesLike, mode: string = '', iv: BytesLike = ''): string {
    return Codec.utf8String(Crypto.aesDecryptToBytes(cipher, key, mode, iv));
  }

  /** AES 解密 base64 密文 → 明文字节。对应 java.aesDecodeToByteArray */
  static aesDecryptToBytes(cipher: string, key: BytesLike, mode: string = '', iv: BytesLike = ''): Uint8Array {
    const raw: Uint8Array = Crypto.decodeCipherText('aesDecryptToBytes', cipher);
    return Crypto.aesDecryptBytes(raw, key, mode, iv);
  }

  /** AES 加密 → 字节 */
  static aesEncryptBytes(plain: BytesLike, key: BytesLike, mode: string = '', iv: BytesLike = ''): Uint8Array {
    const spec: SymKeySpec = Crypto.aesKey('aesEncryptBytes', key);
    return Crypto.symCrypto('aesEncryptBytes', spec, cryptoFramework.CryptoMode.ENCRYPT_MODE,
      Crypto.toBytes(plain), mode, iv, AES_BLOCK_SIZE);
  }

  /** AES 解密原始密文字节 → 明文字节 */
  static aesDecryptBytes(cipher: Uint8Array, key: BytesLike, mode: string = '', iv: BytesLike = ''): Uint8Array {
    const spec: SymKeySpec = Crypto.aesKey('aesDecryptBytes', key);
    return Crypto.symCrypto('aesDecryptBytes', spec, cryptoFramework.CryptoMode.DECRYPT_MODE,
      cipher, mode, iv, AES_BLOCK_SIZE);
  }

  // ────────────────────────── DES / 3DES ──────────────────────────

  /**
   * DES 解密 → 明文字节。对应 java.desDecodeToByteArray。
   * 密钥 8 字节 = 单 DES（用 3DES-EDE 三钥相同实现，数学等价），16 字节 = 2-key 3DES，24 字节 = 3-key 3DES。
   * mode 默认与 legado 一致（无 '/' 时 ECB）；'CBC' 需要 8 字节 iv。
   */
  static desDecryptBytes(cipher: Uint8Array, key: BytesLike, mode: string = '', iv: BytesLike = ''): Uint8Array {
    const spec: SymKeySpec = Crypto.desKey('desDecryptBytes', key);
    return Crypto.symCrypto('desDecryptBytes', spec, cryptoFramework.CryptoMode.DECRYPT_MODE,
      cipher, mode, iv, DES_BLOCK_SIZE);
  }

  /** DES/3DES 加密 → 字节（补齐出的对称能力，方便自测 round-trip） */
  static desEncryptBytes(plain: BytesLike, key: BytesLike, mode: string = '', iv: BytesLike = ''): Uint8Array {
    const spec: SymKeySpec = Crypto.desKey('desEncryptBytes', key);
    return Crypto.symCrypto('desEncryptBytes', spec, cryptoFramework.CryptoMode.ENCRYPT_MODE,
      Crypto.toBytes(plain), mode, iv, DES_BLOCK_SIZE);
  }

  /** DES/3DES 解密 base64 密文 → 明文字符串 */
  static desDecryptBase64(cipher: string, key: BytesLike, mode: string = '', iv: BytesLike = ''): string {
    const raw: Uint8Array = Crypto.decodeCipherText('desDecryptBase64', cipher);
    return Codec.utf8String(Crypto.desDecryptBytes(raw, key, mode, iv));
  }

  // ────────────────────────── RSA ──────────────────────────

  /**
   * RSA 加密 → base64。对应 java.rsaEncode。
   * @param plain 明文（string 按 UTF-8）
   * @param keyPem 公钥 PEM（SPKI 或 PKCS1 均可，有无 header 都能吃）；给私钥也能用（自动取公钥）
   * @param padding 'PKCS1'（PKCS1 v1.5，默认）/ 'OAEP'（OAEP-SHA256）/ 'NoPadding'
   * 明文超过「模长-11」时按块加密后拼接，与 legado AsymmetricCrypto 一致。
   */
  static rsaEncryptBase64(plain: BytesLike, keyPem: string, padding: string = 'PKCS1'): string {
    return Codec.base64EncodeBytes(Crypto.rsaEncryptBytes(plain, keyPem, padding));
  }

  /** RSA 加密 → 字节 */
  static rsaEncryptBytes(plain: BytesLike, keyPem: string, padding: string = 'PKCS1'): Uint8Array {
    return Crypto.rsaCrypto('rsaEncryptBytes', Crypto.toBytes(plain), keyPem, padding, true);
  }

  /**
   * RSA 解密 base64/hex 密文 → 明文字符串（UTF-8）。对应 java.rsaDecode。
   * 入参容忍：偶数长度纯 hex 当 hex 解，否则当 base64 解（与 legado AsymmetricCrypto.decode 同规则）。
   * @param keyPem 私钥 PEM（PKCS8 或 PKCS1 均可，有无 header 都能吃）
   */
  static rsaDecryptBase64(cipher: string, keyPem: string, padding: string = 'PKCS1'): string {
    return Codec.utf8String(Crypto.rsaDecryptBytes(cipher, keyPem, padding));
  }

  /** RSA 解密 → 字节（密文可传 base64/hex 字符串或原始字节） */
  static rsaDecryptBytes(cipher: BytesLike, keyPem: string, padding: string = 'PKCS1'): Uint8Array {
    const raw: Uint8Array = typeof cipher === 'string'
      ? Crypto.decodeCipherText('rsaDecryptBytes', cipher)
      : cipher;
    return Crypto.rsaCrypto('rsaDecryptBytes', raw, keyPem, padding, false);
  }

  // ────────────────────────── 随机数 / UUID ──────────────────────────

  /** n 字节强随机数（系统 CSPRNG） */
  static randomBytes(n: number): Uint8Array {
    const len: number = Math.floor(n);
    if (!(len > 0)) {
      throw Crypto.err('randomBytes', `长度必须是正整数，实际 ${n}`);
    }
    try {
      const random: cryptoFramework.Random = cryptoFramework.createRandom();
      return random.generateRandomSync(len).data;
    } catch (e) {
      throw Crypto.errWithCause('randomBytes', `生成 ${len} 字节随机数失败`, e as Object);
    }
  }

  /** n 字节随机数 → 小写 hex（书源里做随机串/token 常用） */
  static randomHex(n: number): string {
    return Codec.toHex(Crypto.randomBytes(n));
  }

  /** RFC 4122 version 4 UUID（小写带连字符） */
  static uuidV4(): string {
    try {
      return util.generateRandomUUID(true);
    } catch (e) {
      // 极端情况（熵池不可用）下退回自建 v4，保证返回值语义一致
      const b: Uint8Array = Crypto.randomBytes(16);
      b[6] = ((b[6] & 0x0F) | 0x40) & 0xFF;
      b[8] = ((b[8] & 0x3F) | 0x80) & 0xFF;
      const hex: string = Codec.toHex(b);
      return `${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}`;
    }
  }

  /** 定长比较（防计时侧信道；登录签名串比对用），长度不同直接 false */
  static constantTimeEquals(a: BytesLike, b: BytesLike): boolean {
    const x: Uint8Array = Crypto.toBytes(a);
    const y: Uint8Array = Crypto.toBytes(b);
    if (x.length !== y.length) {
      return false;
    }
    let diff: number = 0;
    for (let i = 0; i < x.length; i++) {
      diff |= (x[i] ^ y[i]) & 0xFF;
    }
    return diff === 0;
  }

  // ══════════════════════ 以下是内部实现 ══════════════════════

  // ────────────────────────── 摘要 / HMAC 内部 ──────────────────────────

  /**
   * 名字归一化：'sha-256' / 'SHA_256' / 'HmacSHA256' / 'Hmac-MD5' → 'SHA256' / 'MD5'。
   * 归一化后不在 DIGEST_NAMES 白名单里的（SHA3-256、BLAKE2、CRC32…）明确报不支持。
   */
  private static normalizeDigest(fn: string, algorithm: string): string {
    if (algorithm === null || algorithm === undefined || algorithm.length === 0) {
      throw Crypto.err(fn, 'algorithm 为空');
    }
    let name: string = algorithm.trim().toUpperCase().replace(/[\s_\-]/g, '');
    if (name.startsWith('HMAC')) {
      name = name.substring(4);
    }
    if (name === 'SHA') {
      // JDK 里 'SHA' 等价于 SHA-1，但鸿蒙只认全名，这里按 JDK 语义映射
      name = 'SHA1';
    }
    for (const one of DIGEST_NAMES) {
      if (one === name) {
        return name;
      }
    }
    throw Crypto.err(fn, `不支持的摘要算法 "${algorithm}"（支持 ${DIGEST_NAMES.join(' / ')}）`);
  }

  /**
   * 摘要计算（MD5/SHA 系列）。
   * 与 Codec.digestBytes 的区别只有两点：算法名已归一化 + 空输入不再调 updateSync
   * （声明里 updateSync 收 DataBlob，空 Uint8Array 的语义没写清；而 HMAC 的 ipad/opad 通路有时会喂空数据）。
   * 非空输入直接复用 Codec 的 createMd 通路，不重复实现。
   */
  private static mdDigest(fn: string, algName: string, bytes: Uint8Array): Uint8Array {
    if (bytes.length > 0) {
      try {
        return Codec.digestBytes(algName, bytes);
      } catch (e) {
        throw Crypto.errWithCause(fn, `${algName} 摘要失败`, e as Object);
      }
    }
    try {
      const md: cryptoFramework.Md = cryptoFramework.createMd(algName);
      return md.digestSync().data;
    } catch (e) {
      throw Crypto.errWithCause(fn, `${algName} 空数据摘要失败`, e as Object);
    }
  }

  /** 分组长度（HMAC 用；SHA-384/512 是 128 字节块，其余 64） */
  private static digestBlockSize(algName: string): number {
    if (algName === 'SHA384' || algName === 'SHA512') {
      return 128;
    }
    return 64;
  }

  /** RFC 2104 HMAC：H((K ^ opad) || H((K ^ ipad) || data))，用系统 Md 做底层散列 */
  private static hmacRfc2104(fn: string, algName: string, key: Uint8Array, data: Uint8Array): Uint8Array {
    const blockSize: number = Crypto.digestBlockSize(algName);
    let k: Uint8Array = key;
    if (k.length > blockSize) {
      k = Crypto.mdDigest(fn, algName, k);
    }
    const ipad: Uint8Array = new Uint8Array(blockSize);
    const opad: Uint8Array = new Uint8Array(blockSize);
    for (let i = 0; i < blockSize; i++) {
      const kb: number = i < k.length ? (k[i] & 0xFF) : 0;
      ipad[i] = (kb ^ 0x36) & 0xFF;
      opad[i] = (kb ^ 0x5C) & 0xFF;
    }
    const inner: Uint8Array = Crypto.mdDigest(fn, algName, Crypto.concat([ipad, data]));
    return Crypto.mdDigest(fn, algName, Crypto.concat([opad, inner]));
  }

  // ────────────────────────── 对称加解密内部 ──────────────────────────

  /** AES 密钥：必须是 16/24/32 字节，按长度选具体生成器（legado 也不给 AES 做补齐/截断） */
  private static aesKey(fn: string, key: BytesLike): SymKeySpec {
    const bytes: Uint8Array = Crypto.toBytes(key);
    if (bytes.length === 16) {
      return { genName: 'AES128', bytes: bytes };
    }
    if (bytes.length === 24) {
      return { genName: 'AES192', bytes: bytes };
    }
    if (bytes.length === 32) {
      return { genName: 'AES256', bytes: bytes };
    }
    throw Crypto.err(fn,
      `AES 密钥必须 16/24/32 字节（AES-128/192/256），实际 ${bytes.length} 字节；` +
        'legado 对 AES 不做补齐，请调用方自行派生（如取 md5 的 16 字节）');
  }

  /**
   * DES/3DES 密钥归一化，规则见文件头第 3 条：
   * 8 → 单 DES（K1K2K3 相同）、16 → 2-key 3DES（K1K2K1）、24 → 3-key 3DES、>24 → 截断前 24（legado 行为）。
   */
  private static desKey(fn: string, key: BytesLike): SymKeySpec {
    const raw: Uint8Array = Crypto.toBytes(key);
    if (raw.length === 8) {
      return { genName: '3DES192', bytes: Crypto.concat([raw, raw, raw]) };
    }
    if (raw.length === 16) {
      const k1: Uint8Array = Crypto.slice(raw, 0, 8);
      const k2: Uint8Array = Crypto.slice(raw, 8, 16);
      return { genName: '3DES192', bytes: Crypto.concat([k1, k2, k1]) };
    }
    if (raw.length >= 24) {
      // legado normalizedKey(): DESede 密钥超过 24 字节时取前 24
      return { genName: '3DES192', bytes: Crypto.slice(raw, 0, 24) };
    }
    throw Crypto.err(fn, `DES/3DES 密钥必须 8/16/24 字节，实际 ${raw.length} 字节`);
  }

  /**
   * 解析 mode 参数。允许三种写法：
   *   ''                        → 有 iv 走 CBC，无 iv 走 ECB（对应 legado「无 '/' 时 ECB」的默认）
   *   'CBC' / 'ECB'             → 只给模式，填充默认 PKCS7
   *   'AES/CBC/PKCS7Padding'    → Java 风格整串，算法段被忽略（算法由调用函数决定）
   * 另外 'NoPadding' / 'PKCS5Padding' / 'PKCS7Padding' 都认；GCM/CTR/OFB/CFB 与 ZeroPadding 明确报不支持。
   */
  private static parseMode(fn: string, mode: string, hasIv: boolean): CipherModeSpec {
    let chosen: string = '';
    let padding: string = 'PKCS7';
    const text: string = mode === null || mode === undefined ? '' : mode.trim();
    if (text.length === 0) {
      return { mode: hasIv ? 'CBC' : 'ECB', padding: 'PKCS7' };
    }
    const parts: string[] = text.toUpperCase().split('/');
    for (let i = 0; i < parts.length; i++) {
      const part: string = parts[i].trim();
      if (part.length === 0) {
        continue;
      }
      let matched: boolean = false;
      for (const m of BLOCK_MODES) {
        if (part === m) {
          chosen = m;
          matched = true;
          break;
        }
      }
      if (matched) {
        continue;
      }
      for (const m of UNSUPPORTED_MODES) {
        if (part === m) {
          throw Crypto.err(fn, `NOT_IMPLEMENTED: 模式 ${m} 不在本模块范围内（只做 ECB/CBC + PKCS7/NoPadding）`);
        }
      }
      if (part === 'NOPADDING' || part === 'NONE') {
        padding = 'NoPadding';
        continue;
      }
      if (part.indexOf('PKCS5') >= 0 || part.indexOf('PKCS7') >= 0) {
        padding = 'PKCS7';
        continue;
      }
      if (part.indexOf('ZEROPADDING') >= 0 || part.indexOf('ZERO') >= 0 || part.indexOf('ISO10126') >= 0) {
        throw Crypto.err(fn, `NOT_IMPLEMENTED: 填充方式 ${part} 鸿蒙密码框架不提供`);
      }
      // 剩下的当算法段（AES / DES / DESede / 3DES / AES128…）忽略：算法由本文件的函数决定
      if (part === 'AES' || part === 'DES' || part === 'DESEDE' || part === 'TRIPLEDES' ||
        part === '3DES' || part === 'RSA' || part.startsWith('AES') || part.startsWith('3DES')) {
        continue;
      }
      throw Crypto.err(fn, `无法识别的 mode 段 "${part}"（整串 "${mode}"）`);
    }
    if (chosen.length === 0) {
      chosen = hasIv ? 'CBC' : 'ECB';
    }
    return { mode: chosen, padding: padding };
  }

  /**
   * AES / 3DES 共用的对称加解密主干。
   * transformation 用 `spec.genName`（AES128/AES192/AES256/3DES192）拼 —— 鸿蒙的 createCipher 要求
   * 算法段**必须带密钥位长**，只写 'AES' / '3DES' 会抛 801。
   */
  private static symCrypto(fn: string, spec: SymKeySpec,
    opMode: cryptoFramework.CryptoMode, input: Uint8Array,
    mode: string, iv: BytesLike, blockSize: number): Uint8Array {
    const ivBytes: Uint8Array = Crypto.toBytes(iv);
    const modeSpec: CipherModeSpec = Crypto.parseMode(fn, mode, ivBytes.length > 0);
    const isEncrypt: boolean = opMode === cryptoFramework.CryptoMode.ENCRYPT_MODE;

    if (!isEncrypt && input.length === 0) {
      throw Crypto.err(fn, '密文为空');
    }
    if (modeSpec.mode === 'CBC' && ivBytes.length !== blockSize) {
      throw Crypto.err(fn,
        `CBC 需要 ${blockSize} 字节 iv，实际 ${ivBytes.length} 字节（ECB 可省略 iv，传 mode='ECB'）`);
    }
    if (modeSpec.padding === 'NoPadding' && input.length % blockSize !== 0) {
      throw Crypto.err(fn, `NoPadding 要求数据长度是 ${blockSize} 的整数倍，实际 ${input.length} 字节`);
    }

    const transformation: string = `${spec.genName}|${modeSpec.mode}|${modeSpec.padding}`;
    let params: cryptoFramework.ParamsSpec | null = null;
    if (modeSpec.mode === 'CBC') {
      const ivBlob: cryptoFramework.DataBlob = { data: ivBytes };
      const ivSpec: cryptoFramework.IvParamsSpec = { algName: 'IvParamsSpec', iv: ivBlob };
      params = ivSpec;
    }

    try {
      const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator(spec.genName);
      const keyBlob: cryptoFramework.DataBlob = { data: spec.bytes };
      const symKey: cryptoFramework.SymKey = gen.convertKeySync(keyBlob);
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher(transformation);
      // 由调用方决定是否调用 setCipherSpec（本文件只用 PKCS1/NoPadding，不需要额外 spec）
      cipher.initSync(opMode, symKey, params);
      const inBlob: cryptoFramework.DataBlob | null = input.length > 0 ? { data: input } : null;
      const out: cryptoFramework.DataBlob | null = cipher.doFinalSync(inBlob);
      if (out === null) {
        throw Crypto.err(fn, `${transformation} doFinalSync 返回空（输入 ${input.length} 字节）`);
      }
      Crypto.clearSymKey(symKey);
      return out.data;
    } catch (e) {
      if (e instanceof Error && e.message.startsWith('Crypto.')) {
        throw e as Error;
      }
      throw Crypto.errWithCause(fn,
        `${transformation} ${isEncrypt ? '加密' : '解密'}失败（输入 ${input.length} 字节，` +
          `密钥 ${spec.bytes.length} 字节，密钥派生 ${spec.genName}）`, e as Object);
    }
  }

  /** 用完清掉对称密钥内存；失败不影响本次结果，不往上抛 */
  private static clearSymKey(key: cryptoFramework.SymKey): void {
    try {
      key.clearMem();
    } catch (e) {
      // clearMem 在极少数实现上会抛 17620001，与加解密结果无关，这里只做尽力而为
    }
  }

  /** 密文入参解码：偶数长度纯 hex → hex；否则 base64（宽容空白/换行/URL-safe，见 Codec） */
  private static decodeCipherText(fn: string, text: string): Uint8Array {
    if (text === null || text === undefined) {
      throw Crypto.err(fn, '密文为 null');
    }
    const src: string = text.trim();
    if (src.length === 0) {
      throw Crypto.err(fn, '密文为空');
    }
    if (src.length % 2 === 0 && Codec.isHex(src)) {
      return Codec.fromHex(src);
    }
    return Codec.base64DecodeBytes(src);
  }

  // ────────────────────────── RSA 内部 ──────────────────────────

  /** 'PKCS1' / 'PKCS1_v1_5' / 'PKCS1Padding' → 'PKCS1'；'OAEP' → 'PKCS1_OAEP|SHA256|MGF1_SHA256' */
  private static rsaPaddingName(fn: string, padding: string): string {
    const raw: string = (padding === null || padding === undefined ? '' : padding).trim().toUpperCase()
      .replace(/[\s_\-]/g, '');
    if (raw.length === 0 || raw === 'PKCS1' || raw === 'PKCS1V15' || raw === 'PKCS1PADDING') {
      return 'PKCS1';
    }
    if (raw === 'OAEP' || raw === 'OAEPPADDING' || raw === 'PKCS1OAEP' || raw.startsWith('OAEPWITH')) {
      return 'PKCS1_OAEP|SHA256|MGF1_SHA256';
    }
    if (raw === 'NOPADDING') {
      return 'NoPadding';
    }
    throw Crypto.err(fn, `不支持的 RSA 填充 "${padding}"（支持 PKCS1 / OAEP / NoPadding）`);
  }

  /** 单块明/密文的最大字节数（按填充方式算） */
  private static rsaBlockSize(keyBytes: number, paddingName: string, encrypting: boolean): number {
    if (!encrypting) {
      return keyBytes;
    }
    if (paddingName === 'PKCS1') {
      return keyBytes - RSA_PKCS1_OVERHEAD;
    }
    if (paddingName === 'NoPadding') {
      return keyBytes;
    }
    return keyBytes - RSA_OAEP_SHA256_OVERHEAD;
  }

  /**
   * RSA 加密/解密主干：PEM 解析 → DER 归一化 → 按位长建 Cipher → 分块 doFinal 拼接。
   * encrypting=true 需要公钥（给私钥时自动取公钥）；false 需要私钥。
   */
  private static rsaCrypto(fn: string, input: Uint8Array, keyPem: string, padding: string,
    encrypting: boolean): Uint8Array {
    const padName: string = Crypto.rsaPaddingName(fn, padding);
    const parsed: ParsedRsaKey = Crypto.parsePemKey(fn, keyPem, encrypting);
    const keyHandle: RsaKeyHandle = Crypto.convertRsaKey(fn, parsed, encrypting);
    const bits: number = keyHandle.bits;
    if (bits <= 0) {
      throw Crypto.err(fn, `无法确定 RSA 密钥位长（PEM 形态 ${parsed.form}）`);
    }
    const keyBytes: number = Math.floor((bits + 7) / 8);
    const blockSize: number = Crypto.rsaBlockSize(keyBytes, padName, encrypting);
    if (blockSize <= 0) {
      throw Crypto.err(fn, `${bits} 位密钥配 ${padName} 填充没有可用空间`);
    }
    if (input.length === 0) {
      throw Crypto.err(fn, encrypting ? '明文为空' : '密文为空');
    }

    const transformation: string = `RSA${bits}|${padName}`;
    const opMode: cryptoFramework.CryptoMode = encrypting
      ? cryptoFramework.CryptoMode.ENCRYPT_MODE
      : cryptoFramework.CryptoMode.DECRYPT_MODE;
    const out: Uint8Array[] = [];
    try {
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher(transformation);
      let offset: number = 0;
      while (offset < input.length) {
        const take: number = Math.min(blockSize, input.length - offset);
        const chunk: Uint8Array = Crypto.slice(input, offset, offset + take);
        // 每次 doFinal 后 Cipher 会被清空（声明里的 NOTE），所以每块都要重新 init
        if (encrypting) {
          if (keyHandle.pubKey === null) {
            throw Crypto.err(fn, '加密缺少公钥');
          }
          cipher.initSync(opMode, keyHandle.pubKey, null);
        } else {
          if (keyHandle.priKey === null) {
            throw Crypto.err(fn, '解密缺少私钥');
          }
          cipher.initSync(opMode, keyHandle.priKey, null);
        }
        const inBlob: cryptoFramework.DataBlob = { data: chunk };
        const part: cryptoFramework.DataBlob | null = cipher.doFinalSync(inBlob);
        if (part === null) {
          throw Crypto.err(fn, `${transformation} 第 ${offset} 字节起的分块返回空`);
        }
        out.push(part.data);
        offset += take;
      }
    } catch (e) {
      if (e instanceof Error && e.message.startsWith('Crypto.')) {
        throw e;
      }
      throw Crypto.errWithCause(fn,
        `${transformation} ${encrypting ? '加密' : '解密'}失败（${input.length} 字节，单块上限 ${blockSize}，` +
          `${bits} 位密钥）`, e as Object);
    }
    const merged: Uint8Array = Crypto.concat(out);
    if (!encrypting && merged.length === 0) {
      throw Crypto.err(fn, `${transformation} 解密结果为空`);
    }
    return merged;
  }

  /** 把解析出的 DER 转成系统密钥对象；位长 guess 失败时按标准位长逐个试（声明里转换不校验规格） */
  private static convertRsaKey(fn: string, parsed: ParsedRsaKey, needPublic: boolean): RsaKeyHandle {
    const candidates: number[] = [];
    if (parsed.bits > 0) {
      candidates.push(parsed.bits);
    }
    for (const one of RSA_KEY_BITS) {
      let exists: boolean = false;
      for (const c of candidates) {
        if (c === one) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        candidates.push(one);
      }
    }

    const isPrivate: boolean = parsed.kind === 'private';
    const pubDer: cryptoFramework.DataBlob | null = isPrivate ? null : { data: Crypto.toSpki(fn, parsed) };
    const priDer: cryptoFramework.DataBlob | null = isPrivate ? { data: Crypto.toPkcs8(fn, parsed) } : null;

    let lastError: Object | null = null;
    for (const bits of candidates) {
      const genName: string = `RSA${bits}`;
      try {
        const gen: cryptoFramework.AsyKeyGenerator = cryptoFramework.createAsyKeyGenerator(genName);
        const pair: cryptoFramework.KeyPair = gen.convertKeySync(pubDer, priDer);
        const handle: RsaKeyHandle = {
          pubKey: pubDer === null ? null : pair.pubKey,
          priKey: priDer === null ? null : pair.priKey,
          bits: 0
        };
        // 位长以密钥对象为准（转换时不校验规格，实际位数可能与生成器名不同）
        handle.bits = Crypto.rsaKeyBits(fn, isPrivate ? handle.priKey : handle.pubKey, parsed.bits, bits);
        if (needPublic && handle.pubKey === null && handle.priKey !== null) {
          // 给的是私钥但要加密：用 PriKey.getPubKeySync 取公钥（@since 23）
          try {
            handle.pubKey = handle.priKey.getPubKeySync();
          } catch (e2) {
            throw Crypto.errWithCause(fn, '从私钥导出公钥失败', e2 as Object);
          }
        }
        return handle;
      } catch (e) {
        if (e instanceof Error && e.message.startsWith('Crypto.')) {
          throw e;
        }
        lastError = e as Object;
      }
    }
    throw Crypto.errWithCause(fn,
      `RSA 密钥转换失败（形态 ${parsed.form}，试过 ${candidates.join('/')} 位）`,
      lastError === null ? new Error('no candidate accepted') : lastError);
  }

  /** 密钥位长：优先用 Key.getKeySize()（@since 26.0.0），失败时退回 DER 推算值与生成器名 */
  private static rsaKeyBits(fn: string, key: cryptoFramework.Key | null, derBits: number,
    genBits: number): number {
    if (key !== null) {
      try {
        const size: number = key.getKeySize();
        if (size > 0) {
          return size;
        }
      } catch (e) {
        // getKeySize 在个别实现上可能抛 801，退回 DER 推算
      }
    }
    if (derBits > 0) {
      return derBits;
    }
    return genBits;
  }

  // ────────────────────────── PEM / DER ──────────────────────────

  /**
   * PEM/base64 容错解析：去 header/footer、去空白换行、base64 解码，再按 DER 结构判定形态。
   * 无 header 的裸 base64 也能吃（靠 DER 首元素结构猜）。
   */
  private static parsePemKey(fn: string, pem: string, needPublic: boolean): ParsedRsaKey {
    if (pem === null || pem === undefined || pem.trim().length === 0) {
      throw Crypto.err(fn, '密钥 PEM 为空');
    }
    const src: string = pem.trim();
    const labelMatch: RegExpMatchArray | null = src.match(/-----BEGIN ([A-Za-z0-9 ]+)-----/);
    let label: string = '';
    let body: string = src;
    if (labelMatch !== null) {
      label = labelMatch[1].trim().toUpperCase();
      body = src.replace(/-----BEGIN [A-Za-z0-9 ]+-----/g, '')
        .replace(/-----END [A-Za-z0-9 ]+-----/g, '');
    }
    body = body.replace(/[\s]/g, '');
    if (body.length === 0) {
      throw Crypto.err(fn, 'PEM 里没有 base64 内容');
    }
    const der: Uint8Array = Codec.base64DecodeBytes(body);
    if (der.length < 2) {
      throw Crypto.err(fn, 'PEM base64 解码结果过短，不是合法 DER');
    }

    // 形态判定：header 优先，header 缺失或分不清时看 DER 结构
    let form: string = '';
    if (label.indexOf('PRIVATE') >= 0) {
      form = label.indexOf('RSA PRIVATE') >= 0 ? 'pkcs1pri' : 'pkcs8';
    } else if (label.indexOf('PUBLIC') >= 0) {
      form = label.indexOf('RSA PUBLIC') >= 0 ? 'pkcs1pub' : 'spki';
    }
    const sniffed: string = Crypto.classifyDer(fn, der);
    if (form.length === 0) {
      form = sniffed;
    } else if (form !== sniffed) {
      // header 与结构冲突时以 DER 结构为准（现实里存在 header 写错的密钥文件）
      form = sniffed;
    }

    const kind: string = (form === 'spki' || form === 'pkcs1pub') ? 'public' : 'private';
    if (!needPublic && kind === 'public') {
      throw Crypto.err(fn,
        '解密需要私钥，传进来的是公钥 PEM（用公钥「解密」属于验签语义，本模块不提供）');
    }
    // needPublic && kind==='private' 是允许的：加密时先用 PriKey.getPubKeySync() 导出公钥
    const bits: number = Crypto.rsaModulusBits(fn, der, form);
    return { kind: kind, form: form, der: der, bits: bits };
  }

  /** 按 DER 结构判定 RSA 密钥形态 */
  private static classifyDer(fn: string, der: Uint8Array): string {
    const outer: DerNode | null = Crypto.derTryRead(der, 0);
    if (outer === null || outer.tag !== DER_TAG_SEQUENCE) {
      throw Crypto.err(fn, 'DER 首元素不是 SEQUENCE，不是 RSA 密钥');
    }
    const kids: DerNode[] = Crypto.derChildren(der, outer);
    if (kids.length === 0) {
      throw Crypto.err(fn, 'DER SEQUENCE 为空');
    }
    const first: DerNode = kids[0];
    if (first.tag === DER_TAG_SEQUENCE && kids.length >= 2 && kids[1].tag === DER_TAG_BIT_STRING) {
      return 'spki';
    }
    if (kids.length === 3 && first.tag === DER_TAG_INTEGER && kids[1].tag === DER_TAG_SEQUENCE &&
      kids[2].tag === DER_TAG_OCTET_STRING) {
      return 'pkcs8';
    }
    if (kids.length === 2 && first.tag === DER_TAG_INTEGER && kids[1].tag === DER_TAG_INTEGER) {
      return 'pkcs1pub';
    }
    if (kids.length >= 9 && first.tag === DER_TAG_INTEGER) {
      return 'pkcs1pri';
    }
    throw Crypto.err(fn, `无法识别的 DER 密钥结构（顶层 ${kids.length} 个元素）`);
  }

  /** 公钥统一成 SPKI（X.509 SubjectPublicKeyInfo）DER */
  private static toSpki(fn: string, parsed: ParsedRsaKey): Uint8Array {
    if (parsed.form === 'spki') {
      return parsed.der;
    }
    if (parsed.form !== 'pkcs1pub') {
      throw Crypto.err(fn, `不是公钥（形态 ${parsed.form}）`);
    }
    // AlgorithmIdentifier = SEQUENCE { OID rsaEncryption, NULL }
    const algId: Uint8Array = Crypto.derWrap(DER_TAG_SEQUENCE, Crypto.concat([
      Crypto.u8(DER_OID_RSA), Crypto.u8(DER_NULL)
    ]));
    // BIT STRING { 0 个未用位, RSAPublicKey }
    const bitString: Uint8Array = Crypto.derWrap(DER_TAG_BIT_STRING,
      Crypto.concat([Crypto.u8([0x00]), parsed.der]));
    return Crypto.derWrap(DER_TAG_SEQUENCE, Crypto.concat([algId, bitString]));
  }

  /** 私钥统一成 PKCS8（PrivateKeyInfo）DER */
  private static toPkcs8(fn: string, parsed: ParsedRsaKey): Uint8Array {
    if (parsed.form === 'pkcs8') {
      return parsed.der;
    }
    if (parsed.form !== 'pkcs1pri') {
      throw Crypto.err(fn, `不是私钥（形态 ${parsed.form}）`);
    }
    const algId: Uint8Array = Crypto.derWrap(DER_TAG_SEQUENCE, Crypto.concat([
      Crypto.u8(DER_OID_RSA), Crypto.u8(DER_NULL)
    ]));
    const octet: Uint8Array = Crypto.derWrap(DER_TAG_OCTET_STRING, parsed.der);
    return Crypto.derWrap(DER_TAG_SEQUENCE, Crypto.concat([
      Crypto.u8(DER_INT_ZERO), algId, octet
    ]));
  }

  /** 从 DER 里取出模数 INTEGER 的位长（用来拼 'RSA2048|PKCS1'） */
  private static rsaModulusBits(fn: string, der: Uint8Array, form: string): number {
    const outer: DerNode | null = Crypto.derTryRead(der, 0);
    if (outer === null) {
      return 0;
    }
    let target: DerNode = outer;
    let modulusIndex: number = 0;
    if (form === 'spki') {
      const kids: DerNode[] = Crypto.derChildren(der, outer);
      if (kids.length < 2 || kids[1].tag !== DER_TAG_BIT_STRING) {
        return 0;
      }
      // BIT STRING 内容首字节是未用位数，跳过它才是 RSAPublicKey
      const inner: DerNode | null = Crypto.derTryRead(der, kids[1].start + 1);
      if (inner === null) {
        return 0;
      }
      target = inner;
      modulusIndex = 0;
    } else if (form === 'pkcs8') {
      const kids: DerNode[] = Crypto.derChildren(der, outer);
      if (kids.length < 3 || kids[2].tag !== DER_TAG_OCTET_STRING) {
        return 0;
      }
      const inner: DerNode | null = Crypto.derTryRead(der, kids[2].start);
      if (inner === null) {
        return 0;
      }
      target = inner;
      modulusIndex = 1; // RSAPrivateKey: version, modulus, ...
    } else if (form === 'pkcs1pri') {
      modulusIndex = 1;
    }
    const kids: DerNode[] = Crypto.derChildren(der, target);
    if (kids.length <= modulusIndex) {
      return 0;
    }
    const bits: number = Crypto.intBitLength(der, kids[modulusIndex]);
    return bits > 0 && bits % 8 === 0 ? bits : (bits > 0 ? bits + (8 - bits % 8) : 0);
  }

  /** INTEGER 内容的有效位长（跳过前导 0x00 填充） */
  private static intBitLength(buf: Uint8Array, node: DerNode): number {
    let i: number = node.start;
    const end: number = node.start + node.length;
    while (i < end && (buf[i] & 0xFF) === 0) {
      i++;
    }
    if (i >= end) {
      return 0;
    }
    let bits: number = (end - i - 1) * 8;
    let v: number = buf[i] & 0xFF;
    while (v > 0) {
      bits++;
      v = v >> 1;
    }
    return bits;
  }

  /** 读一个 DER TLV，越界/长度非法返回 null */
  private static derTryRead(buf: Uint8Array, offset: number): DerNode | null {
    if (offset < 0 || offset + 2 > buf.length) {
      return null;
    }
    const tag: number = buf[offset] & 0xFF;
    let p: number = offset + 1;
    let len: number = buf[p] & 0xFF;
    p++;
    if ((len & 0x80) !== 0) {
      const n: number = len & 0x7F;
      if (n === 0 || n > 4 || p + n > buf.length) {
        return null;
      }
      len = 0;
      for (let i = 0; i < n; i++) {
        len = (len << 8) | (buf[p] & 0xFF);
        p++;
      }
    }
    const end: number = p + len;
    if (end > buf.length || len < 0) {
      return null;
    }
    return { tag: tag, start: p, length: len, end: end };
  }

  /** 取某个构造元素的直接子元素列表 */
  private static derChildren(buf: Uint8Array, parent: DerNode): DerNode[] {
    const out: DerNode[] = [];
    let off: number = parent.start;
    while (off < parent.end) {
      const node: DerNode | null = Crypto.derTryRead(buf, off);
      if (node === null || node.end <= off) {
        break;
      }
      out.push(node);
      off = node.end;
    }
    return out;
  }

  /** DER 长度域编码 */
  private static derLength(n: number): Uint8Array {
    if (n < 0x80) {
      return Crypto.u8([n]);
    }
    if (n <= 0xFF) {
      return Crypto.u8([0x81, n]);
    }
    if (n <= 0xFFFF) {
      return Crypto.u8([0x82, (n >> 8) & 0xFF, n & 0xFF]);
    }
    return Crypto.u8([0x83, (n >> 16) & 0xFF, (n >> 8) & 0xFF, n & 0xFF]);
  }

  /** 把一个内容体包成 DER TLV */
  private static derWrap(tag: number, body: Uint8Array): Uint8Array {
    const len: Uint8Array = Crypto.derLength(body.length);
    const out: Uint8Array = new Uint8Array(1 + len.length + body.length);
    out[0] = tag & 0xFF;
    for (let i = 0; i < len.length; i++) {
      out[1 + i] = len[i];
    }
    for (let i = 0; i < body.length; i++) {
      out[1 + len.length + i] = body[i];
    }
    return out;
  }

  // ────────────────────────── 字节工具 ──────────────────────────

  /** number[] → Uint8Array（ArkTS 下比 new Uint8Array([...]) 更稳） */
  private static u8(values: number[]): Uint8Array {
    const out: Uint8Array = new Uint8Array(values.length);
    for (let i = 0; i < values.length; i++) {
      out[i] = values[i] & 0xFF;
    }
    return out;
  }

  /** 拼接若干字节数组 */
  private static concat(parts: Uint8Array[]): Uint8Array {
    let total: number = 0;
    for (const p of parts) {
      total += p.length;
    }
    const out: Uint8Array = new Uint8Array(total);
    let off: number = 0;
    for (const p of parts) {
      for (let i = 0; i < p.length; i++) {
        out[off + i] = p[i];
      }
      off += p.length;
    }
    return out;
  }

  /** 切片 [from, to) */
  private static slice(buf: Uint8Array, from: number, to: number): Uint8Array {
    const start: number = Math.max(0, Math.min(from, buf.length));
    const end: number = Math.max(start, Math.min(to, buf.length));
    const out: Uint8Array = new Uint8Array(end - start);
    for (let i = 0; i < out.length; i++) {
      out[i] = buf[start + i];
    }
    return out;
  }

  // ────────────────────────── 错误 ──────────────────────────

  /** 带函数上下文的错误（全文件唯一的失败返回方式） */
  private static err(fn: string, reason: string): Error {
    return new Error(`Crypto.${fn}: ${reason}`);
  }

  /** 把平台异常翻译成带上下文的错误，保留 BusinessError 的 code 便于排查 */
  private static errWithCause(fn: string, reason: string, cause: Object): Error {
    return new Error(`Crypto.${fn}: ${reason} — ${Crypto.describeCause(cause)}`);
  }

  /** BusinessError / Error / 其他 → 一行描述 */
  private static describeCause(cause: Object): string {
    if (cause === null) {
      return 'unknown error';
    }
    const be: BusinessError = cause as BusinessError;
    let msg: string = '';
    if (typeof be.message === 'string' && be.message.length > 0) {
      msg = be.message;
    }
    let code: number = 0;
    if (typeof be.code === 'number') {
      code = be.code;
    }
    if (msg.length === 0) {
      msg = 'unknown error';
    }
    return code !== 0 ? `code=${code}, ${msg}` : msg;
  }
}
