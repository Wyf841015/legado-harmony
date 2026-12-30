/**
 * 叙事资料页（书籍详情 → 角色 / 知识 / 事件 / 关系）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3 分支的 AI 增强部分）：
 *   一个页面对齐上游 7 个路由：
 *     MainRouteBookCharacterList / BookCharacterDetail / BookCharacterNetwork
 *     MainRouteBookKnowledgeList / BookKnowledgeDetail
 *     MainRouteBookEventList     / BookEventDetail
 *   上游把它们拆成 7 个 Activity（列表 + 详情各一套），但数据同源（同一本书的叙事资料）、
 *   交互同构（列表 → 点开看详情）。本工程用「一个页面 + 四个 tab + 就地展开」表达，
 *   避免 7 份几乎相同的页面骨架。
 *
 * tab：
 *   角色 — 名称/角色定位/别名/性格/简介 + 展开显示相关事件与关系
 *   知识 — 类型/标题/关键词/内容 + 优先级（设定、物品、地点、势力等）
 *   事件 — 按章节序，含重要度；点开显示正文与时间
 *   关系 — from → to + 关系类型 + 态度
 *
 * 数据来源：① 本页右上「AI 抽取」按钮（ai/BookLoreExtractor 分批喂章节 → 落四张表）；
 * ② 上游 AI 抽取流程写入的同名表。首次进入为空是正常的，点抽取即可。
 *
 * 数据：data/dao/BookLoreDao.ets（本次新建，5 个 DAO）
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { HIcon } from '../ui/HarmonyIcon';
import { common } from '@kit.AbilityKit';
import { ReadBookViewModel } from '../viewmodel/ReadBookViewModel';
import { ProviderProfileDao } from '../data/dao/AiChatDao';
import { AiProvider, AiProviderConfig, AiProviderFactory, ChatRequest, ChatResponse } from '../ai/AiProvider';
import { PromptMessage, ChatRole } from '../ai/PromptBuilder';
import { PREF_AI_CHAT_MODEL } from '../viewmodel/AiChatViewModel';
import { AppPrefs } from '../utils/AppPrefs';
import {
  extractLore, LoreExtractResult, LORE_DEFAULT_MAX_CHAPTERS
} from '../ai/BookLoreExtractor';
import { BookChapter } from '../core/BookChapter';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import {
  CharacterProfileDao, CharacterEventDao, CharacterRelationDao, KnowledgeEntryDao
} from '../data/dao/BookLoreDao';
import {
  BookCharacterProfile, BookCharacterEvent, BookCharacterRelation, BookKnowledgeEntry
} from '../core/BookKnowledge';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L,
  HMOS_FONT_CAPTION_M, HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_S, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD, HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL,
  HMOS_RADIUS_TAG, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** tab 定义 */
class LoreTab {
  key: string = '';
  label: string = '';

  constructor(key: string, label: string) {
    this.key = key;
    this.label = label;
  }
}

const LORE_TABS: LoreTab[] = [
  new LoreTab('character', '角色'),
  new LoreTab('knowledge', '知识'),
  new LoreTab('event', '事件'),
  new LoreTab('relation', '关系')
];

/** 角色定位 → 中文 */
function roleLabel(role: string): string {
  if (role === 'male_lead') {
    return '男主';
  }
  if (role === 'female_lead') {
    return '女主';
  }
  if (role === 'male_supporting') {
    return '男配';
  }
  if (role === 'female_supporting') {
    return '女配';
  }
  if (role === 'minor') {
    return '龙套';
  }
  return role.length > 0 ? role : '未标注';
}

/** JSON 数组字符串 → 字符串数组（失败返回空） */
function jsonList(raw: string): string[] {
  if (raw.length === 0 || raw === '[]') {
    return [];
  }
  try {
    const arr: ESObject[] = JSON.parse(raw) as ESObject[];
    const out: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      const v: ESObject = arr[i];
      if (typeof v === 'string') {
        out.push(v as string);
      }
    }
    return out;
  } catch (e) {
    return [];
  }
}

