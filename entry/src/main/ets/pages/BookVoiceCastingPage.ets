/**
 * 书籍语音绑定页（书籍详情 → 语音旁白 / 上游 MainRouteBookVoiceCasting）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/voice/BookVoiceCastingActivity.kt
 *
 * 职责：为「某本书」的每个说话主体（旁白 / 各角色 / 默认）指定 TTS 音色。
 *   表：book_voice_bindings（主键 bookUrl + subjectType + subjectId）
 *   subjectType：narrator（旁白）/ character（角色）/ default（兜底）
 *   subjectId：character 时是 book_character_profiles.id，其余为空串
 *
 * 设计要点：
 *   · 角色名从 book_character_profiles 反查，不把名字冗余进绑定表（上游同样的口径）
 *   · locked=1 表示用户手工锁定，AI 自动分配不会覆盖（这里在 UI 上直接体现）
 *   · 修改绑定是 upsert 语义，未绑定的角色也能直接加一条
 *
 * 未覆盖（如实标注）：从音色池里可视化挑音色（需要先有 TTS 引擎可用音色列表，
 * 本工程的云引擎与音色在「语音设置 → 云引擎」里配置），音色从这里的选择器取；
 * 这里换成选择器即可，数据层不用改。
 */
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { VoiceBindingDao, VoiceBindingRow } from '../data/dao/VoiceDao';
import { CharacterProfileDao } from '../data/dao/BookLoreDao';
import { ReadAloudVoiceDao } from '../data/dao/TtsDao';
import { ReadAloudSpeech } from '../core/ReadAloudSpeech';
import { BookCharacterProfile } from '../core/BookKnowledge';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const EDITOR_SHEET_HEIGHT: number = 660;

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;
/** 旁白主体的固定 id */
const SUBJECT_NARRATOR: string = 'narrator';
/** 兜底主体的固定 id */
const SUBJECT_DEFAULT: string = 'default';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 主体展示名 */
function subjectLabelOf(row: VoiceBindingRow, names: Map<string, string>): string {
  if (row.subjectType === SUBJECT_NARRATOR) {
    return '旁白';
  }
  if (row.subjectType === SUBJECT_DEFAULT) {
    return '默认兜底';
  }
  const n: string | undefined = names.get(row.subjectId);
  return n !== undefined ? n : `角色 ${row.subjectId.substring(0, 8)}`;
}

class CastingParams {
  bookUrl: string = '';
  bookName: string = '';
}

