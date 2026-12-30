/**
 * 高亮规则 / 标签分组规则 DAO + 标签分组的匹配逻辑。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   data/dao/HighlightRuleDao.kt → HighlightRuleDao（highlightRules）
 *   data/dao/TagGroupRuleDao.kt  → TagGroupRuleDao（tag_group_rules）
 *
 * 这两张表此前只有 DDL 和实体类，没有任何读写，也没有页面 ——
 * 也就是用户既设不了正文高亮样式，也没法让书按标签自动进分组。
 *
 * TagGroupRule 的匹配做成**纯函数**（groupNameOfTags），可以在本机单测；
 * HighlightRule 的列特别多（41 列），DAO 逐列显式读写，不做反射式映射。
 */
import { relationalStore } from '@kit.ArkData';
import { HighlightRule } from '../../core/HighlightRule';
import { TagGroupRule } from '../../core/TagGroupRule';
import { TABLE_HIGHLIGHT_RULE, TABLE_TAG_GROUP_RULE } from '../db/Schema';
import { safeCompile } from '../../rule/SafeRegex';

function colIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const m: Map<string, number> = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    m.set(names[i], i);
  }
  return m;
}

function s(rs: relationalStore.ResultSet, idx: Map<string, number>, n: string): string {
  const i: number | undefined = idx.get(n);
  return (i === undefined || rs.isColumnNull(i)) ? '' : rs.getString(i);
}

function n(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i: number | undefined = idx.get(name);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getLong(i);
}

function d(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i: number | undefined = idx.get(name);
  return (i === undefined || rs.isColumnNull(i)) ? 0 : rs.getDouble(i);
}

function b(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string,
  def: boolean): boolean {
  const i: number | undefined = idx.get(name);
  return (i === undefined || rs.isColumnNull(i)) ? def : rs.getLong(i) !== 0;
}

/** 颜色列：可空（null = 未设置） */
function colorOrUndefined(rs: relationalStore.ResultSet, idx: Map<string, number>,
  name: string): number | undefined {
  const i: number | undefined = idx.get(name);
  return (i === undefined || rs.isColumnNull(i)) ? undefined : rs.getLong(i);
}

/* ══════════════════════════ 高亮规则 ══════════════════════════ */

