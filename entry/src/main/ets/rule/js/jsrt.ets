/**
 * 常驻隐藏 Web 组件（jsRt）接入说明 + 初始化助手。
 *
 * ⚠ 本文件**故意不含任何 ArkUI 代码**（没有 struct / build / @Builder）：
 *   · J1 只交付「桥接骨架」，UI 挂载是 P4 的事（首页根节点）
 *   · ArkWeb 的 WebviewController 必须绑定真实 Web 组件才能调非静态方法，
 *     否则抛 17100001（"The WebviewController must be associated with a Web component"）
 *     —— 所以 controller 只能由 UI 层创建后传进来
 *
 * ── 首页怎么挂（P4 照抄即可） ─────────────────────────────────────────────
 *
 *   import { webview } from '@kit.ArkWeb';
 *   import { JSRT_PAGE_SRC, JsRuntime } from '../rule/js/jsrt';
 *
 *   @Entry
 *   @Component
 *   struct Index {
 *     private jsRt: webview.WebviewController = new webview.WebviewController();
 *
 *     build() {
 *       Stack() {
 *         // ...首页自己的内容...
 *
 *         // 常驻隐藏 Web：1x1 + 全透明，但组件是活着的
 *         Web({ src: JSRT_PAGE_SRC, controller: this.jsRt })
 *           .width(1).height(1).opacity(0)
 *           // ① controller 一就绪就绑定 + 注册 proxy（**必须在页面首次加载完成之前**，
 *           //    否则注册要等 reload 才对 JS 可见）
 *           .onControllerAttached(() => {
 *             JsRuntime.onControllerAttached(this.jsRt);
 *           })
 *           // ② 页面加载完跑一次 J1 自检，结果打日志（打通就可以把这段删掉）
 *           .onPageEnd(() => {
 *             JsRuntime.onPageEnd();
 *           })
 *           // ③ 首次进页面时把 toast 落点交给 UI（可选）
 *           .onAppear(() => {
 *             JsRuntime.bindToastSink(this.getUIContext());
 *           })
 *       }
 *     }
 *   }
 *
 * ── 三条硬约束（踩了必崩/必失效） ─────────────────────────────────────────
 *   1. 组件要**常驻**：挂在首页根节点，别放进 TabContent / Navigation 的子页里，
 *      一旦被销毁，controller 立刻失效（17100001），后台书源任务全挂。
 *   2. 注册时机：registerJavaScriptProxy 之后页面要重载对象才出现在 JS 里。
 *      JsRuntime.onControllerAttached() 就是为此把 attach + registerBridge 绑在一起，
 *      在页面开始加载前完成注册，因此不需要额外 refresh。真错过了时机就调
 *      JsEngine.getInstance().refreshPage() 补一次。
 *   3. 页面来源：默认用内联 data: URL（见 JSRT_PAGE_SRC），这样不用往 resources 里加文件。
 *      如果真机上 data: 页面被拦（或 J2 之后书源 JS 要发 XHR、需要正常 origin），
 *      换成 rawfile：把 JSRT_HTML 存成 entry/src/main/resources/rawfile/jsrt.html，
 *      Web({ src: $rawfile('jsrt.html'), ... })；或者 controller.loadData(JSRT_HTML, 'text/html', 'UTF-8')。
 *
 * ── 已验证 / 未验证 ─────────────────────────────────────────────────────
 *   ✓ 类型层：.compiler 全量检查 0 错误（registerJavaScriptProxy 的 methodList 同步返回值签名）
 *   ✗ 真机层：同步 proxy 从 JS 线程回调 ETS 主线程的实测（P2.6 风险 1）需要装到设备上跑 JsRuntime.selfTest()
 */
import { webview } from '@kit.ArkWeb';
import { UIContext, promptAction } from '@kit.ArkUI';
import { JavaBridge, JsToastSink } from './JavaBridge';
import { JsEngine, JsSelfTestResult } from './JsEngine';
import { Codec } from '../../utils/Codec';

const JSRT_TAG: string = '[JsRuntime]';

/** toast 停留时长（毫秒），长 toast 用后者 */
const TOAST_SHORT_MS: number = 2000;
const TOAST_LONG_MS: number = 3500;

