/**
 * 「继续阅读」服务卡片 UI（2×4）。
 *
 * ArkTS 卡片有语法限制：只能用 @LocalStorageProp 接数据、不能 import 业务模块、
 * 点击跳转必须走 postCardAction（不能普通 router）。
 */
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
          .fontColor('#FFFFFF')
          .margin({ left: 8 })
        Blank()
      }
      .width('100%')
      .height(36)

      if (this.bookName.length > 0) {
        Text(this.bookName)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 4 })
      }

      Text(this.chapterTitle)
        .fontSize(13)
        .fontColor('#D7E3F5')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 6 })

      if (this.progressText.length > 0) {
        Text(this.progressText)
          .fontSize(12)
          .fontColor('#9DB8DD')
          .margin({ top: 6 })
      }

      Row() {
        Text('打开阅读')
          .fontSize(13)
          .fontColor('#FFFFFF')
          .backgroundColor('#3370FF')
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
    .backgroundColor('#13296A')
    .onClick((): void => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: { target: 'continue_read', bookUrl: this.bookUrl }
      });
    })
  }
}