export class HighlightRuleDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): HighlightRule {
    const r = new HighlightRule();
    r.id = s(rs, idx, 'id');
    r.name = s(rs, idx, 'name');
    r.pattern = s(rs, idx, 'pattern');
    r.sampleText = s(rs, idx, 'sampleText');
    r.targetScope = n(rs, idx, 'targetScope');
    r.enabled = b(rs, idx, 'enabled', true);
    r.position = n(rs, idx, 'position');
    r.textColor = colorOrUndefined(rs, idx, 'textColor');
    r.bgColor = colorOrUndefined(rs, idx, 'bgColor');
    r.underlineMode = n(rs, idx, 'underlineMode');
    r.underlineColor = colorOrUndefined(rs, idx, 'underlineColor');
    r.underlineWidth = d(rs, idx, 'underlineWidth');
    r.underlineOffset = d(rs, idx, 'underlineOffset');
    r.underlineSvgPath = s(rs, idx, 'underlineSvgPath');
    r.bgImage = s(rs, idx, 'bgImage');
    r.bgImageFit = n(rs, idx, 'bgImageFit');
    r.bgImageScale = d(rs, idx, 'bgImageScale');
    r.configName = s(rs, idx, 'configName');
    r.fontPath = s(rs, idx, 'fontPath');
    r.fontWeight = n(rs, idx, 'fontWeight');
    r.isItalic = b(rs, idx, 'isItalic', false);
    r.fontSizeOffset = n(rs, idx, 'fontSizeOffset');
    r.npLeft = d(rs, idx, 'npLeft');
    r.npRight = d(rs, idx, 'npRight');
    r.npTop = d(rs, idx, 'npTop');
    r.npBottom = d(rs, idx, 'npBottom');
    r.manualNineSlice = b(rs, idx, 'manualNineSlice', true);
    r.letterSpacingBefore = d(rs, idx, 'letterSpacingBefore');
    r.letterSpacingAfter = d(rs, idx, 'letterSpacingAfter');
    r.lineSpacingTop = d(rs, idx, 'lineSpacingTop');
    r.lineSpacingBottom = d(rs, idx, 'lineSpacingBottom');
    r.bgLengthOffsetLeft = d(rs, idx, 'bgLengthOffsetLeft');
    r.bgLengthOffsetRight = d(rs, idx, 'bgLengthOffsetRight');
    r.borderColor = colorOrUndefined(rs, idx, 'borderColor');
    r.borderWidth = d(rs, idx, 'borderWidth');
    r.borderRadius = d(rs, idx, 'borderRadius');
    r.textColorNight = colorOrUndefined(rs, idx, 'textColorNight');
    r.bgColorNight = colorOrUndefined(rs, idx, 'bgColorNight');
    r.borderColorNight = colorOrUndefined(rs, idx, 'borderColorNight');
    r.underlineColorNight = colorOrUndefined(rs, idx, 'underlineColorNight');
    return r;
  }

  /** 全部规则（position 升序） */
  async all(): Promise<HighlightRule[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_HIGHLIGHT_RULE} order by position asc, name asc`, []);
    const out: HighlightRule[] = [];
    try {
      const idx: Map<string, number> = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async byId(id: string): Promise<HighlightRule | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_HIGHLIGHT_RULE} where id = ?`, [id]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, colIndex(rs));
    } finally {
      rs.close();
    }
  }

  async count(): Promise<number> {
    const rs = await this.store.querySql(
      `select count(*) as c from ${TABLE_HIGHLIGHT_RULE}`, []);
    try {
      return rs.goToFirstRow() ? n(rs, colIndex(rs), 'c') : 0;
    } finally {
      rs.close();
    }
  }

  /** 插入或按 id 覆盖 */
  async upsert(r: HighlightRule): Promise<void> {
    await this.store.executeSql(
      `insert or replace into ${TABLE_HIGHLIGHT_RULE} (`
        + 'id, name, pattern, sampleText, targetScope, enabled, position, '
        + 'textColor, bgColor, underlineMode, underlineColor, underlineWidth, underlineOffset, '
        + 'underlineSvgPath, bgImage, bgImageFit, bgImageScale, configName, fontPath, fontWeight, '
        + 'isItalic, fontSizeOffset, npLeft, npRight, npTop, npBottom, manualNineSlice, '
        + 'letterSpacingBefore, letterSpacingAfter, lineSpacingTop, lineSpacingBottom, '
        + 'bgLengthOffsetLeft, bgLengthOffsetRight, borderColor, borderWidth, borderRadius, '
        + 'textColorNight, bgColorNight, borderColorNight, underlineColorNight'
        + ') values (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [r.id, r.name, r.pattern, r.sampleText, r.targetScope, r.enabled ? 1 : 0, r.position,
        r.textColor === undefined ? null : r.textColor,
        r.bgColor === undefined ? null : r.bgColor,
        r.underlineMode,
        r.underlineColor === undefined ? null : r.underlineColor,
        r.underlineWidth, r.underlineOffset, r.underlineSvgPath, r.bgImage, r.bgImageFit,
        r.bgImageScale, r.configName, r.fontPath, r.fontWeight, r.isItalic ? 1 : 0,
        r.fontSizeOffset, r.npLeft, r.npRight, r.npTop, r.npBottom, r.manualNineSlice ? 1 : 0,
        r.letterSpacingBefore, r.letterSpacingAfter, r.lineSpacingTop, r.lineSpacingBottom,
        r.bgLengthOffsetLeft, r.bgLengthOffsetRight,
        r.borderColor === undefined ? null : r.borderColor,
        r.borderWidth, r.borderRadius,
        r.textColorNight === undefined ? null : r.textColorNight,
        r.bgColorNight === undefined ? null : r.bgColorNight,
        r.borderColorNight === undefined ? null : r.borderColorNight,
        r.underlineColorNight === undefined ? null : r.underlineColorNight]);
  }

  async setEnabled(id: string, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_HIGHLIGHT_RULE} set enabled = ? where id = ?`, [enabled ? 1 : 0, id]);
  }

  async deleteById(id: string): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_HIGHLIGHT_RULE} where id = ?`, [id]);
  }
}

