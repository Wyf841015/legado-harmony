/**
 * 语音设置页 —— 朗读相关设置的统一归口入口。
 *
 * 入口口径（阅读页 / 朗读播放页 / 我的 → 语音设置 均指向本页）：
 *   · 顶栏「引擎」→ 朗读引擎页（HTTP 源 / 云端引擎 / 系统音色 / 试听）
 *   · 顶栏「云引擎」→ 云端引擎音色配置
 *   · 顶栏音乐图标 → TTS 缓存
 *   · 顶栏加号 → 按当前 tab 新建池 / 规则 / 音效预设
 *   · 四 tab：音色池 / BGM / 以角色 / 音效
 *   · 「以角色」tab 收纳多角色朗读的高级设置（识别符号、角色胶囊样式）
 *
 * 四个 tab 都可真正编辑并落到朗读链路：
 *   · 音色池：成员从 read_aloud_voices 选择、启停、默认池；旁白按段轮换
 *   · BGM：从本机导入音频、加入/移出池、启停与音量；朗读时独立音轨循环播放
 *   · 以角色：正则规则（角色名/匹配式/作用域/目标音色/音效预设/启停），
 *     poolKind 固定为 'role'，朗读页按规则生成角色分配并绑定音色
 *   · 音效：音高/语速/混响/金属音/启停的参数编辑，按预设名被角色与规则引用
 *
 * 数据：data/dao/VoiceDao.ets、data/dao/TtsDao.ets。
 */
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import {
  VoicePoolDao, BgmPoolDao, RegexCastRuleDao, VoiceEffectPresetDao
} from '../data/dao/VoiceDao';
import { ReadAloudVoiceDao } from '../data/dao/TtsDao';
import { VoicePool, VoicePoolMember } from '../core/VoicePoolEntities';
import { BgmPool, BgmTrack } from '../core/BgmPoolEntities';
import { RegexCastRule, REGEX_CAST_POOL_ROLE } from '../core/RegexCastRule';
import { VoiceEffectPreset, VOICE_EFFECT_PITCH_MIN, VOICE_EFFECT_PITCH_MAX,
  VOICE_EFFECT_SPEED_MIN, VOICE_EFFECT_SPEED_MAX } from '../core/VoiceEffectPreset';
import { ReadAloudSpeech } from '../core/ReadAloudSpeech';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens,
  switchSelectedColor, switchPointColor, switchStyleFor,
} from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import {
  AppPrefs, PREF_READ_ALOUD_BGM_POOL, PREF_READ_ALOUD_BGM_VOLUME,
  DEFAULT_READ_ALOUD_BGM_VOLUME
} from '../utils/AppPrefs';
import { pickBgmUris, importBgmTracks } from '../playback/BgmPlayer';

const DELETE_SHEET_HEIGHT: number = 660;
const EDITOR_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;
/** 音效预设混响档位（0 = 不加混响；其余为平台 PresetReverb 档位号） */
const REVERB_OPTIONS: number[] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];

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
  tab: string = 'pool';
}

@Entry
@Component
struct VoiceSettingsPage {
  private static readonly CHIP_BGM_NONE: number = 0;
  private static readonly CHIP_BGM_POOL: number = 1;
  private static readonly CHIP_EFFECT_NONE: number = 2;
  private static readonly CHIP_EFFECT_PRESET: number = 3;
  private static readonly CHIP_REVERB: number = 4;

  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  @State private activeTab: string = 'pool';
  @State private isLoading: boolean = false;
  @State private loadError: string = '';

  @State private pools: VoicePool[] = [];
  @State private bgmPools: BgmPool[] = [];
  @State private tracks: BgmTrack[] = [];
  @State private rules: RegexCastRule[] = [];
  @State private effects: VoiceEffectPreset[] = [];
  @State private voices: ReadAloudSpeech[] = [];

  /** 展开的音色池 id（'' = 无）及成员 */
  @State private expandedPool: string = '';
  @State private poolMembers: VoicePoolMember[] = [];
  @State private memberPickerFor: string = '';
  /** 展开的 BGM 池曲目 */
  @State private expandedBgm: string = '';
  @State private bgmTracks: BgmTrack[] = [];
  @State private trackPickerFor: string = '';
  /** 朗读背景音乐池与音量 */
  @State private activeBgmPoolId: string = '';
  @State private bgmVolume: number = DEFAULT_READ_ALOUD_BGM_VOLUME;

  /* 新建 / 编辑弹窗 */
  @State private showEditor: boolean = false;
  @State private editorKind: string = '';
  @State private editingId: string = '';
  @State private fName: string = '';
  @State private fGroup: string = '';
  @State private fPattern: string = '';
  @State private fUseRegex: boolean = true;
  @State private fScope: string = '';
  @State private fExcludeScope: string = '';
  @State private fVoiceId: string = '';
  @State private fVoiceEffect: string = '';
  @State private fPoolLabel: string = '';
  @State private fPitch: number = 1;
  @State private fSpeed: number = 1;
  @State private fReverbPreset: number = 0;
  @State private fMetal: boolean = false;
  @State private fEnabled: boolean = true;

