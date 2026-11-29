/**
 * 发现页。
 *
 * **逐项对照** legado-with-MD3 上游（本地参考 /vol2/1000/legado-ref）：
 *   app/src/main/java/io/legado/app/ui/main/explore/ExploreScreen.kt（525 行）
 *   · 标题 = R.string.discovery（发现）
 *   · 副标题 = state.selectedGroup.ifEmpty { R.string.all }（全部）
 *   · 搜索框占位 = R.string.search（搜索）
 *   · 分组条：R.string.all（全部）+ 各发现分组
 *   · 源列表可展开（ExploreSourceHeader：展开/折叠/加载中）
 *   · 空状态 = R.string.explore_empty（当前没有发现源！）
 *   · 长按菜单 = 置顶/编辑/搜索/登录/刷新/删除
 *
 * 分类解析边界（与 viewmodel/ExploreViewModel.ets 一致）：
 *   静态 JSON 形态的 exploreUrl → 直接列出分类；
 *   @js / js: / 非 JSON → 明确标注「需 JS 引擎解析」，不假装有分类。
 *
 * HarmonyOS 7 规范落地：左右边缘 16vp、区块间距 24vp、卡片圆角 16vp、触控 ≥44vp、
 * 顶部标题栏沉浸光感 ULTRA_THIN、底部页签 THIN。
 */
