/**
 * 视频播放进度记忆（按 书 + 章节 存秒数）。
 *
 * 上游 VideoPlayerScreen 用 Media3 的 position 恢复；本工程落 preferences：
 * 一条 JSON（`{"k":秒数,...}`），最多保留 60 条，超出按插入顺序淘汰最旧的。
 *
 * 编码/淘汰/解析都是纯函数（本机可单测），只有读写 preferences 的两层薄壳碰系统 API。
 */
import { common } from '@kit.AbilityKit';
import { AppPrefs } from '../utils/AppPrefs';

/** preferences key */
export const VIDEO_POS_KEY: string = 'videoPositions';
/** 最多保留多少条（避免 preferences 无限膨胀） */
export const VIDEO_POS_LIMIT: number = 60;

/** 位置表的键：书地址 + 章节序号 */
export function videoPosKeyOf(bookUrl: string, chapterIndex: number): string {
  return `${bookUrl}#${chapterIndex}`;
}

/** 序列化：按 limit 截断（保留最后写入的 limit 条） */
export function encodePositions(map: Map<string, number>, limit: number = VIDEO_POS_LIMIT): string {
  const keys: string[] = Array.from(map.keys());
  const keep: string[] = keys.length > limit ? keys.slice(keys.length - limit) : keys;
  const parts: string[] = [];
  for (let i = 0; i < keep.length; i++) {
    const k: string = keep[i];
    const v: number = map.get(k) as number;
    parts.push(`${JSON.stringify(k)}:${Math.max(Math.floor(v), 0)}`);
  }
  return `{${parts.join(',')}}`;
}

/** 反序列化：坏数据/坏条目一律跳过，不抛 */
export function decodePositions(text: string): Map<string, number> {
  const out: Map<string, number> = new Map<string, number>();
  if (text.length === 0) {
    return out;
  }
  let obj: Record<string, ESObject>;
  try {
    obj = JSON.parse(text) as Record<string, ESObject>;
  } catch (e) {
    return out;
  }
  if (obj === null || obj === undefined) {
    return out;
  }
  const keys: string[] = Object.keys(obj);
  for (let i = 0; i < keys.length; i++) {
    const k: string = keys[i];
    const v: ESObject = obj[k];
    if (typeof v === 'number' && Number.isFinite(v as number)) {
      out.set(k, Math.max(v as number, 0));
    }
  }
  return out;
}

/** 写入一条（超过上限时淘汰最旧） */
export function putPosition(map: Map<string, number>, key: string, seconds: number,
  limit: number = VIDEO_POS_LIMIT): Map<string, number> {
  const next: Map<string, number> = new Map<string, number>();
  // 已存在则先删，保证「最近写入」排在最后
  map.forEach((value: number, k: string) => {
    if (k !== key) {
      next.set(k, value);
    }
  });
  next.set(key, Math.max(seconds, 0));
  if (next.size <= limit) {
    return next;
  }
  const keys: string[] = Array.from(next.keys());
  const drop: string[] = keys.slice(0, next.size - limit);
  for (let i = 0; i < drop.length; i++) {
    next.delete(drop[i]);
  }
  return next;
}

/** 读全部位置 */
export async function loadPositions(ctx: common.Context): Promise<Map<string, number>> {
  try {
    const text: string = await AppPrefs.getString(ctx, VIDEO_POS_KEY, '');
    return decodePositions(text);
  } catch (e) {
    return new Map<string, number>();
  }
}

/** 存一条位置（读-改-写；失败只记日志） */
export async function savePosition(ctx: common.Context, bookUrl: string, chapterIndex: number,
  seconds: number): Promise<void> {
  try {
    const map: Map<string, number> = await loadPositions(ctx);
    const next: Map<string, number> = putPosition(map, videoPosKeyOf(bookUrl, chapterIndex), seconds);
    await AppPrefs.setString(ctx, VIDEO_POS_KEY, encodePositions(next));
  } catch (e) {
    console.warn('[VideoPlaybackPrefs] 保存进度失败: ' + `${e}`);
  }
}

/** 取一条位置（没有返回 0） */
export async function positionOf(ctx: common.Context, bookUrl: string,
  chapterIndex: number): Promise<number> {
  const map: Map<string, number> = await loadPositions(ctx);
  const key: string = videoPosKeyOf(bookUrl, chapterIndex);
  const v: number | undefined = map.get(key);
  return v === undefined ? 0 : v;
}

/** 秒 → `mm:ss` / `h:mm:ss` */
export function formatClock(seconds: number): string {
  const total: number = Math.max(Math.floor(seconds), 0);
  const h: number = Math.floor(total / 3600);
  const m: number = Math.floor((total % 3600) / 60);
  const s: number = total % 60;
  const mm: string = m < 10 ? '0' + m : `${m}`;
  const ss: string = s < 10 ? '0' + s : `${s}`;
  return h > 0 ? `${h}:${mm}:${ss}` : `${mm}:${ss}`;
}
