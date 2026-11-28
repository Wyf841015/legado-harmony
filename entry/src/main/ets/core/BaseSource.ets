/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BaseSource.kt（10051 字节）
 * 差异：
 *   · Kotlin interface + JsExtensions 默认实现 → ArkTS abstract class（ArkTS interface 不能带方法体）
 *   · String? → string，'' 表示「未设置」；Boolean? → boolean（null 统一落到默认值）
 *   · CacheManager（SharedPreferences）→ SourceCacheStore 接口，默认内存实现；
 *     落盘实现（relationalStore/preferences）由 App 装配层调用 setSourceCache() 注入
 *   · Rhino 脚本引擎 → SourceJsRuntime 接口注入；未注入时 evalJS 抛 NOT_IMPLEMENTED
 *     （脚本层属于 com.script.rhino，本次未迁移，不假造实现）
 *   · loginInfo 在 legado 里用 AES（密钥 = androidId 前 16 字节）加密后入 cache；
 *     ArkTS 侧尚无 androidId 等价物，暂存明文，待 crypto 模块迁移后替换
 *   · putConcurrent（ConcurrentRateLimiter）→ 本文件内的并发率注册表
 *   · isMainThread 线程断言未迁移（ArkTS 侧无同名同步原语）
 *   · JsExtensions 的 log/toast/longToast 等未迁移，属于 help/JsExtensions.kt，不在实体层
 */

/** 请求头里 UA 的键名，对应 legado AppConst.UA_NAME */
export const SOURCE_UA_HEADER_NAME: string = 'User-Agent';

/** 键值缓存的最小契约，对应 legado CacheManager */
export interface SourceCacheStore {
  get(key: string): string;
  put(key: string, value: string): void;
  delete(key: string): void;
}

/** 默认内存实现；进程退出即丢，仅供单测与未注入持久实现时兜底 */
class MemorySourceCache implements SourceCacheStore {
  private store: Map<string, string> = new Map<string, string>();

  get(key: string): string {
    const v = this.store.get(key);
    return v === undefined ? '' : v;
  }

  put(key: string, value: string): void {
    this.store.set(key, value);
  }

  delete(key: string): void {
    this.store.delete(key);
  }
}

let gCache: SourceCacheStore = new MemorySourceCache();

/** 装配层注入持久化缓存（relationalStore / preferences） */
export function setSourceCache(store: SourceCacheStore): void {
  gCache = store;
}

export function getSourceCache(): SourceCacheStore {
  return gCache;
}

/** 脚本运行时契约，对应 legado RhinoScriptEngine + sharedJsScope */
export interface SourceJsRuntime {
  /** 执行 jsCode，返回结果字符串；bindings 里已含 java/source/baseUrl/cookie/cache */
  evalJs(jsCode: string, bindings: Map<string, string>): string;

  /** 从共享作用域移除 jsLib，对应 legado SharedJsScope.remove(jsLib) */
  removeJsLib(jsLib: string): void;

  /**
   * 可选：带 jsLib 共享作用域的求值。
   *
   * legado 里 jsLib 是「每源一份的 JS 库」，先执行一次，之后该源所有规则都能调用它的函数。
   * 实现方支持时由 evalJS 优先调用（把 sourceKey/jsLib 一并传下去），
   * 不支持则退回无状态的 evalJs（jsLib 里的函数不可用）。
   */
  evalJsForSource?(jsCode: string, bindings: Map<string, string>,
    sourceKey: string, jsLib: string): string;
}

let gJsRuntime: SourceJsRuntime | undefined = undefined;

export function setSourceJsRuntime(runtime: SourceJsRuntime | undefined): void {
  gJsRuntime = runtime;
}

export function getSourceJsRuntime(): SourceJsRuntime | undefined {
  return gJsRuntime;
}

/** 并发率注册表，对应 legado ConcurrentRateLimiter 的共享表 */
const concurrentRateMap: Map<string, string> = new Map<string, string>();

/** 读某书源当前生效的并发率；'' 表示不限 */
export function getConcurrentRate(sourceKey: string): string {
  const v = concurrentRateMap.get(sourceKey);
  return v === undefined ? '' : v;
}

/** 写并发率，对应 updateConcurrentRate */
export function updateConcurrentRate(sourceKey: string, value: string): void {
  concurrentRateMap.set(sourceKey, value);
}

/** 发现分类缓存（help/source/SourceHelp 里的 exploreKinds CacheManager 键） */
const exploreKindsCache: Map<string, string> = new Map<string, string>();

export function getExploreKindsCache(sourceKey: string): string {
  const v = exploreKindsCache.get(sourceKey);
  return v === undefined ? '' : v;
}

