/**
 * 书签页（我的 → 其它 → 书签）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/book/bookmark/BookmarkActivity.kt（路由 MainRouteAllBookmark，全部书签）
 *   · 列表按添加时间倒序：书名 · 章节名 / 备注 / 正文摘录 / 时间
 *   · 搜索（书名 / 章节名 / 备注）
 *   · 单条删除、删除该书全部、清空全部（均二次确认）
 *
 * 数据：viewmodel/BookmarkViewModel.ets → data/dao/BookmarkDao.ets（本次新建，表早已建好）
 */
import { router } from '@kit.ArkUI';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ToastHelper } from '../ui/ToastHelper';
import { ArrayDataSource } from '../ui/LazyData';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_TOUCH_TARGET_MIN, HMOS_RADIUS_BUTTON,
  HMOS_RADIUS_SMALL
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_LARGE } from '../theme/ThemeTokens';
import { BookmarkViewModel, BookmarkRow } from '../viewmodel/BookmarkViewModel';
import { HIcon } from '../ui/HarmonyIcon';
import { readerRouteOf } from '../utils/ReaderRoute';
import { BookDao } from '../data/dao/BookDao';
import { Book } from '../core/Book';
import { relationalStore } from '@kit.ArkData';
import { DbProvider } from '../data/db/DbProvider';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
const CIRCLE_BTN_SIZE: number = 36;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct BookmarkPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: BookmarkViewModel = new BookmarkViewModel(null);

  /**
   * LazyForEach 数据源。
   *
   * `LazyForEach(this.rowSource, …)` 会把每一条都建成节点（首帧卡 + 内存高）；
   * LazyForEach 只建可视区 + 少量缓冲。fallback 用空 BookmarkRow 兜底 —— 数据收缩的
   * 同一帧框架可能仍按旧索引来取，返回 undefined 会崩。
   */
  private rowSource: ArrayDataSource<BookmarkRow> =
    new ArrayDataSource<BookmarkRow>([],
      (): BookmarkRow => new BookmarkRow(0, '', '', '', 0, '', '', '', ''));
  /** 待删书签时间（0 = 无） */
  @State private deleteTime: number = 0;
  @State private deleteBookName: string = '';
  @State private deleteBookAuthor: string = '';
  @State private deleteChapter: string = '';
  /** 清空确认 */
  @State private showClearConfirm: boolean = false;
  /** 备注编辑弹窗 */
  @State private showNoteEditor: boolean = false;
  @State private editTime: number = 0;
  @State private editNote: string = '';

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
      BookmarkViewModel.create().then((vm: BookmarkViewModel) => {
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
    if (this.showNoteEditor) {
      this.showNoteEditor = false;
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

          // List 而非 Scroll+Column：ListView 回收划出屏幕的节点，
          // Scroll+ForEach 是全量创建、一个不回收（长列表会卡）。
          List() {
              if (this.vm.isEmpty) {
                ListItem() {
                  this.emptyView()
                }
                .accessibilityGroup(true)
              } else {
                LazyForEach(this.rowSource, (row: BookmarkRow) => {
                  ListItem() {
                    this.markCard(row)
                  }
                }, (row: BookmarkRow) => `${row.time}`)
              }
              ListItem() {
                Row()
                  .width('100%')
                  .height(HMOS_GAP_SECTION)
              }
              .accessibilityLevel('no')
            .width('100%')
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, top: HMOS_GAP_CARD })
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
      .title('书签', {
        systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
      })
      .menus(this.navMenus)
      .titleMode(NavigationTitleMode.Mini)
      .mode(NavigationMode.Stack)
      .navBarWidth('100%')

      if (this.showNoteEditor) {
        this.noteEditorOverlay()
      } else if (this.deleteTime !== 0) {
        this.deleteConfirmOverlay()
      } else if (this.showClearConfirm) {
        this.clearConfirmOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  /**
   * 导出书签（对照上游 export_bookmarks_json / export_bookmarks_markdown）。
   * 走 DocumentViewPicker 让用户自己选落点，不硬编码目录。
   */
  private exportBookmarks(asJson: boolean): void {
    if (this.vm.marks.length === 0) {
      ToastHelper.short('还没有书签可导出');
      return;
    }
    const content: string = asJson ? this.vm.exportJson() : this.vm.exportMarkdown();
    const name: string = `bookmarks_${Date.now()}.${asJson ? 'json' : 'md'}`;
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
      ToastHelper.short(asJson ? 'JSON 已导出' : 'Markdown 已导出');
    }).catch((raw: ESObject): void => {
      ToastHelper.short(`导出失败：${raw}`);
    });
  }

  /** 标题栏右侧内容（原自绘顶栏的右侧操作） */
  @Builder
  navMenus() {
    Row({ space: 8 }) {
      Text(` ${this.vm.totalCount}`)
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.onSurfaceVariant)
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
        .bindMenu([
          { value: '导出 JSON', action: () => {
            this.exportBookmarks(true);
          } },
          { value: '导出 Markdown', action: () => {
            this.exportBookmarks(false);
          } },
          { value: '刷新', action: () => {
            this.vm.refresh().then((): void => {
              this.afterVm();
            }).catch((e: Error) => {
              ToastHelper.short(`刷新失败：${e.message}`);
            });
          } },
          { value: '清空全部书签', action: () => {
            this.showClearConfirm = true;
          } }
        ])
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.vm.keyword, placeholder: '搜索书名 / 章节 / 备注' })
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
  markCard(row: BookmarkRow) {
    Column() {
      Row() {
        Column() {
          Text(row.bookName.length > 0 ? row.bookName.substring(0, 1) : '?')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onSecondaryContainer)
        }
        .width(32)
        .height(32)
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
          Row() {
            if (row.chapterName.length > 0) {
              Text(row.chapterName)
                .fontSize(HMOS_FONT_CAPTION_M)
                .fontColor(this.colors.primary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 150 })
            }
            Text(` · ${row.timeText}`)
              .fontSize(HMOS_FONT_CAPTION_M)
              .fontColor(this.colors.onSurfaceVariant)
          }
          .width('100%')
          .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      // 用户备注（上游 BookmarkEditContent：可编辑）
      if (row.content.length > 0) {
        Text(row.content)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ top: 8 })
      }
      Text(row.content.length > 0 ? '编辑备注' : '添加备注')
        .fontSize(HMOS_FONT_CAPTION_M)
        .fontColor(this.colors.primary)
        .padding({ top: 6 })
        .onTouch((event: TouchEvent): void => {
          event.stopPropagation();
        })
        .onClick((): void => {
          this.editTime = row.time;
          this.editNote = row.content;
          this.showNoteEditor = true;
        })
        .hoverEffect(HoverEffect.Highlight)

      // 正文摘录
      if (row.excerpt.length > 0) {
        Text(row.excerpt)
          .fontSize(HMOS_FONT_CAPTION_L)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ top: 6, left: 8 })
          .borderRadius(HMOS_RADIUS_SMALL)
      }
    }
    .width('100%')
    .padding(HMOS_GAP_CARD)
    .margin({ bottom: 8 })
    .borderRadius(HMOS_RADIUS_CARD)
    .backgroundColor(this.colors.surfaceContainerLow)
    // 点书签直接回到书里的那一处（上游 ReadBookmarkNavigateDelegate 的语义）。
    // 之前是跳书详情页 —— 用户还得自己找章节、自己翻到位置，书签等于没用。
    .onClick((): void => {
      if (row.bookUrl.length > 0) {
        const params: Record<string, ESObject> = {
          'bookUrl': row.bookUrl,
          'chapterIndex': row.chapterIndex,
          'chapterPos': row.chapterPos
        };
        // 书签只知道 bookUrl，类型得现查一次：漫画书跳文字阅读器会只显示图片地址
        DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
          const dao: BookDao = new BookDao(store);
          return dao.getBook(row.bookUrl);
        }).then((b: Book | null) => {
          router.pushUrl({ url: readerRouteOf(b === null ? 0 : b.type), params: params })
            .catch((e: Error) => {
              ToastHelper.short(`打开失败：${e.message}`);
            });
        }).catch((e: Error) => {
          ToastHelper.short(`打开失败：${e.message}`);
        });
      } else {
        ToastHelper.short('该书已不在书架');
      }
    })
    .hoverEffect(HoverEffect.Highlight)
    .gesture(LongPressGesture().onAction((): void => {
      this.deleteTime = row.time;
      this.deleteBookName = row.bookName;
      this.deleteBookAuthor = row.bookAuthor;
      this.deleteChapter = row.chapterName;
    }))
  }

  @Builder
  emptyView() {
    Column() {
      HIcon({ name: 'bookmark', iconSize: 48, color: this.colors.onSurfaceVariant })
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

  /* ─────────── 备注编辑（上游 BookmarkEditContent） ─────────── */

  @Builder
  noteEditorOverlay() {
    Column() {
      Column() {
        Text('编辑书签备注')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .width('100%')
          .margin({ bottom: 10 })
        TextArea({ text: this.editNote, placeholder: '记下这一处的想法…' })
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(this.colors.onSurface)
          .backgroundColor(this.colors.surfaceVariant)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .width('100%')
          .constraintSize({ minHeight: 80, maxHeight: 180 })
          .onChange((v: string): void => {
            this.editNote = v;
          })
        Row() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              this.showNoteEditor = false;
            })
            .hoverEffect(HoverEffect.Highlight)
          Text('保存')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.onPrimary)
            .height(HMOS_TOUCH_TARGET_MIN)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.colors.primary)
            .borderRadius(HMOS_RADIUS_BUTTON)
            .margin({ left: 12 })
            .onClick((): void => {
              this.vm.updateNote(this.editTime, this.editNote).then((): void => {
                this.showNoteEditor = false;
                this.afterVm();
              });
            })
            .hoverEffect(HoverEffect.Highlight)
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('88%')
      .padding(HMOS_GAP_CARD)
      .backgroundColor(this.colors.surfaceContainerHigh)
      .borderRadius(HMOS_RADIUS_CARD)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
  }

  /* ─────────── 删除确认（单条 / 该书全部） ─────────── */

  @Builder
  deleteConfirmOverlay() {
    Column() {
      Column() {
        Text('删除书签')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`「${this.deleteBookName}」${this.deleteChapter.length > 0 ? ` · ${this.deleteChapter}` : ''}`)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ bottom: 16 })

        Column() {
          Text('只删除这一条')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.error)
            .width('100%')
            .height(HMOS_TOUCH_TARGET_MIN)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              const t: number = this.deleteTime;
              this.resetDelete();
              this.vm.deleteOne(t).then((): void => {
                this.afterVm();
              }).catch((e: Error) => {
                ToastHelper.short(`删除失败：${e.message}`);
              });
            })
            .hoverEffect(HoverEffect.Highlight)
          Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
          Text('删除这本书的全部书签')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.error)
            .width('100%')
            .height(HMOS_TOUCH_TARGET_MIN)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              const n: string = this.deleteBookName;
              const a: string = this.deleteBookAuthor;
              this.resetDelete();
              this.vm.deleteByBook(n, a).then((): void => {
                this.afterVm();
              }).catch((e: Error) => {
                ToastHelper.short(`删除失败：${e.message}`);
              });
            })
            .hoverEffect(HoverEffect.Highlight)
          Divider().color(Md3ColorScheme.withAlpha(this.colors.onSurface, 0.08))
          Text('取消')
            .fontSize(HMOS_FONT_BODY_L)
            .fontColor(this.colors.primary)
            .width('100%')
            .height(HMOS_TOUCH_TARGET_MIN)
            .textAlign(TextAlign.Center)
            .onClick((): void => {
              this.resetDelete();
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

  private resetDelete(): void {
    this.deleteTime = 0;
    this.deleteBookName = '';
    this.deleteBookAuthor = '';
    this.deleteChapter = '';
  }

  @Builder
  clearConfirmOverlay() {
    Column() {
      Column() {
        Text('清空全部书签')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.colors.onSurface)
          .margin({ bottom: 8 })
        Text(`将删除全部 ${this.vm.totalCount} 条书签，不可撤销。`)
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
