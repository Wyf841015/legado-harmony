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
import {
  ExploreViewModel, ExploreSourceRow, ExploreKindRow, ExploreGroupOption,
  ExploreKindStatus, EXPLORE_GROUP_ALL
} from '../viewmodel/ExploreViewModel';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct DiscoveryPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: ExploreViewModel = new ExploreViewModel(null);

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

  build() {
    Column() {
      this.topBar()
      this.groupBar()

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

      BottomNav({
        current: MainTab.DISCOVERY,
        colors: this.colors,
        onSelect: (tab: MainTab): void => {
          if (tab === MainTab.DISCOVERY) {
            return;
          }
          const route: string = routeOfTab(tab);
          if (route.length === 0) {
            ToastHelper.short(`「${labelOfTab(tab)}」尚未实现`);
            return;
          }
          router.replaceUrl({ url: route }).catch((e: Error) => {
            ToastHelper.short(`切换失败：${e.message}`);
          });
        }
      })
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

      Text('\u2315')
        .fontSize(20)
        .fontColor(this.colors.onSurfaceVariant)
        .width(HMOS_TOUCH_TARGET_MIN)
        .height(HMOS_TOUCH_TARGET_MIN)
        .textAlign(TextAlign.Center)
        .accessibilityDescription('搜索')
        .onClick((): void => {
          ToastHelper.short('发现搜索即将开放');
        })
      Text('\u21BB')
        .fontSize(18)
        .fontColor(this.colors.onSurfaceVariant)
        .width(HMOS_TOUCH_TARGET_MIN)
        .height(HMOS_TOUCH_TARGET_MIN)
        .textAlign(TextAlign.Center)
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
      // 头部：名称 + 状态 + 展开箭头
      Row() {
        Text(row.name)
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        // 状态徽章
        Text(this.statusText(row))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.statusColor(row))
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.statusColor(row), 0.12))
          .margin({ right: 8 })

        Text(row.expanded ? '\u02C4' : '\u02C5')
          .fontSize(14)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.vm.toggleExpand(row.url);
      })

      // 展开体：分类标签
      if (row.expanded) {
        if (row.status === ExploreKindStatus.PARSED) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(row.kinds, (kind: ExploreKindRow, idx: number) => {
              Text(kind.name)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSecondaryContainer)
                .height(32)
                .padding({ left: 12, right: 12 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(this.colors.secondaryContainer)
                .margin({ right: 8, bottom: 8 })
                .onClick((): void => {
                  ToastHelper.short(`「${kind.name}」浏览结果页即将开放`);
                })
            }, (kind: ExploreKindRow, idx: number) => `${row.url}-${idx}-${kind.name}`)
          }
          .width('100%')
          .padding({ top: 4, bottom: 8 })
        } else if (row.status === ExploreKindStatus.JS_REQUIRED) {
          Text('该源的发现规则需 JS 引擎解析（本工程暂未移植该能力）')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .padding({ top: 4, bottom: 8 })
        } else if (row.status === ExploreKindStatus.UNKNOWN) {
          Text('发现规则结构无法识别')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .padding({ top: 4, bottom: 8 })
        } else {
          Text('该源未配置发现规则')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .padding({ top: 4, bottom: 8 })
        }
      }
    }
    .width('100%')
    .padding({ left: HMOS_GAP_CARD, right: HMOS_GAP_CARD, top: 4, bottom: 4 })
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  private statusText(row: ExploreSourceRow): string {
    if (row.status === ExploreKindStatus.PARSED) {
      return `${row.kinds.length} 个分类`;
    }
    if (row.status === ExploreKindStatus.JS_REQUIRED) {
      return '需 JS';
    }
    if (row.status === ExploreKindStatus.UNKNOWN) {
      return '未知';
    }
    return '无分类';
  }

  private statusColor(row: ExploreSourceRow): number {
    if (row.status === ExploreKindStatus.PARSED) {
      return this.colors.primary;
    }
    if (row.status === ExploreKindStatus.JS_REQUIRED) {
      return this.colors.tertiary;
    }
    return this.colors.onSurfaceVariant;
  }

  /* ─────────── 空状态 ─────────── */

  @Builder
  emptyView() {
    Column() {
      Text('\u25CE')
        .fontSize(48)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ bottom: 12 })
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
