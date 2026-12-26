/**
 * 替换净化页（我的 → 规则 → 替换净化）。
 *
 * 对照 legado-with-MD3 上游：
 *   app/src/main/java/io/legado/app/ui/book/replace/ReplaceRuleActivity.kt / ReplaceRuleScreen.kt
 *   路由 MainRouteReplaceRules
 * 上游交互：规则列表（名称 + 匹配 → 替换为）＋ 右侧启用开关＋点击进编辑页＋长按/更多删除。
 *
 * 数据：viewmodel/ReplaceRuleViewModel.ets → data/dao/ReplaceRuleDao.ets（完整 CRUD，此前零 UI 引用）
 *
 * HarmonyOS 7 规范：左右边缘 16vp、区块间距 24vp、卡片圆角 16vp、触控 ≥44vp、
 * 顶部标题栏沉浸光感 ULTRA_THIN、圆形按钮 36vp。
 */
import { router } from '@kit.ArkUI';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { ToastHelper } from '../ui/ToastHelper';
import { ArrayDataSource } from '../ui/LazyData';
import { BottomSheet } from '../ui/BottomSheet';
import { HttpClient } from '../net/HttpClient';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG, HMOS_RADIUS_FULL,
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { ReplaceRuleViewModel } from '../viewmodel/ReplaceRuleViewModel';
import { ReplaceRuleImportItem, ReplaceRuleMergeMode } from '../viewmodel/ReplaceRuleIO';
import { ReplaceRuleRow, REPLACE_RULE_DEFAULT_TIMEOUT } from '../data/dao/ReplaceRuleDao';
import { HIcon } from '../ui/HarmonyIcon';
import { DropDownMenu, DropDownAction } from '../ui/DropDownMenu';

const DELETE_CONFIRM_SHEET_HEIGHT: number = 660;

