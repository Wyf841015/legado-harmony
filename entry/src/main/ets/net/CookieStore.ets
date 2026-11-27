/**
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/help/http/CookieStore.kt（4185 B）
 *   app/src/main/java/io/legado/app/help/http/CookieManager.kt（5369 B）
 * 差异：
 *   · Room 表 cookies(domain PK, cookie) → preferences 按域名分桶（key = "ck:<二级域名>"）
 *   · OkHttp 的 Cookie.parseAll(url, headers) 会解析 Set-Cookie 的全部属性
 *     （Expires/Max-Age/Path/HttpOnly…），鸿蒙 @ohos.net.http 只给一个已经拼好的
 *     "name=value; name=value" 串（HttpResponse.cookies），没有属性信息，
 *     因此无法自动区分「持久 cookie / 会话 cookie」。这里的分工：
 *       - 能拿到属性的一方（调用方自己解析 Set-Cookie）→ 调 setSessionCookie 存会话桶
 *       - 只拿到 HttpResponse.cookies → 统一进持久桶（saveResponseCookies）
 *   · CacheManager 的内存缓存 → 本类自带内存镜像（memory / session 两个 Map），
 *     preferences 只做持久化，读路径优先走内存
 *   · NetworkUtils.getSubDomain 用 PublicSuffixDatabase → 这里用二级公共后缀表近似
 *     （见 SUBDOMAIN_TWO_LEVEL_SUFFIXES），非精确 PSL，但对书源场景够用且无依赖
 *
 * 用法：
 *   CookieStore.init(context);                       // Ability onCreate 里调一次
 *   await CookieStore.replaceCookie(url, 'k=v');     // 合并写入
 *   const ck = await CookieStore.getCookie(url);     // 合并后的 Cookie 头值
 *   await CookieStore.clear();                       // 全清
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

/** preferences 实例名（应用沙箱内是一个文件） */
export const COOKIE_PREFS_NAME: string = 'legado_cookie';

/** 每个域名桶在 preferences 里的 key 前缀 */
export const COOKIE_KEY_PREFIX: string = 'ck:';

/** 域名索引 key（存所有已落盘的域名，换行分隔） */
export const COOKIE_KEY_INDEX: string = 'ck_domains';

/** Cookie 请求头上限（legado 同为 4096，超了逐个丢，防服务端 400/431） */
export const COOKIE_MAX_HEADER_LENGTH: number = 4096;

/**
 * 常见「二级公共后缀」。命中时二级域名取三段（a.b.com.cn → b.com.cn）。
 * 不追求覆盖全部 PSL，只覆盖书源常见站点；未命中的按 eTLD+1 取两段。
 */
const SUBDOMAIN_TWO_LEVEL_SUFFIXES: string[] = [
  'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'ac.cn',
  'com.hk', 'com.tw', 'com.mo', 'com.sg', 'com.my', 'com.br', 'com.ar', 'com.mx',
  'com.tr', 'com.au', 'net.au', 'org.au', 'com.ru', 'com.ua',
  'co.jp', 'ne.jp', 'or.jp', 'co.kr', 'or.kr', 'co.uk', 'org.uk', 'ac.uk', 'gov.uk',
  'co.nz', 'co.in', 'co.id', 'co.za', 'co.il', 'co.th', 'co.ve'
];

/**
 * 一个域名桶。
 * 做成 class（带默认值 + 无参构造）而不是裸对象，方便以后改为 relationalStore 表。
 */
export class CookieBucket {
  /** 二级域名（分桶 key） */
  domain: string = '';
  /** 持久 cookie，形如 "a=1; b=2" */
  cookie: string = '';
  /** 最后写入时间（ms） */
  updatedAt: number = 0;
}

/**
 * Cookie 持久化 + 按域名分桶。
 * 单例语义：全部成员为静态，调用方不需要 new。
 */
export class CookieStore {
  private static ctx: common.Context | null = null;
  private static prefs: preferences.Preferences | null = null;
  private static loading: Promise<preferences.Preferences> | null = null;
  /** 持久 cookie 的内存镜像：domain → bucket */
  private static memory: Map<string, CookieBucket> = new Map<string, CookieBucket>();
  /** 会话期 cookie：domain → "a=1; b=2"（只存内存，进程结束即失效，与 legado 一致） */
  private static session: Map<string, string> = new Map<string, string>();
  private static loaded: boolean = false;
  /** ensureLoaded 单飞：并发首次加载不会各自用旧磁盘数据覆盖刚写入的桶（P1） */
  private static loadPromise: Promise<void> | null = null;
  /** replaceCookie 串行写队列：读-合并-写整段原子，避免并发响应互相覆盖丢 cookie（P1） */
  private static writeChain: Promise<void> = Promise.resolve();

