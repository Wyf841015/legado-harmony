/**
 * AI 对话页（我的 → 其它 → AI 对话）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/main/ai/AiChatScreen.kt（路由 MainRouteAiChat）
 *   上游：会话列表 → 点进会话 → 消息气泡 + 输入框 + 流式回复。
 *
 * 本工程当前能力（诚实标注，不假装）：
 *   · 会话与消息**真实落库**（ai_chat_conversations / ai_chat_messages）
 *   · 发送走 ai/AiProvider 的 OpenAI 兼容链路（非流式完整回复）
 *   · 需要两个前提：ai_provider_profiles 里有一条启用配置 + 已填模型名；
 *     缺任一条都会在界面上明确提示，不会静默失败，也不会伪造回复
 *   · 服务商配置走「我的 → AI 服务商 / AI 设置」，本页右上也有「服务商」直达
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { AiChatViewModel, ChatBubble } from '../viewmodel/AiChatViewModel';
import { AiChatConversation } from '../core/AiChatConversation';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function agoText(ms: number): string {
  const now: number = Date.now();
  const diff: number = now - ms;
  if (diff < 60000) {
    return '刚刚';
  }
  if (diff < 3600000) {
    return `${Math.floor(diff / 60000)} 分钟前`;
  }
  const d: Date = new Date(ms);
  const sameDay: boolean = new Date(now).getDate() === d.getDate();
  if (sameDay) {
    const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
    const mi: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
    return `${hh}:${mi}`;
  }
  return `${d.getMonth() + 1}月${d.getDate()}日`;
}

@Entry
@Component
struct AiChatPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: AiChatViewModel = new AiChatViewModel(null, null, null);
  /** 待删会话 */
  @State private deleteId: string = '';
  @State private deleteTitle: string = '';
  /** 模型名设置弹窗 */
  @State private showModelEditor: boolean = false;
  @State private modelInput: string = '';

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    AiChatViewModel.create().then((vm: AiChatViewModel) => {
      this.vm = vm;
      return vm.loadConversations(ctx);
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private afterVm(): void {
    if (this.vm.lastMessage.length > 0) {
      ToastHelper.short(this.vm.lastMessage);
    }
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  build() {
    Stack() {
      Column() {
        if (this.vm.activeId.length === 0) {
          this.listTopBar()
          this.providerBanner()
          this.conversationList()
        } else {
          this.chatTopBar()
          this.messageList()
          this.inputBar()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)

      if (this.deleteId.length > 0) {
        this.deleteOverlay()
      } else if (this.showModelEditor) {
        this.modelEditorOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /* ─────────── 会话列表：标题栏 ─────────── */

  @Builder
  listTopBar() {
    Row() {
      HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .accessibilityDescription('返回')
        .onClick((): void => {
          router.back();
        })
      Text('AI 对话')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .margin({ left: 4 })
      Blank()
      Text('服务商')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .padding({ left: 10, right: 6 })
        .onClick((): void => {
          router.pushUrl({ url: 'pages/AiProfilesPage' }).then((): void => {
            // 回来时重读一次配置（可能刚启用/停用了某条）
            this.vm.reloadProviders().catch((): void => {});
          }).catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
        })
      Text('模型')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .height(CIRCLE_BTN_SIZE)
        .padding({ left: 10, right: 10 })
        .onClick((): void => {
          this.modelInput = this.vm.modelName;
          this.showModelEditor = true;
        })
      Stack() {
          HIcon({ name: 'add', iconSize: 20,
            color: this.colors.onPrimary })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription('新建对话')
        .onClick((): void => {
          this.vm.newConversation().then((): void => {
            this.afterVm();
          }).catch((e: Error) => {
            ToastHelper.short(`新建失败：${e.message}`);
          });
        })
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  /** 未配置服务商 / 未设模型时的顶部提示（明确告知缺什么） */
  @Builder
  providerBanner() {
    if (!this.vm.hasProvider || this.vm.modelName.length === 0) {
      Column() {
        Text(this.vm.hasProvider
          ? '尚未设置模型名：点右上「模型」填写（如 deepseek-chat）'
          : '尚未配置 AI 服务商：点右上「服务商」添加一条并启用')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onTertiaryContainer)
          .width('100%')
      }
      .width('100%')
      .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 8, bottom: 8 })
      .margin({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
      .borderRadius(HMOS_RADIUS_SMALL)
      .backgroundColor(this.colors.tertiaryContainer)
    }
  }

  @Builder
  conversationList() {
    Scroll() {
      Column() {
        if (this.vm.isEmpty) {
          Column() {
            Text('\u2726')
              .fontSize(48)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ bottom: 12 })
            Text(this.vm.emptyText)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding({ top: 96 })
          .alignItems(HorizontalAlign.Center)
        } else {
          ForEach(this.vm.conversations, (c: AiChatConversation) => {
            this.conversationRow(c)
          }, (c: AiChatConversation) => c.id)
        }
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

  @Builder
  conversationRow(c: AiChatConversation) {
    Row() {
      Column() {
        Text('\u2726')
          .fontSize(16)
          .fontColor(this.colors.primary)
      }
      .width(36)
      .height(36)
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
      .justifyContent(FlexAlign.Center)

      Column() {
        Text(c.title.length > 0 ? c.title : '(无标题)')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(agoText(c.updatedAt))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 2 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 10 })

      Text('\u203A')
        .fontSize(18)
        .fontColor(this.colors.onSurfaceVariant)
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN + 16)
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.vm.openConversation(c.id, c.title).then((): void => {
        this.afterVm();
      }).catch((e: Error) => {
        ToastHelper.short(`打开失败：${e.message}`);
      });
    })
    .gesture(LongPressGesture().onAction((): void => {
      this.deleteId = c.id;
      this.deleteTitle = c.title;
    }))
  }

  /* ─────────── 会话内：标题栏 ─────────── */

  @Builder
  chatTopBar() {
    Row() {
      HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .accessibilityDescription('返回会话列表')
        .onClick((): void => {
          this.vm.backToList();
        })
      Text(this.vm.activeTitle)
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .margin({ left: 4 })
      if (this.vm.isSending) {
        Text('回复中…')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.primary)
      }
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  /* ─────────── 消息列表 ─────────── */

  @Builder
  messageList() {
    List() {
      ForEach(this.vm.bubbles, (b: ChatBubble) => {
        ListItem() {
          this.bubble(b)
        }
      }, (b: ChatBubble) => b.id)
    }
    .layoutWeight(1)
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
    .scrollBar(BarState.Off)
  }

  @Builder
  bubble(b: ChatBubble) {
    Row() {
      if (b.isMine) {
        Blank()
      }
      Column() {
        Text(b.text)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(b.isMine ? this.colors.onPrimary : this.colors.onSurface)
          .width('100%')
        Text(b.timeText)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(b.isMine
            ? Md3ColorScheme.withAlpha(this.colors.onPrimary, 0.7)
            : this.colors.onSurfaceVariant)
          .width('100%')
          .textAlign(b.isMine ? TextAlign.End : TextAlign.Start)
          .margin({ top: 4 })
      }
      .constraintSize({ maxWidth: '76%' })
      .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 10, bottom: 10 })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(b.isMine ? this.colors.primary : this.colors.surfaceContainerHigh)
      if (!b.isMine) {
        Blank()
      }
    }
    .width('100%')
    .padding({ bottom: 10 })
  }

  /* ─────────── 输入栏 ─────────── */

  @Builder
  inputBar() {
    Row() {
      TextInput({ text: this.vm.draft, placeholder: '说点什么…' })
        .layoutWeight(1)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .onChange((v: string): void => {
          this.vm.draft = v;
        })
      Text(this.vm.isSending ? '\u22EF' : '\u27A4')
        .fontSize(18)
        .fontColor(this.colors.onPrimary)
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .textAlign(TextAlign.Center)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.vm.isSending ? this.colors.surfaceVariant : this.colors.primary)
        .margin({ left: 8 })
        .accessibilityDescription('发送')
        .onClick((): void => {
          this.vm.send().then((): void => {
            this.afterVm();
          }).catch((e: Error) => {
            ToastHelper.short(`发送失败：${e.message}`);
          });
        })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 8, bottom: 8 })
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 模型名设置 ─────────── */

  @Builder
  modelEditorOverlay() {
    Column() {
      Column() {
        Text('模型名')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 4 })
        Text('填服务商支持的模型标识，例如 deepseek-chat / gpt-4o-mini')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 12 })
        TextInput({ text: this.modelInput, placeholder: 'deepseek-chat' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .onChange((v: string): void => {
            this.modelInput = v;
          })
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
              this.showModelEditor = false;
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
              this.vm.saveModelName(this.ctx(), this.modelInput).then((): void => {
                this.showModelEditor = false;
                ToastHelper.short('已保存模型名');
              }).catch((e: Error) => {
                ToastHelper.short(`保存失败：${e.message}`);
              });
            })
        }
        .width('100%')
        .margin({ top: 16 })
      }
      .width('86%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  /* ─────────── 删除会话 ─────────── */

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text('删除对话')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定删除「${this.deleteTitle}」？该对话的所有消息会一并删除。`)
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
              this.deleteTitle = '';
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
              this.deleteTitle = '';
              this.vm.deleteConversation(id).then((): void => {
                this.afterVm();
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