/* ══════════════════════════ 标签分组规则 ══════════════════════════ */

export class TagGroupRuleDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): TagGroupRule {
    const r = new TagGroupRule();
    r.id = n(rs, idx, 'id');
    r.pattern = s(rs, idx, 'pattern');
    r.groupName = s(rs, idx, 'groupName');
    r.order = n(rs, idx, 'order');
    return r;
  }

  async all(): Promise<TagGroupRule[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_TAG_GROUP_RULE} order by \`order\` asc, id asc`, []);
    const out: TagGroupRule[] = [];
    try {
      const idx: Map<string, number> = colIndex(rs);
      while (rs.goToNextRow()) {
        out.push(this.mapRow(rs, idx));
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 插入（id <= 0 时自增）/ 按 id 覆盖 */
  async upsert(r: TagGroupRule): Promise<void> {
    if (r.id > 0) {
      await this.store.executeSql(
        `insert or replace into ${TABLE_TAG_GROUP_RULE} (id, pattern, groupName, \`order\`) `
          + 'values (?, ?, ?, ?)', [r.id, r.pattern, r.groupName, r.order]);
      return;
    }
    await this.store.executeSql(
      `insert into ${TABLE_TAG_GROUP_RULE} (pattern, groupName, \`order\`) values (?, ?, ?)`,
      [r.pattern, r.groupName, r.order]);
  }

  async deleteById(id: number): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_TAG_GROUP_RULE} where id = ?`, [id]);
  }

  async clear(): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_TAG_GROUP_RULE}`, []);
  }
}

/* ══════════════════════════ 标签 → 分组（纯函数） ══════════════════════════ */

/** 一条规则的匹配输入形状（不依赖数据库） */
export class TagRuleSpec {
  pattern: string = '';
  groupName: string = '';
  order: number = 0;
}

/**
 * 按标签判分组：取**第一条命中**的规则（order 小的优先）。
 *
 * 匹配口径与上游一致：规则 pattern 是**正则**，对「联合标签串」做包含式匹配
 * （上游把书的全部标签拼成 `,tag1,tag2,` 再匹配，这里保持一致）。
 *
 * @returns 命中的分组名；没有命中返回空串
 */
export function groupNameOfTags(tags: string[], rules: TagRuleSpec[]): string {
  if (rules.length === 0) {
    return '';
  }
  const joined: string = `,${tags.join(',')},`;
  const sorted: TagRuleSpec[] = rules.slice(0).sort((a: TagRuleSpec, b2: TagRuleSpec): number =>
    a.order - b2.order);
  for (let i = 0; i < sorted.length; i++) {
    const rule: TagRuleSpec = sorted[i];
    const pattern: string = rule.pattern;
    const group: string = rule.groupName.trim();
    if (pattern.length === 0 || group.length === 0) {
      continue;
    }
    let hit: boolean = false;
    try {
      const re: RegExp | null = safeCompile(pattern);
      hit = re !== null && re.test(joined);
    } catch (e) {
      hit = false;
    }
    if (hit) {
      return group;
    }
  }
  return '';
}

/** 把规则列表转成纯匹配用的规格（order 缺省 0） */
export function toTagRuleSpecs(rules: TagGroupRule[]): TagRuleSpec[] {
  const out: TagRuleSpec[] = [];
  for (let i = 0; i < rules.length; i++) {
    const r: TagGroupRule = rules[i];
    const spec: TagRuleSpec = new TagRuleSpec();
    spec.pattern = r.pattern;
    spec.groupName = r.groupName;
    spec.order = r.order;
    out.push(spec);
  }
  return out;
}
