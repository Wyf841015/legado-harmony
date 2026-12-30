/**
 * A3 朗读跟读悬浮窗的内容页（子窗口 setUIContent 指向它）。
 * 通过 emitter 接收 ReadAloudController 发出的当前句，不依赖 ViewModel。
 */
import { emitter } from '@kit.BasicServicesKit';
import { ALOUD_SENTENCE_EVENT } from '../readaloud/ReadAloudController';
import { SemanticColors } from '../theme/SemanticColors';

@Entry
@Component
struct AloudOriginalPage {
  @State private text: string = '正在朗读…';

  private filter: emitter.InnerEvent = { eventId: ALOUD_SENTENCE_EVENT };

  private onSentence = (event: emitter.EventData): void => {
    const data = event.data as Record<string, ESObject>;
    if (data !== null && typeof data.text === 'string') {
      this.text = data.text as string;
    }
  };

  aboutToAppear(): void {
    emitter.on(this.filter, this.onSentence);
  }

  aboutToDisappear(): void {
    emitter.off(ALOUD_SENTENCE_EVENT, this.onSentence);
  }

  // HarmonyOS 7 标准页面转场：新页淡入并轻微上移，返回时加速淡出
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 300, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: 16 })
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: -8 })
  }

  build() {
    Column() {
      Text(this.text)
        .fontSize(16)
        .fontColor(SemanticColors.aloudCardFg())
        .lineHeight(26)
        .maxLines(7)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding(14)
    .backgroundColor(SemanticColors.aloudCardBg())
    .borderRadius(8)
  }
}
