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
 * 诚实边界：这些表由上游的 AI 抽取流程写入。本工程尚未移植抽取器，
 * 所以首次进入通常是空列表 —— 空态文案直接说明数据来源，而不是给一个点了没反应的「AI 抽取」按钮。
 *
 * 数据：data/dao/BookLoreDao.ets（本次新建，5 个 DAO）
 */
import { HIcon } from '../ui/HarmonyIcon';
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
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG, HMOS_RADIUS_FULL, HMOS_RADIUS_SMALL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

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

  build() {
    Column() {
      this.topBar()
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
  }

  @Builder
  topBar() {
    Row() {
      HIcon({ name: 'back', iconSize: 24, color: $r('app.color.font_primary') })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .accessibilityDescription('返回')
        .onClick((): void => {
          router.back();
        })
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
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 4 })
      Text(this.isLoading ? '…' : '\u21BB')
        .fontSize(18)
        .fontColor(this.colors.onSurfaceVariant)
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .textAlign(TextAlign.Center)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('刷新')
        .onClick((): void => {
          this.loadAll().then((): void => {
            ToastHelper.short('已刷新');
          }).catch((e: Error) => {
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
        .onClick((): void => {
          this.activeTab = t.key;
        })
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
      this.emptyView('没有角色资料\n角色由 AI 抽取流程写入，本工程尚未移植该抽取器')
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
              .fontSize(16)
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
              Text('★'.repeat(Math.min(e.importance, 5)))
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.tertiary)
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

  @Builder
  emptyView(text: string) {
    Column() {
      Text('\u25CE')
        .fontSize(48)
        .fontColor(this.colors.onSurfaceVariant)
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
