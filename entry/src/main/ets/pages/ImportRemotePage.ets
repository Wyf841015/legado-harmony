/**
 * 导入远程规则（书架 → 更多 → 导入远程 / 上游 MainRouteImportRemote）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/main/importnovel/ImportRemoteActivity.kt（MainRouteImportRemote）
 *
 * 上游的 ImportRemote 是「从网络地址拉一份书籍/规则文件并导入」。本工程落地为
 * **按 URL 导入规则文件**（书源 JSON / 订阅源 JSON），因为：
 *   · 这正是社区分发书源与订阅源的主流方式（一条 URL 就是一份合集）
 *   · 书籍正文的抓取属于「书源运行」范畴（搜索 → 详情 → 目录），不走导入通道
 *   · 与 RuleSubPage 的「拉取并合并」共用同一条链路，避免两套下载实现
 *
 * 链路（全部复用既有模块）：
 *   拉取   ← net/HttpClient.get（自带字符集智能解码、重定向、重试、限流）
 *   书源   ← backup/BookSourceIO.importWithMerge（覆盖 / 跳过 / 新建副本 三种合并模式）
 *   订阅源 ← backup/RssSourceIO.parseRssSources + RssSourceDao
 *
 * 未覆盖（如实标注）：拉取需要登录的私有规则仓库（需要 Cookie/Token 注入）。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { fetchTextForImport, extractJsonPayload } from '../backup/BookSourceIO';
import {
  importWithMerge, BookSourceMergeMode, BookSourceMergeResult
} from '../backup/BookSourceIO';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { parseRssSources, RssSourceParseResult } from '../backup/RssSourceIO';
import { RssSource } from '../core/RssSource';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 导入类型 */
class KindOption {
  key: string = '';
  label: string = '';

  constructor(key: string, label: string) {
    this.key = key;
    this.label = label;
  }
}

const KIND_OPTIONS: KindOption[] = [
  new KindOption('booksource', '书源'),
  new KindOption('rss', '订阅源')
];

/** 合并模式 */
class MergeOption {
  mode: BookSourceMergeMode = BookSourceMergeMode.OVERWRITE;
  label: string = '';

  constructor(mode: BookSourceMergeMode, label: string) {
    this.mode = mode;
    this.label = label;
  }
}

const MERGE_OPTIONS: MergeOption[] = [
  new MergeOption(BookSourceMergeMode.OVERWRITE, '覆盖同源'),
  new MergeOption(BookSourceMergeMode.SKIP, '跳过已存在'),
  new MergeOption(BookSourceMergeMode.DUPLICATE, '保留为副本')
];

