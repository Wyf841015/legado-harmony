/**
 * 划线 / 笔记列表页。
 *
 * 入口：阅读页 → 更多 → 数据 → 查看划线
 * 数据：MarkingViewModel.loadBook() 拿全书标记（rows 已摊平，含章节/文本/笔记/颜色）
 * 点击条目：写 AppStorage 的跳转键后 router.back()，阅读页 onPageShow 读取并跳到对应章。
 */
import { router } from '@kit.ArkUI';
import { MarkingViewModel, MarkingRow } from '../viewmodel/MarkingViewModel';
import { ToastHelper } from '../ui/ToastHelper';
import { MD3_RADIUS_LARGE, Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import {
  HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_RADIUS_CARD,
  HMOS_FONT_TITLE_S, HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_CAPTION_M,
  HMOS_TOUCH_TARGET_MIN,
} from '../theme/HmosTokens';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 书信息（阅读页写入） */
const MARK_BOOK_NAME: string = 'markBookName';
const MARK_BOOK_AUTHOR: string = 'markBookAuthor';
/** 列表点击后写跳转键，阅读页 onPageShow 消费 */
const MARK_JUMP_CHAPTER: string = 'markJumpChapter';
const MARK_JUMP_POS: string = 'markJumpPos';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

@Entry
@Component
struct MarkingListPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private vm: MarkingViewModel | null = null;
  @State private rows: MarkingRow[] = [];
  @State private loading: boolean = true;
  @State private filter: number = 0; // 0 全部 / 1 划线 / 2 笔记

  private bookName: string = '';
  private bookAuthor: string = '';

  aboutToAppear(): void {
    this.bookName = AppStorage.get<string>(MARK_BOOK_NAME) ?? '';
    this.bookAuthor = AppStorage.get<string>(MARK_BOOK_AUTHOR) ?? '';
    this.load();
  }

  onPageShow(): void {
    // 从编辑面板返回时刷新（标记可能已改）
    if (this.vm !== null && !this.loading) {
      this.load();
    }
  }

  private async load(): Promise<void> {
    this.loading = true;
    try {
      const vm: MarkingViewModel = this.vm === null
        ? await MarkingViewModel.create() : this.vm;
      this.vm = vm;
      vm.bindBook(this.bookName, this.bookAuthor, '');
      await vm.loadBook();
      this.rows = vm.rows.slice();
    } catch (e) {
      ToastHelper.short('读取划线失败：' + `${e}`);
      this.rows = [];
    } finally {
      this.loading = false;
    }
  }

  private filteredRows(): MarkingRow[] {
    if (this.filter === 0) {
      return this.rows;
    }
    return this.rows.filter((r: MarkingRow): boolean =>
      this.filter === 1 ? !r.hasNote : r.hasNote);
  }

  private jumpTo(r: MarkingRow): void {
    AppStorage.setOrCreate<number>(MARK_JUMP_CHAPTER, r.chapterIndex);
    AppStorage.setOrCreate<number>(MARK_JUMP_POS, r.chapterPosition);
    router.back();
  }

  @Builder
  filterTab(label: string, value: number) {
    Text(label)
      .fontSize(HMOS_FONT_BODY_M)
      .fontColor(this.filter === value ? this.colors.primary : this.colors.onSurfaceVariant)
      .height(HMOS_TOUCH_TARGET_MIN)
      .padding({ left: 14, right: 14 })
      .borderRadius(HMOS_RADIUS_CARD)
      .backgroundColor(this.filter === value
        ? Md3ColorScheme.withAlpha(this.colors.primary, 0.14) : Color.Transparent)
      .onClick(() => { this.filter = value; })
  }

  build() {
    Column() {
      // 标题栏
      Row() {
        Text('‹')
          .fontSize(28)
          .fontColor(this.colors.onSurface)
          .width(44)
          .height(44)
          .textAlign(TextAlign.Center)
          .onClick(() => { router.back(); })
        Text('划线和笔记')
          .fontSize(HMOS_FONT_TITLE_S)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
        Text(this.rows.length + ' 条')
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
      }
      .width('100%')
      .height(56)
      .padding({ left: 8, right: 16 })

      // 筛选：全部 / 划线 / 笔记
      Row() {
        this.filterTab('全部 ' + this.rows.length, 0)
        this.filterTab('划线 ' + this.rows.filter((r: MarkingRow) => !r.hasNote).length, 1)
        this.filterTab('笔记 ' + this.rows.filter((r: MarkingRow) => r.hasNote).length, 2)
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 8 })

      if (this.loading) {
        Column() {
          Text('加载中…')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.filteredRows().length === 0) {
        Column() {
          Text('这本书还没有划线和笔记')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.onSurfaceVariant)
          Text('在阅读页长按选中文字，点「划线」或「写笔记」即可添加')
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.onSurfaceVariant)
            .margin({ top: 8 })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding({ left: 32, right: 32 })
      } else {
        List() {
          ForEach(this.filteredRows(), (r: MarkingRow) => {
            ListItem() {
              Row() {
                // 颜色条：一眼区分划线颜色
                Column()
                  .width(4)
                  .height(44)
                  .borderRadius(2)
                  .backgroundColor(r.displayColor)
                  .margin({ right: 12 })
                Column() {
                  Row() {
                    Text(r.chapterName)
                      .fontSize(HMOS_FONT_CAPTION_M)
                      .fontColor(this.colors.onSurfaceVariant)
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    if (r.hasNote) {
                      Text('笔记')
                        .fontSize(HMOS_FONT_CAPTION_M)
                        .fontColor(this.colors.primary)
                        .margin({ left: 8 })
                    }
                  }
                  .width('100%')
                  Text(r.text)
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.colors.onSurface)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ top: 4 })
                  if (r.note.length > 0) {
                    Text('💬 ' + r.note)
                      .fontSize(HMOS_FONT_CAPTION_M)
                      .fontColor(this.colors.onSurfaceVariant)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ top: 4 })
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .padding({ top: 10, bottom: 10, right: 4 })
              .backgroundColor(this.colors.surfaceContainerLow)
              .borderRadius(HMOS_RADIUS_CARD)
              .onClick(() => { this.jumpTo(r); })
            }
            .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_CARD })
          }, (r: MarkingRow) => r.id)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.surface)
  }
}
