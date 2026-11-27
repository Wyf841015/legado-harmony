/**
 * 规则订阅页（订阅 → 规则）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/main/ruleSub/RuleSubActivity.kt（路由 MainRouteRuleSub）
 *   · 列表：名称 / 订阅地址 / 类型标签（书源/RSS/替换规则/自动）/ 自动更新开关 / 最后更新时间
 *   · 新建（名称 + 地址 + 类型）/ 长按删除
 *
 * 说明：本页管理「规则订阅源」（从远程 URL 拉取书源/订阅源/替换规则包），
 * 真正的「拉取并合并」动作依赖各类型对应的导入流程；本页先把订阅清单与开关落地，
 * 拉取按钮在未接线时明确提示，不假装已更新。
 *
 * 数据：data/dao/RssExtraDaos.ets → RuleSubDao（ruleSubs 表）
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { RuleSubDao } from '../data/dao/RssExtraDaos';
import {
  RuleSub, RULE_SUB_TYPE_BOOK_SOURCE, RULE_SUB_TYPE_RSS_SOURCE,
  RULE_SUB_TYPE_REPLACE_RULE, RULE_SUB_TYPE_AUTO
} from '../core/RuleSub';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_FULL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 类型 → 展示名 */
function typeLabel(t: number): string {
  if (t === RULE_SUB_TYPE_BOOK_SOURCE) {
    return '书源';
  }
  if (t === RULE_SUB_TYPE_RSS_SOURCE) {
    return '订阅源';
  }
  if (t === RULE_SUB_TYPE_REPLACE_RULE) {
    return '替换规则';
  }
  if (t === RULE_SUB_TYPE_AUTO) {
    return '自动';
  }
  return '未知';
}

function timeText(ms: number): string {
  if (ms <= 0) {
    return '从未更新';
  }
  const d: Date = new Date(ms);
  const mo: string = d.getMonth() + 1 < 10 ? `0${d.getMonth() + 1}` : `${d.getMonth() + 1}`;
  const da: string = d.getDate() < 10 ? `0${d.getDate()}` : `${d.getDate()}`;
  const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
  const mi: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
  return `${mo}-${da} ${hh}:${mi}`;
}

