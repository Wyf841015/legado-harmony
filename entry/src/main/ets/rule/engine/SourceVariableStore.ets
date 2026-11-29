/**
 * 书源级共享变量表（对应上游的 source 共享作用域）。
 *
 * 为什么需要：书源常见的写法是在 searchUrl 的 `@js:` 段里
 *   `java.put('key', key)`，然后在 bookList 的 `<js>` 段里
 *   `java.get('key')` 取出来做过滤。
 *
 * 但这两段由**不同实例**执行：searchUrl 归 AnalyzeUrl，bookList 归 AnalyzeRule。
 * 各自的变量表互不相通，于是 get 拿到空值 —— 轻则过滤条件失效，重则整条
 * JS 抛错把列表打成 0 条（长佩文学这类源就是这么挂的）。
 *
 * 所以按书源 key 维护一张共享表，两边都读写同一份。
 */
export class SourceVariableStore {
  /** 书源 key → 变量表 */
  private static stores: Map<string, Map<string, string>> = new Map<string, Map<string, string>>();

  /** 取书源对应的变量表（不存在则创建） */
  static of(sourceKey: string): Map<string, string> {
    const key: string = (sourceKey === null || sourceKey === undefined || sourceKey.length === 0)
      ? '@default' : sourceKey;
    const existing: Map<string, string> | undefined = SourceVariableStore.stores.get(key);
    if (existing !== undefined) {
      return existing;
    }
    const created: Map<string, string> = new Map<string, string>();
    SourceVariableStore.stores.set(key, created);
    return created;
  }

  /**
   * 清空某个书源的变量。
   *
   * 每次搜索/详情开始时清一次：书源的 put 是「本次请求内的临时值」，
   * 留着上一轮的值会让过滤条件用错关键词。缺省 true 的语义由调用方决定。
   */
  static reset(sourceKey: string): void {
    SourceVariableStore.of(sourceKey).clear();
  }

  /** 全清（换书源库时用） */
  static clearAll(): void {
    SourceVariableStore.stores.clear();
  }

  /** 当前登记的书源数量（诊断用） */
  static size(): number {
    return SourceVariableStore.stores.size;
  }
}
