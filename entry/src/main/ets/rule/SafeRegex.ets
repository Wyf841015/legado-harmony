/**
 * 用户可配置正则的统一安全入口（P1 修复，2026-12-07 全量审查）。
 *
 * 背景：rule/RegexRule.ets 有 ReDoS 四道闸门（analyzeRisk 静态识别高危结构、
 * 输入长度上限、时间预算、慢规则自动停用），但那套只保护正文解析的 ## 正则链。
 * 书源 CSS 选择器、标题替换、高亮规则、书单分组、媒体 URL 提取等入口
 * 直接 new RegExp(pattern) 绕过了闸门 —— 同样的 (a+)+$ 在正文链会被拦下，
 * 换这些入口却能卡死 UI 线程（ArkTS 的 RegExp 同步且不可中断）。
 *
 * 本工具把 analyzeRisk 抽成公共守卫：所有用户可配置正则都必须经这里编译。
 * 高危结构返回 null（调用方跳过该规则并可选回报原因），非法语法同样返回 null。
 *
 * 注意：只做「风险识别」，不假装能做超时中断 —— 与 RegexRule 文件头的口径一致。
 */
import { RegexRule } from './RegexRule';

/** 复用 RegexRule 的风险判定（高危结构：量词套量词 / 原子组 / 占有量词等） */
export function isRiskyPattern(pattern: string): boolean {
  return RegexRule.analyzeRisk(pattern).risky;
}

/**
 * 安全编译用户可配置正则。
 * @param pattern 用户书源/规则里的正则源串
 * @param flags JS 正则标志（如 'g' / 'gi'）
 * @returns 安全的 RegExp；高危或语法错误返回 null（调用方跳过该规则）
 */
export function safeCompile(pattern: string, flags: string = ''): RegExp | null {
  if (pattern.length === 0 || isRiskyPattern(pattern)) {
    return null;
  }
  try {
    // 兼容 legado Java 正则的内联标志 (?i)/(?s)/(?m)，否则真源净化链整条失效
    const t: string[] = RegexRule.translateInlineFlags(pattern, flags);
    return new RegExp(t[0], t[1]);
  } catch (e) {
    return null;
  }
}
