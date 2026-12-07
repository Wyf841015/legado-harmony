/**
 * 订阅收藏页（订阅 → 收藏）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/main/rss/RssFavoritesActivity.kt（路由 MainRouteRssFavorites）
 *   · 列表：标题 / 来源订阅源 / 收藏时间 / 描述
 *   · 搜索（标题 / 来源 / 描述）+ 分组筛选
 *   · 单条取消收藏、清空全部（均二次确认）
 *
 * 数据：data/dao/RssExtraDaos.ets → RssStarDao（rssStars，联合主键 origin+link）
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { RssStarDao } from '../data/dao/RssExtraDaos';
import { RssStar } from '../core/RssStar';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_SMALL, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

function timeText(ms: number): string {
  if (ms <= 0) {
    return '—';
  }
  const d: Date = new Date(ms);
  const mo: string = d.getMonth() + 1 < 10 ? `0${d.getMonth() + 1}` : `${d.getMonth() + 1}`;
  const da: string = d.getDate() < 10 ? `0${d.getDate()}` : `${d.getDate()}`;
  return `${mo}-${da}`;
}

@Entry
@Component
struct RssFavoritesPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private stars: RssStar[] = [];
  @State private keyword: string = '';
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  @State private groupFilter: string = '';
  @State private groups: string[] = [];

  /* 删除确认 */
  @State private deleteOrigin: string = '';
  @State private deleteLink: string = '';
  @State private deleteTitle: string = '';
  @State private showClearConfirm: boolean = false;

  /* 长按操作菜单（上游 RssFavoritesScreen 的 change_group / delete） */
  @State private menuOrigin: string = '';
  @State private menuLink: string = '';
  @State private menuTitle: string = '';

  /* 分组名输入：'' = 不显示，'add' / 'remove' / 'change' */
  @State private groupAction: string = '';
  @State private groupDraft: string = '';

  private dao: RssStarDao | null = null;

  /** 首次进入时框架会调；「从子页返回」时由 onPageShow 调同一条链路 */
  aboutToAppear(): void {
    this.reloadPage();
  }

  /**
   * 从子页返回时刷新。
   *
   * 本页是 @Entry 页面，onPageShow 由框架调用；之前缺这个钩子，
   * 所以在子页新增/删除/编辑之后返回，看到的仍是旧列表。
   * 首次显示会紧接着 aboutToAppear 再触发一次，用 firstShowHandled 跳过。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.reloadPage();
  }

  private firstShowHandled: boolean = false;

  /** 原来的 aboutToAppear 实现，原封不动搬过来，保证两条触发路径行为一致 */
  private reloadPage(): void {
      DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
        this.dao = new RssStarDao(store);
        return this.load();
      }).catch((e: Error) => {
        ToastHelper.short(`加载失败：${e.message}`);
      });
  
  }

  private async load(): Promise<void> {
    if (this.dao === null) {
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      this.stars = this.keyword.trim().length > 0
        ? await this.dao.search(this.keyword.trim())
        : await this.dao.all();
      this.groups = await this.dao.groupNames();
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
      this.stars = [];
    } finally {
      this.isLoading = false;
    }
  }

  /** 按分组过滤后的可见列表 */
  private visible(): RssStar[] {
    if (this.groupFilter.length === 0) {
      return this.stars;
    }
    const out: RssStar[] = [];
    for (let i = 0; i < this.stars.length; i++) {
      if (this.stars[i].group === this.groupFilter) {
        out.push(this.stars[i]);
      }
    }
    return out;
  }

  private removeOne(): void {
    const origin: string = this.deleteOrigin;
    const link: string = this.deleteLink;
    this.deleteOrigin = '';
    this.deleteLink = '';
    this.deleteTitle = '';
    if (this.dao === null) {
      return;
    }
    this.dao.deleteOne(origin, link).then(() => {
      return this.load();
    }).then(() => {
      ToastHelper.short('已取消收藏');
    }).catch((e: Error) => {
      ToastHelper.short(`取消收藏失败：${e.message}`);
    });
  }

  /**
   * 执行分组操作。上游对应 RssFavoriteRepository 的 changeGroup / addGroup / removeGroup。
   * add / remove 作用于当前筛选后的可见项，change 只作用于长按选中的那条。
   */
  private applyGroup(): void {
    const action: string = this.groupAction;
    const name: string = this.groupDraft.trim();
    this.groupAction = '';
    if (this.dao === null) {
      return;
    }
    let task: Promise<void>;
    if (action === 'change') {
      const origin: string = this.menuOrigin;
      const link: string = this.menuLink;
      this.menuOrigin = '';
      this.menuLink = '';
      task = this.dao.setGroup(origin, link, name);
    } else {
      const list: RssStar[] = this.visible();
      if (list.length === 0) {
        ToastHelper.short('当前没有可操作的收藏');
        return;
      }
      task = this.dao.setGroupFor(list, name, action === 'add');
    }
    const label: string = name.length === 0 ? '无分组' : `「${name}」`;
    task.then((): Promise<void> => {
      return this.load();
    }).then((): void => {
      ToastHelper.short(action === 'remove' ? `已移出${label}` : `已设为${label}`);
    }).catch((e: Error) => {
      ToastHelper.short(`分组操作失败：${e.message}`);
    });
  }

  /** 单条长按菜单：上游 change_group / delete */
  @Builder
  itemMenuOverlay() {
    Column() {
      Column() {
        Text(this.menuTitle.length > 0 ? this.menuTitle : '(无标题)')
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: HMOS_GAP_CARD, bottom: 8 })

        Text('修改分组')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
          .onClick((): void => {
            const origin: string = this.menuOrigin;
            const link: string = this.menuLink;
            const found: RssStar | undefined = this.stars.find((s: RssStar): boolean =>
              s.origin === origin && s.link === link);
            this.groupDraft = found === undefined ? '' : found.group;
            this.groupAction = 'change';
            this.menuOrigin = origin;
            this.menuLink = link;
            this.menuTitle = '';
          })
          .hoverEffect(HoverEffect.Highlight)

        Text('取消收藏')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.error)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD })
          .onClick((): void => {
            this.deleteOrigin = this.menuOrigin;
            this.deleteLink = this.menuLink;
            this.deleteTitle = this.menuTitle;
            this.menuOrigin = '';
            this.menuLink = '';
            this.menuTitle = '';
          })
          .hoverEffect(HoverEffect.Highlight)

        Text('取消')
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.primary)
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)
          .textAlign(TextAlign.Center)
          .onClick((): void => {
            this.menuOrigin = '';
            this.menuLink = '';
            this.menuTitle = '';
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .padding({ bottom: 8 })
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius({ topLeft: MD3_RADIUS_LARGE, topRight: MD3_RADIUS_LARGE })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.End)
    .backgroundColor($r('app.color.scrim'))
    .onClick((): void => {
      this.menuOrigin = '';
      this.menuLink = '';
      this.menuTitle = '';
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /** 分组名输入弹窗（加入 / 移出 / 修改共用） */
  @Builder
  groupInputOverlay() {
    Column() {
      Column() {
        Text(this.groupAction === 'remove' ? '移出分组' :
          (this.groupAction === 'change' ? '修改分组' : '加入分组'))
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 4 })
        Text(this.groupAction === 'change'
          ? '留空表示清除分组；多个分组用逗号分隔'
          : (this.groupAction === 'add'
            ? `将加入当前列表的 ${this.visible().length} 条收藏；多个分组用逗号分隔`
            : `将从当前列表的 ${this.visible().length} 条收藏中移除`))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ bottom: 12 })

        TextInput({ text: this.groupDraft, placeholder: '输入分组名' })
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.colors.onSurfaceVariant)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .height(HMOS_TOUCH_TARGET_MIN)
          .width('100%')
          .onChange((v: string): void => {
            this.groupDraft = v;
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
              this.groupAction = '';
              this.groupDraft = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('确定')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              if (this.groupAction === 'remove' && this.groupDraft.trim().length === 0) {
                ToastHelper.short('请输入要移出的分组名');
                return;
              }
              this.applyGroup();
            })
            .hoverEffect(HoverEffect.Highlight)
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
    .onClick((): void => {
      this.groupAction = '';
      this.groupDraft = '';
    })
    .hoverEffect(HoverEffect.Highlight)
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
    if (this.showClearConfirm) {
      this.showClearConfirm = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Navigation() {
        Column() {
          this.searchBar()
          if (this.groups.length > 0) {
            this.groupBar()
          }

          Scroll() {
            Column() {
              if (this.stars.length === 0) {
                this.emptyView()
              } else {
                ForEach(this.visible(), (s: RssStar) => {
                  this.starCard(s)
                }, (s: RssStar) => `${s.origin}|${s.link}`)
              }
              Blank().height(HMOS_GAP_SECTION)
            }
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_SECTION })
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
      .title('收藏', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.groupAction.length > 0) {
        this.groupInputOverlay()
      } else if (this.menuLink.length > 0) {
        this.itemMenuOverlay()
      } else if (this.deleteLink.length > 0) {
        this.deleteOverlay()
      } else if (this.showClearConfirm) {
        this.clearOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text(` ${this.stars.length}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
      Stack() {
          HIcon({ name: 'more', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('更多菜单')
        .bindMenu([
          { value: '加入分组…', action: () => {
            this.groupAction = 'add';
            this.groupDraft = '';
          } },
          { value: '移出分组…', action: () => {
            this.groupAction = 'remove';
            this.groupDraft = '';
          } },
          { value: '刷新', action: () => {
            this.load().catch((e: Error) => {
              ToastHelper.short(`刷新失败：${e.message}`);
            });
          } },
          { value: '清空全部收藏', action: () => {
            this.showClearConfirm = true;
          } }
        ])
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.keyword, placeholder: '搜索标题 / 来源 / 描述' })
        .layoutWeight(1)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .onChange((v: string): void => {
          this.keyword = v;
          this.load().catch(() => {});
        })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
  }

  @Builder
  groupBar() {
    Scroll() {
      Row() {
        Text('全部')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.groupFilter.length === 0 ? this.colors.onPrimary : this.colors.onSurfaceVariant)
          .height(30)
          .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .padding({ left: 12, right: 12 })
          .borderRadius(HMOS_RADIUS_FULL)
          .backgroundColor(this.groupFilter.length === 0
            ? this.colors.primary : this.colors.surfaceContainerHigh)
          .margin({ right: 8 })
          .onClick((): void => {
            this.groupFilter = '';
          })
          .hoverEffect(HoverEffect.Highlight)
        ForEach(this.groups, (g: string) => {
          Text(g)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.groupFilter === g ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .height(30)
            .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 12, right: 12 })
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(this.groupFilter === g
              ? this.colors.primary : this.colors.surfaceContainerHigh)
            .margin({ right: 8 })
            .onClick((): void => {
              this.groupFilter = g;
            })
            .hoverEffect(HoverEffect.Highlight)
        }, (g: string) => g)
      }
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
    .width('100%')
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .padding({ bottom: 8 })
  }

  @Builder
  starCard(s: RssStar) {
    Column() {
      Row() {
        Text(s.title.length > 0 ? s.title : '(无标题)')
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(timeText(s.starTime))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Row() {
        if (s.origin.length > 0) {
          Text(s.origin)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.primary)
            .height(22)
            .padding({ left: 8, right: 8 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
            .margin({ right: 6 })
        }
        if (s.group.length > 0) {
          Text(s.group)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.secondary)
            .height(22)
            .padding({ left: 8, right: 8 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.secondary, 0.12))
        }
        Blank()
      }
      .width('100%')
      .margin({ top: 6 })

      if (s.description.length > 0) {
        Text(s.description)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      const params: Record<string, ESObject> = {
        'origin': s.origin, 'link': s.link, 'title': s.title
      };
      const options: router.RouterOptions = { url: 'pages/RssReadPage', params: params };
      router.pushUrl(options).catch((raw: ESObject): void => {
        ToastHelper.short('打开文章失败：' + `${raw}`);
      });
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(LongPressGesture().onAction((): void => {
      this.menuOrigin = s.origin;
      this.menuLink = s.link;
      this.menuTitle = s.title;
    }))
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'star_fill', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 12 })
      Text(this.keyword.length > 0 ? '没有匹配的收藏' : '还没有收藏\n在订阅文章里点收藏后出现在这里')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 96 })
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text('取消收藏')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定取消收藏「${this.deleteTitle}」？`)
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
              this.deleteOrigin = '';
              this.deleteLink = '';
              this.deleteTitle = '';
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('取消收藏')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              this.removeOne();
            })
            .hoverEffect(HoverEffect.Highlight)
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

  @Builder
  clearOverlay() {
    Column() {
      Column() {
        Text('清空全部收藏')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`将删除 ${this.stars.length} 条收藏，不可撤销。`)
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
              this.showClearConfirm = false;
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('清空')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onError)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.error)
            .margin({ left: 12 })
            .onClick((): void => {
              this.showClearConfirm = false;
              if (this.dao === null) {
                return;
              }
              this.dao.clear().then(() => {
                return this.load();
              }).then(() => {
                ToastHelper.short('已清空收藏');
              }).catch((e: Error) => {
                ToastHelper.short(`清空失败：${e.message}`);
              });
            })
            .hoverEffect(HoverEffect.Highlight)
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
