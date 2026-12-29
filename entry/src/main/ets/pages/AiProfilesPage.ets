/**
 * AI 配置页（设置 → AI → 模型档案 / 提示词预设 / 摘要任务）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   一个页面对齐上游 3 个路由：
 *     MainRouteSettingsAiModelEdit（模型档案）
 *     MainRouteSettingsAiPrompt（提示词预设）
 *     MainRouteSettingsAiSummary（摘要任务预设）
 *   三者同源（ai_model_profiles / ai_prompt_presets / ai_task_presets），
 *   交互同构（列表 + 新建 + 删改 + 开关），所以用「一页 + 三 tab」表达。
 *
 * 与 AiSettingsPage 的分工：
 *   AiSettingsPage 管「服务商 + API Key + 默认模型名」（连接层）
 *   本页管「模型档案 / 提示词 / 任务预设」（能力与行为层）
 *   两者共用 ai_provider_profiles 的 id 作为外键，不重复。
 *
 * 模型档案现在会接入调用侧：AI 对话/书籍知识抽取按默认模型名匹配档案，
 *   应用其 providerId、温度、topP、输出上限与推理档位（见 ProviderProfileDao.resolveForModel）。
 * 未覆盖（如实标注）：任务预设按 taskType 自动选择、摘要输出上限/模板编辑。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { ModelProfileDao, PromptPresetDao, TaskPresetDao } from '../data/dao/AiProfileDao';
import { ProviderProfileDao } from '../data/dao/AiChatDao';
import {
  AiProviderConfig, AI_REASONING_AUTO, AI_REASONING_OFF,
  AI_REASONING_LOW, AI_REASONING_MEDIUM, AI_REASONING_HIGH
} from '../ai/AiProvider';
import {
  AiModelProfile, defaultAiModelParams, AI_CAPABILITY_CHAT, AI_CAPABILITY_REASONING,
  AI_CAPABILITY_VISION, AI_CAPABILITY_TOOLS, AI_CAPABILITY_JSON
} from '../core/AiModelProfile';
import { AiPromptPreset } from '../core/AiPromptPreset';
import { AiTaskPreset } from '../core/AiTaskPreset';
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
  switchSelectedColor, switchPointColor, switchStyleFor } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const DELETE_SHEET_HEIGHT: number = 648;
const EDITOR_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 提示词预设目前只被 AI 对话（taskType=chat）消费 */
const PROMPT_TASK_TYPES: string[] = ['chat'];

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

class AiTab {
  key: string = '';
  label: string = '';

  constructor(key: string, label: string) {
    this.key = key;
    this.label = label;
  }
}

const AI_TABS: AiTab[] = [
  new AiTab('model', '模型档案'),
  new AiTab('prompt', '提示词'),
  new AiTab('task', '摘要任务')
];

/** 常用任务类型（提示词/任务预设用，与上游 taskType 取值对齐） */
const TASK_TYPES: string[] = ['summary', 'translate', 'character', 'knowledge', 'chat'];

/** 模型能力位（对齐上游 AiCapability 中文本层支持的 5 项） */
const CAPABILITIES: string[] = [
  AI_CAPABILITY_CHAT, AI_CAPABILITY_REASONING, AI_CAPABILITY_VISION,
  AI_CAPABILITY_TOOLS, AI_CAPABILITY_JSON
];

/** 推理档位：off/auto 不发参数，low/medium/high 按厂商映射 */
const REASONING_LEVELS: string[] = [
  AI_REASONING_OFF, AI_REASONING_AUTO, AI_REASONING_LOW, AI_REASONING_MEDIUM, AI_REASONING_HIGH
];

class AiParams {
  tab: string = 'model';
}

