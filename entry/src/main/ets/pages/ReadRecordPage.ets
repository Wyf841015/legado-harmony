/**
 * 阅读记录页（我的 → 其它 → 阅读记录）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/book/readRecord/ReadRecordActivity.kt + MainRouteReadRecordOverview（总览）
 *   · 列表按最后阅读时间倒序：书名 / 作者 / 本本阅读时长 / 最后阅读时刻
 *   · 搜索（书名或作者模糊）
 *   · 单条删除、清空全部（破坏性操作二次确认）
 *   · 总览：记录条数 + 累计阅读时长
 *
 * 数据：viewmodel/ReadRecordViewModel.ets → data/dao/ReadRecordDao.ets
 */
import { BottomSheet } from '../ui/BottomSheet';
import { router } from '@kit.ArkUI';
import { ArrayDataSource } from '../ui/LazyData';
import { ToastHelper } from '../ui/ToastHelper';
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';
import { BookDao } from '../data/dao/BookDao';
import { Book } from '../core/Book';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { HMOS_FONT_BODY_L, HMOS_FONT_BODY_M, HMOS_FONT_CAPTION_L, HMOS_FONT_CAPTION_M,
  HMOS_FONT_DISPLAY_S, HMOS_FONT_SUBTITLE_L, HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S,
  HMOS_GAP_CARD, HMOS_GAP_SECTION, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD,
  HMOS_RADIUS_SMALL, HMOS_TITLE_BAR_HEIGHT, HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import {
  ReadRecordViewModel, ReadRecordRow, READ_RECORD_VIEW_LABELS, READ_RECORD_VIEW_BOOK
} from '../viewmodel/ReadRecordViewModel';
import { HIcon } from '../ui/HarmonyIcon';
import { DropDownMenu, DropDownAction } from '../ui/DropDownMenu';
import { readerRouteOf } from '../utils/ReaderRoute';

const CLEAR_CONFIRM_SHEET_HEIGHT: number = 660;
const DELETE_CONFIRM_SHEET_HEIGHT: number = 660;
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct ReadRecordPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private recordMoreExpanded: boolean = false;
  @State private vm: ReadRecordViewModel = new ReadRecordViewModel(null);
  /** 阅读记录数据源：记录会越攒越多（每本读过的书一条），用 LazyForEach 只建可视区 */
  private recordSource: ArrayDataSource<ReadRecordRow> = new ArrayDataSource<ReadRecordRow>([], (): ReadRecordRow => new ReadRecordRow('', '', 0, 0, '', ''));
  /** 待删除行（null 表示无） */
  @State private deleteName: string = '';
  @State private deleteAuthor: string = '';
  /** 清空确认 */
  @State private showClearConfirm: boolean = false;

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
      ReadRecordViewModel.create().then((vm: ReadRecordViewModel) => {
        this.vm = vm;
        return vm.load();
      }).then((): void => {
        this.syncRows();
      }).catch((e: Error) => {
        ToastHelper.short(`加载失败：${e.message}`);
      });
  
  }

  /** 把 vm.rows 推进 LazyForEach 数据源（所有改动 rows 的路径都过 afterVm，这里统一同步） */
  private syncRows(): void {
    this.recordSource.setItems(this.vm.rows);
  }

  private afterVm(): void {
    this.syncRows();
    if (this.vm.lastMessage.length > 0) {
      ToastHelper.short(this.vm.lastMessage);
    }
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
    if (this.showClearConfirm) {
      this.showClearConfirm = false;
      return true;
    }
    return false;
  }

  /** 左滑露出的「删除」按钮：只填待删状态，复用已有二次确认遮罩 */
  @Builder
  deleteSwipeAction(row: ReadRecordRow) {
    Row() {
      HIcon({ name: 'trash', iconSize: 20, color: this.colors.onError })
      Text('删除')
        .fontSize(HMOS_FONT_CAPTION_L)
        .fontColor(this.colors.onError)
        .margin({ left: 4 })
    }
    .width(88)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.colors.error)
    .onClick(() => {
      this.deleteName = row.bookName;
      this.deleteAuthor = row.bookAuthor;
    })
    .hoverEffect(HoverEffect.Highlight)
  }

  build() {
    Stack() {
      Navigation() {
        Column() {

          if (this.vm.isSearch) {
            this.searchBar()
          }

          // 总览卡和记录放在同一个 List 里：
          //   · 总览卡作为第一个 ListItem，仍随列表一起滚（视觉不变）
          //   · 记录走 LazyForEach —— 不能套 Scroll，套了 LazyForEach 就失效（全量建节点）
          List() {
            ListItem() {
              this.summaryCard()
            }
            .accessibilityGroup(true)
            ListItem() {
              this.viewSwitch()
            }
            .accessibilityGroup(true)
            if (this.vm.isMultiSelect) {
              ListItem() {
                Row() {
                  Text(`已选 ${this.vm.selectedCount()} 条`)
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.onSurfaceVariant)
                    .layoutWeight(1)
                  Text('全选')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.primary)
                    .padding({ left: 8, right: 8 })
                    .onClick(() => this.vm.selectAll()).hoverEffect(HoverEffect.Highlight)
                  Text('取消')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.colors.primary)
                    .padding({ left: 8, right: 8 })
                    .onClick(() => this.vm.clearSelection()).hoverEffect(HoverEffect.Highlight)
                  Text('删除')
                    .fontSize(HMOS_FONT_CAPTION_M)
                    .fontColor(this.vm.selectedCount() > 0 ? this.colors.error
                      : this.colors.onSurfaceVariant)
                    .padding({ left: 8 })
                    .onClick(() => {
                      if (this.vm.selectedCount() > 0) {
                        this.vm.deleteSelected().then((): void => {
                          this.afterVm();
                        });
                      }
                    })
                    .hoverEffect(HoverEffect.Highlight)
                }
                .width('100%')
                .padding({ top: 8, bottom: 8 })
              }
            }
            if (this.vm.isEmpty) {
              ListItem() {
                this.emptyView()
              }
              .accessibilityGroup(true)
            } else {
              LazyForEach(this.recordSource, (row: ReadRecordRow) => {
                ListItem() {
                  this.recordCard(row)
                }
                .swipeAction({ end: this.deleteSwipeAction.bind(this, row) })
              }, (row: ReadRecordRow) => `${row.bookName}|${row.bookAuthor}|${row.lastReadMs}`)
            }
            ListItem() {
              Column() {
                Blank().height(HMOS_GAP_SECTION)
              }
            }
            .accessibilityLevel('no')
          }
          .layoutWeight(1)
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
          .scrollBar(BarState.Off)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.colors.background)
        .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
      }
      .hideTitleBar(false)
      .title('阅读记录', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.deleteName.length > 0) {
        BottomSheet({
          show: true,
          title: '删除阅读记录',
          sheetHeight: DELETE_CONFIRM_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.deleteName = '';
            this.deleteAuthor = '';
          },
        }) {
          this.deleteConfirmSheetContent()
        }
      } else if (this.showClearConfirm) {
        BottomSheet({
          show: true,
          title: '清空全部阅读记录',
          sheetHeight: CLEAR_CONFIRM_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showClearConfirm = false;
          },
        }) {
          this.clearConfirmSheetContent()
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
      // 阅读概览（月报 / 年报 / 月历热力图 / 阅读习惯）之前只藏在 ⋮ 菜单里，
      // 曝光太低；这里给一个常驻可见入口，⋮ 菜单保留刷新与清空。
      Text('概览')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .height(HMOS_TOUCH_TARGET_MIN)
        .padding({ left: 10, right: 10 })
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .accessibilityDescription('阅读概览：月报年报与阅读习惯')
        .onClick((): void => {
          router.pushUrl({ url: 'pages/ReadRecordOverviewPage' }).catch((e: Error) => {
            ToastHelper.short(`打开失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
      Text(this.vm.isMultiSelect ? '完成' : '多选')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .padding({ left: 8, right: 8 })
        .onClick((): void => {
          this.vm.toggleMultiSelect();
          this.afterVm();
        })
        .hoverEffect(HoverEffect.Highlight)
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
          { id: 'refresh', title: '刷新', action: () => {
            this.vm.refresh().then((): void => {
              this.afterVm();
            }).catch((e: Error) => {
              ToastHelper.short(`刷新失败：${e.message}`);
            });
          } },
          { id: 'clear', title: '清空全部记录', destructive: true, action: () => {
            this.showClearConfirm = true;
          } }
        ] as DropDownAction[],
        expanded: $recordMoreExpanded,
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
        .accessibilityDescription('更多菜单')
      }
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.vm.keyword, placeholder: '搜索书名或作者' })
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

  /* ─────────── 总览卡 ─────────── */

  @Builder
  summaryCard() {
    Row() {
      Column() {
        Text('记录条数')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
        Row() {
          Text(`${this.vm.totalCount}`)
            .fontSize(HMOS_FONT_DISPLAY_S)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.colors.onSurface)
          Text('条')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ left: 4, bottom: 4 })
          Blank()
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Column() {
        Text('累计阅读时长')
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
        Text(this.vm.totalDurationText)
          .fontSize(HMOS_FONT_TITLE_M)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.primary)
          .margin({ top: 6 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .margin({ bottom: HMOS_GAP_CARD })
  }

  /* ─────────── 三视图切换：按书 / 按天 / 按会话 ─────────── */
  @Builder
  viewSwitch() {
    Row() {
      ForEach(READ_RECORD_VIEW_LABELS, (label: string, index: number) => {
        Text(label)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(index === this.vm.viewMode ? this.colors.primary : this.colors.onSurfaceVariant)
          .backgroundColor(index === this.vm.viewMode
            ? this.colors.secondaryContainer : Color.Transparent)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(HMOS_RADIUS_BUTTON)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .onClick((): void => {
            if (index === this.vm.viewMode) {
              return;
            }
            this.vm.setViewMode(index).then((): void => {
              this.syncRows();
            }).catch((raw: ESObject): void => {
              ToastHelper.short('切换视图失败：' + `${raw}`);
            });
          })
          .hoverEffect(HoverEffect.Highlight)
      })
    }
    .width('100%')
    .margin({ bottom: HMOS_GAP_CARD })
  }

  /* ─────────── 记录卡 ─────────── */

  @Builder
  recordCard(row: ReadRecordRow) {
    Row() {
      if (this.vm.isMultiSelect && this.vm.viewMode === READ_RECORD_VIEW_BOOK) {
        Checkbox({ name: `record-${row.key}` })
          .select(this.vm.isSelected(row.key))
          .selectedColor(this.colors.primary)
          .margin({ right: 8 })
          .onTouch((event: TouchEvent): void => {
            event.stopPropagation();
          })
          .onChange((value: boolean): void => {
            this.vm.toggleSelect(row.key);
          })
      }
      // 封面占位（阅读记录无封面字段，用首字）
      Column() {
        Text(row.bookName.length > 0 ? row.bookName.substring(0, 1) : '?')
          .fontSize(HMOS_FONT_SUBTITLE_L)
          .fontColor(this.colors.onSecondaryContainer)
      }
      .width(40)
      .height(54)
      .borderRadius(HMOS_RADIUS_SMALL)
      .backgroundColor(this.colors.secondaryContainer)
      .justifyContent(FlexAlign.Center)

      Column() {
        Text(row.bookName)
          .fontSize(HMOS_FONT_BODY_L)
          .fontColor(this.colors.onSurface)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(row.bookAuthor.length > 0 ? row.bookAuthor : '佚名')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 2 })
        Row() {
          Text(row.durationText)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
          Text(' · ')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
          Text(row.lastReadText)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .width('100%')
        .margin({ top: 4 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 12 })
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    .alignItems(VerticalAlign.Top)
    .onClick((): void => {
      if (this.vm.isMultiSelect) {
        this.vm.toggleSelect(row.key);
      } else {
        this.openBookRecord(row);
      }
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(LongPressGesture().onAction((): void => {
      this.deleteName = row.bookName;
      this.deleteAuthor = row.bookAuthor;
    }))
  }

  /**
   * 按记录打开书籍：ReadRecord 只存书名+作者（联合主键），
   * 所以先去书架按 name+author 找 Book，再进阅读页 —— 阅读页本身会恢复到
   * 上次的章节与位置，这就是上游「点阅读记录继续读」的行为。
   */
  private openBookRecord(row: ReadRecordRow): void {
    if (row.viewKind === 'day') {
      ToastHelper.short('按天视图不直接跳书，请切到「按书」或「按会话」');
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      const dao: BookDao = new BookDao(store);
      return dao.getBookByNameAuthor(row.bookName, row.bookAuthor);
    }).then((book: Book | null) => {
      if (book === null) {
        ToastHelper.short(`书架里没有《${row.bookName}》，无法继续阅读`);
        return;
      }
      const params: Record<string, ESObject> = { 'bookUrl': book.bookUrl };
      const options: router.RouterOptions = { url: readerRouteOf(book.type), params: params };
      router.pushUrl(options).catch((raw: ESObject): void => {
        ToastHelper.short('打开阅读页失败：' + `${raw}`);
      });
    }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'clock', iconSize: 48, color: this.colors.onSurfaceVariant })
        .margin({ bottom: 12 })
      Text(this.vm.emptyText)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurfaceVariant)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 64 })
    .alignItems(HorizontalAlign.Center)
  }

  /* ─────────── 删除确认 ─────────── */
  /* ── deleteConfirmSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  deleteConfirmSheetContent() {
    Text(`确定删除「${this.deleteName}」的阅读记录？累计时长会一并扣除。`)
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
          this.deleteAuthor = '';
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
          const author: string = this.deleteAuthor;
          this.deleteName = '';
          this.deleteAuthor = '';
          let target: ReadRecordRow | null = null;
          for (let i = 0; i < this.vm.rows.length; i++) {
            if (this.vm.rows[i].bookName === name && this.vm.rows[i].bookAuthor === author) {
              target = this.vm.rows[i];
              break;
            }
          }
          if (target !== null) {
            this.vm.deleteOne(target).then((): void => {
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

  /* ─────────── 清空确认 ─────────── */
  /* ── clearConfirmSheetContent（系统半模态承载：遮罩/动画/关闭/材质/安全区由框架负责）── */
  @Builder
  clearConfirmSheetContent() {
    Text(`将删除全部 ${this.vm.totalCount} 条记录，累计阅读时长会归零。此操作不可撤销。`)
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
          this.showClearConfirm = false;
        })
        .hoverEffect(HoverEffect.Highlight)
      Text('清空')
        .fontSize(HMOS_FONT_BODY_L)
        .fontColor(this.colors.onError)
        .height(HMOS_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .backgroundColor(this.colors.error)
        .margin({ left: 12 })
        .onClick((): void => {
          this.showClearConfirm = false;
          this.vm.clearAll().then((): void => {
            this.afterVm();
          }).catch((e: Error) => {
            ToastHelper.short(`清空失败：${e.message}`);
          });
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
  }
}