@Entry
@Component
struct RuleSubPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private subs: RuleSub[] = [];
  @State private isLoading: boolean = false;
  @State private loadError: string = '';

  /* 新建弹窗 */
  @State private showEditor: boolean = false;
  @State private fName: string = '';
  @State private fUrl: string = '';
  @State private fType: number = RULE_SUB_TYPE_AUTO;

  /* 删除确认 */
  @State private deleteId: number = 0;
  @State private deleteName: string = '';

  private dao: RuleSubDao | null = null;

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new RuleSubDao(store);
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
      this.subs = await this.dao.all();
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
      this.subs = [];
    } finally {
      this.isLoading = false;
    }
  }

  private openNew(): void {
    this.fName = '';
    this.fUrl = '';
    this.fType = RULE_SUB_TYPE_AUTO;
    this.showEditor = true;
  }

  private submit(): void {
    if (this.fName.trim().length === 0) {
      ToastHelper.short('名称不能为空');
      return;
    }
    if (!this.fUrl.trim().toLowerCase().startsWith('http')) {
      ToastHelper.short('订阅地址必须以 http 开头');
      return;
    }
    if (this.dao === null) {
      return;
    }
    const r: RuleSub = new RuleSub();
    r.name = this.fName.trim();
    r.url = this.fUrl.trim();
    r.type = this.fType;
    let maxOrder: number = 0;
    for (let i = 0; i < this.subs.length; i++) {
      if (this.subs[i].customOrder > maxOrder) {
        maxOrder = this.subs[i].customOrder;
      }
    }
    r.customOrder = maxOrder + 1;
    r.autoUpdate = true;
    r.update = 0;
    this.dao.insert(r).then(() => {
      return this.load();
    }).then(() => {
      this.showEditor = false;
      ToastHelper.short('已添加规则订阅');
    }).catch((e: Error) => {
      ToastHelper.short(`添加失败：${e.message}`);
    });
  }

  build() {
    Stack() {
      Column() {
        this.topBar()

        Scroll() {
          Column() {
            if (this.subs.length === 0) {
              this.emptyView()
            } else {
              ForEach(this.subs, (r: RuleSub) => {
                this.subCard(r)
              }, (r: RuleSub) => `${r.id}`)
            }
            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD, bottom: HMOS_GAP_SECTION })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)

      if (this.showEditor) {
        this.editorOverlay()
      } else if (this.deleteId !== 0) {
        this.deleteOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  topBar() {
    Row() {
      Text('\u2039')
        .fontSize(22)
        .fontColor(this.colors.onSurface)
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .textAlign(TextAlign.Center)
        .accessibilityDescription('返回')
        .onClick((): void => {
          router.back();
        })
      Text('规则订阅')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .margin({ left: 4 })
      Text(` ${this.subs.length}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
      Blank()
      Text('\uFF0B')
        .fontSize(18)
        .fontColor(this.colors.onPrimary)
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .textAlign(TextAlign.Center)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription('添加规则订阅')
        .onClick((): void => {
          this.openNew();
        })
    }
    .width('100%')
    .height(HMOS_TITLE_BAR_HEIGHT)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.colors.surface)
    .systemMaterial(ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR))
  }

  @Builder
  subCard(r: RuleSub) {
    Column() {
      Row() {
        Text(r.name)
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(typeLabel(r.type))
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(22)
          .padding({ left: 8, right: 8 })
          .borderRadius(HMOS_RADIUS_TAG)
          .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
      }
      .width('100%')

      Text(r.url)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 4 })

      Row() {
        Text(timeText(r.update))
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        Text('自动更新')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ right: 6 })
        Toggle({ type: ToggleType.Switch, isOn: r.autoUpdate })
          .selectedColor(this.colors.primary)
          .onChange((v: boolean): void => {
            if (this.dao === null) {
              return;
            }
            this.dao.setAutoUpdate(r.id, v).then(() => {
              return this.load();
            }).then(() => {
              ToastHelper.short(v ? '已开启自动更新' : '已关闭自动更新');
            }).catch((e: Error) => {
              ToastHelper.short(`操作失败：${e.message}`);
            });
          })
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)
      .margin({ top: 4 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      ToastHelper.short('拉取并合并规则需要选择导入方式，将在后续版本接线');
    })
    .gesture(LongPressGesture().onAction((): void => {
      this.deleteId = r.id;
      this.deleteName = r.name;
    }))
  }

  @Builder
  emptyView() {
    Column() {
      Text('\u2699')
        .fontSize(48)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ bottom: 12 })
      Text('还没有规则订阅\n规则订阅用于从远程地址自动更新书源 / 订阅源 / 替换规则')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 96 })
    .alignItems(HorizontalAlign.Center)
  }

  /* ─────────── 新建弹窗 ─────────── */

  @Builder
  editorOverlay() {
    Column() {
      Column() {
        Text('添加规则订阅')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 12 })

        Text('名称')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        TextInput({ text: this.fName, placeholder: '例如：AOAO 书源合集' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .margin({ top: 4, bottom: 10 })
          .onChange((v: string): void => {
            this.fName = v;
          })

        Text('订阅地址')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        TextInput({ text: this.fUrl, placeholder: 'https://.../sources.json' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .margin({ top: 4, bottom: 10 })
          .onChange((v: string): void => {
            this.fUrl = v;
          })

        Text('类型')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 6 })
        Row() {
          this.typeChip(RULE_SUB_TYPE_AUTO, '自动')
          this.typeChip(RULE_SUB_TYPE_BOOK_SOURCE, '书源')
          this.typeChip(RULE_SUB_TYPE_RSS_SOURCE, '订阅源')
          this.typeChip(RULE_SUB_TYPE_REPLACE_RULE, '替换')
        }
        .width('100%')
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
              this.showEditor = false;
            })
          Text('添加')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .margin({ left: 12 })
            .onClick((): void => {
              this.submit();
            })
        }
        .width('100%')
      }
      .width('90%')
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
  typeChip(type: number, label: string) {
    Text(label)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.fType === type ? this.colors.onPrimary : this.colors.onSurfaceVariant)
      .height(30)
      .padding({ left: 12, right: 12 })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.fType === type ? this.colors.primary : this.colors.surfaceContainer)
      .margin({ right: 8 })
      .onClick((): void => {
        this.fType = type;
      })
  }

  /* ─────────── 删除确认 ─────────── */

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text('删除规则订阅')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定删除「${this.deleteName}」？已导入的规则不受影响。`)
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
              this.deleteId = 0;
              this.deleteName = '';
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
              const id: number = this.deleteId;
              this.deleteId = 0;
              this.deleteName = '';
              if (this.dao === null) {
                return;
              }
              this.dao.deleteById(id).then(() => {
                return this.load();
              }).then(() => {
                ToastHelper.short('已删除');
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
