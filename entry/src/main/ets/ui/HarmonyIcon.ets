/**
 * HarmonyOS 7 矢量图标集（替换全项目散落的几何符号 / emoji 字形）。
 *
 * 为什么不用 emoji 字形：
 *   原实现把 ⌂ ▤ ◎ ☺ ⚙ ✦ ≡ ↻ 等 Unicode 字形当图标，真机上是「符号」而不是「图标」——
 *   字重、基线、颜色跟随系统字体，深浅色和缩放后大小不一致，正是界面显廉价的主因。
 *
 * 为什么不用 SymbolGlyph / sys.symbol：
 *   HarmonyOS 7 的符号资源随 ROM 版本差异很大，引用一个不存在的 symbol 会在真机
 *   构建期失败。本组件用自绘 Path，24×24 网格、单色 fill，完全可控、零外部依赖。
 *
 * 用法：
 *   HIcon({ name: 'home', iconSize: 24, color: this.colors.primary })
 *
 * 图标源：Material Symbols 24×24 标准路径（Apache 2.0），仅保留几何数据，
 * 不含任何上游代码。未知 name 返回空 path —— Path 空 commands 不绘制且不会抛错。
 */
import { HMOS_FONT_PRIMARY_LIGHT } from '../theme/HmosTokens';

export const ICON_PATHS = new Map<string, string>();

