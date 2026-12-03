/**
 * 异步操作的描述、缓存与"需要异步"信号。
 *
 * ## 为什么不用生成器把解释器改成 async
 *
 * 把整个解释器改成可挂起的生成器，等于重写求值核心（语句执行、函数调用、闭包全部
 * 要改成 `yield` 链），而且规则引擎本身是同步 API，改完还得把所有调用点（书源详情、
 * 目录、正文、搜索、发现、体检…）一起改成 `await` —— 那是换实现。
 *
 * 这里用**重放（replay）**：
 *   1. 同步求值，跑到 `java.webView(...)` 这种必须等异步的调用时，
 *      把请求记进 `JsAsyncOp` 并抛 `JsAsyncPendingError`；
 *   2. 驱动层（`AnalyzeRule.getStringAsync` 等）捕获它 → 真正去 await 异步操作 →
 *      结果放进 `JsAsyncCache`；
 *   3. **重新从头求值**，这次同样的调用在缓存里查到结果，直接返回，继续往下跑。
 *
 * 代价是"N 个异步调用 = 重放 N 次规则"，但规则求值本身是纯计算（毫秒级），
 * 比一次 WebView 往返（秒级）便宜得多。而且这样做**不需要改解释器核心**，
 * 书源作者写的同步规则照样成立。
 *
 * 为了让重放不产生副作用/重复网络请求：
 *   · `ajax/get/post` 在重放模式下也走缓存（同一个 URL+参数只真的请求一次）；
 *   · `java.put` 这类写操作是幂等的（覆盖同一个 key），重放无副作用。
 */

/** 一次需要异步完成的操作 */
export class JsAsyncOp {
  /** 'webView' | 'webViewSource' | 'webViewOverrideUrl' | 'browserAwait' */
  kind: string = '';
  /** 缓存键（同一次规则求值内唯一） */
  key: string = '';
  /** 页面地址 */
  url: string = '';
  /** 要在页面里执行的脚本（webView 族） */
  js: string = '';
  /** 预置 HTML（上游 webView 的第一个参数；本工程不支持注入，留作缓存键与提示用） */
  html: string = '';
  /** 打开浏览器时的标题 */
  title: string = '';
  /** 额外参数原始文本（timeout / sourceRegex 等，拼进 key 避免不同参数互相污染） */
  extra: string = '';

  constructor(kind: string, url: string, js: string, html: string, title: string, extra: string) {
    this.kind = kind;
    this.url = url;
    this.js = js;
    this.html = html;
    this.title = title;
    this.extra = extra;
    this.key = `${kind}\\u0001${url}\\u0001${js}\\u0001${html.length}\\u0001${extra}`;
  }
}

/** "这个脚本需要异步能力"信号；必须一路穿透到驱动层，不能被降级吞掉 */
export class JsAsyncPendingError extends Error {
  op: JsAsyncOp;

  constructor(op: JsAsyncOp) {
    super(`需要异步执行：${op.kind} ${op.url}`);
    this.op = op;
    this.name = 'JsAsyncPendingError';
  }
}

/** 一次规则求值（跨重放轮次）共享的结果缓存 */
export class JsAsyncCache {
  private items: Map<string, string> = new Map<string, string>();

  has(key: string): boolean {
    return this.items.has(key);
  }

  get(key: string): string | undefined {
    return this.items.get(key);
  }

  put(key: string, value: string): void {
    this.items.set(key, value);
  }

  size(): number {
    return this.items.size;
  }

  /** 已缓存的键（诊断/测试用） */
  keys(): string[] {
    const out: string[] = [];
    this.items.forEach((v: string, k: string): void => {
      out.push(k);
    });
    return out;
  }
}

/** 判断一个异常是不是"需要异步"信号（跨模块 catch 时用） */
export function isAsyncPending(raw: ESObject): boolean {
  return raw instanceof JsAsyncPendingError;
}
