/**
 * AI 对话页（我的 → 其它 → AI 对话）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/main/ai/AiChatScreen.kt（路由 MainRouteAiChat）
 *   上游：会话列表 → 点进会话 → 消息气泡 + 输入框 + 流式回复。
 *
 * 本工程当前能力（诚实标注，不假装）：
 *   · 会话与消息**真实落库**（ai_chat_conversations / ai_chat_messages）
 *   · 发送走 ai/AiProvider 的 OpenAI 兼容链路（非流式完整回复，界面如实标注）
 *   · 生成中可点「■ 停止生成」中断底层 HTTP 请求（对齐上游 StopGenerating）
 *   · 消息可复制；助手回复可重新生成（新分支落库，旧分支保留）；模型返回的
 *     reasoning_content 作为「思考过程」折叠展示（对齐上游 AiMessagePart.Reasoning）
 *   · 会话列表可搜索标题、当前会话可重命名（对齐上游 Search / RenameConversation）
 *   · 需要两个前提：ai_provider_profiles 里有一条启用配置 + 已填模型名；
 *     缺任一条都会在界面上明确提示，不会静默失败，也不会伪造回复
 *   · 服务商配置走「我的 → AI 服务商 / AI 设置」，本页右上也有「服务商」直达
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { ToastHelper } from '../ui/ToastHelper';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { AiChatViewModel, ChatBubble } from '../viewmodel/AiChatViewModel';
import { PendingToolCall } from '../ai/AiToolCalling';
import { AiChatConversation } from '../core/AiChatConversation';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;
/** 对话头像边长：与 18vp 图标成组，头像略大于图标一档 */
const AVATAR_SIZE: number = 32;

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
  /** 会话搜索（对齐上游 AiChatScreen 的 Search 按钮） */
  @State private showConversationSearch: boolean = false;
  /** 重命名会话弹窗 */
  @State private renameId: string = '';
  @State private renameTitle: string = '';
  /** 展开思考过程的消息 id */
  @State private expandedReasoningIds: string[] = [];
  /** 模型名设置弹窗 */
  @State private showModelEditor: boolean = false;
  @State private modelInput: string = '';

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    // 阅读器「AI 对话」跳进来时带当前书/章节：注入为 system 上下文，不落库。
    // 从「我的」普通入口进来时参数为空，行为与之前完全一致。
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    const ctxBookUrl: string = record === null || record['bookUrl'] === undefined
      ? '' : `${record['bookUrl']}`;
    const ctxBookName: string = record === null || record['bookName'] === undefined
      ? '' : `${record['bookName']}`;
    const ctxBookAuthor: string = record === null || record['bookAuthor'] === undefined
      ? '' : `${record['bookAuthor']}`;
    const ctxChapterIndex: number = record === null || record['chapterIndex'] === undefined
      ? -1 : Number(record['chapterIndex']);
    const ctxChapterTitle: string = record === null || record['chapterTitle'] === undefined
      ? '' : `${record['chapterTitle']}`;
    AiChatViewModel.create().then((vm: AiChatViewModel) => {
      this.vm = vm;
      vm.setReadingContext(ctxBookUrl, ctxBookName, ctxBookAuthor, ctxChapterIndex, ctxChapterTitle);
      return vm.loadConversations(ctx);
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  aboutToDisappear(): void {
    // 请求已完成但气泡仍在逐段展示时，stopGenerating 不会触发；这里无条件清定时器，
    // 避免 setInterval 在退页后继续更新已销毁的页面状态。
    this.vm.dispose();
  }

  private afterVm(): void {
    if (this.vm.lastMessage.length > 0) {
      ToastHelper.short(this.vm.lastMessage);
    }
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  /** 复制单条消息（对齐上游 MessageAction.Copy） */
  private copyText(text: string): void {
    if (text.length === 0) {
      ToastHelper.short('没有可复制的内容');
      return;
    }
    try {
      const data: pasteboard.PasteData =
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        ToastHelper.short('已复制');
      }).catch((): void => {
        ToastHelper.short('复制失败');
      });
    } catch (raw) {
      ToastHelper.short('复制失败');
    }
  }

  private reasoningExpanded(id: string): boolean {
    return this.expandedReasoningIds.indexOf(id) >= 0;
  }

  private toggleReasoning(id: string): void {
    const next: string[] = this.expandedReasoningIds.slice();
    const idx: number = next.indexOf(id);
    if (idx >= 0) {
      next.splice(idx, 1);
    } else {
      next.push(id);
    }
    this.expandedReasoningIds = next;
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
    if (this.showModelEditor) {
      this.showModelEditor = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Column() {
        if (this.vm.activeId.length === 0) {
          this.listTopBar()
          this.providerBanner()
          if (this.showConversationSearch) {
            this.conversationSearchBar()
          }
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
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })

      if (this.deleteId.length > 0) {
        this.deleteOverlay()
      } else if (this.renameId.length > 0) {
        this.renameOverlay()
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
      HIcon({ name: 'search', iconSize: 20, color: this.colors.onSurfaceVariant })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .accessibilityDescription('搜索会话')
        .onClick((): void => {
          this.showConversationSearch = !this.showConversationSearch;
          if (!this.showConversationSearch) {
            this.vm.conversationSearch = '';
          }
        })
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
  conversationSearchBar() {
    Row() {
      TextInput({ placeholder: '搜索会话标题', text: this.vm.conversationSearch })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .layoutWeight(1)
        .onChange((value: string): void => {
          this.vm.conversationSearch = value;
        })
      Text('清除')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .padding({ left: 8 })
        .onClick((): void => {
          this.vm.conversationSearch = '';
        })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
  }

  @Builder
  conversationList() {
    Scroll() {
      Column() {
        if (this.vm.isEmpty) {
          Column() {
            HIcon({ name: 'wand_and_stars', iconSize: 48, color: this.colors.onSurfaceVariant })
              .margin({ bottom: 12 })
            Text(this.vm.emptyText)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding({ top: 96 })
          .alignItems(HorizontalAlign.Center)
        } else if (this.vm.visibleConversations().length === 0) {
          Text('没有匹配的会话')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: 48 })
        } else {
          ForEach(this.vm.visibleConversations(), (c: AiChatConversation) => {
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
        HIcon({ name: 'wand_and_stars', iconSize: 16, color: this.colors.primary })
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

      HIcon({ name: 'chevron_right', iconSize: 18, color: this.colors.onSurfaceVariant })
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
      Text('重命名')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .padding({ left: 6, right: 6 })
        .onClick((): void => {
          this.renameId = this.vm.activeId;
          this.renameTitle = this.vm.activeTitle;
        })
      if (this.vm.isSending) {
        Text(this.vm.isStreaming ? '流式生成中…' : '生成中…（非流式）')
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
      if (this.vm.hasReadingContext()) {
        ListItem() {
          Text(`阅读上下文：《${this.vm.readingBookName}》 · ${this.vm.readingChapterTitle}`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 8, bottom: 4 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .accessibilityGroup(true)
      }
      ForEach(this.vm.bubbles, (b: ChatBubble) => {
        ListItem() {
          this.bubble(b)
        }
      }, (b: ChatBubble) => `${b.id}#${this.reasoningExpanded(b.id) ? 1 : 0}`)
      // 工具调用：写入类工具需用户确认后才执行（对齐上游 confirmationRequiredTools）
      if (this.vm.awaitingToolConfirm && this.vm.pendingTools.length > 0) {
        ListItem() {
          this.toolConfirmCard()
        }
      }
      // 上游 setStreamingPlaceholder：等待回复时显示进度气泡（本工程非流式，整段一次到达）
      if (this.vm.isAwaitingReply()) {
        ListItem() {
          this.pendingBubble()
        }
        .accessibilityGroup(true)
      }
    }
    .layoutWeight(1)
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
    .scrollBar(BarState.Off)
  }

  @Builder
  messageAvatar(mine: boolean) {
    Stack() {
      HIcon({
        name: mine ? 'person' : 'wand_and_stars',
        iconSize: 18,
        color: mine ? this.colors.onSurfaceVariant : this.colors.onPrimary
      })
    }
    .width(AVATAR_SIZE)
    .height(AVATAR_SIZE)
    .alignContent(Alignment.Center)
    .flexShrink(0)
    .borderRadius(HMOS_RADIUS_FULL)
    .backgroundColor(mine ? this.colors.surfaceContainerHigh : this.colors.primary)
  }

  @Builder
  bubble(b: ChatBubble) {
    // 对齐基准是头像：AI 在左、我在右，气泡紧贴头像，另一侧 Blank 撑开。
    // Row 用 VerticalAlign.Top —— 文字首行与头像顶部齐平，不再靠 Blank 左右推。
    Row({ space: 8 }) {
      if (b.isMine) {
        Blank()
      }
      if (!b.isMine) {
        this.messageAvatar(false)
      }
      Column() {
        // 关键：内容列给确定宽度 width('70%')（在方法末尾）。
        // 之前用 constraintSize(maxWidth) 只是上限、Column 实际宽度由内容撑，
        // 内部 width('100%') 会解析到外层 Row → 思考条/操作行横跨全屏、与气泡错位。
        // 确定宽度后气泡/思考条/操作行都以同一宽度为基准，严格对齐。
        // 气泡正文：文字 + 时间，时间用与正文相同的对齐方向
        Column() {
          Text(b.text)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(b.isMine ? this.colors.onPrimary : this.colors.onSurface)
            .width('100%')
            .textAlign(b.isMine ? TextAlign.End : TextAlign.Start)
            .copyOption(CopyOptions.InApp)
          Text(b.timeText)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(b.isMine
              ? Md3ColorScheme.withAlpha(this.colors.onPrimary, 0.7)
              : this.colors.onSurfaceVariant)
            .width('100%')
            .textAlign(b.isMine ? TextAlign.End : TextAlign.Start)
            .margin({ top: 4 })

          // 推理轨迹：独立折叠卡片，不再与正文小字挤在一起
          if (b.reasoning.length > 0) {
            // 整卡可点：onClick 挂最外层 Column + hitTestBehavior(Block)，
            // 里面用纯 Text 箭头（不用裸 HIcon，避免图标吃掉点击）。
            Column({ space: 4 }) {
              Row() {
                Text('深度思考')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(b.isMine
                    ? Md3ColorScheme.withAlpha(this.colors.onPrimary, 0.85)
                    : this.colors.primary)
                Blank()
                Text(this.reasoningExpanded(b.id) ? '▴' : '▾')
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(b.isMine
                    ? Md3ColorScheme.withAlpha(this.colors.onPrimary, 0.85)
                    : this.colors.primary)
              }
              .width('100%')
              .height(32)
              .alignItems(VerticalAlign.Center)
              if (this.reasoningExpanded(b.id)) {
                Text(b.reasoning)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(b.isMine
                    ? Md3ColorScheme.withAlpha(this.colors.onPrimary, 0.75)
                    : this.colors.onSurfaceVariant)
                  .width('100%')
              }
            }
            .width('100%')
            .padding({ left: 8, right: 8, top: 6, bottom: 6 })
            .margin({ top: 8 })
            .borderRadius(HMOS_RADIUS_SMALL)
            .backgroundColor(b.isMine
              ? Md3ColorScheme.withAlpha(this.colors.onPrimary, 0.12)
              : Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, 0.08))
            .hitTestBehavior(HitTestMode.Block)
            .onClick((): void => {
              this.toggleReasoning(b.id);
            })
          }
        }
        .width('100%')
        .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 10, bottom: 10 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(b.isMine ? this.colors.primary : this.colors.surfaceContainerHigh)

        // 操作按钮移到气泡外，按消息方向对齐，避免和正文挤在一起
        Row() {
          Text('复制')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
            .padding({ right: 12 })
            .onClick((): void => {
              this.copyText(b.text);
            })
          if (!b.isMine && b.parentMessageId.length > 0) {
            Text('重新生成')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.primary)
              .padding({ right: 12 })
              .onClick((): void => {
                this.vm.regenerateMessage(b.id).then((): void => {
                  this.afterVm();
                }).catch((e: Error): void => {
                  ToastHelper.short(`重新生成失败：${e.message}`);
                });
              })
          }
          if (b.branchIndex > 0) {
            Text(`第 ${b.branchIndex + 1} 版`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
          }
        }
        .width('100%')
        .justifyContent(b.isMine ? FlexAlign.End : FlexAlign.Start)
        .margin({ top: 4 })
      }
      .width('70%')
      if (b.isMine) {
        this.messageAvatar(true)
      }
      if (!b.isMine) {
        Blank()
      }
    }
    .width('100%')
    .padding({ bottom: 12 })
    .alignItems(VerticalAlign.Top)
  }

  /** 生成中占位气泡（对齐上游 setStreamingPlaceholder，明确非流式） */
  @Builder
  pendingBubble() {
    Row({ space: 8 }) {
      this.messageAvatar(false)
      Column() {
        Row() {
          HIcon({ name: 'ellipsis_circle', iconSize: HMOS_FONT_BODY_M, color: this.colors.primary })
            .margin({ right: 8 })
          Text('正在生成回复…')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        Text(this.vm.isStreaming ? '流式接收中，可随时停止' : '非流式：回复生成完成后一次显示，可点右侧「停止」中断')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 4 })
      }
      .width('70%')
      .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 10, bottom: 10 })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerHigh)
      Blank()
    }
    .width('100%')
    .padding({ bottom: 12 })
    .alignItems(VerticalAlign.Top)
  }

  /* ─────────── 工具调用确认卡片 ─────────── */

  /** 确认/拒绝写入类工具：对齐上游 confirmationRequiredTools 的用户授权环节 */
  private confirmToolCalls(): void {
    this.vm.confirmTools().then((): void => {
      this.afterVm();
    }).catch((e: Error): void => {
      ToastHelper.short(`工具执行失败：${e.message}`);
    });
  }

  private rejectToolCalls(): void {
    this.vm.rejectTools().then((): void => {
      this.afterVm();
    }).catch((e: Error): void => {
      ToastHelper.short(`取消失败：${e.message}`);
    });
  }

  @Builder
  toolConfirmCard() {
    Column({ space: 8 }) {
      Text('AI 请求执行以下操作，需要你确认')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
      ForEach(this.vm.pendingTools, (t: PendingToolCall) => {
        Column({ space: 2 }) {
          Text('· ' + t.toolCall.name)
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.primary)
            .width('100%')
          if (t.argsSummary.length > 0) {
            Text(t.argsSummary)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
      }, (t: PendingToolCall): string => t.toolCall.id)
      Row({ space: 12 }) {
        Text('拒绝')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurfaceVariant)
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(this.colors.surfaceContainerHighest)
          .onClick((): void => {
            this.rejectToolCalls();
          })
        Text('允许执行')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onPrimary)
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .borderRadius(HMOS_RADIUS_BUTTON)
          .backgroundColor(this.colors.primary)
          .onClick((): void => {
            this.confirmToolCalls();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
    }
    .width('100%')
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 12, bottom: 12 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerHigh)
    .margin({ top: 4, bottom: 4 })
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
      // 上游 AiChatScreen 的 Send/Stop 按钮：生成中改为「停止生成」（Icons.Default.Stop）
      Text(this.vm.isSending ? '\u25A0' : '\u27A4')
        .fontSize(this.vm.isSending ? 14 : 18)
        .fontColor(this.vm.isSending ? this.colors.onError : this.colors.onPrimary)
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .textAlign(TextAlign.Center)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.vm.isSending ? this.colors.error : this.colors.primary)
        .margin({ left: 8 })
        .accessibilityDescription(this.vm.isSending ? '停止生成' : '发送')
        .onClick((): void => {
          if (this.vm.awaitingToolConfirm) {
            // 工具确认挂起：先处理上方的确认卡片，避免两轮请求交错
            ToastHelper.short('请先确认或拒绝上方的操作');
          } else if (this.vm.isSending) {
            // 停止生成：取消底层请求，保留已发的用户消息
            this.vm.stopGenerating();
            this.afterVm();
          } else {
            this.vm.send().then((): void => {
              this.afterVm();
            }).catch((e: Error) => {
              ToastHelper.short(`发送失败：${e.message}`);
            });
          }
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

  /* ─────────── 重命名会话 ─────────── */

  @Builder
  renameOverlay() {
    Column() {
      Column() {
        Text('重命名对话')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        TextInput({ text: this.renameTitle, placeholder: '给这段对话起个名字' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .onChange((value: string): void => {
            this.renameTitle = value;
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
              this.renameId = '';
              this.renameTitle = '';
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
              const id: string = this.renameId;
              const title: string = this.renameTitle;
              this.renameId = '';
              this.renameTitle = '';
              this.vm.renameConversation(id, title).then((): void => {
                this.afterVm();
              }).catch((e: Error): void => {
                ToastHelper.short(`重命名失败：${e.message}`);
              });
            })
        }
        .width('100%')
        .margin({ top: 16 })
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