ICON_PATHS.set('home', 'M10 20v-6h4v6h5v-8h3L12 3 2 12h3v8z');
ICON_PATHS.set('bookshelf', 'M18 2H6c-1.1 0-2 .9-2 2v16c0 1.1.9 2 2 2h12c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2zM6 4h5v8l-2.5-1.5L6 12V4zm5 16H6v-2h5v2zm7 0h-5v-2h5v2zm0-4H6v-2h12v2zm0-4H6v-2h12v2z');
ICON_PATHS.set('discover', 'M12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm1 17.93c-3.95.49-7.46-2.13-7.95-6.08C4.56 9.9 7.18 6.39 11.13 5.9c3.95-.49 7.46 2.13 7.95 6.08.49 3.95-2.13 7.46-6.08 7.95zM16.24 7.76l-2.12 6.36-6.36 2.12 2.12-6.36 6.36-2.12z');
ICON_PATHS.set('rss', 'M6.18 17.82A2.82 2.82 0 1 0 9 20.64c0-1.56-1.26-2.82-2.82-2.82zM4 10.84V14c3.31 0 6 2.69 6 6h3.16c0-5.06-4.1-9.16-9.16-9.16zM4 4.44V7.6c7.17 0 13 5.83 13 13h3.16C20.16 12.02 12.98 4.84 4 4.44z');
ICON_PATHS.set('person', 'M12 12c2.21 0 4-1.79 4-4s-1.79-4-4-4-4 1.79-4 4 1.79 4 4 4zm0 2c-2.67 0-8 1.34-8 4v2h16v-2c0-2.66-5.33-4-8-4z');
ICON_PATHS.set('settings', 'M19.14 12.94c.04-.3.06-.61.06-.94s-.02-.64-.07-.94l2.03-1.58a.5.5 0 0 0 .12-.64l-1.92-3.32a.5.5 0 0 0-.6-.22l-2.39.96a7.03 7.03 0 0 0-1.62-.94l-.36-2.54a.48.48 0 0 0-.48-.41h-3.84a.48.48 0 0 0-.48.41l-.36 2.54c-.59.24-1.13.56-1.62.94l-2.39-.96a.5.5 0 0 0-.6.22L2.74 8.84a.5.5 0 0 0 .12.64l2.03 1.58c-.05.3-.09.63-.09.94s.02.64.07.94l-2.03 1.58a.5.5 0 0 0-.12.64l1.92 3.32c.14.25.42.35.68.22l2.39-.96c.49.38 1.03.7 1.62.94l.36 2.54c.05.24.25.41.48.41h3.84c.23 0 .43-.17.48-.41l.36-2.54c.59-.24 1.13-.56 1.62-.94l2.39.96c.26.13.54.03.68-.22l1.92-3.32a.5.5 0 0 0-.12-.64l-2.01-1.58zM12 15.6A3.6 3.6 0 1 1 12 8.4a3.6 3.6 0 0 1 0 7.2z');
ICON_PATHS.set('source', 'M4 6h16v2H4V6zm0 5h16v2H4v-2zm0 5h10v2H4v-2z');
ICON_PATHS.set('filter', 'M10 18h4v-2h-4v2zM3 6v2h18V6H3zm3 7h12v-2H6v2z');
ICON_PATHS.set('list', 'M3 13h2v-2H3v2zm0 4h2v-2H3v2zm0-8h2V7H3v2zm4 4h14v-2H7v2zm0 4h14v-2H7v2zM7 7v2h14V7H7z');
ICON_PATHS.set('dictionary', 'M18 2H6c-1.1 0-2 .9-2 2v16c0 1.1.9 2 2 2h12c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2zM6 4h5v8l-2.5-1.5L6 12V4zm5 16H6v-2h5v2zm7 0h-5v-2h5v2zm0-4H6v-2h12v2zm0-4H6v-2h12v2z');
ICON_PATHS.set('tag', 'M21.41 11.58l-9-9C12.05 2.22 11.7 2 11.22 2H4c-1.1 0-2 .9-2 2v7.22c0 .48.19.94.54 1.29l9 9c.39.39 1.02.39 1.41 0l8.46-8.46c.39-.39.39-1.02 0-1.47zM6.5 8C5.67 8 5 7.33 5 6.5S5.67 5 6.5 5 8 5.67 8 6.5 7.33 8 6.5 8z');
ICON_PATHS.set('ai', 'M12 2l1.9 5.8L20 10l-6.1 2.2L12 18l-1.9-5.8L4 10l6.1-2.2L12 2zm7 12l.8 2.2L22 17l-2.2.8L19 20l-.8-2.2L16 17l2.2-.8L19 14z');
ICON_PATHS.set('bookmark', 'M17 3H7c-1.1 0-1.99.9-1.99 2L5 21l7-3 7 3V5c0-1.1-.9-2-2-2z');
ICON_PATHS.set('history', 'M13 3c-4.97 0-9 4.03-9 9H1l3.89 3.89.07.14L9 12H6c0-3.87 3.13-7 7-7s7 3.13 7 7-3.13 7-7 7c-1.93 0-3.68-.79-4.94-2.06l-1.42 1.42C8.27 19.99 10.51 21 13 21c4.97 0 9-4.03 9-9s-4.03-9-9-9zm-1 5v5l4.28 2.54.72-1.21-3.5-2.08V8H12z');
ICON_PATHS.set('storage', 'M2 20h20v-4H2v4zm2-3h2v2H4v-2zM2 4v4h20V4H2zm4 3H4V5h2v2zm-4 9h20v-4H2v4zm2-3h2v2H4v-2z');
ICON_PATHS.set('folder', 'M10 4H4c-1.1 0-1.99.9-1.99 2L2 18c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2V8c0-1.1-.9-2-2-2h-8l-2-2z');
ICON_PATHS.set('info', 'M12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm1 15h-2v-6h2v6zm0-8h-2V7h2v2z');
ICON_PATHS.set('search', 'M15.5 14h-.79l-.28-.27C15.41 12.59 16 11.11 16 9.5 16 5.91 13.09 3 9.5 3S3 5.91 3 9.5 5.91 16 9.5 16c1.61 0 3.09-.59 4.23-1.57l.27.28v.79l5 4.99L20.49 19l-4.99-5zm-6 0C7.01 14 5 11.99 5 9.5S7.01 5 9.5 5 14 7.01 14 9.5 11.99 14 9.5 14z');
ICON_PATHS.set('back', 'M20 11H7.83l5.59-5.59L12 4l-8 8 8 8 1.41-1.41L7.83 13H20v-2z');
ICON_PATHS.set('refresh', 'M17.65 6.35C16.2 4.9 14.21 4 12 4c-4.42 0-7.99 3.58-7.99 8s3.57 8 7.99 8c3.73 0 6.84-2.55 7.73-6h-2.08c-.82 2.33-3.04 4-5.65 4-3.31 0-6-2.69-6-6s2.69-6 6-6c1.66 0 3.14.69 4.22 1.78L13 11h7V4l-2.35 2.35z');
ICON_PATHS.set('add', 'M19 13h-6v6h-2v-6H5v-2h6V5h2v6h6v2z');
ICON_PATHS.set('close', 'M19 6.41L17.59 5 12 10.59 6.41 5 5 6.41 10.59 12 5 17.59 6.41 19 12 13.41 17.59 19 19 17.59 13.41 12z');
ICON_PATHS.set('more', 'M12 8c1.1 0 2-.9 2-2s-.9-2-2-2-2 .9-2 2 .9 2 2 2zm0 2c-1.1 0-2 .9-2 2s.9 2 2 2 2-.9 2-2-.9-2-2-2zm0 6c-1.1 0-2 .9-2 2s.9 2 2 2 2-.9 2-2-.9-2-2-2z');
ICON_PATHS.set('play', 'M8 5v14l11-7z');
ICON_PATHS.set('pause', 'M6 19h4V5H6v14zm8-14v14h4V5h-4z');
ICON_PATHS.set('delete', 'M6 19c0 1.1.9 2 2 2h8c1.1 0 2-.9 2-2V7H6v12zM19 4h-3.5l-1-1h-5l-1 1H5v2h14V4z');
ICON_PATHS.set('edit', 'M3 17.25V21h3.75L17.81 9.94l-3.75-3.75L3 17.25zM20.71 7.04c.39-.39.39-1.02 0-1.41l-2.34-2.34c-.39-.39-1.02-.39-1.41 0l-1.83 1.83 3.75 3.75 1.83-1.83z');
ICON_PATHS.set('check', 'M9 16.17L4.83 12l-1.42 1.41L9 19 21 7l-1.41-1.41z');
ICON_PATHS.set('mail', 'M20 4H4c-1.1 0-2 .9-2 2v12c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2V6c0-1.1-.9-2-2-2zm0 4l-8 5-8-5V6l8 5 8-5v2z');
ICON_PATHS.set('download', 'M19 9h-4V3H9v6H5l7 7 7-7zM5 18v2h14v-2H5z');
ICON_PATHS.set('audio', 'M12 3v10.55A4 4 0 1 0 14 17V7h4V3h-6z');
// ── 播报控制条用（Material Symbols 24×24 标准路径，仅作 Path 兜底）──
// 这五个名字早先刻意不进 SYMBOL_MAP，理由是「Material 命名在 HarmonyOS 7 符号资源里
// 不保证存在」。真机 12-02 证明该判断的代价：Path 分支按 24×24 绝对坐标画、
// 组件却只给 iconSize(16~20) 的宽高，skip_next 实际只有几个 vp 大且视觉偏移。
// 现已在下方 SYMBOL_MAP 映射到 HarmonyOS 原生命名（backward_end_fill /
// forward_end_fill / chevron_up / chevron_down / line_3_horizontal，均在
// DevEco SDK 的 id_defined.json 中核实存在），走 SymbolGlyph 正常渲染。
// Path 定义保留，供尚未映射系统符号的场景兜底。
ICON_PATHS.set('skip_previous', 'M6 6h2v12H6zm3.5 6l8.5 6V6z');
ICON_PATHS.set('skip_next', 'M6 18l8.5-6L6 6v12zM16 6v12h2V6h-2z');
ICON_PATHS.set('expand_more', 'M16.59 8.59L12 13.17 7.41 8.59 6 10l6 6 6-6z');
ICON_PATHS.set('expand_less', 'M12 8l-6 6 1.41 1.41L12 10.83l4.59 4.58L18 14z');
ICON_PATHS.set('drag_handle', 'M20 9H4v2h16V9zM4 15h16v-2H4v2z');