/** 知识类型 → 中文（未知类型原样显示） */
function knowledgeTypeLabel(t: string): string {
  const map: string[] = ['setting', 'item', 'place', 'faction', 'concept', 'timeline'];
  const labels: string[] = ['设定', '物品', '地点', '势力', '概念', '时间线'];
  for (let i = 0; i < map.length; i++) {
    if (map[i] === t) {
      return labels[i];
    }
  }
  return t.length > 0 ? t : '其它';
}

class LoreParams {
  bookUrl: string = '';
  bookName: string = '';
  /** 初始 tab：character / knowledge / event / relation */
  tab: string = 'character';
}

@Entry
@Component
struct BookLorePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private bookName: string = '';
  @State private activeTab: string = 'character';
  @State private isLoading: boolean = false;
  @State private loadError: string = '';

  @State private characters: BookCharacterProfile[] = [];
  @State private knowledges: BookKnowledgeEntry[] = [];
  @State private events: BookCharacterEvent[] = [];
  @State private relations: BookCharacterRelation[] = [];

  /** 展开的角色 id（'' = 无） */
  @State private expandedCharacter: string = '';
  /** 该角色的事件与关系 */
  @State private charEvents: BookCharacterEvent[] = [];
  @State private charRelations: BookCharacterRelation[] = [];
  /** 展开的知识/事件 id */
  @State private expandedKnowledge: string = '';
  @State private expandedEvent: string = '';

  private charDao: CharacterProfileDao | null = null;
  private eventDao: CharacterEventDao | null = null;
  private relationDao: CharacterRelationDao | null = null;
  private knowledgeDao: KnowledgeEntryDao | null = null;
  /** characterId → 姓名（关系网显示用） */
  @State private nameOf: Map<string, string> = new Map();

  /** 首次显示紧跟 aboutToAppear，跳过一次，避免开页查两遍库 */
  private firstShowHandled: boolean = false;

  /**
   * 从子页返回时刷新。本页是 @Entry 页面，这个钩子由框架调用;
   * 缺了它就是「在子页改完数据，返回看到的还是旧列表」。
   * 这里调用的方法与 aboutToAppear 里是同一个，行为一致。
   */
  onPageShow(): void {
    if (!this.firstShowHandled) {
      this.firstShowHandled = true;
      return;
    }
    this.loadAll();
  }

  aboutToAppear(): void {
    const params = router.getParams() as LoreParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.bookName = params.bookName !== undefined ? params.bookName : '';
      this.activeTab = params.tab !== undefined && params.tab.length > 0 ? params.tab : 'character';
    }
    if (this.bookUrl.length === 0) {
      this.loadError = '缺少 bookUrl 参数';
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.charDao = new CharacterProfileDao(store);
      this.eventDao = new CharacterEventDao(store);
      this.relationDao = new CharacterRelationDao(store);
      this.knowledgeDao = new KnowledgeEntryDao(store);
      return this.loadAll();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async loadAll(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      if (this.charDao !== null) {
        this.characters = await this.charDao.byBook(this.bookUrl, false);
        const m = new Map<string, string>();
        for (let i = 0; i < this.characters.length; i++) {
          m.set(this.characters[i].id, this.characters[i].name);
        }
        this.nameOf = m;
      }
      if (this.knowledgeDao !== null) {
        this.knowledges = await this.knowledgeDao.byBook(this.bookUrl);
      }
      if (this.eventDao !== null) {
        this.events = await this.eventDao.byBook(this.bookUrl);
      }
      if (this.relationDao !== null) {
        this.relations = await this.relationDao.byBook(this.bookUrl);
      }
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
    } finally {
      this.isLoading = false;
    }
  }

  /** 展开角色：连带加载它的事件与关系 */
  private toggleCharacter(c: BookCharacterProfile): void {
    if (this.expandedCharacter === c.id) {
      this.expandedCharacter = '';
      this.charEvents = [];
      this.charRelations = [];
      return;
    }
    this.expandedCharacter = c.id;
    this.charEvents = [];
    this.charRelations = [];
    if (this.eventDao !== null) {
      this.eventDao.byCharacter(c.id).then((list: BookCharacterEvent[]) => {
        this.charEvents = list;
      }).catch(() => {});
    }
    if (this.relationDao !== null) {
      this.relationDao.byCharacter(c.id).then((list: BookCharacterRelation[]) => {
        this.charRelations = list;
      }).catch(() => {});
    }
  }

  private nameOfId(id: string): string {
    const v: string | undefined = this.nameOf.get(id);
    return v !== undefined ? v : id.substring(0, 8);
  }

  /**
   * 章节后缀文案。
   * 实体里 chapterIndex 是可选的（可空整数列），@Builder 里不能写语句做类型收窄，
   * 所以在这里统一收口，避免渲染层出现 undefined 比较。
   */
  private chapterSuffix(ci: number | undefined): string {
    const v: number = ci !== undefined ? ci : -1;
    return v >= 0 ? ` · 第 ${v + 1} 章` : '';
  }

  /** 当前 tab 的计数 */
  private countOf(key: string): number {
    if (key === 'character') {
      return this.characters.length;
    }
    if (key === 'knowledge') {
      return this.knowledges.length;
    }
    if (key === 'event') {
      return this.events.length;
    }
    return this.relations.length;
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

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

        if (this.extractMsg.length > 0) {
          Text(this.extractMsg)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.extractMsg.indexOf('失败') >= 0 ? this.colors.error : this.colors.onSurfaceVariant)
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: 6, bottom: 6 })
        }
        this.tabBar()

        Scroll() {
          Column() {
            if (this.activeTab === 'character') {
              this.characterTab()
            } else if (this.activeTab === 'knowledge') {
              this.knowledgeTab()
            } else if (this.activeTab === 'event') {
              this.eventTab()
            } else {
              this.relationTab()
            }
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
    .title(this.navTitle, {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  /** 顶栏的 AI 抽取按钮（抽取中显示转圈，抽完显示结果摘要） */
  @Builder
  extractButton() {
    Row() {
      if (this.extracting) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(this.colors.primary)
      } else {
        Text('AI 抽取')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
      }
    }
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .borderRadius(HMOS_RADIUS_TAG)
    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
    .enabled(!this.extracting)
    .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
    .onClick((): void => {
      this.runExtract();
    })
  }

  /**
   * 标题栏（含副标题）。
   *
   * 原为自绘顶栏里的 Column{主标题 + 副标题}。自绘顶栏拿不到系统返回手势与标题动效，
   * 且 `.systemMaterial()` 挂普通 Row 不生效（`Material inactive: out of scope`）。
   * Navigation 的 .title() 接受 CustomBuilder，副标题原样保留、信息不丢。
   */
  @Builder
  navTitle() {
    Column() {
      Text('叙事资料')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .width('100%')
      if (this.bookName.length > 0) {
        Text(this.bookName)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 4 }) {
      this.extractButton()
      Stack() {
        if (this.isLoading) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.colors.primary)
        } else {
          HIcon({ name: 'refresh', iconSize: 22, color: this.colors.onSurface })
        }
      }
      .width(CIRCLE_BTN_SIZE)
      .height(CIRCLE_BTN_SIZE)
      .borderRadius(CIRCLE_BTN_SIZE / 2)
      .accessibilityDescription('刷新')
        .onClick((): void => {
          this.loadAll().then((): void => {
            ToastHelper.short('已刷新');
          }).catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  tabBar() {
    Row() {
      ForEach(LORE_TABS, (t: LoreTab) => {
        Column() {
          Text(`${t.label} ${this.countOf(t.key)}`)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.activeTab === t.key ? this.colors.primary : this.colors.onSurfaceVariant)
            .height(32)
          Divider()
            .strokeWidth(2)
            .color(this.activeTab === t.key ? this.colors.primary : Color.Transparent)
            .width(24)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
        .responseRegion({ x: 0, y: -5, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .onClick((): void => {
          this.activeTab = t.key;
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (t: LoreTab) => t.key)
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 4 })
    .backgroundColor(this.colors.surface)
  }

  /* ─────────── 角色 ─────────── */

  @Builder
  characterTab() {
    if (this.characters.length === 0) {
      this.emptyView('没有角色资料\n点右上「AI 抽取」，用已配置的模型从正文里抽取')
    } else {
      ForEach(this.characters, (c: BookCharacterProfile) => {
        Column() {
          Row() {
            Column() {
              Text(c.name.length > 0 ? c.name : '(未命名)')
                .fontSize(HMOS_FONT_BODY_L)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.colors.onSurface)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Row() {
                Text(roleLabel(c.role))
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.colors.primary)
                  .height(20)
                  .padding({ left: 6, right: 6 })
                  .borderRadius(HMOS_RADIUS_TAG)
                  .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
                if (jsonList(c.aliasesJson).length > 0) {
                  Text(`别名 ${jsonList(c.aliasesJson).length}`)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.colors.onSurfaceVariant)
                    .margin({ left: 6 })
                }
                Blank()
              }
              .width('100%')
              .margin({ top: 4 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Text(this.expandedCharacter === c.id ? '\u02C4' : '\u02C6')
              .fontSize(HMOS_FONT_BODY_L)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ left: 8 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)

          if (c.personality.length > 0) {
            Text(`性格：${c.personality}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 6 })
          }

          // 展开：简介 + 事件 + 关系
          if (this.expandedCharacter === c.id) {
            if (c.summary.length > 0) {
              Text(c.summary)
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .width('100%')
                .margin({ top: 8 })
            }
            if (jsonList(c.aliasesJson).length > 0) {
              Text(`别名：${jsonList(c.aliasesJson).join('、')}`)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ top: 6 })
            }

            if (this.charEvents.length > 0) {
              Text(`相关事件 ${this.charEvents.length}`)
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .width('100%')
                .margin({ top: 12, bottom: 4 })
              ForEach(this.charEvents, (e: BookCharacterEvent) => {
                Text(`· ${e.chapterTitle.length > 0 ? `[${e.chapterTitle}] ` : ''}${e.content}`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .maxLines(3)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                  .margin({ bottom: 4 })
              }, (e: BookCharacterEvent) => e.id)
            }

            if (this.charRelations.length > 0) {
              Text(`关系 ${this.charRelations.length}`)
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .width('100%')
                .margin({ top: 8, bottom: 4 })
              ForEach(this.charRelations, (r: BookCharacterRelation) => {
                Text(`· ${this.nameOfId(r.fromCharacterId)} → ${this.nameOfId(r.toCharacterId)}：`
                  + `${r.relationType}${r.attitude.length > 0 ? `（${r.attitude}）` : ''}`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .margin({ bottom: 4 })
              }, (r: BookCharacterRelation) => r.id)
            }
          }
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
        .onClick((): void => {
          this.toggleCharacter(c);
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (c: BookCharacterProfile) => c.id)
    }
  }

  /* ─────────── 知识 ─────────── */

  @Builder
  knowledgeTab() {
    if (this.knowledges.length === 0) {
      this.emptyView('没有知识条目\n知识条目由 AI 抽取流程写入（设定 / 物品 / 地点 / 势力等）')
    } else {
      ForEach(this.knowledges, (k: BookKnowledgeEntry) => {
        Column() {
          Row() {
            Text(knowledgeTypeLabel(k.type))
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.primary)
              .height(20)
              .padding({ left: 6, right: 6 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
            Text(k.title.length > 0 ? k.title : '(无标题)')
              .fontSize(HMOS_FONT_BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .margin({ left: 8 })
            if (k.priority > 0) {
              Text(`P${k.priority}`)
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.tertiary)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Text(k.content)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(this.expandedKnowledge === k.id ? 20 : 2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 6 })

          if (jsonList(k.keywordsJson).length > 0) {
            Text(`关键词：${jsonList(k.keywordsJson).join('、')}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ top: 4 })
          }
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
        .onClick((): void => {
          this.expandedKnowledge = this.expandedKnowledge === k.id ? '' : k.id;
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (k: BookKnowledgeEntry) => k.id)
    }
  }

  /* ─────────── 事件 ─────────── */

  @Builder
  eventTab() {
    if (this.events.length === 0) {
      this.emptyView('没有角色事件\n事件由 AI 抽取流程写入，按章节序排列')
    } else {
      ForEach(this.events, (e: BookCharacterEvent) => {
        Column() {
          Row() {
            Text(e.chapterTitle.length > 0 ? e.chapterTitle : '（无章节）')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.primary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (e.importance > 0) {
              Row() {
                ForEach([1, 2, 3, 4, 5], (star: number) => {
                  if (star <= e.importance) {
                    HIcon({ name: 'star_fill', iconSize: HMOS_FONT_CAPTION_L, color: this.colors.tertiary })
                  }
                }, (star: number): string => `star-${star}`)
              }
            }
          }
          .width('100%')

          Text(e.content)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .maxLines(this.expandedEvent === e.id ? 20 : 3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 6 })

          Row() {
            if (e.eventTimeText.length > 0) {
              Text(`时间：${e.eventTimeText}`)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
            }
            Blank()
            Text(this.nameOfId(e.characterId))
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.secondary)
          }
          .width('100%')
          .margin({ top: 6 })
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
        .onClick((): void => {
          this.expandedEvent = this.expandedEvent === e.id ? '' : e.id;
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (e: BookCharacterEvent) => e.id)
    }
  }

  /* ─────────── 关系 ─────────── */

  @Builder
  relationTab() {
    if (this.relations.length === 0) {
      this.emptyView('没有角色关系\n关系由 AI 抽取流程写入（含 relationType / attitude / 依据片段）')
    } else {
      ForEach(this.relations, (r: BookCharacterRelation) => {
        Column() {
          Row() {
            Text(this.nameOfId(r.fromCharacterId))
              .fontSize(HMOS_FONT_BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
            Text(' → ')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurfaceVariant)
            Text(this.nameOfId(r.toCharacterId))
              .fontSize(HMOS_FONT_BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
            Blank()
            Text(r.relationType)
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.primary)
              .height(20)
              .padding({ left: 6, right: 6 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (r.summary.length > 0) {
            Text(r.summary)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 6 })
          }
          if (r.attitude.length > 0) {
            Text(`态度：${r.attitude}${this.chapterSuffix(r.chapterIndex)}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ top: 4 })
          }
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }, (r: BookCharacterRelation) => r.id)
    }
  }

  /* ═══════════ AI 抽取 ═══════════ */

  /** 抽取中 */
  @State private extracting: boolean = false;
  /** 抽取进度/结果文案 */
  @State private extractMsg: string = '';

  /**
   * 跑一次抽取：取前 N 章正文 → 分批问 AI → 落四张表 → 刷新列表。
   *
   * 复用的既有能力：
   *   · ReadBookViewModel.openBook/loadRawContent —— 与阅读页完全同一套规则解析与本地书读取；
   *   · ProviderProfileDao.firstEnabled + PREF_AI_CHAT_MODEL —— 与 AI 对话页同一份服务商与模型配置。
   * 所以这里不重复实现网络/规则/AI 协议，只做编排。
   */
  private async runExtract(): Promise<void> {
    if (this.extracting || this.bookUrl.length === 0) {
      return;
    }
    this.extracting = true;
    this.extractMsg = '正在准备…';
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const providerDao: ProviderProfileDao = new ProviderProfileDao(store);
      const modelNameForConfig: string = await AppPrefs.getString(
        getContext(this) as common.UIAbilityContext, PREF_AI_CHAT_MODEL, '');
      const cfg: AiProviderConfig | null = await providerDao.resolveForModel(modelNameForConfig);
      if (cfg === null) {
        this.extractMsg = '还没有配置 AI 服务商（我的 → AI 设置 里添加并启用一条）';
        return;
      }
      const ctx = getContext(this) as common.UIAbilityContext;
      const model: string = await AppPrefs.getString(ctx, PREF_AI_CHAT_MODEL, '');
      if (model.length === 0) {
        this.extractMsg = '还没有设置默认模型名（我的 → AI 设置 → 模型）';
        return;
      }

      const vm: ReadBookViewModel = new ReadBookViewModel();
      const opened: boolean = await vm.openBook(this.bookUrl);
      if (!opened) {
        this.extractMsg = `打开书籍失败：${vm.errorText}`;
        return;
      }
      const all: BookChapter[] = vm.chapters;
      if (all.length === 0) {
        this.extractMsg = '这本书没有章节';
        return;
      }
      const chapters: BookChapter[] = all.slice(0, Math.min(LORE_DEFAULT_MAX_CHAPTERS, all.length));

      const provider: AiProvider = AiProviderFactory.create(cfg);
      const aiCaller = async (prompt: string): Promise<string> => {
        const req: ChatRequest = new ChatRequest();
        req.model = cfg.model.length > 0 ? cfg.model : model;
        req.messages = [new PromptMessage(ChatRole.USER, prompt)];
        const resp: ChatResponse = await provider.chat(req);
        return resp.text;
      };
      const fetchChapter = async (chapter: BookChapter): Promise<string> => {
        return await vm.loadRawContent(chapter);
      };

      const result: LoreExtractResult = await extractLore(
        aiCaller, fetchChapter, this.bookUrl, this.bookName, '', chapters,
        (done: number, total: number, message: string): void => {
          this.extractMsg = message;
        });

      // 落库：先插角色（事件/关系依赖角色 id），再知识/事件/关系
      if (this.charDao !== null) {
        for (let i = 0; i < result.characters.length; i++) {
          const existing = await this.charDao.byId(result.characters[i].id);
          if (existing === null) {
            await this.charDao.insert(result.characters[i]);
          }
        }
      }
      if (this.knowledgeDao !== null) {
        for (let i = 0; i < result.knowledge.length; i++) {
          const existing = await this.knowledgeDao.byId(result.knowledge[i].id);
          if (existing === null) {
            await this.knowledgeDao.insert(result.knowledge[i]);
          }
        }
      }
      if (this.eventDao !== null) {
        for (let i = 0; i < result.events.length; i++) {
          await this.eventDao.insert(result.events[i]);
        }
      }
      if (this.relationDao !== null) {
        for (let i = 0; i < result.relations.length; i++) {
          await this.relationDao.insert(result.relations[i]);
        }
      }

      await this.loadAll();
      const head: string = result.error.length > 0 ? `（${result.error}）` : '';
      this.extractMsg = `抽取完成：角色 ${result.characters.length} / 知识 ${result.knowledge.length}`
        + ` / 事件 ${result.events.length} / 关系 ${result.relations.length}${head}`;
      ToastHelper.short(this.extractMsg);
    } catch (raw) {
      this.extractMsg = `抽取失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
    } finally {
      this.extracting = false;
    }
  }

  @Builder
  emptyView(text: string) {
    Column() {
      HIcon({ name: 'circle_inset_filled', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 12 })
      Text(text)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 72 })
    .alignItems(HorizontalAlign.Center)
  }
}
