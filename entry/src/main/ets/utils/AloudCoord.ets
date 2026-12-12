/**
 * 朗读坐标 ↔ 阅读页坐标 换算。
 *
 * 背景（实测根因）：
 *  - 阅读页分页/高亮用标尺 `vm.paragraphs.join('\n')`，**保留**图片标记段落
 *    （`ContentImages.MARKER...`），见 ReaderPage.buildPageSegRanges。
 *  - 朗读正文走 `ContentImages.toPlainText()`，**整段丢掉**图片标记段落。
 *  - 于是含图章节里两套坐标系统性错位：朗读句在纯文本里的 offset，比它在
 *    阅读页标尺里的 offset 小「此前所有图片段落长度 + 换行」之和。
 *
 * 结果：点朗读从错误位置开始、跟读划错线/翻错页，纯文字章节则一切正常 ——
 * 表现为「时好时坏」。本工具按段落累加标记段长度做双向精确换算。
 */
export class AloudCoord {
  /** 阅读页段落 → 去标记后的段落（对齐 ContentImages.toPlainText 的形态） */
  private static cleanParas(paras: string[]): string[] {
    const out: string[] = [];
    for (let i = 0; i < paras.length; i++) {
      if (!paras[i].startsWith(AloudCoord.markerOf())) {
        out.push(paras[i]);
      }
    }
    return out;
  }

  private static markerOf(): string {
    return '\u0001IMG\u0001';
  }

  /** 段落数组是否含图片标记（无标记时两套坐标一致，无需换算） */
  static hasMarkers(paras: string[]): boolean {
    for (let i = 0; i < paras.length; i++) {
      if (paras[i].startsWith(AloudCoord.markerOf())) {
        return true;
      }
    }
    return false;
  }

  /**
   * 阅读页标尺偏移 → 朗读纯文本偏移（startAt 用）。
   * 减去 offset 之前所有标记段占的「段长 + 1 个换行」。
   */
  static readerToAloud(paras: string[], readerOffset: number): number {
    if (!AloudCoord.hasMarkers(paras)) {
      return readerOffset;
    }
    let acc: number = 0; // 阅读页标尺累计位置
    let cut: number = 0; // 已经减掉的标记长度
    for (let i = 0; i < paras.length; i++) {
      const para: string = paras[i];
      const isMarker: boolean = para.startsWith(AloudCoord.markerOf());
      const segLen: number = para.length + 1; // + 段落间换行
      if (acc + segLen > readerOffset && !isMarker) {
        // readerOffset 落在这个普通段落内：减去此前累计的标记长度
        return readerOffset - cut;
      }
      if (isMarker) {
        cut += segLen;
      }
      acc += segLen;
    }
    return readerOffset - cut;
  }

  /**
   * 朗读纯文本偏移 → 阅读页标尺偏移（位置回调/高亮/翻页用）。
   * 加上朗读位置所在段落之前所有标记段占的长度。
   */
  static aloudToReader(paras: string[], aloudOffset: number): number {
    if (!AloudCoord.hasMarkers(paras)) {
      return aloudOffset;
    }
    let cleanAcc: number = 0; // 朗读纯文本累计位置
    let extra: number = 0; // 阅读页多出来的标记长度
    for (let i = 0; i < paras.length; i++) {
      const para: string = paras[i];
      if (para.startsWith(AloudCoord.markerOf())) {
        extra += para.length + 1;
        continue;
      }
      const segLen: number = para.length + 1;
      if (cleanAcc + segLen > aloudOffset) {
        return aloudOffset + extra;
      }
      cleanAcc += segLen;
    }
    return aloudOffset + extra;
  }
}