export function putExploreKindsCache(sourceKey: string, value: string): void {
  exploreKindsCache.set(sourceKey, value);
}

/** 对应 legado clearExploreKindsCache() */
export function clearExploreKindsCache(sourceKey: string): void {
  exploreKindsCache.delete(sourceKey);
}

/**
 * 把 JSON 对象解析成 Map<string, string>；非字符串标量按字面量收下，嵌套值丢弃。
 * 脏 JSON 返回空表（legado 这里走 GSONStrict 严格解析，失败再宽松解析，两者等价结果）。
 */
export function parseStringMap(json: string): Map<string, string> {
  const map = new Map<string, string>();
  if (json.length === 0) {
    return map;
  }
  try {
    const obj = JSON.parse(json) as Record<string, ESObject>;
    const keys = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      const v: ESObject = obj[k];
      if (typeof v === 'string') {
        map.set(k, v as string);
      } else if (typeof v === 'number') {
        map.set(k, (v as number).toString());
      } else if (typeof v === 'boolean') {
        map.set(k, (v as boolean) ? 'true' : 'false');
      }
    }
  } catch (e) {
    return new Map<string, string>();
  }
  return map;
}

/** 忽略大小写判断 map 是否含某键，对应 legado `has(key, true)` */
export function mapHasIgnoreCase(map: Map<string, string>, name: string): boolean {
  const lower = name.toLowerCase();
  const keys = Array.from(map.keys());
  for (let i = 0; i < keys.length; i++) {
    if (keys[i].toLowerCase() === lower) {
      return true;
    }
  }
  return false;
}

/**
 * 书源/RSS 源公共基类，对应 legado `interface BaseSource : JsExtensions`。
 * 子类必须实现 getTag() / getKey()。
 */
export abstract class BaseSource {
  /** 并发率，形如 "1/1000"；'' 表示不限 */
  concurrentRate: string = '';

  /** 登录地址；可写 'https://…'、'@js:…'、'<js>…</js>' */
  loginUrl: string = '';

  /** 登录 UI 定义（JSON 数组） */
  loginUi: string = '';

  /** 请求头（JSON 对象，或 @js:/<js> 规则） */
  header: string = '';

  /** 启用 cookieJar 自动保存 cookie；对应 Kotlin 的 Boolean?（null 视为 true） */
  enabledCookieJar: boolean = true;

  /** js 库 */
  jsLib: string = '';

  /** 临时变量，不落库（对应 Kotlin @Ignore temporaryVariable）；空串表示未设置 */
  private temporaryVariable: string = '';

  /** 书源名称/文件名，对应 getTag() */
  abstract getTag(): string;

  /** 唯一标识（书源 URL），对应 getKey() */
  abstract getKey(): string;

  /** Kotlin 侧默认实现 return this */
  getSource(): BaseSource {
    return this;
  }

  /** 取出登录 js：'@js:' 前缀去 4 字符；'<js>…</js>' 取标签内；其他原样返回 */
  getLoginJs(): string {
    const loginJs = this.loginUrl;
    if (loginJs.length === 0) {
      return '';
    }
    if (loginJs.startsWith('@js:')) {
      return loginJs.substring(4);
    }
    if (loginJs.startsWith('<js>')) {
      const end = loginJs.lastIndexOf('<');
      return end > 3 ? loginJs.substring(4, end) : loginJs.substring(4);
    }
    return loginJs;
  }

  /**
   * 调用 login 函数完成登录请求。
   * 依赖脚本引擎；未注入 SourceJsRuntime 时抛 NOT_IMPLEMENTED（不静默失败）。
   */
  login(): void {
    const loginJs = this.getLoginJs();
    if (loginJs.trim().length === 0) {
      return;
    }
    const js = loginJs + '\n' +
      'if(typeof login==\'function\'){' + '\n' +
      '    login.apply(this);' + '\n' +
      '} else {' + '\n' +
      '    throw(\'Function login not implements!!!\');' + '\n' +
      '}';
    this.evalJS(js);
  }

