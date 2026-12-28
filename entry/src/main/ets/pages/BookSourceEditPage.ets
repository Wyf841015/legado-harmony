/**
 * 书源编辑页（新建 / 修改）。
 *
 * 上游：ui/book/source/edit/BookSourceEditActivity.kt（GPL-3.0，legado）
 *
 * 之前本工程只有书源列表（导入 / 启用 / 权重 / 分组 / 删除 / 体检），
 * **没有编辑入口** —— 书源规则写错时用户只能整条删掉重新导入，
 * 也没法照着某个站点手写一个新书源。
 *
 * 分工：
 *   · 字段表、规则 ↔ Map 搬运、校验、地址规范化 → core/BookSourceEditForm（46 条断言）
 *   · 本页只做取值、渲染、调 DAO
 *
 * 两个刻意的取舍：
 *   1. 编辑已有书源时**地址只读**。bookSourceUrl 是主键，改了之后书架里靠它找书源的书
 *      会全部变成"没有书源"（读到一半打不开，比"编辑不了地址"严重得多）
 *   2. 分组/类型用循环按钮而不是下拉，跟阅读设置里「翻页动画」同样的理由：
 *      这套控件在真机上能点（bindMenu/SegmentButton 点不动）
 */
import { BottomSheet } from '../ui/BottomSheet';
import { DropDownMenu, DropDownAction } from '../ui/DropDownMenu';
import { router } from '@kit.ArkUI';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_L,
  HMOS_RADIUS_CARD, HMOS_RADIUS_SMALL, HMOS_SCRIM_BASE, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';

import { relationalStore } from '@kit.ArkData';
import { BookSource, BOOK_SOURCE_TYPE_TEXT, BOOK_SOURCE_TYPE_AUDIO, BOOK_SOURCE_TYPE_IMAGE,
  BOOK_SOURCE_TYPE_FILE, BOOK_SOURCE_TYPE_VIDEO, createBookSource } from '../core/BookSource';
