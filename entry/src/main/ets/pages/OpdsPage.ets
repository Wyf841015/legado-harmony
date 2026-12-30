/**
 * OPDS / Calibre 书库接入页（B1，功能建议 2026-12-12）
 *
 * 只连用户自己填写的 OPDS 地址，不内置任何公共书库（版权口径）。
 * 流程：输入地址 → HttpClient 取 Atom → OpdsParser 解析 → 目录列表 → 下一页 →
 * 点「加入书架」把 epub 下载到沙箱 books/，按**本地书**入库
 * （origin='loc_book' + BOOK_TYPE_LOCAL + bookUrl=本地路径），走 LocalBookLoader 解析，
 * 不能用 origin='opds' —— 项目里没有这个书源，阅读时会报「书源不存在：opds」。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import {
  HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL,
  HMOS_TOUCH_TARGET_MIN, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_M,
  HMOS_TITLE_BAR_HEIGHT
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HttpClient } from '../net/HttpClient';
import { LocalBookLoader, LocalBookTocResult } from '../book/LocalBookLoader';
import { FileUtils } from '../utils/FileUtils';
import { parseOpdsFeed, OpdsEntry, OpdsFeed, OpdsDownloadLink } from '../net/OpdsParser';
import { OpdsSource, OpdsSourceStore } from '../net/OpdsSourceStore';
import { OpdsDownloadManager, OpdsTask } from '../net/OpdsDownloadManager';
import { DbProvider } from '../data/db/DbProvider';
import { BookRepository } from '../data/repository/BookRepository';
import { Book, BOOK_LOCAL_TAG, BOOK_TYPE_TEXT, BOOK_TYPE_LOCAL } from '../core/Book';
import { AppButton, APP_BTN_DANGER_TEXT, APP_BTN_LG, APP_BTN_MD, APP_BTN_PRIMARY, APP_BTN_SM, APP_BTN_TEXT_SUBTLE } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const LOCAL_BOOK_DIR_NAME: string = 'books';

class DownloadResult {
  ok: boolean = false;
  bytes: Uint8Array = new Uint8Array(0);
  reason: string = '';
  constructor(ok: boolean, bytes: Uint8Array, reason: string) {
    this.ok = ok;
    this.bytes = bytes;
    this.reason = reason;
  }
}

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct OpdsPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private urlInput: string = '';
  @State private currentUrl: string = '';
  @State private feed: OpdsFeed = new OpdsFeed();
  @State private busy: boolean = false;
  /** OPDS 源列表（Preferences 持久化） */
  @State private sources: OpdsSource[] = [];
  @State private newSourceName: string = '';
  @State private newSourceUrl: string = '';
  @State private showAddSource: boolean = false;
  /** 二次确认删除：再次点同一源的删除按钮才真删 */
  @State private pendingDeleteUrl: string = '';
  /** 下载进度提示 */
  /** 多格式时展开选择条的条目（null=没在选） */
  @State private pendingFormatItem: OpdsEntry | null = null;
  @State private downloading: boolean = false;
  @State private downloadTitle: string = '';
  @State private downloadPhase: string = '';
  @State private downloadPercent: number = 0;
  /** 已加入书架的条目 key，避免重复点 */
  private added: Set<string> = new Set<string>();

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    OpdsDownloadManager.shared().attach(ctx);
    void OpdsSourceStore.load(ctx).then((list: OpdsSource[]): void => {
      this.sources = list;
    });
    const params: Record<string, Object> = router.getParams() as Record<string, Object>;
    if (params !== undefined && params !== null && typeof params['url'] === 'string') {
      this.urlInput = params['url'] as string;
      void this.load(this.urlInput);
    }
  }

  /** 点已保存的源：进入它的目录 */
  private openSource(src: OpdsSource): void {
    this.urlInput = src.url;
    void this.load(src.url);
  }

  /** 返回源列表 */
  private backToSources(): void {
    this.currentUrl = '';
    this.feed = new OpdsFeed();
  }

  /** 添加/保存一个源 */
  private async addSource(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const name: string = this.newSourceName.trim();
    const url: string = this.newSourceUrl.trim();
    if (name.length === 0 || url.length === 0) {
      ToastHelper.short('请填源名称和地址');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      ToastHelper.short('地址需以 http:// 或 https:// 开头');
      return;
    }
    this.sources = await OpdsSourceStore.add(ctx, name, url);
    this.newSourceName = '';
    this.newSourceUrl = '';
    this.showAddSource = false;
    ToastHelper.short(`已保存源「${name}」`);
  }

  /** 删除一个源（二次确认：第一次点只标记，第二次点才真删） */
  private async removeSource(src: OpdsSource): Promise<void> {
    if (this.pendingDeleteUrl !== src.url) {
      this.pendingDeleteUrl = src.url;
      ToastHelper.short('再点一次「确认删除」以删除该源');
      return;
    }
    this.pendingDeleteUrl = '';
    const ctx = getContext(this) as common.UIAbilityContext;
    this.sources = await OpdsSourceStore.remove(ctx, src.url);
    ToastHelper.short(`已删除源「${src.name}」`);
  }

  private async load(url: string): Promise<void> {
    const clean: string = url.trim();
    if (clean.length === 0) {
      ToastHelper.short('请输入 OPDS 地址');
      return;
    }
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      ToastHelper.short('OPDS 地址需以 http:// 或 https:// 开头');
      return;
    }
    this.busy = true;
    try {
      const body: string = await HttpClient.getText(clean);
      if (body.length === 0) {
        ToastHelper.short('拉取失败：空响应');
      } else {
        const parsed: OpdsFeed = parseOpdsFeed(body, clean);
        if (parsed.entries.length === 0 && parsed.nextUrl.length === 0) {
          ToastHelper.short('不是有效的 OPDS 目录（没有 entry）');
        } else {
          this.feed = parsed;
          this.currentUrl = clean;
        }
      }
    } catch (e) {
      ToastHelper.short(`拉取失败：${(e as Error).message}`);
    } finally {
      this.busy = false;
    }
  }

  /** 站外链接（如反馈群）用浏览器打开，不当 catalog 加载 */
  private openExternal(item: OpdsEntry): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    ctx.startAbility({
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: item.detailUrl
    }).catch((e: Error): void => {
      ToastHelper.short(`打开链接失败：${e.message}`);
    });
  }

  /** 加入书架入口：多格式先展开选择，单格式直接下 */
  private addToShelf(item: OpdsEntry): void {
    const id: string = item.id.length > 0 ? item.id : item.detailUrl;
    if (this.added.has(id)) {
      ToastHelper.short('这条已在本次会话加入过');
      return;
    }
    if (item.downloads.length === 0) {
      ToastHelper.short('该条目没有本地支持的下载格式（EPUB/PDF/漫画/TXT 等）');
      return;
    }
    if (item.downloads.length === 1) {
      this.enqueueDownload(item, item.downloads[0]);
      return;
    }
    // 多格式：展开 inline 选择条
    this.pendingFormatItem = item;
  }

  /** 选定某个格式，投递后台任务 */
  private enqueueDownload(item: OpdsEntry, link: OpdsDownloadLink): void {
    const id: string = item.id.length > 0 ? item.id : item.detailUrl;
    const task: OpdsTask = new OpdsTask(id, item.title, link.url);
    task.coverUrl = item.coverUrl;
    task.author = item.author;
    task.summary = item.summary;
    task.sourceName = this.feed.title.length > 0 ? this.feed.title : 'OPDS';
    task.format = link.mime;
    task.ext = link.ext;
    OpdsDownloadManager.shared().enqueue(task);
    this.added.add(id);
    this.pendingFormatItem = null;
    ToastHelper.short(`已加入下载队列：《${item.title}》(${link.label})`);
  }

  /** 打开下载任务页 */
  private openDownloads(): void {
    router.pushUrl({ url: 'pages/OpdsDownloadPage' }).catch((e: Error): void => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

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
      // 顶栏（对齐发现页 headerBar：圆形图标按钮 + 双行标题 + 玻璃态）
      Row() {
        Stack() {
          HIcon({ name: 'back', iconSize: 22, color: this.colors.onSurface })
        }
        .width(HMOS_TOUCH_TARGET_MIN)
        .height(HMOS_TOUCH_TARGET_MIN)
        .borderRadius(HMOS_RADIUS_FULL)
        .accessibilityDescription('返回')
        .onClick((): void => {
          if (this.currentUrl.length > 0) {
            this.backToSources();
          } else {
            router.back();
          }
        })
        .hoverEffect(HoverEffect.Highlight)

        Column() {
          Text(this.currentUrl.length > 0
            ? (this.feed.title.length > 0 ? this.feed.title : 'OPDS 目录')
            : 'OPDS 书库')
            .fontSize(HMOS_FONT_TITLE_M)
            .fontColor(this.colors.onSurface)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.currentUrl.length === 0 ? `已保存 ${this.sources.length} 个源`
            : (this.feed.entries.length > 0 ? `${this.feed.entries.length} 个条目` : this.currentUrl))
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 8 })

        Stack() {
          HIcon({ name: 'download', iconSize: 22, color: this.colors.onSurface })
        }
        .width(HMOS_TOUCH_TARGET_MIN)
        .height(HMOS_TOUCH_TARGET_MIN)
        .borderRadius(HMOS_RADIUS_FULL)
        .accessibilityDescription('下载任务')
        .onClick((): void => { this.openDownloads(); })
        .hoverEffect(HoverEffect.Highlight)
        if (this.currentUrl.length === 0) {
          Stack() {
            HIcon({ name: 'add', iconSize: 22, color: this.colors.onSurface })
          }
          .width(HMOS_TOUCH_TARGET_MIN)
          .height(HMOS_TOUCH_TARGET_MIN)
          .borderRadius(HMOS_RADIUS_FULL)
          .accessibilityDescription('添加源')
          .onClick((): void => { this.showAddSource = !this.showAddSource; })
          .hoverEffect(HoverEffect.Highlight)
        }
      }
      .width('100%')
      .height(HMOS_TITLE_BAR_HEIGHT)
      .padding({ left: 8, right: HMOS_MARGIN_SIDE })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.colors.surface)
      .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR));

      // 添加源内联表单
      if (this.showAddSource && this.currentUrl.length === 0) {
        Column({ space: 8 }) {
          TextInput({ text: this.newSourceName, placeholder: '源名称（如 Wenku8）' })
            .width('100%')
            .fontColor(this.colors.onSurface)
            .placeholderColor(this.colors.onSurfaceVariant)
            .onChange((v: string): void => { this.newSourceName = v; });
          TextInput({ text: this.newSourceUrl, placeholder: 'OPDS 地址（http/https）' })
            .width('100%')
            .fontColor(this.colors.onSurface)
            .placeholderColor(this.colors.onSurfaceVariant)
            .onChange((v: string): void => { this.newSourceUrl = v; });
          AppButton({
            label: '保存源',
            colors: this.colors,
            variant: APP_BTN_PRIMARY,
            sizeTier: APP_BTN_LG,
            fullWidth: true,
            onTap: (): void => { void this.addSource(); }
          })
        }
        .width('100%')
        .padding(12)
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE });
      }

      Scroll() {
        Column({ space: HMOS_GAP_SECTION }) {
          // ── 源列表视图 ──
          if (this.currentUrl.length === 0) {
            ForEach(this.sources, (src: OpdsSource) => {
              Row({ space: 12 }) {
                Stack() {
                  HIcon({ name: 'rss', iconSize: 20, color: this.colors.primary })
                }
                .width(36).height(36)
                .borderRadius(HMOS_RADIUS_FULL)
                .backgroundColor(this.colors.surfaceContainerHigh)
                Column({ space: 2 }) {
                  Text(src.name)
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.colors.onSurface)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                  Text(src.url)
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis });
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start);
                AppButton({
                  label: this.pendingDeleteUrl === src.url ? '确认删除' : '删除',
                  colors: this.colors,
                  variant: this.pendingDeleteUrl === src.url ? APP_BTN_DANGER_TEXT : APP_BTN_TEXT_SUBTLE,
                  sizeTier: APP_BTN_SM,
                  onTap: (): void => { void this.removeSource(src); }
                })
                HIcon({ name: 'chevron', iconSize: 18, color: this.colors.onSurfaceVariant });
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .padding({ left: 10, right: 10 })
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(this.colors.surfaceContainerLow)
              .onClick((): void => { this.openSource(src); });
            }, (src: OpdsSource): string => src.url);

            if (this.sources.length === 0) {
              Text('还没有保存的 OPDS 源。点右上「+ 添加源」，填入名称和地址后保存，点源即可进入目录。')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding(24);
            }
          } else {
            // ── 目录视图 ──
            Row({ space: 8 }) {
              TextInput({ text: this.urlInput, placeholder: 'OPDS 地址' })
                .layoutWeight(1)
                .fontColor(this.colors.onSurface)
                .placeholderColor(this.colors.onSurfaceVariant)
                .onChange((v: string): void => { this.urlInput = v; });
              AppButton({
                label: this.busy ? '…' : '打开',
                colors: this.colors,
                variant: APP_BTN_PRIMARY,
                sizeTier: APP_BTN_MD,
                isEnabled: !this.busy,
                onTap: (): void => { void this.load(this.urlInput); }
              })
            }
            .width('100%');

            ForEach(this.feed.entries, (item: OpdsEntry) => {
              Row({ space: 12 }) {
                if (item.coverUrl.length > 0) {
                  Image(item.coverUrl)
                    .width(40).height(56)
                    .borderRadius(HMOS_RADIUS_CARD)
                    .objectFit(ImageFit.Cover)
                    .alt($r('app.media.app_icon'))
                } else {
                  Stack() {
                    Text(item.title.length > 0 ? item.title.substring(0, 1) : '书')
                      .fontSize(HMOS_FONT_BODY_M)
                      .fontColor(this.colors.onSurfaceVariant)
                  }
                  .width(40).height(56)
                  .borderRadius(HMOS_RADIUS_CARD)
                  .backgroundColor(this.colors.surfaceContainerHigh)
                }
                Column({ space: 4 }) {
                  Text(item.title).fontSize(HMOS_FONT_BODY_M).fontColor(this.colors.onSurface);
                  Text(item.isExternal ? '站外链接' : item.isCatalog ? '目录'
                    : (item.author.length > 0 ? item.author : '佚名'))
                    .fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.onSurfaceVariant);
                  // 多格式展开：让用户选 EPUB / PDF / 漫画 等
                  if (this.pendingFormatItem !== null
                    && (this.pendingFormatItem.id === item.id || this.pendingFormatItem.detailUrl === item.detailUrl)
                    && item.downloads.length > 1) {
                    Row({ space: 6 }) {
                      ForEach(item.downloads, (link: OpdsDownloadLink) => {
                        AppButton({
                          label: link.label,
                          colors: this.colors,
                          variant: APP_BTN_PRIMARY,
                          sizeTier: APP_BTN_MD,
                          onTap: (): void => { this.enqueueDownload(item, link); }
                        })
                      }, (link: OpdsDownloadLink): string => link.ext + link.url);
                    }
                    .width('100%')
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start);
                if (item.isExternal) {
                  AppButton({
                    label: '打开',
                    colors: this.colors,
                    variant: APP_BTN_PRIMARY,
                    sizeTier: APP_BTN_MD,
                    onTap: (): void => { this.openExternal(item); }
                  })
                } else if (item.isCatalog) {
                  AppButton({
                    label: '进入',
                    colors: this.colors,
                    variant: APP_BTN_PRIMARY,
                    sizeTier: APP_BTN_MD,
                    onTap: (): void => { void this.load(item.detailUrl); }
                  })
                } else {
                  AppButton({
                    label: this.added.has(item.id.length > 0 ? item.id : item.detailUrl) ? '已加' : '加入',
                    colors: this.colors,
                    variant: APP_BTN_PRIMARY,
                    sizeTier: APP_BTN_MD,
                    isEnabled: !this.added.has(item.id.length > 0 ? item.id : item.detailUrl),
                    onTap: (): void => { void this.addToShelf(item); }
                  })
                }
              }
              .width('100%')
              .padding(10)
              .borderRadius(HMOS_RADIUS_CARD)
              .backgroundColor(this.colors.surfaceContainerLow)
            }, (item: OpdsEntry): string => item.id.length > 0 ? item.id : item.title);

            if (this.feed.nextUrl.length > 0) {
              AppButton({
                label: '下一页',
                colors: this.colors,
                variant: APP_BTN_PRIMARY,
                sizeTier: APP_BTN_LG,
                fullWidth: true,
                onTap: (): void => { void this.load(this.feed.nextUrl); }
              })
            }
          }
        }
        .width('100%')
        .justifyContent(FlexAlign.Start)
        .alignItems(HorizontalAlign.Start)
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
      }
      .align(Alignment.Top)
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
  }
}
