/**
 * 给 AnalyzeRule 注入书源级上下文（Cookie / 请求头 / 设备标识）。
 *
 * 为什么需要这一层：书源 @js 里经常写 `java.getCookie()`、`java.getHeaderMap()`，
 * 上游是把 AnalyzeRule 实例本身当 `java` 塞给 JS（`bindings["java"] = this`），
 * 所以这些方法天然能读到当前书源的 cookie 和 header。
 *
 * 我们这边 AnalyzeRule 拿不到数据库，也不该为了一次规则求值去查库，
 * 所以由调用方（SearchViewModel / BookInfoViewModel 等）在拼请求时顺手注入 ——
 * 反正那些值本来就在手上。
 *
 * 统一走这个函数而不是各处手写：注入点分散在 5-6 个 ViewModel 里，
 * 将来要加字段（比如代理信息）只改一处。
 */
import { BaseSource } from '../../core/BaseSource';
import { AnalyzeRule } from './AnalyzeRule';
import { CookieStore } from '../../net/CookieStore';

/** 没配置 UA 时的默认值，与上游 OkHttp 拦截器保持一致 */
export const DEFAULT_SOURCE_UA: string =
  'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/120.0.0.0 Mobile Safari/537.36';

/**
 * 把某个源的 cookie / header 注入到规则引擎。
 *
 * 失败不抛错：这些是「顺带补充」的信息，拿不到时 java.getCookie() 返回空串，
 * 不该因此让整个搜索/详情流程崩掉。
 *
 * @param rule   目标规则引擎实例
 * @param source 当前书源（或其子类）
 * @param userAgent 请求用的 UA；空串取 DEFAULT_SOURCE_UA
 * @param deviceId  设备标识；没有就传空串
 */
export function injectSourceContext(rule: AnalyzeRule, source: BaseSource,
  userAgent: string = '', deviceId: string = ''): void {
  // 共享变量表按书源地址分组：让 searchUrl 段的 java.put 与 bookList 段的 java.get 能互通。
  // key 必须和 AnalyzeUrl 用的 baseUrl 一致（业务层传的就是 bookSourceUrl）。
  // getKey() 在 BookSource 上返回 bookSourceUrl，但测试里的桩对象不一定实现了它。
  try {
    rule.setSourceVarKey(source.getKey());
  } catch (e) {
    rule.setSourceVarKey('');
  }
  let cookie: string = '';
  let headers: Map<string, string> = new Map<string, string>();
  try {
    cookie = CookieStore.getCookieSync(source.getKey());
  } catch (e) {
    cookie = '';
  }
  try {
    headers = source.getHeaderMap(userAgent.length > 0 ? userAgent : DEFAULT_SOURCE_UA, true);
  } catch (e) {
    headers = new Map<string, string>();
  }
  rule.setSourceContext(cookie, headers, deviceId,
    (): void => {
      // java.clearCookie() 时同步清掉持久化，否则下次请求又把旧 cookie 带上
      CookieStore.removeCookie(source.getKey()).catch((): void => {});
    });
}
