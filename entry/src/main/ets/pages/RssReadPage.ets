/**
 * 订阅文章阅读页。
 *
 * 上游是 WebView（RssReadActivity 用浏览器渲染原文）。本工程没有 WebView 内核，
 * 改为：RSS 自带 content/description → rss/RssContentExtractor.htmlToText() 转纯文本
 * 后用系统 Text 呈现（保留段落），并给「原文链接」入口（复制到剪贴板），
 * 不假装能内嵌浏览器。
 *
 * 路由参数：origin / link / title
 */
import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { ToastHelper } from '../ui/ToastHelper';
import { HIcon } from '../ui/HarmonyIcon';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_RADIUS_CARD, HMOS_FONT_TITLE_M,
  HMOS_FONT_CAPTION_M, HMOS_FONT_BODY_M, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { RssArticleDao } from '../data/dao/RssArticleDao';
import { RssStarDao } from '../data/dao/RssExtraDaos';
import { RssArticle } from '../core/RssArticle';
import { RssStar } from '../core/RssStar';
import { RssContentExtractor } from '../rss/RssContentExtractor';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function paramText(record: Record<string, ESObject> | null, key: string): string {
  if (record === null) {
    return '';
  }
  const v: ESObject = record[key];
  if (v === undefined || v === null) {
    return '';
  }
  return `${v}`;
}

@Entry
@Component
struct RssReadPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private title: string = '';
  @State private body: string = '';
  @State private pubDate: string = '';
  @State private link: string = '';
  @State private origin: string = '';
  @State private starred: boolean = false;
  @State private loading: boolean = true;
  @State private error: string = '';

  private article: RssArticle | null = null;
  private articleDao: RssArticleDao | null = null;
  private starDao: RssStarDao | null = null;

  aboutToAppear(): void {
    const params: ESObject = router.getParams();
    const record: Record<string, ESObject> | null =
      (params === undefined || params === null) ? null : params as Record<string, ESObject>;
    this.origin = paramText(record, 'origin');
    this.link = paramText(record, 'link');
    this.title = paramText(record, 'title');
    this.load();
  }

  private async load(): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      this.articleDao = new RssArticleDao(store);
      this.starDao = new RssStarDao(store);
      let found: RssArticle | null = await this.articleDao.findOne(this.origin, this.link);
      if (found === null) {
        // 收藏夹里的文章可能已经从 rssArticles 清掉（按源清缓存时），回落到收藏表
        const stars: RssStar[] = this.starDao === null ? [] : await this.starDao.all();
        for (let i = 0; i < stars.length; i++) {
          if (stars[i].origin === this.origin && stars[i].link === this.link) {
            const star: RssStar = stars[i];
            const revived: RssArticle = new RssArticle();
            revived.origin = star.origin;
            revived.sort = star.sort;
            revived.title = star.title;
            revived.link = star.link;
            revived.pubDate = star.pubDate;
            revived.description = star.description;
            revived.content = star.content;
            revived.image = star.image;
            revived.group = star.group;
            revived.variable = star.variable;
            revived.type = star.type;
            revived.read = true;
            found = revived;
            break;
          }
        }
      }
      if (found === null) {
        this.error = '找不到这篇文章（可能已从订阅源删除）';
        this.loading = false;
        return;
      }
      this.article = found;
      this.title = found.title.length > 0 ? found.title : this.title;
      this.pubDate = found.pubDate;
      // content 优先，没有就退回 description；两者都是 HTML 片段
      const raw: string = found.content.length > 0 ? found.content : found.description;
      this.body = raw.length > 0 ? RssContentExtractor.htmlToText(raw, found.link) : '（该文章没有正文）';
      const stars: RssStar[] = this.starDao === null ? [] : await this.starDao.all();
      for (let i = 0; i < stars.length; i++) {
        if (stars[i].origin === this.origin && stars[i].link === this.link) {
          this.starred = true;
          break;
        }
      }
      // 打开即已读
      await this.articleDao.markRead(this.origin, this.link, true);
      this.loading = false;
    } catch (raw) {
      this.error = raw instanceof Error ? (raw as Error).message : `${raw}`;
      this.loading = false;
    }
  }

  private async toggleStar(): Promise<void> {
    const article: RssArticle | null = this.article;
    const dao: RssStarDao | null = this.starDao;
    if (article === null || dao === null) {
      return;
    }
    if (this.starred) {
      await dao.deleteOne(this.origin, this.link);
      this.starred = false;
      ToastHelper.short('已取消收藏');
      return;
    }
    const star: RssStar = new RssStar();
    star.origin = article.origin;
    star.sort = article.sort;
    star.title = article.title;
    star.link = article.link;
    star.pubDate = article.pubDate;
    star.description = article.description;
    star.content = article.content;
    star.image = article.image;
    star.group = article.group;
    star.variable = article.variable;
    star.type = article.type;
    await dao.insert(star);
    this.starred = true;
    ToastHelper.short('已收藏');
  }

  private copyLink(): void {
    if (this.link.length === 0) {
      return;
    }
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.link);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        ToastHelper.short('原文链接已复制');
      }).catch((): void => {
        ToastHelper.short('复制失败');
      });
    } catch (e) {
      ToastHelper.short('复制失败');
    }
  }

  @Builder
  headerBar() {
    Row() {
      Stack() {
        HIcon({ name: 'back', iconSize: 20, color: this.colors.onSurface })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .onClick((): void => {
        router.back();
      })

      Text('文章')
        .fontSize(HMOS_FONT_TITLE_M)
        .fontColor(this.colors.onSurface)
        .layoutWeight(1)
        .margin({ left: 8 })

      Stack() {
        HIcon({
          name: this.starred ? 'star' : 'star_outline',
          iconSize: 20,
          color: this.starred ? this.colors.primary : this.colors.onSurfaceVariant
        })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .accessibilityDescription('收藏')
      .onClick((): void => {
        this.toggleStar().catch((e: Error) => {
          ToastHelper.short(`操作失败：${e.message}`);
        });
      })

      Stack() {
        HIcon({ name: 'more', iconSize: 20, color: this.colors.onSurfaceVariant })
      }
      .width(HMOS_TOUCH_TARGET_MIN)
      .height(HMOS_TOUCH_TARGET_MIN)
      .borderRadius(HMOS_RADIUS_FULL)
      .accessibilityDescription('复制原文链接')
      .onClick((): void => {
        this.copyLink();
      })
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: 8, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  build() {
    Column() {
      this.headerBar()

      if (this.loading) {
        Column() {
          LoadingProgress()
            .width(40)
            .height(40)
            .color(this.colors.primary)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.error.length > 0) {
        Column() {
          Text(this.error)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.error)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
      } else {
        Scroll() {
          Column() {
            Text(this.title)
              .width('100%')
              .fontSize(20)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
            if (this.pubDate.length > 0) {
              Text(this.pubDate)
                .width('100%')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .margin({ top: 6, bottom: 12 })
            }
            Text(this.body)
              .width('100%')
              .fontSize(16)
              .lineHeight(28)
              .fontColor(this.colors.onSurface)
              .textAlign(TextAlign.Start)
          }
          .width('100%')
          .padding(HMOS_MARGIN_SIDE)
          .borderRadius(HMOS_RADIUS_CARD)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
  }
}