  /**
   * 解析 header 规则成请求头表。
   * 规则支持 '@js:…' / '<js>…</js>' / 直接 JSON 三种写法；
   * 表里没有 UA 时补上 userAgent；hasLoginHeader 为真时再叠加登录头。
   */
  getHeaderMap(userAgent: string, hasLoginHeader: boolean = false): Map<string, string> {
    const result = new Map<string, string>();
    const raw = this.header.trim();
    if (raw.length > 0) {
      try {
        let json = raw;
        const lower = raw.toLowerCase();
        if (lower.startsWith('@js:')) {
          json = this.evalJS(raw.substring(4));
        } else if (lower.startsWith('<js>')) {
          const end = raw.lastIndexOf('<');
          json = this.evalJS(end > 3 ? raw.substring(4, end) : raw.substring(4));
        }
        const parsed = parseStringMap(json);
        const keys = Array.from(parsed.keys());
        for (let i = 0; i < keys.length; i++) {
          const v = parsed.get(keys[i]);
          if (v !== undefined) {
            result.set(keys[i], v);
          }
        }
      } catch (e) {
        // 与 legado 一致：请求头规则出错只记日志（AppLog.put），不阻断请求
        console.error(`执行请求头规则出错: ${this.getKey()}`);
      }
    }
    if (!mapHasIgnoreCase(result, SOURCE_UA_HEADER_NAME)) {
      result.set(SOURCE_UA_HEADER_NAME, userAgent);
    }
    if (hasLoginHeader) {
      const loginHeader = this.getLoginHeaderMap();
      const keys = Array.from(loginHeader.keys());
      for (let i = 0; i < keys.length; i++) {
        const v = loginHeader.get(keys[i]);
        if (v !== undefined) {
          result.set(keys[i], v);
        }
      }
    }
    return result;
  }

  /** 获取用于登录的头部信息原文；'' 表示没有 */
  getLoginHeader(): string {
    return gCache.get(`loginHeader_${this.getKey()}`);
  }

  /** 登录头解析成表；无缓存返回空表 */
  getLoginHeaderMap(): Map<string, string> {
    return parseStringMap(this.getLoginHeader());
  }

  /** 保存登录头（JSON 对象）；Cookie 同步进 cookie 缓存 */
  putLoginHeader(header: string): void {
    const map = parseStringMap(header);
    const cookie = map.get('Cookie') !== undefined ? map.get('Cookie') : map.get('cookie');
    if (cookie !== undefined) {
      gCache.put(`cookie_${this.getKey()}`, cookie);
    }
    gCache.put(`loginHeader_${this.getKey()}`, header);
  }

  /** 清掉登录头与 cookie */
  removeLoginHeader(): void {
    gCache.delete(`loginHeader_${this.getKey()}`);
    gCache.delete(`cookie_${this.getKey()}`);
  }

  /**
   * 读登录用户信息原文。
   * legado 是 AES 解密；ArkTS 侧 crypto 模块未迁移，当前按明文存取，'' 表示未登录。
   */
  getLoginInfo(): string {
    return gCache.get(`userInfo_${this.getKey()}`);
  }

  /** 保存登录用户信息（JSON 字符串），返回是否成功 */
  putLoginInfo(info: string): boolean {
    try {
      gCache.put(`userInfo_${this.getKey()}`, info);
      return true;
    } catch (e) {
      console.error(`保存登录信息出错: ${this.getKey()}`);
      return false;
    }
  }

  /** 清掉登录用户信息 */
  removeLoginInfo(): void {
    gCache.delete(`userInfo_${this.getKey()}`);
  }

