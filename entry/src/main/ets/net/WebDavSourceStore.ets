/**
 * WebDAV 书库源管理（对齐 OpdsSourceStore 的多源交互 + HUKS 加密密码）。
 *
 * 一份源 = 名称 + 地址 + 账号 + 书库目录 + 加密后的密码（pwdEnc）。
 * 所有源存在 AppPrefs 的 `webdavSources` 键里（JSON 数组），密码不以明文落盘：
 *   · 保存时 SecretVault.encryptSecret(plain) → pwdEnc
 *   · 点源进入时 SecretVault.decryptSecret(pwdEnc) → 内存密码
 * 源的唯一键 = md5(url + '\u0001' + username)，同一账号重复保存会覆盖更新。
 */
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';
import { Codec } from '../utils/Codec';
import { decryptSecret } from '../utils/SecretVault';

export const PREF_WEBDAV_SOURCES: string = 'webdavSources';

/** 一条 WebDAV 书库源 */
export class WebDavSource {
  /** 稳定唯一键（url + 账号） */
  id: string = '';
  name: string = '';
  url: string = '';
  username: string = '';
  /** 书库根目录（相对 WebDAV 根），'' = 根，默认 books */
  dir: string = '';
  /** HUKS 加密后的密码；'' = 未保存密码 */
  pwdEnc: string = '';

  constructor(name: string, url: string, username: string, dir: string, pwdEnc: string) {
    this.name = name;
    this.url = url;
    this.username = username;
    this.dir = dir;
    this.pwdEnc = pwdEnc;
    this.id = WebDavSource.keyOf(url, username);
  }

  static keyOf(url: string, username: string): string {
    return Codec.md5(url.trim() + '\u0001' + username.trim());
  }

  /** 是否已加密保存密码 */
  hasSavedPassword(): boolean {
    return this.pwdEnc.length > 0;
  }
}

export class WebDavSourceStore {
  private static cached: WebDavSource[] = [];

  /** 同步读当前列表（渲染期不能 await） */
  static current(): WebDavSource[] {
    return WebDavSourceStore.cached.slice();
  }

  static async load(ctx: common.Context): Promise<WebDavSource[]> {
    try {
      const raw: string = await AppPrefs.getString(ctx, PREF_WEBDAV_SOURCES, '');
      const list: WebDavSource[] = WebDavSourceStore.decode(raw);
      WebDavSourceStore.cached = list;
      return list.slice();
    } catch (e) {
      WebDavSourceStore.cached = [];
      return [];
    }
  }

  /** 新增或覆盖更新（按 md5(url + 账号) 去重） */
  static async upsert(ctx: common.Context, src: WebDavSource): Promise<WebDavSource[]> {
    const list: WebDavSource[] = WebDavSourceStore.current();
    const idx: number = list.findIndex((s: WebDavSource): boolean => s.id === src.id);
    if (idx >= 0) {
      list[idx] = src;
    } else {
      list.push(src);
    }
    return WebDavSourceStore.save(ctx, list);
  }

  static async remove(ctx: common.Context, id: string): Promise<WebDavSource[]> {
    const list: WebDavSource[] = WebDavSourceStore.current()
      .filter((s: WebDavSource): boolean => s.id !== id);
    return WebDavSourceStore.save(ctx, list);
  }

  private static async save(ctx: common.Context, list: WebDavSource[]): Promise<WebDavSource[]> {
    await AppPrefs.setString(ctx, PREF_WEBDAV_SOURCES, WebDavSourceStore.encode(list));
    WebDavSourceStore.cached = list.slice();
    return list.slice();
  }

  /** 取源密码到内存（用于连接 WebDAV；失败返回空串） */
  static async passwordOf(src: WebDavSource): Promise<string> {
    return await decryptSecret(src.pwdEnc);
  }

  /** 纯函数：列表 → JSON 文本 */
  static encode(list: WebDavSource[]): string {
    const arr: Record<string, ESObject>[] = [];
    for (const s of list) {
      const o: Record<string, ESObject> = {
        'id': s.id,
        'name': s.name,
        'url': s.url,
        'username': s.username,
        'dir': s.dir,
        'pwdEnc': s.pwdEnc
      };
      arr.push(o);
    }
    return JSON.stringify(arr);
  }

  /** 纯函数：JSON 文本 → 列表；脏数据跳过不抛 */
  static decode(raw: string): WebDavSource[] {
    const out: WebDavSource[] = [];
    if (raw.trim().length === 0) {
      return out;
    }
    try {
      const parsed: ESObject = JSON.parse(raw) as ESObject;
      if (!Array.isArray(parsed)) {
        return out;
      }
      const arr: Array<Record<string, ESObject>> = parsed as Array<Record<string, ESObject>>;
      for (let i = 0; i < arr.length; i++) {
        const o: Record<string, ESObject> = arr[i];
        const url: string = typeof o['url'] === 'string' ? o['url'] as string : '';
        const username: string = typeof o['username'] === 'string' ? o['username'] as string : '';
        if (!url.startsWith('http://') && !url.startsWith('https://')) {
          continue;
        }
        const name: string = typeof o['name'] === 'string' ? o['name'] as string : url;
        const dir: string = typeof o['dir'] === 'string' ? o['dir'] as string : '';
        const pwdEnc: string = typeof o['pwdEnc'] === 'string' ? o['pwdEnc'] as string : '';
        out.push(new WebDavSource(name, url, username, dir, pwdEnc));
      }
    } catch (e) {
      return [];
    }
    return out;
  }
}
