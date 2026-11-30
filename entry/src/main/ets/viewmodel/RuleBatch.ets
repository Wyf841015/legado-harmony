/**
 * 规则页多选的纯逻辑（无 SDK 依赖，可直接 Node 打桩单测）。
 *
 * ArkTS 的 @Observed 只在字段被**重新赋值**时通知 UI，
 * 所以这里所有方法都返回新数组，调用方必须写 `vm.selectedKeys = toggleKey(...)`，
 * 不要 `push/splice` 原数组（交接手册 §发现页 ForEach key 同一教训）。
 */

export function toggleKey(keys: string[], key: string): string[] {
  const out: string[] = keys.slice();
  const i: number = out.indexOf(key);
  if (i >= 0) {
    out.splice(i, 1);
  } else {
    out.push(key);
  }
  return out;
}

export function selectAllKeys(all: string[]): string[] {
  return all.slice();
}

export function clearKeys(): string[] {
  return [];
}

/**
 * 反选：all 里没被选中的变成选中，已选中的丢掉。
 *
 * 只按传进来的 all（当前可见范围）算 —— 筛选视图里反选应该反转眼前这批，
 * 而不是把不可见的也勾上（那样批量删除会误伤看不到的规则）。
 */
export function invertKeys(all: string[], selected: string[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < all.length; i++) {
    if (selected.indexOf(all[i]) < 0) {
      out.push(all[i]);
    }
  }
  return out;
}

/**
 * 批量置顶 / 置底：把 selected 整体挪到最前或最后，它们彼此的相对顺序不变。
 * 未选中的项也保持原有先后，只是被挤到另一侧。
 */
export function moveToEdgeKeys(all: string[], selected: string[], toTop: boolean): string[] {
  const picked: string[] = [];
  const rest: string[] = [];
  for (let i = 0; i < all.length; i++) {
    if (selected.indexOf(all[i]) >= 0) {
      picked.push(all[i]);
    } else {
      rest.push(all[i]);
    }
  }
  return toTop ? picked.concat(rest) : rest.concat(picked);
}

/** 把 visible 列表里 from → to 的项移动位置，返回新的 key 顺序（不改入参） */
export function moveKey(visibleKeys: string[], from: number, to: number): string[] {
  if (from < 0 || to < 0 || from >= visibleKeys.length || to >= visibleKeys.length || from === to) {
    return visibleKeys.slice();
  }
  const out: string[] = visibleKeys.slice();
  const moved: string = out.splice(from, 1)[0];
  out.splice(to, 0, moved);
  return out;
}

/** 按给定 key 顺序返回序号（用于写回 sortNumber/order/sortOrder），找不到返回 -1 */
export function rankOf(order: string[], key: string): number {
  return order.indexOf(key);
}

/**
 * 分组串 → 分组数组。
 *
 * 分隔符与 core/ReplaceRule.REPLACE_RULE_LIST_SPLIT、core/BookSource.GROUP_SPLIT_REGEX
 * 保持同一口径（, ， ; ；），否则「按分组筛选」和「编辑时保存的分组」会各算各的。
 * 之所以单独放一份：ReplaceRuleRow 上没有 groupList()（那是实体 ReplaceRule 的方法），
 * 而分隔符常量本身没 export，跨模块拿不到。
 */
export function splitGroupList(raw: string): string[] {
  const out: string[] = [];
  if (raw.length === 0) {
    return out;
  }
  const parts: string[] = raw.split(/[,，;；]/);
  for (let i = 0; i < parts.length; i++) {
    const t: string = parts[i].trim();
    if (t.length > 0) {
      out.push(t);
    }
  }
  return out;
}

/**
 * 在原分组串里重命名某一段。
 *
 * 只替换**完全相等**的那一段（按 splitGroupList 切出来的）：规则的分组是多值的
 * （"通用,净化"），用字符串 replace 会把「通用净化」这类包含关系一起改掉。
 * 没命中任何一段时原样返回 raw，不重建字符串 —— 否则没被改到的规则格式也会被
 * 规范化一遍（空格没了、分隔符全变成英文逗号），属于没必要的副作用。
 */
export function renameGroupInList(raw: string, oldName: string, newName: string): string {
  const parts: string[] = splitGroupList(raw);
  const out: string[] = [];
  let changed: boolean = false;
  for (let i = 0; i < parts.length; i++) {
    if (parts[i] === oldName) {
      out.push(newName);
      changed = true;
    } else {
      out.push(parts[i]);
    }
  }
  return changed ? out.join(',') : raw;
}

/**
 * 从分组串里移除某一段（删组用）。同样只认完全相等的那一段。
 * 移除后若一段都不剩，返回 ''（等价于上游的 group = null）。
 */
export function removeGroupFromList(raw: string, name: string): string {
  const parts: string[] = splitGroupList(raw);
  const out: string[] = [];
  let changed: boolean = false;
  for (let i = 0; i < parts.length; i++) {
    if (parts[i] === name) {
      changed = true;
    } else {
      out.push(parts[i]);
    }
  }
  return changed ? out.join(',') : raw;
}