ICON_PATHS.set('image', 'M21 19V5c0-1.1-.9-2-2-2H5c-1.1 0-2 .9-2 2v14c0 1.1.9 2 2 2h14c1.1 0 2-.9 2-2zM8.5 13.5l2.5 3.01L14.5 12l4.5 6H5l3.5-4.5z');
ICON_PATHS.set('link', 'M3.9 12c0-1.71 1.39-3.1 3.1-3.1h4V7H7c-2.76 0-5 2.24-5 5s2.24 5 5 5h4v-1.9H7c-1.71 0-3.1-1.39-3.1-3.1zM8 13h8v-2H8v2zm9-6h-4v1.9h4c1.71 0 3.1 1.39 3.1 3.1s-1.39 3.1-3.1 3.1h-4V17h4c2.76 0 5-2.24 5-5s-2.24-5-5-5z');
ICON_PATHS.set('share', 'M18 16.08c-.76 0-1.44.3-1.96.77L8.91 12.7c.05-.23.09-.46.09-.7s-.04-.47-.09-.7l7.05-4.11c.54.5 1.25.81 2.04.81 1.66 0 3-1.34 3-3s-1.34-3-3-3-3 1.34-3 3c0 .24.04.47.09.7L8.04 9.81C7.5 9.31 6.79 9 6 9c-1.66 0-3 1.34-3 3s1.34 3 3 3c.79 0 1.5-.31 2.04-.81l7.12 4.16c-.05.21-.08.43-.08.65 0 1.61 1.31 2.92 2.92 2.92s2.92-1.31 2.92-2.92-1.31-2.92-2.92-2.92z');

