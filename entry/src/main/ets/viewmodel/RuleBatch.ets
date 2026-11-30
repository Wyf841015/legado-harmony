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