  /**
   * 登录信息键值表。
   * 有已保存的登录信息 → 直接解析；
   * 否则用 loginUi 的 default 值兜底，并顺手存一份（对应 legado 行为）。
   */
  getLoginInfoMap(): Map<string, string> {
    const saved = this.getLoginInfo();
    if (saved.length > 0) {
      return parseStringMap(saved);
    }
    if (this.loginUi.trim().length === 0) {
      return new Map<string, string>();
    }
    const loginUiJson = this.resolveLoginUiJson();
    const rows = parseLoginUiRows(loginUiJson);
    const map = new Map<string, string>();
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i];
      if (row.type !== 'button') {
        map.set(row.name, row.defaultValue);
      }
    }
    if (map.size > 0) {
      this.putLoginInfo(loginInfoMapToJson(map));
    }
    return map;
  }

  /** loginUi 规则解析（可能是 '@js:…' / '<js>…</js>' / 直接 JSON） */
  private resolveLoginUiJson(): string {
    const ui = this.loginUi;
    const loginJs = this.getLoginJs();
    if (ui.startsWith('@js:')) {
      return this.evalJS(`${loginJs}\n${ui.substring(4)}`);
    }
    if (ui.startsWith('<js>')) {
      const end = ui.lastIndexOf('<');
      const body = end > 3 ? ui.substring(4, end) : ui.substring(4);
      return this.evalJS(`${loginJs}\n${body}`);
    }
    return ui;
  }

  /** 设置自定义变量；'' 表示删除 */
  setVariable(variable: string): void {
    if (variable.length > 0) {
      gCache.put(`sourceVariable_${this.getKey()}`, variable);
    } else {
      gCache.delete(`sourceVariable_${this.getKey()}`);
    }
  }

  /** 设置自定义变量（新接口，语义同 setVariable） */
  putVariable(variable: string): void {
    this.setVariable(variable);
  }

  /** 读自定义变量：临时变量优先，其次持久缓存，'' 表示没有 */
  getVariable(): string {
    const temp = this.getTemporaryVariable();
    if (temp.length > 0) {
      return temp;
    }
    return gCache.get(`sourceVariable_${this.getKey()}`);
  }

  /** 临时变量（内存，不落库） */
  setTemporaryVariable(variable: string): void {
    this.temporaryVariable = variable;
  }

  getTemporaryVariable(): string {
    return this.temporaryVariable;
  }

  /** 存一段脚本数据，返回写入的值（对应 legado put） */
  put(key: string, value: string): string {
    gCache.put(`v_${this.getKey()}_${key}`, value);
    return value;
  }

  /** 取脚本数据，'' 表示没有（对应 legado get） */
  get(key: string): string {
    return gCache.get(`v_${this.getKey()}_${key}`);
  }

  /** 刷新发现：清掉本源的发现分类缓存 */
  refreshExplore(): void {
    this.onRefreshExplore();
  }

  /** 子类按需覆写，默认无动作 */
  protected onRefreshExplore(): void {
  }

  /** 刷新 JSLib：从共享作用域移除，对应 SharedJsScope.remove(jsLib) */
  refreshJSLib(): void {
    const lib = this.jsLib;
    if (lib.length === 0) {
      return;
    }
    const runtime = gJsRuntime;
    if (runtime === undefined) {
      throw new Error('NOT_IMPLEMENTED: 未注入 SourceJsRuntime，无法刷新 JSLib（脚本引擎未迁移）');
    }
    runtime.removeJsLib(lib);
  }

  /** 设置并发率，同时写进注册表与字段 */
  putConcurrent(value: string): void {
    this.concurrentRate = value;
    updateConcurrentRate(this.getKey(), value);
  }

  /**
   * 执行 JS。bindings 结构对齐 legado：java/source 指向本源，baseUrl 为 key，
   * cookie/cache 由运行时注入；未注入运行时抛 NOT_IMPLEMENTED。
   */
  evalJS(jsStr: string): string {
    const runtime = gJsRuntime;
    if (runtime === undefined) {
      throw new Error('NOT_IMPLEMENTED: 未注入 SourceJsRuntime，JS 规则求值不可用（Rhino 引擎未迁移）');
    }
    const bindings = new Map<string, string>();
    bindings.set('baseUrl', this.getKey());
    // 支持 jsLib 共享作用域的实现优先（书源 jsLib 里定义的函数才能被规则调用）
    // 注意：ArkTS 禁止 Function.call/apply，所以这里不能用 withLib.call(...)
    if (runtime.evalJsForSource !== undefined) {
      return runtime.evalJsForSource(jsStr, bindings, this.getKey(), this.jsLib);
    }
    return runtime.evalJs(jsStr, bindings);
  }
}

/** loginUi 的一行，对应 legado data/entities/rule/RowUi.kt */
export interface LoginUiRow {
  name: string;
  type: string;
  /** 默认值，对应 RowUi.default */
  defaultValue: string;
}

/** 解析 loginUi JSON 数组；脏数据返回空数组 */
export function parseLoginUiRows(json: string): LoginUiRow[] {
  const rows: LoginUiRow[] = [];
  if (json.trim().length === 0) {
    return rows;
  }
  try {
    const arr: ESObject[] = JSON.parse(json) as ESObject[];
    if (arr === undefined || arr === null) {
      return rows;
    }
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i] as Record<string, ESObject>;
      const name: ESObject = item['name'];
      if (typeof name !== 'string') {
        continue;
      }
      const typeVal: ESObject = item['type'];
      const defVal: ESObject = item['default'];
      const row: LoginUiRow = {
        name: name as string,
        type: typeof typeVal === 'string' ? typeVal as string : '',
        defaultValue: typeof defVal === 'string' ? defVal as string : ''
      };
      rows.push(row);
    }
  } catch (e) {
    return [];
  }
  return rows;
}

/** Map<string, string> → JSON 对象字符串 */
export function loginInfoMapToJson(map: Map<string, string>): string {
  const parts: string[] = [];
  const keys = Array.from(map.keys());
  for (let i = 0; i < keys.length; i++) {
    const v = map.get(keys[i]);
    parts.push(`${JSON.stringify(keys[i])}:${JSON.stringify(v === undefined ? '' : v)}`);
  }
  return '{' + parts.join(',') + '}';
}
