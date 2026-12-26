/**
 * 字典规则页（我的 → 规则 → 字典规则）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/book/dict/DictRuleActivity.kt（路由 MainRouteDictRule）
 *   · 列表：规则名 + 右侧启用开关 + 「URL 规则 → 展示规则」+ 排序号
 *   · 新建/编辑：名称 / URL 规则 / 展示规则 / 排序号 / 启用
 *   · 长按删除（二次确认）+ 搜索
 *
 * 数据：viewmodel/SmallRuleViewModels.ets → data/dao/SmallRuleDaos.ets → dictRules 表
 */
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { ToastHelper } from '../ui/ToastHelper';
import { ArrayDataSource } from '../ui/LazyData';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_TAG,
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE,
  switchSelectedColor,
  switchPointColor,
  switchStyleFor,
} from '../theme/ThemeTokens';
import { DictRuleViewModel } from '../viewmodel/SmallRuleViewModels';
import {
  dictRulesToJson, parseDictRulesJson, SmallRuleParseResult
} from '../viewmodel/SmallRuleIO';
import { DictRule } from '../core/DictRule';
import { LocalDictionaryStore, LOCAL_DICT_PREFIX, LocalDictImportResult, LocalDictImportItem } from '../translate/LocalDictionaryStore';
import { HIcon } from '../ui/HarmonyIcon';