/** 取图标路径；未知 name 返回空串（Path 空 commands 不绘制，不抛异常） */
export function iconPath(name: string): string {
  const p: string | undefined = ICON_PATHS.get(name);
  return p !== undefined ? p : '';
}

/** 图标名 → HarmonyOS 系统符号资源（sys.symbol.*） */
const SYMBOL_MAP: Map<string, Resource> = new Map();
SYMBOL_MAP.set('home', $r('sys.symbol.house'));
SYMBOL_MAP.set('bookshelf', $r('sys.symbol.book'));
SYMBOL_MAP.set('discover', $r('sys.symbol.compass'));
SYMBOL_MAP.set('rss', $r('sys.symbol.dot_radiowaves_left_and_right'));
SYMBOL_MAP.set('person', $r('sys.symbol.person'));
// 底部导航选中态用实心变体（未选中是上面的线性描边版）
SYMBOL_MAP.set('homeSelected', $r('sys.symbol.house_fill'));
SYMBOL_MAP.set('personSelected', $r('sys.symbol.person_fill'));
// book_fill / compass_fill / dot_radiowaves_left_and_right_fill 在 HarmonyOS 7 里不存在，
// 用 id_defined.json 里确实有的、语义最接近的实心变体
SYMBOL_MAP.set('bookshelfSelected', $r('sys.symbol.book_pages_fill'));
SYMBOL_MAP.set('discoverSelected', $r('sys.symbol.compass_circle_fill'));
SYMBOL_MAP.set('rssSelected', $r('sys.symbol.dot_radiowaves_message_fill'));
SYMBOL_MAP.set('settings', $r('sys.symbol.gearshape'));
SYMBOL_MAP.set('gearshape', $r('sys.symbol.gearshape'));
SYMBOL_MAP.set('source', $r('sys.symbol.doc_text'));
SYMBOL_MAP.set('filter', $r('sys.symbol.line_3_horizontal'));
SYMBOL_MAP.set('list', $r('sys.symbol.list_bullet'));
SYMBOL_MAP.set('dictionary', $r('sys.symbol.book_pages'));
SYMBOL_MAP.set('tag', $r('sys.symbol.bookmark'));
SYMBOL_MAP.set('ai', $r('sys.symbol.wand_and_stars'));
SYMBOL_MAP.set('star', $r('sys.symbol.star'));
SYMBOL_MAP.set('star_outline', $r('sys.symbol.star'));
SYMBOL_MAP.set('bookmark', $r('sys.symbol.bookmark'));
SYMBOL_MAP.set('history', $r('sys.symbol.clock'));
SYMBOL_MAP.set('storage', $r('sys.symbol.externaldrive'));
SYMBOL_MAP.set('folder', $r('sys.symbol.folder'));
SYMBOL_MAP.set('info', $r('sys.symbol.info_circle'));
SYMBOL_MAP.set('search', $r('sys.symbol.magnifyingglass'));
SYMBOL_MAP.set('chevron', $r('sys.symbol.chevron_right'));
SYMBOL_MAP.set('radio', $r('sys.symbol.checkmark_circle'));
SYMBOL_MAP.set('radioEmpty', $r('sys.symbol.circle'));
SYMBOL_MAP.set('back', $r('sys.symbol.arrow_left'));
SYMBOL_MAP.set('refresh', $r('sys.symbol.arrow_clockwise'));
SYMBOL_MAP.set('add', $r('sys.symbol.plus'));
SYMBOL_MAP.set('close', $r('sys.symbol.xmark'));
SYMBOL_MAP.set('more', $r('sys.symbol.ellipsis_circle'));
SYMBOL_MAP.set('play', $r('sys.symbol.play_fill'));
SYMBOL_MAP.set('pause', $r('sys.symbol.pause_fill'));
SYMBOL_MAP.set('delete', $r('sys.symbol.trash'));
SYMBOL_MAP.set('edit', $r('sys.symbol.square_and_pencil'));
SYMBOL_MAP.set('check', $r('sys.symbol.checkmark'));
SYMBOL_MAP.set('download', $r('sys.symbol.arrow_down_circle'));
SYMBOL_MAP.set('audio', $r('sys.symbol.speaker_wave_2'));
SYMBOL_MAP.set('image', $r('sys.symbol.ohos_photo'));
// 朗读控制条五个图标：用 HarmonyOS 原生命名，不要沿用 Material 名去 $r
// （sys.symbol.skip_next 之类不存在，会构建期失败）。
SYMBOL_MAP.set('skip_previous', $r('sys.symbol.backward_end_fill'));
SYMBOL_MAP.set('skip_next', $r('sys.symbol.forward_end_fill'));
// 播放页「退15秒 / 进15秒」：之前只有 Material 命名、既没进 ICON_PATHS 也没进
// SYMBOL_MAP —— iconPath() 对未知名返回空串，Path 空命令不绘制且不报错，
// 于是真机上这两个按钮只剩文字、图标整个不见（12-10 用户报障）。
// HarmonyOS 7 符号清单里核实存在 gobackward_15 / goforward_15，直接映射。
SYMBOL_MAP.set('replay_15', $r('sys.symbol.gobackward_15'));
SYMBOL_MAP.set('forward_15', $r('sys.symbol.goforward_15'));
// 同一次体检发现的另一处：ReadRecordPage / RssSourceManagePage 用的 'trash'
// 同样两边都没定义（只映射过 'delete'），一并补上。
SYMBOL_MAP.set('trash', $r('sys.symbol.trash'));
SYMBOL_MAP.set('expand_more', $r('sys.symbol.chevron_down'));
SYMBOL_MAP.set('expand_less', $r('sys.symbol.chevron_up'));
SYMBOL_MAP.set('drag_handle', $r('sys.symbol.line_3_horizontal'));
// ── 全项目符号统一（2026-12-02）：散落在各页 Text 里的 Unicode 字形
// 逐步换成 HIcon。以下名字与 sys.symbol 同名，均在 DevEco SDK 的
// id_defined.json 中核实存在（4042 个符号清单）。
SYMBOL_MAP.set('magnifyingglass', $r('sys.symbol.magnifyingglass'));
SYMBOL_MAP.set('xmark', $r('sys.symbol.xmark'));
SYMBOL_MAP.set('clock', $r('sys.symbol.clock'));
SYMBOL_MAP.set('time', $r('sys.symbol.clock'));
SYMBOL_MAP.set('chevron_left', $r('sys.symbol.chevron_left'));
SYMBOL_MAP.set('chevron_right', $r('sys.symbol.chevron_right'));
SYMBOL_MAP.set('right', $r('sys.symbol.chevron_right'));
SYMBOL_MAP.set('open_in_new', $r('sys.symbol.arrow_up_right'));
SYMBOL_MAP.set('chevron_up', $r('sys.symbol.chevron_up'));
SYMBOL_MAP.set('chevron_down', $r('sys.symbol.chevron_down'));
SYMBOL_MAP.set('checkmark', $r('sys.symbol.checkmark'));
SYMBOL_MAP.set('star_fill', $r('sys.symbol.star_fill'));
SYMBOL_MAP.set('book', $r('sys.symbol.book'));
SYMBOL_MAP.set('doc_text', $r('sys.symbol.doc_text'));
SYMBOL_MAP.set('line_3_horizontal', $r('sys.symbol.line_3_horizontal'));
SYMBOL_MAP.set('ellipsis_circle', $r('sys.symbol.ellipsis_circle'));
SYMBOL_MAP.set('message', $r('sys.symbol.message'));
SYMBOL_MAP.set('circle_fill', $r('sys.symbol.circle_fill'));
SYMBOL_MAP.set('circle', $r('sys.symbol.circle'));
SYMBOL_MAP.set('circle_fill_half', $r('sys.symbol.circle_fill_half'));
SYMBOL_MAP.set('circle_inset_filled', $r('sys.symbol.circle_inset_filled'));
SYMBOL_MAP.set('dot_circle', $r('sys.symbol.dot_circle'));
SYMBOL_MAP.set('exclamationmark_triangle', $r('sys.symbol.exclamationmark_triangle'));
SYMBOL_MAP.set('envelope', $r('sys.symbol.envelope'));
SYMBOL_MAP.set('mail', $r('sys.symbol.envelope'));
SYMBOL_MAP.set('minus', $r('sys.symbol.minus'));
SYMBOL_MAP.set('plus', $r('sys.symbol.plus'));
SYMBOL_MAP.set('square_fill', $r('sys.symbol.square_fill'));
SYMBOL_MAP.set('paperplane_fill', $r('sys.symbol.paperplane_fill'));
SYMBOL_MAP.set('music', $r('sys.symbol.music'));
SYMBOL_MAP.set('wand_and_stars', $r('sys.symbol.wand_and_stars'));
SYMBOL_MAP.set('face_smiling', $r('sys.symbol.face_smiling'));
SYMBOL_MAP.set('picture', $r('sys.symbol.picture'));
SYMBOL_MAP.set('square', $r('sys.symbol.square'));
SYMBOL_MAP.set('square_grid_2x2', $r('sys.symbol.square_grid_2x2'));
SYMBOL_MAP.set('cloud', $r('sys.symbol.cloud'));
SYMBOL_MAP.set('key', $r('sys.symbol.key'));
SYMBOL_MAP.set('square_and_pencil', $r('sys.symbol.square_and_pencil'));
SYMBOL_MAP.set('link', $r('sys.symbol.link'));
SYMBOL_MAP.set('share', $r('sys.symbol.share'));
SYMBOL_MAP.set('arrow_up', $r('sys.symbol.arrow_up'));
SYMBOL_MAP.set('arrow_down', $r('sys.symbol.arrow_down'));
SYMBOL_MAP.set('arrow_left_arrow_right', $r('sys.symbol.arrow_left_arrow_right'));
SYMBOL_MAP.set('swap', $r('sys.symbol.swap'));
SYMBOL_MAP.set('play_fill', $r('sys.symbol.play_fill'));
SYMBOL_MAP.set('bookmark_fill', $r('sys.symbol.bookmark_fill'));
SYMBOL_MAP.set('clock_fill', $r('sys.symbol.clock_fill'));
SYMBOL_MAP.set('message_fill', $r('sys.symbol.message_fill'));
SYMBOL_MAP.set('ellipsis_bubble', $r('sys.symbol.ellipsis_bubble'));
SYMBOL_MAP.set('picture_fill', $r('sys.symbol.picture_fill'));
SYMBOL_MAP.set('stop_circle_fill', $r('sys.symbol.stop_circle_fill'));

