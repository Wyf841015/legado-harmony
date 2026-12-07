/**
 * TXT 目录规则页（我的 → 规则 → TXT 目录规则）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/book/txtTocRule/TxtTocRuleActivity.kt（路由 MainRouteTxtTocRule）
 *   · 列表：规则名 + 右侧启用开关 + 章节规则 / 卷规则 / 示例
 *   · 新建/编辑：名称 / 章节规则 / 卷规则 / 示例 / 排序号 / 启用
 *   · 长按删除（二次确认）+ 搜索
 *
 * 数据：viewmodel/SmallRuleViewModels.ets → data/dao/SmallRuleDaos.ets → txtTocRules 表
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
import { TxtTocRuleViewModel } from '../viewmodel/SmallRuleViewModels';
import {
  txtTocRulesToJson, parseTxtTocRulesJson, SmallRuleParseResult
} from '../viewmodel/SmallRuleIO';
import { TxtTocRule } from '../core/TxtTocRule';
import { HIcon } from '../ui/HarmonyIcon';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct TxtTocRulePage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: TxtTocRuleViewModel = new TxtTocRuleViewModel(null);

  /**
   * LazyForEach 数据源。
   *
   * `LazyForEach(this.rowSource, …)` 会把每一条都建成节点（首帧卡 + 内存高）；
   * LazyForEach 只建可视区 + 少量缓冲。fallback 用空 TxtTocRule 兜底 —— 数据收缩的
   * 同一帧框架可能仍按旧索引来取，返回 undefined 会崩。
   */
  private rowSource: ArrayDataSource<TxtTocRule> =
    new ArrayDataSource<TxtTocRule>([], (): TxtTocRule => new TxtTocRule());

  @State private showEditor: boolean = false;
  @State private isNew: boolean = true;
  @State private editId: number = 0;
  @State private fName: string = '';
  @State private fChapterRule: string = '';
  @State private fVolumeRule: string = '';
  @State private fExample: string = '';
  @State private fSerial: string = '0';
  @State private fEnable: boolean = true;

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
      TxtTocRuleViewModel.create().then((vm: TxtTocRuleViewModel) => {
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
    const b: TxtTocRule = this.vm.blank();
    this.isNew = true;
    this.editId = 0;
    this.fName = '';
    this.fChapterRule = '';
    this.fVolumeRule = '';
    this.fExample = '';
    this.fSerial = `${b.serialNumber}`;
    this.fEnable = true;
    this.showEditor = true;
  }

  private openEdit(rule: TxtTocRule): void {
    this.isNew = false;
    this.editId = rule.id;
    this.fName = rule.name;
    this.fChapterRule = rule.chapterRule;
    this.fVolumeRule = rule.volumeRule;
    this.fExample = rule.example;
    this.fSerial = `${rule.serialNumber}`;
    this.fEnable = rule.enable;
    this.showEditor = true;
  }

  private submit(): void {
    const r: TxtTocRule = new TxtTocRule();
    r.id = this.editId;
    r.name = this.fName.trim();
    r.chapterRule = this.fChapterRule.trim();
    r.volumeRule = this.fVolumeRule.trim();
    r.example = this.fExample.trim();
    const n: number = Number(this.fSerial);
    r.serialNumber = Number.isFinite(n) ? n : 0;
    r.enable = this.fEnable;
    this.vm.save(r, this.isNew).then((ok: boolean) => {
      if (ok) {
        this.showEditor = false;
      }
      this.afterVm();
    }).catch((e: Error) => {
      ToastHelper.short(`保存失败：${e.message}`);
    });
  }

  /** 导出全部 TXT 目录规则为 JSON */
  private exportRules(): void {
    if (this.vm.rules.length === 0) {
      ToastHelper.short('还没有规则可导出');
      return;
    }
    const content: string = txtTocRulesToJson(this.vm.rules);
    const name: string = `txt_toc_rules_${Date.now()}.json`;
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

  /** 从 JSON 文件导入 TXT 目录规则（逐条落库，坏数据跳过） */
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
    const result: SmallRuleParseResult<TxtTocRule> = parseTxtTocRulesJson(text);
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
                LazyForEach(this.rowSource, (rule: TxtTocRule, index: number) => {
                  ListItem() {
                    this.ruleCard(rule, index)
                  }
                }, (rule: TxtTocRule) =>
                  `${rule.id}-${this.vm.isSelected(rule) ? 1 : 0}-${rule.name}`
                  + `-${rule.chapterRule}-${rule.serialNumber}`)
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
      .title('TXT 目录规则', {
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
      Text('预览')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.primary)
        .height(32)
        .responseRegion({ x: 0, y: -6, width: '100%', height: HMOS_TOUCH_TARGET_MIN })
        .padding({ left: 12, right: 12 })
        .borderRadius(HMOS_RADIUS_CARD)
        .backgroundColor(Md3ColorScheme.withAlpha(this.colors.primary, 0.12))
        .margin({ right: 8 })
        .textAlign(TextAlign.Center)
        .accessibilityDescription('规则预览')
        .onClick((): void => {
          router.pushUrl({ url: 'pages/TxtTocRulePreviewPage' }).catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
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
      TextInput({ text: this.vm.keyword, placeholder: '搜索规则名或章节规则' })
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
  ruleCard(rule: TxtTocRule, index: number) {
    Column() {
      Row() {
        if (this.vm.isMultiSelect) {
          Checkbox({ name: `toc_${rule.id}` }).select(this.vm.isSelected(rule))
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
        Text(`#${rule.serialNumber}`)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ right: 8 })
        if (!this.vm.isMultiSelect) {
          Toggle({ type: ToggleType.Switch, isOn: rule.enable })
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

      Text(`章节：${rule.chapterRule.length > 0 ? rule.chapterRule : '(未配置)'}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      if (rule.volumeRule.length > 0) {
        Text(`卷：${rule.volumeRule}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 2 })
      }
      if (rule.example.length > 0) {
        Text(`示例：${rule.example}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 2 })
      }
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
        this.deleteName = rule.name;
      }
    }))
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'square_grid_2x2', iconSize: 48, color: this.colors.onSurfaceVariant })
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
        Text(this.isNew ? '新建 TXT 目录规则' : '编辑 TXT 目录规则')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 12 })

        Scroll() {
          Column() {
            this.field('规则名', this.fName, '例如：标准中文网文', (v: string): void => {
              this.fName = v;
            })
            this.field('章节规则', this.fChapterRule, '匹配章节标题的正则', (v: string): void => {
              this.fChapterRule = v;
            })
            this.field('卷规则（可空）', this.fVolumeRule, '匹配卷标题的正则', (v: string): void => {
              this.fVolumeRule = v;
            })
            this.field('示例（可空）', this.fExample, '一段用于测试的样例行', (v: string): void => {
              this.fExample = v;
            })
            this.field('排序号', this.fSerial, '数字越小越靠前', (v: string): void => {
              this.fSerial = v;
            })
            Row() {
              Text('启用')
                .fontSize(HMOS_FONT_BODY_M)
                .fontColor(this.colors.onSurface)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.fEnable })
                .selectedColor(this.colors.primary)
                .onChange((v: boolean): void => {
                  this.fEnable = v;
                })
            }
            .width('100%')
            .height(HMOS_TOUCH_TARGET_MIN)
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
        Text('删除 TXT 目录规则')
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
              let target: TxtTocRule | null = null;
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
