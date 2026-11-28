/**
 * AI 设置页（设置 → AI）。
 *
 * 对照 legado-with-MD3 上游 5 个路由：
 *   MainRouteSettingsAi（列表）/ AiProviderEdit（服务商编辑）/ AiModelEdit（模型编辑）
 *   AiPrompt（提示词预设）/ AiSummary（摘要设置）
 *
 * 本页覆盖：
 *   · 服务商列表 + 新增/编辑/删除/启停（baseUrl / apiKey / 认证方式 / 对话路径）
 *   · 默认模型名（与「AI 对话」页共用 preferences 键 PREF_AI_CHAT_MODEL）
 *
 * **边界**：模型档案 / 提示词预设 / 摘要任务三张表的编辑 UI 在 pages/AiProfilesPage
 * （三个页签），本页底部那张卡是它的入口，点进去就是真页面（此前注释说「尚未接入 UI」
 * 是过期的，已更正）。
 *
 * 数据：data/dao/AiChatDao.ets → ProviderProfileDao（本次补齐 CRUD）
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { ProviderProfileDao } from '../data/dao/AiChatDao';
import { AiProviderConfig, AiAuthType } from '../ai/AiProvider';
import { AppPrefs } from '../utils/AppPrefs';
import { PREF_AI_CHAT_MODEL } from '../viewmodel/AiChatViewModel';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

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
  @State private isNew: boolean = true;
  @State private fId: string = '';
  @State private fName: string = '';
  @State private fBaseUrl: string = '';
  @State private fApiKey: string = '';
  @State private fAuthType: string = 'bearer';
  @State private fChatPath: string = '/chat/completions';

  /* 删除确认 */
  @State private deleteId: string = '';
  @State private deleteName: string = '';

  private dao: ProviderProfileDao | null = null;

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new ProviderProfileDao(store);
      return this.load();
    }).then((): Promise<void> => {
      return AppPrefs.getString(ctx, PREF_AI_CHAT_MODEL, '').then((m: string): Promise<void> => {
        this.modelName = m;
        return Promise.resolve();
      });
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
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

  private openNew(): void {
    this.isNew = true;
    this.fId = `p_${Date.now()}`;
    this.fName = '';
    this.fBaseUrl = '';
    this.fApiKey = '';
    this.fAuthType = 'bearer';
    this.fChatPath = '/chat/completions';
    this.showEditor = true;
  }

  private openEdit(c: AiProviderConfig): void {
    this.isNew = false;
    this.fId = c.id;
    this.fName = c.name;
    this.fBaseUrl = c.baseUrl;
    this.fApiKey = c.apiKey;
    this.fAuthType = c.authType;
    this.fChatPath = c.chatPath;
    this.showEditor = true;
  }

  private submit(): void {
    if (this.dao === null) {
      return;
    }
    if (this.fName.trim().length === 0) {
      ToastHelper.short('名称不能为空');
      return;
    }
    const cfg = new AiProviderConfig();
    cfg.id = this.fId;
    cfg.name = this.fName.trim();
    cfg.baseUrl = this.fBaseUrl.trim();
    cfg.apiKey = this.fApiKey.trim();
    cfg.authType = this.fAuthType as AiAuthType;
    cfg.chatPath = this.fChatPath.trim();
    // 用配置自带的校验给出明确原因，而不是等发送时才炸
    const invalid: string = cfg.validate();
    if (invalid.length > 0) {
      ToastHelper.short(invalid);
      return;
    }
    const now: number = Date.now();
    const op: Promise<void> = this.isNew
      ? this.dao.insert(cfg, true, now)
      : this.dao.update(cfg, true, now);
    op.then((): Promise<void> => {
      this.showEditor = false;
      return this.load();
    }).then((): void => {
      ToastHelper.short(this.isNew ? '已新增服务商' : '已保存修改');
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  build() {
    Stack() {
      Column() {
        this.topBar()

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

      if (this.showEditor) {
        this.editorOverlay()
      } else if (this.deleteId.length > 0) {
        this.deleteOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  topBar() {
    Row() {
      HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .accessibilityDescription('返回')
        .onClick((): void => {
          router.back();
        })
      Text('AI 设置')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .margin({ left: 4 })
      Blank()
      Stack() {
          HIcon({ name: 'add', iconSize: 20,
            color: this.colors.onPrimary })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription('新增服务商')
        .onClick((): void => {
          this.openNew();
        })
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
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

              Text(authLabel(c.authType))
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
          .onClick((): void => {
            this.openEdit(c);
          })
          .gesture(LongPressGesture().onAction((): void => {
            this.deleteId = c.id;
            this.deleteName = c.name;
          }))
          Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
        }, (c: AiProviderConfig) => c.id)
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
        Text('模型档案 / 提示词 / 摘要任务')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text('\u203A')
          .fontSize(16)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      Text('按模型配置上下文窗口与输出上限、管理提示词与任务预设')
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
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 编辑弹窗 ─────────── */

  @Builder
  editorOverlay() {
    Column() {
      Column() {
        Text(this.isNew ? '新增 AI 服务商' : '编辑 AI 服务商')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 12 })

        Scroll() {
          Column() {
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
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 360 })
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
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('90%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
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

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text('删除服务商')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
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
        }
        .width('100%')
      }
      .width('82%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }
}
