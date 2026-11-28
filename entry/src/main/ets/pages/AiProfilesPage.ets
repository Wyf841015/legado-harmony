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
 * 未覆盖（如实标注）：这些预设目前只做「存」与「管」，AI 对话/摘要的调用侧
 *   仍用 AiSettingsPage 里的默认模型名 —— 要把预设接进调用链，需要在
 *   AiTaskRunner 侧按 taskType 选预设，属下一步。
 */
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { ModelProfileDao, PromptPresetDao, TaskPresetDao } from '../data/dao/AiProfileDao';
import { AiModelProfile } from '../core/AiModelProfile';
import { AiPromptPreset } from '../core/AiPromptPreset';
import { AiTaskPreset } from '../core/AiTaskPreset';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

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
  // 提示词 / 任务
  @State private fInstruction: string = '';
  @State private fModelProfileId: string = '';

  /* 删除确认 */
  @State private deleteId: string = '';
  @State private deleteName: string = '';

  private modelDao: ModelProfileDao | null = null;
  private promptDao: PromptPresetDao | null = null;
  private taskDao: TaskPresetDao | null = null;

  aboutToAppear(): void {
    const params = router.getParams() as AiParams;
    if (params !== undefined && params !== null && params.tab !== undefined && params.tab.length > 0) {
      this.activeTab = params.tab;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.modelDao = new ModelProfileDao(store);
      this.promptDao = new PromptPresetDao(store);
      this.taskDao = new TaskPresetDao(store);
      return this.loadAll();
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
    this.fTaskType = 'summary';
    this.fModelId = '';
    this.fContextWindow = '8192';
    this.fMaxOutput = '2048';
    this.fInstruction = '';
    this.fModelProfileId = '';
    this.showEditor = true;
  }

  private openEditModel(m: AiModelProfile): void {
    this.isNew = false;
    this.editId = m.id;
    this.fName = m.displayName;
    this.fModelId = m.modelId;
    this.fContextWindow = `${m.contextWindow}`;
    this.fMaxOutput = `${m.maxOutputTokens}`;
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
    this.showEditor = true;
  }

  private openEditTask(t: AiTaskPreset): void {
    this.isNew = false;
    this.editId = t.id;
    this.fName = t.name;
    this.fTaskType = t.taskType;
    this.fInstruction = t.promptTemplate;
    this.fModelProfileId = t.modelProfileId;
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
      m.enabled = true;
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
      p.enabled = true;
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
      t.enabled = true;
      t.isDefault = false;
      t.sortNumber = this.tasks.length;
      t.createdAt = now;
      t.updatedAt = now;
      this.taskDao.upsert(t).then((): Promise<void> => this.loadAll()).then((): void => {
        this.showEditor = false;
        ToastHelper.short('已保存任务预设');
      }).catch((e: Error) => {
        ToastHelper.short(`保存失败：${e.message}`);
      });
    }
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

  build() {
    Stack() {
      Column() {
        this.topBar()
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

      if (this.showEditor) {
        this.editorOverlay()
      } else if (this.deleteId.length > 0) {
        this.deleteOverlay()
      }
    }
    .width('100%')
    .height('100%')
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
      Text('AI 预设')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .margin({ left: 4 })
      Blank()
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
        .onClick((): void => {
          this.activeTab = t.key;
        })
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
          }
          .width('100%')
          Row() {
            Text(`上下文 ${m.contextWindow} · 输出上限 ${m.maxOutputTokens}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .layoutWeight(1)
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
          }
          .width('100%')
          .margin({ top: 8 })
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }, (m: AiModelProfile) => m.id)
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
      }, (p: AiPromptPreset) => p.id)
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
            Text('编辑')
              .fontSize(HMOS_FONT_CAPTION_L)
              .fontColor(this.colors.primary)
              .height(28)
              .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
              .padding({ left: 10, right: 10 })
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
              .onClick((): void => {
                this.openEditTask(t);
              })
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
          }
          .width('100%')
          .margin({ top: 8 })
        }
        .width('100%')
        .padding(HMOS_GAP_CARD)
        .margin({ bottom: 8 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(this.colors.surfaceContainerLow)
      }, (t: AiTaskPreset) => t.id)
    }
  }

  @Builder
  emptyView(text: string) {
    Column() {
      Text('\u2726')
        .fontSize(48)
        .fontColor(this.colors.onSurfaceVariant)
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
      Text('· 三张表当前只做「存与管理」，AI 对话/摘要的调用侧仍用 AI 设置里的默认模型名\n'
        + '· 把它们接进调用链需要在 AiTaskRunner 侧按 taskType 选预设，属下一步\n'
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

  @Builder
  editorOverlay() {
    Column() {
      Column() {
        Text(this.isNew ? this.addLabel() : '编辑')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 12 })

        Scroll() {
          Column() {
            this.field('名称', this.fName, '如：DeepSeek 主模型 / 三句话概括', (v: string): void => {
              this.fName = v;
            })

            if (this.activeTab === 'model') {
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
            } else {
              Text('任务类型')
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .width('100%')
                .margin({ bottom: 6 })
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(TASK_TYPES, (t: string) => {
                  Text(t)
                    .fontSize(HMOS_FONT_CAPTION_L)
                    .fontColor(this.fTaskType === t ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                    .height(28)
                    .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                    .padding({ left: 12, right: 12 })
                    .borderRadius(16)
                    .backgroundColor(this.fTaskType === t ? this.colors.primary : this.colors.surfaceContainer)
                    .margin({ right: 6, bottom: 6 })
                    .onClick((): void => {
                      this.fTaskType = t;
                    })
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
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 380 })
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
        }
        .width('100%')
        .margin({ top: 12 })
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

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text('删除确认')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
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
