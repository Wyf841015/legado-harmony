/**
 * TTS 引擎配置页 —— 只做属性绑定与事件转发。
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/ui/config/readAloud/HttpTTSActivity.kt
 *     → httpTTS 源的增删改（名称 / url 模板 / header / 返回类型 / 语速）
 *   · app/src/main/java/io/legado/app/ui/config/readAloud/CloudTtsEngineActivity.kt
 *     → 云端引擎的增删改（baseUrl / apiKey / model / 音色）
 *   · app/src/main/java/io/legado/app/ui/config/readAloud/ReadAloudEditDialog.kt
 *     → 「测试」按钮：拿一个短句真发一次请求，验证配置能不能出声
 *
 * ⚠️ 本文件里没有业务逻辑：模板校验 / 占位符替换 / 语速换算 / 请求拼接 / 响应解码全在
 *    `readaloud/TtsEngine.ets`（912 行，169 条断言）；配置存取与脱敏在
 *    `playback/TtsEngineStore.ets`。本页只负责「把 @State 收成一份配置」与「把结果摊回界面」，
 *    收拢逻辑都写成普通方法（不叫 build），因此能被 .compiler 真正类型检查。
 *
 * 为什么是页内浮层而不是 CustomDialog：见 docs/UI-layer-verification-limits.md §3.2 ——
 * `@CustomDialog` 必须传 customStyle 才不会被系统白底盖住，而本工程的类型集里没有
 * `CustomDialogController` 声明；P4 的书源页/书架页同样是页内浮层自绘，这里保持一致。
 */

