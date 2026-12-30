/**
 * 书架标签管理页（B2，功能建议 2026-12-12）
 *
 * 两件事：
 *  1. 标签概览：全库标签（kind + customTag）及每标签书籍数，可搜索、点标签进书架筛选；
 *  2. 批量打标：从书架多选「标签管理」进来时带 bookUrls，在这里给这些书加/去掉标签、清空标签。
 *
 * 存储口径：标签就是 books.customTag（逗号分隔），不新建表、不迁移 DB（见 TagLibDao 注释）。
 * 上游 legado 同样是 customTag 存用户标签、kind 存书源分类，两者在分组规则里一视同仁。
 */
import { router } from '@kit.ArkUI';
import { ToastHelper } from '../ui/ToastHelper';
import { HIconButton } from '../ui/AppTopBar';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import {
  HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_RADIUS_CARD,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_FULL, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN,
  HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_M, HMOS_FONT_TITLE_S
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { GlassScene } from '../theme/ImmersiveMaterialConfig';
import { MaterialPrefs } from '../theme/MaterialPrefs';
import { blurStyleFor } from '../theme/MaterialBlur';
import { TagLibDao, TagStat } from '../data/dao/TagLibDao';
import { AppButton, APP_BTN_MD, APP_BTN_PRIMARY } from '../ui/AppButton';
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct TagManagePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private keyword: string = '';
  @State private tags: TagStat[] = [];
  @State private pickedNames: string[] = [];
  @State private newTag: string = '';
  /** 从书架多选带过来的书（为空 = 只看概览） */
  private targetUrls: string[] = [];

  aboutToAppear(): void {
    const params: Record<string, Object> = router.getParams() as Record<string, Object>;
    if (params !== undefined && params !== null) {
      const raw: Object | undefined = params['bookUrls'];
      if (Array.isArray(raw)) {
        this.targetUrls = (raw as string[]).slice();
      }
    }
    void this.reload();
  }

  /** 底色亮度 < 0.3 视为深色主题（毛玻璃 colorMode 要跟应用主题一致，避免浅底糊住正文） */
  private isDarkScheme(): boolean {
    const c: number = this.colors.surface;
    const r: number = (c >> 16) & 0xFF;
    const g: number = (c >> 8) & 0xFF;
    const b: number = c & 0xFF;
    return (r + g + b) / 3 / 255 < 0.3;
  }

  private async reload(): Promise<void> {
    try {
      const dao: TagLibDao = await TagLibDao.create();
      this.tags = await dao.allTags();
    } catch (e) {
      ToastHelper.short(`读取标签失败：${(e as Error).message}`);
    }
  }

  private filtered(): TagStat[] {
    if (this.keyword.trim().length === 0) {
      return this.tags;
    }
    const kw: string = this.keyword.trim().toLowerCase();
    return this.tags.filter((t: TagStat): boolean => t.name.toLowerCase().indexOf(kw) >= 0);
  }

  private togglePick(name: string): void {
    const i: number = this.pickedNames.indexOf(name);
    if (i >= 0) {
      this.pickedNames.splice(i, 1);
    } else {
      this.pickedNames.push(name);
    }
    this.pickedNames = this.pickedNames.slice(); // 触发刷新
  }

  /** 给目标书批量加标签（一个输入框，逗号分隔可加多个） */
  private async addTagToTargets(): Promise<void> {
    if (this.targetUrls.length === 0) {
      ToastHelper.short('请从书架多选书后点「标签管理」进入');
      return;
    }
    const names: string[] = this.newTag.split(/[,，\n\r]+/)
      .map((x: string): string => x.trim()).filter((x: string): boolean => x.length > 0);
    if (names.length === 0) {
      ToastHelper.short('先输入标签名');
      return;
    }
    try {
      const dao: TagLibDao = await TagLibDao.create();
      let changed: number = 0;
      for (const n of names) {
        changed += await dao.applyTag(this.targetUrls, n, true);
      }
      this.newTag = '';
      await this.reload();
      ToastHelper.short(`已给 ${changed} 本书次加上标签`);
    } catch (e) {
      ToastHelper.short(`打标失败：${(e as Error).message}`);
    }
  }

  /** 去掉选中标签 / 清空目标书的所有自定义标签 */
  private async removeTags(): Promise<void> {
    if (this.targetUrls.length === 0) {
      ToastHelper.short('请从书架多选书后点「标签管理」进入');
      return;
    }
    if (this.pickedNames.length === 0) {
      ToastHelper.short('先选中要去掉的标签');
      return;
    }
    try {
      const dao: TagLibDao = await TagLibDao.create();
      let changed: number = 0;
      for (const name of this.pickedNames) {
        changed += await dao.applyTag(this.targetUrls, name, false);
      }
      this.pickedNames = [];
      await this.reload();
      ToastHelper.short(`已去掉 ${changed} 本书次的标签`);
    } catch (e) {
      ToastHelper.short(`操作失败：${(e as Error).message}`);
    }
  }

  private async clearAllTags(): Promise<void> {
    if (this.targetUrls.length === 0) {
      ToastHelper.short('请从书架多选书后点「标签管理」进入');
      return;
    }
    try {
      const dao: TagLibDao = await TagLibDao.create();
      const changed: number = await dao.clearTags(this.targetUrls);
      await this.reload();
      ToastHelper.short(`已清空 ${changed} 本书的自定义标签`);
    } catch (e) {
      ToastHelper.short(`清空失败：${(e as Error).message}`);
    }
  }

  /** 点标签：设置待筛选标签后返回书架（BookshelfPage 是嵌入组件，不能当路由 push） */
  private openTag(tag: string): void {
    AppStorage.setOrCreate<string>('pendingShelfFilterTag', tag);
    router.back();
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
      // 顶栏
      Row() {
        HIconButton({
          name: 'back',
          iconColor: this.colors.onSurface,
          description: '返回',
          onTap: (): void => { router.back(); }
        })
        Text('标签管理')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontColor(this.colors.onSurface)
          .fontWeight(FontWeight.Medium)
          .margin({ left: 4 })
        Blank()
      }
      .width('100%')
      .padding({ left: 8, right: HMOS_MARGIN_SIDE })
      .height(HMOS_TITLE_BAR_HEIGHT)
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.colors.surface)
      // 自绘 Row 不在 systemMaterial 作用域内，走组件级毛玻璃 + 底色兜底
      .backgroundBlurStyle(blurStyleFor(GlassScene.APP_TOP_BAR, MaterialPrefs.current()), {
        colorMode: this.isDarkScheme() ? ThemeColorMode.DARK : ThemeColorMode.LIGHT,
        scale: 1.0
      })

      Scroll() {
        Column({ space: HMOS_GAP_SECTION }) {
          // 批量打标面板（只有从书架多选进来才有意义）
          if (this.targetUrls.length > 0) {
            Column({ space: 10 }) {
              Text(`已选 ${this.targetUrls.length} 本书`)
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface);
              Row({ space: 8 }) {
                TextInput({ text: this.newTag, placeholder: '输入标签名，逗号可加多个' })
                  .layoutWeight(1)
                  .fontColor(this.colors.onSurface)
                  .placeholderColor(this.colors.onSurfaceVariant)
                  .onChange((v: string): void => { this.newTag = v; })
                AppButton({
                  label: '添加',
                  colors: this.colors,
                  variant: APP_BTN_PRIMARY,
                  sizeTier: APP_BTN_MD,
                  onTap: (): void => { void this.addTagToTargets(); }
                })
              }
              .width('100%');
              Row({ space: 8 }) {
                AppButton({
                  label: '去掉选中',
                  colors: this.colors,
                  variant: APP_BTN_PRIMARY,
                  sizeTier: APP_BTN_MD,
                  onTap: (): void => { void this.removeTags(); }
                })
                AppButton({
                  label: '清空标签',
                  colors: this.colors,
                  variant: APP_BTN_PRIMARY,
                  sizeTier: APP_BTN_MD,
                  onTap: (): void => { void this.clearAllTags(); }
                })
              }
              .width('100%');
            }
            .width('100%')
            .padding(12)
            .borderRadius(HMOS_RADIUS_CARD)
            .backgroundColor(this.colors.surfaceContainerHigh);
          }

          // 搜索
          TextInput({ text: this.keyword, placeholder: '搜索标签' })
            .width('100%')
            .fontColor(this.colors.onSurface)
            .placeholderColor(this.colors.onSurfaceVariant)
            .onChange((v: string): void => { this.keyword = v; });

          // 标签列表（点标签 = 进书架筛选；长按/勾选 = 选中用于去掉）
          Column({ space: 8 }) {
            ForEach(this.filtered(), (t: TagStat) => {
              Row({ space: 10 }) {
                Checkbox({ name: t.name, group: 'tagPick' })
                  .select(this.pickedNames.indexOf(t.name) >= 0)
                  .onChange((v: boolean): void => { this.togglePick(t.name); });
                Text(t.name)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1);
                Text(`${t.count} 本`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant);
                if (t.fromKind) {
                  Text('书源')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .borderRadius(HMOS_RADIUS_FULL)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .backgroundColor(this.colors.surfaceContainerHigh);
                }
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
              .padding({ left: 8, right: 8 })
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(this.colors.surfaceContainerLow)
              .onClick((): void => { this.openTag(t.name); });
            }, (t: TagStat): string => t.name);

            if (this.filtered().length === 0) {
              Text('还没有标签。给书打上自定义标签后，这里就会出现。')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding(24);
            }
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
  }
}
