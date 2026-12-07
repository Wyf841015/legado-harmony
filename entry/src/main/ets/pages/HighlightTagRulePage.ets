/**
 * 标签规则页（我的 → 规则 → 标签规则）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/book/highlightTagRule/HighlightTagRuleActivity.kt（路由 MainRouteHighlightTagRule）
 *   · 列表：标签名 + 右侧启用开关 + 匹配正则 + 排序号
 *   · 新建/编辑：标签名 / 匹配规则（正则）/ 排序号 / 启用
 *   · 长按删除（二次确认）+ 搜索
 *
 * 数据：viewmodel/SmallRuleViewModels.ets → HighlightTagRuleDao → highlightTagRules 表
 * 注意：该表此前在 Schema 中缺失（实体已迁移），本次补 DDL + 迁移 v2，老库自动升级。
 */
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
  HMOS_DIALOG_MAX_WIDTH
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { HighlightTagRuleViewModel } from '../viewmodel/SmallRuleViewModels';
import {
  highlightTagRulesToJson, parseHighlightTagRulesJson, SmallRuleParseResult
} from '../viewmodel/SmallRuleIO';
import { HighlightTagRule } from '../core/HighlightTagRule';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct HighlightTagRulePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: HighlightTagRuleViewModel = new HighlightTagRuleViewModel(null);

  /**
   * LazyForEach 数据源。
   *
   * `LazyForEach(this.rowSource, …)` 会把每一条都建成节点（首帧卡 + 内存高）；
   * LazyForEach 只建可视区 + 少量缓冲。fallback 用空 HighlightTagRule 兜底 —— 数据收缩的
   * 同一帧框架可能仍按旧索引来取，返回 undefined 会崩。
   */
  private rowSource: ArrayDataSource<HighlightTagRule> =
    new ArrayDataSource<HighlightTagRule>([], (): HighlightTagRule => new HighlightTagRule());

  @State private showEditor: boolean = false;
  @State private isNew: boolean = true;
  @State private editId: number = 0;
  @State private fTitle: string = '';
  @State private fPattern: string = '';
  @State private fOrder: string = '0';
  @State private fEnabled: boolean = true;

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
      HighlightTagRuleViewModel.create().then((vm: HighlightTagRuleViewModel) => {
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

  private openNew(): void {
    const b: HighlightTagRule = this.vm.blank();
    this.isNew = true;
    this.editId = 0;
    this.fTitle = '';
    this.fPattern = '';
    this.fOrder = `${b.order}`;
    this.fEnabled = true;
    this.showEditor = true;
  }

  private openEdit(rule: HighlightTagRule): void {
    this.isNew = false;
    this.editId = rule.id;
    this.fTitle = rule.title;
    this.fPattern = rule.pattern;
    this.fOrder = `${rule.order}`;
    this.fEnabled = rule.enabled;
    this.showEditor = true;
  }

  private submit(): void {
    const r: HighlightTagRule = new HighlightTagRule();
    r.id = this.editId;
    r.title = this.fTitle.trim();
    r.pattern = this.fPattern.trim();
    const n: number = Number(this.fOrder);
    r.order = Number.isFinite(n) ? n : 0;
    r.enabled = this.fEnabled;
    this.vm.save(r, this.isNew).then((ok: boolean) => {
      if (ok) {
        this.showEditor = false;
      }
      this.afterVm();
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  /** 导出全部标签规则为 JSON */
  private exportRules(): void {
    if (this.vm.rules.length === 0) {
      ToastHelper.short('还没有规则可导出');
      return;
    }
    const content: string = highlightTagRulesToJson(this.vm.rules);
    const name: string = `highlight_rules_${Date.now()}.json`;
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

  /** 从 JSON 文件导入标签规则（逐条落库，坏数据跳过） */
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
    const result: SmallRuleParseResult<HighlightTagRule> = parseHighlightTagRulesJson(text);
    if (!result.ok) {
      ToastHelper.short(`导入失败：${result.error}`);
      return;
    }
    ToastHelper.short(`解析到 ${result.rules.length} 条，跳过 ${result.skipped} 条`);
    let saved: number = 0;
    let failed: number = 0;
    let firstError: string = '';
    for (let i = 0; i < result.rules.length; i++) {
      const ok: boolean = await this.vm.save(result.rules[i], true);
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

          // List 而非 Scroll+Column：ListView 回收划出屏幕的节点，
          // Scroll+ForEach 是全量创建、一个不回收（长列表会卡）。
          List() {
              if (this.vm.isEmpty) {
                ListItem() {
                  this.emptyView()
                }
                .accessibilityGroup(true)
              } else {
                LazyForEach(this.rowSource, (rule: HighlightTagRule, index: number) => {
                  ListItem() {
                    this.ruleCard(rule, index)
                  }
                }, (rule: HighlightTagRule) =>
                  `${rule.id}-${this.vm.isSelected(rule) ? 1 : 0}-${rule.title}`
                  + `-${rule.pattern}-${rule.order}-${rule.enabled ? 1 : 0}`)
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
      .title('标签规则', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showEditor) {
        this.editorOverlay()
      } else if (this.deleteId !== 0) {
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
        .accessibilityDescription('新建标签规则')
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
      TextInput({ text: this.vm.keyword, placeholder: '搜索标签名或匹配规则' })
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
  ruleCard(rule: HighlightTagRule, index: number) {
    Column() {
      Row() {
        if (this.vm.isMultiSelect) {
          Checkbox({ name: `tag_${rule.id}` }).select(this.vm.isSelected(rule))
            .onChange((_: boolean): void => {
              this.vm.toggleSelected(rule);
            }).margin({ right: 8 })
        }
        Text(rule.title)
          .fontSize(HMOS_FONT_BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(`#${rule.order}`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ right: 8 })
        if (!this.vm.isMultiSelect) {
          Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
            .selectedColor(this.colors.primary)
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

      Text(rule.pattern)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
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
        this.deleteId = rule.id;
        this.deleteName = rule.title;
      }
    }))
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'bookmark_fill', iconSize: 48, color: this.colors.onSurfaceVariant })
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

  @Builder
  editorOverlay() {
    Column() {
      Column() {
        Text(this.isNew ? '新建标签规则' : '编辑标签规则')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 12 })

        this.field('标签名', this.fTitle, '例如：人名 / 功法', (v: string): void => {
          this.fTitle = v;
        })
        this.field('匹配规则', this.fPattern, '正则表达式', (v: string): void => {
          this.fPattern = v;
        })
        this.field('排序号', this.fOrder, '数字越小越靠前', (v: string): void => {
          this.fOrder = v;
        })

        Row() {
          Text('启用')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurface)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.fEnabled })
            .selectedColor(this.colors.primary)
            .onChange((v: boolean): void => {
              this.fEnabled = v;
            })
        }
        .width('100%')
        .height(HMOS_TOUCH_TARGET_MIN)
        .margin({ bottom: 8 })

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
      }
      .width('90%')
      .constraintSize({ maxWidth: HMOS_DIALOG_MAX_WIDTH })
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
  deleteOverlay() {
    Column() {
      Column() {
        Text('删除标签规则')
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
              let target: HighlightTagRule | null = null;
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
