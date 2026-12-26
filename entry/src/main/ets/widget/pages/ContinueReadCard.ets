/**
 * 「继续阅读」服务卡片 UI（2×4）。
 *
 * ArkTS 卡片有语法限制：只能用 @LocalStorageProp 接数据、不能 import 业务模块、
 * 点击跳转必须走 postCardAction（不能普通 router）。
 *
 * 配色：卡片是固定深蓝品牌底（不随应用主题翻转），颜色统一收口为下面的本地 token 常量，
 * 与 theme/SemanticColors.widgetPalette() 保持同值（卡片运行在独立进程，不能 import 主题模块）。
 */
const CARD_BG: string = '#13296A';
const CARD_TITLE: string = '#FFFFFF';
const CARD_SUBTITLE: string = '#D7E3F5';
const CARD_META: string = '#9DB8DD';
const CARD_ACCENT: string = '#3370FF';
const CARD_ACCENT_FG: string = '#FFFFFF';

@Entry
@Component
struct ContinueReadCard {
  @LocalStorageProp('bookName') bookName: string = '继续阅读';
  @LocalStorageProp('chapterTitle') chapterTitle: string = '打开应用，选一本书开始阅读';
  @LocalStorageProp('progressText') progressText: string = '';
  @LocalStorageProp('bookUrl') bookUrl: string = '';

  build() {
    Column() {
      Row() {
        Text('📖')
          .fontSize(22)
        Text('继续阅读')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(CARD_TITLE)
          .margin({ left: 8 })
        Blank()
      }
      .width('100%')
      .height(36)

      if (this.bookName.length > 0) {
        Text(this.bookName)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(CARD_TITLE)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 4 })
      }

      Text(this.chapterTitle)
        .fontSize(13)
        .fontColor(CARD_SUBTITLE)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 6 })

      if (this.progressText.length > 0) {
        Text(this.progressText)
          .fontSize(12)
          .fontColor(CARD_META)
          .margin({ top: 6 })
      }

      Row() {
        Text('打开阅读')
          .fontSize(13)
          .fontColor(CARD_ACCENT_FG)
          .backgroundColor(CARD_ACCENT)
          .borderRadius(14)
          .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      }
      .width('100%')
      .justifyContent(FlexAlign.Start)
      .margin({ top: 10 })
    }
    .width('100%')
    .height('100%')
    .padding(14)
    .backgroundColor(CARD_BG)
    .onClick((): void => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: { target: 'continue_read', bookUrl: this.bookUrl }
      });
    })
  }
}