  /** 必须在调用任何读写前执行一次（Ability onCreate / AbilityStage onCreate） */
  static init(context: common.Context): void {
    CookieStore.ctx = context;
    CookieStore.prefs = null;
    CookieStore.loading = null;
    CookieStore.loaded = false;
  }

  /**
   * 没显式 init 时的兜底：从 ArkUI 全局 getContext() 取。
   * 这是 @deprecated 接口，仅供兼容旧调用点，正常路径请用 init(context)。
   */
  static initFromGlobal(): void {
    try {
      const context = getContext() as common.Context;
      CookieStore.init(context);
    } catch (e) {
      const err = e as BusinessError;
      throw new Error('CookieStore.initFromGlobal 失败，请显式调用 init(context): ' + err.message);
    }
  }

  /** 是否已注入 Context */
  static isInitialized(): boolean {
    return CookieStore.ctx !== null;
  }

  /** 是否已把磁盘内容读进内存 */
  static isLoaded(): boolean {
    return CookieStore.loaded;
  }

  // ───────────────────────── 写 ─────────────────────────

  /**
   * 覆盖写某个 url 所属域名的持久 cookie（对应 legado CookieStore.setCookie）。
   * cookie 传空串 = 删除该域名桶。
   */
  static async setCookie(url: string, cookie: string): Promise<void> {
    const domain = CookieStore.subDomain(url);
    if (domain.length === 0) {
      return;
    }
    await CookieStore.ensureLoaded();
    const p = await CookieStore.ensurePrefs();
    if (cookie.length === 0) {
      CookieStore.memory.delete(domain);
      CookieStore.session.delete(domain);
      CookieStore.deleteKey(p, COOKIE_KEY_PREFIX + domain);
      await CookieStore.rewriteIndex(p);
      await CookieStore.flush(p);
      return;
    }
    const bucket = new CookieBucket();
    bucket.domain = domain;
    bucket.cookie = cookie;
    bucket.updatedAt = Date.now();
    CookieStore.memory.set(domain, bucket);
    CookieStore.putString(p, COOKIE_KEY_PREFIX + domain, cookie);
    await CookieStore.rewriteIndex(p);
    await CookieStore.flush(p);
  }

  /**
   * 合并写（对应 legado CookieStore.replaceCookie）：新 cookie 的同名键覆盖旧值。
   */
  static async replaceCookie(url: string, cookie: string): Promise<void> {
    if (url.length === 0 || cookie.length === 0) {
      return;
    }
    // 整段读-合并-写排进串行队列：并发同域响应不再互相覆盖（P1）
    const run = async (): Promise<void> => {
      await CookieStore.ensureLoaded();
      const oldCookie = CookieStore.getCookieSync(url);
      if (oldCookie.length === 0) {
        await CookieStore.setCookie(url, cookie);
        return;
      }
      const merged = CookieStore.mergeCookieString(oldCookie, cookie);
      await CookieStore.setCookie(url, merged);
    };
    const next: Promise<void> = CookieStore.writeChain.then(run, run);
    // 断链：单次失败不能卡死后续所有写
    CookieStore.writeChain = next.catch((): void => {});
    await next;
  }

  /**
   * 服务端返回的 cookie 落盘。
   * HarmonyOS 的 HttpResponse.cookies 已经不带属性，只能当持久 cookie 处理。
   */
  static async saveResponseCookies(url: string, rawCookies: string): Promise<void> {
    if (rawCookies.length === 0) {
      return;
    }
    await CookieStore.replaceCookie(url, rawCookies);
  }

  /** 写一个会话期 cookie（不落盘，进程结束失效） */
  static setSessionCookie(url: string, cookie: string): void {
    const domain = CookieStore.subDomain(url);
    if (domain.length === 0) {
      return;
    }
    if (cookie.length === 0) {
      CookieStore.session.delete(domain);
      return;
    }
    const old = CookieStore.session.get(domain);
    const merged = old === undefined ? cookie : CookieStore.mergeCookieString(old, cookie);
    CookieStore.session.set(domain, merged);
  }

  /** 设置单个键值（不存在则新建桶） */
  static async setValue(url: string, key: string, value: string): Promise<void> {
    if (key.length === 0) {
      return;
    }
    await CookieStore.replaceCookie(url, key + '=' + value);
  }