  /* 删除确认 */
  @State private deleteKind: string = '';
  @State private deleteId: string = '';
  @State private deleteName: string = '';

  private poolDao: VoicePoolDao | null = null;
  private bgmDao: BgmPoolDao | null = null;
  private ruleDao: RegexCastRuleDao | null = null;
  private effectDao: VoiceEffectPresetDao | null = null;
  private voiceDao: ReadAloudVoiceDao | null = null;

  private firstShowHandled: boolean = false;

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
      this.voiceDao = new ReadAloudVoiceDao(store);
      return this.loadAll();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
    const ctx: common.Context = getContext(this) as common.Context;
    AppPrefs.getString(ctx, PREF_READ_ALOUD_BGM_POOL, '').then((v: string): void => {
      this.activeBgmPoolId = v;
    }).catch(() => {});
    AppPrefs.getNumber(ctx, PREF_READ_ALOUD_BGM_VOLUME, DEFAULT_READ_ALOUD_BGM_VOLUME)
      .then((v: number): void => {
        this.bgmVolume = v;
      }).catch(() => {});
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
      if (this.voiceDao !== null) {
        this.voices = await this.voiceDao.selectable('');
      }
      if (this.expandedPool.length > 0 && this.poolDao !== null) {
        this.poolMembers = await this.poolDao.membersOf(this.expandedPool);
      }
      if (this.expandedBgm.length > 0 && this.bgmDao !== null) {
        this.bgmTracks = await this.bgmDao.tracksOf(this.expandedBgm);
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

  private voiceLabelOf(voiceId: string): string {
    for (let i = 0; i < this.voices.length; i++) {
      if (this.voices[i].id === voiceId) {
        const label: string = this.voices[i].displayName.trim();
        return label.length > 0 ? label : voiceId;
      }
    }
    return voiceId.length > 0 ? voiceId : '未指定（跟随当前音色）';
  }

  private poolNameOf(poolId: string): string {
    for (let i = 0; i < this.pools.length; i++) {
      if (this.pools[i].id === poolId) {
        return this.pools[i].name;
      }
    }
    return '';
  }

  /* ── 音色池：展开 / 成员编辑 ── */

  private togglePool(p: VoicePool): void {
    if (this.expandedPool === p.id) {
      this.expandedPool = '';
      this.poolMembers = [];
      this.memberPickerFor = '';
      return;
    }
    this.expandedPool = p.id;
    this.poolMembers = [];
    this.memberPickerFor = '';
    if (this.poolDao !== null) {
      this.poolDao.membersOf(p.id).then((list: VoicePoolMember[]) => {
        this.poolMembers = list;
      }).catch(() => {});
    }
  }

  private addPoolMember(poolId: string, voiceId: string): void {
    if (this.poolDao === null) {
      return;
    }
    this.poolDao.addMember(poolId, voiceId).then((): Promise<void> => this.loadAll())
      .catch((e: Error) => ToastHelper.short(`添加失败：${e.message}`));
  }

  private removePoolMember(poolId: string, voiceId: string): void {
    if (this.poolDao === null) {
      return;
    }
    this.poolDao.removeMember(poolId, voiceId).then((): Promise<void> => this.loadAll())
      .catch((e: Error) => ToastHelper.short(`移除失败：${e.message}`));
  }

  private togglePoolMember(poolId: string, m: VoicePoolMember): void {
    if (this.poolDao === null) {
      return;
    }
    this.poolDao.setMemberEnabled(poolId, m.voiceId, !m.enabled)
      .then((): Promise<void> => this.loadAll()).catch(() => {});
  }

  private togglePoolEnabled(p: VoicePool): void {
    if (this.poolDao === null) {
      return;
    }
    this.poolDao.setPoolEnabled(p.id, !p.enabled)
      .then((): Promise<void> => this.loadAll()).catch(() => {});
  }

  private makePoolDefault(p: VoicePool): void {
    if (this.poolDao === null) {
      return;
    }
    this.poolDao.setDefault(p.id).then((): Promise<void> => this.loadAll())
      .then((): void => ToastHelper.short('已设为默认音色池'))
      .catch(() => {});
  }

  /* ── BGM：展开 / 曲目导入与关联 ── */

  private toggleBgm(p: BgmPool): void {
    if (this.expandedBgm === p.id) {
      this.expandedBgm = '';
      this.bgmTracks = [];
      this.trackPickerFor = '';
      return;
    }
    this.expandedBgm = p.id;
    this.bgmTracks = [];
    this.trackPickerFor = '';
    if (this.bgmDao !== null) {
      this.bgmDao.tracksOf(p.id).then((list: BgmTrack[]) => {
        this.bgmTracks = list;
      }).catch(() => {});
    }
  }

  private async importTracks(): Promise<void> {
    try {
      const ctx: common.Context = getContext(this) as common.Context;
      const uris: string[] = await pickBgmUris(ctx);
      if (uris.length === 0 || this.bgmDao === null) {
        return;
      }
      ToastHelper.short(`正在导入 ${uris.length} 个音频…`);
      const imported: BgmTrack[] = await importBgmTracks(ctx, uris);
      for (let i = 0; i < imported.length; i++) {
        await this.bgmDao.insertTrack(imported[i]);
      }
      await this.loadAll();
      ToastHelper.short(imported.length > 0 ? `已导入 ${imported.length} 首曲目` : '没有可导入的音频文件');
    } catch (raw) {
      ToastHelper.short('导入失败：' + `${raw}`);
    }
  }

  private addTrackToPool(poolId: string, trackId: string): void {
    if (this.bgmDao === null) {
      return;
    }
    this.bgmDao.addTrackToPool(poolId, trackId).then((): Promise<void> => this.loadAll())
      .catch(() => {});
  }

  private removeTrackFromPool(poolId: string, trackId: string): void {
    if (this.bgmDao === null) {
      return;
    }
    this.bgmDao.removeTrackFromPool(poolId, trackId).then((): Promise<void> => this.loadAll())
      .catch(() => {});
  }

  private toggleTrackEnabled(t: BgmTrack): void {
    if (this.bgmDao === null) {
      return;
    }
    this.bgmDao.setTrackEnabled(t.id, !t.enabled)
      .then((): Promise<void> => this.loadAll()).catch(() => {});
  }

  private setBgmPoolActive(poolId: string): void {
    this.activeBgmPoolId = poolId;
    AppPrefs.setString(getContext(this) as common.Context, PREF_READ_ALOUD_BGM_POOL, poolId)
      .catch(() => {});
  }

  private setBgmVolume(v: number): void {
    this.bgmVolume = v;
    AppPrefs.setNumber(getContext(this) as common.Context, PREF_READ_ALOUD_BGM_VOLUME, v)
      .catch(() => {});
  }

  /* ── 新建 / 编辑弹窗 ── */

  private openEditor(kind: string, id: string): void {
    this.editorKind = kind;
    this.editingId = id;
    this.fName = '';
    this.fGroup = '';
    this.fPattern = '';
    this.fUseRegex = true;
    this.fScope = '';
    this.fExcludeScope = '';
    this.fVoiceId = '';
    this.fVoiceEffect = '';
    this.fPoolLabel = '';
    this.fPitch = 1;
    this.fSpeed = 1;
    this.fReverbPreset = 0;
    this.fMetal = false;
    this.fEnabled = true;

    if (kind === 'cast' && id.length > 0) {
      for (let i = 0; i < this.rules.length; i++) {
        const r: RegexCastRule = this.rules[i];
        if (`${r.id}` === id) {
          this.fName = r.name;
          this.fPattern = r.pattern;
          this.fUseRegex = r.useRegex;
          this.fScope = r.scope;
          this.fExcludeScope = r.excludeScope;
          this.fVoiceId = r.itemId;
          this.fVoiceEffect = r.voiceEffect;
          this.fPoolLabel = this.poolNameOf(r.poolId);
          this.fEnabled = r.enabled;
          break;
        }
      }
    } else if (kind === 'effect' && id.length > 0) {
      for (let i = 0; i < this.effects.length; i++) {
        const e: VoiceEffectPreset = this.effects[i];
        if (e.name === id) {
          this.fName = e.name;
          this.fPitch = e.pitch;
          this.fSpeed = e.speed;
          this.fReverbPreset = e.reverbPreset;
          this.fMetal = e.metal;
          this.fEnabled = e.enabled;
          break;
        }
      }
    } else if (kind === 'pool' && id.length > 0) {
      for (let i = 0; i < this.pools.length; i++) {
        if (this.pools[i].id === id) {
          this.fName = this.pools[i].name;
          this.fGroup = this.pools[i].groupName;
          break;
        }
      }
    } else if (kind === 'bgm' && id.length > 0) {
      for (let i = 0; i < this.bgmPools.length; i++) {
        if (this.bgmPools[i].id === id) {
          this.fName = this.bgmPools[i].name;
          break;
        }
      }
    }
    this.showEditor = true;
  }

  private submit(): void {
    const name: string = this.fName.trim();
    if (name.length === 0) {
      ToastHelper.short('名称不能为空');
      return;
    }
    const now: number = Date.now();
    if (this.editorKind === 'pool' && this.poolDao !== null) {
      const editing: VoicePool | undefined = this.pools.find((p: VoicePool): boolean => p.id === this.editingId);
      const p: VoicePool = editing === undefined ? new VoicePool() : editing;
      p.id = editing === undefined ? `vp_${now}` : p.id;
      p.name = name;
      p.groupName = this.fGroup.trim();
      p.enabled = true;
      p.updatedAt = now;
      if (editing === undefined) {
        p.createdAt = now;
      }
      this.poolDao.insertPool(p).then((): Promise<void> => this.loadAll()).then((): void => {
        this.closeEditor();
        ToastHelper.short(editing === undefined ? '已新建音色池' : '已更新音色池');
      }).catch((e: Error) => ToastHelper.short(`保存失败：${e.message}`));
    } else if (this.editorKind === 'bgm' && this.bgmDao !== null) {
      const editing: BgmPool | undefined = this.bgmPools.find((p: BgmPool): boolean => p.id === this.editingId);
      const p: BgmPool = editing === undefined ? new BgmPool() : editing;
      p.id = editing === undefined ? `bp_${now}` : p.id;
      p.name = name;
      p.enabled = true;
      p.updatedAt = now;
      if (editing === undefined) {
        p.createdAt = now;
      }
      this.bgmDao.insertPool(p).then((): Promise<void> => this.loadAll()).then((): void => {
        this.closeEditor();
        ToastHelper.short(editing === undefined ? '已新建 BGM 池' : '已更新 BGM 池');
      }).catch((e: Error) => ToastHelper.short(`保存失败：${e.message}`));
    } else if (this.editorKind === 'cast' && this.ruleDao !== null) {
      if (this.fPattern.trim().length === 0) {
        ToastHelper.short('匹配式不能为空');
        return;
      }
      const r = new RegexCastRule();
      r.id = this.editingId.length > 0 ? parseInt(this.editingId) : now;
      r.name = name;
      r.pattern = this.fPattern.trim();
      r.useRegex = this.fUseRegex;
      // 关键：朗读页只认 'role'；'voice' 会让规则被跳过（历史缺陷）
      r.poolKind = REGEX_CAST_POOL_ROLE;
      r.poolId = this.fPoolLabel.length > 0
        ? this.pools.find((p: VoicePool): boolean => p.name === this.fPoolLabel)?.id ?? '' : '';
      r.itemId = this.fVoiceId;
      r.voiceEffect = this.fVoiceEffect;
      r.scope = this.fScope.trim();
      r.excludeScope = this.fExcludeScope.trim();
      r.enabled = this.fEnabled;
      r.order = this.editingId.length > 0 ? r.order : this.rules.length;
      r.createdAt = now;
      r.updatedAt = now;
      this.ruleDao.insert(r).then((): Promise<void> => this.loadAll()).then((): void => {
        this.closeEditor();
        ToastHelper.short('已保存匹配规则');
      }).catch((e: Error) => ToastHelper.short(`保存失败：${e.message}`));
    } else if (this.editorKind === 'effect' && this.effectDao !== null) {
      const editing: VoiceEffectPreset | undefined = this.effects.find(
        (e: VoiceEffectPreset): boolean => e.name === this.editingId);
      const p = new VoiceEffectPreset();
      p.name = name;
      p.pitch = Math.min(VOICE_EFFECT_PITCH_MAX, Math.max(VOICE_EFFECT_PITCH_MIN, this.fPitch));
      p.speed = Math.min(VOICE_EFFECT_SPEED_MAX, Math.max(VOICE_EFFECT_SPEED_MIN, this.fSpeed));
      p.reverbPreset = this.fReverbPreset;
      p.metal = this.fMetal;
      p.enabled = this.fEnabled;
      p.builtin = editing === undefined ? false : editing.builtin;
      p.order = editing === undefined ? this.effects.length : editing.order;
      p.createdAt = editing === undefined ? now : editing.createdAt;
      p.updatedAt = now;
      const oldName: string = editing === undefined ? '' : editing.name;
      this.effectDao.renameAndSave(oldName, p).then((): Promise<void> => this.loadAll()).then((): void => {
        this.closeEditor();
        ToastHelper.short(editing === undefined ? '已新建音效预设' : '已更新音效预设');
      }).catch((e: Error) => ToastHelper.short(`保存失败：${e.message}`));
    }
  }

  private closeEditor(): void {
    this.showEditor = false;
    this.editorKind = '';
    this.editingId = '';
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
    } else if (kind === 'track' && this.bgmDao !== null) {
      op = this.bgmDao.deleteTrack(id);
    } else if (kind === 'cast' && this.ruleDao !== null) {
      op = this.ruleDao.deleteById(parseInt(id));
    } else if (kind === 'effect' && this.effectDao !== null) {
      op = this.effectDao.deleteBuiltinFalse(id);
    }
    if (op === null) {
      return;
    }
    if (kind === 'bgm' && this.activeBgmPoolId === id) {
      this.setBgmPoolActive('');
    }
    op.then((): Promise<void> => this.loadAll()).then((): void => {
      ToastHelper.short('已删除');
    }).catch((e: Error) => ToastHelper.short(`删除失败：${e.message}`));
  }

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

