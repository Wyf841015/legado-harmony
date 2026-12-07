/**
 * 云 TTS 引擎（设置 → 更多 → 语音设置 → 云引擎 / 上游 MainRouteCloudTtsEngines）。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   ui/book/readAloud/CloudTtsEnginesActivity.kt（MainRouteCloudTtsEngines）
 *
 * 本页管两件相关的事（上游也是同一个页面里展开）：
 *   ① 云引擎：provider + baseUrl + 凭据 + model（表 cloud_tts_engines）
 *   ② 每个引擎下的音色（表 read_aloud_voices，实体是 core/ReadAloudSpeech.ets 的 ReadAloudSpeech）
 *
 * provider 取值直接来自 readaloud/TtsEngine.ets 的 CloudTtsProvider 枚举
 * （OPENAI_SPEECH / AZURE_SPEECH / GEMINI_TTS / MIMO / VOLCENGINE / ALIBABA_CLOUD / AWS_POLLY），
 * 不自己编一套字符串，避免和引擎实现侧对不上。
 *
 * 凭据安全：apiKey / secretKey 只落库、只回传给引擎构造。
 *   · 列表里打码显示（只露首尾）
 *   · 编辑框里用 password 类型
 *   · 不写日志、不导出
 *
 * 说明：本页只负责「配置」。要让朗读真正用上云引擎，需要 ReadAloudController 侧
 * 按 engineId 构造 CloudTtsEngine —— 那部分已有实现，本页把配置补齐即可。
 */
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { CloudTtsEngineDao, ReadAloudVoiceDao } from '../data/dao/TtsDao';
import { CloudTtsEngineEntity } from '../core/CloudTtsEngineEntity';
import { ReadAloudSpeech } from '../core/ReadAloudSpeech';
import { CloudTtsProvider } from '../readaloud/TtsEngine';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import { exportCloudTtsJson, parseCloudTtsJson } from '../viewmodel/CloudTtsIo';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** CloudTtsProvider 枚举 → 可选项（显示名 + 枚举值），与 readaloud/TtsEngine.ets 保持唯一来源 */
class ProviderOption {
  label: string = '';
  /** CloudTtsProvider 是字符串枚举（'openai_speech' 等），不是数字 */
  value: string = '';

  constructor(label: string, value: string) {
    this.label = label;
    this.value = value;
  }
}

const PROVIDER_OPTIONS: ProviderOption[] = [
  new ProviderOption('OpenAI Speech', CloudTtsProvider.OPENAI_SPEECH),
  new ProviderOption('Azure Speech', CloudTtsProvider.AZURE_SPEECH),
  new ProviderOption('Gemini TTS', CloudTtsProvider.GEMINI_TTS),
  new ProviderOption('MiMo', CloudTtsProvider.MIMO),
  new ProviderOption('火山引擎', CloudTtsProvider.VOLCENGINE),
  new ProviderOption('阿里云', CloudTtsProvider.ALIBABA_CLOUD),
  new ProviderOption('AWS Polly', CloudTtsProvider.AWS_POLLY)
];

/** 打码：只露首 3 + 尾 3 */
function mask(secret: string): string {
  if (secret.length === 0) {
    return '未配置';
  }
  if (secret.length <= 8) {
    return '••••••';
  }
  return `${secret.substring(0, 3)}••••${secret.substring(secret.length - 3)}`;
}

/** provider 枚举值 → 显示名 */
function providerLabel(value: string): string {
  for (let i = 0; i < PROVIDER_OPTIONS.length; i++) {
    if (PROVIDER_OPTIONS[i].value === value) {
      return PROVIDER_OPTIONS[i].label;
    }
  }
  return value.length > 0 ? value : '未指定';
}

class EngineBundle {
  engine: CloudTtsEngineEntity | null = null;
  voices: ReadAloudSpeech[] = [];

  constructor(engine: CloudTtsEngineEntity | null, voices: ReadAloudSpeech[]) {
    this.engine = engine;
    this.voices = voices;
  }
}