const DELETE_SHEET_HEIGHT: number = 660;
const EDITOR_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct DictRulePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: DictRuleViewModel = new DictRuleViewModel(null);

  /* 编辑弹窗 */
  @State private showEditor: boolean = false;
  @State private isNew: boolean = true;
  @State private fName: string = '';
  /** 编辑时记住原 name（主键），用于改名检测 */
  @State private fOldName: string = '';
  @State private fUrlRule: string = '';
  @State private fShowRule: string = '';
  @State private fSort: string = '0';
  @State private fEnabled: boolean = true;

  /* 删除确认 */
  @State private deleteName: string = '';

  /**
   * LazyForEach 数据源。
   *
   * 字典规则可能上千条，`ForEach 直接吃 vm.rows 数组` 会一次性把每一条都建成节点
   * （首帧卡 + 内存高）。换成 LazyForEach 后只建可视区 + 少量缓冲。
   * fallback 用空 DictRule 兜底：数据收缩的同一帧框架可能仍按旧索引来取，
   * 返回 undefined 会直接崩。
   * key 必须稳定且带状态位 —— 勾选/启用状态变了要重建那一行。
   */
  private ruleSource: ArrayDataSource<DictRule> =
    new ArrayDataSource<DictRule>([], (): DictRule => new DictRule());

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
      DictRuleViewModel.create().then((vm: DictRuleViewModel) => {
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
    this.ruleSource.setItems(this.vm.rows);
  }

  private afterVm(): void {
    this.syncSource();
    if (this.vm.lastMessage.length > 0) {
      ToastHelper.short(this.vm.lastMessage);
    }
  }

  private openNew(): void {
    const b: DictRule = this.vm.blank();
    this.isNew = true;
    this.fOldName = '';
    this.fName = '';
    this.fUrlRule = '';
    this.fShowRule = '';
    this.fSort = `${b.sortNumber}`;
    this.fEnabled = true;
    this.showEditor = true;
  }

  private openEdit(rule: DictRule): void {
    this.isNew = false;
    this.fOldName = rule.name;
    this.fName = rule.name;
    this.fUrlRule = rule.urlRule;
    this.fShowRule = rule.showRule;
    this.fSort = `${rule.sortNumber}`;
    this.fEnabled = rule.enabled;
    this.showEditor = true;
  }

  private submit(): void {
    const r: DictRule = new DictRule();
    r.name = this.fName.trim();
    r.urlRule = this.fUrlRule.trim();
    r.showRule = this.fShowRule.trim();
    const n: number = Number(this.fSort);
    r.sortNumber = Number.isFinite(n) ? n : 0;
    r.enabled = this.fEnabled;
    this.vm.save(r, this.isNew, this.fOldName).then((ok: boolean) => {
      if (ok) {
        this.showEditor = false;
      }
      this.afterVm();
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  /** 导入本地 StarDict 词典 ZIP：解压入库 + 自动创建 local:// 字典规则 */
  private async importLocalDictZip(): Promise<void> {
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['本地词典 ZIP|.zip'];
    const pickerView: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
    let uris: string[] = [];
    try {
      uris = await pickerView.select(opts);
    } catch (raw) {
      ToastHelper.short(`选择文件失败：${raw}`);
      return;
    }
    if (uris.length === 0) {
      return;
    }
    ToastHelper.short('正在导入本地词典…');
    const result: LocalDictImportResult = await LocalDictionaryStore.importZip(uris[0]);
    if (!result.ok) {
      ToastHelper.short(result.error.length > 0 ? result.error : '导入失败');
      return;
    }
    let saved: number = 0;
    for (let i = 0; i < result.items.length; i++) {
      const item: LocalDictImportItem = result.items[i];
      let ruleName: string = item.name.trim().length > 0 ? item.name.trim() : item.id;
      let seq: number = 2;
      while (this.vm.rules.some((r: DictRule): boolean => r.name === ruleName)) {
        ruleName = `${item.name} ${seq}`;
        seq++;
      }
      const rule: DictRule = new DictRule();
      rule.name = ruleName;
      rule.urlRule = LOCAL_DICT_PREFIX + item.id;
      rule.showRule = '';
      rule.sortNumber = this.vm.rules.length + i;
      rule.enabled = true;
      const ok: boolean = await this.vm.save(rule, true, '');
      if (ok) {
        saved++;
      }
    }
    await this.vm.load();
    this.syncSource();
    ToastHelper.short(saved > 0 ? `已导入 ${saved} 本本地词典` : '本地词典保存失败');
  }

  /** 导出全部字典规则为 JSON */
  private exportRules(): void {
    if (this.vm.rules.length === 0) {
      ToastHelper.short('还没有规则可导出');
      return;
    }
    const content: string = dictRulesToJson(this.vm.rules);
    const name: string = `dict_rules_${Date.now()}.json`;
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

  /** 从 JSON 文件导入字典规则（逐条落库，坏数据跳过） */
  private async importRules(): Promise<void> {
    const opts = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['.json'];
    const pickerView = new picker.DocumentViewPicker(getContext(this));
    let uris: string[] = [];
    try {
      uris = await pickerView.select(opts);
    } catch (raw) {
      ToastHelper.short(`选择文件失败：${raw}`);
      return;
    }
    if (uris.length === 0) {
      return;
    }
    let text: string = '';
    try {
      const file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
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
    } catch (raw) {
      ToastHelper.short(`读取文件失败：${raw}`);
      return;
    }
    const result: SmallRuleParseResult<DictRule> = parseDictRulesJson(text);
    if (!result.ok) {
      ToastHelper.short(`导入失败：${result.error}`);
      return;
    }
    ToastHelper.short(`解析到 ${result.rules.length} 条，跳过 ${result.skipped} 条`);
    let saved: number = 0;
    let failed: number = 0;
    let firstError: string = '';
    for (let i = 0; i < result.rules.length; i++) {
      const ok: boolean = await this.vm.save(result.rules[i], true, '');
      if (ok) {
        saved++;
      } else {
        failed++;
        if (firstError.length === 0) {
          firstError = this.vm.lastMessage;
        }
      }
    }
    await this.vm.load();
    let summary: string = `导入完成：成功 ${saved} 条，失败 ${failed} 条`;
    if (firstError.length > 0) {
      summary += `（${firstError}）`;
    }
    ToastHelper.short(summary);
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
          this.searchBar()
          if (this.vm.isMultiSelect) {
            this.batchBar()
          }

          // List 而非 Scroll+Column：ListView 会回收划出屏幕的子节点，
          // Scroll+ForEach 是全部创建、一个都不回收（字典规则攒到几百条就明显卡）。
          List() {
            if (this.vm.isEmpty) {
              ListItem() {
                this.emptyView()
              }
              .accessibilityGroup(true)
            } else {
              LazyForEach(this.ruleSource, (rule: DictRule, index: number) => {
                ListItem() {
                  this.ruleCard(rule, index)
                }
              }, (rule: DictRule) =>
                `${rule.name}-${this.vm.isSelected(rule) ? 1 : 0}-${rule.urlRule}`
                + `-${rule.showRule}-${rule.enabled ? 1 : 0}`)
            }
            ListItem() {
              Row()
                .width('100%')
                .height(HMOS_GAP_SECTION)
            }
            .accessibilityLevel('no')
          }
          .layoutWeight(1)
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
          .scrollBar(BarState.Off)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title('字典规则', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showEditor) {
        BottomSheet({
          show: true,
          title: this.isNew ? '新建字典规则' : '编辑字典规则',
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
      } else if (this.deleteName.length > 0) {
        BottomSheet({
          show: true,
          title: '删除字典规则',
          sheetHeight: DELETE_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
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
      Text(` ${this.vm.totalCount}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
      Text('导入')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(32)
        .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 12, right: 12 })
        .margin({ right: 8 })
        .onClick((): void => {
          this.importRules();
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('导出')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(32)
        .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 12, right: 12 })
        .margin({ right: 8 })
        .onClick((): void => {
          this.exportRules();
        })
        .hoverEffect(HoverEffect.Highlight)
      Text(this.vm.isMultiSelect ? '完成' : '多选')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(32)
        .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 12, right: 12 })
        .margin({ right: 8 })
        .onClick((): void => {
          this.vm.toggleMultiSelect();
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

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.vm.keyword, placeholder: '搜索规则名或 URL 规则' })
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
      Text('本地词典')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.primary)
        .padding({ left: 8, right: 4, top: 8, bottom: 8 })
        .responseRegion({ x: 0, y: 0, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .accessibilityDescription('导入本地 StarDict 词典 ZIP')
        .onClick((): void => {
          this.importLocalDictZip();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
  }

  @Builder
  batchBar() {
    Row() {
      Text(`已选 ${this.vm.selectedCount()}`)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
      Text('全选').fontSize(HMOS_FONT_CAPTION_L).fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 }).onClick((): void => {
          this.vm.selectAllVisible();
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('取消').fontSize(HMOS_FONT_CAPTION_L).fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 }).onClick((): void => {
          this.vm.clearSelection();
        })
        .hoverEffect(HoverEffect.Highlight)
      Blank()
      Text('启用').fontSize(HMOS_FONT_CAPTION_L).fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 }).onClick((): void => {
          this.vm.batchSetEnabled(true).then((): void => this.afterVm());
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('禁用').fontSize(HMOS_FONT_CAPTION_L).fontColor(this.colors.onSurfaceVariant)
        .padding({ left: 8, right: 8 }).onClick((): void => {
          this.vm.batchSetEnabled(false).then((): void => this.afterVm());
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('删除').fontSize(HMOS_FONT_CAPTION_L).fontColor(this.colors.error)
        .padding({ left: 8, right: 8 }).onClick((): void => {
          this.vm.batchDelete().then((): void => this.afterVm());
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%').height(40)
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE })
    .backgroundColor(this.colors.surfaceContainer)
  }

  @Builder
  ruleCard(rule: DictRule, index: number) {
    Column() {
      Row() {
        if (this.vm.isMultiSelect) {
          Checkbox({ name: `dict_${rule.name}` }).select(this.vm.isSelected(rule))
            .onChange((_: boolean): void => {
              this.vm.toggleSelected(rule);
            }).margin({ right: 8 })
        }
        Text(rule.name)
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(`#${rule.sortNumber}`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ right: 8 })
        if (!this.vm.isMultiSelect) {
          Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
            .selectedColor(switchSelectedColor(this.colors))
            .switchPointColor(switchPointColor(this.colors))
            .switchStyle(switchStyleFor(this.colors))
            .onChange((_: boolean): void => {
              this.vm.toggle(rule).then((): void => {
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

      Text(rule.urlRule)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ bottom: 2 })
      Text(`展示：${rule.showRule.length > 0 ? rule.showRule : '(未配置)'}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Row() {
        Row({ space: 2 }) {
          HIcon({ name: 'arrow_up', iconSize: HMOS_FONT_CAPTION_M, color: this.colors.primary })
          Text('上移').fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.primary)
        }
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            this.vm.moveVisible(index, index - 1).then((): void => this.afterVm());
          })
          .hoverEffect(HoverEffect.Highlight)
        Row({ space: 2 }) {
          HIcon({ name: 'arrow_down', iconSize: HMOS_FONT_CAPTION_M, color: this.colors.primary })
          Text('下移').fontSize(HMOS_FONT_CAPTION_M).fontColor(this.colors.primary)
        }
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            this.vm.moveVisible(index, index + 1).then((): void => this.afterVm());
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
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
        this.deleteName = rule.name;
      }
    }))
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'doc_text', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 12 })
      Text(this.vm.emptyText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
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
            this.field('规则名', this.fName, '例如：维基百科', (v: string): void => {
              this.fName = v;
            }, this.isNew)
            this.field('URL 规则', this.fUrlRule, '搜索地址，含 {{key}} 占位', (v: string): void => {
              this.fUrlRule = v;
            }, true)
            this.field('展示规则', this.fShowRule, '从返回页面提取释义的规则', (v: string): void => {
              this.fShowRule = v;
            }, true)
            this.field('排序号', this.fSort, '数字越小越靠前', (v: string): void => {
              this.fSort = v;
            }, true)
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
          .width('100%')
   }
        .constraintSize({ maxHeight: 360 })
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
        .margin({ top: 16 })
  }

  @Builder
  field(label: string, value: string, placeholder: string, onChange: (v: string) => void, editable: boolean) {
    Column() {
      Text(label)
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .margin({ bottom: 4 })
      TextInput({ text: value, placeholder: placeholder })
        .enabled(editable)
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
          const name: string = this.deleteName;
          this.deleteName = '';
          let target: DictRule | null = null;
          for (let i = 0; i < this.vm.rules.length; i++) {
            if (this.vm.rules[i].name === name) {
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