  private editorTitle(): string {
    return this.editingId.length > 0 ? `编辑${this.addLabel().substring(2)}` : this.addLabel();
  }

  onBackPress(): boolean {
    if (this.showEditor) {
      this.closeEditor();
      return true;
    }
    if (this.deleteId.length > 0) {
      this.deleteKind = '';
      this.deleteId = '';
      this.deleteName = '';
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
          title: this.editorTitle(),
          sheetHeight: EDITOR_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.closeEditor();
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
        HIcon({ name: 'add', iconSize: 20, color: this.colors.onPrimary })
      }
      .animation({ duration: 150, curve: Curve.FastOutSlowIn })
      .width(CIRCLE_BTN_SIZE)
      .height(CIRCLE_BTN_SIZE)
      .borderRadius(CIRCLE_BTN_SIZE / 2)
      .backgroundColor(this.colors.primary)
      .accessibilityDescription(this.addLabel())
      .onClick((): void => {
        this.openEditor(this.activeTab, '');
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

  /** 通用行操作按钮（避免重复样式） */
  @Builder
  actionChip(text: string, danger: boolean, onClick: () => void) {
    Text(text)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(danger ? this.colors.error : this.colors.primary)
      .height(28)
      .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .padding({ left: 10, right: 10 })
      .borderRadius(HMOS_RADIUS_TAG)
      .backgroundColor(Md3ColorScheme.withAlpha(danger ? this.colors.error : this.colors.primary, 0.10))
      .onClick(onClick)
      .hoverEffect(HoverEffect.Highlight)
  }

  /** 选中态芯片：selected 不经过 @Builder 形参，直接读 @State，避免按值冻结 */
  @Builder
  choiceChip(text: string, which: number, key: string, onClick: () => void) {
    Text(text)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.chipSelected(which, key) ? this.colors.onSecondaryContainer : this.colors.onSurfaceVariant)
      .height(28)
      .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .padding({ left: 10, right: 10 })
      .borderRadius(HMOS_RADIUS_TAG)
      .backgroundColor(this.chipSelected(which, key) ? this.colors.secondaryContainer : this.colors.surfaceContainerHigh)
      .onClick(onClick)
      .hoverEffect(HoverEffect.Highlight)
  }

  private chipSelected(which: number, key: string): boolean {
    if (which === VoiceSettingsPage.CHIP_BGM_NONE) {
      return this.activeBgmPoolId.length === 0;
    }
    if (which === VoiceSettingsPage.CHIP_BGM_POOL) {
      return this.activeBgmPoolId === key;
    }
    if (which === VoiceSettingsPage.CHIP_EFFECT_NONE) {
      return this.fVoiceEffect.length === 0;
    }
    if (which === VoiceSettingsPage.CHIP_EFFECT_PRESET) {
      return this.fVoiceEffect === key;
    }
    if (which === VoiceSettingsPage.CHIP_REVERB) {
      return this.fReverbPreset === Number(key);
    }
    return false;
  }

  /* ─────────── 音色池 ─────────── */

  @Builder
  poolTab() {
    if (this.pools.length === 0) {
      this.emptyView('还没有音色池\n音色池把多个音色打包成一组，旁白朗读时按段轮换使用')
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
                if (!p.enabled) {
                  Text('已停用')
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.colors.onSurfaceVariant)
                    .height(20)
                    .padding({ left: 6, right: 6 })
                    .borderRadius(HMOS_RADIUS_TAG)
                    .backgroundColor(this.colors.surfaceContainerHigh)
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
            Row({ space: 8 }) {
              this.actionChip('添加成员', false, (): void => {
                this.memberPickerFor = this.memberPickerFor.length > 0 ? '' : p.id;
              })
              this.actionChip(p.isDefault ? '默认池' : '设为默认', false, (): void => {
                this.makePoolDefault(p);
              })
              this.actionChip(p.enabled ? '停用' : '启用', false, (): void => {
                this.togglePoolEnabled(p);
              })
              this.actionChip('编辑', false, (): void => {
                this.openEditor('pool', p.id);
              })
              this.actionChip('删除', true, (): void => {
                this.confirmDelete('pool', p.id, p.name);
              })
            }
            .width('100%')
            .margin({ top: 8 })

            if (this.memberPickerFor === p.id) {
              Column() {
                Text('从可用音色中添加成员')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.primary)
                  .width('100%')
                  .margin({ bottom: 4 })
                if (this.voices.length === 0) {
                  Text('还没有可用音色，请先在「引擎」或「云引擎」里配置')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .width('100%')
                } else {
                  ForEach(this.voices, (v: ReadAloudSpeech) => {
                    Row() {
                      Text(v.displayName)
                        .fontSize(HMOS_FONT_CAPTION_M)
                        .fontColor(this.colors.onSurface)
                        .layoutWeight(1)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text('添加')
                        .fontSize(HMOS_FONT_CAPTION_M)
                        .fontColor(this.colors.primary)
                        .padding({ left: 10, right: 6 })
                        .onClick((): void => {
                          this.addPoolMember(p.id, v.id);
                        })
                    }
                    .width('100%')
                    .constraintSize({ minHeight: 32 })
                  }, (v: ReadAloudSpeech) => v.id)
                }
              }
              .width('100%')
              .padding(8)
              .margin({ top: 6 })
              .borderRadius(HMOS_RADIUS_BUTTON)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.06))
            }

            if (this.poolMembers.length === 0) {
              Text('这个池还没有成员音色')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ top: 8 })
            } else {
              Text(`成员 ${this.poolMembers.length}（旁白按段轮换）`)
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .width('100%')
                .margin({ top: 8, bottom: 4 })
              ForEach(this.poolMembers, (m: VoicePoolMember) => {
                Row() {
                  Column() {
                    Text(this.voiceLabelOf(m.voiceId))
                      .fontSize(HMOS_FONT_CAPTION_M)
                      .fontColor(m.enabled ? this.colors.onSurface : this.colors.onSurfaceVariant)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(m.voiceId)
                      .fontSize(HMOS_FONT_CAPTION_M)
                      .fontColor(this.colors.onSurfaceVariant)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  this.actionChip(m.enabled ? '停用' : '启用', false, (): void => {
                    this.togglePoolMember(p.id, m);
                  })
                  this.actionChip('移除', true, (): void => {
                    this.removePoolMember(p.id, m.voiceId);
                  })
                }
                .width('100%')
                .margin({ bottom: 4 })
              }, (m: VoicePoolMember) => `${m.voiceId}_${m.enabled ? 1 : 0}`)
            }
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
      }, (p: VoicePool) => `${p.id}_${p.updatedAt}_${p.isDefault ? 1 : 0}`)
    }
  }

  /* ─────────── BGM ─────────── */

  @Builder
  bgmTab() {
    Row() {
      Text('朗读背景音乐：选中一个池后，朗读时循环播放；音量建议低于人声')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .layoutWeight(1)
      this.actionChip('导入音频', false, (): void => {
        this.importTracks();
      })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .margin({ bottom: HMOS_GAP_CARD })

    if (this.bgmPools.length > 0) {
      Text(`朗读 BGM 池（${this.bgmPools.length}）`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 6 })
      Flex({ wrap: FlexWrap.Wrap }) {
        this.choiceChip('不播放', VoiceSettingsPage.CHIP_BGM_NONE, '', (): void => {
          this.setBgmPoolActive('');
        })
        ForEach(this.bgmPools, (p: BgmPool) => {
          this.choiceChip(p.name, VoiceSettingsPage.CHIP_BGM_POOL, p.id, (): void => {
            this.setBgmPoolActive(p.id);
          })
        }, (p: BgmPool) => `${p.id}_${p.updatedAt}_${p.enabled ? 1 : 0}`)
      }
      .width('100%')
      .margin({ bottom: 10 })

      Row() {
        Text(`BGM 音量 ${Math.round(this.bgmVolume * 100)}%`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width(110)
        Slider({ value: this.bgmVolume, min: 0, max: 1, step: 0.05 })
          .layoutWeight(1)
          .onChange((v: number): void => {
            this.setBgmVolume(v);
          })
      }
      .width('100%')
      .margin({ bottom: HMOS_GAP_CARD })
    }

    if (this.bgmPools.length === 0 && this.tracks.length === 0) {
      this.emptyView('还没有 BGM\n点右上「导入音频」选择本机 mp3/wav，再建池关联曲目')
    } else {
      if (this.bgmPools.length > 0) {
        Text(`BGM 池列表（${this.bgmPools.length}）`)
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
              Row({ space: 6 }) {
                this.actionChip('关联曲目', false, (): void => {
                  this.trackPickerFor = this.trackPickerFor.length > 0 ? '' : p.id;
                })
                this.actionChip('编辑', false, (): void => {
                  this.openEditor('bgm', p.id);
                })
                this.actionChip('删除', true, (): void => {
                  this.confirmDelete('bgm', p.id, p.name);
                })
              }
              .width('100%')
              .margin({ top: 8 })

              if (this.trackPickerFor === p.id) {
                Column() {
                  Text('从曲目库关联到本池')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.primary)
                    .width('100%')
                    .margin({ bottom: 4 })
                  if (this.tracks.length === 0) {
                    Text('曲目库为空，先点「导入音频」')
                      .fontSize(HMOS_FONT_CAPTION_M)
                      .fontColor(this.colors.onSurfaceVariant)
                  } else {
                    ForEach(this.tracks, (t: BgmTrack) => {
                      Row() {
                        Text(t.name)
                          .fontSize(HMOS_FONT_CAPTION_M)
                          .fontColor(this.colors.onSurface)
                          .layoutWeight(1)
                        Text(this.bgmTracks.some((x: BgmTrack): boolean => x.id === t.id) ? '已关联' : '加入')
                          .fontSize(HMOS_FONT_CAPTION_M)
                          .fontColor(this.colors.primary)
                          .padding({ left: 8, right: 4 })
                          .onClick((): void => {
                            if (this.bgmTracks.some((x: BgmTrack): boolean => x.id === t.id)) {
                              this.removeTrackFromPool(p.id, t.id);
                            } else {
                              this.addTrackToPool(p.id, t.id);
                            }
                          })
                      }
                      .width('100%')
                      .constraintSize({ minHeight: 32 })
                    }, (t: BgmTrack) => `${t.id}_${t.updatedAt}_${t.enabled ? 1 : 0}`)
                  }
                }
                .width('100%')
                .padding(8)
                .margin({ top: 6 })
                .borderRadius(HMOS_RADIUS_BUTTON)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.06))
              }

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
                }, (t: BgmTrack) => `${t.id}_${t.updatedAt}_${t.enabled ? 1 : 0}`)
              }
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
        }, (p: BgmPool) => `${p.id}_${p.updatedAt}_${p.enabled ? 1 : 0}`)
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
                  .fontColor(t.enabled ? this.colors.onSurface : this.colors.onSurfaceVariant)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(`${durationText(t.durationMs)} · ${t.path}`)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.onSurfaceVariant)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              this.actionChip(t.enabled ? '停用' : '启用', false, (): void => {
                this.toggleTrackEnabled(t);
              })
              this.actionChip('删除', true, (): void => {
                this.confirmDelete('track', t.id, t.name);
              })
            }
            .width('100%')
            .constraintSize({ minHeight: HMOS_TOUCH_TARGET_MIN })
            .alignItems(VerticalAlign.Center)
          }, (t: BgmTrack) => `${t.id}_${t.updatedAt}_${t.enabled ? 1 : 0}`)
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
      this.emptyView('还没有匹配规则\n点右上「+」新建：命中引导语的角色名、匹配式、目标音色')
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
          Text(`音色：${this.voiceLabelOf(r.itemId)}${r.voiceEffect.length > 0 ? ` · 音效：${r.voiceEffect}` : ''}`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
            .width('100%')
            .margin({ top: 4 })
          if (r.scope.length > 0 || r.excludeScope.length > 0) {
            Text(`作用域：${r.scope.length > 0 ? r.scope : '全书'}${r.excludeScope.length > 0 ? ` · 排除：${r.excludeScope}` : ''}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ top: 4 })
          }
          Row({ space: 6 }) {
            Toggle({ type: ToggleType.Switch, isOn: r.enabled })
              .selectedColor(switchSelectedColor(this.colors))
              .switchPointColor(switchPointColor(this.colors))
              .switchStyle(switchStyleFor(this.colors))
              .onChange((v: boolean): void => {
                if (this.ruleDao !== null) {
                  this.ruleDao.setEnabled(r.id, v)
                    .then((): Promise<void> => this.loadAll()).catch(() => {});
                }
              })
            Text(r.enabled ? '已启用' : '已停用')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(r.enabled ? this.colors.primary : this.colors.onSurfaceVariant)
            Blank()
            this.actionChip('编辑', false, (): void => {
              this.openEditor('cast', `${r.id}`);
            })
            this.actionChip('删除', true, (): void => {
              this.confirmDelete('cast', `${r.id}`, r.name);
            })
          }
          .width('100%')
          .margin({ top: 8 })
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }, (r: RegexCastRule) => `${r.id}_${r.updatedAt}`)
    }
  }

  /* ─────────── 音效 ─────────── */

  @Builder
  effectTab() {
    if (this.effects.length === 0) {
      this.emptyView('还没有音效预设\n点右上「+」新建：调整音高、语速、混响与金属音')
    } else {
      ForEach(this.effects, (e: VoiceEffectPreset) => {
        Column() {
          Row() {
            Text(e.name)
              .fontSize(HMOS_FONT_BODY_L)
              .fontWeight(FontWeight.Medium)
              .fontColor(e.enabled ? this.colors.onSurface : this.colors.onSurfaceVariant)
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
            + `${e.metal ? ' · 金属音' : ''}`
            + `${e.enabled ? '' : ' · 已停用'}`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .margin({ top: 4 })
          Row({ space: 6 }) {
            this.actionChip('编辑', false, (): void => {
              this.openEditor('effect', e.name);
            })
            if (!e.builtin) {
              this.actionChip('删除', true, (): void => {
                this.confirmDelete('effect', e.name, e.name);
              })
            }
          }
          .margin({ top: 8 })
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }, (e: VoiceEffectPreset) => `${e.name}_${e.updatedAt}`)
    }
  }

  /** 多角色朗读高级设置：只在「以角色」tab 展示 */
  @Builder
  limitsCard() {
    Column() {
      Text('多角色朗读 · 高级设置')
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ bottom: 6 })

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

  /* ─────────── 新建 / 编辑弹窗 ─────────── */

  @Builder
  editorSheetContent() {
    Column() {
      Text(this.editorKind === 'pool' || this.editorKind === 'bgm' ? '名称' : '名称（角色名 / 预设名）')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      TextInput({ text: this.fName, placeholder: '例如：旁白组 / 张三 / 低沉' })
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

      if (this.editorKind === 'pool') {
        Text('分组（可空）')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        TextInput({ text: this.fGroup, placeholder: '例如：男声 / 女声' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .margin({ top: 4 })
          .onChange((v: string): void => {
            this.fGroup = v;
          })
      }

      if (this.editorKind === 'cast') {
        Text('匹配式（引导语/文字）')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        TextInput({ text: this.fPattern, placeholder: '如：张三(说|道|笑道)|「张三」' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .margin({ top: 4, bottom: 8 })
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

        Text('作用域（可空，书名或书源地址子串）')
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

        Text('排除作用域（可空）')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 6 })
        TextInput({ text: this.fExcludeScope, placeholder: '留空 = 不排除' })
          .height(HMOS_TOUCH_TARGET_MIN)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceContainer)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .margin({ top: 4 })
          .onChange((v: string): void => {
            this.fExcludeScope = v;
          })

        Text(`目标音色：${this.voiceLabelOf(this.fVoiceId)}`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .width('100%')
          .margin({ top: 10, bottom: 4 })
        this.voiceChoiceList()

        Text(`变声预设：${this.fVoiceEffect.length > 0 ? this.fVoiceEffect : '不变声'}`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .width('100%')
          .margin({ top: 8, bottom: 4 })
        Flex({ wrap: FlexWrap.Wrap }) {
          this.choiceChip('不变声', VoiceSettingsPage.CHIP_EFFECT_NONE, '', (): void => {
            this.fVoiceEffect = '';
          })
          ForEach(this.effects, (e: VoiceEffectPreset) => {
            this.choiceChip(e.name, VoiceSettingsPage.CHIP_EFFECT_PRESET, e.name, (): void => {
              this.fVoiceEffect = e.name;
            })
          }, (e: VoiceEffectPreset) => e.name)
        }
        .width('100%')
      }

      if (this.editorKind === 'effect') {
        Text(`音高 ${this.fPitch.toFixed(2)}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        Slider({ value: this.fPitch, min: VOICE_EFFECT_PITCH_MIN, max: VOICE_EFFECT_PITCH_MAX, step: 0.05 })
          .width('100%')
          .onChange((v: number): void => {
            this.fPitch = v;
          })
        Text(`语速倍率 ${this.fSpeed.toFixed(2)}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        Slider({ value: this.fSpeed, min: VOICE_EFFECT_SPEED_MIN, max: VOICE_EFFECT_SPEED_MAX, step: 0.05 })
          .width('100%')
          .onChange((v: number): void => {
            this.fSpeed = v;
          })
        Text(`混响档位 ${this.fReverbPreset}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(REVERB_OPTIONS, (v: number) => {
            this.choiceChip(`${v}`, VoiceSettingsPage.CHIP_REVERB, `${v}`, (): void => {
              this.fReverbPreset = v;
            })
          }, (v: number) => `${v}`)
        }
        .width('100%')
        .margin({ top: 4 })
        Row() {
          Text('金属音（机器人/电话感）')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.fMetal })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((v: boolean): void => {
              this.fMetal = v;
            })
        }
        .width('100%')
        .height(HMOS_TOUCH_TARGET_MIN)
        .margin({ top: 6 })
      }

      if (this.editorKind === 'cast' || this.editorKind === 'effect') {
        Row() {
          Text('启用')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.fEnabled })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((v: boolean): void => {
              this.fEnabled = v;
            })
        }
        .width('100%')
        .height(HMOS_TOUCH_TARGET_MIN)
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
            this.closeEditor();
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
    .width('100%')
  }

  @Builder
  voiceChoiceList() {
    Column() {
      if (this.voices.length === 0) {
        Text('还没有可用音色，请先在「引擎」或「云引擎」里配置')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
      } else {
        ForEach(this.voices, (v: ReadAloudSpeech) => {
          Row() {
            Text(v.displayName)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.fVoiceId === v.id ? this.colors.primary : this.colors.onSurface)
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.fVoiceId === v.id) {
              Text('已选')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
            }
          }
          .width('100%')
          .constraintSize({ minHeight: 32 })
          .onClick((): void => {
            this.fVoiceId = v.id;
          })
        }, (v: ReadAloudSpeech) => v.id)
      }
    }
    .width('100%')
    .padding(8)
    .borderRadius(HMOS_RADIUS_BUTTON)
    .backgroundColor(this.colors.surfaceContainer)
  }

  /* ─────────── 删除确认 ─────────── */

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