@Entry
@Component
struct CloudTtsEnginesPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bundles: EngineBundle[] = [];
  @State private isLoading: boolean = false;
  @State private loadError: string = '';
  @State private expandedId: string = '';

  /* 编辑弹窗 */
  @State private showEditor: boolean = false;
  @State private isNew: boolean = true;
  @State private editId: string = '';
  @State private fName: string = '';
  @State private fProviderIdx: number = 0;
  @State private fBaseUrl: string = '';
  @State private fApiKey: string = '';
  @State private fSecretKey: string = '';
  @State private fRegion: string = '';
  @State private fAppId: string = '';
  @State private fModel: string = '';

  /* 音色新建 */
  @State private showVoiceEditor: boolean = false;
  @State private voiceEngineId: string = '';
  @State private vSpeakerId: string = '';
  @State private vDisplayName: string = '';

  /* 删除确认 */
  @State private deleteId: string = '';
  @State private deleteName: string = '';

  private engineDao: CloudTtsEngineDao | null = null;
  private voiceDao: ReadAloudVoiceDao | null = null;

  aboutToAppear(): void {
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.engineDao = new CloudTtsEngineDao(store);
      this.voiceDao = new ReadAloudVoiceDao(store);
      return this.load();
    }).catch((e: Error) => {
      ToastHelper.short(`加载失败：${e.message}`);
    });
  }

  private async load(): Promise<void> {
    if (this.engineDao === null || this.voiceDao === null) {
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      const engines: CloudTtsEngineEntity[] = await this.engineDao.all();
      const out: EngineBundle[] = [];
      for (let i = 0; i < engines.length; i++) {
        const vs: ReadAloudSpeech[] = await this.voiceDao.list(engines[i].id);
        out.push(new EngineBundle(engines[i], vs));
      }
      this.bundles = out;
    } catch (raw) {
      this.loadError = raw instanceof Error ? raw.message : String(raw);
      this.bundles = [];
    } finally {
      this.isLoading = false;
    }
  }

  /** 导出引擎 + 音色配置；密钥一律不写进文件（安全约定） */
  private async exportConfig(): Promise<void> {
    if (this.engineDao === null || this.voiceDao === null) {
      ToastHelper.short('数据库未就绪');
      return;
    }
    try {
      const engines: CloudTtsEngineEntity[] = await this.engineDao.all();
      const voices: ReadAloudSpeech[] = await this.voiceDao.list('');
      const text: string = exportCloudTtsJson(engines, voices);
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      opts.newFileNames = [`cloud_tts_${Date.now()}.json`];
      const uris: string[] = await new picker.DocumentViewPicker(ctx).save(opts);
      if (uris.length === 0) {
        return;
      }
      const file: fs.File = fs.openSync(uris[0],
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file);
      }
      ToastHelper.short(`已导出 ${engines.length} 引擎 / ${voices.length} 音色（不含密钥）`);
    } catch (raw) {
      ToastHelper.short('导出失败：' + (raw instanceof Error ? raw.message : String(raw)));
    }
  }

  /** 导入配置：同 id 覆盖；文件里为空的密钥保留本机已配置的值，不会被清掉 */
  private async importConfig(): Promise<void> {
    if (this.engineDao === null || this.voiceDao === null) {
      ToastHelper.short('数据库未就绪');
      return;
    }
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['.json'];
      const selected: string[] = await new picker.DocumentViewPicker(ctx).select(opts);
      if (selected.length === 0) {
        return;
      }
      const file: fs.File = fs.openSync(selected[0], fs.OpenMode.READ_ONLY);
      let text: string = '';
      try {
        const stat: fs.Stat = fs.statSync(file.fd);
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        const readLen: number = fs.readSync(file.fd, buf);
        const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
        text = decoder.decodeToString(new Uint8Array(buf.slice(0, readLen)));
      } finally {
        fs.closeSync(file);
      }
      const result = parseCloudTtsJson(text);
      if (!result.ok || result.total === 0) {
        ToastHelper.short('导入失败：' + (result.error.length > 0 ? result.error : '没有可导入的数据'));
        return;
      }
      // 导出文件不含密钥：同 id 覆盖时保留本机已有密钥，避免「导入一次就被清空」
      const existing: CloudTtsEngineEntity[] = await this.engineDao.all();
      const byId: Map<string, CloudTtsEngineEntity> = new Map<string, CloudTtsEngineEntity>();
      for (let i = 0; i < existing.length; i++) {
        byId.set(existing[i].id, existing[i]);
      }
      for (let i = 0; i < result.engines.length; i++) {
        const e: CloudTtsEngineEntity = result.engines[i];
        const old: CloudTtsEngineEntity | undefined = byId.get(e.id);
        if (old !== undefined) {
          if (e.apiKey.length === 0) {
            e.apiKey = old.apiKey;
          }
          if (e.secretKey.length === 0) {
            e.secretKey = old.secretKey;
          }
        }
        await this.engineDao.upsert(e);
      }
      for (let i = 0; i < result.voices.length; i++) {
        await this.voiceDao.upsert(result.voices[i]);
      }
      await this.load();
      ToastHelper.short(`已导入 ${result.engines.length} 引擎 / ${result.voices.length} 音色` +
        (result.skipped > 0 ? `，跳过 ${result.skipped} 条坏数据` : '') + '；请检查密钥');
    } catch (raw) {
      ToastHelper.short('导入失败：' + (raw instanceof Error ? raw.message : String(raw)));
    }
  }

  private openNew(): void {
    this.isNew = true;
    this.editId = '';
    this.fName = '';
    this.fProviderIdx = 0;
    this.fBaseUrl = '';
    this.fApiKey = '';
    this.fSecretKey = '';
    this.fRegion = '';
    this.fAppId = '';
    this.fModel = '';
    this.showEditor = true;
  }

  private openEdit(e: CloudTtsEngineEntity): void {
    this.isNew = false;
    this.editId = e.id;
    this.fName = e.name;
    const pv: string = e.provider;
    let idx: number = 0;
    for (let i = 0; i < PROVIDER_OPTIONS.length; i++) {
      if (PROVIDER_OPTIONS[i].value === pv) {
        idx = i;
        break;
      }
    }
    this.fProviderIdx = idx;
    this.fBaseUrl = e.baseUrl;
    this.fApiKey = e.apiKey;
    this.fSecretKey = e.secretKey;
    this.fRegion = e.region;
    this.fAppId = e.appId;
    this.fModel = e.model;
    this.showEditor = true;
  }

  private submit(): void {
    if (this.engineDao === null) {
      return;
    }
    const name: string = this.fName.trim();
    if (name.length === 0) {
      ToastHelper.short('引擎名称不能为空');
      return;
    }
    const now: number = Date.now();
    const e = new CloudTtsEngineEntity();
    e.id = this.isNew || this.editId.length === 0 ? `ctts_${now}` : this.editId;
    e.name = name;
    e.provider = PROVIDER_OPTIONS[this.fProviderIdx].value;
    e.baseUrl = this.fBaseUrl.trim();
    e.apiKey = this.fApiKey.trim();
    e.secretKey = this.fSecretKey.trim();
    e.region = this.fRegion.trim();
    e.appId = this.fAppId.trim();
    e.model = this.fModel.trim();
    e.optionsJson = '';
    e.enabled = true;
    e.createdAt = now;
    e.updatedAt = now;
    this.engineDao.upsert(e).then((): Promise<void> => this.load()).then((): void => {
      this.showEditor = false;
      ToastHelper.short('已保存引擎');
    }).catch((err: Error) => {
      ToastHelper.short(`保存失败：${err.message}`);
    });
  }

  private toggleEngine(e: CloudTtsEngineEntity): void {
    if (this.engineDao === null) {
      return;
    }
    this.engineDao.setEnabled(e.id, !e.enabled).then((): Promise<void> => this.load())
      .catch((err: Error) => {
        ToastHelper.short(`操作失败：${err.message}`);
      });
  }

  private doDelete(): void {
    if (this.engineDao === null) {
      return;
    }
    const id: string = this.deleteId;
    this.deleteId = '';
    this.deleteName = '';
    this.engineDao.deleteById(id).then((): Promise<void> => this.load()).then((): void => {
      ToastHelper.short('已删除引擎及其音色');
    }).catch((err: Error) => {
      ToastHelper.short(`删除失败：${err.message}`);
    });
  }

  /* ── 音色 ── */

  private openVoiceNew(engineId: string): void {
    this.voiceEngineId = engineId;
    this.vSpeakerId = '';
    this.vDisplayName = '';
    this.showVoiceEditor = true;
  }

  private submitVoice(): void {
    if (this.voiceDao === null) {
      return;
    }
    const speaker: string = this.vSpeakerId.trim();
    const dn: string = this.vDisplayName.trim();
    if (speaker.length === 0) {
      ToastHelper.short('音色标识（speakerId）不能为空');
      return;
    }
    const now: number = Date.now();
    const v = new ReadAloudSpeech();
    v.id = `rav_${now}`;
    v.engineType = 'CLOUD';
    v.engineId = this.voiceEngineId;
    v.speakerId = speaker;
    v.displayName = dn.length > 0 ? dn : speaker;
    v.traitsJson = '';
    v.emotionCatalogJson = '';
    v.managedBy = 'user';
    v.enabled = true;
    v.available = true;
    v.excluded = false;
    v.revision = 1;
    v.createdAt = now;
    v.updatedAt = now;
    this.voiceDao.upsert(v).then((): Promise<void> => this.load()).then((): void => {
      this.showVoiceEditor = false;
      ToastHelper.short('已添加音色');
    }).catch((e: Error) => {
      ToastHelper.short(`添加失败：${e.message}`);
    });
  }

  private deleteVoice(v: ReadAloudSpeech): void {
    if (this.voiceDao === null) {
      return;
    }
    this.voiceDao.deleteById(v.id).then((): Promise<void> => this.load()).then((): void => {
      ToastHelper.short('已移除音色');
    }).catch((e: Error) => {
      ToastHelper.short(`移除失败：${e.message}`);
    });
  }

  private voiceCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.bundles.length; i++) {
      n += this.bundles[i].voices.length;
    }
    return n;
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
    if (this.showVoiceEditor) {
      this.showVoiceEditor = false;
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
              this.summaryCard()

              if (this.bundles.length === 0) {
                this.emptyCard()
              } else {
                ForEach(this.bundles, (b: EngineBundle) => {
                  this.engineCard(b)
                }, (b: EngineBundle) => b.engine !== null ? b.engine.id : '?')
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
      .title('云 TTS 引擎', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showEditor) {
        this.editorOverlay()
      } else if (this.showVoiceEditor) {
        this.voiceEditorOverlay()
      } else if (this.deleteId.length > 0) {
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
      Text('导入')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .padding({ left: 6, right: 6 })
        .height(CIRCLE_BTN_SIZE)
        .onClick((): void => {
          this.importConfig();
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('导出')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .padding({ left: 6, right: 6 })
        .height(CIRCLE_BTN_SIZE)
        .onClick((): void => {
          this.exportConfig();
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
        .accessibilityDescription('新建云引擎')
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
  summaryCard() {
    Column() {
      Row() {
        Column() {
          Text(`${this.bundles.length}`)
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.onSurface)
          Text('云引擎')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Column() {
          Text(`${this.voiceCount()}`)
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.primary)
          Text('音色')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      Text('支持 OpenAI Speech / Azure / Gemini / MiMo / 火山 / 阿里云 / AWS Polly。\n'
        + '音色加好后，「书籍语音绑定」的音色选择器会直接列出来。')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 8 })
        .lineHeight(17)
      if (this.loadError.length > 0) {
        Text(this.loadError)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.error)
          .width('100%')
          .margin({ top: 6 })
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  engineCard(b: EngineBundle) {
    if (b.engine !== null) {
      Column() {
        Row() {
          Column() {
            Row() {
              Text(b.engine.name.length > 0 ? b.engine.name : '(未命名)')
                .fontSize(HMOS_FONT_BODY_L)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.colors.onSurface)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text(providerLabel(b.engine.provider))
                .fontSize(HMOS_FONT_CAPTION_L)
                .fontColor(this.colors.secondary)
                .height(20)
                .padding({ left: 6, right: 6 })
                .borderRadius(HMOS_RADIUS_TAG)
                .backgroundColor(Md3ColorScheme.withAlpha(this.colors.secondary, 0.12))
                .margin({ left: 6 })
              if (!b.engine.enabled) {
                Text('已停用')
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.colors.onSurfaceVariant)
                  .height(20)
                  .padding({ left: 6, right: 6 })
                  .borderRadius(HMOS_RADIUS_TAG)
                  .backgroundColor(this.colors.surfaceContainerHigh)
                  .margin({ left: 4 })
              }
            }
            .width('100%')
            Text(`API Key ${mask(b.engine.apiKey)}`
              + (b.engine.model.length > 0 ? ` · 模型 ${b.engine.model}` : '')
              + ` · ${b.voices.length} 个音色`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 4 })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')

        Row() {
          Text(b.engine.enabled ? '停用' : '启用')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .height(28)
            .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 10, right: 10 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(this.colors.surfaceContainer)
            .onClick((): void => {
              this.toggleEngine(b.engine as CloudTtsEngineEntity);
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
              this.openEdit(b.engine as CloudTtsEngineEntity);
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('加音色')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.tertiary)
            .height(28)
            .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 10, right: 10 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.tertiary, 0.10))
            .margin({ left: 8 })
            .onClick((): void => {
              this.openVoiceNew(b.engine !== null ? b.engine.id : '');
            })
            .hoverEffect(HoverEffect.Highlight)
          Blank()
          Text('删除')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.error)
            .height(28)
            .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
            .padding({ left: 10, right: 10 })
            .borderRadius(HMOS_RADIUS_TAG)
            .backgroundColor(Md3ColorScheme.withAlpha(this.colors.error, 0.10))
            .onClick((): void => {
              this.deleteId = b.engine !== null ? b.engine.id : '';
              this.deleteName = b.engine !== null ? b.engine.name : '';
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 10 })

        if (b.voices.length > 0) {
          Divider()
            .color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
            .margin({ top: 10, bottom: 8 })
          ForEach(b.voices, (v: ReadAloudSpeech) => {
            Row() {
              Text(v.displayName.length > 0 ? v.displayName : v.speakerId)
                .fontSize(HMOS_FONT_BODY_S)
                .fontColor(this.colors.onSurface)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text(v.speakerId)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.onSurfaceVariant)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Stack() {
                  HIcon({ name: 'close', iconSize: 20,
                    color: this.colors.onSurfaceVariant })
                }
                .animation({ duration: 150, curve: Curve.FastOutSlowIn })
                .width(28)
                .height(28)
                .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .accessibilityDescription('移除音色')
                .onClick((): void => {
                  this.deleteVoice(v);
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .padding({ top: 4, bottom: 4 })
          }, (v: ReadAloudSpeech) => v.id)
        }
      }
      .width('100%')
      .padding(HMOS_GAP_CARD)
      .margin({ bottom: 8 })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.colors.surfaceContainerLow)
    }
  }

  @Builder
  emptyCard() {
    Column() {
      HIcon({ name: 'music', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 10 })
      Text('还没有云 TTS 引擎\n朗读会走系统 TTS；加上云引擎后可选更多音色')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
      Text('新建引擎')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(HMOS_TOUCH_TARGET_MIN)
        .padding({ left: 18, right: 18 })
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.10))
        .margin({ top: 14 })
        .onClick((): void => {
          this.openNew();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding({ top: 56, bottom: 56 })
    .alignItems(HorizontalAlign.Center)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
  }

  @Builder
  noteCard() {
    Column() {
      Text('凭据说明')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.tertiary)
        .width('100%')
        .margin({ bottom: 4 })
      Text('· API Key / Secret Key 只存在本机数据库，界面打码显示\n'
        + '· 不写日志、不随备份导出（备份只包含设置与书源）\n'
        + '· 删除引擎会连带删除它名下的音色')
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

  /* ── 引擎编辑弹窗 ── */

  @Builder
  editorOverlay() {
    Column() {
      Column() {
        Text(this.isNew ? '新建云引擎' : '编辑云引擎')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 12 })

        Scroll() {
          Column() {
            this.field('引擎名称', this.fName, '如：Azure 语音', false, (v: string): void => {
              this.fName = v;
            })

            Text('服务商')
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
              .width('100%')
              .margin({ bottom: 6 })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(PROVIDER_OPTIONS, (p: ProviderOption, idx: number) => {
                Text(p.label)
                  .fontSize(HMOS_FONT_CAPTION_L)
                  .fontColor(this.fProviderIdx === idx ? this.colors.onPrimary : this.colors.onSurfaceVariant)
                  .height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                  .padding({ left: 10, right: 10 })
                  .borderRadius(HMOS_RADIUS_CARD)
                  .backgroundColor(this.fProviderIdx === idx ? this.colors.primary : this.colors.surfaceContainer)
                  .margin({ right: 6, bottom: 6 })
                  .onClick((): void => {
                    this.fProviderIdx = idx;
                  })
                  .hoverEffect(HoverEffect.Highlight)
              }, (p: ProviderOption) => p.value)
            }
            .width('100%')
            .margin({ bottom: 10 })

            this.field('Base URL（可空）', this.fBaseUrl, '留空用服务商默认', false, (v: string): void => {
              this.fBaseUrl = v;
            })
            this.field('API Key', this.fApiKey, '必填（打码保存）', true, (v: string): void => {
              this.fApiKey = v;
            })
            this.field('Secret Key（部分服务商需要）', this.fSecretKey, '可空', true, (v: string): void => {
              this.fSecretKey = v;
            })
            this.field('区域 Region（可空）', this.fRegion, '如 eastasia', false, (v: string): void => {
              this.fRegion = v;
            })
            this.field('App ID（可空）', this.fAppId, '火山/阿里云等需要', false, (v: string): void => {
              this.fAppId = v;
            })
            this.field('模型（可空）', this.fModel, '如 tts-1 / neural', false, (v: string): void => {
              this.fModel = v;
            })
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 400 })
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
      .width('92%')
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
  field(label: string, value: string, placeholder: string, isSecret: boolean,
    onChange: (v: string) => void) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 4 })
      TextInput({ text: value, placeholder: placeholder })
        .type(isSecret ? InputType.Password : InputType.Normal)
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

  /* ── 音色弹窗 ── */

  @Builder
  voiceEditorOverlay() {
    Column() {
      Column() {
        Text('添加音色')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 12 })
        this.field('音色标识 speakerId', this.vSpeakerId, '如 zh-CN-XiaoxiaoNeural', false,
          (v: string): void => {
            this.vSpeakerId = v;
          })
        this.field('显示名（可空）', this.vDisplayName, '如：晓晓（女声）', false, (v: string): void => {
          this.vDisplayName = v;
        })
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
              this.showVoiceEditor = false;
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
              this.submitVoice();
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('88%')
      .padding(HMOS_MARGIN_SIDE)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(MD3_RADIUS_LARGE)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  /* ── 删除确认 ── */

  @Builder
  deleteOverlay() {
    Column() {
      Column() {
        Text('删除引擎')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`确定删除「${this.deleteName}」？它名下的音色也会一起删除。`)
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
