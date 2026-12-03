/**
 * 打开前台浏览器的能力注入点。
 *
 * ## 为什么要有这一层（而不是在 AnalyzeRule 里直接 import router）
 *
 * 书源脚本里的 `java.startBrowser(url, title)` 要打开登录页，这本质是 UI 行为，
 * 但**规则引擎（rule/）不应该依赖 ArkUI**：
 *   · 分层上 rule 是纯计算层，UI 层的 router 进来会让它无法在 Node 单测/后台任务里
 *     被加载（实测：`import { router } from '@kit.ArkUI'` 让一批只测规则解析的
 *     单测直接 `Cannot find module '@kit.ArkUI'` 全红）；
 *   · 反过来，UI 层注册一个回调就行，方向是 UI → rule，不是 rule → UI。
 *
 * ## 用法
 *
 * 应用启动时注册一次（见 `EntryAbility.onCreate`）：
 * ```ts
 * BrowserLauncher.register((url, title) => {
 *   router.pushUrl({ url: 'pages/WebViewPage', params: { url, title } });
 * });
 * ```
 * 规则引擎侧只调 `BrowserLauncher.open(...)`；没注册时返回 false（规则照常继续，
 * 不会因为打不开浏览器就整章失败）。
 */

/** 打开浏览器的实现（由 UI 层提供） */
export type BrowserOpenFn = (url: string, title: string) => void;

export class BrowserLauncher {
  private static opener: BrowserOpenFn | null = null;

  /** 注册实现（传 null 取消注册，测试里用得到） */
  static register(opener: BrowserOpenFn | null): void {
    BrowserLauncher.opener = opener;
  }

  /** 是否已注册 */
  static isReady(): boolean {
    return BrowserLauncher.opener !== null;
  }

  /**
   * 打开浏览器。
   * @returns true = 已交给 UI；false = 没注册实现（调用方据此决定要不要提示用户）
   */
  static open(url: string, title: string): boolean {
    if (url.length === 0) {
      return false;
    }
    const opener: BrowserOpenFn | null = BrowserLauncher.opener;
    if (opener === null) {
      return false;
    }
    try {
      opener(url, title);
      return true;
    } catch (raw) {
      console.warn('[BrowserLauncher] 打开浏览器失败: ' + `${raw}`);
      return false;
    }
  }
}