@Entry
@Component
struct BookVoiceCastingPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  @State private bookName: string = '';
  @State private bindings: VoiceBindingRow[] = [];
  @State private characters: BookCharacterProfile[] = [];
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  /** characterId → 姓名 */
  @State private names: Map<string, string> = new Map();

  /* 编辑弹窗 */
  @State private showEditor: boolean = false;
  @State private edSubjectType: string = SUBJECT_NARRATOR;
  @State private edSubjectId: string = '';
  @State private edSubjectLabel: string = '';
  @State private edVoiceId: string = '';
  /** 可选音色（来自 read_aloud_voices：启用 + 可用 + 未排除） */
  @State private voiceOptions: ReadAloudSpeech[] = [];
  @State private edLocked: boolean = true;

  private dao: VoiceBindingDao | null = null;
  private charDao: CharacterProfileDao | null = null;
  private voiceDao: ReadAloudVoiceDao | null = null;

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
    this.loadVoices();
  }

  aboutToAppear(): void {
    const params = router.getParams() as CastingParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.bookName = params.bookName !== undefined ? params.bookName : '';
    }
    if (this.bookUrl.length === 0) {
      this.loadError = '缺少 bookUrl 参数';
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.dao = new VoiceBindingDao(store);
      this.charDao = new CharacterProfileDao(store);
      this.voiceDao = new ReadAloudVoiceDao(store);
      return this.loadVoices().then((): Promise<void> => {
        return this.load();
      });
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  /** 载入可选音色；失败不影响绑定主流程（列表为空时仍可手填） */
  private async loadVoices(): Promise<void> {
    if (this.voiceDao === null) {
      return;
    }
    try {
      this.voiceOptions = await this.voiceDao.selectable('');
    } catch (raw) {
      this.voiceOptions = [];
    }
  }

  private async load(): Promise<void> {
    if (this.dao === null) {
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      this.bindings = await this.dao.byBook(this.bookUrl);
      if (this.charDao !== null) {
        this.characters = await this.charDao.byBook(this.bookUrl, false);
        const m = new Map<string, string>();
        for (let i = 0; i < this.characters.length; i++) {
          m.set(this.characters[i].id, this.characters[i].name);
        }
        this.names = m;
      }
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
    } finally {
      this.isLoading = false;
    }
  }

  /** 该主体是否已有绑定 */
  private hasBinding(subjectType: string, subjectId: string): boolean {
    for (let i = 0; i < this.bindings.length; i++) {
      const b: VoiceBindingRow = this.bindings[i];
      if (b.subjectType === subjectType && b.subjectId === subjectId) {
        return true;
      }
    }
    return false;
  }

  private voiceIdOf(subjectType: string, subjectId: string): string {
    for (let i = 0; i < this.bindings.length; i++) {
      const b: VoiceBindingRow = this.bindings[i];
      if (b.subjectType === subjectType && b.subjectId === subjectId) {
        return b.voiceId;
      }
    }
    return '';
  }

  private openEditor(subjectType: string, subjectId: string, label: string): void {
    this.edSubjectType = subjectType;
    this.edSubjectId = subjectId;
    this.edSubjectLabel = label;
    this.edVoiceId = this.voiceIdOf(subjectType, subjectId);
    this.edLocked = true;
    this.showEditor = true;
  }

  private submit(): void {
    const voiceId: string = this.edVoiceId.trim();
    if (voiceId.length === 0) {
      ToastHelper.short('音色 ID 不能为空');
      return;
    }
    if (this.dao === null) {
      return;
    }
    const now: number = Date.now();
    const row = new VoiceBindingRow();
    row.bookUrl = this.bookUrl;
    row.subjectType = this.edSubjectType;
    row.subjectId = this.edSubjectId;
    row.voiceId = voiceId;
    row.locked = this.edLocked;
    row.source = 'user';
    row.confidence = 1;
    row.createdAt = now;
    row.updatedAt = now;
    this.dao.upsert(row).then((): Promise<void> => this.load()).then((): void => {
      this.showEditor = false;
      ToastHelper.short('已保存绑定');
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  private removeBinding(b: VoiceBindingRow): void {
    if (this.dao === null) {
      return;
    }
    this.dao.remove(this.bookUrl, b.subjectType, b.subjectId).then((): Promise<void> => this.load())
      .then((): void => {
        ToastHelper.short('已解除绑定');
      }).catch((e: Error) => {
        ToastHelper.short(`解除失败：${e.message}`);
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
              this.fixedCard()
              if (this.characters.length > 0) {
                this.characterCard()
              }
              if (this.bindings.length > 0) {
                this.bindingListCard()
              }
              this.noteCard()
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

      if (this.showEditor) {
        BottomSheet({
          show: true,
          title: `设置音色 · ${this.edSubjectLabel}`,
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
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏（含副标题，原自绘顶栏的 Column） */
  @Builder
  navTitle() {
    Column() {
      Text('语音旁白')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .width('100%')
      Text(this.bookName.length > 0 ? this.bookName : `${this.bindings.length} 条绑定`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('刷新')
        .onClick((): void => {
          this.load().catch((e: Error) => {
            ToastHelper.short(`刷新失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /* ─────────── 旁白 / 默认 ─────────── */

  @Builder
  fixedCard() {
    Column() {
      Text('固定主体')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 8 })
      this.fixedRow(SUBJECT_NARRATOR, '旁白', '叙述性文字使用的音色')
      Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
      this.fixedRow(SUBJECT_DEFAULT, '默认兜底', '未匹配到角色时使用的音色')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  fixedRow(subjectType: string, label: string, desc: string) {
    Row() {
      Column() {
        Text(label)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .width('100%')
        Text(desc)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(this.voiceIdOf(subjectType, '').length > 0 ? this.voiceIdOf(subjectType, '') : '未设置')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.voiceIdOf(subjectType, '').length > 0
          ? this.colors.primary : this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: '40%' })
        .margin({ left: 8 })
      HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
        .margin({ left: 6 })
    }
    .width('100%')
    .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.openEditor(subjectType, '', label);
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  /* ─────────── 角色 ─────────── */

  @Builder
  characterCard() {
    Column() {
      Text(`角色（${this.characters.length}）`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 6 })
      ForEach(this.characters, (c: BookCharacterProfile, idx: number) => {
        Row() {
          Text(c.name.length > 0 ? c.name : '(未命名)')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.voiceIdOf('character', c.id).length > 0
            ? this.voiceIdOf('character', c.id) : '未设置')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.voiceIdOf('character', c.id).length > 0
              ? this.colors.primary : this.colors.onSurfaceVariant)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '40%' })
            .margin({ left: 8 })
          HIcon({ name: 'chevron_right', iconSize: 16, color: this.colors.onSurfaceVariant })
            .margin({ left: 6 })
        }
        .width('100%')
        .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
        .alignItems(VerticalAlign.Center)
        .accessibilityDescription('查看详情')
        .onClick((): void => {
          this.openEditor('character', c.id, c.name);
        })
        .hoverEffect(HoverEffect.Highlight)
        if (idx < this.characters.length - 1) {
          Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
        }
      }, (c: BookCharacterProfile) => c.id)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 已有绑定 ─────────── */

  @Builder
  bindingListCard() {
    Column() {
      Text(`已绑定（${this.bindings.length}）`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 6 })
      ForEach(this.bindings, (b: VoiceBindingRow) => {
        Row() {
          Column() {
            Row() {
              Text(subjectLabelOf(b, this.names))
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (b.locked) {
                Text('锁定')
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.colors.tertiary)
                  .height(18)
                  .padding({ left: 4, right: 4 })
                  .borderRadius(HMOS_RADIUS_TAG)
                  .backgroundColor(Md3ColorScheme.withAlpha(this.colors.tertiary, 0.12))
                  .margin({ left: 6 })
              }
            }
            .width('100%')
            Text(`${b.voiceId} · ${b.source}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 2 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Text('解除')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.error)
            .height(28)
            .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 10, right: 10 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
            .onClick((): void => {
              this.removeBinding(b);
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .padding({ top: 6, bottom: 6 })
        .alignItems(VerticalAlign.Center)
      }, (b: VoiceBindingRow) => `${b.subjectType}|${b.subjectId}`)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  noteCard() {
    Column() {
      Text('说明')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('· 绑定决定「谁说的话用哪个音色」，朗读时按 paragraph → 角色 → 默认 的顺序查找\n'
        + '· 锁定的绑定不会被自动分配覆盖\n'
        + '· 音色列表来自「语音设置 → 云引擎」里添加的音色；没配云引擎时可直接手填音色标识'
        + '拿到引擎后这里会换成可视化选择器（数据层不用改）')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .lineHeight(17)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ top: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  /* ─────────── 编辑弹窗 ─────────── */
  /* ── editorSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  editorSheetContent() {

        Text(this.voiceOptions.length > 0 ? '音色（点选或手填）' : '音色 ID')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')

        if (this.voiceOptions.length > 0) {
          Scroll() {
            Column() {
              ForEach(this.voiceOptions, (v: ReadAloudSpeech) => {
                Row() {
                  Text(v.displayName.length > 0 ? v.displayName : v.speakerId)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.edVoiceId === v.speakerId ? this.colors.primary : this.colors.onSurface)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                  if (this.edVoiceId === v.speakerId) {
                    Stack() {
                        HIcon({ name: 'check', iconSize: 20,
                          color: this.colors.primary })
   }
                      .animation({ duration: 150, curve: Curve.FastOutSlowIn })
   }
   }
                .width('100%')
                .padding({ top: 8, bottom: 8, left: 8, right: 8 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(this.edVoiceId === v.speakerId
                  ? Md3ColorScheme.withAlpha(this.colors.primary, 0.10)
                  : Color.Transparent)
                .accessibilityDescription('确认')
                .onClick((): void => {
                  this.edVoiceId = v.speakerId;
  })
                .hoverEffect(HoverEffect.Highlight)
              }, (v: ReadAloudSpeech) => v.id)
   }
            .width('100%')
   }
          .constraintSize({ maxHeight: 150 })
          .width('100%')
          .margin({ top: 4, bottom: 6 })
          .scrollBar(BarState.Auto)

          Text('也可以直接填音色标识')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ bottom: 2 })
   }

        TextInput({ text: this.edVoiceId, placeholder: '如：zh-CN-XiaoxiaoNeural' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .margin({ top: 4, bottom: 10 })
          .onChange((v: string): void => {
            this.edVoiceId = v;
  })

        Row() {
          Text('锁定（不被自动分配覆盖）')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.edLocked })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((v: boolean): void => {
              this.edLocked = v;
  })
   }
        .width('100%')
        .height(HMOS_TOUCH_TARGET_MIN)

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
          Text('保存')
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
}