/**
 * 隐藏页面的最小 HTML：空 body，不加载任何外部资源（避免网络权限/白屏等待）。
 * 留一个 #jsrt 标记只是为了调试时能在 DevTools 里认出这是哪个页面。
 */
export const JSRT_HTML: string = '<!DOCTYPE html><html><head><meta charset="utf-8">'
  + '<title>legado jsrt</title></head><body><div id="jsrt"></div></body></html>';

/** 直接喂给 Web({ src }) 的 data: URL（整段 percent 编码，中文/引号都不会切断 URL） */
export const JSRT_PAGE_SRC: string = 'data:text/html;charset=utf-8,' + Codec.encodeUriComponent(JSRT_HTML);

/**
 * 把 legado 的 toast 落到鸿蒙的 promptAction 上。
 * 用 UIContext.getPromptAction() 而不是全局 promptAction.showToast()：
 * 后者自 API 18 起 deprecated，而且会有「UI context 不明确」的问题。
 */
class PromptToastSink implements JsToastSink {
  private ctx: UIContext;

  constructor(ctx: UIContext) {
    this.ctx = ctx;
  }

  show(message: string, long: boolean): void {
    try {
      const options: promptAction.ShowToastOptions = {
        message: message,
        duration: long ? TOAST_LONG_MS : TOAST_SHORT_MS,
      };
      this.ctx.getPromptAction().showToast(options);
    } catch (e) {
      // toast 失败不能影响书源执行
      console.warn(`${JSRT_TAG} toast 失败（已忽略）: ${message}`);
    }
  }
}

/**
 * 隐藏 Web 组件的初始化助手。UI 层只需要在三个生命周期回调里各调一行。
 */
export class JsRuntime {
  /**
   * Web 组件的 onControllerAttached 里调：绑定 controller + 注册同步 proxy。
   * 返回 false 表示注册失败（看日志里的 BusinessError code）。
   */
  static onControllerAttached(controller: webview.WebviewController): boolean {
    const engine: JsEngine = JsEngine.getInstance();
    engine.attach(controller);
    const ok: boolean = engine.registerBridge();
    if (!ok) {
      console.error(`${JSRT_TAG} 桥接注册失败，java.xxx 在页面里不可用`);
    }
    return ok;
  }

  /**
   * Web 组件的 onPageEnd 里调：跑一次 J1 闭环自检并打日志。
   * 自检成功说明「隐藏 Web → 同步 proxy → java.md5Encode 同步拿返回值」这条链是通的。
   */
  static onPageEnd(): void {
    const engine: JsEngine = JsEngine.getInstance();
    if (!engine.isReady()) {
      console.warn(`${JSRT_TAG} 页面已加载，但桥接还没注册（注册晚于加载？需要 refreshPage()）`);
      return;
    }
    engine.selfTest()
      .then((result: JsSelfTestResult) => {
        if (result.passed()) {
          console.info(`${JSRT_TAG} J1 自检通过：${result.describe()}`);
        } else {
          console.error(`${JSRT_TAG} J1 自检未通过：${result.describe()}`);
        }
      })
      .catch((e: ESObject) => {
        console.error(`${JSRT_TAG} J1 自检异常: ${e as string}`);
      });
  }

  /** 手动跑自检（调试页用） */
  static selfTest(): Promise<JsSelfTestResult> {
    return JsEngine.getInstance().selfTest();
  }

  /** 绑定 toast 落点；传 null 解绑（之后 toast 只入队 + 打日志） */
  static bindToastSink(ctx: UIContext | null): void {
    if (ctx === null) {
      JavaBridge.bindToastSink(null);
      return;
    }
    JavaBridge.bindToastSink(new PromptToastSink(ctx));
  }

  /** 桥接是否可用（已绑定 + 已注册） */
  static isReady(): boolean {
    return JsEngine.getInstance().isReady();
  }

  /** 页面销毁前调：撤销 proxy 注册并解绑，避免 JS proxy 泄漏 */
  static dispose(): void {
    JsEngine.getInstance().detach();
    JavaBridge.bindToastSink(null);
    console.info(`${JSRT_TAG} 已释放`);
  }
}