  // ───────────────────────── 读 ─────────────────────────

  /**
   * 取 url 所属域名的完整 Cookie 头值（持久 + 会话合并，长的在前）。
   * 未 init 或读取失败时返回空串，不抛异常（网络层不该因为 cookie 挂掉）。
   */
  static async getCookie(url: string): Promise<string> {
    const domain = CookieStore.subDomain(url);
    if (domain.length === 0) {
      return '';
    }
    await CookieStore.ensureLoaded();
    return CookieStore.composeCookie(domain);
  }

  /**
   * 同步版：只读内存镜像（不做磁盘 IO）。
   * 首次调用前若没 await 过任何异步 API，可能返回空串——所以网络层统一用 getCookie。
   */
  static getCookieSync(url: string): string {
    const domain = CookieStore.subDomain(url);
    if (domain.length === 0) {
      return '';
    }
    return CookieStore.composeCookie(domain);
  }

  /** 取单个 cookie 键值，没有返回空串 */
  static async getValue(url: string, key: string): Promise<string> {
    const map = CookieStore.cookieToMap(await CookieStore.getCookie(url));
    const v = map.get(key);
    return v === undefined ? '' : v;
  }

  /** 取单个会话 cookie */
  static getSessionCookie(url: string): string {
    const domain = CookieStore.subDomain(url);
    const v = CookieStore.session.get(domain);
    return v === undefined ? '' : v;
  }

  /** 该域名桶是否存在内容 */
  static hasCookie(url: string): boolean {
    return CookieStore.composeCookie(CookieStore.subDomain(url)).length > 0;
  }

  // ───────────────────────── 删 ─────────────────────────

  /** 清掉某域名桶（持久 + 会话） */
  static async removeCookie(url: string): Promise<void> {
    const domain = CookieStore.subDomain(url);
    if (domain.length === 0) {
      return;
    }
    CookieStore.session.delete(domain);
    await CookieStore.setCookie(url, '');
  }

  /** 删单个 cookie 键（持久 + 会话都删） */
  static async removeKey(url: string, key: string): Promise<void> {
    const domain = CookieStore.subDomain(url);
    if (domain.length === 0) {
      return;
    }
    await CookieStore.ensureLoaded();
    const pm = CookieStore.cookieToMap(CookieStore.getCookieSync(url));
    const sm = CookieStore.cookieToMap(CookieStore.getSessionCookie(url));
    const hadPersistent = pm.delete(key);
    const hadSession = sm.delete(key);
    if (hadSession) {
      CookieStore.session.set(domain, CookieStore.mapToCookie(sm));
    }
    if (hadPersistent) {
      await CookieStore.setCookie(url, CookieStore.mapToCookie(pm));
    }
  }

  /** 全部清空（持久 + 会话） */
  static async clear(): Promise<void> {
    CookieStore.session.clear();
    CookieStore.memory.clear();
    CookieStore.loaded = true;
    if (CookieStore.ctx === null) {
      return;
    }
    try {
      const p = await CookieStore.ensurePrefs();
      const domains = CookieStore.readIndex(p);
      for (let i = 0; i < domains.length; i++) {
        CookieStore.deleteKey(p, COOKIE_KEY_PREFIX + domains[i]);
      }
      CookieStore.deleteKey(p, COOKIE_KEY_INDEX);
      await CookieStore.flush(p);
    } catch (e) {
      const err = e as BusinessError;
      throw new Error('CookieStore.clear 失败: ' + err.message);
    }
  }

  // ───────────────────── 字符串 ⇄ Map ─────────────────────

  /** "a=1; b=2" → Map（对应 legado cookieToMap；值为空/"null" 的沿用 legado 的过滤规则） */
  static cookieToMap(cookie: string): Map<string, string> {
    const out = new Map<string, string>();
    if (cookie.trim().length === 0) {
      return out;
    }
    const pairs = cookie.split(';');
    for (let i = 0; i < pairs.length; i++) {
      const pair = pairs[i].trim();
      if (pair.length === 0) {
        continue;
      }
      const eq = pair.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const key = pair.substring(0, eq).trim();
      const value = pair.substring(eq + 1).trim();
      if (key.length === 0) {
        continue;
      }
      if (value.length > 0 || value === 'null') {
        out.set(key, value);
      }
    }
    return out;
  }

  /** Map → "a=1; b=2"（对应 legado mapToCookie） */
  static mapToCookie(map: Map<string, string>): string {
    let out = '';
    map.forEach((value: string, key: string) => {
      if (out.length > 0) {
        out = out + '; ';
      }
      out = out + key + '=' + value;
    });
    return out;
  }

