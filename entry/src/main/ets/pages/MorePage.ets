/**
 * 更多工具页 —— 从设置页「更多」分组原样提级而来，与「主题」「设置」平级。
 *
 * 原设置页 otherSection() 里的 14 个入口全部搬到这里，设置页不再承载这些工具页。
 * 页面结构与取值口径对齐 CustomThemePage：Navigation 标题栏 + AppStorage 色板 + 限宽居中。
 */
import { router } from '@kit.ArkUI';
import { AppListItem as MdListItem } from '../ui/ListItem';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import {
  HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_FONT_TITLE_S
} from '../theme/HmosTokens';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

class MoreItem {
  title: string;
  subtitle: string;
  route: string;
  paramKey: string;
  paramValue: string;

  constructor(title: string, subtitle: string, route: string,
    paramKey: string = '', paramValue: string = '') {
    this.title = title;
    this.subtitle = subtitle;
    this.route = route;
    this.paramKey = paramKey;
    this.paramValue = paramValue;
  }
}

@Entry
@Component
struct MorePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) private winWidth: number = 360;

  private items: MoreItem[] = [
    new MoreItem('AI 设置', '服务商、API Key 与默认模型', 'pages/AiSettingsPage'),
    new MoreItem('网页浏览', '打开任意网页（书源登录 / 规则调试的底座）', 'pages/WebViewPage'),
    new MoreItem('书源管理', '导入 / 校验 / 启停书源', 'pages/BookSourcePage'),
    new MoreItem('缓存管理', '章节缓存总览与清理（支持保护名单）', 'pages/CacheManagePage'),
    new MoreItem('备份与恢复', '本地 / WebDAV 备份与恢复', 'pages/BackupPage'),
    new MoreItem('其它设置', '界面 / 行为 / 数据习惯', 'pages/SettingsOtherPage'),
    new MoreItem('封面', '封面来源与缓存、封面相册', 'pages/SettingsCoverPage'),
    new MoreItem('下载与缓存', '并发数 / 重试 / 仅 Wi-Fi', 'pages/SettingsDownloadPage'),
    new MoreItem('翻译', '翻译接口、目标语言与行为', 'pages/SettingsTranslationPage'),
    new MoreItem('漫画', '翻页方向、裁边、预加载', 'pages/SettingsMangaPage'),
    new MoreItem('气泡', '气泡大小、透明度与反馈', 'pages/SettingsBubblePage'),
    new MoreItem('隐私', '数据保护与网络匿名', 'pages/SettingsPrivatePage'),
    new MoreItem('实验室', '实验性功能与调试开关', 'pages/SettingsLabPage'),
  ];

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
    Navigation() {
      Column() {
        Scroll() {
          Column() {
            Text('工具与调试入口')
              .fontSize(HMOS_FONT_TITLE_S)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .width('100%')
              .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_CARD })

            Column() {
              ForEach(this.items, (item: MoreItem, index: number): void => {
                MdListItem({
                  title: item.title,
                  subtitle: item.subtitle,
                  showArrow: true,
                  showDivider: index < this.items.length - 1,
                  colors: this.colors,
                  onItemClick: (): void => {
                    if (item.paramKey.length > 0) {
                      const p: Record<string, Object> = {};
                      p[item.paramKey] = item.paramValue;
                      router.pushUrl({ url: item.route, params: p });
                    } else {
                      router.pushUrl({ url: item.route });
                    }
                  },
                })
              }, (item: MoreItem): string => item.route)
            }
            .width('100%')
            .borderRadius(HMOS_GAP_CARD)
            .backgroundColor(this.colors.surfaceContainerLow)
            .clip(true)

            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title('更多', {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }
}