@Entry
@Component
struct AiProfilesPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private activeTab: string = 'model';
  @State private isLoading: boolean = false;
  @State private loadError: string = '';

  @State private models: AiModelProfile[] = [];
  @State private prompts: AiPromptPreset[] = [];
  @State private tasks: AiTaskPreset[] = [];

  /* 新建/编辑弹窗 */
  @State private showEditor: boolean = false;
  @State private isNew: boolean = true;
  @State private editId: string = '';
  // 通用
  @State private fName: string = '';
  @State private fTaskType: string = 'summary';
  // 模型档案
  @State private fModelId: string = '';
  @State private fContextWindow: string = '8192';
  @State private fMaxOutput: string = '2048';
  @State private fProviderId: string = '';
  @State private fTemperature: string = '';
  @State private fTopP: string = '';
  @State private fReasoning: string = AI_REASONING_AUTO;
  @State private fCapabilities: string[] = [AI_CAPABILITY_CHAT];
  // 提示词 / 任务
  @State private fInstruction: string = '';
  @State private fModelProfileId: string = '';
  @State private fEnabled: boolean = true;
  @State private fIsDefault: boolean = false;

  /* 删除确认 */
  @State private deleteId: string = '';
  @State private deleteName: string = '';

  @State private providers: AiProviderConfig[] = [];

  private modelDao: ModelProfileDao | null = null;
  private promptDao: PromptPresetDao | null = null;
  private taskDao: TaskPresetDao | null = null;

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
    const params = router.getParams() as AiParams;
    if (params !== undefined && params !== null && params.tab !== undefined && params.tab.length > 0) {
      this.activeTab = params.tab;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.modelDao = new ModelProfileDao(store);
      this.promptDao = new PromptPresetDao(store);
      this.taskDao = new TaskPresetDao(store);
      return new ProviderProfileDao(store).all().then((list: AiProviderConfig[]): Promise<void> => {
        this.providers = list;
        return this.loadAll();
      });
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async loadAll(): Promise<void> {
    this.isLoading = true;
    this.loadError = '';
    try {
      if (this.modelDao !== null) {
        this.models = await this.modelDao.all();
      }
      if (this.promptDao !== null) {
        this.prompts = await this.promptDao.all();
      }
      if (this.taskDao !== null) {
        this.tasks = await this.taskDao.all();
      }
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
    } finally {
      this.isLoading = false;
    }
  }

  /** @State 数组元素变化不触发刷新，必须整数组替换（与交接手册 ForEach 教训一致） */
  private toggleCapability(cap: string): void {
    const idx: number = this.fCapabilities.indexOf(cap);
    const next: string[] = this.fCapabilities.slice();
    if (idx >= 0) {
      next.splice(idx, 1);
    } else {
      next.push(cap);
    }
    this.fCapabilities = next;
  }

  private countOf(key: string): number {
    if (key === 'model') {
      return this.models.length;
    }
    if (key === 'prompt') {
      return this.prompts.length;
    }
    return this.tasks.length;
  }

  private addLabel(): string {
    if (this.activeTab === 'model') {
      return '新建模型档案';
    }
    if (this.activeTab === 'prompt') {
      return '新建提示词';
    }
    return '新建任务预设';
  }

  private openNew(): void {
    this.isNew = true;
    this.editId = '';
    this.fName = '';
    this.fTaskType = this.activeTab === 'prompt' ? 'chat' : 'summary';
    this.fModelId = '';
    this.fContextWindow = '8192';
    this.fMaxOutput = '2048';
    this.fProviderId = this.providers.length > 0 ? this.providers[0].id : '';
    this.fTemperature = '';
    this.fTopP = '';
    this.fReasoning = AI_REASONING_AUTO;
    this.fCapabilities = [AI_CAPABILITY_CHAT];
    this.fInstruction = '';
    this.fModelProfileId = '';
    this.fEnabled = true;
    this.fIsDefault = false;
    this.showEditor = true;
  }

  private openEditModel(m: AiModelProfile): void {
    this.isNew = false;
    this.editId = m.id;
    this.fName = m.displayName;
    this.fModelId = m.modelId;
    this.fContextWindow = `${m.contextWindow}`;
    this.fMaxOutput = `${m.maxOutputTokens}`;
    this.fProviderId = m.providerId;
    const p = m.paramsOrDefaults();
    this.fTemperature = p.temperature >= 0 ? `${p.temperature}` : '';
    this.fTopP = p.topP >= 0 ? `${p.topP}` : '';
    this.fReasoning = p.reasoningLevel;
    this.fCapabilities = m.capabilityList();
    this.fEnabled = m.enabled;
    this.showEditor = true;
  }

  private openEditPrompt(p: AiPromptPreset): void {
    if (p.builtIn) {
      ToastHelper.short('内置预设不可编辑');
      return;
    }
    this.isNew = false;
    this.editId = p.id;
    this.fName = p.name;
    this.fTaskType = p.taskType;
    this.fInstruction = p.instruction;
    this.fEnabled = p.enabled;
    this.showEditor = true;
  }

  private openEditTask(t: AiTaskPreset): void {
    this.isNew = false;
    this.editId = t.id;
    this.fName = t.name;
    this.fTaskType = t.taskType;
    this.fInstruction = t.promptTemplate;
    this.fModelProfileId = t.modelProfileId;
    this.fEnabled = t.enabled;
    this.fIsDefault = t.isDefault;
    this.showEditor = true;
  }

  private submit(): void {
    const name: string = this.fName.trim();
    if (name.length === 0) {
      ToastHelper.short('名称不能为空');
      return;
    }
    const now: number = Date.now();
    if (this.activeTab === 'model') {
      if (this.modelDao === null) {
        return;
      }
      const m = new AiModelProfile();
      m.id = this.isNew || this.editId.length === 0 ? `mp_${now}` : this.editId;
      m.displayName = name;
      m.modelId = this.fModelId.trim();
      if (m.modelId.length === 0) {
        ToastHelper.short('模型标识不能为空（如 deepseek-chat）');
        return;
      }
      const cw: number = parseInt(this.fContextWindow);
      const mo: number = parseInt(this.fMaxOutput);
      m.contextWindow = isNaN(cw) || cw <= 0 ? 8192 : cw;
      m.maxOutputTokens = isNaN(mo) || mo <= 0 ? 2048 : mo;
      m.providerId = this.fProviderId.trim();
      if (m.providerId.length === 0) {
        ToastHelper.short('请选择所属服务商（模型要挂到服务商才能发起请求）');
        return;
      }
      const params = defaultAiModelParams();
      if (this.fTemperature.trim().length > 0) {
        const t: number = Number.parseFloat(this.fTemperature);
        if (Number.isNaN(t) || t < 0 || t > 2) {
          ToastHelper.short('温度需在 0~2 之间');
          return;
        }
        params.temperature = t;
      }
      if (this.fTopP.trim().length > 0) {
        const tp: number = Number.parseFloat(this.fTopP);
        if (Number.isNaN(tp) || tp < 0 || tp > 1) {
          ToastHelper.short('top_p 需在 0~1 之间');
          return;
        }
        params.topP = tp;
      }
      params.reasoningLevel = this.fReasoning;
      m.setParams(params);
      m.setCapabilities(this.fCapabilities);
      m.enabled = this.fEnabled;
      m.sortNumber = this.models.length;
      m.createdAt = now;
      m.updatedAt = now;
      this.modelDao.upsert(m).then((): Promise<void> => this.loadAll()).then((): void => {
        this.showEditor = false;
        ToastHelper.short('已保存模型档案');
      }).catch((e: Error) => {
        ToastHelper.short(`保存失败：${e.message}`);
      });
    } else if (this.activeTab === 'prompt') {
      if (this.promptDao === null) {
        return;
      }
      if (this.fInstruction.trim().length === 0) {
        ToastHelper.short('提示词内容不能为空');
        return;
      }
      const p = new AiPromptPreset();
      p.id = this.isNew || this.editId.length === 0 ? `pp_${now}` : this.editId;
      p.name = name;
      p.taskType = this.fTaskType;
      p.instruction = this.fInstruction.trim();
      p.enabled = this.fEnabled;
      p.builtIn = false;
      p.sortNumber = this.prompts.length;
      p.createdAt = now;
      p.updatedAt = now;
      this.promptDao.upsert(p).then((): Promise<void> => this.loadAll()).then((): void => {
        this.showEditor = false;
        ToastHelper.short('已保存提示词');
      }).catch((e: Error) => {
        ToastHelper.short(`保存失败：${e.message}`);
      });
    } else {
      if (this.taskDao === null) {
        return;
      }
      if (this.fInstruction.trim().length === 0) {
        ToastHelper.short('提示模板不能为空');
        return;
      }
      const t = new AiTaskPreset();
      t.id = this.isNew || this.editId.length === 0 ? `tp_${now}` : this.editId;
      t.name = name;
      t.taskType = this.fTaskType;
      t.modelProfileId = this.fModelProfileId.trim();
      t.promptTemplate = this.fInstruction.trim();
      t.enabled = this.fEnabled;
      t.isDefault = this.fIsDefault;
      t.sortNumber = this.tasks.length;
      t.createdAt = now;
      t.updatedAt = now;
      this.taskDao.upsert(t).then((): Promise<void> | void => {
        if (this.taskDao !== null && t.isDefault) {
          return this.taskDao.clearDefaultExcept(t.taskType, t.id);
        }
        return;
      }).then((): Promise<void> => this.loadAll()).then((): void => {
        this.showEditor = false;
        ToastHelper.short('已保存任务预设');
      }).catch((e: Error) => {
        ToastHelper.short(`保存失败：${e.message}`);
      });
    }
  }

  /** 快速切换任务预设默认项（同一 taskType 只保留一条） */
  private toggleDefaultTask(t: AiTaskPreset): void {
    if (this.taskDao === null) {
      return;
    }
    this.taskDao.setDefault(t.id, t.taskType, !t.isDefault).then((): Promise<void> => this.loadAll())
      .then((): void => {
        ToastHelper.short(!t.isDefault ? '已设为默认预设' : '已取消默认');
      }).catch((e: Error): void => {
        ToastHelper.short(`操作失败：${e.message}`);
      });
  }

  private doDelete(): void {
    const id: string = this.deleteId;
    this.deleteId = '';
    this.deleteName = '';
    let op: Promise<void> | null = null;
    if (this.activeTab === 'model' && this.modelDao !== null) {
      op = this.modelDao.deleteById(id);
    } else if (this.activeTab === 'prompt' && this.promptDao !== null) {
      op = this.promptDao.deleteCustom(id);
    } else if (this.taskDao !== null) {
      op = this.taskDao.deleteById(id);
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
              if (this.activeTab === 'model') {
                this.modelTab()
              } else if (this.activeTab === 'prompt') {
                this.promptTab()
              } else {
                this.taskTab()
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
      .title('AI 预设', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showEditor) {
        BottomSheet({
          show: true,
          title: this.isNew ? this.addLabel() : '编辑',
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
      Stack() {
          HIcon({ name: 'add', iconSize: 22,
            color: this.colors.onPrimary })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription(this.addLabel())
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
  tabBar() {
    Row() {
      ForEach(AI_TABS, (t: AiTab) => {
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
      }, (t: AiTab) => t.key)
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 4 })
    .backgroundColor(this.colors.surface)
  }

  /* ─────────── 模型档案 ─────────── */

  @Builder
  modelTab() {
    if (this.models.length === 0) {
      this.emptyView('还没有模型档案\n模型档案记录「模型标识 + 上下文窗口 + 输出上限」，供任务预设引用')
    } else {
      ForEach(this.models, (m: AiModelProfile) => {
        Column() {
          Row() {
            Column() {
              Text(m.displayName.length > 0 ? m.displayName : '(未命名)')
                .fontSize(HMOS_FONT_BODY_L)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.colors.onSurface)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Text(m.modelId)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .margin({ top: 2 })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Text('编辑')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.primary)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 10, right: 10 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
              .onClick((): void => {
                this.openEditModel(m);
              })
              .hoverEffect(HoverEffect.Highlight)
          }
          .width('100%')
          Row() {
            Text(`上下文 ${m.contextWindow} · 输出 ${m.maxOutputTokens} · 温度 ${
              m.paramsOrDefaults().temperature >= 0 ? m.paramsOrDefaults().temperature : '默认'
            } · ${m.capabilityList().join('/')}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('删除')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.error)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 10, right: 10 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
              .onClick((): void => {
                this.deleteId = m.id;
                this.deleteName = m.displayName;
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
      }, (m: AiModelProfile) => `${m.id}_${m.enabled ? 1 : 0}_${m.updatedAt}`)
    }
  }

  /* ─────────── 提示词 ─────────── */

  @Builder
  promptTab() {
    if (this.prompts.length === 0) {
      this.emptyView('还没有提示词预设\n提示词决定任务的指令内容（如摘要时要求「用三句话概括」）')
    } else {
      ForEach(this.prompts, (p: AiPromptPreset) => {
        Column() {
          Row() {
            Text(p.taskType)
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.secondary)
              .height(20)
              .padding({ left: 6, right: 6 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.secondary, 0.12))
            Text(p.name.length > 0 ? p.name : '(未命名)')
              .fontSize(HMOS_FONT_BODY_L)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .margin({ left: 8 })
            if (p.builtIn) {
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
          Text(p.instruction)
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 6 })
          if (!p.builtIn) {
            Row() {
              Blank()
              Text('编辑')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .height(28)
                .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .padding({ left: 10, right: 10 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
                .onClick((): void => {
                  this.openEditPrompt(p);
                })
                .hoverEffect(HoverEffect.Highlight)
              Text('删除')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.error)
                .height(28)
                .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .padding({ left: 10, right: 10 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
                .margin({ left: 8 })
                .onClick((): void => {
                  this.deleteId = p.id;
                  this.deleteName = p.name;
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .margin({ top: 8 })
          }
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }, (p: AiPromptPreset) => `${p.id}_${p.enabled ? 1 : 0}_${p.updatedAt}`)
    }
  }

  /* ─────────── 任务预设 ─────────── */

  @Builder
  taskTab() {
    if (this.tasks.length === 0) {
      this.emptyView('还没有任务预设\n任务预设 = 任务类型 + 用哪个模型档案 + 提示模板（摘要等批处理用）')
    } else {
      ForEach(this.tasks, (t: AiTaskPreset) => {
        Column() {
          Row() {
            Text(t.taskType)
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.secondary)
              .height(20)
              .padding({ left: 6, right: 6 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.secondary, 0.12))
            Text(t.name.length > 0 ? t.name : '(未命名)')
              .fontSize(HMOS_FONT_BODY_L)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.colors.onSurface)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .margin({ left: 8 })
            if (t.isDefault) {
              Text('默认')
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.primary)
                .height(20)
                .padding({ left: 6, right: 6 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
            }
          }
          .width('100%')
          Text(t.promptTemplate)
            .fontSize(HMOS_FONT_BODY_S)
            .fontColor(this.colors.onSurfaceVariant)
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 6 })
          Row() {
            Text(t.modelProfileId.length > 0 ? `模型档案 ${t.modelProfileId}` : '未指定模型档案')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(t.isDefault ? '取消默认' : '设为默认')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.primary)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 10, right: 10 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
              .onClick((): void => {
                this.toggleDefaultTask(t);
              })
              .hoverEffect(HoverEffect.Highlight)
            Text('编辑')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.primary)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 10, right: 10 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
              .margin({ left: 8 })
              .onClick((): void => {
                this.openEditTask(t);
              })
              .hoverEffect(HoverEffect.Highlight)
            Text('删除')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.error)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 10, right: 10 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
              .margin({ left: 8 })
              .onClick((): void => {
                this.deleteId = t.id;
                this.deleteName = t.name;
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
      }, (t: AiTaskPreset) => `${t.id}_${t.enabled ? 1 : 0}_${t.isDefault ? 1 : 0}_${t.updatedAt}`)
    }
  }

  @Builder
  emptyView(text: string) {
    Column() {
      HIcon({ name: 'wand_and_stars', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 10 })
      Text(text)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 64 })
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  noteCard() {
    Column() {
      Text('说明')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('· 模型档案已接入调用侧：AI 对话/知识抽取按默认模型名匹配档案，应用服务商、温度、top_p、输出上限与推理档位\n'
        + '· 任务预设按 taskType 优先取 isDefault 的启用项；摘要任务已接入\n'
        + '· 内置提示词不可编辑/删除（防止误改默认行为）')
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

        Scroll() {
          Column() {
            this.field('名称', this.fName, '如：DeepSeek 主模型 / 三句话概括', (v: string): void => {
              this.fName = v;
  })

            if (this.activeTab === 'model') {
              Text('所属服务商')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 6 })
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.providers, (p: AiProviderConfig): void => {
                  Text(p.name.length > 0 ? p.name : p.id)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.fProviderId === p.id ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                    .height(28)
                    .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                    .padding({ left: 10, right: 10 })
                    .borderRadius(HMOS_RADIUS_TAG)
                    .backgroundColor(this.fProviderId === p.id ? this.colors.primary : this.colors.surfaceContainer)
                    .margin({ right: 6, bottom: 6 })
                    .onClick((): void => {
                      this.fProviderId = p.id;
  })
                    .hoverEffect(HoverEffect.Highlight)
                }, (p: AiProviderConfig): string => p.id)
   }
              .width('100%')
              if (this.providers.length === 0) {
                Text('还没有服务商，请先在「AI 设置」里新增')
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(this.colors.error)
                  .width('100%')
                  .margin({ bottom: 6 })
   }
              this.field('模型标识', this.fModelId, 'deepseek-chat', (v: string): void => {
                this.fModelId = v;
  })
              this.field('上下文窗口（token）', this.fContextWindow, '8192',
                (v: string): void => {
                  this.fContextWindow = v;
  })
              this.field('输出上限（token）', this.fMaxOutput, '2048', (v: string): void => {
                this.fMaxOutput = v;
  })
              this.field('温度（0~2，留空用服务商默认）', this.fTemperature, '0.7', (v: string): void => {
                this.fTemperature = v;
  })
              this.field('top_p（0~1，留空不发）', this.fTopP, '0.9', (v: string): void => {
                this.fTopP = v;
  })
              Text('能力位')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 6 })
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(CAPABILITIES, (cap: string): void => {
                  Text(cap)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.fCapabilities.indexOf(cap) >= 0 ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                    .height(28)
                    .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                    .padding({ left: 10, right: 10 })
                    .borderRadius(HMOS_RADIUS_TAG)
                    .backgroundColor(this.fCapabilities.indexOf(cap) >= 0 ? this.colors.primary : this.colors.surfaceContainer)
                    .margin({ right: 6, bottom: 6 })
                    .onClick((): void => {
                      this.toggleCapability(cap);
  })
                    .hoverEffect(HoverEffect.Highlight)
                }, (cap: string): string => cap)
   }
              .width('100%')
              Text('推理档位（off/auto 不发参数）')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 6 })
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(REASONING_LEVELS, (level: string): void => {
                  Text(level)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.fReasoning === level ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                    .height(28)
                    .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                    .padding({ left: 10, right: 10 })
                    .borderRadius(HMOS_RADIUS_TAG)
                    .backgroundColor(this.fReasoning === level ? this.colors.primary : this.colors.surfaceContainer)
                    .margin({ right: 6, bottom: 6 })
                    .onClick((): void => {
                      this.fReasoning = level;
  })
                    .hoverEffect(HoverEffect.Highlight)
                }, (level: string): string => level)
   }
              .width('100%')
            } else {
              Text('任务类型')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 6 })
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.activeTab === 'prompt' ? PROMPT_TASK_TYPES : TASK_TYPES, (t: string) => {
                  Text(t)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.fTaskType === t ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                    .height(28)
                    .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                    .padding({ left: 12, right: 12 })
                    .borderRadius(HMOS_RADIUS_CARD)
                    .backgroundColor(this.fTaskType === t ? this.colors.primary : this.colors.surfaceContainer)
                    .margin({ right: 6, bottom: 6 })
                    .onClick((): void => {
                      this.fTaskType = t;
  })
                    .hoverEffect(HoverEffect.Highlight)
                }, (t: string) => t)
   }
              .width('100%')
              .margin({ bottom: 10 })

              if (this.activeTab === 'task') {
                this.field('模型档案 ID（可空）', this.fModelProfileId, '留空则用默认模型', (v: string): void => {
                  this.fModelProfileId = v;
  })
   }

              Text(this.activeTab === 'prompt' ? '提示词内容' : '提示模板')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 4 })
              TextArea({ text: this.fInstruction, placeholder: '例如：用三句话概括下面这段内容，不要添加原文没有的信息。' })
                .height(130)
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .placeholderColor(this.colors.onSurfaceVariant)
                .backgroundColor(this.colors.surfaceContainer)
                .borderRadius(HMOS_RADIUS_BUTTON)
                .width('100%')
                .onChange((v: string): void => {
                  this.fInstruction = v;
  })
   }

            Row() {
              Text('启用')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.fEnabled })
                .selectedColor(switchSelectedColor(this.colors))
                .switchPointColor(switchPointColor(this.colors))
                .switchStyle(switchStyleFor(this.colors))
                .onChange((isOn: boolean): void => {
                  this.fEnabled = isOn;
                })
            }
            .width('100%')
            .height(HMOS_TOUCH_TARGET_MIN)
            .margin({ top: 8 })

            if (this.activeTab === 'task') {
              Row() {
                Text('设为该任务类型的默认预设')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                  .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.fIsDefault })
                  .selectedColor(switchSelectedColor(this.colors))
                  .switchPointColor(switchPointColor(this.colors))
                  .switchStyle(switchStyleFor(this.colors))
                  .onChange((isOn: boolean): void => {
                    this.fIsDefault = isOn;
                  })
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
            }
            }
          .width('100%')
   }
        .constraintSize({ maxHeight: 460 })
        .scrollBar(BarState.Off)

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

  @Builder
  field(label: string, value: string, placeholder: string, onChange: (v: string) => void) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 4 })
      TextInput({ text: value, placeholder: placeholder })
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .width('100%')
        .onChange(onChange)
    }
    .width('100%')
    .margin({ bottom: 10 })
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