  /** 合并两个 cookie 串，后者同名键覆盖前者（对应 legado mergeCookies） */
  static mergeCookieString(first: string, second: string): string {
    const map = CookieStore.cookieToMap(first);
    const next = CookieStore.cookieToMap(second);
    next.forEach((value: string, key: string) => {
      map.set(key, value);
    });
    return CookieStore.mapToCookie(map);
  }

  // ─────────────────────── 域名分桶 ───────────────────────

  /** 取 host（去 scheme / path / 端口 / userinfo），失败返回空串 */
  static host(url: string): string {
    if (url.length === 0) {
      return '';
    }
    let s = url.trim();
    const schemeAt = s.indexOf('://');
    if (schemeAt >= 0) {
      s = s.substring(schemeAt + 3);
    }
    // 砍掉 path / query / fragment
    let end = s.length;
    const cuts: string[] = ['/', '?', '#'];
    for (let i = 0; i < cuts.length; i++) {
      const idx = s.indexOf(cuts[i]);
      if (idx >= 0 && idx < end) {
        end = idx;
      }
    }
    s = s.substring(0, end);
    // 砍掉 user:pass@
    const at = s.lastIndexOf('@');
    if (at >= 0) {
      s = s.substring(at + 1);
    }
    if (s.length === 0) {
      return '';
    }
    // IPv6 字面量 [::1]:8080 → [::1]
    if (s.startsWith('[')) {
      const rb = s.indexOf(']');
      if (rb > 0) {
        return s.substring(0, rb + 1).toLowerCase();
      }
    }
    const colon = s.indexOf(':');
    if (colon >= 0) {
      s = s.substring(0, colon);
    }
    return s.toLowerCase();
  }

  /**
   * 取用于分桶的二级域名（对应 legado NetworkUtils.getSubDomain）：
   *   http://1.2.3.4          → 1.2.3.4
   *   https://www.example.com → example.com
   *   http://m.biquge.com.cn  → biquge.com.cn
   * 解析不出 host 时退化为原 url（与 legado 一致）。
   */
  static subDomain(url: string): string {
    const host = CookieStore.host(url);
    if (host.length === 0) {
      return url;
    }
    if (CookieStore.isIpAddress(host)) {
      return host;
    }
    const parts = host.split('.');
    if (parts.length <= 2) {
      return host;
    }
    const lastTwo = parts[parts.length - 2] + '.' + parts[parts.length - 1];
    if (SUBDOMAIN_TWO_LEVEL_SUFFIXES.indexOf(lastTwo) >= 0 && parts.length >= 3) {
      return parts[parts.length - 3] + '.' + lastTwo;
    }
    return lastTwo;
  }

  /** host 是否是 IP（IPv4 点分 / IPv6 冒号） */
  static isIpAddress(host: string): boolean {
    if (host.indexOf(':') >= 0) {
      return true;
    }
    const m = new RegExp('^(\\d{1,3}\\.){3}\\d{1,3}$');
    return m.test(host);
  }

  // ─────────────────────── 内部实现 ───────────────────────

  /** 持久 + 会话合并成请求头值，超长按插入顺序丢（确定性，便于复现问题） */
  private static composeCookie(domain: string): string {
    if (domain.length === 0) {
      return '';
    }
    const merged = new Map<string, string>();
    const bucket = CookieStore.memory.get(domain);
    if (bucket !== undefined) {
      CookieStore.cookieToMap(bucket.cookie).forEach((value: string, key: string) => {
        merged.set(key, value);
      });
    }
    const sessionCookie = CookieStore.session.get(domain);
    if (sessionCookie !== undefined) {
      CookieStore.cookieToMap(sessionCookie).forEach((value: string, key: string) => {
        merged.set(key, value);
      });
    }
    let out = '';
    merged.forEach((value: string, key: string) => {
      const pair = key + '=' + value;
      if (out.length === 0) {
        if (pair.length <= COOKIE_MAX_HEADER_LENGTH) {
          out = pair;
        }
        return;
      }
      if (out.length + 2 + pair.length > COOKIE_MAX_HEADER_LENGTH) {
        return;
      }
      out = out + '; ' + pair;
    });
    return out;
  }

