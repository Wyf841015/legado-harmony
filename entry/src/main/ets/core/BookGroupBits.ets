/**
 * 书架分组：位掩码运算 + 「标签规则 → 分组」匹配（纯函数）。
 *
 * 上游对应（GPL-3.0，legado）：
 *   help/book/BookExtensions.kt  applyTagGroupRules(...)
 *   data/dao/BookGroupDao.kt     getUnusedId()
 *
 * 语义要点（照上游实现，不要凭直觉改）：
 *   · `BookGroup.groupId` **本身就是位值**（1、2、4、8…），不是序号；
 *     `Book.group` 是这些位值的按位或 —— 一本书可以同时属于多个自定义分组
 *   · 自动分组**只加不减**：`newMask = 旧 mask | 命中的位`，用户手动归的组不会被规则清掉
 *   · 匹配单元是**单个标签**（kind / customTag 拆开后逐个试正则），
 *     不是把标签拼成一串再匹配 —— 否则 `^玄幻$` 这类带边界锚点的规则永远不命中
 *   · 一条书命中多条规则时**全部生效**（位或），不是只取第一条
 */
import { safeCompile } from '../rule/SafeRegex';
import { BookGroup } from './BookGroup';

/** 允许的最大位值（64 位整数范围，留出最高位避免符号问题） */
const MAX_GROUP_BIT: number = 1 << 30;

/** 这条 groupId 是不是合法的位值（2 的幂） */
export function isGroupBit(groupId: number): boolean {
  return groupId > 0 && groupId <= MAX_GROUP_BIT && (groupId & (groupId - 1)) === 0;
}

/**
 * 找出最小的未使用位值（上游 getUnusedId：从 1 开始左移，跳过已占用的）。
 * @param usedIds 已存在的自定义分组 id（负数是内置分组，调用方应先过滤）
 */
export function unusedGroupBit(usedIds: number[]): number {
  let sum: number = 0;
  for (let i = 0; i < usedIds.length; i++) {
    const id: number = usedIds[i];
    if (id > 0) {
      sum = sum | id;
    }
  }
  let bit: number = 1;
  while (bit <= MAX_GROUP_BIT && (bit & sum) !== 0) {
    bit = bit * 2;
  }
  return bit;
}

/** 掩码里是否包含这一组（只对正数位值有意义） */
export function hasGroupBit(mask: number, groupId: number): boolean {
  if (!isGroupBit(groupId)) {
    return false;
  }
  return (mask & groupId) !== 0;
}

/** 加组（幂等） */
export function addGroupBit(mask: number, groupId: number): number {
  return isGroupBit(groupId) ? (mask | groupId) : mask;
}

/** 移出组 */
export function removeGroupBit(mask: number, groupId: number): number {
  return isGroupBit(groupId) ? (mask & ~groupId) : mask;
}

/** 书架里所有自定义分组的位值或（用于判「有没有落进任何自定义分组」） */
export function maskOfGroups(groups: BookGroup[]): number {
  let mask: number = 0;
  for (let i = 0; i < groups.length; i++) {
    const id: number = groups[i].groupId;
    if (isGroupBit(id)) {
      mask = mask | id;
    }
  }
  return mask;
}

/* ══════════════════════════ 标签匹配 ══════════════════════════ */

/** 把 `kind` / `customTag` 拆成标签数组（上游按逗号与换行拆，去空去重） */
export function splitTags(kind: string, customTag: string): string[] {
  const out: string[] = [];
  const see = new Set<string>();
  const push = (raw: string): void => {
    const t: string = raw.trim();
    if (t.length === 0 || see.has(t)) {
      return;
    }
    see.add(t);
    out.push(t);
  };
  const splitAll = (src: string): void => {
    if (src.length === 0) {
      return;
    }
    const parts: string[] = src.split(/[,，\n\r]+/);
    for (let i = 0; i < parts.length; i++) {
      push(parts[i]);
    }
  };
  splitAll(kind);
  splitAll(customTag);
  return out;
}

/** 一条编译好的规则：正则 + 目标分组的位值 */
export class CompiledTagRule {
  /** 分组名（用于建组/取名） */
  groupName: string = '';
  /** 分组位值（groupId） */
  groupId: number = 0;
  /** 原 pattern（正则源串） */
  pattern: string = '';

  constructor(groupName: string = '', groupId: number = 0, pattern: string = '') {
    this.groupName = groupName;
    this.groupId = groupId;
    this.pattern = pattern;
  }
}

/**
 * 这本书命中哪些分组位（多条规则全部生效，位或）。
 * 匹配单元是单个标签；正则非法的规则直接跳过（不让一条坏规则阻断整批）。
 */
export function matchedGroupBits(tags: string[], rules: CompiledTagRule[]): number {
  let mask: number = 0;
  for (let i = 0; i < rules.length; i++) {
    const rule: CompiledTagRule = rules[i];
    if (!isGroupBit(rule.groupId) || rule.pattern.length === 0) {
      continue;
    }
    // P1: 书单分组规则走安全编译
    const re: RegExp | null = safeCompile(rule.pattern);
    if (re === null) {
      continue;
    }
    for (let j = 0; j < tags.length; j++) {
      if (re.test(tags[j])) {
        mask = mask | rule.groupId;
        break;
      }
    }
  }
  return mask;
}

/**
 * 算出一本书的新掩码：**保留原有手动分组**，只增不减。
 * @returns 新掩码（没变化时与原值相同）
 */
export function autoGroupMaskFor(oldMask: number, tags: string[], rules: CompiledTagRule[]): number {
  const hit: number = matchedGroupBits(tags, rules);
  return hit === 0 ? oldMask : (oldMask | hit);
}
