/**
 * 异步操作解析器（解析 WebView / 浏览器等待这类"规则求值中途要等"的能力）。
 *
 * ## 为什么用注册表而不是直接 import WebViewFetcher
 *
 * `WebViewFetcher` 依赖 `@kit.ArkWeb`（UI/平台能力）。规则引擎（`rule/`）是纯计算层，
 * 一旦 import 它，只测规则解析的 Node 单测就会因为平台模块缺失而挂
 * （这轮已经踩过一次：`router` 进 AnalyzeRule 让一批测试整文件失败）。
 *
 * 所以方向是**应用层 → 规则层**注册：
 *   · 应用启动时（`EntryAbility.onCreate`）注册一个用 `WebViewFetcher` 实现的解析器；
 *   · 规则引擎侧只认 `AsyncOpResolver` 接口；没注册时抛错并说明原因，不静默返回空。
 */

import { JsAsyncOp } from './interp/JsAsyncOp';

/** 异步操作解析器：把一个待执行操作真正跑出来 */
export interface AsyncOpResolver {
  /**
   * 执行操作并返回结果文本（webView 族返回脚本结果或整页 HTML）。
   * 失败返回空串（驱动层会把它当作该操作的结果记进缓存，避免无限重放）。
   */
  resolve(op: JsAsyncOp): Promise<string>;
}

export class AsyncOpRegistry {
  private static resolver: AsyncOpResolver | null = null;

  static register(resolver: AsyncOpResolver | null): void {
    AsyncOpRegistry.resolver = resolver;
  }

  static isReady(): boolean {
    return AsyncOpRegistry.resolver !== null;
  }

  /** 拿解析器；没注册返回 null（调用方据此给明确报错） */
  static get(): AsyncOpResolver | null {
    return AsyncOpRegistry.resolver;
  }
}