  private static async ensurePrefs(): Promise<preferences.Preferences> {
    if (CookieStore.prefs !== null) {
      return CookieStore.prefs;
    }
    if (CookieStore.loading !== null) {
      return await CookieStore.loading;
    }
    const ctx = CookieStore.ctx;
    if (ctx === null) {
      throw new Error('CookieStore 未初始化：请先调用 CookieStore.init(context)');
    }
    const options: preferences.Options = { name: COOKIE_PREFS_NAME };
    try {
      CookieStore.loading = preferences.getPreferences(ctx, options);
    } catch (e) {
      const err = e as BusinessError;
      CookieStore.loading = null;
      throw new Error('CookieStore 打开 preferences 失败: ' + err.message);
    }
    const p = await CookieStore.loading;
    CookieStore.prefs = p;
    CookieStore.loading = null;
    return p;
  }

  /** 首次访问时把磁盘上的桶读进内存镜像 */
  private static async ensureLoaded(): Promise<void> {
    if (CookieStore.loaded || CookieStore.ctx === null) {
      return;
    }
    if (CookieStore.loadPromise !== null) {
      await CookieStore.loadPromise;
      return;
    }
    const task: Promise<void> = CookieStore.doLoad();
    CookieStore.loadPromise = task;
    try {
      await task;
    } finally {
      CookieStore.loadPromise = null;
    }
  }

  /** 实际磁盘加载（由 ensureLoaded 单飞包裹） */
  private static async doLoad(): Promise<void> {
    try {
      const p = await CookieStore.ensurePrefs();
      const domains = CookieStore.readIndex(p);
      for (let i = 0; i < domains.length; i++) {
        const domain = domains[i];
        const value = CookieStore.getString(p, COOKIE_KEY_PREFIX + domain);
        if (value.length > 0) {
          const bucket = new CookieBucket();
          bucket.domain = domain;
          bucket.cookie = value;
          CookieStore.memory.set(domain, bucket);
        }
      }
      CookieStore.loaded = true;
    } catch (e) {
      // 读盘失败不阻塞网络请求：内存镜像照用，下次再试
      const err = e as BusinessError;
      console.warn('CookieStore 读取 preferences 失败: ' + err.message);
    }
  }

  /** 域名索引（换行分隔，避免 ArkTS 里 JSON.parse 的 Object 类型体操） */
  private static readIndex(p: preferences.Preferences): string[] {
    const raw = CookieStore.getString(p, COOKIE_KEY_INDEX);
    if (raw.length === 0) {
      return [];
    }
    const out: string[] = [];
    const parts = raw.split('\n');
    for (let i = 0; i < parts.length; i++) {
      const d = parts[i].trim();
      if (d.length > 0) {
        out.push(d);
      }
    }
    return out;
  }

  /** 用当前内存镜像重写域名索引（桶数量是几十个量级，重写成本可忽略） */
  private static async rewriteIndex(p: preferences.Preferences): Promise<void> {
    const domains: string[] = [];
    CookieStore.memory.forEach((bucket: CookieBucket, domain: string) => {
      if (bucket.cookie.length > 0) {
        domains.push(domain);
      }
    });
    if (domains.length === 0) {
      CookieStore.deleteKey(p, COOKIE_KEY_INDEX);
      return;
    }
    CookieStore.putString(p, COOKIE_KEY_INDEX, domains.join('\n'));
  }

  // preferences 的同步读写接口在声明里都标了 @throws，统一在这里收口：
  // 落盘失败只降级为「内存镜像生效 + 下次再写」，不能把异常抛进网络请求路径。
  private static getString(p: preferences.Preferences, key: string): string {
    try {
      const v = p.getSync(key, '') as string;
      return typeof v === 'string' ? v : '';
    } catch (e) {
      const err = e as BusinessError;
      console.warn('CookieStore 读取失败 key=' + key + ': ' + err.message);
      return '';
    }
  }

  private static putString(p: preferences.Preferences, key: string, value: string): boolean {
    try {
      p.putSync(key, value);
      return true;
    } catch (e) {
      const err = e as BusinessError;
      console.warn('CookieStore 写入失败 key=' + key + ': ' + err.message);
      return false;
    }
  }

  private static deleteKey(p: preferences.Preferences, key: string): boolean {
    try {
      p.deleteSync(key);
      return true;
    } catch (e) {
      const err = e as BusinessError;
      console.warn('CookieStore 删除失败 key=' + key + ': ' + err.message);
      return false;
    }
  }

  private static async flush(p: preferences.Preferences): Promise<void> {
    try {
      await p.flush();
    } catch (e) {
      const err = e as BusinessError;
      throw new Error('CookieStore 落盘失败: ' + err.message);
    }
  }
}
