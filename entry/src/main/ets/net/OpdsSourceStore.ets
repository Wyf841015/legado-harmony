/**
 * OPDS 源列表持久化（需求1）
 *
 * 用 Preferences 存源列表 JSON（name + url），不新建 DB 表、不做迁移：
 * OPDS 源是少量配置数据，跟主题偏好一样适合 Preferences（见 theme/MaterialPrefs）。
 * 每次读前 removePreferencesFromCacheSync（官方 CardInfoRefresh 示例同款做法，避免缓存陈旧）。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const PREF_STORE: string = 'opds_sources';
const PREF_SOURCES_KEY: string = 'sources';

/** 一条 OPDS 源 */
export class OpdsSource {
  name: string = '';
  url: string = '';

  constructor(name: string, url: string) {
    this.name = name;
    this.url = url;
  }
}

export class OpdsSourceStore {
  private static cached: OpdsSource[] = [];

  /** 同步取当前列表（页面渲染期不能 await） */
  static current(): OpdsSource[] {
    return OpdsSourceStore.cached.slice();
  }

  static async load(ctx: common.Context): Promise<OpdsSource[]> {
    try {
      const store: preferences.Preferences = await preferences.getPreferences(ctx, PREF_STORE);
      // 官方示例：读前清缓存，避免「保存后列表不更新」
      preferences.removePreferencesFromCacheSync(ctx, PREF_STORE);
      const raw: string = await store.get(PREF_SOURCES_KEY, '') as string;
      const list: OpdsSource[] = raw.length > 0 ? OpdsSourceStore.decode(raw) : [];
      OpdsSourceStore.cached = list;
      return list.slice();
    } catch (e) {
      console.error('[OpdsSourceStore] 读取失败: ' + `${e}`);
      OpdsSourceStore.cached = [];
      return [];
    }
  }

  static async add(ctx: common.Context, name: string, url: string): Promise<OpdsSource[]> {
    const cleanName: string = name.trim();
    const cleanUrl: string = url.trim();
    if (cleanName.length === 0 || cleanUrl.length === 0) {
      return OpdsSourceStore.current();
    }
    const list: OpdsSource[] = OpdsSourceStore.current();
    // 同名或同 URL 视为重复，覆盖更新
    const idx: number = list.findIndex((s: OpdsSource): boolean =>
      s.name === cleanName || s.url === cleanUrl);
    const item: OpdsSource = new OpdsSource(cleanName, cleanUrl);
    if (idx >= 0) {
      list[idx] = item;
    } else {
      list.push(item);
    }
    await OpdsSourceStore.save(ctx, list);
    return list;
  }

  static async remove(ctx: common.Context, url: string): Promise<OpdsSource[]> {
    const list: OpdsSource[] = OpdsSourceStore.current()
      .filter((s: OpdsSource): boolean => s.url !== url);
    await OpdsSourceStore.save(ctx, list);
    return list;
  }

  private static async save(ctx: common.Context, list: OpdsSource[]): Promise<void> {
    const store: preferences.Preferences = await preferences.getPreferences(ctx, PREF_STORE);
    await store.put(PREF_SOURCES_KEY, OpdsSourceStore.encode(list));
    await store.flush();
    OpdsSourceStore.cached = list.slice();
  }

  private static encode(list: OpdsSource[]): string {
    const parts: string[] = [];
    for (const s of list) {
      // name/url 里的 | 和换行转义，避免解析歧义
      parts.push(s.name.replace(/[|\\\n\r]/g, '_') + '|' + s.url.replace(/[|\\\n\r]/g, '_'));
    }
    return parts.join('\n');
  }

  private static decode(raw: string): OpdsSource[] {
    const out: OpdsSource[] = [];
    for (const line of raw.split('\n')) {
      const i: number = line.indexOf('|');
      if (i <= 0) continue;
      const name: string = line.substring(0, i);
      const url: string = line.substring(i + 1);
      if (url.startsWith('http://') || url.startsWith('https://')) {
        out.push(new OpdsSource(name, url));
      }
    }
    return out;
  }
}
