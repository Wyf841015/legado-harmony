/**
 * 新加入书架的书籍「后台补目录」注册中心（零依赖）。
 *
 * 为什么要这一层：BookRepository 是数据层，不能自己按书源规则发网络请求；
 * 而真正会拉目录的 BookInfoViewModel 又反过来 import 了 SearchViewModel / BookRepository。
 * 若数据层直接 import 补目录服务就成环（ArkTS 对循环 import 很敏感）。
 * 这里只放一个零依赖的接口 + 全局槽位，由 EntryAbility 在启动时把平台实现
 * （DefaultShelfTocPrefetcher）注入进来，依赖方向保持
 * 「应用入口 → 服务 → ViewModel → Repository → 本注册中心」，
 * 与 BrowserLauncher / AsyncOpRegistry / TtsEngineStore 的注册方式一致。
 *
 * 关键约束：**补目录绝不能阻塞加入书架**。统一走
 * prefetchShelfTocInBackground()：不 await、吞掉所有异常。
 */

/** 后台补目录接口：按 bookUrl 拉目录并落库（实现方自行保证失败不外抛） */
export interface ShelfTocPrefetcher {
  prefetch(bookUrl: string): Promise<void>;
}

let activePrefetcher: ShelfTocPrefetcher | null = null;

/** 应用启动时注册平台实现；传 null 可关闭（如单测 / 离线环境） */
export function setShelfTocPrefetcher(prefetcher: ShelfTocPrefetcher | null): void {
  activePrefetcher = prefetcher;
}

export function getShelfTocPrefetcher(): ShelfTocPrefetcher | null {
  return activePrefetcher;
}

/**
 * fire-and-forget 触发补目录。
 * 未注册实现 / 同步抛错 / Promise reject 都只记一条 warn，不影响调用方的结果与耗时。
 */
export function prefetchShelfTocInBackground(bookUrl: string): void {
  if (bookUrl.length === 0) {
    return;
  }
  const prefetcher: ShelfTocPrefetcher | null = activePrefetcher;
  if (prefetcher === null) {
    return;
  }
  try {
    const task: Promise<void> = prefetcher.prefetch(bookUrl);
    task.catch((raw: Object): void => {
      console.warn('[ShelfTocPrefetch] 后台补目录失败: ' + `${raw}`);
    });
  } catch (raw) {
    console.warn('[ShelfTocPrefetch] 后台补目录启动失败: ' + `${raw}`);
  }
}
