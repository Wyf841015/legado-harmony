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
  /**
   * 同时保留多少个书源的变量表。
   *
   * 不设上限的话，全扫几千个书源时这里会一个源一份地只增不减：
   * 而且书源的 `java.put` 常常存整段文本（简介、请假条、章节列表），
   * 累积起来能到几十 MB 且**永不释放**。超出上限就按插入顺序淘汰最早的
   * （Map 保序），只影响早就跑完的老源，正在用的源不受影响。
   */
  private static readonly SOFT_LIMIT: number = 256;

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
    SourceVariableStore.evictIfNeeded();
    const created: Map<string, string> = new Map<string, string>();
    SourceVariableStore.stores.set(key, created);
    return created;
  }

  /**
   * 释放某个书源的变量表（体检这类批量流程跑完一个源就调一次）。
   * 与 reset 的区别：reset 只清值、留着外层 Map 条目；drop 连条目一起删。
   */
  static drop(sourceKey: string): void {
    const key: string = (sourceKey === null || sourceKey === undefined || sourceKey.length === 0)
      ? '@default' : sourceKey;
    SourceVariableStore.stores.delete(key);
  }

  /** 超过上限时按插入顺序淘汰最早的，直到低于上限 */
  private static evictIfNeeded(): void {
    while (SourceVariableStore.stores.size >= SourceVariableStore.SOFT_LIMIT) {
      const oldest: string | undefined = SourceVariableStore.stores.keys().next().value;
      if (oldest === undefined) {
        return;
      }
      SourceVariableStore.stores.delete(oldest);
    }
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
