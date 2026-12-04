/**
 * 阅读入口路由决策：按书籍类型选对阅读页。
 *
 * 为什么单独一个模块：书架 / 详情页 / 目录 / 书签 / 阅读记录 / 搜索结果 六个入口
 * 都要跳阅读页，以前只有目录页按类型分发，其余一律跳文字阅读器 ——
 * 漫画书从书架点进去，看到的就是「一堆图片地址」而不是图。
 * 抽成一处后，新增入口不会再漏。
 *
 * 类型位见 core/Book.ets（对齐上游 BookType）：
 *   IMAGE(64) → 漫画阅读器   VIDEO(4) → 视频播放器
 *   AUDIO(32) → 音频播放器   其余 → 文字阅读器
 */

/** 文字阅读器 */
export const ROUTE_READER: string = 'pages/ReaderPage';
/** 漫画阅读器（竖向连续滚动 + 图片缓存） */
export const ROUTE_MANGA: string = 'pages/MangaReaderPage';
/** 音频播放器 */
export const ROUTE_AUDIO: string = 'pages/AudioPlayPage';
/** 视频播放器 */
export const ROUTE_VIDEO: string = 'pages/VideoPlayPage';

/**
 * 按书籍 type 位选路由。
 *
 * 判定顺序有讲究：**图片优先于音频/视频**。上游允许一位多类型
 * （例如 file 源是 `text|webFile`），极端情况下书源可能同时带上多个位，
 * 此时按「有图就看图」处理 —— 图片地址喂给文字/音频播放器必然是空白。
 *
 * @param bookType books.type（或 SearchBook.type）
 */
export function readerRouteOf(bookType: number): string {
  // 位常量直接内联，避免为一个路由函数拖进整个 Book 模块的依赖链
  if ((bookType & 64) > 0) {
    return ROUTE_MANGA;
  }
  if ((bookType & 4) > 0) {
    return ROUTE_VIDEO;
  }
  if ((bookType & 32) > 0) {
    return ROUTE_AUDIO;
  }
  return ROUTE_READER;
}

/**
 * 书架卡片用的重载：cell 上已经是拆好的布尔标记（ShelfBookCell.isImage 等）。
 * 同样图片优先。
 */
export function readerRouteOfFlags(isImage: boolean, isVideo: boolean, isAudio: boolean): string {
  if (isImage) {
    return ROUTE_MANGA;
  }
  if (isVideo) {
    return ROUTE_VIDEO;
  }
  if (isAudio) {
    return ROUTE_AUDIO;
  }
  return ROUTE_READER;
}
