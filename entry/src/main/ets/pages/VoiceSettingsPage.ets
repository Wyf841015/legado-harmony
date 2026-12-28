/**
 * 语音设置页 —— 朗读相关设置的统一归口入口。
 *
 * 入口口径（阅读页 / 朗读播放页 / 我的 → 语音设置 均指向本页）：
 *   · 顶栏「引擎」→ 朗读引擎页（HTTP 源 / 云端引擎 / 系统音色 / 试听）
 *   · 顶栏「云引擎」→ 云端引擎音色配置
 *   · 顶栏音乐图标 → TTS 缓存
 *   · 四 tab：音色池 / BGM / 以角色 / 音效
 *   · 「以角色」tab 收纳多角色朗读的高级设置（识别符号、角色胶囊样式）
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3 的朗读增强部分）：
 *   一个页面对齐上游 5 个路由：
 *     MainRouteVoicePool（音色池）
 *     MainRouteBgmPool（BGM 池）
 *     MainRouteRegexCastRule + MainRouteMultiRoleRule（正则以角色 / 多角色规则，同一套规则表）
 *     MainRouteVoiceEffect（音效预设）
 *   上游拆成 4-5 个 Activity，数据同源（同一组 voice_* / bgm_* / regex_cast_* 表）、
 *   交互同构（列表 + 增删 + 开关）。这里用「一页 + 四 tab」表达。
 *
 * tab：
 *   音色池 — 池列表（名称/分组/默认/启用）+ 展开看成员 + 新建 + 删除
 *   BGM    — 池列表 + 曲目库（名称/时长/音量/启用）
 *   以角色 — 正则规则（名称/匹配式/是否正则/作用域/启停）+ 新建 + 删除
 *   音效   — 预设（音高/语速/混响/金属度/内置标记）
 *
 * 多角色识别符号与角色胶囊样式已落地为独立页，
 * 统一收纳在「以角色」tab 的高级设置卡片里，不做点了没反应的入口。
 *
 * 数据：data/dao/VoiceDao.ets（本次新建，5 个 DAO）
 */
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import {
  VoicePoolDao, BgmPoolDao, RegexCastRuleDao, VoiceEffectPresetDao
} from '../data/dao/VoiceDao';
import { VoicePool, VoicePoolMember } from '../core/VoicePoolEntities';
import { BgmPool, BgmTrack } from '../core/BgmPoolEntities';
import { RegexCastRule } from '../core/RegexCastRule';
import { VoiceEffectPreset } from '../core/VoiceEffectPreset';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG,
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const DELETE_SHEET_HEIGHT: number = 660;
const EDITOR_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

class VoiceTab {
  key: string = '';
  label: string = '';

  constructor(key: string, label: string) {
    this.key = key;
    this.label = label;
  }
}

const VOICE_TABS: VoiceTab[] = [
  new VoiceTab('pool', '音色池'),
  new VoiceTab('bgm', 'BGM'),
  new VoiceTab('cast', '以角色'),
  new VoiceTab('effect', '音效')
];

/** 毫秒 → m:ss */
function durationText(ms: number): string {
  if (ms <= 0) {
    return '—';
  }
  const total: number = Math.floor(ms / 1000);
  const m: number = Math.floor(total / 60);
  const s: number = total % 60;
  return `${m}:${s < 10 ? '0' : ''}${s}`;
}

class VoiceParams {
  /** 初始 tab：pool / bgm / cast / effect */
  tab: string = 'pool';
}

