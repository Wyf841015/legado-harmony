/**
 * 音色池轮换的纯逻辑（零 @kit 依赖，可直接在 Node 里断言）。
 *
 * 语义：一个启用的音色池把多个音色打包成一组，朗读旁白/叙述段时按段序号
 * 依次轮换使用，避免整章都是同一个声音；同一段每次算出来的音色完全相同，
 * 所以缓存 key 稳定、预取和回听不会串。
 *
 * 与角色绑定的关系：命中角色标记的段落仍优先用角色绑定的音色，
 * 池轮换只作用于「无角色」的旁白段与兜底链。
 */
import { VoicePoolMember } from './VoicePoolEntities';

/** 取启用成员的音色 id 列表（禁用成员跳过） */
export function enabledVoiceIdsOf(members: VoicePoolMember[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < members.length; i++) {
    const m: VoicePoolMember = members[i];
    if (m.enabled && m.voiceId.trim().length > 0 && out.indexOf(m.voiceId) < 0) {
      out.push(m.voiceId);
    }
  }
  return out;
}

/**
 * 按段序号从池里取一个音色。
 * @param voiceIds 启用成员的音色 id（空数组返回空串 = 不轮换）
 * @param segmentIndex 段序号（负数按 0 处理）
 */
export function rotatedVoiceOf(voiceIds: string[], segmentIndex: number): string {
  if (voiceIds.length === 0) {
    return '';
  }
  const idx: number = segmentIndex < 0 ? 0 : segmentIndex % voiceIds.length;
  return voiceIds[idx];
}

/** 轮换池选取所需的最小字段（ArkTS 不允许对象字面量当类型声明） */
export class RotationPoolSpec {
  id: string = '';
  enabled: boolean = true;
  isDefault: boolean = false;
}

/** 优先取默认池，其次取第一个启用且有成员的池 */
export function pickRotationPoolId(pools: RotationPoolSpec[],
  membersByPool: Map<string, string[]>): string {
  let firstEnabled: string = '';
  for (let i = 0; i < pools.length; i++) {
    const p = pools[i];
    if (!p.enabled) {
      continue;
    }
    const ids: string[] | undefined = membersByPool.get(p.id);
    if (ids === undefined || ids.length === 0) {
      continue;
    }
    if (p.isDefault) {
      return p.id;
    }
    if (firstEnabled.length === 0) {
      firstEnabled = p.id;
    }
  }
  return firstEnabled;
}
