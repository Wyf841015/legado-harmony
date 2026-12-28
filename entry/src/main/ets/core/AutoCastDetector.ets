/**
 * 从章节正文里自动识别高频说话人名字（多角色朗读的免配置兜底）。
 *
 * 不依赖 AI / 人物档案：扫成对引号前后的引导语，抽出「林动说道：」「林动答道」
 * 这类人名，再按出现次数排序。识别出的名字交给 LocalSpeakerResolver 做精确分配，
 * 音色由 ReadAloudSession 从当前可用音色目录轮询绑定。
 */
import { findQuoteSpans } from './CastMarkup';

/** 引导语里的说话动词（长的排前面，避免「道」抢先匹配） */
const SPEECH_VERB: string = '(?:低声道|沉声道|轻声道|大声道|开口道|冷笑道|怒吼道|笑吟吟道|说道|說|道|问道|問|问|答道|答|喊道|喊|叫道|叫|喝道|喝|笑道|笑|心想|心道|暗道|想道)';

/** 明显不是人名的代词 / 副词 / 连接词 */
const STOP_WORDS: string[] = [
  '他们', '她们', '它们', '我们', '你们', '大家', '众人', '有人', '那人', '此人', '对方',
  '自己', '两人', '三人', '二人', '几人', '别人', '旁人', '众人', '所有人', '没有人',
  '这时', '此时', '当下', '忽然', '突然', '然后', '于是', '接着', '随即', '连忙',
  '急忙', '赶紧', '不禁', '不由', '只是', '但是', '可是', '不过', '因为', '所以',
  '如果', '果然', '竟然', '居然', '还是', '也是', '就是', '都是', '只得', '只好',
  '只见', '忽见', '听见', '看见', '听到', '看到', '说着', '道着', '一声', '一边',
];

/** 候选名字前常粘上的虚词 / 谓语（从长到短剥离） */
const PREFIX_NOISE: string[] = [
  '笑吟吟', '告诉', '回答', '吩咐', '嘱咐', '询问', '追问', '反问',
  '看见', '看到', '听见', '听到', '只见', '忽见', '突然', '忽然', '然后', '于是',
  '接着', '这时', '此时', '当下', '连忙', '急忙', '赶紧', '不禁', '不由',
  '只是', '但是', '可是', '不过', '因为', '所以', '如果', '果然', '竟然', '居然',
  '笑着', '冷声', '低声', '沉声', '轻声', '大声', '怒声', '冷冷', '淡淡', '缓缓',
  '慢慢', '开口', '一边', '又是', '也是', '就是', '都是', '还是', '便', '又',
  '也', '都', '就', '才', '却', '只', '正', '在', '忙', '见', '听', '对', '向',
  '和', '跟', '与', '被', '让', '把', '向', '给', '冲',
];

/** 候选名字后常粘上的语气 / 副词 */
const SUFFIX_NOISE: string[] = [
  '笑吟吟', '冷声', '低声', '沉声', '轻声', '大声', '怒声', '冷冷', '淡淡',
  '缓缓', '慢慢', '轻轻', '微微', '继续', '开口', '一边', '也', '都', '就',
  '才', '却', '便', '又', '正', '冷', '笑', '怒', '轻', '忙',
  '说', '說', '道', '问', '問', '答', '喊', '叫', '喝', '想',
];

function isStopWord(name: string): boolean {
  for (let i: number = 0; i < STOP_WORDS.length; i++) {
    if (STOP_WORDS[i] === name) {
      return true;
    }
  }
  return false;
}

