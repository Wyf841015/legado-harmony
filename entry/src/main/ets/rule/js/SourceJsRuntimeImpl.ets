/**
 * SourceJsRuntime 的实现：书源实体层（BaseSource）的 JS 求值入口。
 *
 * 之前这里完全没人实现 —— BaseSource.evalJS 里写着"未注入 SourceJsRuntime，
 * JS 规则求值不可用（Rhino 引擎未迁移）"，于是两条真实功能一直是坏点：
 *   ① `getHeaderMap` 的 `@js:` / `<js>` 请求头规则：很多书源的签名头、
 *      动态 Cookie 都写在这里。抛错后被 catch 掉只记一句日志 → 请求头丢失 → 书源请求 401/403
 *   ② `login()` 登录脚本（loginUi 里的 login 函数）
 *
 * 实现复用同一个同步解释器（rule/js/interp），并额外支持 **jsLib 共享作用域**：
 * legado 里 jsLib 是「每个书源一份的 JS 库」，先执行一次，之后该源的所有规则都能调用
 * 其中定义的函数。要做到这点必须让同一书源的多次求值落在**同一个作用域**里，
 * 所以这里按 sourceKey 缓存作用域，并在第一次见到某源时执行它的 jsLib。
 *
 * 失败策略：抛错（与 BaseSource 的契约一致——调用方 getHeaderMap/login 自己会 catch，
 * 静默返回空串会让"请求头规则写错"表现为"书源突然 403"，极难排查）。
 */
import { SourceJsRuntime } from '../../core/BaseSource';
import { JsInterp, JsScope } from './interp/JsInterp';
import { evalJsSync } from './interp/JsInterp';

/** 缓存的 jsLib 状态 */
class LibState {
  scope: JsScope;
  /** 已执行过的 jsLib 原文（换了 jsLib 要重跑） */
  loadedLib: string = '';
  /** 上一次执行 jsLib 是否失败 */
  libFailed: boolean = false;
  libError: string = '';

  constructor(scope: JsScope) {
    this.scope = scope;
  }
}

/** 最多缓存多少个书源的作用域（书源可能几十上百个，防内存无限涨） */
const MAX_CACHED_SOURCES: number = 8;

export class SourceJsRuntimeImpl implements SourceJsRuntime {
  private interp: JsInterp = new JsInterp();
  private libs: Map<string, LibState> = new Map<string, LibState>();
  /** 插入顺序（淘汰最老的） */
  private order: string[] = [];

  /**
   * 在某书源的作用域里求值。
   *
   * @param jsCode   规则里的 JS
   * @param bindings 绑定变量（baseUrl 等，由 BaseSource 传入）
   * @param sourceKey 书源 key；空串则用一次性作用域（不缓存）
   * @param jsLib    该源的 jsLib（首次见到或内容变化时执行一次）
   */
  evalJsForSource(jsCode: string, bindings: Map<string, string>, sourceKey: string,
    jsLib: string): string {
    if (sourceKey.length === 0) {
      return evalJsSync(jsCode, bindings);
    }
    const state: LibState = this.stateOf(sourceKey, jsLib);
    if (state.libFailed) {
      // jsLib 本身有语法错误：不终止规则求值（规则本身可能不依赖 jsLib），但要抛给调用方看
      throw new Error(`jsLib 执行失败：${state.libError}`);
    }
    return this.interp.runInScope(jsCode, bindings, state.scope);
  }

  /** 取（或建）某源的作用域，必要时执行 jsLib */
  private stateOf(sourceKey: string, jsLib: string): LibState {
    let state: LibState | undefined = this.libs.get(sourceKey);
    if (state === undefined) {
      state = new LibState(this.interp.createScope());
      this.libs.set(sourceKey, state);
      this.order.push(sourceKey);
      this.evictIfNeeded();
    }
    const lib: string = jsLib === null || jsLib === undefined ? '' : jsLib.trim();
    if (lib.length > 0 && state.loadedLib !== lib) {
      try {
        this.interp.runInScope(lib, new Map<string, string>(), state.scope);
        state.loadedLib = lib;
        state.libFailed = false;
        state.libError = '';
      } catch (raw) {
        state.loadedLib = lib;
        state.libFailed = true;
        state.libError = (raw as Error).message;
      }
    }
    return state;
  }

  /** 超上限时丢最老的（连带它的 jsLib 状态） */
  private evictIfNeeded(): void {
    while (this.order.length > MAX_CACHED_SOURCES) {
      const oldest: string | undefined = this.order.shift();
      if (oldest !== undefined) {
        this.libs.delete(oldest);
      }
    }
  }

  /** SourceJsRuntime 接口：不带 sourceKey 的通用入口 */
  evalJs(jsCode: string, bindings: Map<string, string>): string {
    return evalJsSync(jsCode, bindings);
  }

  /**
   * SourceJsRuntime 接口：移除某源的 jsLib。
   *
   * 我们的实现里 jsLib 只活在该源的作用域内，所以"移除"= 丢掉它的作用域缓存
   * （下次求值会重新执行 jsLib）。不像 legado 那样有全局 sharedJsScope 需要清变量。
   */
  removeJsLib(jsLib: string): void {
    const lib: string = jsLib === null || jsLib === undefined ? '' : jsLib.trim();
    const drop: string[] = [];
    this.libs.forEach((state: LibState, key: string): void => {
      if (state.loadedLib === lib) {
        drop.push(key);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      this.libs.delete(drop[i]);
      const at: number = this.order.indexOf(drop[i]);
      if (at >= 0) {
        this.order.splice(at, 1);
      }
    }
  }

  /** 清空所有缓存（退出书籍/换源后可调；调试用） */
  reset(): void {
    this.libs.clear();
    this.order = [];
  }

  /** 当前缓存了几个源（单测用） */
  cachedSourceCount(): number {
    return this.libs.size;
  }
}

/** 全局单例（EntryAbility 启动时注册给 BaseSource） */
export const SOURCE_JS_RUNTIME: SourceJsRuntimeImpl = new SourceJsRuntimeImpl();
