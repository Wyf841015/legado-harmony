/**
 * AI 设置页（设置 → AI）。
 *
 * 对照 legado-with-MD3 上游 5 个路由：
 *   MainRouteSettingsAi（列表）/ AiProviderEdit（服务商编辑）/ AiModelEdit（模型编辑）
 *   AiPrompt（提示词预设）/ AiSummary（摘要设置）
 *
 * 本页覆盖：
 *   · 服务商列表 + 新增/编辑/删除（baseUrl / apiKey / 认证方式 / 对话路径）
 *   · 服务商启用/停用开关（enabled 字段；停用后 firstEnabled / byId 不再选中）
 *   · 默认模型名（与「AI 对话」页共用 preferences 键 PREF_AI_CHAT_MODEL）
 *
 * **边界**：模型档案 / 提示词预设 / 摘要任务三张表的编辑 UI 在 pages/AiProfilesPage
 * （三个页签），本页底部那张卡是它的入口，点进去就是真页面（此前注释说「尚未接入 UI」
 * 是过期的，已更正）。
 *
 * 数据：data/dao/AiChatDao.ets → ProviderProfileDao（本次补齐 CRUD）
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { ProviderProfileDao } from '../data/dao/AiChatDao';
import { ModelProfileDao } from '../data/dao/AiProfileDao';
import { AiModelProfile } from '../core/AiModelProfile';
import {
  AiProviderConfig, AiAuthType, AiProviderFactory, AiProviderPreset, AI_PROVIDER_PRESETS,
  applyAiProviderPreset, AI_SERVICE_TYPE_IMAGE,
  AI_SERVICE_TYPE_TEXT, AI_PROTOCOL_OPENAI_IMAGES, AI_PROTOCOL_OPENAI_CHAT,
  AiAvailableModel
} from '../ai/AiProvider';
import { AppPrefs } from '../utils/AppPrefs';
import { PREF_AI_CHAT_MODEL } from '../viewmodel/AiChatViewModel';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_FULL,
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE,
  switchSelectedColor, switchPointColor, switchStyleFor } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const DELETE_SHEET_HEIGHT: number = 420;
const EDITOR_SHEET_HEIGHT: number = 620;
const MODEL_PICKER_SHEET_HEIGHT: number = 520;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 认证方式展示名 */
function authLabel(t: string): string {
  if (t === 'none') {
    return '无认证';
  }
  if (t === 'header') {
    return '自定义头';
  }
  return 'Bearer';
}