import { parseStringMap, loginInfoMapToJson } from '../core/BaseSource';
import {
  SEARCH_RULE_FIELDS, BOOK_INFO_RULE_FIELDS, TOC_RULE_FIELDS, CONTENT_RULE_FIELDS,
  RuleField, searchRuleToMap, bookInfoRuleToMap, tocRuleToMap, contentRuleToMap,
  applySearchRuleMap, applyBookInfoRuleMap, applyTocRuleMap, applyContentRuleMap,
  checkSourceBeforeSave, normalizeSourceUrl, isUrlChanged, hasNoContentRule, SourceEditCheck
} from '../core/BookSourceEditForm';
import { BookSourceDao } from '../data/dao/BookSourceDao';
import { DbProvider } from '../data/db/DbProvider';
import { ToastHelper } from '../ui/ToastHelper';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { Md3ColorScheme,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { ThemeTokens } from '../theme/ThemeTokens';

const PAGE_PADDING: number = 16;
const SECTION_GAP: number = 14;
const FIELD_GAP: number = 8;
const CARD_RADIUS: number = 14;

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 兜底色板：优先 AppStorage 全局色板，否则 MD3 亮色基准（与 BookSourcePage 同口径） */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

const TYPE_LABELS: string[] = ['文本', '音频', '图片', '文件', '视频'];
const TYPE_VALUES: number[] = [BOOK_SOURCE_TYPE_TEXT, BOOK_SOURCE_TYPE_AUDIO,
  BOOK_SOURCE_TYPE_IMAGE, BOOK_SOURCE_TYPE_FILE, BOOK_SOURCE_TYPE_VIDEO];

const VAR_EDITOR_SHEET_HEIGHT: number = 472;

@Entry
@Component
struct BookSourceEditPage {
  @State private editMoreExpanded: boolean = false;
  @State private sourceName: string = '';
  @State private sourceUrl: string = '';
  @State private sourceGroup: string = '';
  @State private sourceComment: string = '';
  @State private typeIndex: number = 0;
  @State private weightText: string = '0';
  @State private sourceEnabled: boolean = true;
  @State private enabledExplore: boolean = true;
  @State private searchUrl: string = '';
  @State private exploreUrl: string = '';

  @State private searchMap: Map<string, string> = new Map<string, string>();
  @State private bookInfoMap: Map<string, string> = new Map<string, string>();
  @State private tocMap: Map<string, string> = new Map<string, string>();
  @State private contentMap: Map<string, string> = new Map<string, string>();

  /** 展开中的规则分组（0 基础 1 详情 2 目录 3 正文） */
  /* ── 高级选项（对照上游 is_event_listener / custom_button / cookie / login） ── */
  @State private eventListener: boolean = false;
  @State private customButton: boolean = false;
  /** 登录检查 JS（上游 login） */
  @State private loginCheckJs: string = '';
  /** 封面解析 JS */
  @State private coverDecodeJs: string = '';
  /** 书源变量说明（上游 set_source_variable 的备注部分） */
  @State private variableComment: string = '';

  @State private openSection: number = 0;
  /** 编辑页视图：0 基础 / 1 规则 / 2 高级 */
  @State private activeTab: number = 0;
  /** 变量编辑弹层 */
  @State private showVarEditor: boolean = false;
  @State private varKey: string = '';
  @State private varValue: string = '';
  @State private varComment: string = '';
  /** 书源变量（持久化到 BaseSource 的 sourceVariable_<key> 缓存，与运行时读取同一份） */
  @State private sourceVars: Map<string, string> = new Map<string, string>();
  @State private saving: boolean = false;
  @State private loadError: string = '';
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();

  /** 编辑现有书源时为原 url；新建时为空 */
  private originalUrl: string = '';
  private isNew: boolean = true;
  private sourceEntity: BookSource | null = null;

  aboutToAppear(): void {
    this.applyParams();
    this.loadSource();
  }

  private applyParams(): void {
    const params = router.getParams();
    if (params === undefined || params === null) {
      return;
    }
    const record = params as Record<string, ESObject>;
    const url: ESObject = record['bookSourceUrl'];
    if (typeof url === 'string' && (url as string).length > 0) {
      this.originalUrl = url as string;
      this.isNew = false;
      this.sourceUrl = this.originalUrl;
    }
  }

  private async loadSource(): Promise<void> {
    if (this.isNew) {
      // 新建：填一份空表单（各规则对象来自 core/BookSource 的 createXxxRule 默认值）
      const empty: BookSource = createBookSource();
      this.searchMap = searchRuleToMap(empty);
      this.bookInfoMap = bookInfoRuleToMap(empty);
      this.tocMap = tocRuleToMap(empty);
      this.contentMap = contentRuleToMap(empty);
      this.sourceEntity = null;
      this.sourceVars = new Map<string, string>();
      return;
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: BookSourceDao = new BookSourceDao(store);
      const source: BookSource | null = await dao.getBookSource(this.originalUrl);
      if (source === null) {
        this.loadError = '书源不存在（可能已被删除）';
        return;
      }
      this.sourceName = source.bookSourceName;
      this.sourceGroup = source.bookSourceGroup;
      this.sourceComment = source.bookSourceComment;
      this.typeIndex = TYPE_VALUES.indexOf(source.bookSourceType);
      if (this.typeIndex < 0) {
        this.typeIndex = 0;
      }
      this.weightText = `${source.weight}`;
      this.sourceEnabled = source.enabled;
      this.enabledExplore = source.enabledExplore;
      this.searchUrl = source.searchUrl;
      this.exploreUrl = source.exploreUrl;
      this.eventListener = source.eventListener;
      this.customButton = source.customButton;
      this.loginCheckJs = source.loginCheckJs;
      this.coverDecodeJs = source.coverDecodeJs;
      this.variableComment = source.variableComment;
      this.sourceEntity = source;
      this.sourceVars = parseStringMap(source.getVariable());
      this.searchMap = searchRuleToMap(source);
      this.bookInfoMap = bookInfoRuleToMap(source);
      this.tocMap = tocRuleToMap(source);
      this.contentMap = contentRuleToMap(source);
    } catch (raw) {
      const err = raw as Error;
      this.loadError = `读取书源失败：${err.message}`;
    }
  }

  private setRule(map: Map<string, string>, key: string, value: string): Map<string, string> {
    // 新建一份再赋值：Map 原地改不会触发 @State 刷新
    const next: Map<string, string> = new Map<string, string>();
    map.forEach((v: string, k: string): void => {
      next.set(k, k === key ? value : v);
    });
    if (!next.has(key)) {
      next.set(key, value);
    }
    return next;
  }

  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    const check: SourceEditCheck = checkSourceBeforeSave(this.sourceName, this.sourceUrl, this.isNew);
    if (!check.ok) {
      ToastHelper.short(check.message);
      return;
    }
    if (!this.isNew && isUrlChanged(this.originalUrl, this.sourceUrl)) {
      ToastHelper.short('书源地址是主键，不能修改');
      return;
    }
    if (hasNoContentRule(this.contentMap)) {
      ToastHelper.short('正文规则没填：能搜到书但读不了正文');
      // 不拦，允许先存（用户可以只想要搜索）
    }
    this.saving = true;
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: BookSourceDao = new BookSourceDao(store);
      let target: BookSource | null = null;
      if (this.isNew) {
        target = createBookSource();
      } else {
        target = await dao.getBookSource(this.originalUrl);
        if (target === null) {
          ToastHelper.short('书源已不存在，无法保存');
          return;
        }
      }
      const url: string = this.isNew ? normalizeSourceUrl(this.sourceUrl) : target.bookSourceUrl;
      // 新建时先查重：同一 URL 重复插入会破坏主键（书源列表出现两条同名项）
      if (this.isNew) {
        const exists: BookSource | null = await dao.getBookSource(url);
        if (exists !== null) {
          ToastHelper.short('该地址的书源已存在');
          return;
        }
      }
      target.bookSourceUrl = url;
      target.bookSourceName = this.sourceName.trim();
      target.bookSourceGroup = this.sourceGroup.trim();
      target.bookSourceComment = this.sourceComment.trim();
      target.bookSourceType = TYPE_VALUES[this.typeIndex];
      target.weight = parseInt(this.weightText, 10);
      if (!Number.isFinite(target.weight)) {
        target.weight = 0;
      }
      target.enabled = this.sourceEnabled;
      target.enabledExplore = this.enabledExplore;
      target.searchUrl = this.searchUrl.trim();
      target.exploreUrl = this.exploreUrl.trim();
      applySearchRuleMap(target, this.searchMap);
      applyBookInfoRuleMap(target, this.bookInfoMap);
      applyTocRuleMap(target, this.tocMap);
      applyContentRuleMap(target, this.contentMap);
      target.eventListener = this.eventListener;
      target.customButton = this.customButton;
      target.loginCheckJs = this.loginCheckJs.trim();
      target.coverDecodeJs = this.coverDecodeJs.trim();
      target.variableComment = this.variableComment.trim();
      target.setVariable(loginInfoMapToJson(this.sourceVars));
      target.lastUpdateTime = Date.now();
      if (this.isNew) {
        await dao.insert(target);
      } else {
        await dao.update(target);
      }
      this.sourceEntity = target;
      ToastHelper.short(this.isNew ? '已新建书源' : '已保存');
      router.back();
    } catch (raw) {
      const err = raw as Error;
      ToastHelper.short(`保存失败：${err.message}`);
    } finally {
      this.saving = false;
    }
  }

  /* ── 顶栏：上游编辑页的调试/登录入口在这里，本工程此前只在列表页 ── */
  @Builder
  editTopBar() {
    Row() {
      Text('返回')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .width(56)
        .height(HMOS_TOUCH_TARGET_MIN)
        .textAlign(TextAlign.Center)
        .onClick((): void => {
          router.back();
        })
        .hoverEffect(HoverEffect.Highlight)
      Text(this.isNew ? '新建书源' : '编辑书源')
        .fontSize(HMOS_FONT_BODY_L)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
      DropDownMenu({
        actions: [
          { id: 'debug', title: '调试此书源', action: (): void => { this.openDebug(); } },
          { id: 'login', title: '登录', action: (): void => { this.openLogin(); } },
          { id: 'var', title: '变量', action: (): void => { this.openVarEditor(); } }
        ] as DropDownAction[],
        expanded: $editMoreExpanded,
        colors: this.colors,
      }) {
        Text('更多')
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.primary)
          .width(56)
          .textAlign(TextAlign.End)
      }
    }
    .width('100%')
    .height(48)
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  tabChips() {
    Row() {
      ForEach(['基础', '规则', '高级'], (label: string, index: number) => {
        Text(label)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(index === this.activeTab ? this.colors.primary : this.colors.onSurfaceVariant)
          .backgroundColor(index === this.activeTab
            ? this.colors.secondaryContainer : Color.Transparent)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(HMOS_RADIUS_CARD)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .onClick((): void => {
            this.activeTab = index;
          })
          .hoverEffect(HoverEffect.Highlight)
      })
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 8 })
  }

  private openDebug(): void {
    router.pushUrl({
      url: 'pages/SourceDebugPage',
      params: { type: 'book', sourceUrl: this.sourceUrl }
    }).catch((e: Error): void => {
      ToastHelper.short('打开调试失败：' + e.message);
    });
  }

  private openLogin(): void {
    if (this.isNew || this.sourceUrl.length === 0) {
      ToastHelper.short('请先保存书源再登录');
      return;
    }
    router.pushUrl({
      url: 'pages/SourceLoginPage',
      params: { type: 'book', sourceKey: this.sourceUrl }
    }).catch((e: Error): void => {
      ToastHelper.short('打开登录失败：' + e.message);
    });
  }

  private openVarEditor(): void {
    this.varKey = '';
    this.varValue = '';
    this.varComment = '';
    this.showVarEditor = true;
  }

  private saveVariable(): void {
    const key: string = this.varKey.trim();
    if (key.length === 0) {
      ToastHelper.short('请填写变量名');
      return;
    }
    const next: Map<string, string> = new Map<string, string>(this.sourceVars);
    next.set(key, this.varValue);
    this.sourceVars = next;
    // 运行时读取的是 BaseSource.getVariable()（gCache → PersistentSourceCache）；
    // 老实现只写 SourceVariableStore 内存 Map，重启/离开页面就丢。
    if (this.sourceEntity !== null) {
      this.sourceEntity.setVariable(loginInfoMapToJson(next));
      ToastHelper.short(`变量 ${key} 已保存`);
    } else {
      ToastHelper.short(`变量 ${key} 已记录，保存书源后生效`);
    }
    this.showVarEditor = false;
  }
  /* ── varEditorSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  varEditorSheetContent() {
    if (this.sourceVars.size > 0) {
      Text(`已有变量：${this.sourceVars.size} 个`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 8 })
    }
    TextInput({ placeholder: '变量名', text: this.varKey })
      .fontColor(this.colors.onSurface)
      .placeholderColor(this.colors.onSurfaceVariant)
      .onChange((v: string): void => { this.varKey = v; })
    TextInput({ placeholder: '值', text: this.varValue })
      .fontColor(this.colors.onSurface)
      .placeholderColor(this.colors.onSurfaceVariant)
      .onChange((v: string): void => { this.varValue = v; })
      .margin({ top: 8 })
    TextInput({ placeholder: '说明（可选）', text: this.varComment })
      .fontColor(this.colors.onSurface)
      .placeholderColor(this.colors.onSurfaceVariant)
      .onChange((v: string): void => { this.varComment = v; })
      .margin({ top: 8 })
    Row() {
      Text('取消')
        .fontColor(this.colors.onSurfaceVariant)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick((): void => { this.showVarEditor = false; })
      Text('保存')
        .fontColor(this.colors.primary)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick((): void => { this.saveVariable(); })
    }
    .width('100%')
    .margin({ top: 16 })
  }

  @Builder
  cardTitle(title: string, subtitle: string) {
    Column() {
      Text(title)
        .fontSize(HMOS_FONT_BODY_L)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.colors.onSurface)
        .width('100%')
      if (subtitle.length > 0) {
        Text(subtitle)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurfaceVariant)
          .opacity(0.6)
          .width('100%')
          .margin({ top: 2 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * 基础字段行。
   *
   * `which` 分派到对应 @State —— 不用回调参数，因为 ArkTS 不允许把函数当
   * @Builder 的参数（`body: () => void` 会直接编译报错）。
   */
  @Builder
  basicField(label: string, hint: string, value: string, which: number) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.onSurfaceVariant)
        .opacity(0.7)
        .width('100%')
      TextInput({ text: value, placeholder: hint })
        .height(36)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 2 })
        .onChange((v: string): void => {
          if (which === 0) {
            this.sourceName = v;
          } else if (which === 1) {
            // 编辑态地址只读：URL 是主键，改了书架里的书就找不到书源
            if (this.isNew) {
              this.sourceUrl = v;
            }
          } else if (which === 2) {
            this.sourceGroup = v;
          } else if (which === 3) {
            this.sourceComment = v;
          } else if (which === 4) {
            this.searchUrl = v;
          } else if (which === 5) {
            this.exploreUrl = v;
          }
        })
    }
    .width('100%')
    .margin({ top: FIELD_GAP })
    .alignItems(HorizontalAlign.Start)
  }

  /** 规则字段行：section 决定改哪个 Map，key 是规则键 */
  @Builder
  ruleField(label: string, hint: string, value: string, section: number, ruleKey: string) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_BODY_S)
        .fontColor(this.colors.onSurfaceVariant)
        .opacity(0.7)
        .width('100%')
      TextInput({ text: value, placeholder: hint })
        .height(36)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ top: 2 })
        .onChange((v: string): void => {
          if (section === 0) {
            this.searchMap = this.setRule(this.searchMap, ruleKey, v);
          } else if (section === 1) {
            this.bookInfoMap = this.setRule(this.bookInfoMap, ruleKey, v);
          } else if (section === 2) {
            this.tocMap = this.setRule(this.tocMap, ruleKey, v);
          } else {
            this.contentMap = this.setRule(this.contentMap, ruleKey, v);
          }
        })
    }
    .width('100%')
    .margin({ top: FIELD_GAP })
    .alignItems(HorizontalAlign.Start)
  }

  /** 高级区多行字段（JS / 说明类，按 which 分派回写，@Builder 不收函数） */
  @Builder
  advancedField(label: string, placeholder: string, value: string, which: number) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
      TextArea({ text: value, placeholder: placeholder })
        .width('100%')
        .height(which === 3 ? 60 : 92)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurface)
        .backgroundColor(this.colors.surfaceContainer)
        .borderRadius(HMOS_RADIUS_SMALL)
        .margin({ top: 4 })
        .onChange((v: string): void => {
          if (which === 6) {
            this.loginCheckJs = v;
          } else if (which === 8) {
            this.coverDecodeJs = v;
          } else {
            this.variableComment = v;
          }
        })
    }
    .width('100%')
    .margin({ top: 10 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  ruleSection(index: number, title: string, fields: RuleField[], map: Map<string, string>) {
    Column() {
      Row() {
        Text(`${this.openSection === index ? '▾' : '▸'} ${title}`)
          .fontSize(HMOS_FONT_BODY_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text(`${this.filledCount(fields, map)}/${fields.length} 已填`)
          .fontSize(HMOS_FONT_BODY_S)
          .fontColor(this.colors.onSurfaceVariant)
          .opacity(0.6)
      }
      .width('100%')
      .padding({ top: 10, bottom: 10 })
      .onClick(() => {
        this.openSection = this.openSection === index ? -1 : index;
      })
      .hoverEffect(HoverEffect.Highlight)

      if (this.openSection === index) {
        ForEach(fields, (f: RuleField) => {
          this.ruleField(f.label, f.hint, map.get(f.key) ?? '', index, f.key)
        }, (f: RuleField) => `${index}-${f.key}`)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 已填条数（ForEach 里不能写复杂表达式，抽出来） */
  private filledCount(fields: RuleField[], map: Map<string, string>): number {
    let n: number = 0;
    for (let i = 0; i < fields.length; i++) {
      const v: string | undefined = map.get(fields[i].key);
      if (v !== undefined && v.length > 0) {
        n += 1;
      }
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
    if (this.showVarEditor) {
      this.showVarEditor = false;
      return true;
    }
    return false;
  }

  build() {
    Column() {
      this.editTopBar()
      this.tabChips()
      Scroll() {
        Column() {
          if (this.loadError.length > 0) {
            Text(this.loadError)
              .fontSize(HMOS_FONT_BODY_M)
              .fontColor(this.colors.error)
              .width('100%')
              .padding(12)
          }

          if (this.activeTab === 0) {
          Column() {
            this.cardTitle('基础', this.isNew ? '新建书源' : '地址是主键，不可修改')
            this.basicField('名称', '例如：某某小说网', this.sourceName, 0)
            this.basicField('地址', 'https://example.com', this.sourceUrl, 1)
            this.basicField('分组', '留空为「未分组」', this.sourceGroup, 2)
            this.basicField('备注', '', this.sourceComment, 3)

            Row() {
              Text('类型')
                .fontSize(HMOS_FONT_BODY_S)
                .fontColor(this.colors.onSurfaceVariant)
                .opacity(0.7)
              Blank()
              Text(TYPE_LABELS[this.typeIndex])
                .fontSize(HMOS_FONT_BODY_M)
                .height(34)
                .responseRegion({ x: 0, y: -5, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
                .padding({ left: 12, right: 12 })
                .backgroundColor(this.colors.surfaceContainerHigh)
                .borderRadius(HMOS_RADIUS_CARD)
                .onClick(() => {
                  this.typeIndex = (this.typeIndex + 1) % TYPE_LABELS.length;
                })
                .hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .margin({ top: FIELD_GAP })

            Row() {
              Text('权重')
                .fontSize(HMOS_FONT_BODY_S)
                .fontColor(this.colors.onSurfaceVariant)
                .opacity(0.7)
              Blank()
              TextInput({ text: this.weightText, placeholder: '0' })
                .type(InputType.Number)
                .fontColor(this.colors.onSurface)
                .width(90)
                .height(34)
                .fontSize(HMOS_FONT_BODY_M)
                .textAlign(TextAlign.End)
                .onChange((v: string): void => {
                  this.weightText = v;
                })
            }
            .width('100%')
            .margin({ top: FIELD_GAP })

            Row() {
              Text('启用')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.sourceEnabled })
                .selectedColor(switchSelectedColor(this.colors))
                .switchPointColor(switchPointColor(this.colors))
                .switchStyle(switchStyleFor(this.colors))
                .onChange((on: boolean): void => {
                  this.sourceEnabled = on;
                })
            }
            .width('100%')
            .margin({ top: FIELD_GAP })

            Row() {
              Text('参与发现')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.enabledExplore })
                .selectedColor(switchSelectedColor(this.colors))
                .switchPointColor(switchPointColor(this.colors))
                .switchStyle(switchStyleFor(this.colors))
                .onChange((on: boolean): void => {
                  this.enabledExplore = on;
                })
            }
            .width('100%')
            .margin({ top: 4 })
          }
          .width('100%')
          .padding(12)
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(CARD_RADIUS)
          .margin({ bottom: SECTION_GAP })
          .alignItems(HorizontalAlign.Start)

          Column() {
            this.cardTitle('搜索与发现地址', '支持 {{key}} / {{page}} 等模板变量')
            this.basicField('搜索地址', 'https://example.com/search?q={{key}}', this.searchUrl, 4)
            this.basicField('发现地址', '可留空', this.exploreUrl, 5)
          }
          .width('100%')
          .padding(12)
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(CARD_RADIUS)
          .margin({ bottom: SECTION_GAP })
          .alignItems(HorizontalAlign.Start)

          }

          // 高级选项（对照上游 BookSourceEditScreen 的更多菜单项与开关）
          if (this.activeTab === 2) {
          Column() {
            this.cardTitle('高级', '事件监听 / 自定义按钮 / 脚本')
            Row() {
              Column() {
                Text('事件监听')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                Text('书源需要接收事件回调时开启')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.colors.onSurfaceVariant)
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: this.eventListener })
                .selectedColor(switchSelectedColor(this.colors))
                .switchPointColor(switchPointColor(this.colors))
                .switchStyle(switchStyleFor(this.colors))
                .onChange((on: boolean): void => {
                  this.eventListener = on;
                })
            }
            .width('100%')
            .margin({ top: 8 })

            Row() {
              Column() {
                Text('自定义按钮')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurface)
                Text('允许书源在详情页追加自定义操作')
                  .fontSize(HMOS_FONT_BODY_S)
                  .fontColor(this.colors.onSurfaceVariant)
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: this.customButton })
                .selectedColor(switchSelectedColor(this.colors))
                .switchPointColor(switchPointColor(this.colors))
                .switchStyle(switchStyleFor(this.colors))
                .onChange((on: boolean): void => {
                  this.customButton = on;
                })
            }
            .width('100%')
            .margin({ top: 8 })

            this.advancedField('登录检查 JS', '留空表示书源不需要登录校验',
              this.loginCheckJs, 6)
            this.advancedField('封面解析 JS', '留空表示直接使用封面地址',
              this.coverDecodeJs, 8)
            this.advancedField('变量说明', '描述本源的 cookie / 自定义变量用途',
              this.variableComment, 3)
          }
          .width('100%')
          .padding(12)
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(CARD_RADIUS)
          .margin({ bottom: SECTION_GAP })
          .alignItems(HorizontalAlign.Start)

          }

          if (this.activeTab === 1) {
          Column() {
            this.cardTitle('规则', '留空表示沿用默认；展开逐项填')
            this.ruleSection(0, '搜索', SEARCH_RULE_FIELDS, this.searchMap)
            this.ruleSection(1, '详情', BOOK_INFO_RULE_FIELDS, this.bookInfoMap)
            this.ruleSection(2, '目录', TOC_RULE_FIELDS, this.tocMap)
            this.ruleSection(3, '正文', CONTENT_RULE_FIELDS, this.contentMap)
          }
          .width('100%')
          .padding(12)
          .backgroundColor(this.colors.surfaceContainerLow)
          .borderRadius(CARD_RADIUS)
          .margin({ bottom: SECTION_GAP })
          .alignItems(HorizontalAlign.Start)
          }

          Button(this.saving ? '保存中…' : '保存')
            .width('100%')
            .height(44)
            .enabled(!this.saving)
            .margin({ bottom: 24 })
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick((): void => {
              this.save();
            })
        }
        .width('100%')
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 12 })
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      if (this.showVarEditor) {
        BottomSheet({
          show: true,
          title: '书源变量',
          sheetHeight: VAR_EDITOR_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showVarEditor = false;
          },
        }) {
          this.varEditorSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
    .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
  }
}
