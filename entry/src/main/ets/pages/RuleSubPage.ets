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
import { ReplaceRuleDao, ReplaceRuleRow } from '../data/dao/ReplaceRuleDao';
import { ReplaceRule } from '../core/ReplaceRule';
import { DbProvider } from '../data/db/DbProvider';
import { RuleSubDao } from '../data/dao/RssExtraDaos';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { RssSourceDao } from '../data/dao/RssSourceDao';
import { HttpClient, StrResponse } from '../net/HttpClient';
import { importWithMerge, BookSourceMergeMode, BookSourceMergeResult } from '../backup/BookSourceIO';
import { parseRssSources, RssSourceParseResult } from '../backup/RssSourceIO';
import { RssSource } from '../core/RssSource';
import {
  RuleSub, RULE_SUB_TYPE_BOOK_SOURCE, RULE_SUB_TYPE_RSS_SOURCE,
  RULE_SUB_TYPE_REPLACE_RULE, RULE_SUB_TYPE_AUTO
} from '../core/RuleSub';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_FULL,
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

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
  private bookSourceDao: BookSourceDao | null = null;
  private rssSourceDao: RssSourceDao | null = null;
  /** 正在拉取的规则 id（0 = 空闲） */
  @State private pullingId: number = 0;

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
        this.dao = new RuleSubDao(store);
        this.bookSourceDao = new BookSourceDao(store);
        this.rssSourceDao = new RssSourceDao(store);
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

  /**
   * 拉取该规则订阅并合并入库。
   * 复用「导入远程规则」那条链路：HttpClient 拉文本 → 按 type 分发到书源/订阅源导入。
   * type 语义见 core/RuleSub.ets：0=书源 1=订阅源 2=替换规则 3=自动。
   */
  private async pullRule(r: RuleSub): Promise<void> {
    if (this.pullingId !== 0) {
      return;
    }
    this.pullingId = r.id;
    try {
      const resp: StrResponse = await HttpClient.get(r.url);
      if (!resp.ok) {
        ToastHelper.short(resp.code === 0 ? `拉取失败：${resp.error}` : `HTTP ${resp.code}`);
        return;
      }
      const body: string = resp.body;
      if (body.length === 0) {
        ToastHelper.short('响应内容为空');
        return;
      }

      // type=2：替换规则包。格式与上游一致 —— JSON 数组，元素字段对齐 ReplaceRule
      if (r.type === RULE_SUB_TYPE_REPLACE_RULE) {
        const parsed: ReplaceRule[] = parseReplaceRules(body);
        if (parsed.length === 0) {
          ToastHelper.short('没有解析到替换规则（期望 JSON 数组，字段见替换净化页）');
          return;
        }
        const store: relationalStore.RdbStore = await DbProvider.awaitStore();
        const ruleDao: ReplaceRuleDao = new ReplaceRuleDao(store);
        let added: number = 0;
        for (let i = 0; i < parsed.length; i++) {
          const rule: ReplaceRule = parsed[i];
          if (rule.name.length === 0 || rule.pattern.length === 0) {
            continue;
          }
          // 导入的规则一律当新规则（id=0 走自增），避免覆盖本机同 id 的规则
          await ruleDao.insert(toReplaceRuleRow(rule));
          added++;
        }
        if (this.dao !== null) {
          await this.dao.markUpdated(r.id, Date.now());
          await this.load();
        }
        ToastHelper.short(`已导入替换规则 ${added} 条`);
        return;
      }

      // 自动判定：书源 JSON 顶层有 sourceUrl 字段，订阅源有 rss/ruleArticles 特征
      let asBookSource: boolean = r.type === RULE_SUB_TYPE_BOOK_SOURCE;
      let asRss: boolean = r.type === RULE_SUB_TYPE_RSS_SOURCE;
      if (r.type === RULE_SUB_TYPE_AUTO) {
        const probe: string = body.length > 200000 ? body.substring(0, 200000) : body;
        const hasBook: boolean = probe.indexOf('"bookSourceUrl"') >= 0
          || probe.indexOf('"ruleSearch"') >= 0;
        const hasRss: boolean = probe.indexOf('"ruleArticles"') >= 0
          || probe.indexOf('"sourceName"') >= 0;
        asRss = hasRss && !hasBook;
        asBookSource = hasBook || (!hasRss && !hasBook);
      }

      let summary: string = '';
      if (asBookSource && this.bookSourceDao !== null) {
        const result: BookSourceMergeResult =
          await importWithMerge(this.bookSourceDao, body, BookSourceMergeMode.OVERWRITE);
        summary = `书源 新增 ${result.inserted} / 覆盖 ${result.updated} / 跳过 ${result.skipped}`;
      } else if (asRss && this.rssSourceDao !== null) {
        const parsed: RssSourceParseResult = parseRssSources(body);
        if (parsed.isEmpty()) {
          ToastHelper.short('没有解析到订阅源');
          return;
        }
        let added: number = 0;
        let updated: number = 0;
        for (let i = 0; i < parsed.sources.length; i++) {
          const src: RssSource = parsed.sources[i];
          const exists: boolean = await this.rssSourceDao.has(src.sourceUrl);
          await this.rssSourceDao.insert(src);
          if (exists) {
            updated++;
          } else {
            added++;
          }
        }
        summary = `订阅源 新增 ${added} / 覆盖 ${updated}`;
      } else {
        ToastHelper.short('数据层未就绪');
        return;
      }

      if (this.dao !== null) {
        await this.dao.markUpdated(r.id, Date.now());
        await this.load();
      }
      ToastHelper.short(`已更新：${summary}`);
    } catch (raw) {
      ToastHelper.short(`拉取失败：${raw instanceof Error ? raw.message : String(raw)}`);
    } finally {
      this.pullingId = 0;
    }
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

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showEditor) {
      this.showEditor = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Navigation() {
        Column() {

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
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title('规则订阅', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showEditor) {
        this.editorOverlay()
      } else if (this.deleteId !== 0) {
        this.deleteOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text(` ${this.subs.length}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
      Stack() {
          HIcon({ name: 'add', iconSize: 20,
            color: this.colors.onPrimary })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription('添加规则订阅')
        .onClick((): void => {
          this.openNew();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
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
      if (this.pullingId === 0) {
        this.pullRule(r).catch((e: Error) => {
          ToastHelper.short(`拉取失败：${e.message}`);
        });
      }
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(LongPressGesture().onAction((): void => {
      this.deleteId = r.id;
      this.deleteName = r.name;
    }))
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'gearshape', iconSize: 48, color: this.colors.onSurfaceVariant })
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
            .hoverEffect(HoverEffect.Highlight)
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
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
      }
      .width('90%')
      .constraintSize({ maxWidth: HMOS_DIALOG_MAX_WIDTH })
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
      .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .padding({ left: 12, right: 12 })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.fType === type ? this.colors.primary : this.colors.surfaceContainer)
      .margin({ right: 8 })
      .onClick((): void => {
        this.fType = type;
      })
      .hoverEffect(HoverEffect.Highlight)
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
            .hoverEffect(HoverEffect.Highlight)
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

/**
 * 解析替换规则包。
 *
 * 上游 RuleSub 拉下来的替换规则就是 `ReplaceRule` 的 JSON 数组；也兼容：
 *   · 单个对象（只有一条规则）
 *   · `{ "replaceRules": [...] }` 包裹形态（部分社区规则包这么写）
 * 解析失败的条目直接跳过，不因为一条坏数据整包失败。
 */
function parseReplaceRules(body: string): ReplaceRule[] {
  const out: ReplaceRule[] = [];
  const text: string = body.trim();
  if (text.length === 0) {
    return out;
  }
  let items: string[] = [];
  try {
    if (text.startsWith('[')) {
      const arr: Record<string, ESObject>[] = JSON.parse(text) as Record<string, ESObject>[];
      for (let i = 0; i < arr.length; i++) {
        items.push(JSON.stringify(arr[i]));
      }
    } else {
      const obj: Record<string, ESObject> = JSON.parse(text) as Record<string, ESObject>;
      const wrapped: ESObject = obj.replaceRules;
      if (Array.isArray(wrapped)) {
        const arr = wrapped as Record<string, ESObject>[];
        for (let i = 0; i < arr.length; i++) {
          items.push(JSON.stringify(arr[i]));
        }
      } else {
        items.push(JSON.stringify(obj));
      }
    }
  } catch (e) {
    return out;
  }
  for (let i = 0; i < items.length; i++) {
    const rule: ReplaceRule | null = ReplaceRule.replaceRuleFromJson(items[i]);
    if (rule !== null) {
      out.push(rule);
    }
  }
  return out;
}

/** core/ReplaceRule → DAO 的 ReplaceRuleRow（ArkTS 不支持结构类型，必须逐字段映射） */
function toReplaceRuleRow(src: ReplaceRule): ReplaceRuleRow {
  const row: ReplaceRuleRow = new ReplaceRuleRow();
  row.id = 0;
  row.name = src.name;
  row.group = src.group;
  row.pattern = src.pattern;
  row.replacement = src.replacement;
  row.scope = src.scope;
  row.scopeTitle = src.scopeTitle;
  row.scopeContent = src.scopeContent;
  row.excludeScope = src.excludeScope;
  row.isEnabled = src.isEnabled;
  row.isRegex = src.isRegex;
  row.timeoutMillisecond = src.timeoutMillisecond;
  row.sortOrder = src.sortOrder;
  return row;
}