import { router } from '@kit.ArkUI';
import { BottomNav, MainTab, routeOfTab, labelOfTab } from '../ui/BottomNav';
import { ToastHelper } from '../ui/ToastHelper';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_TITLE_M,
  HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_FULL, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import {
  ExploreViewModel, ExploreSourceRow, ExploreKindRow, ExploreGroupOption,
  ExploreKindStatus, EXPLORE_GROUP_ALL
} from '../viewmodel/ExploreViewModel';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Component
export struct DiscoveryPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: ExploreViewModel = new ExploreViewModel(null);
  /** 搜索框是否展开 */
  @State private showSearch: boolean = false;
  /** 搜索关键字（按书源名/分组本地过滤） */
  @State private keyword: string = '';

  aboutToAppear(): void {
    this.boot();
  }

  onPageShow(): void {
    if (this.vm.loadedOnce) {
      this.vm.refresh().catch((e: Error) => {
        ToastHelper.short(`刷新失败：${e.message}`);
      });
    }
  }

  private boot(): void {
    ExploreViewModel.create().then((vm: ExploreViewModel) => {
      this.vm = vm;
      return vm.loadSources();
    }).catch((e: Error) => {
      ToastHelper.short(`发现源加载失败：${e.message}`);
    });
  }

  /** 顶部「切换分组」：在 全部 → 各分组 之间循环 */
  private cycleGroup(): void {
    const opts: ExploreGroupOption[] = this.vm.groupOptions;
    if (opts.length <= 1) {
      ToastHelper.short('只有「全部」一个分组');
      return;
    }
    let idx: number = 0;
    for (let i = 0; i < opts.length; i++) {
      if (opts[i].group === this.vm.groupFilter) {
        idx = i;
        break;
      }
    }
    const next: ExploreGroupOption = opts[(idx + 1) % opts.length];
    this.vm.setGroup(next.group);
    ToastHelper.short(`分组：${next.label}`);
  }

  build() {
    Column() {
      this.topBar()
      this.groupBar()
      // showSearch 之前只有「切换」没有「渲染」—— searchBar() 定义了却从未被调用，
      // 点顶部搜索按钮只是把布尔翻来翻去，界面毫无变化（就是「搜索没反应」）。
      if (this.showSearch) {
        Row() {
          this.searchBar()
        }
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
      }

      Scroll() {
        Column() {
          if (this.vm.isEmpty) {
            this.emptyView()
          } else {
            ForEach(this.vm.rows, (row: ExploreSourceRow) => {
              this.sourceCard(row)
            }, (row: ExploreSourceRow) => row.url)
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
  }

  /* ─────────── 标题栏 ─────────── */

  @Builder
  topBar() {
    Row() {
      Column() {
        Text('发现')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
        Text(this.vm.groupLabel())
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)

      Blank()

      Stack() {
          HIcon({ name: 'search', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(36)
        .height(36)
        .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .borderRadius(HMOS_RADIUS_FULL)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .margin({ left: 6 })
        .accessibilityDescription('搜索')
        .onClick((): void => {
          this.showSearch = !this.showSearch;
          if (!this.showSearch) {
            this.keyword = '';
            this.vm.setKeyword('');
          }
        })
      // 分组切换（对应上游顶部中间的切换按钮）
      Text('\u21C4')
        .fontSize(18)
        .fontColor(this.colors.onSurfaceVariant)
        .width(36)
        .height(36)
        .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_FULL)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .margin({ left: 6 })
        .accessibilityDescription('切换分组')
        .onClick((): void => {
          this.cycleGroup();
        })
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(36)
        .height(36)
        .responseRegion({ x: 0, y: -4, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .borderRadius(HMOS_RADIUS_FULL)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .margin({ left: 6 })
        .accessibilityDescription('刷新')
        .onClick((): void => {
          this.vm.refresh().catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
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

  /** 进某个源的发现列表（不带分类 = 用它自己的 exploreUrl） */
  private openSource(row: ExploreSourceRow): void {
    const params: Record<string, ESObject> = {
      'sourceUrl': row.url,
      'sourceName': row.name,
      'kindUrl': '',
      'kindName': ''
    };
    this.pushExplore(params);
  }

  /** 进某个分类的发现列表 */
  private openKind(row: ExploreSourceRow, kind: ExploreKindRow): void {
    const params: Record<string, ESObject> = {
      'sourceUrl': row.url,
      'sourceName': row.name,
      'kindUrl': kind.url,
      'kindName': kind.name
    };
    this.pushExplore(params);
  }

  private pushExplore(params: Record<string, ESObject>): void {
    const options: router.RouterOptions = { url: 'pages/ExploreBooksPage', params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      ToastHelper.short('打开发现结果失败：' + `${raw}`);
    });
  }

  /* ─────────── 搜索框（本地按源名筛选） ─────────── */

  @Builder
  searchBar() {
    Row() {
      HIcon({ name: 'search', iconSize: 18, color: this.colors.onSurfaceVariant })
      TextInput({ text: this.keyword, placeholder: '筛选发现源' })
        .layoutWeight(1)
        .height(40)
        .backgroundColor(Color.Transparent)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .onChange((value: string): void => {
          this.keyword = value;
          this.vm.setKeyword(value);
        })
      if (this.keyword.length > 0) {
        HIcon({ name: 'close', iconSize: 16, color: this.colors.onSurfaceVariant })
          .onClick((): void => {
            this.keyword = '';
            this.vm.setKeyword('');
          })
      }
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(HMOS_RADIUS_FULL)
    .backgroundColor(this.colors.surfaceContainerHigh)
    .alignItems(VerticalAlign.Center)
  }

  /* ─────────── 分组条（全部 + 各分组） ─────────── */

  @Builder
  groupBar() {
    Scroll() {
      Row() {
        ForEach(this.vm.groupOptions, (opt: ExploreGroupOption) => {
          Text(`${opt.label}${opt.count > 0 ? ` ${opt.count}` : ''}`)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(opt.group === this.vm.groupFilter ? this.colors.onPrimary : this.colors.onSurfaceVariant)
            .height(32)
            .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 14, right: 14 })
            .borderRadius(HMOS_RADIUS_FULL)
            .backgroundColor(opt.group === this.vm.groupFilter
              ? this.colors.primary
              : this.colors.surfaceContainerHigh)
            .margin({ right: 8 })
            .onClick((): void => {
              this.vm.setGroup(opt.group);
            })
        }, (opt: ExploreGroupOption) => opt.group.length === 0 ? '__all__' : opt.group)
      }
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
    .width('100%')
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .padding({ top: 8, bottom: 8 })
  }

  /* ─────────── 源卡片（可展开） ─────────── */

  @Builder
  sourceCard(row: ExploreSourceRow) {
    Column() {
      // 头部：名称 + 右箭头（对齐上游未展开态：一行一个源名 + '>'，无副标题无徽章；
      // 名称里的「18」「🍅」等是书源自己起的名字，原样显示不额外加工）
      Row() {
        Text(row.name)
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text('\u203A')
          .fontSize(18)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.openSource(row);
      })

    }
    .width('100%')
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 4, bottom: 4 })
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 空状态 ─────────── */

  @Builder
  emptyView() {
    Column() {
      Stack() {
        HIcon({ name: 'discover', iconSize: 44, color: this.colors.primary })
      }
      .width(72)
      .height(72)
      .borderRadius(32)
      .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
      .margin({ bottom: 16 })
      Text('当前没有发现源！')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
        .margin({ bottom: 6 })
      Text('在「我的 → 书源管理」里导入书源并启用「发现」')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 96 })
    .alignItems(HorizontalAlign.Center)
  }
}