@Entry
@Component
struct AiSettingsPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private providers: AiProviderConfig[] = [];
  @State private modelName: string = '';
  @State private isLoading: boolean = false;

  /* 编辑弹窗 */
  @State private showEditor: boolean = false;
  /** 模型档案选择浮层是否展开 */
  @State private showModelPicker: boolean = false;
  /** 可选模型档案（enabled 的，从 ai_model_profiles 读） */
  @State private profileOptions: AiModelProfile[] = [];
  @State private isNew: boolean = true;
  @State private fId: string = '';
  @State private fName: string = '';
  @State private fBaseUrl: string = '';
  @State private fApiKey: string = '';
  @State private fAuthType: string = 'bearer';
  @State private fChatPath: string = '/chat/completions';
  @State private fModelsUrl: string = '';
  @State private fHeaders: string = '';
  @State private fServiceType: string = AI_SERVICE_TYPE_TEXT;
  @State private fEnabled: boolean = true;
  @State private testStatus: string = '';
  @State private isTesting: boolean = false;
  @State private fetchedModels: AiAvailableModel[] = [];

  /* 删除确认 */
  @State private deleteId: string = '';
  @State private deleteName: string = '';

  private dao: ProviderProfileDao | null = null;
  private modelDao: ModelProfileDao | null = null;

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.loadModelProfiles();
  }

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new ProviderProfileDao(store);
      this.modelDao = new ModelProfileDao(store);
      return this.load();
    }).then((): Promise<void> => {
      return this.loadModelProfiles();
    }).then((): Promise<void> => {
      return AppPrefs.getString(ctx, PREF_AI_CHAT_MODEL, '').then((m: string): Promise<void> => {
        this.modelName = m;
        return Promise.resolve();
      });
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /**
   * 读可选的模型档案。
   *
   * 只取 enabled 的：用户在档案页停用的模型不该出现在「默认模型」候选里。
   * 失败不阻断页面 —— 档案是增强，手填模型名仍然可用。
   */
  private async loadModelProfiles(): Promise<void> {
    if (this.modelDao === null) {
      return;
    }
    try {
      const all: AiModelProfile[] = await this.modelDao.all();
      const list: AiModelProfile[] = [];
      for (let i = 0; i < all.length; i++) {
        if (all[i].enabled && all[i].modelId.length > 0) {
          list.push(all[i]);
        }
      }
      this.profileOptions = list;
    } catch (raw) {
      console.warn('[AiSettingsPage] 读取模型档案失败: ' + `${raw}`);
    }
  }

  private async load(): Promise<void> {
    if (this.dao === null) {
      return;
    }
    this.isLoading = true;
    try {
      this.providers = await this.dao.all();
    } catch (e) {
      ToastHelper.short(`读取服务商失败：${(e as Error).message}`);
      this.providers = [];
    } finally {
      this.isLoading = false;
    }
  }

  private resetEditor(): void {
    this.fId = `p_${Date.now()}`;
    this.fName = '';
    this.fBaseUrl = '';
    this.fApiKey = '';
    this.fAuthType = 'bearer';
    this.fChatPath = '/chat/completions';
    this.fModelsUrl = '';
    this.fHeaders = '';
    this.fServiceType = AI_SERVICE_TYPE_TEXT;
    this.fEnabled = true;
    this.testStatus = '';
    this.fetchedModels = [];
  }

  private openNew(): void {
    this.isNew = true;
    this.resetEditor();
    this.showEditor = true;
  }

  private openEdit(c: AiProviderConfig): void {
    this.isNew = false;
    this.resetEditor();
    this.fId = c.id;
    this.fName = c.name;
    this.fBaseUrl = c.baseUrl;
    this.fApiKey = c.apiKey;
    this.fAuthType = c.authType as string;
    this.fChatPath = c.chatPath;
    this.fModelsUrl = c.modelsUrl;
    this.fServiceType = c.serviceType;
    this.fEnabled = c.enabled;
    const headers: string[] = [];
    c.extraHeaders.forEach((value: string, key: string): void => {
      headers.push(JSON.stringify(key) + ': ' + JSON.stringify(value));
    });
    this.fHeaders = headers.length > 0 ? '{\n  ' + headers.join(',\n  ') + '\n}' : '';
    this.showEditor = true;
  }

  private applyPreset(presetId: string): void {
    const cfg = new AiProviderConfig();
    if (!applyAiProviderPreset(cfg, presetId)) {
      return;
    }
    this.fName = cfg.name;
    this.fBaseUrl = cfg.baseUrl;
    this.fModelsUrl = cfg.modelsUrl;
    this.fChatPath = cfg.chatPath;
    this.fServiceType = cfg.serviceType;
    this.testStatus = '已填入预设，模型名可在「模型档案」页新增';
  }

  /** 解析自定义头；返回 null 表示 JSON 不合法（不静默吞掉用户配置） */
  private parseHeaders(): Map<string, string> | null {
    const out = new Map<string, string>();
    if (this.fHeaders.trim().length === 0) {
      return out;
    }
    try {
      const obj = JSON.parse(this.fHeaders) as Record<string, ESObject>;
      if (obj === null || obj === undefined || typeof obj !== 'object' || Array.isArray(obj)) {
        return null;
      }
      Object.keys(obj).forEach((key: string): void => {
        const value: ESObject = obj[key];
        if (typeof value === 'string') {
          out.set(key, value as string);
        } else if (typeof value === 'number' || typeof value === 'boolean') {
          out.set(key, String(value));
        } else {
          out.set(key, JSON.stringify(value));
        }
      });
      return out;
    } catch (e) {
      return null;
    }
  }

  /** 用当前表单造配置（不落库），测试连接与保存共用同一份组装逻辑 */
  private buildConfig(): AiProviderConfig | null {
    if (this.fName.trim().length === 0) {
      ToastHelper.short('名称不能为空');
      return null;
    }
    const headers: Map<string, string> | null = this.parseHeaders();
    if (headers === null) {
      ToastHelper.short('自定义头不是合法的 JSON 对象');
      return null;
    }
    const cfg = new AiProviderConfig();
    cfg.id = this.fId;
    cfg.name = this.fName.trim();
    cfg.baseUrl = this.fBaseUrl.trim();
    cfg.apiKey = this.fApiKey.trim();
    cfg.authType = this.fAuthType as AiAuthType;
    cfg.chatPath = this.fChatPath.trim().length > 0 ? this.fChatPath.trim() : '/chat/completions';
    cfg.modelsUrl = this.fModelsUrl.trim();
    cfg.serviceType = this.fServiceType;
    cfg.enabled = this.fEnabled;
    cfg.protocol = this.fServiceType === AI_SERVICE_TYPE_IMAGE
      ? AI_PROTOCOL_OPENAI_IMAGES : AI_PROTOCOL_OPENAI_CHAT;
    headers.forEach((value: string, key: string): void => {
      cfg.extraHeaders.set(key, value);
    });
    if (!AiProviderConfig.isHttpUrl(cfg.baseUrl)) {
      ToastHelper.short('接口地址必须以 http:// 或 https:// 开头');
      return null;
    }
    return cfg;
  }

  /** 切换服务商启用状态；停用后不再参与默认模型解析（回退到第一个启用项） */
  private toggleProvider(c: AiProviderConfig, enabled: boolean): void {
    if (this.dao === null) {
      return;
    }
    this.dao.setEnabled(c.id, enabled).then((): Promise<void> => this.load()).then((): void => {
      ToastHelper.short(enabled ? '已启用服务商' : '已停用服务商');
    }).catch((e: Error): void => {
      ToastHelper.short(`操作失败：${e.message}`);
    });
  }

  /** 保存配置。图像服务商允许落库（如实标注未移植），但文本校验只对文本配置生效 */
  private persist(cfg: AiProviderConfig): Promise<void> {
    if (this.dao === null) {
      return Promise.reject(new Error('AI 数据层未就绪'));
    }
    const now: number = Date.now();
    const op: Promise<void> = this.isNew
      ? this.dao.insert(cfg, cfg.enabled, now)
      : this.dao.update(cfg, cfg.enabled, now);
    return op.then((): Promise<void> => this.load());
  }

  private submit(): void {
    const cfg: AiProviderConfig | null = this.buildConfig();
    if (cfg === null) {
      return;
    }
    if (cfg.serviceType === AI_SERVICE_TYPE_TEXT) {
      const invalid: string = cfg.validate();
      if (invalid.length > 0) {
        ToastHelper.short(invalid);
        return;
      }
    }
    this.persist(cfg).then((): void => {
      this.showEditor = false;
      ToastHelper.short(cfg.serviceType === AI_SERVICE_TYPE_IMAGE
        ? '已保存（图像生成未移植，无法调用）'
        : (this.isNew ? '已新增服务商' : '已保存修改'));
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  /** 测试连接 = 拉一次 /models，与上游 AiProviderEditIntent.TestConnection 对齐 */
  private async testConnection(): Promise<void> {
    if (this.isTesting) {
      return;
    }
    const cfg: AiProviderConfig | null = this.buildConfig();
    if (cfg === null) {
      return;
    }
    this.isTesting = true;
    this.testStatus = '正在测试连接…';
    try {
      const result = await AiProviderFactory.create(cfg).testConnection();
      this.testStatus = result.message;
    } catch (e) {
      this.testStatus = 'AI 连接测试失败: ' + (e as Error).message;
    } finally {
      this.isTesting = false;
    }
  }

  /** 保存 + 拉取模型列表 + 落模型档案（上游 saveProvider + syncModels 的等价链路） */
  private async syncModels(): Promise<void> {
    const cfg: AiProviderConfig | null = this.buildConfig();
    if (cfg === null) {
      return;
    }
    if (cfg.serviceType === AI_SERVICE_TYPE_IMAGE) {
      ToastHelper.short('图像服务商不支持拉取文本模型');
      return;
    }
    this.testStatus = '正在保存服务商…';
    try {
      await this.persist(cfg);
      this.isNew = false;
      this.testStatus = '正在拉取模型列表…';
      const models: AiAvailableModel[] = await AiProviderFactory.create(cfg).fetchModels();
      if (this.modelDao === null) {
        throw new Error('模型档案数据层未就绪');
      }
      const count: number = await this.modelDao.importModels(cfg.id, models);
      this.fetchedModels = models;
      this.testStatus = `已拉取并保存 ${count} 个模型，可在「模型档案」页查看`;
      ToastHelper.short(this.testStatus);
    } catch (e) {
      this.testStatus = '拉取失败：' + (e as Error).message;
      ToastHelper.short(this.testStatus);
    }
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showEditor) {
      this.showEditor = false;
      return true;
    }
    if (this.showModelPicker) {
      this.showModelPicker = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Navigation() {
        Column() {

          Scroll() {
            Column() {
              this.providerCard()
              this.modelCard()
              this.limitsCard()
              Blank().height(HMOS_GAP_SECTION)
            }
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
          .align(Alignment.Top)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title('AI 设置', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showModelPicker) {
        BottomSheet({
          show: true,
          title: '选择默认模型',
          sheetHeight: MODEL_PICKER_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showModelPicker = false;
          },
        }) {
          this.modelPickerSheetContent()
        }
      } else if (this.showEditor) {
        BottomSheet({
          show: true,
          title: this.isNew ? '新增 AI 服务商' : '编辑 AI 服务商',
          sheetHeight: EDITOR_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showEditor = false;
          },
        }) {
          this.editorSheetContent()
        }
      } else if (this.deleteId.length > 0) {
        BottomSheet({
          show: true,
          title: '删除服务商',
          sheetHeight: DELETE_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.deleteId = '';
        this.deleteName = '';
          },
        }) {
          this.deleteSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Stack() {
          HIcon({ name: 'add', iconSize: 22,
            color: this.colors.onPrimary })
        }
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription('新增服务商')
        .onClick((): void => {
          this.openNew();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /* ─────────── 服务商 ─────────── */

  @Builder
  providerCard() {
    Column() {
      Text(`服务商（${this.providers.length}）`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 10 })

      if (this.providers.length === 0) {
        Text('还没有服务商。点右上「+」添加，例如：\n名称 openai / 地址 https://api.openai.com/v1 / Key sk-...')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      } else {
        ForEach(this.providers, (c: AiProviderConfig) => {
          Column() {
            Row() {
              Column() {
                Text(c.name.length > 0 ? c.name : '(未命名)')
                  .fontSize(HMOS_FONT_BODY_L)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.colors.onSurface)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(c.baseUrl)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                  .margin({ top: 2 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              .onClick((): void => {
                this.openEdit(c);
              })

              Toggle({ type: ToggleType.Switch, isOn: c.enabled })
                .selectedColor(switchSelectedColor(this.colors))
                .switchPointColor(switchPointColor(this.colors))
                .switchStyle(switchStyleFor(this.colors))
                .margin({ right: 6 })
                .onChange((isOn: boolean): void => {
                  this.toggleProvider(c, isOn);
                })

              Text(c.serviceType === AI_SERVICE_TYPE_IMAGE ? '图像·未移植' : authLabel(c.authType))
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.secondary)
                .height(22)
                .responseRegion({ x: 0, y: -11, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .padding({ left: 8, right: 8 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.secondary, 0.12))
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }
          .width('100%')
          .padding({ top: 8, bottom: 8 })
          .hoverEffect(HoverEffect.Highlight)
          .gesture(LongPressGesture().onAction((): void => {
            this.deleteId = c.id;
            this.deleteName = c.name;
          }))
          Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
        }, (c: AiProviderConfig) => `${c.id}_${c.enabled ? 1 : 0}`)
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 默认模型 ─────────── */

  @Builder
  modelCard() {
    Column() {
      Text('默认模型')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 6 })
      Text('「AI 对话」页发送消息时使用这个模型名')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 8 })
      TextInput({ text: this.modelName, placeholder: 'deepseek-chat' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .onChange((v: string): void => {
          this.modelName = v;
        })
      // 从档案选：手填输入框保留不动 —— 没建过档案的用户照样能用；
      // 建过档案的点一下就不必手打 modelId（容易打错，错了只在发消息时才报错）。
      if (this.profileOptions.length > 0) {
        Text(`从模型档案选择（${this.profileOptions.length}）`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.primary)
          .height(HMOS_TOUCH_TARGET_MIN - 8)
          .width('100%')
          .textAlign(TextAlign.Center)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(this.colors.surfaceContainer)
          .margin({ top: 8 })
          .onClick((): void => {
            this.showModelPicker = true;
          })
          .hoverEffect(HoverEffect.Highlight)
      } else {
        Text('还没有模型档案，去「AI 模型档案」页拉取后可在这里选')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 8 })
      }
      Text('保存')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onPrimary)
        .height(HMOS_TOUCH_TARGET_MIN - 8)
        .width('100%')
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.colors.primary)
        .margin({ top: 10 })
        .onClick((): void => {
          const ctx = getContext(this) as common.UIAbilityContext;
          AppPrefs.setString(ctx, PREF_AI_CHAT_MODEL, this.modelName.trim()).then((): void => {
            ToastHelper.short('已保存模型名');
          }).catch((e: Error) => {
            ToastHelper.short(`保存失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 模型档案 / 提示词 / 摘要任务入口 ─────────── */

  @Builder
  limitsCard() {
    Column() {
      Row() {
        Text('AI 预设')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
      }
      .width('100%')
      Text('模型档案、提示词与摘要任务预设')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 2 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      router.pushUrl({ url: 'pages/AiProfilesPage', params: { tab: 'model' } }).catch(() => {});
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /* ─────────── 编辑弹窗 ─────────── */

  /**
   * 模型档案选择浮层。
   *
   * 选中只把 modelId 填进输入框，不直接落盘 —— 由用户再点「保存」确认，
   * 与页面其余字段的交互一致（避免点错一行就静默改了默认模型）。
  /* ── modelPickerSheetContent（系统半模态承载）── */
  @Builder
  modelPickerSheetContent() {
    Text('来自「AI 模型档案」，点击即填入下方输入框')
      .fontSize(HMOS_FONT_CAPTION_M)
      .fontColor(this.colors.onSurfaceVariant)
      .width('100%')
      .margin({ bottom: 12 })

    Scroll() {
      Column() {
        ForEach(this.profileOptions, (m: AiModelProfile): void => {
          Column() {
            Row() {
              Column() {
                Text(m.displayName.length > 0 ? m.displayName : m.modelId)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .width('100%')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(m.modelId)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ top: 2 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              // 当前已选中的打勾，省得用户自己比对
              if (this.modelName.trim() === m.modelId) {
                HIcon({ name: 'check', iconSize: 20, color: this.colors.primary })
              }
            }
            .width('100%')
            .padding({ top: 10, bottom: 10 })
          }
          .width('100%')
          .accessibilityDescription('确认')
          .onClick((): void => {
            this.modelName = m.modelId;
            this.showModelPicker = false;
            ToastHelper.short(`已选模型 ${m.modelId}`);
          })
          .hoverEffect(HoverEffect.Highlight)
        }, (m: AiModelProfile): string => `${m.id}`)
      }
      .width('100%')
    }
    .constraintSize({ maxHeight: 320 })
    .scrollBar(BarState.Off)
    .align(Alignment.Top)

    Text('取消')
      .fontSize(HMOS_FONT_BODY_L)
      .fontColor(this.colors.primary)
      .height(HMOS_TOUCH_TARGET_MIN)
      .width('100%')
      .textAlign(TextAlign.Center)
      .borderRadius(HMOS_RADIUS_BUTTON)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
      .margin({ top: 12 })
      .onClick((): void => {
        this.showModelPicker = false;
      })
      .hoverEffect(HoverEffect.Highlight)
  }
  /* ── editorSheetContent（系统半模态承载）── */
  @Builder
  editorSheetContent() {

        Scroll() {
          Column() {
            Text('服务商预设')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ bottom: 6 })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(AI_PROVIDER_PRESETS, (p: AiProviderPreset): void => {
                Text(p.name)
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.fName === p.name ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                  .height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .padding({ left: 10, right: 10 })
                  .borderRadius(HMOS_RADIUS_TAG)
                  .backgroundColor(this.fName === p.name ? this.colors.primary : this.colors.surfaceContainer)
                  .margin({ right: 6, bottom: 6 })
                  .onClick((): void => {
                    this.applyPreset(p.id);
  })
                  .hoverEffect(HoverEffect.Highlight)
              }, (p: AiProviderPreset): string => p.id)
   }
            .width('100%')
            Text('上游还有 Responses / Anthropic / 图像生成预设，本工程未实现对应 Handler，不列为可选项。')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ bottom: 8 })

            this.field('名称', this.fName, 'openai / deepseek / 本地 ollama', (v: string): void => {
              this.fName = v;
  })
            this.field('接口地址', this.fBaseUrl, 'https://api.openai.com/v1', (v: string): void => {
              this.fBaseUrl = v;
  })
            this.field('API Key', this.fApiKey, 'sk-...（无认证可留空）', (v: string): void => {
              this.fApiKey = v;
  })
            this.field('对话路径', this.fChatPath, '/chat/completions', (v: string): void => {
              this.fChatPath = v;
  })
            this.field('模型列表地址（可选）', this.fModelsUrl, 'https://api.deepseek.com/models', (v: string): void => {
              this.fModelsUrl = v;
  })

            Text('服务类型')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ bottom: 6 })
            Row() {
              this.serviceChip(AI_SERVICE_TYPE_TEXT, '文本对话')
   }
            .width('100%')
            .margin({ bottom: 8 })
            Text('图像服务商暂未移植，已不再作为新建选项；已有图像记录仍可保留或删除。')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ bottom: 8 })

            Text('认证方式')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ bottom: 6 })
            Row() {
              this.authChip('bearer', 'Bearer')
              this.authChip('header', '自定义头')
              this.authChip('none', '无认证')
   }
            .width('100%')
            .margin({ bottom: 8 })

            Text('自定义请求头（JSON 对象，值为 {{apiKey}} 时由 API Key 填充头值）')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ bottom: 4 })
            TextArea({ text: this.fHeaders, placeholder: '{"HTTP-Referer":"https://example.com"}' })
              .height(64)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurface)
              .placeholderColor(this.colors.onSurfaceVariant)
              .backgroundColor(this.colors.surfaceContainer)
              .borderRadius(HMOS_RADIUS_BUTTON)
              .width('100%')
              .onChange((v: string): void => {
                this.fHeaders = v;
  })
              .margin({ bottom: 8 })

            Row() {
              Text(this.isTesting ? '测试中…' : '测试连接')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.primary)
                .layoutWeight(1)
                .height(36)
                .textAlign(TextAlign.Center)
                .borderRadius(HMOS_RADIUS_BUTTON)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
                .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .onClick((): void => {
                  this.testConnection();
  })
                .hoverEffect(HoverEffect.Highlight)
              Text('拉取模型并保存')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onPrimary)
                .layoutWeight(1)
                .height(36)
                .textAlign(TextAlign.Center)
                .borderRadius(HMOS_RADIUS_BUTTON)
                .backgroundColor(this.colors.primary)
                .margin({ left: 8 })
                .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .onClick((): void => {
                  this.syncModels();
  })
                .hoverEffect(HoverEffect.Highlight)
   }
            .width('100%')
            if (this.testStatus.length > 0) {
              Text(this.testStatus)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.tertiary)
                .width('100%')
                .margin({ top: 6 })
   }
            if (this.fetchedModels.length > 0) {
              Text('发现模型：' + this.fetchedModels.slice(0, 5).map((m: AiAvailableModel): string => m.id).join('、') +
                (this.fetchedModels.length > 5 ? ` 等 ${this.fetchedModels.length} 个` : ''))
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ top: 4 })
   }
   }
          .width('100%')
   }
        .constraintSize({ maxHeight: 420 })
        .scrollBar(BarState.Off)

        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
            .onClick((): void => {
              this.showEditor = false;
  })
            .hoverEffect(HoverEffect.Highlight)
          Text('保存')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              this.submit();
  })
            .hoverEffect(HoverEffect.Highlight)
   }
        .width('100%')
        .margin({ top: 12 })
  }

  @Builder
  authChip(value: string, label: string) {
    Text(label)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.fAuthType === value ? this.colors.onPrimary : this.colors.onSurfaceVariant)
      .height(30)
      .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .padding({ left: 12, right: 12 })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.fAuthType === value ? this.colors.primary : this.colors.surfaceContainer)
      .margin({ right: 8 })
      .onClick((): void => {
        this.fAuthType = value;
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  serviceChip(value: string, label: string) {
    Text(label)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.fServiceType === value ? this.colors.onPrimary : this.colors.onSurfaceVariant)
      .height(30)
      .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .padding({ left: 12, right: 12 })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.fServiceType === value ? this.colors.primary : this.colors.surfaceContainer)
      .margin({ right: 8 })
      .onClick((): void => {
        this.fServiceType = value;
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  @Builder
  field(label: string, value: string, placeholder: string, onChange: (v: string) => void) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 4 })
      TextInput({ text: value, placeholder: placeholder })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .onChange(onChange)
    }
    .width('100%')
    .margin({ bottom: 10 })
  }

  /* ─────────── 删除确认 ─────────── */
  /* ── deleteSheetContent（系统半模态承载）── */
  @Builder
  deleteSheetContent() {
    Text(`确定删除「${this.deleteName}」？`)
      .fontSize(HMOS_FONT_BODY_M)
      .fontColor(this.colors.onSurfaceVariant)
      .margin({ bottom: 16 })
    Row() {
      Text('取消')
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.primary)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
        .onClick((): void => {
          this.deleteId = '';
          this.deleteName = '';
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('删除')
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.onError)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.colors.error)
        .margin({ left: 12 })
        .onClick((): void => {
          const id: string = this.deleteId;
          this.deleteId = '';
          this.deleteName = '';
          if (this.dao === null) {
            return;
          }
          this.dao.deleteById(id).then((): Promise<void> => {
            return this.load();
          }).then((): void => {
            ToastHelper.short('已删除');
          }).catch((e: Error) => {
            ToastHelper.short(`删除失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
  }
}
