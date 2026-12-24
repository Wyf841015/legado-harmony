import { UIContext, promptAction, ComponentContent } from '@kit.ArkUI';
import { Md3ColorScheme } from '../theme/ThemeTokens';
import { ColorSchemes, DEFAULT_COLOR_SCHEME_NAME } from '../theme/ColorScheme';
import { HMOS_FONT_BODY_M, HMOS_FONT_SUBTITLE_L, HMOS_FONT_SUBTITLE_M,
  HMOS_GAP_NORMAL, HMOS_MARGIN_SIDE, HMOS_RADIUS_BUTTON, HMOS_RADIUS_CARD,
  HMOS_TOUCH_TARGET_MIN } from '../theme/HmosTokens';

/**
 * 版本更新说明弹窗（升级后首次启动 / 关于页手动查看共用）。
 *
 * 参照 tvbox-harmony 的 NoticeDialog 机制：
 * 用 ComponentContent + wrapBuilder 从 Ability / 工具函数创建，不依赖页面内 CustomDialogController。
 * 【新增】/【修复】/【优化】分类抬头不加序号且加粗，具体内容按顺序编号。
 * 底色与文字全部走本工程 MD3 主题 token，适配深浅色与自定义配色。
 */

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ColorSchemes.forDark(false, DEFAULT_COLOR_SCHEME_NAME);
}

/** 弹窗条目：分类抬头（【新增】/【修复】/【优化】）不编号且加粗，具体内容连续编号 */
export class NoticeItem {
  text: string = '';
  category: boolean = false;
  order: number = 0;

  constructor(text: string, category: boolean, order: number) {
    this.text = text;
    this.category = category;
    this.order = order;
  }
}

export class NoticeDialogParams {
  title: string = '';
  subtitle: string = '';
  items: NoticeItem[] = [];
  raw: boolean = false;
  rawText: string = '';
  controller: promptAction.DialogController;
  onDone: () => void;
  colors: Md3ColorScheme = resolveColors();

  constructor(title: string, subtitle: string, items: NoticeItem[],
    controller: promptAction.DialogController, onDone?: () => void, raw: boolean = false, rawText: string = '') {
    this.title = title;
    this.subtitle = subtitle;
    this.items = items;
    this.controller = controller;
    this.onDone = onDone ?? ((): void => {});
    this.raw = raw;
    this.rawText = rawText;
  }
}