@Entry
@Component
struct ImportRemotePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private url: string = '';
  @State private kind: string = 'booksource';
  @State private mergeMode: BookSourceMergeMode = BookSourceMergeMode.OVERWRITE;
  @State private isBusy: boolean = false;
  @State private statusText: string = '';
  @State private errorText: string = '';
  /** 书源导入结果 */
  @State private bsResult: string = '';
  /** 订阅源导入结果 */
  @State private rssResult: string = '';

  private sourceDao: BookSourceDao | null = null;
  private rssDao: RssSourceDao | null = null;

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.sourceDao = new BookSourceDao(store);
      this.rssDao = new RssSourceDao(store);
    }).catch((e: Error) => {
      this.errorText = `准备数据库失败：${e.message}`;
    });
  }

  private async fetchAndImport(): Promise<void> {
    const target: string = this.url.trim();
    this.errorText = '';
    this.bsResult = '';
    this.rssResult = '';
    if (target.length === 0) {
      ToastHelper.short('请输入地址');
      return;
    }
    const lower: string = target.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      ToastHelper.short('地址必须以 http:// 或 https:// 开头');
      return;
    }
    if (this.isBusy) {
      return;
    }
    this.isBusy = true;
    this.statusText = '正在拉取…';
    try {
      // 与「书源页 → 导入」走同一套取回：带浏览器 UA/Accept（分享站对裸客户端
      // UA 可能改写响应），失败时报 HTTP 码/超时原因而不是一句「内容为空」。
      let fetched: string = '';
      try {
        fetched = await fetchTextForImport(target);
      } catch (e) {
        this.statusText = '';
        this.errorText = `网络请求失败：${e instanceof Error ? e.message : String(e)}`;
        return;
      }
      if (fetched.length === 0) {
        this.statusText = '';
        this.errorText = '响应内容为空（服务器返回 0 字节）';
        return;
      }
      // 分享站可能把 JSON 包在 HTML / JS 变量里，先抠最外层 JSON
      const body: string = this.kind === 'booksource' ? extractJsonPayload(fetched) : fetched;
      if (body.length === 0) {
        this.statusText = '';
        this.errorText = `响应里找不到 JSON（前 80 字：${fetched.substring(0, 80).replace(/\s+/g, ' ') }）`;
        return;
      }
      this.statusText = `已拉取 ${fetched.length} 字符，正在解析…`;
      if (this.kind === 'booksource') {
        await this.importBookSources(body);
      } else {
        await this.importRssSources(body);
      }
      this.statusText = '';
    } catch (raw) {
      this.statusText = '';
      this.errorText = `导入失败：${raw instanceof Error ? raw.message : String(raw)}`;
    } finally {
      this.isBusy = false;
    }
  }

  private async importBookSources(text: string): Promise<void> {
    if (this.sourceDao === null) {
      this.errorText = '数据层未就绪';
      return;
    }
    const result: BookSourceMergeResult = await importWithMerge(this.sourceDao, text, this.mergeMode);
    if (result.inserted === 0 && result.updated === 0 && result.duplicated === 0
      && result.skipped === 0 && result.failed === 0) {
      this.errorText = '没有解析到书源：内容可能不是书源 JSON';
      return;
    }
    this.bsResult = `新增 ${result.inserted} · 覆盖 ${result.updated} · 跳过 ${result.skipped}`
      + ` · 副本 ${result.duplicated} · 失败 ${result.failed}`;
    ToastHelper.short('书源导入完成');
  }

  private async importRssSources(text: string): Promise<void> {
    if (this.rssDao === null) {
      this.errorText = '数据层未就绪';
      return;
    }
    const parsed: RssSourceParseResult = parseRssSources(text);
    if (parsed.isEmpty()) {
      this.errorText = parsed.failCount() > 0
        ? `没有可导入的订阅源：${parsed.issues[0].reason}`
        : '没有解析到订阅源：内容可能不是订阅源 JSON';
      return;
    }
    const overwrite: boolean = this.mergeMode === BookSourceMergeMode.OVERWRITE;
    let added: number = 0;
    let updated: number = 0;
    let skipped: number = 0;
    for (let i = 0; i < parsed.sources.length; i++) {
      const src: RssSource = parsed.sources[i];
      const exists: boolean = await this.rssDao.has(src.sourceUrl);
      if (exists && !overwrite) {
        skipped++;
        continue;
      }
      await this.rssDao.insert(src);
      if (exists) {
        updated++;
      } else {
        added++;
      }
    }
    this.rssResult = `新增 ${added} · 覆盖 ${updated} · 跳过 ${skipped}`
      + `${parsed.failCount() > 0 ? ` · 无效 ${parsed.failCount()}` : ''}`;
    ToastHelper.short('订阅源导入完成');
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  build() {
    Navigation() {
      Column() {

        Scroll() {
          Column() {
            this.inputCard()
            if (this.statusText.length > 0) {
              this.statusCard()
            }
            if (this.errorText.length > 0) {
              this.errorCard()
            }
            if (this.bsResult.length > 0 || this.rssResult.length > 0) {
              this.resultCard()
            }
            this.noteCard()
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
    .title('导入远程规则', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }


  @Builder
  inputCard() {
    Column() {
      Text('规则地址')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      TextInput({ text: this.url, placeholder: 'https://.../sources.json' })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .margin({ top: 4, bottom: 12 })
        .onChange((v: string): void => {
          this.url = v;
        })

      Text('导入类型')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 6 })
      Row() {
        ForEach(KIND_OPTIONS, (o: KindOption) => {
          Text(o.label)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.kind === o.key ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .height(30)
            .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 14, right: 14 })
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(this.kind === o.key ? this.colors.primary : this.colors.surfaceContainer)
            .margin({ right: 8 })
            .onClick((): void => {
              this.kind = o.key;
              if (this.kind === 'rss' && this.mergeMode === BookSourceMergeMode.DUPLICATE) {
                this.mergeMode = BookSourceMergeMode.OVERWRITE;
              }
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (o: KindOption) => o.key)
      }
      .width('100%')
      .margin({ bottom: 12 })

      Text('同名规则的处理方式')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 6 })
      Row() {
        ForEach(MERGE_OPTIONS, (o: MergeOption) => {
          if (this.kind === 'booksource' || o.mode !== BookSourceMergeMode.DUPLICATE) {
            Text(o.label)
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.mergeMode === o.mode ? this.colors.onPrimary : this.colors.onSurfaceVariant)
              .height(30)
              .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 12, right: 12 })
              .borderRadius(HMOS_RADIUS_FULL)
              .backgroundColor(this.mergeMode === o.mode ? this.colors.primary : this.colors.surfaceContainer)
              .margin({ right: 8 })
              .onClick((): void => {
                this.mergeMode = o.mode;
              })
              .hoverEffect(HoverEffect.Highlight)
          }
        }, (o: MergeOption) => `${o.mode}`)
      }
      .width('100%')
      .margin({ bottom: 14 })

      Text(this.isBusy ? '处理中…' : '拉取并导入')
        .fontSize(HMOS_FONT_BODY_L)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onPrimary)
        .height(HMOS_TOUCH_TARGET_MIN + 4)
        .width('100%')
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.isBusy ? this.colors.surfaceVariant : this.colors.primary)
        .onClick((): void => {
          if (!this.isBusy) {
            this.fetchAndImport().catch((e: Error) => {
              ToastHelper.short(`导入失败：${e.message}`);
            });
          }
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  statusCard() {
    Text(this.statusText)
      .fontSize(HMOS_FONT_CAPTION_M)
      .fontColor(this.colors.primary)
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .margin({ top: HMOS_GAP_CARD })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.08))
  }

  @Builder
  errorCard() {
    Column() {
      Text('导入未完成')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.error)
        .width('100%')
        .margin({ bottom: 4 })
      Text(this.errorText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.08))
  }

  @Builder
  resultCard() {
    Column() {
      Text('导入结果')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 6 })
      if (this.bsResult.length > 0) {
        Text(`书源：${this.bsResult}`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .width('100%')
      }
      if (this.rssResult.length > 0) {
        Text(`订阅源：${this.rssResult}`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .width('100%')
      }
      Row() {
        Text('去书源管理查看')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(30)
          .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .padding({ left: 12, right: 12 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
          .onClick((): void => {
            router.pushUrl({ url: 'pages/BookSourcePage' }).catch(() => {});
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('去订阅源管理查看')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(30)
          .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .padding({ left: 12, right: 12 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
          .margin({ left: 8 })
          .onClick((): void => {
            router.pushUrl({ url: 'pages/RssSourceManagePage' }).catch(() => {});
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  noteCard() {
    Column() {
      Text('说明')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('· 这里导入的是「规则文件」（书源 / 订阅源的 JSON），不是书籍正文\n'
        + '· 书籍正文由书源在搜索/详情/目录时实时抓取，不需要提前导入\n'
        + '· 拉取走应用内置 HTTP 客户端（自动解码字符集、跟随重定向、失败重试）\n'
        + '· 需要登录的私有规则仓库暂不支持（缺 Cookie/Token 注入界面）')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(17)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }
}
