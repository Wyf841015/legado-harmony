import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
/**
 * 书源自定义登录表单（对应上游 loginUi）。
 *
 * 上游 loginUi 是一段 JSON（也可以是 @js:/<js> 求值出来的 JSON），描述若干输入行：
 *   [{ "name": "username", "type": "text", "viewName": "账号" },
 *    { "name": "password", "type": "password", "viewName": "密码" },
 *    { "name": "submit",   "type": "button", "viewName": "登录", "action": "/login" }]
 *
 * 支持的 type：text / password / select / toggle / button。
 * 提交时把所有非 button 行的值拼成 key=value&...，POST 到 action（相对路径按 loginUrl 补全），
 * 成功拿到 cookie 后存到 CookieStore，再用 loginCheckJs 校验（如果源里配了）。
 *
 * 没配 loginUi 的源仍然走原来的「打开网页人工登录」，这个页面只负责表单型。
 */
import { router } from '@kit.ArkUI';
import { ToastHelper } from '../ui/ToastHelper';
import { CookieStore } from '../net/CookieStore';
import { HttpClient } from '../net/HttpClient';
import { AnalyzeRule } from '../rule/engine/AnalyzeRule';
import { SHARED_JS_EVALUATOR } from '../rule/js/JsEvaluatorAdapter';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L,
  HMOS_FONT_SUBTITLE_L, HMOS_FONT_SUBTITLE_M, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD,
  HMOS_RADIUS_SHEET, HMOS_RADIUS_SMALL, HMOS_RADIUS_TAG } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { AppButton, APP_BTN_LG, APP_BTN_MD, APP_BTN_PRIMARY, APP_BTN_TEXT } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 表单行（对应上游 RowUi） */
class LoginField {
  name: string = '';
  type: string = 'text';
  action: string = '';
  chars: string[] = [];
  defaultValue: string = '';
  viewName: string = '';
}