/** 去掉候选名字前后粘连的虚词 / 副词，剩下的若像人名（2-4 个汉字）就保留 */
function cleanName(raw: string): string {
  let name: string = raw;
  let changed: boolean = true;
  let guard: number = 0;
  while (changed && guard < 4) {
    changed = false;
    guard++;
    for (let i: number = 0; i < PREFIX_NOISE.length; i++) {
      const p: string = PREFIX_NOISE[i];
      if (p.length > 0 && name.indexOf(p) === 0 && name.length - p.length >= 2) {
        name = name.substring(p.length);
        changed = true;
        break;
      }
    }
  }
  // 末尾副词只在剥掉后还能留下至少 2 个字时才剥（避免把 2 字人名削成 1 字）
  guard = 0;
  changed = true;
  while (changed && guard < 3) {
    changed = false;
    guard++;
    for (let i: number = 0; i < SUFFIX_NOISE.length; i++) {
      const s: string = SUFFIX_NOISE[i];
      if (s.length > 0 && name.length - s.length >= 2
        && name.substring(name.length - s.length) === s) {
        name = name.substring(0, name.length - s.length);
        changed = true;
        break;
      }
    }
  }
  if (name.length < 2 || name.length > 4 || isStopWord(name)) {
    return '';
  }
  // 含明显非人名的泛称字直接丢弃
  if (name.indexOf('们') >= 0 || name.indexOf('这') >= 0 || name.indexOf('那') >= 0
    || name.indexOf('么') >= 0 || name.indexOf('的') >= 0 || name.indexOf('了') >= 0) {
    return '';
  }
  return name;
}

/** 引号前：「林动说道：」「林动淡淡笑道，」 */
function nameBefore(before: string): string {
  const tail: string = before.length > 48 ? before.substring(before.length - 48) : before;
  const re: RegExp = new RegExp(
    '([\\u4e00-\\u9fa5]{2,4})(?:[\\u4e00-\\u9fa5]{0,4})?'
    + SPEECH_VERB + '[\\u4e00-\\u9fa5，,。.!！?？：:\\s]{0,4}$');
  const m: RegExpExecArray | null = re.exec(tail);
  if (m === null) {
    return '';
  }
  return cleanName(m[1]);
}

/** 引号后：「，林动答道」「。林动笑了笑。」 */
function nameAfter(after: string): string {
  const head: string = after.length > 32 ? after.substring(0, 32) : after;
  const re: RegExp = new RegExp(
    '^[\\s，,。.!！?？、；;：:…—\\-]{0,4}'
    + '([\\u4e00-\\u9fa5]{2,4})(?:[\\u4e00-\\u9fa5]{0,4})?' + SPEECH_VERB);
  const m: RegExpExecArray | null = re.exec(head);
  if (m === null) {
    return '';
  }
  return cleanName(m[1]);
}

/**
 * 扫描整章，返回按出现次数倒序排列的说话人名（2-4 个汉字）。
 * 至少出现 2 次才收入，避免把路过的动词短语当角色。
 */
export function detectAutoSpeakers(content: string, maxSpeakers: number = 8): string[] {
  const out: string[] = [];
  if (content.length === 0) {
    return out;
  }
  const counts: Map<string, number> = new Map<string, number>();
  const firstAt: Map<string, number> = new Map<string, number>();
  const spans = findQuoteSpans(content);
  for (let i: number = 0; i < spans.length; i++) {
    const span = spans[i];
    const from: number = Math.max(0, span.start - 48);
    const before: string = content.substring(from, span.start);
    const after: string = content.substring(span.end,
      Math.min(content.length, span.end + 32));
    const candidates: string[] = [nameBefore(before), nameAfter(after)];
    for (let c: number = 0; c < candidates.length; c++) {
      const name: string = candidates[c];
      if (name.length === 0) {
        continue;
      }
      const old: number = counts.get(name) ?? 0;
      if (old === 0) {
        firstAt.set(name, i);
      }
      counts.set(name, old + 1);
    }
  }
  const names: string[] = [];
  counts.forEach((count: number, name: string): void => {
    if (count >= 2) {
      names.push(name);
    }
  });
  names.sort((a: string, b: string): number => {
    const diff: number = (counts.get(b) ?? 0) - (counts.get(a) ?? 0);
    return diff !== 0 ? diff : (firstAt.get(a) ?? 0) - (firstAt.get(b) ?? 0);
  });
  for (let i: number = 0; i < names.length && i < maxSpeakers; i++) {
    out.push(names[i]);
  }
  return out;
}