import { TYPO_TITLE_S, TYPO_BODY_L, TYPO_BODY, TYPO_CAPTION } from '../theme/Typography';
import { BottomSheet } from '../ui/BottomSheet';
import { HIcon } from '../ui/HarmonyIcon';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { HMOS_TOUCH_TARGET_MIN, HMOS_FONT_BODY_M } from '../theme/HmosTokens';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import {
  Md3ColorScheme,
  ThemeTokens,
  MD3_RADIUS_MEDIUM,
  MD3_RADIUS_LARGE,
  MD3_RADIUS_FULL,
  MD3_RADIUS_SMALL,
  MD3_TOUCH_TARGET_MIN,
  MD3_STATE_PRESS_OPACITY,
  MD3_ELEVATION_LEVEL1,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { ToastHelper } from '../ui/ToastHelper';
import { SystemTtsEngine, SystemVoiceInfo } from '../readaloud/SystemTtsEngine';
import { LoadingView, LoadingState } from '../ui/LoadingView';
import { SegmentedControl, SegmentChangeEvent } from '../ui/SegmentedControl';
import { NumberStepper, StepperValueEvent } from '../ui/NumberStepper';
import {
  CloudTtsProvider,
  TtsEngineKind,
  TtsResponseFormat,
  TTS_SOURCE_SPEED_DEFAULT,
  TTS_SOURCE_SPEED_MAX,
  TTS_SOURCE_SPEED_MIN,
} from '../readaloud/TtsEngine';
import {
  PlaceholderHint,
  SPEED_MULTIPLIER_MAX,
  SPEED_MULTIPLIER_MIN,
  TtsEngineConfig,
  TtsEngineStore,
  TtsEngineTestResult,
  allCloudProviders,
  allPlaceholders,
  allResponseFormats,
  cloudProviderLabel,
  engineKindLabel,
  responseFormatLabel,
} from '../playback/TtsEngineStore';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { parseAndroidTtsSource } from '../readaloud/AndroidTtsImport';
import { DbProvider } from '../data/db/DbProvider';
import { RegexCastRuleDao, VoicePoolDao } from '../data/dao/VoiceDao';
import { VoicePool } from '../core/VoicePoolEntities';
import { RegexCastRule, REGEX_CAST_POOL_ROLE } from '../core/RegexCastRule';
import { syncConfiguredTtsVoices } from '../playback/VoiceCatalogSync';

const EDITOR_SHEET_HEIGHT: number = 620;
const IMPORT_SHEET_HEIGHT: number = 420;

/** 全局色板缓存键（P4 主题服务写这里） */
const DELETE_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 字号（fp） */
const PAGE_TITLE_FONT_SIZE: number = TYPO_TITLE_S;
const SECTION_FONT_SIZE: number = TYPO_BODY_L;
const ROW_TITLE_FONT_SIZE: number = TYPO_BODY_L;
const BODY_FONT_SIZE: number = TYPO_BODY;
const META_FONT_SIZE: number = TYPO_CAPTION;
const CHIP_FONT_SIZE: number = TYPO_CAPTION;
/** 尺寸（vp） */
const PAGE_PADDING: number = 16;
const HEADER_HEIGHT: number = 56;
const ROW_MIN_HEIGHT: number = 64;
const FIELD_HEIGHT: number = 44;
const TEXTAREA_HEIGHT: number = 84;
const CHIP_RADIUS: number = 999;
const CHIP_PADDING_H: number = 10;
/** 不透明度 */
const SECONDARY_TEXT_OPACITY: number = 0.62;
const DISABLED_OPACITY: number = 0.38;
const SCRIM_OPACITY: number = 0.36;
/** 请求方法候选（与 TtsEngineStore.isKnownMethod 一致） */
const METHOD_LABELS: string[] = ['GET', 'POST', 'PUT', 'DELETE'];
/** 分段控件：两个栏位 */
const TAB_HTTP: number = 0;
const TAB_CLOUD: number = 1;

/** 未显式传入色板时的兜底：优先 AppStorage 全局色板，否则 MD3 亮色基准 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
export struct TtsEnginePage {
  /** 主题色板 */
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();

  /** 当前栏位（0 = HTTP 源 / 1 = 云端引擎） */
  @State private activeTabIndex: number = TAB_HTTP;
  /** 两栏各自的列表 */
  @State private httpEngines: TtsEngineConfig[] = [];
  @State private cloudEngines: TtsEngineConfig[] = [];
  /** 首屏加载 / 错误 */
  @State private loading: boolean = true;
  @State private errorText: string = '';
  @State private noticeText: string = '';

  /* ── 编辑浮层 ── */
  @State private editorVisible: boolean = false;
  /** 正在编辑的 key（空串 = 新建） */
  @State private editingKey: string = '';
  @State private draftKind: TtsEngineKind = TtsEngineKind.HTTP;
  @State private draftName: string = '';
  @State private draftEnabled: boolean = true;
  @State private draftUrlTemplate: string = '';
  @State private draftMethodIndex: number = 0;
  @State private draftHeaderText: string = '';
  @State private draftBodyTemplate: string = '';
  @State private draftContentType: string = '';
  @State private draftFormatIndex: number = 0;
  @State private draftAudioJsonField: string = 'data';
  /** 源级语速 0..80（NumberStepper 是 @Link，必须是 @State） */
  @State private draftSourceSpeed: number = TTS_SOURCE_SPEED_DEFAULT;
  @State private draftProviderIndex: number = 0;
  @State private draftBaseUrl: string = '';
  @State private draftApiKey: string = '';
  @State private draftModel: string = '';
  @State private draftAudioFormat: string = 'mp3';
  @State private draftLanguage: string = 'zh-CN';
  /** 语音列表（逗号分隔文本；解析成数组在 store 里做） */
  @State private draftVoicesText: string = '';
  @State private draftSpeedMin: number = 0.8;
  @State private draftSpeedMax: number = 2.0;
  /** 校验问题（保存/测试时填） */
  @State private problems: string[] = [];
  /** 测试结果 */
  @State private testBusy: boolean = false;
  @State private testOk: boolean = false;
  @State private testText: string = '';

  /* ── Android 原文导入浮层 ── */
  @State private importVisible: boolean = false;
  @State private importText: string = '';
  @State private importError: string = '';

  /* ── 删除确认 ── */
  @State private deleteVisible: boolean = false;
  @State private deleteKey: string = '';
  @State private deleteName: string = '';

  /* ── 系统朗读（鸿蒙 CoreSpeechKit）── */
  /** 系统音色列表（listVoices 结果；空 = 没查到/未加载） */
  @State private systemVoices: SystemVoiceInfo[] = [];
  /** 当前选中的音色编号 */
  @State private systemPerson: number = 13;
  /** 音色列表是否展开 */
  @State private showVoices: boolean = false;
  /** 试听中 */
  @State private systemTesting: boolean = false;
  /** 试听结果文案 */
  @State private systemTestText: string = '';
  /** 正在下载的音色编号（0 = 没有下载任务） */
  @State private downloadingPerson: number = 0;
  /** 下载进度文案 */
  @State private downloadText: string = '';

  /** 当前生效的朗读引擎（顶部状态横幅，让「正在用哪一个」一眼可见） */
  @State private currentEngineName: string = '';
  @State private currentEngineKind: string = '';
  @State private currentEngineKey: string = '';
  /** 多角色配置摘要（有规则/音色池时提示朗读会按角色自动切换） */
  @State private multiRoleHint: string = '';

  /* ═══════════════════════ 生命周期 ═══════════════════════ */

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
      this.load();
  
  }

  /* ── 系统朗读引擎（鸿蒙） ── */

  /** 取内置系统引擎配置（ensureSystemEngine 之后一定存在） */
  private systemConfig(): TtsEngineConfig | null {
    return TtsEngineStore.shared().find(TtsEngineStore.SYSTEM_ENGINE_KEY);
  }

  /** 查系统音色（失败返回空，UI 显示「未查到」而不是崩） */
  private async loadSystemVoices(): Promise<void> {
    const list: SystemVoiceInfo[] = await SystemTtsEngine.shared().listVoices();
    this.systemVoices = list;
    const cfg: TtsEngineConfig | null = this.systemConfig();
    this.systemPerson = cfg === null ? SystemTtsEngine.shared().getPerson() : cfg.person;
    SystemTtsEngine.shared().setPerson(this.systemPerson);
  }

  /** 选中音色：写配置 + 通知引擎（下次合成立即生效） */
  private async choosePerson(person: number): Promise<void> {
    const cfg: TtsEngineConfig | null = this.systemConfig();
    if (cfg === null) {
      return;
    }
    cfg.person = person;
    const saved: boolean = await TtsEngineStore.shared().save(cfg);
    SystemTtsEngine.shared().setPerson(person);
    this.systemPerson = person;
    this.showVoices = false;
    ToastHelper.short(saved ? `音色已切换：${person}` : '音色已切换（保存失败，仅本次生效）');
  }

  /** 试听：走与朗读同一条合成链路（合成成功即说明引擎可用） */
  private async testSystem(): Promise<void> {
    const cfg: TtsEngineConfig | null = this.systemConfig();
    if (cfg === null) {
      this.systemTestText = '系统引擎未初始化';
      return;
    }
    this.systemTesting = true;
    this.systemTestText = '正在合成试听语音…';
    const result: TtsEngineTestResult = await TtsEngineStore.shared().testConfig(cfg);
    this.systemTesting = false;
    this.systemTestText = result.message;
  }

  /**
   * 下载离线音色。
   * 下载期间禁用其它音色的下载按钮（系统侧同一时间只处理一个下载任务更稳）。
   */
  private startDownload(voice: SystemVoiceInfo): void {
    if (this.downloadingPerson !== 0) {
      return;
    }
    this.downloadingPerson = voice.person;
    this.downloadText = '准备下载…';
    SystemTtsEngine.shared().downloadVoice(voice.person, voice.language, voice.style,
      (text: string): void => {
        this.downloadText = text.length > 0 ? text : '下载中…';
      },
      (person: number): void => {
        this.downloadingPerson = 0;
        this.downloadText = '';
        ToastHelper.short(`音色 ${person} 下载完成`);
        // 模型落盘到可查询之间有几百毫秒延迟，立刻查会拿到旧状态
        setTimeout((): void => {
          this.loadSystemVoices();
        }, 800);
      },
      (message: string): void => {
        this.downloadingPerson = 0;
        this.downloadText = '';
        ToastHelper.long(message);
      });
  }

  /** 当前音色的展示名 */
  private personLabel(): string {    for (let i: number = 0; i < this.systemVoices.length; i++) {
      if (this.systemVoices[i].person === this.systemPerson) {
        return this.systemVoices[i].label();
      }
    }
    return `音色 ${this.systemPerson}`;
  }

  /* ═══════════════════════ 非 build 逻辑（可被类型检查） ═══════════════════════ */

  /** 读配置 → 刷新两栏列表 */
  private async load(): Promise<void> {
    this.loading = true;
    this.errorText = '';
    const store: TtsEngineStore = TtsEngineStore.shared();
    try {
      await store.load();
      // 内置系统朗读引擎：老用户升级后补齐（幂等）。首次进入朗读页也能直接用。
      await store.ensureSystemEngine();
      this.loadSystemVoices();
    } catch (raw) {
      this.errorText = '读取引擎配置失败：' + TtsEngineStore.reasonOf(raw);
    }
    this.refreshLists();
    this.loading = false;
    void this.refreshMultiRoleHint();
    if (store.lastError().length > 0) {
      this.noticeText = store.lastError();
    }
  }

  /** 重读（落盘失败后重试） */
  private async reload(): Promise<void> {
    await TtsEngineStore.shared().reload();
    this.refreshLists();
    const store: TtsEngineStore = TtsEngineStore.shared();
    this.noticeText = store.lastError();
    this.errorText = '';
  }

  /** 列表刷新（读的是 store 的副本） */
  private refreshLists(): void {
    const store: TtsEngineStore = TtsEngineStore.shared();
    this.httpEngines = store.listByKind(TtsEngineKind.HTTP);
    this.cloudEngines = store.listByKind(TtsEngineKind.CLOUD);
    const sel: TtsEngineConfig | null = store.selected();
    this.currentEngineKey = sel === null ? '' : sel.engineKey;
    this.currentEngineName = sel === null ? '' : sel.name;
    this.currentEngineKind = sel === null ? '' : sel.kindLabel();
    // 引擎配置变化后同步 read_aloud_voices，音色池立即能看到新音色
    DbProvider.awaitStore().then((db: relationalStore.RdbStore) => syncConfiguredTtsVoices(db))
      .catch(() => {});
  }

  /** 多角色配置摘要（正则规则 / 音色池），失败静默降级为空串 */
  private async refreshMultiRoleHint(): Promise<void> {
    try {
      const store = await DbProvider.awaitStore();
      const rules: RegexCastRule[] = await new RegexCastRuleDao(store).allRules();
      let ruleCount: number = 0;
      for (let i: number = 0; i < rules.length; i++) {
        if (rules[i].enabled && rules[i].poolKind === REGEX_CAST_POOL_ROLE) {
          ruleCount++;
        }
      }
      const pools: VoicePool[] = await new VoicePoolDao(store).allPools();
      let poolCount: number = 0;
      for (let i: number = 0; i < pools.length; i++) {
        if (pools[i].enabled) {
          poolCount++;
        }
      }
      const parts: string[] = [];
      if (ruleCount > 0) {
        parts.push(`${ruleCount} 条角色规则`);
      }
      if (poolCount > 0) {
        parts.push(`${poolCount} 个音色池`);
      }
      this.multiRoleHint = parts.length > 0
        ? `已配置 ${parts.join(' · ')}，朗读时按角色自动切换引擎`
        : '未配置多角色规则；朗读时使用当前引擎';
    } catch (e) {
      this.multiRoleHint = '';
    }
  }

  /** 当前栏位对应的引擎种类 */
  private tabKind(): TtsEngineKind {
    return this.activeTabIndex === TAB_CLOUD ? TtsEngineKind.CLOUD : TtsEngineKind.HTTP;
  }

  /** 当前栏位是否云端 */
  private isCloudTab(): boolean {
    return this.activeTabIndex === TAB_CLOUD;
  }

  /** 当前栏位的列表 */
  private currentList(): TtsEngineConfig[] {
    return this.isCloudTab() ? this.cloudEngines : this.httpEngines;
  }

  /** 栏位切换：关掉进行中的编辑，避免草稿跨栏串味 */
  private onTabChange(index: number): void {
    this.activeTabIndex = index;
    this.editorVisible = false;
    this.problems = [];
    this.testText = '';
  }

  /* ── 编辑浮层的开关 ── */

  /** 新建（按当前栏位决定 HTTP / 云端） */
  private openCreate(): void {
    const kind: TtsEngineKind = this.tabKind();
    const engineKey: string = TtsEngineStore.nextEngineKey(kind, TtsEngineStore.shared().list());
    const draft: TtsEngineConfig = kind === TtsEngineKind.CLOUD
      ? TtsEngineConfig.createCloud('新建云端引擎', engineKey)
      : TtsEngineConfig.createHttp('新建 HTTP 源', engineKey);
    this.fillDraft(draft);
    this.editingKey = '';
    this.editorVisible = true;
  }

  /** 编辑既有配置（复制一份草稿，取消不影响原配置） */
  private openEdit(config: TtsEngineConfig): void {
    this.fillDraft(config.copy());
    this.editingKey = config.engineKey;
    this.editorVisible = true;
  }

  /** 关闭编辑浮层（草稿丢弃） */
  private closeEditor(): void {
    this.editorVisible = false;
    this.problems = [];
    this.testText = '';
    this.testOk = false;
    this.testBusy = false;
  }

  /** 粘贴 Android 版 `url,{json}` 原文 → 翻译成原生模板并打开编辑浮层 */
  private applyImport(): void {
    const parsed = parseAndroidTtsSource(this.importText, TTS_SOURCE_SPEED_DEFAULT);
    if (!parsed.ok) {
      this.importError = parsed.error;
      return;
    }
    const engineKey: string = TtsEngineStore.nextEngineKey(
      TtsEngineKind.HTTP, TtsEngineStore.shared().list());
    const draft: TtsEngineConfig = TtsEngineConfig.createHttp(parsed.name, engineKey);
    draft.urlTemplate = parsed.urlTemplate;
    draft.method = parsed.method;
    draft.bodyTemplate = parsed.bodyTemplate;
    draft.headerText = parsed.headerText;
    draft.contentType = parsed.contentType;
    this.activeTabIndex = TAB_HTTP;
    this.fillDraft(draft);
    this.editingKey = '';
    this.importVisible = false;
    this.importError = '';
    this.editorVisible = true;
    if (parsed.hint.length > 0) {
      this.noticeText = parsed.hint;
    }
  }

  /** 配置 → 各个 @State 字段（编辑框绑定用） */
  private fillDraft(config: TtsEngineConfig): void {
    this.draftKind = config.kind;
    this.draftName = config.name;
    this.draftEnabled = config.enabled;
    this.draftUrlTemplate = config.urlTemplate;
    this.draftMethodIndex = TtsEnginePage.methodIndexOf(config.method);
    this.draftHeaderText = config.headerText;
    this.draftBodyTemplate = config.bodyTemplate;
    this.draftContentType = config.contentType;
    this.draftFormatIndex = TtsEnginePage.formatIndexOf(config.responseFormat);
    this.draftAudioJsonField = config.audioJsonField;
    this.draftSourceSpeed = config.sourceSpeed;
    this.draftProviderIndex = TtsEnginePage.providerIndexOf(config.provider);
    this.draftBaseUrl = config.baseUrl;
    this.draftApiKey = config.apiKey;
    this.draftModel = config.model;
    this.draftAudioFormat = config.audioFormat;
    this.draftLanguage = config.language;
    this.draftVoicesText = TtsEngineStore.voicesToText(config.voices);
    this.draftSpeedMin = config.speedMin;
    this.draftSpeedMax = config.speedMax;
    this.problems = [];
    this.testText = '';
    this.testOk = false;
    this.testBusy = false;
  }

  /** 各个 @State 字段 → 一份配置（保存 / 测试都用它） */
  private collectDraft(): TtsEngineConfig {
    const config: TtsEngineConfig = new TtsEngineConfig();
    config.engineKey = this.editingKey;
    config.kind = this.draftKind;
    config.name = this.draftName;
    config.enabled = this.draftEnabled;
    config.urlTemplate = this.draftUrlTemplate;
    config.method = TtsEnginePage.methodAt(this.draftMethodIndex);
    config.headerText = this.draftHeaderText;
    config.bodyTemplate = this.draftBodyTemplate;
    config.contentType = this.draftContentType;
    config.responseFormat = TtsEnginePage.formatAt(this.draftFormatIndex);
    config.audioJsonField = this.draftAudioJsonField;
    config.sourceSpeed = Math.round(this.draftSourceSpeed);
    config.provider = TtsEnginePage.providerAt(this.draftProviderIndex);
    config.baseUrl = this.draftBaseUrl;
    config.apiKey = this.draftApiKey;
    config.model = this.draftModel;
    config.audioFormat = this.draftAudioFormat;
    config.language = this.draftLanguage;
    config.voices = TtsEngineStore.parseVoices(this.draftVoicesText);
    config.speedMin = this.draftSpeedMin;
    config.speedMax = this.draftSpeedMax;
    return config;
  }

  /* ── 保存 / 删除 / 启停 ── */

  /** 保存：先校验，有问题就地显示，不落盘 */
  private async onSave(): Promise<void> {
    const draft: TtsEngineConfig = this.collectDraft();
    const problems: string[] = TtsEngineStore.validate(draft);
    this.problems = problems;
    if (problems.length > 0) {
      ToastHelper.short(problems[0]);
      return;
    }
    const store: TtsEngineStore = TtsEngineStore.shared();
    const saved: boolean = await store.save(draft);
    this.refreshLists();
    if (!saved) {
      // 内存已更新，只差落盘：如实提示，不假装成功
      this.noticeText = store.lastError();
      ToastHelper.long(store.lastError());
    } else {
      ToastHelper.short('已保存：' + draft.name);
    }
    this.closeEditor();
  }

  /** 点删除 → 先确认 */
  private askDelete(config: TtsEngineConfig): void {
    this.deleteKey = config.engineKey;
    this.deleteName = config.name;
    this.deleteVisible = true;
  }

  /** 确认删除 */
  private async onDelete(): Promise<void> {
    const key: string = this.deleteKey;
    this.deleteVisible = false;
    this.deleteKey = '';
    if (key.length === 0) {
      return;
    }
    const store: TtsEngineStore = TtsEngineStore.shared();
    const ok: boolean = await store.remove(key);
    this.refreshLists();
    if (this.editingKey === key) {
      this.closeEditor();
    }
    if (ok) {
      ToastHelper.short('已删除：' + this.deleteName);
    } else {
      this.noticeText = store.lastError();
      ToastHelper.long(store.lastError());
    }
    this.deleteName = '';
  }

  /** 启用/停用（直接落盘：停用后朗读页的下拉里就不再出现） */
  private async toggleEnabled(config: TtsEngineConfig, enabled: boolean): Promise<void> {
    const next: TtsEngineConfig = config.copy();
    next.enabled = enabled;
    const store: TtsEngineStore = TtsEngineStore.shared();
    const saved: boolean = await store.save(next);
    this.refreshLists();
    if (saved) {
      ToastHelper.short((enabled ? '已启用：' : '已停用：') + config.name);
      return;
    }
    this.noticeText = store.lastError();
    ToastHelper.long(store.lastError());
  }

  /** 设为当前朗读引擎（落盘；返回朗读页立即生效） */
  private async chooseEngine(config: TtsEngineConfig): Promise<void> {
    if (!config.enabled) {
      ToastHelper.short('请先启用该引擎');
      return;
    }
    const store: TtsEngineStore = TtsEngineStore.shared();
    const ok: boolean = await store.choose(config.engineKey);
    this.refreshLists();
    if (ok) {
      ToastHelper.short('已切换为：' + config.name);
      return;
    }
    this.noticeText = store.lastError();
    ToastHelper.long(store.lastError());
  }

  /* ── 测试 ── */

  /**
   * 测试按钮：短句真发一次合成请求。
   * 失败文案已被 `TtsEngineStore.describeError` 脱敏（抹密钥、砍 url 查询串、截断），
   * 可以直接截图给开发者。
   */
  private async onTest(): Promise<void> {
    if (this.testBusy) {
      return;
    }
    const draft: TtsEngineConfig = this.collectDraft();
    const problems: string[] = TtsEngineStore.validate(draft);
    this.problems = problems;
    if (problems.length > 0) {
      this.testOk = false;
      this.testText = '先修好上面 ' + `${problems.length}` + ' 个问题再测';
      return;
    }
    this.testBusy = true;
    this.testText = '正在合成测试语音…';
    const result: TtsEngineTestResult = await TtsEngineStore.shared().testConfig(draft);
    this.testBusy = false;
    this.testOk = result.ok;
    this.testText = result.message;
    ToastHelper.short(result.ok ? '配置可用' : '测试失败');
  }

  /* ── 候选值映射（纯下标 ⇄ 枚举） ── */

  private static methodIndexOf(method: string): number {
    const upper: string = method.trim().toUpperCase();
    for (let i: number = 0; i < METHOD_LABELS.length; i++) {
      if (METHOD_LABELS[i] === upper) {
        return i;
      }
    }
    return 0;
  }

  private static methodAt(index: number): string {
    if (index < 0 || index >= METHOD_LABELS.length) {
      return 'GET';
    }
    return METHOD_LABELS[index];
  }

  private static formatIndexOf(format: TtsResponseFormat): number {
    const all: TtsResponseFormat[] = allResponseFormats();
    for (let i: number = 0; i < all.length; i++) {
      if (all[i] === format) {
        return i;
      }
    }
    return 0;
  }

  private static formatAt(index: number): TtsResponseFormat {
    const all: TtsResponseFormat[] = allResponseFormats();
    if (index < 0 || index >= all.length) {
      return TtsResponseFormat.AUTO;
    }
    return all[index];
  }

  private static providerIndexOf(provider: CloudTtsProvider): number {
    const all: CloudTtsProvider[] = allCloudProviders();
    for (let i: number = 0; i < all.length; i++) {
      if (all[i] === provider) {
        return i;
      }
    }
    return 0;
  }

  private static providerAt(index: number): CloudTtsProvider {
    const all: CloudTtsProvider[] = allCloudProviders();
    if (index < 0 || index >= all.length) {
      return CloudTtsProvider.OPENAI_SPEECH;
    }
    return all[index];
  }

  /** 占位符提示列表 */
  private placeholders(): PlaceholderHint[] {
    return allPlaceholders();
  }

  /* ── 取色 token ── */

  private secondaryTextColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, SECONDARY_TEXT_OPACITY);
  }

  private disabledColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, DISABLED_OPACITY);
  }

  private pressedColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, MD3_STATE_PRESS_OPACITY);
  }

  private scrimColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, SCRIM_OPACITY);
  }

  /** 测试结果颜色：成功 primary / 失败 error */
  private testResultColor(): number {
    return this.testOk ? this.colors.primary : this.colors.error;
  }

  @Builder
  navTitle() {
    Row({ space: 4 }) {
      Button({ type: ButtonType.Circle }) {
        HIcon({ name: 'back', iconSize: 22, color: this.colors.onSurface })
      }
      .width(MD3_TOUCH_TARGET_MIN)
      .height(MD3_TOUCH_TARGET_MIN)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('返回')
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        router.back();
      })

      Column() {
        Text('朗读引擎')
          .fontSize(PAGE_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
        Text('HTTP 源与云端引擎都在这里配置')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4 })
  }

  @Builder
  navMenus() {
    Row() {
      Button() {
        Text('导入')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.primary)
      }
      .height(MD3_TOUCH_TARGET_MIN)
      .padding({ left: 12, right: 12 })
      .backgroundColor(Color.Transparent)
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.importVisible = true;
        this.importError = '';
      })

      Button() {
        Text('新建')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.primary)
      }
      .height(MD3_TOUCH_TARGET_MIN)
      .padding({ left: 12, right: 12 })
      .backgroundColor(this.pressedColor(this.colors.primary))
      .borderRadius(MD3_RADIUS_MEDIUM)
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick((): void => {
        this.openCreate();
      })
    }
  }

  /** Android 版配置导入浮层 */
  @Builder
  importSheetContent() {
    Column() {
      Text('粘贴 Android 版阅读的网络 TTS 配置（url,{json}），自动翻译 java.encodeURI 与算术表达式')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .width('100%')
      // 「解析并编辑」放在输入框上方：软键盘弹起时内容整体上移，
      // 按钮仍留在键盘上方可见可点，不用先按返回收键盘（按返回会直接关掉导入浮层）。
      Row() {
        Button('解析并编辑')
          .fontSize(BODY_FONT_SIZE)
          .fontColor(this.colors.onPrimary)
          .backgroundColor(this.colors.primary)
          .borderRadius(MD3_RADIUS_MEDIUM)
          .height(FIELD_HEIGHT)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick((): void => {
            this.applyImport();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .margin({ top: 8, bottom: 8 })
      this.textArea(this.importText,
        'http://tts.baidu.com/text2audio,{"method":"POST","body":"tex={{java.encodeURI(java.encodeURI(speakText))}}&spd={{(speakSpeed + 5) / 25+ 4}}&per=3&..."}',
        160, TtsEnginePage.TA_IMPORT)
      if (this.importError.length > 0) {
        Text(this.importError)
          .fontSize(META_FONT_SIZE)
          .fontColor(this.colors.error)
          .width('100%')
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 8, bottom: 8 })
  }

  /** 编辑浮层标题 */
  private editorTitle(): string {
    const kindLabel: string = engineKindLabel(this.draftKind);
    return (this.editingKey.length > 0 ? '编辑 ' : '新建 ') + kindLabel;
  }

  /* ═══════════════════════ 视图 ═══════════════════════ */

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.importVisible) {
      this.importVisible = false;
      return true;
    }
    if (this.deleteVisible) {
      this.deleteVisible = false;
      return true;
    }
    if (this.editorVisible) {
      this.editorVisible = false;
      return true;
    }
    return false;
  }

  build() {
    Navigation() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
          this.currentEngineBanner()
          this.tabBar()
          this.systemCard()

        if (this.loading) {
          LoadingView({
            state: LoadingState.LOADING,
            message: '正在读取引擎配置…',
            colors: this.colors,
          })
            .layoutWeight(1)
        } else if (this.currentList().length === 0) {
          this.emptyView()
        } else {
          this.engineList()
        }

        if (this.noticeText.length > 0) {
          Text(this.noticeText)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.colors.onErrorContainer)
            .width('100%')
            .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 6, bottom: 6 })
            .backgroundColor(this.colors.errorContainer)
            .maxLines(3)
            .onClick((): void => {
              this.noticeText = '';
            })
            .hoverEffect(HoverEffect.Highlight)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })

      // 编辑浮层
      if (this.editorVisible) {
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
      }
      // Android 原文导入浮层
      if (this.importVisible) {
        BottomSheet({
          show: true,
          title: '导入 Android 版引擎配置',
          sheetHeight: IMPORT_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.importVisible = false;
            this.importError = '';
          },
        }) {
          this.importSheetContent()
        }
      }
      // 删除确认浮层
      if (this.deleteVisible) {
        BottomSheet({
          show: true,
          title: '删除引擎',
          sheetHeight: DELETE_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.deleteVisible = false;
            this.deleteKey = '';
          },
        }) {
          this.deleteSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')

    }
    .hideTitleBar(false)
    .hideBackButton(true)
    .title(this.navTitle, {
      // Navigation 标题栏是沉浸光感（液态玻璃）少数「普通组件也能生效」的位置之一
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .menus(this.navMenus)
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  /* ── 顶部状态横幅：当前生效引擎 + 多角色提示 ── */
  @Builder
  currentEngineBanner() {
    Column() {
      Row() {
        Text('当前引擎')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
        Blank()
        Text(this.currentEngineName.length > 0
          ? this.currentEngineName + (this.currentEngineKind.length > 0 ? '（' + this.currentEngineKind + '）' : '')
          : '未选择引擎')
          .fontSize(BODY_FONT_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.currentEngineName.length > 0 ? this.colors.primary : this.colors.error)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '70%' })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.multiRoleHint.length > 0
        ? this.multiRoleHint
        : '朗读时若本书启用多角色（角色绑定 / 正则规则 / 人物档案），会按角色自动切换引擎')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .width('100%')
        .margin({ top: 4 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 8 })
  }

  /* ── 两栏切换 ── */
  @Builder
  tabBar() {
    Column() {
      SegmentedControl({
        labels: [engineKindLabel(TtsEngineKind.HTTP), engineKindLabel(TtsEngineKind.CLOUD)],
        selectedIndex: $activeTabIndex,
        colors: this.colors,
        onChange: (e: SegmentChangeEvent): void => {
          this.onTabChange(e.index);
        },
      })
        .width('100%')

      Text(this.isCloudTab()
        ? '云端引擎：baseUrl + API Key；OpenAI / Azure 直接回音频，其它厂商回 JSON+base64'
        : 'HTTP 源：一条 url 模板（含 {{speakText}}）+ header + 返回类型，适合自建或第三方 TTS')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .width('100%')
        .margin({ top: 6 })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 8, bottom: 8 })
  }

  /* ── 系统朗读卡片（鸿蒙内置引擎：离线、免配置、可后台播） ── */
  @Builder
  systemCard() {
    Column() {
      Row() {
        Column() {
          Text('系统朗读（鸿蒙）')
            .fontSize(ROW_TITLE_FONT_SIZE)
            .fontColor(this.colors.onSurface)
            .width('100%')
          Text('离线合成 · 免配置 · 切后台可继续播')
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .width('100%')
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        if (this.currentEngineKey === TtsEngineStore.SYSTEM_ENGINE_KEY) {
          Text('当前')
            .fontSize(META_FONT_SIZE)
            .fontColor(this.colors.onPrimary)
            .backgroundColor(this.colors.primary)
            .borderRadius(CHIP_RADIUS)
            .height(28)
            .padding({ left: 8, right: 8 })
            .textAlign(TextAlign.Center)
            .margin({ right: 8 })
        }

        Text(this.systemTesting ? '合成中…' : '试听')
          .fontSize(CHIP_FONT_SIZE)
          .fontColor(this.colors.primary)
          .height(MD3_TOUCH_TARGET_MIN)
          .padding({ left: 14, right: 14 })
          .textAlign(TextAlign.Center)
          .borderRadius(MD3_RADIUS_FULL)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .onClick((): void => {
            if (!this.systemTesting) {
              this.testSystem();
            }
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')

      Row() {
        Text('音色')
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
        Text(this.personLabel() + (this.showVoices ? '  ▲' : '  ▼'))
          .fontSize(META_FONT_SIZE)
          .fontColor(this.colors.primary)
          .layoutWeight(1)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .margin({ top: 10 })
      .onClick((): void => {
        this.showVoices = !this.showVoices;
        if (this.showVoices && this.systemVoices.length === 0) {
          this.loadSystemVoices();
        }
      })
      .hoverEffect(HoverEffect.Highlight)

      if (this.showVoices) {
        if (this.systemVoices.length === 0) {
          Text('没查到系统音色：该设备可能不支持离线音色查询，仍可使用默认音色')
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .width('100%')
            .margin({ top: 8 })
        } else {
          Column() {
            ForEach(this.systemVoices, (v: SystemVoiceInfo) => {
              Row() {
                Text(v.label())
                  .fontSize(META_FONT_SIZE)
                  .fontColor(v.person === this.systemPerson ? this.colors.primary : this.colors.onSurface)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (this.downloadingPerson === v.person) {
                  Text(this.downloadText.length > 0 ? this.downloadText : '下载中…')
                    .fontSize(META_FONT_SIZE)
                    .fontColor(this.colors.primary)
                    .margin({ right: 8 })
                } else if (!v.isReady()) {
                  Text('下载')
                    .fontSize(CHIP_FONT_SIZE)
                    .fontColor(this.colors.onPrimary)
                    .padding({ left: 12, right: 12, top: 4, bottom: 4 })
                    .backgroundColor(this.colors.primary)
                    .borderRadius(MD3_RADIUS_FULL)
                    .margin({ right: 8 })
                } else {
                  Text(v.person === this.systemPerson ? '使用中' : '选择')
                    .fontSize(CHIP_FONT_SIZE)
                    .fontColor(this.colors.primary)
                }
              }
              .width('100%')
              .height(MD3_TOUCH_TARGET_MIN)
              .onClick((): void => {
                if (!v.isReady()) {
                  // 未下载的音色点了就是下载（做完再点才切过去，避免切到不可用音色）
                  this.startDownload(v);
                  return;
                }
                if (this.downloadingPerson === 0) {
                  this.choosePerson(v.person);
                }
              })
              .hoverEffect(HoverEffect.Highlight)
            }, (v: SystemVoiceInfo) => `${v.person}-${v.status}-${this.downloadingPerson === v.person ? this.downloadText : ''}`)
          }
          .width('100%')
          .margin({ top: 4 })
        }
      }

      if (this.systemTestText.length > 0) {
        Text(this.systemTestText)
          .fontSize(META_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(PAGE_PADDING)
    .backgroundColor(this.colors.surfaceContainerLow)
    .borderRadius(MD3_RADIUS_LARGE)
    .margin({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 8 })
  }

  /* ── 空态 ── */
  @Builder
  emptyView() {    Column() {
      Text(this.isCloudTab() ? '还没有云端引擎' : '还没有 HTTP 语音源')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onSurface)
      Text('点右上角「新建」添加一条。填好名称与地址后，用编辑面板里的「测试」按钮验证能不能出声。')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .textAlign(TextAlign.Center)
        .margin({ top: 8 })
      Text('新建' + engineKindLabel(this.tabKind()))
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onPrimary)
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 20, right: 20 })
        .textAlign(TextAlign.Center)
        .backgroundColor(this.colors.primary)
        .borderRadius(MD3_RADIUS_FULL)
        .margin({ top: 20 })
        .onClick((): void => {
          this.openCreate();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .padding(PAGE_PADDING)
  }

  /* ── 引擎列表 ── */
  @Builder
  engineList() {
    List({ space: 0 }) {
      ForEach(this.currentList(), (config: TtsEngineConfig) => {
        ListItem() {
          this.engineRow(config)
        }
      }, (config: TtsEngineConfig) => `${config.engineKey}|${config.enabled}|${config.name}`)
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .scrollBar(BarState.Auto)
  }

  /* ── 单行：名称 / 种类 / 摘要 / 启用开关 / 删除 ── */
  @Builder
  engineRow(config: TtsEngineConfig) {
    Column() {
      Row() {
        Column() {
          Row() {
            Text(config.name)
              .fontSize(ROW_TITLE_FONT_SIZE)
              .fontColor(config.enabled ? this.colors.onSurface : this.secondaryTextColor())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(config.engineKey)
              .fontSize(META_FONT_SIZE)
              .fontColor(this.secondaryTextColor())
              .margin({ left: 6 })
              .maxLines(1)
          }
          .width('100%')

          Row() {
            Text(config.kindLabel())
              .fontSize(CHIP_FONT_SIZE)
              .fontColor(this.colors.onSecondaryContainer)
              .backgroundColor(this.colors.secondaryContainer)
              .borderRadius(CHIP_RADIUS)
              .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H, top: 2, bottom: 2 })
            Text(config.speedRangeText() + (config.voices.length > 0 ? ' · ' + `${config.voices.length}` + ' 个音色' : ''))
              .fontSize(META_FONT_SIZE)
              .fontColor(this.secondaryTextColor())
              .margin({ left: 6 })
              .maxLines(1)
          }
          .width('100%')
          .margin({ top: 4 })

          Text(config.summaryText())
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .width('100%')
            .margin({ top: 4 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.openEdit(config);
        })
        .hoverEffect(HoverEffect.Highlight)

        Column() {
          Toggle({ type: ToggleType.Switch, isOn: config.enabled })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((isOn: boolean): void => {
              this.toggleEnabled(config, isOn);
            })
          if (config.enabled && this.currentEngineKey === config.engineKey) {
            Text('当前')
              .fontSize(META_FONT_SIZE)
              .fontColor(this.colors.onPrimary)
              .backgroundColor(this.colors.primary)
              .borderRadius(CHIP_RADIUS)
              .height(28)
              .padding({ left: 8, right: 8 })
              .textAlign(TextAlign.Center)
          } else {
            Text('使用')
              .fontSize(META_FONT_SIZE)
              .fontColor(this.colors.primary)
              .backgroundColor(this.colors.surfaceContainerHigh)
              .borderRadius(CHIP_RADIUS)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 8, right: 8 })
              .textAlign(TextAlign.Center)
              .onClick((): void => {
                this.chooseEngine(config);
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          Row() {
            Text('编辑')
              .fontSize(META_FONT_SIZE)
              .fontColor(this.colors.primary)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 6, right: 6 })
              .onClick((): void => {
                this.openEdit(config);
              })
              .hoverEffect(HoverEffect.Highlight)
            Text('删除')
              .fontSize(META_FONT_SIZE)
              .fontColor(this.colors.error)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 6, right: 6 })
              .onClick((): void => {
                this.askDelete(config);
              })
              .hoverEffect(HoverEffect.Highlight)
          }
        }
        .alignItems(HorizontalAlign.End)
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .constraintSize({ minHeight: ROW_MIN_HEIGHT })
      .padding({ top: 8, bottom: 8 })

      Divider()
        .color(this.colors.outlineVariant)
    }
    .width('100%')
  }

  /* ═══════════════ 编辑浮层 ═══════════════ */
  /* ── editorSheetContent（系统半模态承载）
   * 原面板首项是自绘 Row 头部（editorTitle() + 关闭按钮），整体去掉：
   * 标题交给 bindSheet 的 title，「关闭」由 showClose 提供；表单内容原样保留。
   */
  @Builder
  editorSheetContent() {
    Scroll() {
      Column({ space: 10 }) {
        // ① 通用字段
        this.fieldLabel('名称')
        this.textField(this.draftName, '给这个引擎起个名字', TtsEnginePage.TF_NAME)

        this.fieldLabel('引擎标识（进朗读缓存 key；新建时自动生成）')
        Text(this.editingKey.length > 0 ? this.editingKey : '保存时自动生成')
          .fontSize(BODY_FONT_SIZE)
          .fontColor(this.secondaryTextColor())
          .width('100%')
          .height(FIELD_HEIGHT - 12)
          .padding({ left: 12, right: 12 })
          .backgroundColor(this.colors.surfaceVariant)
          .borderRadius(MD3_RADIUS_MEDIUM)

        this.rowWithLabel('启用')
        Row() {
          Toggle({ type: ToggleType.Switch, isOn: this.draftEnabled })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((isOn: boolean): void => {
              this.draftEnabled = isOn;
            })
          Text(this.draftEnabled ? '停用后不出现在朗读页引擎列表里' : '当前已停用')
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .margin({ left: 8 })
        }
        .width('100%')
        .height(FIELD_HEIGHT)

        if (this.draftKind !== TtsEngineKind.CLOUD) {
          // ② HTTP 源字段
          this.fieldLabel('url 模板（必须含 {{speakText}}）')
          this.textArea(this.draftUrlTemplate,
            'https://tts.example.com/speak?text={{speakText}}&speed={{speakSpeed}}&voice={{speakVoice}}',
            TEXTAREA_HEIGHT, TtsEnginePage.TA_URL_TEMPLATE)
          this.placeholderHints()

          this.fieldLabel('请求方法')
          this.chipRow(METHOD_LABELS, TtsEnginePage.CHIP_METHOD)

          this.fieldLabel('header（JSON 对象或多行 key: value）')
          this.textArea(this.draftHeaderText,
            '{"User-Agent":"Mozilla/5.0"}\n或\nAuthorization: Bearer xxx', TEXTAREA_HEIGHT,
            TtsEnginePage.TA_HEADER)

          this.fieldLabel('POST body 模板（GET 请求留空）')
          this.textArea(this.draftBodyTemplate, '{"text":"{{speakText}}","speed":"{{speakSpeedTimes}}"}',
            TEXTAREA_HEIGHT, TtsEnginePage.TA_BODY)

          this.fieldLabel('返回类型（留空按响应推断）')
          this.textField(this.draftContentType, 'audio/mpeg 或 application/json',
            TtsEnginePage.TF_CONTENT_TYPE)

          this.fieldLabel('响应格式')
          this.chipRow(allResponseFormats().map((f: TtsResponseFormat): string => responseFormatLabel(f)),
            TtsEnginePage.CHIP_FORMAT)

          if (TtsEnginePage.formatAt(this.draftFormatIndex) === TtsResponseFormat.BASE64_JSON) {
            this.fieldLabel('音频字段路径（JSON+base64 时用）')
            this.textField(this.draftAudioJsonField, 'data / data.audio', TtsEnginePage.TF_AUDIO_JSON_FIELD)
          }

          this.rowWithLabel('源语速（0..80，5 = 原速）')
          NumberStepper({
            value: $draftSourceSpeed,
            min: TTS_SOURCE_SPEED_MIN,
            max: TTS_SOURCE_SPEED_MAX,
            step: 1,
            suffix: '',
            colors: this.colors,
            onChange: (e: StepperValueEvent): void => {
              this.draftSourceSpeed = e.value;
            },
          })
            .width('100%')
        } else {
          // ③ 云端字段
          this.fieldLabel('厂商（决定请求怎么拼）')
          this.chipRow(allCloudProviders().map((p: CloudTtsProvider): string => cloudProviderLabel(p)),
            TtsEnginePage.CHIP_PROVIDER)

          this.fieldLabel('baseUrl')
          this.textField(this.draftBaseUrl, 'https://api.openai.com/v1', TtsEnginePage.TF_BASE_URL)

          this.fieldLabel('API Key（只存本机，错误提示里会被抹掉）')
          TextInput({ text: this.draftApiKey, placeholder: 'sk-…' })
            .type(InputType.Password)
            .fontSize(BODY_FONT_SIZE)
            .height(FIELD_HEIGHT)
            .backgroundColor(this.colors.surfaceVariant)
            .fontColor(this.colors.onSurface)
            .placeholderColor(this.secondaryTextColor())
            .borderRadius(MD3_RADIUS_MEDIUM)
            .padding({ left: 12, right: 12 })
            .onChange((value: string): void => {
              this.draftApiKey = value;
            })

          this.fieldLabel('模型')
          this.textField(this.draftModel, 'gpt-4o-mini-tts / tts-1',
            TtsEnginePage.TF_MODEL)

          this.fieldLabel('音频格式')
          this.textField(this.draftAudioFormat, 'mp3 / wav / pcm', TtsEnginePage.TF_AUDIO_FORMAT)

          this.fieldLabel('语言（SSML 的 xml:lang）')
          this.textField(this.draftLanguage, 'zh-CN', TtsEnginePage.TF_LANGUAGE)
        }

        // ④ 两类共用：音色 + 语速范围
        this.fieldLabel('语音列表（逗号分隔，留空用引擎默认音色）')
        this.textArea(this.draftVoicesText, 'zh-CN-XiaoxiaoNeural, en-US-AriaNeural', 60,
          TtsEnginePage.TA_VOICES)

        this.rowWithLabel('语速范围下限（朗读页滑块的左端）')
        NumberStepper({
          value: $draftSpeedMin,
          min: SPEED_MULTIPLIER_MIN,
          max: SPEED_MULTIPLIER_MAX,
          step: 0.1,
          suffix: 'x',
          colors: this.colors,
          onChange: (e: StepperValueEvent): void => {
            this.draftSpeedMin = e.value;
          },
        })
          .width('100%')

        this.rowWithLabel('语速范围上限')
        NumberStepper({
          value: $draftSpeedMax,
          min: SPEED_MULTIPLIER_MIN,
          max: SPEED_MULTIPLIER_MAX,
          step: 0.1,
          suffix: 'x',
          colors: this.colors,
          onChange: (e: StepperValueEvent): void => {
            this.draftSpeedMax = e.value;
          },
        })
          .width('100%')

        // ⑤ 校验问题 / 测试结果
        if (this.problems.length > 0) {
          Column() {
            ForEach(this.problems, (problem: string, index: number) => {
              Text('· ' + problem)
                .fontSize(META_FONT_SIZE)
                .fontColor(this.colors.onErrorContainer)
                .width('100%')
            }, (problem: string, index: number) => `problem-${index}-${problem}`)
          }
          .width('100%')
          .padding(8)
          .backgroundColor(this.colors.errorContainer)
          .borderRadius(MD3_RADIUS_SMALL)
        }

        if (this.testText.length > 0) {
          Text(this.testText)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.testResultColor())
            .width('100%')
            .padding(8)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .borderRadius(MD3_RADIUS_SMALL)
            .maxLines(5)
        }
      }
      .width('100%')
      .padding({ bottom: 8 })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)

    // ⑥ 底部按钮：测试 / 取消 / 保存
    Row() {
      Text(this.testBusy ? '测试中…' : '测试')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.testBusy ? this.disabledColor(this.colors.primary) : this.colors.primary)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .backgroundColor(this.pressedColor(this.colors.primary))
        .borderRadius(MD3_RADIUS_MEDIUM)
        .onClick((): void => {
          this.onTest();
        })
        .hoverEffect(HoverEffect.Highlight)

      Text('取消')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .backgroundColor(this.colors.surfaceVariant)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .margin({ left: 8 })
        .onClick((): void => {
          this.closeEditor();
        })
        .hoverEffect(HoverEffect.Highlight)

      Text('保存')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onPrimary)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .backgroundColor(this.colors.primary)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .margin({ left: 8 })
        .onClick((): void => {
          this.onSave();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .margin({ top: 8 })
  }

  /* ── 编辑浮层的小部件 ── */

  @Builder
  fieldLabel(text: string) {
    Text(text)
      .fontSize(META_FONT_SIZE)
      .fontColor(this.secondaryTextColor())
      .width('100%')
      .margin({ top: 4 })
  }

  @Builder
  rowWithLabel(text: string) {
    Text(text)
      .fontSize(META_FONT_SIZE)
      .fontColor(this.secondaryTextColor())
      .width('100%')
      .margin({ top: 8 })
  }

  /** 字段分派编号：textField（与 applyTextField 对齐） */
  private static readonly TF_NAME: number = 0;
  private static readonly TF_CONTENT_TYPE: number = 1;
  private static readonly TF_AUDIO_JSON_FIELD: number = 2;
  private static readonly TF_BASE_URL: number = 3;
  private static readonly TF_MODEL: number = 4;
  private static readonly TF_AUDIO_FORMAT: number = 5;
  private static readonly TF_LANGUAGE: number = 6;

  /** 字段分派编号：textArea */
  private static readonly TA_IMPORT: number = 0;
  private static readonly TA_URL_TEMPLATE: number = 1;
  private static readonly TA_HEADER: number = 2;
  private static readonly TA_BODY: number = 3;
  private static readonly TA_VOICES: number = 4;

  /** 芯片分派编号：chipRow */
  private static readonly CHIP_METHOD: number = 0;
  private static readonly CHIP_FORMAT: number = 1;
  private static readonly CHIP_PROVIDER: number = 2;

  @Builder
  textField(value: string, placeholder: string, which: number) {
    TextInput({ text: value, placeholder: placeholder })
      .fontSize(BODY_FONT_SIZE)
      .height(FIELD_HEIGHT)
      .backgroundColor(this.colors.surfaceVariant)
      .fontColor(this.colors.onSurface)
      .placeholderColor(this.secondaryTextColor())
      .borderRadius(MD3_RADIUS_MEDIUM)
      .padding({ left: 12, right: 12 })
      .onChange((text: string): void => {
        if (which === TtsEnginePage.TF_NAME) {
          this.draftName = text;
        } else if (which === TtsEnginePage.TF_CONTENT_TYPE) {
          this.draftContentType = text;
        } else if (which === TtsEnginePage.TF_AUDIO_JSON_FIELD) {
          this.draftAudioJsonField = text;
        } else if (which === TtsEnginePage.TF_BASE_URL) {
          this.draftBaseUrl = text;
        } else if (which === TtsEnginePage.TF_MODEL) {
          this.draftModel = text;
        } else if (which === TtsEnginePage.TF_AUDIO_FORMAT) {
          this.draftAudioFormat = text;
        } else if (which === TtsEnginePage.TF_LANGUAGE) {
          this.draftLanguage = text;
        }
      })
  }

  @Builder
  textArea(value: string, placeholder: string, height: number, which: number) {
    TextArea({ text: value, placeholder: placeholder })
      .fontSize(BODY_FONT_SIZE)
      .height(height)
      .backgroundColor(this.colors.surfaceVariant)
      .fontColor(this.colors.onSurface)
      .placeholderColor(this.secondaryTextColor())
      .borderRadius(MD3_RADIUS_MEDIUM)
      .padding(10)
      .onChange((text: string): void => {
        if (which === TtsEnginePage.TA_IMPORT) {
          this.importText = text;
          this.importError = '';
        } else if (which === TtsEnginePage.TA_URL_TEMPLATE) {
          this.draftUrlTemplate = text;
        } else if (which === TtsEnginePage.TA_HEADER) {
          this.draftHeaderText = text;
        } else if (which === TtsEnginePage.TA_BODY) {
          this.draftBodyTemplate = text;
        } else if (which === TtsEnginePage.TA_VOICES) {
          this.draftVoicesText = text;
        }
      })
  }

  /**
   * 一行可选芯片（单选）：labels + 当前选中下标 + 字段分派编号。
   *
   * 不用回调参数：ArkUI 的 @Builder 按值传参会把函数形参在事件闭包里失效，
   * 表现就是「GET / POST / PUT / DELETE 点了没反应」。改为 which 分派到 @State。
   */
  /** 芯片选中态直接从 @State 读：@Builder 的数组形参按值传入，不随 @State 刷新 */
  private isChipSelected(which: number, index: number): boolean {
    if (which === TtsEnginePage.CHIP_METHOD) {
      return this.draftMethodIndex === index;
    }
    if (which === TtsEnginePage.CHIP_FORMAT) {
      return this.draftFormatIndex === index;
    }
    if (which === TtsEnginePage.CHIP_PROVIDER) {
      return this.draftProviderIndex === index;
    }
    return false;
  }

  /**
   * 一行可选芯片（单选）：labels + 字段分派编号。
   *
   * ⚠ 选中态必须在 builder 内部直接读 @State（isChipSelected），
   * 不能把 `[this.draftXxxIndex]` 当数组形参传进来：
   * @Builder 形参按值传入，ForEach 子项的属性不对其建立响应式依赖，
   * 点击回调虽已执行，选中色却不会刷新（表现为「GET/POST/PUT/DELETE 点不动」）。
   */
  @Builder
  chipRow(labels: string[], which: number) {
    Row() {
      ForEach(labels, (label: string, index: number) => {
        Text(label)
          .fontSize(CHIP_FONT_SIZE)
          .fontColor(this.isChipSelected(which, index)
            ? this.colors.onSecondaryContainer : this.secondaryTextColor())
          .backgroundColor(this.isChipSelected(which, index)
            ? this.colors.secondaryContainer : this.colors.surfaceVariant)
          .borderRadius(CHIP_RADIUS)
          .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H, top: 6, bottom: 6 })
          .margin({ right: 6, bottom: 6 })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .onClick((): void => {
            if (which === TtsEnginePage.CHIP_METHOD) {
              this.draftMethodIndex = index;
            } else if (which === TtsEnginePage.CHIP_FORMAT) {
              this.draftFormatIndex = index;
            } else if (which === TtsEnginePage.CHIP_PROVIDER) {
              this.draftProviderIndex = index;
            }
          })
          .hoverEffect(HoverEffect.Highlight)
      }, (label: string, index: number) => `chip-${index}-${label}`)
    }
    .width('100%')
  }

  /** 占位符提示：可用变量白名单，避免用户写成 {{text}} 这种无效名 */
  @Builder
  placeholderHints() {
    Column() {
      Text('可用占位符（写错的值会被原样发出去，引擎就会报错）')
        .fontSize(META_FONT_SIZE)
        .fontColor(this.secondaryTextColor())
        .width('100%')
      ForEach(this.placeholders(), (hint: PlaceholderHint, index: number) => {
        Row() {
          Text(hint.placeholder)
            .fontSize(CHIP_FONT_SIZE)
            .fontColor(this.colors.onTertiaryContainer)
            .backgroundColor(this.colors.tertiaryContainer)
            .borderRadius(CHIP_RADIUS)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          Text(hint.meaning)
            .fontSize(META_FONT_SIZE)
            .fontColor(this.secondaryTextColor())
            .layoutWeight(1)
            .margin({ left: 6 })
            .maxLines(2)
        }
        .width('100%')
        .margin({ top: 4 })
      }, (hint: PlaceholderHint, index: number) => `hint-${index}-${hint.placeholder}`)
    }
    .width('100%')
    .padding(8)
    .backgroundColor(this.colors.surfaceVariant)
    .borderRadius(MD3_RADIUS_SMALL)
  }

  /* ═══════════════ 删除确认浮层 ═══════════════ */
  /* ── deleteSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  deleteSheetContent() {
    Text('确定删除「' + this.deleteName + '」？朗读缓存里已合成的音频不会被删除，但这份配置会消失。')
      .fontSize(META_FONT_SIZE)
      .fontColor(this.secondaryTextColor())
      .width('100%')
      .margin({ top: 8 })

    Row() {
      Text('取消')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.primary)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .backgroundColor(this.pressedColor(this.colors.primary))
        .borderRadius(MD3_RADIUS_MEDIUM)
        .onClick((): void => {
          this.deleteVisible = false;
          this.deleteKey = '';
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('删除')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onError)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .backgroundColor(this.colors.error)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .margin({ left: 12 })
        .onClick((): void => {
          this.onDelete();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .margin({ top: 16 })
  }
}