@Entry
@Component
struct SourceLoginFormPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @State private sourceName: string = '';
  @State private sourceUrl: string = '';
  @State private loginUrl: string = '';
  @State private loginCheckJs: string = '';
  @State private fields: LoginField[] = [];
  /** 用户填的值，key 是字段名 */
  @State private values: Map<string, string> = new Map<string, string>();
  @State private submitting: boolean = false;
  @State private errorMsg: string = '';
  @State private parseError: string = '';

  aboutToAppear(): void {
    const params = router.getParams() as Record<string, string>;
    if (params !== undefined && params !== null) {
      this.sourceName = params['sourceName'] ?? '';
      this.sourceUrl = params['sourceUrl'] ?? '';
      this.loginUrl = params['loginUrl'] ?? '';
      this.loginCheckJs = params['loginCheckJs'] ?? '';
      const rawUi: string = params['loginUi'] ?? '';
      this.parseForm(rawUi);
    }
  }

  /** 解析 loginUi：普通 JSON 或 @js:/<js> 求值出来的 JSON */
  private parseForm(rawUi: string): void {
    let json: string = rawUi.trim();
    if (json.length === 0) {
      this.parseError = '该书源没有配置 loginUi';
      return;
    }
    try {
      if (json.startsWith('@js:')) {
        const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
        json = analyzer.evalJS(json.substring(4), null);
      } else if (json.startsWith('<js>')) {
        const end: number = json.lastIndexOf('<');
        const body: string = end > 4 ? json.substring(4, end) : json.substring(4);
        const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
        json = analyzer.evalJS(body, null);
      }
      const arr: Object[] = JSON.parse(json) as Object[];
      const out: LoginField[] = [];
      for (let i = 0; i < arr.length; i++) {
        const row = arr[i] as Record<string, Object>;
        const f: LoginField = new LoginField();
        f.name = `${row['name'] ?? ''}`;
        f.type = `${row['type'] ?? 'text'}`;
        f.action = row['action'] === undefined || row['action'] === null ? '' : `${row['action']}`;
        f.viewName = row['viewName'] === undefined || row['viewName'] === null
          ? f.name : `${row['viewName']}`;
        const def = row['default'];
        f.defaultValue = def === undefined || def === null ? '' : `${def}`;
        const chars = row['chars'];
        if (chars !== undefined && chars !== null && Array.isArray(chars)) {
          const list: string[] = [];
          for (let j = 0; j < (chars as Object[]).length; j++) {
            const c = (chars as Object[])[j];
            if (c !== null && c !== undefined) {
              list.push(`${c}`);
            }
          }
          f.chars = list;
        }
        out.push(f);
        if (f.type !== 'button') {
          const initial: string = f.defaultValue.length > 0
            ? f.defaultValue
            : (f.chars.length > 0 ? f.chars[0] : '');
          this.values.set(f.name, initial);
        }
      }
      this.fields = out;
    } catch (e) {
      const err = e as Error;
      this.parseError = `loginUi 解析失败：${err.message}`;
    }
  }

  /** 把 action 补成绝对地址 */
  private resolveAction(action: string): string {
    const base: string = this.loginUrl.length > 0 ? this.loginUrl : this.sourceUrl;
    if (action.length === 0) {
      return base;
    }
    if (action.startsWith('http://') || action.startsWith('https://')) {
      return action;
    }
    if (action.startsWith('/')) {
      const m: RegExp = new RegExp('^(https?://[^/]+)');
      const matched: RegExpMatchArray | null = base.match(m);
      return matched !== null && matched.length > 1 ? matched[1] + action : base + action;
    }
    const slash: number = base.lastIndexOf('/');
    return slash > 0 ? base.substring(0, slash + 1) + action : base;
  }

  private async submit(): Promise<void> {
    if (this.submitting) {
      return;
    }
    this.submitting = true;
    this.errorMsg = '';
    try {
      // 找 button 行的 action 作为提交目标
      let action: string = '';
      for (let i = 0; i < this.fields.length; i++) {
        if (this.fields[i].type === 'button' && this.fields[i].action.length > 0) {
          action = this.fields[i].action;
          break;
        }
      }
      const target: string = this.resolveAction(action);
      // 组装表单体
      const pairs: string[] = [];
      this.values.forEach((v: string, k: string): void => {
        if (k.length > 0) {
          pairs.push(`${encodeURIComponent(k)}=${encodeURIComponent(v)}`);
        }
      });
      const body: string = pairs.join('&');
      const headers: Map<string, string> = new Map<string, string>();
      headers.set('Content-Type', 'application/x-www-form-urlencoded');
      const resp = await HttpClient.post(target, body, headers);
      if (!resp.ok) {
        this.errorMsg = `提交失败：HTTP ${resp.code}`;
        ToastHelper.short(this.errorMsg);
        return;
      }
      // 登录成功：把响应里的 set-cookie 落到该源名下
      const setCookie: string = resp.headers.get('set-cookie') ?? '';
      if (setCookie.length > 0) {
        await CookieStore.replaceCookie(this.sourceUrl, setCookie);
      }
      ToastHelper.short('登录请求已提交');
      // 有 loginCheckJs 就校验一次
      await this.verifyLogin();
      router.back();
    } catch (e) {
      const err = e as Error;
      this.errorMsg = `登录失败：${err.message}`;
      ToastHelper.short(this.errorMsg);
    } finally {
      this.submitting = false;
    }
  }

  /** 跑 loginCheckJs 判断是否真的登上 */
  private async verifyLogin(): Promise<void> {
    if (this.loginCheckJs.trim().length === 0) {
      return;
    }
    let cookie: string = '';
    try {
      cookie = CookieStore.getCookieSync(this.sourceUrl);
    } catch (e) {
      cookie = '';
    }
    const analyzer: AnalyzeRule = new AnalyzeRule(SHARED_JS_EVALUATOR);
    analyzer.setSourceContext(cookie, new Map<string, string>(), '');
    const verdict: string = analyzer.evalJS(this.loginCheckJs, null).trim().toLowerCase();
    if (verdict === 'false' || verdict === '0') {
      ToastHelper.short('登录校验未通过，请检查账号密码');
    }
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  // HarmonyOS 7 标准页面转场：新页淡入并轻微上移，返回时加速淡出
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 300, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: 16 })
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: -8 })
  }

  build() {
    Column() {
      Row() {
        AppButton({
          label: '返回',
          colors: this.colors,
          variant: APP_BTN_TEXT,
          sizeTier: APP_BTN_MD,
          onTap: (): void => { router.back(); }
        })
        Blank()
        Text(`${this.sourceName} 登录`)
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
        Blank()
        Text('').width(32)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })

      if (this.parseError.length > 0) {
        Column() {
          Text(this.parseError)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.error)
          Text('该源的自定义登录表单无法解析，请改用网页登录')
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 6 })
        }
        .width('100%')
        .padding(16)
      } else {
        Scroll() {
          Column({ space: 14 }) {
            ForEach(this.fields, (f: LoginField) => {
              if (f.type !== 'button') {
                Column({ space: 6 }) {
                  Text(f.viewName)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.colors.onSurfaceVariant)
                    .width('100%')
                  if (f.type === 'select') {
                    Select(f.chars.map((c: string) => {
                      const opt: SelectOption = { value: c };
                      return opt;
                    }))
                      .selected(this.indexOfValue(f))
                      .value(this.values.get(f.name) ?? '')
                      // 系统 Select 的下拉弹层底色由系统按应用色模式决定，选项文字必须显式给 token，
                      // 否则深色主题下会回落到系统浅色默认字色，与弹层底色错配。
                      .fontColor(this.colors.onSurface)
                      .selectedOptionFontColor(this.colors.primary)
                      .optionFontColor(this.colors.onSurface)
                      .backgroundColor(this.colors.surfaceContainerHigh)
                      .onSelect((index: number): void => {
                        if (index >= 0 && index < f.chars.length) {
                          this.values.set(f.name, f.chars[index]);
                        }
                      })
                      .width('100%')
                  } else if (f.type === 'toggle') {
                    Row() {
                      Text(f.name).fontSize(HMOS_FONT_BODY_M).fontColor(this.colors.onSurface)
                      Blank()
                      Toggle({ type: ToggleType.Switch, isOn: (this.values.get(f.name) ?? '') === 'true' })
                        .selectedColor(switchSelectedColor(this.colors))
                        .switchPointColor(switchPointColor(this.colors))
                        .switchStyle(switchStyleFor(this.colors))
                        .onChange((on: boolean): void => {
                          this.values.set(f.name, on ? 'true' : 'false');
                        })
                    }
                    .width('100%')
                  } else {
                    TextInput({ text: this.values.get(f.name) ?? '' })
                      .type(f.type === 'password' ? InputType.Password : InputType.Normal)
                      .height(44)
                      .width('100%')
                      .onChange((v: string): void => {
                        this.values.set(f.name, v);
                      })
                  }
                }
                .width('100%')
              }
            }, (f: LoginField) => f.name)

            if (this.errorMsg.length > 0) {
              Text(this.errorMsg)
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.error)
                .width('100%')
            }

            AppButton({
              label: this.submitting ? '提交中…' : '登录',
              colors: this.colors,
              variant: APP_BTN_PRIMARY,
              sizeTier: APP_BTN_LG,
              isEnabled: !this.submitting,
              fullWidth: true,
              onTap: (): void => { this.submit(); }
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 8, bottom: 24 })
        }
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }

  private indexOfValue(f: LoginField): number {
    const v: string = this.values.get(f.name) ?? '';
    const idx: number = f.chars.indexOf(v);
    return idx < 0 ? 0 : idx;
  }
}