const EDITOR_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;
/** 分组管理弹层高度：够放 6-7 个分组 */
const GROUP_SHEET_HEIGHT: number = 420;
/** 导入预览弹层高度 */
const IMPORT_SHEET_HEIGHT: number = 520;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct ReplaceRulePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private ruleMoreExpanded: boolean = false;
  @State private vm: ReplaceRuleViewModel = new ReplaceRuleViewModel(null);

  /**
   * LazyForEach 数据源。
   *
   * `LazyForEach(this.rowSource, …)` 会把每一条都建成节点（首帧卡 + 内存高）；
   * LazyForEach 只建可视区 + 少量缓冲。fallback 用空 ReplaceRuleRow 兜底 —— 数据收缩的
   * 同一帧框架可能仍按旧索引来取，返回 undefined 会崩。
   */
  private rowSource: ArrayDataSource<ReplaceRuleRow> =
    new ArrayDataSource<ReplaceRuleRow>([], (): ReplaceRuleRow => new ReplaceRuleRow());

  /* 在线导入弹层状态 */
  @State private showOnlineImport: boolean = false;
  @State private onlineUrl: string = '';
  @State private onlineBusy: boolean = false;

  /* 编辑弹窗状态 */
  @State private showEditor: boolean = false;
  /** 分组管理弹层 */
  @State private showGroupSheet: boolean = false;
  /** 正在重命名的分组名（空 = 不在重命名态） */
  @State private renamingGroup: string = '';
  /** 重命名输入框内容 */
  @State private renameInput: string = '';
  @State private editId: number = 0;
  @State private editName: string = '';
  @State private editGroup: string = '';
  @State private editPattern: string = '';
  @State private editReplacement: string = '';
  @State private editRegex: boolean = true;
  @State private editScopeTitle: boolean = false;
  @State private editScopeContent: boolean = true;
  @State private editEnabled: boolean = true;
  /** 作用范围（书名/书源名，逗号分隔；空 = 全部） */
  @State private editScope: string = '';
  /** 排除范围（命中则不应用） */
  @State private editExcludeScope: string = '';
  /** JS 规则超时（毫秒） */
  @State private editTimeout: string = '5000';
  /** 正则校验错误（非空时阻止保存） */
  @State private editError: string = '';

  /* 删除确认 */
  @State private deleteId: number = 0;
  @State private deleteName: string = '';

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
      ReplaceRuleViewModel.create().then((vm: ReplaceRuleViewModel) => {
        this.vm = vm;
        return vm.load();
      }).then((): void => {
        this.syncSource();
      }).catch((e: Error) => {
        ToastHelper.short(`加载失败：${e.message}`);
      });
  
  }

  /** 把 vm.rows 推进数据源；所有改动 rows 的路径都过 afterVm / reloadPage */
  private syncSource(): void {
    this.rowSource.setItems(this.vm.rows);
  }

  private afterVm(): void {
    this.syncSource();
    if (this.vm.lastMessage.length > 0) {
      ToastHelper.short(this.vm.lastMessage);
    }
  }

  /* ── 编辑弹窗打开 ── */

  private openNew(): void {
    const blank: ReplaceRuleRow = this.vm.blankRule();
    this.editId = 0;
    this.editName = blank.name;
    this.editGroup = blank.group;
    this.editPattern = blank.pattern;
    this.editReplacement = blank.replacement;
    this.editRegex = blank.isRegex;
    this.editScopeTitle = blank.scopeTitle;
    this.editScopeContent = blank.scopeContent;
    this.editEnabled = blank.isEnabled;
    this.editScope = blank.scope;
    this.editExcludeScope = blank.excludeScope;
    this.editTimeout = `${blank.timeoutMillisecond}`;
    this.editError = '';
    this.showEditor = true;
  }

  private openEdit(rule: ReplaceRuleRow): void {
    this.editId = rule.id;
    this.editName = rule.name;
    this.editGroup = rule.group;
    this.editPattern = rule.pattern;
    this.editReplacement = rule.replacement;
    this.editRegex = rule.isRegex;
    this.editScopeTitle = rule.scopeTitle;
    this.editScopeContent = rule.scopeContent;
    this.editEnabled = rule.isEnabled;
    this.editScope = rule.scope;
    this.editExcludeScope = rule.excludeScope;
    this.editTimeout = `${rule.timeoutMillisecond}`;
    this.editError = '';
    this.showEditor = true;
  }

  private submitEditor(): void {
    // 正则编译校验：无效正则直接拒绝保存并给出原因（对齐上游编辑校验）
    if (this.editRegex && this.editPattern.length > 0) {
      try {
        new RegExp(this.editPattern);
      } catch (raw) {
        this.editError = `正则表达式无效：${(raw as Error).message}`;
        return;
      }
    }
    const timeout: number = Number(this.editTimeout);
    if (!Number.isFinite(timeout) || timeout < 0) {
      this.editError = '超时必须是非负数字（毫秒，0 表示用默认值）';
      return;
    }
    this.editError = '';
    const rule: ReplaceRuleRow = new ReplaceRuleRow();
    rule.id = this.editId;
    rule.name = this.editName.trim();
    rule.group = this.editGroup.trim();
    rule.pattern = this.editPattern;
    rule.replacement = this.editReplacement;
    rule.isRegex = this.editRegex;
    rule.scopeTitle = this.editScopeTitle;
    rule.scopeContent = this.editScopeContent;
    rule.isEnabled = this.editEnabled;
    rule.scope = this.editScope.trim();
    rule.excludeScope = this.editExcludeScope.trim();
    rule.timeoutMillisecond = timeout > 0 ? timeout : REPLACE_RULE_DEFAULT_TIMEOUT;
    // 编辑已有规则时保留原排序；新建时用 blankRule 的最小序
    if (this.editId !== 0) {
      let keepOrder: number = 0;
      for (let i = 0; i < this.vm.rules.length; i++) {
        if (this.vm.rules[i].id === this.editId) {
          keepOrder = this.vm.rules[i].sortOrder;
          break;
        }
      }
      rule.sortOrder = keepOrder;
    } else {
      rule.sortOrder = this.vm.blankRule().sortOrder;
    }
    this.vm.saveRule(rule).then((ok: boolean) => {
      if (ok) {
        this.showEditor = false;
      }
      this.afterVm();
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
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
    if (this.showGroupSheet) {
      this.showGroupSheet = false;
      return true;
    }
    if (this.showOnlineImport) {
      this.showOnlineImport = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      Navigation() {
        Column() {

          if (this.vm.isSearch) {
            this.searchBar()
          }
          // 分组 Tab：只有真的存在分组时才出现。没建过分组的用户看到一条
          // 只有一个「全部」的空条只会困惑。
          if (this.vm.groupTabs.length > 0) {
            this.groupTabsBar()
          }
          if (this.vm.isMultiSelect) {
            this.batchBar()
          }

          // List 而非 Scroll+Column：ListView 回收划出屏幕的节点，
          // Scroll+ForEach 是全量创建、一个不回收（长列表会卡）。
          List() {
              if (this.vm.isEmpty) {
                ListItem() {
                  this.emptyView()
                }
                .accessibilityGroup(true)
              } else {
                LazyForEach(this.rowSource, (rule: ReplaceRuleRow, index: number) => {
                  ListItem() {
                    this.ruleCard(rule, index)
                  }
                }, (rule: ReplaceRuleRow) =>
                  `${rule.id}-${this.vm.isSelected(rule) ? 1 : 0}-${rule.name}-${rule.group}`
                  + `-${rule.pattern}-${rule.replacement}-${rule.isEnabled ? 1 : 0}`)
              }
              ListItem() {
                Row()
                  .width('100%')
                  .height(HMOS_GAP_SECTION)
              }
              .accessibilityLevel('no')
            .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title('替换净化', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showOnlineImport) {
        this.onlineImportOverlay()
      } else if (this.vm.importPanelVisible) {
        this.importOverlay()
      } else if (this.showGroupSheet) {
        this.groupManageOverlay()
      } else if (this.showEditor) {
        BottomSheet({
          show: true,
          title: this.editId === 0 ? '新建替换规则' : '编辑替换规则',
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
      } else if (this.deleteId !== 0) {
        BottomSheet({
          show: true,
          title: '删除替换规则',
          sheetHeight: DELETE_CONFIRM_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.deleteId = 0;
            this.deleteName = '';
          },
        }) {
          this.deleteConfirmSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  /* ─────────── 标题栏 ─────────── */

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      // 返回
      Stack() {
          HIcon({ name: 'search', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .margin({ right: 8 })
        .accessibilityDescription('搜索')
        .onClick((): void => {
          this.vm.toggleSearch();
        })
        .hoverEffect(HoverEffect.Highlight)
      DropDownMenu({
        actions: [
          { id: 'multi', title: this.vm.isMultiSelect ? '完成多选' : '多选',
            action: () => { this.vm.toggleMultiSelect(); } },
          { id: 'import_json', title: '导入 JSON', action: () => { this.importRules(); } },
          { id: 'import_online', title: '在线导入', action: () => {
            this.onlineUrl = '';
            this.showOnlineImport = true;
          } },
          { id: 'export_json', title: '导出 JSON', action: () => { this.exportRules(); } },
          { id: 'sort_name_asc', title: '名称升序', action: () => { this.vm.sortBy(1); } },
          { id: 'sort_name_desc', title: '名称降序', action: () => { this.vm.sortBy(2); } },
          { id: 'sort_new', title: '新建在前', action: () => { this.vm.sortBy(3); } },
          { id: 'sort_old', title: '旧的在前', action: () => { this.vm.sortBy(4); } },
          { id: 'sort_default', title: '恢复默认顺序', action: () => {
            this.vm.refresh().then((): void => {
              this.afterVm();
            }).catch((e: Error) => {
              ToastHelper.short(`刷新失败：${e.message}`);
            });
          } }
        ] as DropDownAction[],
        expanded: $ruleMoreExpanded,
        colors: this.colors,
      }) {
        Stack() {
          HIcon({ name: 'more', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .margin({ right: 8 })
        .accessibilityDescription('更多菜单')
      }
      Stack() {
          HIcon({ name: 'add', iconSize: 20,
            color: this.colors.onPrimary })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .backgroundColor(this.colors.primary)
        .accessibilityDescription('新建规则')
        .onClick((): void => {
          this.openNew();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  /** 导出全部替换规则为 JSON（对照上游 export） */
  private exportRules(): void {
    if (this.vm.rules.length === 0) {
      ToastHelper.short('还没有规则可导出');
      return;
    }
    const content: string = this.vm.exportJson();
    const name: string = `replace_rules_${Date.now()}.json`;
    const opts = new picker.DocumentSaveOptions();
    opts.newFileNames = [name];
    const pickerView = new picker.DocumentViewPicker(getContext(this));
    pickerView.save(opts).then((uris: string[]): void => {
      if (uris.length === 0) {
        return;
      }
      const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, content);
      fs.closeSync(file);
      ToastHelper.short('规则已导出');
    }).catch((raw: ESObject): void => {
      ToastHelper.short(`导出失败：${raw}`);
    });
  }

  /**
   * 选文件并生成导入预览（不直接落库）。
   *
   * 用 DocumentViewPicker.select 拿 uri，再自己读文本：picker 只能给 uri，
   * 而解析要的是文件内容。
   */
  private importRules(): void {
    const opts = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['.json'];
    const pickerView = new picker.DocumentViewPicker(getContext(this));
    pickerView.select(opts).then((uris: string[]): void => {
      if (uris.length === 0) {
        return;
      }
      try {
        const file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
        let text: string = '';
        try {
          // statSync 传 fd 而不是 uri：picker 给的 uri 不保证能被 statSync 直接吃
          const stat = fs.statSync(file.fd);
          const buf: ArrayBuffer = new ArrayBuffer(stat.size);
          const readLen: number = fs.readSync(file.fd, buf);
          const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
          text = decoder.decodeToString(new Uint8Array(buf.slice(0, readLen)));
        } finally {
          fs.closeSync(file);
        }
        this.vm.previewImportText(text);
        if (this.vm.importSummaryText.length > 0) {
          ToastHelper.short(this.vm.importSummaryText);
        }
      } catch (raw) {
        ToastHelper.short(`读取文件失败：${raw}`);
      }
    }).catch((raw: ESObject): void => {
      ToastHelper.short(`选择文件失败：${raw}`);
    });
  }

  /** 在线导入：从 URL 拉取 JSON，复用本地导入的预览/落库链（含副本模式） */
  private async importFromUrl(): Promise<void> {
    const url: string = this.onlineUrl.trim();
    if (url.length === 0) {
      ToastHelper.short('请填写规则地址');
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      ToastHelper.short('地址必须以 http:// 或 https:// 开头');
      return;
    }
    this.onlineBusy = true;
    try {
      const resp = await HttpClient.get(url);
      if (!resp.ok) {
        ToastHelper.short(resp.code === 0 ? `网络失败：${resp.error}` : `服务器返回 HTTP ${resp.code}`);
        return;
      }
      this.showOnlineImport = false;
      this.vm.previewImportText(resp.body);
      if (this.vm.importSummaryText.length > 0) {
        ToastHelper.short(this.vm.importSummaryText);
      }
    } catch (raw) {
      ToastHelper.short(`在线导入失败：${raw}`);
    } finally {
      this.onlineBusy = false;
    }
  }

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.vm.keyword, placeholder: '搜索规则名 / 匹配内容 / 替换为' })
        .layoutWeight(1)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .onChange((v: string): void => {
          this.vm.setKeyword(v);
        })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
  }

  /**
   * 导入预览面板。
   *
   * 导入前必须让用户看清「哪条新增、哪条会覆盖、哪条已存在」—— 覆盖是破坏性的，
   * 直接落库等于偷偷改掉用户已有的规则。
   */
  @Builder
  importOverlay() {
    BottomSheet({
      show: this.vm.importPanelVisible,
      title: '导入预览',
      sheetHeight: IMPORT_SHEET_HEIGHT,
      showClose: true,
      colors: this.colors,
      // 内容来自 contentSlot，不显示 items 空态
      showEmptyHint: false,
      onClose: (): void => {
        this.vm.cancelImport();
      },
    }) {
      Column() {
        Text(this.vm.importSummaryText)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 4, bottom: 8 })

        // 同名处理方式：覆盖 / 跳过 / 建副本（对齐书源导入页）
        Row({ space: 8 }) {
          Text('同名处理')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
          this.importModeChip(ReplaceRuleMergeMode.OVERWRITE, '覆盖')
          this.importModeChip(ReplaceRuleMergeMode.SKIP, '跳过')
          this.importModeChip(ReplaceRuleMergeMode.DUPLICATE, '建副本')
        }
        .width('100%')
        .margin({ bottom: 8 })

        Row({ space: 12 }) {
          Text('全选')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.primary)
            .onClick((): void => {
              this.vm.selectAllImportItems(true);
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('全不选')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.primary)
            .onClick((): void => {
              this.vm.selectAllImportItems(false);
            })
            .hoverEffect(HoverEffect.Highlight)
          Blank()
        }
        .width('100%')
        .margin({ bottom: 4 })

        Scroll() {
          Column() {
            ForEach(this.vm.importItems, (item: ReplaceRuleImportItem, index: number) => {
              Row() {
                Checkbox({ name: `imp${index}` })
                  .select(item.selected)
                  .selectedColor(this.colors.primary)
                  .width(20)
                  .height(20)
                  .onChange((v: boolean): void => {
                    // 只认 onChange 的新值，不自己取反 —— 与备份范围那边同一个坑
                    if (v !== item.selected) {
                      this.vm.toggleImportItem(index);
                    }
                  })
                Column({ space: 2 }) {
                  Text(item.name)
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.colors.onSurface)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (item.rule.group.length > 0) {
                    Text(item.rule.group)
                      .fontSize(HMOS_FONT_CAPTION_M)
                      .fontColor(this.colors.onSurfaceVariant)
                      .maxLines(1)
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                .margin({ left: 8 })

                Text(item.status)
                  .fontSize(HMOS_FONT_CAPTION_M)
                  .fontColor(item.status === '新增' ? this.colors.primary
                    : (item.status === '更新' || item.status === '副本'
                      ? this.colors.tertiary : this.colors.onSurfaceVariant))
                  .padding({ left: 8, right: 8 })
              }
              .width('100%')
              .height(HMOS_TOUCH_TARGET_MIN)
            }, (item: ReplaceRuleImportItem, index: number) => `${item.name}#${index}#${item.selected ? 1 : 0}`)
          }
          .width('100%')
        }
        .scrollBar(BarState.Auto)
        .constraintSize({ maxHeight: IMPORT_SHEET_HEIGHT - 180 })

        Row({ space: 10 }) {
          Text('取消')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .layoutWeight(1)
            .height(HMOS_TOUCH_TARGET_MIN)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .onClick((): void => {
              this.vm.cancelImport();
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('导入')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onPrimary)
            .layoutWeight(1)
            .height(HMOS_TOUCH_TARGET_MIN)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .onClick((): void => {
              this.vm.applyImport().then((n: number): void => {
                ToastHelper.short(this.vm.lastMessage);
              });
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 10, bottom: 10 })
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
  }

  /** 在线导入：输入规则 JSON 的 URL，拉取后走与本地导入相同的预览链 */
  @Builder
  onlineImportOverlay() {
    BottomSheet({
      show: this.showOnlineImport,
      title: '在线导入',
      sheetHeight: 260,
      showClose: true,
      colors: this.colors,
      // 内容来自 contentSlot，不显示 items 空态
      showEmptyHint: false,
      onClose: (): void => {
        this.showOnlineImport = false;
      },
    }) {
      Column({ space: 10 }) {
        Text('填入规则 JSON 地址，拉取后可预览再导入')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
        TextInput({ text: this.onlineUrl, placeholder: 'https://example.com/rules.json' })
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .placeholderColor(this.colors.onSurfaceVariant)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .height(HMOS_TOUCH_TARGET_MIN)
          .width('100%')
          .onChange((v: string): void => {
            this.onlineUrl = v;
          })
        Row({ space: 10 }) {
          Text('取消')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .layoutWeight(1)
            .height(HMOS_TOUCH_TARGET_MIN)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.surfaceContainerHigh)
            .onClick((): void => {
              this.showOnlineImport = false;
            })
            .hoverEffect(HoverEffect.Highlight)
          Text(this.onlineBusy ? '拉取中…' : '拉取')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onPrimary)
            .layoutWeight(1)
            .height(HMOS_TOUCH_TARGET_MIN)
            .textAlign(TextAlign.Center)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .backgroundColor(this.colors.primary)
            .onClick((): void => {
              if (!this.onlineBusy) {
                this.importFromUrl();
              }
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
  }

  /** 同名处理方式 Chip：高亮在 builder 内读 this.vm.importMode（值参数不刷新） */
  @Builder
  importModeChip(mode: ReplaceRuleMergeMode, title: string) {
    Text(title)
      .fontSize(HMOS_FONT_CAPTION_M)
      .fontColor(this.vm.importMode === mode ? this.colors.onPrimary : this.colors.onSurface)
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.vm.importMode === mode ? this.colors.primary : this.colors.surfaceContainerHigh)
      .onClick((): void => {
        this.vm.setImportMode(mode);
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  /**
   * 分组管理：列出全部分组，可重命名或删除。
   *
   * 用项目既有的 BottomSheet 承载（items 形态装不下「重命名时要输入」这种交互，
   * 所以走 children 形态自己排）。
   */
  @Builder
  groupManageOverlay() {
    BottomSheet({
      show: this.showGroupSheet,
      title: '分组管理',
      sheetHeight: GROUP_SHEET_HEIGHT,
      showClose: true,
      colors: this.colors,
      // 内容来自 contentSlot，不显示 items 空态
      showEmptyHint: false,
      onClose: (): void => {
        this.showGroupSheet = false;
        this.renamingGroup = '';
      },
    }) {
      Column() {
        if (this.vm.groupTabs.length === 0) {
          Text('还没有分组。在规则里填「分组」后就会出现在这里。')
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.onSurfaceVariant)
            .width('100%')
            .padding({ top: 12, bottom: 12 })
        }
        Scroll() {
          Column() {
            ForEach(this.vm.groupTabs, (g: string) => {
              Column() {
                if (this.renamingGroup === g) {
                  // 重命名态：输入框 + 确定/取消
                  Row({ space: 8 }) {
                    TextInput({ text: this.renameInput, placeholder: '新分组名' })
                      .layoutWeight(1)
                      .height(HMOS_TOUCH_TARGET_MIN - 8)
                      .fontSize(HMOS_FONT_BODY_M)
                      .fontColor(this.colors.onSurface)
                      .backgroundColor(this.colors.surfaceContainerHigh)
                      .borderRadius(HMOS_RADIUS_BUTTON)
                      .onChange((v: string): void => {
                        this.renameInput = v;
                      })
                    Text('确定')
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(this.colors.onPrimary)
                      .height(HMOS_TOUCH_TARGET_MIN - 8)
                      .padding({ left: 12, right: 12 })
                      .textAlign(TextAlign.Center)
                      .borderRadius(HMOS_RADIUS_BUTTON)
                      .backgroundColor(this.colors.primary)
                      .onClick((): void => {
                        const target: string = this.renamingGroup;
                        this.vm.renameGroup(target, this.renameInput).then((n: number): void => {
                          ToastHelper.short(this.vm.lastMessage);
                          if (n > 0) {
                            this.renamingGroup = '';
                            this.renameInput = '';
                          }
                        });
                      })
                      .hoverEffect(HoverEffect.Highlight)
                    Text('取消')
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(this.colors.onSurfaceVariant)
                      .height(HMOS_TOUCH_TARGET_MIN - 8)
                      .padding({ left: 10, right: 10 })
                      .textAlign(TextAlign.Center)
                      .borderRadius(HMOS_RADIUS_BUTTON)
                      .backgroundColor(this.colors.surfaceContainerHigh)
                      .onClick((): void => {
                        this.renamingGroup = '';
                        this.renameInput = '';
                      })
                      .hoverEffect(HoverEffect.Highlight)
                  }
                  .width('100%')
                  .padding({ top: 8, bottom: 8 })
                } else {
                  Row() {
                    Text(g)
                      .fontSize(HMOS_FONT_BODY_M)
                      .fontColor(this.colors.onSurface)
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text('重命名')
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(this.colors.primary)
                      .padding({ left: 10, right: 10 })
                      .onClick((): void => {
                        this.renamingGroup = g;
                        this.renameInput = g;
                      })
                      .hoverEffect(HoverEffect.Highlight)
                    Text('删除')
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(this.colors.error)
                      .padding({ left: 10, right: 10 })
                      .onClick((): void => {
                        this.vm.deleteGroup(g).then((): void => {
                          ToastHelper.short(this.vm.lastMessage);
                        });
                      })
                      .hoverEffect(HoverEffect.Highlight)
                  }
                  .width('100%')
                  .height(HMOS_TOUCH_TARGET_MIN)
                }
              }
              .width('100%')
            }, (g: string) => `${g}#${this.renamingGroup === g ? 1 : 0}`)
          }
          .width('100%')
        }
        .scrollBar(BarState.Auto)
        .constraintSize({ maxHeight: GROUP_SHEET_HEIGHT - 120 })

        Text('删除分组只会把该分组从规则上摘掉，规则本身不会被删。')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .width('100%')
          .margin({ top: 8, bottom: 8 })
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    }
  }

  /** 分组 Tab 条：全部 + 各分组，横向滚动（分组多时不挤压） */
  @Builder
  groupTabsBar() {
    Scroll() {
      Row({ space: 8 }) {
        this.groupTabItem('全部', '')
        ForEach(this.vm.groupTabs, (g: string) => {
          this.groupTabItem(g, g)
        }, (g: string) => g)
        // 管理入口放在 chip 条末尾而不是顶部工具栏：分组操作是低频的，
        // 挤进 topBar 会跟导入/导出/体检抢位置
        Text('管理')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.primary)
          .height(30)
          .padding({ left: 12, right: 12 })
          .textAlign(TextAlign.Center)
          .borderRadius(HMOS_RADIUS_FULL)
          .backgroundColor(this.colors.surfaceContainerHigh)
          .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
          .onClick((): void => {
            this.renamingGroup = '';
            this.renameInput = '';
            this.showGroupSheet = true;
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .align(Alignment.Start)
  }

  /**
   * 单个分组 Chip。
   *
   * active 刻意不在参数里算：@Builder 的值参数不参与刷新，传布尔会导致
   * 筛选已生效但高亮停在上一个 Chip（真机实测）。改成方法内读 this.vm.activeGroup，
   * 让 chip 与状态建立依赖。
   */
  @Builder
  groupTabItem(label: string, group: string) {
    Text(label)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(this.vm.activeGroup === group ? this.colors.onPrimary : this.colors.onSurfaceVariant)
      .height(30)
      .padding({ left: 12, right: 12 })
      .textAlign(TextAlign.Center)
      .borderRadius(HMOS_RADIUS_FULL)
      .backgroundColor(this.vm.activeGroup === group ? this.colors.primary : this.colors.surfaceContainerHigh)
      .responseRegion({ x: 0, y: -7, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
      .onClick((): void => {
        this.vm.setActiveGroup(group);
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  /* ─────────── 规则卡 ─────────── */

  @Builder
  batchBar() {
    Row() {
      Text(`已选 ${this.vm.selectedCount()}`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
      Text('全选')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.selectAllVisible();
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('反选')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.invertSelection();
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('取消')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.clearSelection();
        })
        .hoverEffect(HoverEffect.Highlight)
      Blank()
      Text('启用')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.batchSetEnabled(true).then((): void => this.afterVm());
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('禁用')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.batchSetEnabled(false).then((): void => this.afterVm());
        })
        .hoverEffect(HoverEffect.Highlight)
      // 置顶/置底：批量挪动是最常用的整理动作（新导入的一批规则要统一压到最前/最后）
      Text('置顶')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.batchMoveToEdge(true).then((): void => this.afterVm());
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('置底')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.batchMoveToEdge(false).then((): void => this.afterVm());
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('删除')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.error)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.batchDelete().then((): void => this.afterVm());
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .height(40)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .backgroundColor(this.colors.surfaceContainer)
  }

  @Builder
  ruleCard(rule: ReplaceRuleRow, index: number) {
    Column() {
      Row() {
        if (this.vm.isMultiSelect) {
          Checkbox({ name: `rule_${rule.id}` }).select(this.vm.isSelected(rule))
            .onChange((_: boolean): void => {
              this.vm.toggleSelected(rule);
            })
            .margin({ right: 8 })
        }
        Text(rule.name.length > 0 ? rule.name : '(未命名)')
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (!this.vm.isMultiSelect) {
          Toggle({ type: ToggleType.Switch, isOn: rule.isEnabled })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((_: boolean): void => {
              this.vm.toggleEnabled(rule).then((): void => {
                this.afterVm();
              }).catch((e: Error) => {
                ToastHelper.short(`操作失败：${e.message}`);
              });
            })
        }
      }
      .width('100%')
      .height(HMOS_TOUCH_TARGET_MIN)
      .alignItems(VerticalAlign.Center)

      // 匹配 → 替换为
      Text(`${rule.isRegex ? '正则' : '文本'}：${rule.pattern}  →  ${rule.replacement.length > 0 ? rule.replacement : '(空)'}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ bottom: 6 })

      // 作用域标签
      Row() {
        if (rule.scopeTitle) {
          this.tag('标题', this.colors.tertiary)
        }
        if (rule.scopeContent) {
          this.tag('正文', this.colors.primary)
        }
        if (rule.group.length > 0) {
          this.tag(rule.group, this.colors.secondary)
        }
        Blank()
      }
      .width('100%')
      .margin({ bottom: 4 })

      Row() {
        Row({ space: 2 }) {
          HIcon({ name: 'arrow_up', iconSize: HMOS_FONT_CAPTION_M, color: this.colors.primary })
          Text('上移')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
        }
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            this.vm.moveVisible(index, index - 1).then((): void => this.afterVm());
          })
          .hoverEffect(HoverEffect.Highlight)
        Row({ space: 2 }) {
          HIcon({ name: 'arrow_down', iconSize: HMOS_FONT_CAPTION_M, color: this.colors.primary })
          Text('下移')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
        }
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            this.vm.moveVisible(index, index + 1).then((): void => this.afterVm());
          })
          .hoverEffect(HoverEffect.Highlight)
        Blank()
      }
      .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: HMOS_GAP_CARD })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .onClick((): void => {
      if (!this.vm.isMultiSelect) {
        this.openEdit(rule);
      }
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(LongPressGesture({ repeat: false, duration: 450 }).onAction((): void => {
      if (!this.vm.isMultiSelect) {
        this.deleteId = rule.id;
        this.deleteName = rule.name;
      }
    }))
  }

  @Builder
  tag(text: string, color: number) {
    Text(text)
      .fontSize(HMOS_FONT_CAPTION_L)
      .fontColor(color)
      .height(22)
      .padding({ left: 8, right: 8 })
      .borderRadius(HMOS_RADIUS_TAG)
      .backgroundColor(Md3ColorScheme.withAlpha(color, 0.12))
      .margin({ right: 6 })
  }

  /* ─────────── 空态 ─────────── */

  @Builder
  emptyView() {
    Column() {
      Stack() {
          HIcon({ name: 'refresh', iconSize: 20,
            color: this.colors.onSurfaceVariant })
        }
        .animation({ duration: 150, curve: Curve.FastOutSlowIn })
        .margin({ bottom: 12 })
      Text(this.vm.emptyText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
    }
    .width('100%')
    .padding({ top: 96 })
    .alignItems(HorizontalAlign.Center)
  }

  /* ─────────── 编辑弹窗 ─────────── */
  /* ── editorSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  editorSheetContent() {

        Scroll() {
          Column() {
            this.field('规则名', this.editName, '例如：去广告', (v: string): void => {
              this.editName = v;
  })
            this.field('分组（可空）', this.editGroup, '例如：通用', (v: string): void => {
              this.editGroup = v;
  })
            this.field('被替换内容', this.editPattern, this.editRegex ? '正则表达式' : '纯文本', (v: string): void => {
              this.editPattern = v;
  })
            this.field('替换为', this.editReplacement, '留空表示删除匹配内容', (v: string): void => {
              this.editReplacement = v;
  })

            this.field('作用范围', this.editScope, '书名/书源名，逗号分隔；空 = 全部', (v: string): void => {
              this.editScope = v;
  })
            this.field('排除范围', this.editExcludeScope, '命中这些书名/书源名时不应用', (v: string): void => {
              this.editExcludeScope = v;
  })
            this.field('规则超时（毫秒）', this.editTimeout, '0 = 默认 5000', (v: string): void => {
              this.editTimeout = v;
  })

            this.switchRow('按正则匹配', this.editRegex, (v: boolean): void => {
              this.editRegex = v;
  })
            this.switchRow('作用于章节标题', this.editScopeTitle, (v: boolean): void => {
              this.editScopeTitle = v;
  })
            this.switchRow('作用于正文', this.editScopeContent, (v: boolean): void => {
              this.editScopeContent = v;
  })
            this.switchRow('启用', this.editEnabled, (v: boolean): void => {
              this.editEnabled = v;
  })
   }
          .width('100%')
   }
        .constraintSize({ maxHeight: 380 })
        .scrollBar(BarState.Off)

        if (this.editError.length > 0) {
          Text(this.editError)
            .fontSize(HMOS_FONT_CAPTION_L)
            .fontColor(this.colors.error)
            .width('100%')
            .margin({ top: 8 })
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
              this.submitEditor();
  })
            .hoverEffect(HoverEffect.Highlight)
   }
        .width('100%')
        .margin({ top: 16 })
  }

  @Builder
  field(label: string, value: string, placeholder: string, onChange: (v: string) => void) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_L)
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
    .margin({ bottom: 12 })
  }

  @Builder
  switchRow(label: string, on: boolean, onChange: (v: boolean) => void) {
    Row() {
      Text(label)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: on })
        .selectedColor(switchSelectedColor(this.colors))
        .switchPointColor(switchPointColor(this.colors))
        .switchStyle(switchStyleFor(this.colors))
        .onChange(onChange)
    }
    .width('100%')
    .height(HMOS_TOUCH_TARGET_MIN)
  }

  /* ─────────── 删除确认 ─────────── */
  /* ── deleteConfirmSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  deleteConfirmSheetContent() {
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
          this.deleteId = 0;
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
          const id: number = this.deleteId;
          this.deleteId = 0;
          this.deleteName = '';
          let target: ReplaceRuleRow | null = null;
          for (let i = 0; i < this.vm.rules.length; i++) {
            if (this.vm.rules[i].id === id) {
              target = this.vm.rules[i];
              break;
            }
          }
          if (target !== null) {
            this.vm.deleteRule(target).then((): void => {
              this.afterVm();
            }).catch((e: Error) => {
              ToastHelper.short(`删除失败：${e.message}`);
            });
          }
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
  }
}