/** 该图标是否有对应的系统符号（没有则退回矢量路径） */
export function hasSymbol(name: string): boolean {
  return SYMBOL_MAP.has(name);
}

/** 取系统符号资源；未映射返回 null 语义的占位（调用前先用 hasSymbol 判定） */
export function symbolOf(name: string): Resource {
  const r: Resource | undefined = SYMBOL_MAP.get(name);
  return r !== undefined ? r : $r('sys.symbol.info_circle');
}

/** 矢量图标组件：24×24 网格，按 size 缩放，单色 fill 跟随主题 */
@Component
export struct HIcon {
  /** 图标名（ICON_PATHS 的 key） */
  @Prop name: string = '';
  /** 视觉尺寸（vp），默认 24。不能叫 size —— 与 CustomComponent 基类属性冲突 */
  @Prop iconSize: number = 24;
  /**
   * 颜色（number，与 Md3ColorScheme 字段一致）。
   * 默认取主题一级文本色，而不是写死 0xFF000000 —— 深色模式下纯黑图标会看不见。
   */
  @Prop color: ResourceColor = HMOS_FONT_PRIMARY_LIGHT;

  build() {
    // 根节点用 Stack 定死 iconSize × iconSize 的框，字形在框内居中。
    //
    // 为什么必须定框（真机 12-02 / 12-03 连续两轮报障）：
    //   1) 裸 SymbolGlyph 是行内文本类组件。调用方再给 .width()/.height()（撑触控区
    //      或圆形底）时，字体框被拉大，字形仍按基线排在左上角 —— 26 个页面的
    //      「返回」按钮在 40×40 命中区里图标全贴左上，首页齿轮、阅读目标铅笔同理。
    //   2) Path 兜底分支更糟：它自带 width/height(iconSize)，调用方的 .width(40)
    //      直接覆盖成 40，24×24 的路径坐标被拉伸变形。
    //   定框后，调用方的 .width()/.height() 只作用于这层 Stack（放大点击区），
    //   字形永远居中，且没有 .width('100%') 撑满父 Row 挤掉标题的副作用
    //   （Stack 宽度固定为 iconSize，不随父容器拉伸）。
    Stack() {
      if (hasSymbol(this.name)) {
        SymbolGlyph(symbolOf(this.name))
          .fontSize(this.iconSize)
          .fontColor([this.color])
          .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          .accessibilityLevel('no')
      } else {
        // 兜底：未映射到系统符号的图标继续用 24×24 矢量路径
        Path({ commands: iconPath(this.name) })
          .width(this.iconSize)
          .height(this.iconSize)
          .fill(this.color)
          .accessibilityLevel('no')
      }
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}
