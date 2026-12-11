/**
 * 元数据「严格匹配」判定（纯函数，供图书/漫画三来源共用）。
 *
 * 背景：设置 → 更多 → 封面 里有「严格匹配书名和作者」开关（默认关闭=模糊）。
 * 打开后，价格/评分/出版信息等**事实字段**必须同时匹配书名与作者才采用，
 * 不再用「标题包含 / 有封面就取 / 第一个结果」这类兜底，避免同名书串数据。
 *
 * 本文件刻意只做字符串比较，不 import BookMeta / BangumiHit（避免与三来源循环依赖），
 * 也不读设置开关（开关由各来源 fetch 函数读，纯函数保持可 Node 单测）。
 */

/** 归一化：去所有空白/标点噪声，全角转半角，转小写。只用于比较，不改写展示值。 */
export function normalizeMetaText(raw: string): string {
  if (raw === null || raw === undefined) {
    return '';
  }
  let s: string = raw;
  // 全角空格 / 全角字母数字 → 半角（书名里的「　」也要能匹配上）
  s = s.replace(/[\uFF01-\uFF5E]/g, (ch: string): string => {
    return String.fromCharCode(ch.charCodeAt(0) - 0xFEE0);
  });
  s = s.replace(/\u3000/g, ' ');
  // 去所有空白 + 常见噪声标点（· 、 ， 等只影响书写，不影响是否同一本/同一作者）
  s = s.replace(/[\s\u3000·・．.,，、]/g, '');
  return s.toLowerCase();
}

/** 作者名里的常见前缀/后缀（"著 / 译 / 主编 / 作者：" 等），严格比对前剥掉 */
export function stripAuthorNoise(raw: string): string {
  let s: string = normalizeMetaText(raw);
  const noises: string[] = ['著', '编著', '主编', '译', '编译', '整理', '作者', '原作', '作画'];
  // 反复剥：可能是「（日）东野圭吾 著」这类前后都带噪声
  let changed: boolean = true;
  while (changed) {
    changed = false;
    for (let i = 0; i < noises.length; i++) {
      const n: string = normalizeMetaText(noises[i]);
      if (s.length > n.length && (s.endsWith(n) || s.startsWith(n))) {
        s = s.endsWith(n) ? s.slice(0, s.length - n.length) : s.slice(n.length);
        changed = true;
      }
    }
  }
  // 去掉「(日)」「[美]」这类国别前缀括号
  s = s.replace(/[(（][^)）]{1,4}[)）]/g, '');
  return s;
}

/**
 * 作者是否「严格相等」。
 *
 * 归一化后必须完全相等；任一方为空 → 判不匹配（不给无法核验的数据）。
 * 注意：这里不做「包含 / 前缀 / 交集」——多作者合著时若字符串不同就拒绝，
 * 宁可不显示，也不把 A 作者书的数据安到 B 作者书上。
 */
export function authorMatches(candidateAuthor: string, expectedAuthor: string): boolean {
  const a: string = stripAuthorNoise(candidateAuthor);
  const b: string = stripAuthorNoise(expectedAuthor);
  return a.length > 0 && b.length > 0 && a === b;
}

/**
 * 书名是否「严格相等」。
 *
 * 归一化后完全相等；不带「包含」「前缀」兜底。豆瓣/当当常把书名写成
 * 「书名：宣传语」「书名 (精装)」这类，解析层会先截断，这里只认最终结果相等。
 */
export function titleMatches(candidateTitle: string, expectedTitle: string): boolean {
  const a: string = normalizeMetaText(candidateTitle);
  const b: string = normalizeMetaText(expectedTitle);
  return a.length > 0 && b.length > 0 && a === b;
}

/**
 * 一条候选项是否同时满足书名 + 作者双字段严格匹配。
 * 三个来源的 pickBestStrict 都调它；参数顺序统一为（候选, 期望书名, 期望作者）。
 */
export function strictHitMatches(candidateTitle: string, candidateAuthor: string,
  expectedTitle: string, expectedAuthor: string): boolean {
  return titleMatches(candidateTitle, expectedTitle)
    && authorMatches(candidateAuthor, expectedAuthor);
}