/** 通用说明弹窗内容：分类抬头加粗不编号，具体内容左对齐 + 自动编号 */
@Builder
export function NoticeDialogContent(params: NoticeDialogParams): void {
  Column({ space: HMOS_GAP_NORMAL }) {
    Text(params.title)
      .fontSize(HMOS_FONT_SUBTITLE_L)
      .fontWeight(FontWeight.Bold)
      .fontColor(params.colors.onSurface)
      .textAlign(TextAlign.Start)
      .width('100%')

    if (params.subtitle.length > 0) {
      Text(params.subtitle)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(params.colors.onSurfaceVariant)
        .textAlign(TextAlign.Start)
        .width('100%')
    }

    Scroll() {
      if (params.raw) {
        Text(params.rawText)
          .fontSize(HMOS_FONT_BODY_M)
          .fontColor(params.colors.onSurface)
          .textAlign(TextAlign.Start)
          .lineHeight(22)
          .width('100%')
      } else {
        Column({ space: 10 }) {
          ForEach(params.items, (item: NoticeItem, index: number) => {
            if (item.category) {
              Text(item.text)
                .fontSize(HMOS_FONT_SUBTITLE_M)
                .fontWeight(FontWeight.Bold)
                .fontColor(params.colors.primary)
                .textAlign(TextAlign.Start)
                .width('100%')
                .margin({ top: index > 0 ? 6 : 0 })
            } else {
              Row({ space: 8 }) {
                Text(`${item.order}.`)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(params.colors.primary)
                  .width(28)
                  .textAlign(TextAlign.Start)
                Text(item.text)
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(params.colors.onSurface)
                  .textAlign(TextAlign.Start)
                  .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            }
          }, (item: NoticeItem, index: number): string => `${index}_${item.text}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ right: 2 })
      }
    }
    .width('100%')
    .constraintSize({ maxHeight: 420 })
    .align(Alignment.TopStart)

    Row() {
        Blank()
        Text('知道了')
          .fontSize(HMOS_FONT_SUBTITLE_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(params.colors.onPrimary)
          .backgroundColor(params.colors.primary)
          .borderRadius(HMOS_RADIUS_BUTTON)
          .padding({ left: 20, right: 20 })
          .height(HMOS_TOUCH_TARGET_MIN)
          .align(Alignment.Center)
          .onClick((): void => {
            // 先关闭当前弹窗，再打开下一个；先 onDone 会在旧弹窗未关闭时叠加新弹窗
            params.controller.close();
            params.onDone();
          })
    }
    .width('100%')
  }
  .width('100%')
  .padding(HMOS_MARGIN_SIDE)
    .backgroundColor(params.colors.surfaceContainerHigh)
    .borderRadius(HMOS_RADIUS_CARD)
    .alignItems(HorizontalAlign.Start)
  }

export interface NoticeLineResult {
  subtitle: string;
  lines: string[];
}

/** 分类抬头：【新增】/【修复】/【优化】等，不参与编号且加粗显示 */
function isNoticeCategory(line: string): boolean {
  return /^【[^】]+】$/.test(line.trim());
}

/** 把正文行转成弹窗条目：分类抬头不编号，具体内容连续编号 */
export function buildNoticeItems(lines: string[]): NoticeItem[] {
  const items: NoticeItem[] = [];
  let order: number = 0;
  for (let i: number = 0; i < lines.length; i++) {
    const text: string = lines[i];
    const category: boolean = isNoticeCategory(text);
    if (!category) {
      order++;
    }
    items.push(new NoticeItem(text, category, category ? 0 : order));
  }
  return items;
}

/** 把正文按行拆开并去掉编号/项目符号；版本抬头作为副标题单独展示 */
export function noticeLines(body: string, title: string): NoticeLineResult {
  const lines: string[] = [];
  let subtitle: string = '';
  const raw: string[] = body.split('\n');
  for (let i: number = 0; i < raw.length; i++) {
    const original: string = raw[i].trim();
    if (original.length === 0 || original === title) {
      continue;
    }
    if (/^\d+\.\d+\.\d+\s*更新内容/.test(original)) {
      subtitle = original;
      continue;
    }
    const cleaned: string = original.replace(/^[·•*\-]\s*/, '').replace(/^\d+[.、)]\s*/, '');
    if (cleaned.length > 0) {
      lines.push(cleaned);
    }
  }
  const result: NoticeLineResult = { subtitle: subtitle, lines: lines };
  return result;
}

/** 显示自定义说明弹窗；onDone 在关闭时触发 */
export function openNoticeDialog(uiContext: UIContext, title: string, body: string,
  onDone?: () => void, raw: boolean = false): void {
  try {
    const parsed: NoticeLineResult = noticeLines(body, title);
    const controller: promptAction.DialogController = new promptAction.DialogController();
    const params: NoticeDialogParams =
      new NoticeDialogParams(title, parsed.subtitle, buildNoticeItems(parsed.lines),
        controller, onDone, raw, body);
    const content: ComponentContent<NoticeDialogParams> =
      new ComponentContent<NoticeDialogParams>(uiContext, wrapBuilder(NoticeDialogContent), params);
    const options: promptAction.BaseDialogOptions = { autoCancel: false };
    uiContext.getPromptAction().openCustomDialogWithController(content, controller, options)
      .catch((_e: Error): void => {});
  } catch (_e) {
    if (onDone) {
      onDone();
    }
  }
}
