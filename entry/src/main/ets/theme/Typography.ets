/**
 * 项目级 Typography 阶梯（第三梯队规范收敛，2026-12-11）。
 *
 * 背景：HmosTokens 的 13 档 HMOS_FONT_* 是鸿蒙官方规范，不得改动；
 * 但各页面/组件散落着 60+ 个本地字号常量，用了 11 / 13 / 15 / 22 这类
 * 规范明令禁止的随手值，与官方阶梯并存形成「双轨」。
 *
 * 本文件把项目实际用到的字号收敛为 **8 档语义阶梯**，每档都映射到官方 token
 * （只做别名，不新增数值）。页面/组件一律引用本阶梯，不再写随手值。
 *
 * 就近归并到官方规范档（11→12 / 13→14 / 15→16 / 22→20），
 * 每档差 ≤2fp，视觉影响极小；语义特殊值（封面首字母等）豁免。
 *
 * 豁免：封面首字母 / 空态装饰大字等「图形化文字」保留原值，不纳入阶梯
 * （与圆角 2.5/10 的几何豁免同理，它们表达图形而非文本层级）。
 *
 * ArkTS 约束：只有常量，不 import ArkUI 组件。
 */
import {
  HMOS_FONT_DISPLAY_S, HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S,
  HMOS_FONT_SUBTITLE_L, HMOS_FONT_BODY_L, HMOS_FONT_BODY_M,
  HMOS_FONT_BODY_S, HMOS_FONT_CAPTION_M
} from './HmosTokens';

/** ① 展示大字：空态插画下的主文案 / 大数字（38fp） */
export const TYPO_DISPLAY: number = HMOS_FONT_DISPLAY_S;
/** ② 页标题：原 22fp 随手值归并到此（24fp） */
export const TYPO_TITLE: number = HMOS_FONT_TITLE_M;
/** ③ 小标题：分块标题、工具页头（20fp） */
export const TYPO_TITLE_S: number = HMOS_FONT_TITLE_S;
/** ④ 小节标题：卡片标题、列表分组头（18fp） */
export const TYPO_SUBTITLE: number = HMOS_FONT_SUBTITLE_L;
/** ⑤ 正文强调 / 列表主标题：原 15/16fp 归并到此（16fp） */
export const TYPO_BODY_L: number = HMOS_FONT_BODY_L;
/** ⑥ 正文：原 13/14fp 归并到此（14fp） */
export const TYPO_BODY: number = HMOS_FONT_BODY_M;
/** ⑦ 辅助元信息：原 11/12fp 归并到此（12fp） */
export const TYPO_CAPTION: number = HMOS_FONT_BODY_S;
/** ⑧ 最小角标：徽标、角标数字（10fp） */
export const TYPO_META: number = HMOS_FONT_CAPTION_M;