@Entry
@Component
struct VoiceSettingsPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private activeTab: string = 'pool';
  @State private isLoading: boolean = false;
  @State private loadError: string = '';

  @State private pools: VoicePool[] = [];
  @State private bgmPools: BgmPool[] = [];
  @State private tracks: BgmTrack[] = [];
  @State private rules: RegexCastRule[] = [];
  @State private effects: VoiceEffectPreset[] = [];

  /** 展开的音色池 id（'' = 无） */
  @State private expandedPool: string = '';
  @State private poolMembers: VoicePoolMember[] = [];
  /** 展开的 BGM 池曲目 */
  @State private expandedBgm: string = '';
  @State private bgmTracks: BgmTrack[] = [];

  /* 新建弹窗（按 tab 复用同一套输入） */
  @State private showEditor: boolean = false;
  @State private fName: string = '';
  @State private fPattern: string = '';
  @State private fUseRegex: boolean = true;
  @State private fScope: string = '';

  /* 删除确认 */
  @State private deleteKind: string = '';
  @State private deleteId: string = '';
  @State private deleteName: string = '';

  private poolDao: VoicePoolDao | null = null;
  private bgmDao: BgmPoolDao | null = null;
  private ruleDao: RegexCastRuleDao | null = null;
  private effectDao: VoiceEffectPresetDao | null = null;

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
    const params = router.getParams() as VoiceParams;
    if (params !== undefined && params !== null && params.tab !== undefined && params.tab.length > 0) {
      this.activeTab = params.tab;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.poolDao = new VoicePoolDao(store);
      this.bgmDao = new BgmPoolDao(store);
      this.ruleDao = new RegexCastRuleDao(store);
      this.effectDao = new VoiceEffectPresetDao(store);
      return this.loadAll();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async loadAll(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      if (this.poolDao !== null) {
        this.pools = await this.poolDao.allPools();
      }
      if (this.bgmDao !== null) {
        this.bgmPools = await this.bgmDao.allPools();
        this.tracks = await this.bgmDao.allTracks();
      }
      if (this.ruleDao !== null) {
        this.rules = await this.ruleDao.allRules();
      }
      if (this.effectDao !== null) {
        this.effects = await this.effectDao.all();
      }
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
    } finally {
      this.isLoading = false;
    }
  }

  private countOf(key: string): number {
    if (key === 'pool') {
      return this.pools.length;
    }
    if (key === 'bgm') {
      return this.bgmPools.length;
    }
    if (key === 'cast') {
      return this.rules.length;
    }
    return this.effects.length;
  }

  /* ── 音色池展开 ── */

  private togglePool(p: VoicePool): void {
    if (this.expandedPool === p.id) {
      this.expandedPool = '';
      this.poolMembers = [];
      return;
    }
    this.expandedPool = p.id;
    this.poolMembers = [];
    if (this.poolDao !== null) {
      this.poolDao.membersOf(p.id).then((list: VoicePoolMember[]) => {
        this.poolMembers = list;
      }).catch(() => {});
    }
  }

  /* ── BGM 池展开 ── */

  private toggleBgm(p: BgmPool): void {
    if (this.expandedBgm === p.id) {
      this.expandedBgm = '';
      this.bgmTracks = [];
      return;
    }
    this.expandedBgm = p.id;
    this.bgmTracks = [];
    if (this.bgmDao !== null) {
      this.bgmDao.tracksOf(p.id).then((list: BgmTrack[]) => {
        this.bgmTracks = list;
      }).catch(() => {});
    }
  }

  /* ── 新建 ── */

  private openEditor(): void {
    this.fName = '';
    this.fPattern = '';
    this.fUseRegex = true;
    this.fScope = '';
    this.showEditor = true;
  }

  private submit(): void {
    const name: string = this.fName.trim();
    if (name.length === 0) {
      ToastHelper.short('名称不能为空');
      return;
    }
    const now: number = Date.now();
    if (this.activeTab === 'pool' && this.poolDao !== null) {
      const p = new VoicePool();
      p.id = `vp_${now}`;
      p.name = name;
      p.enabled = true;
      p.createdAt = now;
      p.updatedAt = now;
      this.poolDao.insertPool(p).then((): Promise<void> => this.loadAll()).then((): void => {
        this.showEditor = false;
        ToastHelper.short('已新建音色池');
      }).catch((e: Error) => {
        ToastHelper.short(`新建失败：${e.message}`);
      });
    } else if (this.activeTab === 'bgm' && this.bgmDao !== null) {
      const p = new BgmPool();
      p.id = `bp_${now}`;
      p.name = name;
      p.enabled = true;
      p.createdAt = now;
      p.updatedAt = now;
      this.bgmDao.insertPool(p).then((): Promise<void> => this.loadAll()).then((): void => {
        this.showEditor = false;
        ToastHelper.short('已新建 BGM 池');
      }).catch((e: Error) => {
        ToastHelper.short(`新建失败：${e.message}`);
      });
    } else if (this.activeTab === 'cast' && this.ruleDao !== null) {
      if (this.fPattern.trim().length === 0) {
        ToastHelper.short('匹配式不能为空');
        return;
      }
      const r = new RegexCastRule();
      r.id = now;  // RegexCastRule.id 是 INTEGER 主键
      r.name = name;
      r.pattern = this.fPattern.trim();
      r.useRegex = this.fUseRegex;
      r.poolKind = 'voice';
      r.scope = this.fScope.trim();
      r.enabled = true;
      r.order = this.rules.length;
      r.createdAt = now;
      r.updatedAt = now;
      this.ruleDao.insert(r).then((): Promise<void> => this.loadAll()).then((): void => {
        this.showEditor = false;
        ToastHelper.short('已新建匹配规则');
      }).catch((e: Error) => {
        ToastHelper.short(`新建失败：${e.message}`);
      });
    } else if (this.activeTab === 'effect' && this.effectDao !== null) {
      const p = new VoiceEffectPreset();
      p.name = name;
      p.pitch = 1;
      p.speed = 1;
      p.metal = false;
      p.enabled = true;
      p.builtin = false;
      p.order = this.effects.length;
      p.createdAt = now;
      p.updatedAt = now;
      this.effectDao.upsert(p).then((): Promise<void> => this.loadAll()).then((): void => {
        this.showEditor = false;
        ToastHelper.short('已新建音效预设');
      }).catch((e: Error) => {
        ToastHelper.short(`新建失败：${e.message}`);
      });
    }
  }

  private confirmDelete(kind: string, id: string, name: string): void {
    this.deleteKind = kind;
    this.deleteId = id;
    this.deleteName = name;
  }

  private doDelete(): void {
    const kind: string = this.deleteKind;
    const id: string = this.deleteId;
    this.deleteKind = '';
    this.deleteId = '';
    this.deleteName = '';
    let op: Promise<void> | null = null;
    if (kind === 'pool' && this.poolDao !== null) {
      op = this.poolDao.deletePool(id);
    } else if (kind === 'bgm' && this.bgmDao !== null) {
      op = this.bgmDao.deletePool(id);
    } else if (kind === 'cast' && this.ruleDao !== null) {
      // deleteById 接收 number（regex_cast_rules 主键是 INTEGER）
      op = this.ruleDao.deleteById(parseInt(id));
    } else if (kind === 'effect' && this.effectDao !== null) {
      op = this.effectDao.deleteBuiltinFalse(id);
    }
    if (op === null) {
      return;
    }
    op.then((): Promise<void> => this.loadAll()).then((): void => {
      ToastHelper.short('已删除');
    }).catch((e: Error) => {
      ToastHelper.short(`删除失败：${e.message}`);
    });
  }

  /** 新建按钮文案（按 tab 变） */
  private addLabel(): string {
    if (this.activeTab === 'pool') {
      return '新建音色池';
    }
    if (this.activeTab === 'bgm') {
      return '新建 BGM 池';
    }
    if (this.activeTab === 'cast') {
      return '新建匹配规则';
    }
    return '新建音效预设';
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
          this.tabBar()

          Scroll() {
            Column() {
              if (this.activeTab === 'pool') {
                this.poolTab()
              } else if (this.activeTab === 'bgm') {
                this.bgmTab()
              } else if (this.activeTab === 'cast') {
                this.castTab()
              } else {
                this.effectTab()
              }
              if (this.activeTab === 'cast') {
                this.limitsCard()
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
      .title('语音设置', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showEditor) {
        BottomSheet({
          show: true,
          title: this.addLabel(),
          sheetHeight: EDITOR_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showEditor = false;
          },
        }) {
          this.editorSheetContent()
        }
      } else if (this.deleteId.length > 0) {
        BottomSheet({
          show: true,
          title: '删除确认',
          sheetHeight: DELETE_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.deleteKind = '';
            this.deleteId = '';
            this.deleteName = '';
          },
        }) {
          this.deleteSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text('引擎')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(30)
        .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 10, right: 10 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
        .margin({ right: 6 })
        .accessibilityDescription('朗读引擎配置')
        .onClick((): void => {
          router.pushUrl({ url: 'pages/TtsEnginePage' }).catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('云引擎')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(30)
        .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 10, right: 10 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
        .margin({ right: 6 })
        .accessibilityDescription('云 TTS 引擎')
        .onClick((): void => {
          router.pushUrl({ url: 'pages/CloudTtsEnginesPage' }).catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
      Stack() {
        HIcon({ name: 'music', iconSize: 16, color: this.colors.onSurfaceVariant })
      }
      .width(32)
      .height(32)
      .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .margin({ right: 8 })
      .accessibilityDescription('TTS 缓存')
      .onClick((): void => {
        router.pushUrl({ url: 'pages/TtsCachePage' }).catch((e: Error) => {
          ToastHelper.short(`打开失败：${e.message}`);
        });
      })
      .hoverEffect(HoverEffect.Highlight)
      Stack() {
          HIcon({ name: 'add', iconSize: 20,
            color: this.colors.onPrimary })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription(this.addLabel())
        .onClick((): void => {
          this.openEditor();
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
      ForEach(VOICE_TABS, (t: VoiceTab) => {
        Column() {
          Text(`${t.label} ${this.countOf(t.key)}`)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.activeTab === t.key ? this.colors.primary : this.colors.onSurfaceVariant)
            .height(32)
          Divider()
            .strokeWidth(2)
            .color(this.activeTab === t.key ? this.colors.primary : Color.Transparent)
            .width(20)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
        .responseRegion({ x: 0, y: -5, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .onClick((): void => {
          this.activeTab = t.key;
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (t: VoiceTab) => t.key)
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 4 })
    .backgroundColor(this.colors.surface)
  }

  /* ─────────── 音色池 ─────────── */

  @Builder
  poolTab() {
    if (this.pools.length === 0) {
      this.emptyView('还没有音色池\n音色池把多个 TTS 音色打包成一组，朗读时轮换使用')
    } else {
      ForEach(this.pools, (p: VoicePool) => {
        Column() {
          Row() {
            Column() {
              Text(p.name)
                .fontSize(HMOS_FONT_BODY_L)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.colors.onSurface)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Row() {
                if (p.groupName.length > 0) {
                  Text(p.groupName)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.colors.primary)
                    .height(20)
                    .padding({ left: 6, right: 6 })
                    .borderRadius(HMOS_RADIUS_TAG)
                    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
                }
                if (p.isDefault) {
                  Text('默认')
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.colors.tertiary)
                    .height(20)
                    .padding({ left: 6, right: 6 })
                    .borderRadius(HMOS_RADIUS_TAG)
                    .backgroundColor(Md3ColorScheme.withAlpha(this.colors.tertiary, 0.12))
                    .margin({ left: 6 })
                }
                Blank()
              }
              .width('100%')
              .margin({ top: 4 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Text(this.expandedPool === p.id ? '\u02C4' : '\u02C6')
              .fontSize(HMOS_FONT_BODY_L)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ left: 8 })
          }
          .width('100%')

          if (this.expandedPool === p.id) {
            if (this.poolMembers.length === 0) {
              Text('这个池还没有成员音色')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ top: 8 })
            } else {
              Text(`成员 ${this.poolMembers.length}`)
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .width('100%')
                .margin({ top: 8, bottom: 4 })
              ForEach(this.poolMembers, (m: VoicePoolMember) => {
                Text(`· ${m.voiceId}${m.enabled ? '' : '（已禁用）'}`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .margin({ bottom: 2 })
              }, (m: VoicePoolMember) => m.voiceId)
            }
            Text('删除')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.error)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 12, right: 12 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
              .margin({ top: 8 })
              .onClick((): void => {
                this.confirmDelete('pool', p.id, p.name);
              })
              .hoverEffect(HoverEffect.Highlight)
          }
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
        .onClick((): void => {
          this.togglePool(p);
        })
        .hoverEffect(HoverEffect.Highlight)
      }, (p: VoicePool) => p.id)
    }
  }

  /* ─────────── BGM ─────────── */

  @Builder
  bgmTab() {
    if (this.bgmPools.length === 0 && this.tracks.length === 0) {
      this.emptyView('还没有 BGM\nBGM 池用于朗读时按场景播放背景音乐')
    } else {
      if (this.bgmPools.length > 0) {
        Text(`BGM 池（${this.bgmPools.length}）`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ bottom: 6 })
        ForEach(this.bgmPools, (p: BgmPool) => {
          Column() {
            Row() {
              Text(p.name)
                .fontSize(HMOS_FONT_BODY_L)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
              Text(this.expandedBgm === p.id ? '\u02C4' : '\u02C6')
                .fontSize(HMOS_FONT_BODY_L)
                .fontColor(this.colors.onSurfaceVariant)
            }
            .width('100%')
            if (this.expandedBgm === p.id) {
              if (this.bgmTracks.length === 0) {
                Text('这个池还没有曲目')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .width('100%')
                  .margin({ top: 6 })
              } else {
                ForEach(this.bgmTracks, (t: BgmTrack) => {
                  Text(`· ${t.name} · ${durationText(t.durationMs)}`)
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .width('100%')
                    .margin({ top: 4 })
                }, (t: BgmTrack) => t.id)
              }
              Text('删除')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.error)
                .height(28)
                .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .padding({ left: 12, right: 12 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
                .margin({ top: 8 })
                .onClick((): void => {
                  this.confirmDelete('bgm', p.id, p.name);
                })
                .hoverEffect(HoverEffect.Highlight)
            }
          }
          .width('100%')
          .padding(HMOS_GAP_CARD)
          .margin({ bottom: 8 })
          .borderRadius(HMOS_RADIUS_CARD)
          .backgroundColor(this.colors.surfaceContainerLow)
          .onClick((): void => {
            this.toggleBgm(p);
          })
          .hoverEffect(HoverEffect.Highlight)
        }, (p: BgmPool) => p.id)
      }

      if (this.tracks.length > 0) {
        Text(`曲目库（${this.tracks.length}）`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: HMOS_GAP_CARD, bottom: 6 })
        Column() {
          ForEach(this.tracks, (t: BgmTrack) => {
            Row() {
              Column() {
                Text(t.name)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(t.path)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Text(durationText(t.durationMs))
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
            }
            .width('100%')
            .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
            .alignItems(VerticalAlign.Center)
          }, (t: BgmTrack) => t.id)
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }
    }
  }

  /* ─────────── 以角色（正则规则） ─────────── */

  @Builder
  castTab() {
    Column() {
      Text('自动识别角色并按角色切换音色与引擎，无需逐章手动设置。'
        + '需要微调时，再用下面的规则与高级设置。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
        .margin({ bottom: HMOS_GAP_CARD })
    }
    .width('100%')

    if (this.rules.length === 0) {
      this.emptyView('还没有匹配规则\n规则决定「谁说的话用哪个音色」，支持正则与作用域')
    } else {
      ForEach(this.rules, (r: RegexCastRule) => {
        Column() {
          Row() {
            Text(r.name.length > 0 ? r.name : '(未命名)')
              .fontSize(HMOS_FONT_BODY_L)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(r.useRegex ? '正则' : '文本')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.primary)
              .height(20)
              .padding({ left: 6, right: 6 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
          }
          .width('100%')
          Text(r.pattern)
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 6 })
          if (r.scope.length > 0) {
            Text(`作用域：${r.scope}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ top: 4 })
          }
          Row() {
            Text(r.enabled ? '已启用' : '已停用')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(r.enabled ? this.colors.primary : this.colors.onSurfaceVariant)
            Blank()
            Text('删除')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.error)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 12, right: 12 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
              .onClick((): void => {
                this.confirmDelete('cast', `${r.id}`, r.name);
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          .margin({ top: 8 })
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }, (r: RegexCastRule) => `${r.id}`)
    }
  }

  /* ─────────── 音效 ─────────── */

  @Builder
  effectTab() {
    if (this.effects.length === 0) {
      this.emptyView('还没有音效预设\n预设用于调整音高、语速与混响（如「低沉」「孩子气」）')
    } else {
      ForEach(this.effects, (e: VoiceEffectPreset) => {
        Column() {
          Row() {
            Text(e.name)
              .fontSize(HMOS_FONT_BODY_L)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .layoutWeight(1)
            if (e.builtin) {
              Text('内置')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.tertiary)
                .height(20)
                .padding({ left: 6, right: 6 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.tertiary, 0.12))
            }
          }
          .width('100%')
          Text(`音高 ${e.pitch.toFixed(2)} · 语速 ${e.speed.toFixed(2)}`
            + `${e.reverbPreset > 0 ? ` · 混响 ${e.reverbPreset}` : ''}`
            + `${e.metal ? ' · 金属音' : ''}`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 4 })
          if (!e.builtin) {
            Text('删除')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.error)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 12, right: 12 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
              .margin({ top: 8 })
              .onClick((): void => {
                this.confirmDelete('effect', e.name, e.name);
              })
              .hoverEffect(HoverEffect.Highlight)
          }
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }, (e: VoiceEffectPreset) => `${e.name}`)
    }
  }

  /** 多角色朗读高级设置：只在「以角色」tab 展示，避免其它 tab 被无关配置打扰 */
  @Builder
  limitsCard() {
    Column() {
      Text('多角色朗读 · 高级设置')
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 6 })

      // 角色胶囊样式：已实现，直接进
      Row() {
        Column() {
          Text('角色胶囊样式')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .width('100%')
          Text('朗读时正文上方那条「头像 + 角色名 + 音色池」的外观')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
      }
      .width('100%')
      .padding({ top: 4, bottom: 10 })
      .onClick((): void => {
        router.pushUrl({ url: 'pages/CastCapsuleStylePage' }).catch((e: Error) => {
          ToastHelper.short(`打开失败：${e.message}`);
        });
      })
      .hoverEffect(HoverEffect.Highlight)

      Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))

      Row() {
        Column() {
          Text('多角色识别符号')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .width('100%')
          Text('正文里角色名/声音池用哪几个符号包裹（<<张三（男青年）>>）')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
      }
      .width('100%')
      .padding({ top: 10, bottom: 4 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        router.pushUrl({ url: 'pages/MultiRoleRecognitionPage' }).catch((e: Error) => {
          ToastHelper.short(`打开失败：${e.message}`);
        });
      })
      .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  emptyView(text: string) {
    Column() {
      HIcon({ name: 'music', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 12 })
      Text(text)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
    }
    .width('100%')
    .padding({ top: 56 })
    .alignItems(HorizontalAlign.Center)
  }

  /* ─────────── 新建弹窗 ─────────── */
  /* ── editorSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  editorSheetContent() {

        Text('名称')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        TextInput({ text: this.fName, placeholder: '例如：旁白组 / 男声组 / 低沉' })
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

        if (this.activeTab === 'cast') {
          Text('匹配式')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
          TextInput({ text: this.fPattern, placeholder: '如：「张三」说|张三道' })
            .height(HMOS_TOUCH_TARGET_MIN)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .backgroundColor(this.colors.surfaceContainer)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .width('100%')
            .margin({ top: 4, bottom: 10 })
            .onChange((v: string): void => {
              this.fPattern = v;
  })

          Row() {
            Text('按正则解析')
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.onSurface)
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.fUseRegex })
              .selectedColor(switchSelectedColor(this.colors))
              .switchPointColor(switchPointColor(this.colors))
              .switchStyle(switchStyleFor(this.colors))
              .onChange((v: boolean): void => {
                this.fUseRegex = v;
  })
   }
          .width('100%')
          .height(HMOS_TOUCH_TARGET_MIN)

          Text('作用域（可空）')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 6 })
          TextInput({ text: this.fScope, placeholder: '留空 = 全书' })
            .height(HMOS_TOUCH_TARGET_MIN)
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .backgroundColor(this.colors.surfaceContainer)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .width('100%')
            .margin({ top: 4 })
            .onChange((v: string): void => {
              this.fScope = v;
  })
   }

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
          Text('创建')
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
        .margin({ top: 12 })
  }

  /* ─────────── 删除确认 ─────────── */
  /* ── deleteSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  deleteSheetContent() {
    Text(`确定删除「${this.deleteName}」？`)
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
          this.deleteKind = '';
          this.deleteId = '';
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
          this.doDelete();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
  }
}
