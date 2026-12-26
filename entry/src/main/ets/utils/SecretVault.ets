/**
 * WebDAV 源密码加密保管（HUKS 设备级密钥 + AES/CBC/PKCS7）。
 *
 * 为什么不用硬编码密钥的 AES：源码里的密钥等于公开密钥，"加密"只是混淆。
 * 这里用 @kit.UniversalKeystoreKit 生成一把不导出明文的设备级 AES-128 密钥，
 * 密钥全生命周期留在 HUKS（TEE/安全存储），应用只拿到加解密结果；
 * Preferences 里只落「base64(随机IV)|base64(密文)」，不出现明文密码。
 *
 * 密文格式：
 *   <base64(16字节IV)>|<base64(AES-CBC-PKCS7密文)>
 * 每次加密都重新生成 IV，同一密码两次加密的密文不同，避免相同密文泄露。
 */
import { huks } from '@kit.UniversalKeystoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Codec } from './Codec';

/** HUKS 密钥别名（≤64 字节，改名会导致旧密文无法解密） */
export const VAULT_KEY_ALIAS: string = 'legado_webdav_vault_aes_v1';

const IV_BYTES: number = 16;
const CIPHER_SEPARATOR: string = '|';
/** 12000017 = 同名密钥已存在（HUKS 错误码） */
const HUKS_ERR_KEY_EXISTS: number = 12000017;

let keyReady: Promise<void> | null = null;

function genProperties(): huks.HuksParam[] {
  return [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_128 },
    {
      tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT
    }
  ];
}

function cipherProperties(purpose: number, iv: Uint8Array): huks.HuksParam[] {
  return [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_128 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: purpose },
    { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_PKCS7 },
    { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_CBC },
    { tag: huks.HuksTag.HUKS_TAG_IV, value: iv }
  ];
}

/** 确保密钥存在（并发单飞；密钥已存在视为就绪） */
async function ensureKey(): Promise<void> {
  if (keyReady !== null) {
    return await keyReady;
  }
  keyReady = (async (): Promise<void> => {
    try {
      const options: huks.HuksOptions = { properties: genProperties() };
      await huks.generateKeyItem(VAULT_KEY_ALIAS, options);
    } catch (raw) {
      const err = raw as BusinessError;
      if (err !== null && err !== undefined && err.code === HUKS_ERR_KEY_EXISTS) {
        return;
      }
      keyReady = null;
      throw new Error(`SecretVault.ensureKey: ${err.message}`);
    }
  })();
  return await keyReady;
}

/** 明文密码 → 加密串；空密码返回空串（不生成无意义的密文） */
export async function encryptSecret(plain: string): Promise<string> {
  if (plain.length === 0) {
    return '';
  }
  await ensureKey();
  const iv: Uint8Array = cryptoFramework.createRandom().generateRandomSync(IV_BYTES).data;
  const options: huks.HuksOptions = {
    properties: cipherProperties(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT, iv),
    inData: Codec.utf8Bytes(plain)
  };
  const initRes = await huks.initSession(VAULT_KEY_ALIAS, options);
  const finishRes = await huks.finishSession(initRes.handle, options);
  if (finishRes.outData === undefined || finishRes.outData === null) {
    throw new Error('SecretVault.encryptSecret: HUKS 未返回密文');
  }
  return Codec.base64EncodeBytes(iv) + CIPHER_SEPARATOR + Codec.base64EncodeBytes(finishRes.outData);
}

/** 加密串 → 明文密码；密文损坏/密钥失效时返回空串，不把异常抛进 UI 渲染 */
export async function decryptSecret(token: string): Promise<string> {
  if (token.length === 0) {
    return '';
  }
  const sep: number = token.indexOf(CIPHER_SEPARATOR);
  if (sep <= 0) {
    return '';
  }
  try {
    await ensureKey();
    const iv: Uint8Array = Codec.base64DecodeBytes(token.substring(0, sep));
    const cipher: Uint8Array = Codec.base64DecodeBytes(token.substring(sep + 1));
    if (iv.length !== IV_BYTES || cipher.length === 0) {
      return '';
    }
    const options: huks.HuksOptions = {
      properties: cipherProperties(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT, iv),
      inData: cipher
    };
    const initRes = await huks.initSession(VAULT_KEY_ALIAS, options);
    const finishRes = await huks.finishSession(initRes.handle, options);
    if (finishRes.outData === undefined || finishRes.outData === null) {
      return '';
    }
    return Codec.utf8String(finishRes.outData);
  } catch (e) {
    return '';
  }
}
