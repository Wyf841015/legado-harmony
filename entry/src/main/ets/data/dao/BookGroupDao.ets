/**
 * 书架分组 DAO（book_groups 表）+ 按标签规则自动分组。
 *
 * 上游对应（GPL-3.0，legado）：
 *   data/dao/BookGroupDao.kt                  → BookGroupDao
 *   help/book/BookExtensions.kt applyTagGroupRules → AutoGroupService
 *
 * 此前本工程只有 book_groups 的 DDL，BookDao 里也只是拿它算「私密/公开分组掩码」，
 * 没有任何 CRUD —— 用户建不了自定义分组，书架永远只有内置分组那几个 tab。
 */
import { relationalStore } from '@kit.ArkData';
import { BookGroup } from '../../core/BookGroup';
import {
  CompiledTagRule, unusedGroupBit, isGroupBit, splitTags, autoGroupMaskFor, maskOfGroups
} from '../../core/BookGroupBits';
import { TABLE_BOOK_GROUP, TABLE_TAG_GROUP_RULE } from '../db/Schema';
import { TagGroupRule } from '../../core/TagGroupRule';
import { TagGroupRuleDao } from './RuleStyleDao';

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

export class BookGroupDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): BookGroup {
    const g = new BookGroup();
    g.groupId = n(rs, idx, 'groupId');
    g.groupName = s(rs, idx, 'groupName');
    g.cover = s(rs, idx, 'cover');
    g.order = n(rs, idx, 'order');
    g.enableRefresh = n(rs, idx, 'enableRefresh') !== 0;
    g.show = n(rs, idx, 'show') !== 0;
    g.bookSort = n(rs, idx, 'bookSort');
    g.isPrivate = n(rs, idx, 'isPrivate') !== 0;
    return g;
  }

  /** 自定义分组（groupId > 0；内置分组是负数，不在表里） */
  async all(): Promise<BookGroup[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_GROUP} order by \`order\` asc, groupId asc`, []);
    const out: BookGroup[] = [];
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

  async byId(groupId: number): Promise<BookGroup | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_GROUP} where groupId = ?`, [groupId]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, colIndex(rs));
    } finally {
      rs.close();
    }
  }

  async byName(groupName: string): Promise<BookGroup | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_BOOK_GROUP} where groupName = ? limit 1`, [groupName]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, colIndex(rs));
    } finally {
      rs.close();
    }
  }

  /** 下一个可用的位值（1、2、4…） */
  async unusedId(): Promise<number> {
    const groups: BookGroup[] = await this.all();
    const used: number[] = [];
    for (let i = 0; i < groups.length; i++) {
      used.push(groups[i].groupId);
    }
    return unusedGroupBit(used);
  }

  /** 新建分组：groupId 传 0 表示自动分配位值 */
  async insert(groupName: string, groupId: number = 0, isPrivate: boolean = false): Promise<number> {
    const id: number = groupId > 0 ? groupId : await this.unusedId();
    if (!isGroupBit(id)) {
      throw new Error(`分组 id 必须是 2 的幂（位值），收到 ${id}`);
    }
    const groups: BookGroup[] = await this.all();
    let maxOrder: number = 0;
    for (let i = 0; i < groups.length; i++) {
      maxOrder = Math.max(maxOrder, groups[i].order);
    }
    await this.store.executeSql(
      `insert or replace into ${TABLE_BOOK_GROUP} `
        + '(groupId, groupName, cover, `order`, enableRefresh, `show`, bookSort, isPrivate) '
        + 'values (?, ?, ?, ?, 1, 1, -1, ?)',
      [id, groupName, null, maxOrder + 1, isPrivate ? 1 : 0]);
    return id;
  }

  /** 备份恢复：按原 groupId 写回完整分组字段（内置负值分组不落表） */
  async upsertAll(groups: BookGroup[]): Promise<number> {
    let count: number = 0;
    for (let i = 0; i < groups.length; i++) {
      const g: BookGroup = groups[i];
      if (g.groupId <= 0) {
        continue;
      }
      if (!isGroupBit(g.groupId)) {
        continue;
      }
      await this.store.executeSql(
        `insert or replace into ${TABLE_BOOK_GROUP} `
          + '(groupId, groupName, cover, `order`, enableRefresh, `show`, bookSort, isPrivate) '
          + 'values (?, ?, ?, ?, ?, ?, ?, ?)',
        [g.groupId, g.groupName, g.cover.length > 0 ? g.cover : null, g.order,
          g.enableRefresh ? 1 : 0, g.show ? 1 : 0, g.bookSort, g.isPrivate ? 1 : 0]);
      count += 1;
    }
    return count;
  }

  async rename(groupId: number, groupName: string): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BOOK_GROUP} set groupName = ? where groupId = ?`, [groupName, groupId]);
  }

  async setShow(groupId: number, show: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BOOK_GROUP} set \`show\` = ? where groupId = ?`, [show ? 1 : 0, groupId]);
  }

  /** 私密分组：书架列表里需要二次确认才展开（对照上游 private_group） */
  async setPrivate(groupId: number, isPrivate: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BOOK_GROUP} set isPrivate = ? where groupId = ?`, [isPrivate ? 1 : 0, groupId]);
  }

  /** 下拉刷新（对照上游 allow_drop_down_refresh） */
  async setEnableRefresh(groupId: number, enabled: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BOOK_GROUP} set enableRefresh = ? where groupId = ?`, [enabled ? 1 : 0, groupId]);
  }

  /** 本组排序方式（-1 跟随全局） */
  async setBookSort(groupId: number, bookSort: number): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BOOK_GROUP} set bookSort = ? where groupId = ?`, [bookSort, groupId]);
  }

  async setOrder(groupId: number, order: number): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_BOOK_GROUP} set \`order\` = ? where groupId = ?`, [order, groupId]);
  }

  /**
   * 删除分组：先把这个位从所有书的掩码里摘掉，再删分组行。
   * 顺序很重要 —— 先删分组会让书上的位变成「指向不存在的组」，书架里会出现空 tab。
   */
  async delete(groupId: number): Promise<void> {
    if (!isGroupBit(groupId)) {
      throw new Error(`分组 id 必须是 2 的幂（位值），收到 ${groupId}`);
    }
    await this.store.executeSql(
      `update books set \`group\` = \`group\` & ~? where (\`group\` & ?) != 0`, [groupId, groupId]);
    await this.store.executeSql(`delete from ${TABLE_BOOK_GROUP} where groupId = ?`, [groupId]);
  }

  /** 把若干本书加入某个分组（只加不清：原有的其它分组位保留） */
  async addBooksToGroup(bookUrls: string[], groupId: number): Promise<number> {
    if (!isGroupBit(groupId)) {
      throw new Error(`分组 id 必须是 2 的幂（位值），收到 ${groupId}`);
    }
    let changed: number = 0;
    for (let i = 0; i < bookUrls.length; i++) {
      await this.store.executeSql(
        'update books set `group` = `group` | ? where bookUrl = ?', [groupId, bookUrls[i]]);
      changed++;
    }
    return changed;
  }

  /** 把若干本书移出某个分组（只清这个位） */
  async removeBooksFromGroup(bookUrls: string[], groupId: number): Promise<number> {
    if (!isGroupBit(groupId)) {
      throw new Error(`分组 id 必须是 2 的幂（位值），收到 ${groupId}`);
    }
    let changed: number = 0;
    for (let i = 0; i < bookUrls.length; i++) {
      await this.store.executeSql(
        'update books set `group` = `group` & ~? where bookUrl = ?', [groupId, bookUrls[i]]);
      changed++;
    }
    return changed;
  }

  /** 每本书当前的分组掩码（多选用） */
  async masksOf(bookUrls: string[]): Promise<Map<string, number>> {
    const out: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < bookUrls.length; i++) {
      const rs = await this.store.querySql(
        'select `group` from books where bookUrl = ?', [bookUrls[i]]);
      try {
        if (rs.goToFirstRow()) {
          out.set(bookUrls[i], n(rs, colIndex(rs), 'group'));
        }
      } finally {
        rs.close();
      }
    }
    return out;
  }

  /** 每个分组有多少本书（一本书可属多组，按位拆开分别计数） */
  async bookCounts(): Promise<Map<number, number>> {
    const rs = await this.store.querySql(
      'select `group` as g, count(*) as c from books where `group` != 0 group by `group`', []);
    const out: Map<number, number> = new Map<number, number>();
    try {
      const idx: Map<string, number> = colIndex(rs);
      while (rs.goToNextRow()) {
        const mask: number = n(rs, idx, 'g');
        const c: number = n(rs, idx, 'c');
        let bit: number = 1;
        while (bit > 0 && bit <= 0x40000000) {
          if ((mask & bit) !== 0) {
            const prev: number | undefined = out.get(bit);
            out.set(bit, (prev === undefined ? 0 : prev) + c);
          }
          bit = bit * 2;
        }
      }
    } finally {
      rs.close();
    }
    return out;
  }
}

/* ══════════════════════════ 自动分组 ══════════════════════════ */

/** 自动分组结果（给 UI 报数用） */
export class AutoGroupResult {
  /** 新建的分组数 */
  createdGroups: number = 0;
  /** 掩码发生变化的书数 */
  updatedBooks: number = 0;
  /** 参与的规则数（非法正则/空分组名已被过滤） */
  ruleCount: number = 0;
}

/** 自动分组要用到的最小书信息 */
class BookTagRow {
  bookUrl: string = '';
  kind: string = '';
  customTag: string = '';
  group: number = 0;
}

/**
 * 按「标签分组规则」给书打组掩码。
 *
 * 只增不减：命中规则的书会**追加**对应分组位，用户手动归的组不受影响。
 * 规则里写的分组名不存在时自动建组（与上游 applyTagGroupRules 一致）。
 */
export class AutoGroupService {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  async apply(): Promise<AutoGroupResult> {
    const result: AutoGroupResult = new AutoGroupResult();
    const tagDao: TagGroupRuleDao = new TagGroupRuleDao(this.store);
    const rules: TagGroupRule[] = await tagDao.all();
    if (rules.length === 0) {
      return result;
    }
    const groupDao: BookGroupDao = new BookGroupDao(this.store);
    const groups: BookGroup[] = await groupDao.all();
    const byName: Map<string, number> = new Map<string, number>();
    const usedIds: number[] = [];
    for (let i = 0; i < groups.length; i++) {
      byName.set(groups[i].groupName, groups[i].groupId);
      usedIds.push(groups[i].groupId);
    }

    // ① 规则里的分组名 → 位值（没有就建）
    const compiled: CompiledTagRule[] = [];
    for (let i = 0; i < rules.length; i++) {
      const rule: TagGroupRule = rules[i];
      const name: string = rule.groupName.trim();
      const pattern: string = rule.pattern;
      if (name.length === 0 || pattern.length === 0) {
        continue;
      }
      let bit: number | undefined = byName.get(name);
      if (bit === undefined) {
        const newBit: number = unusedGroupBit(usedIds);
        await groupDao.insert(name, newBit);
        usedIds.push(newBit);
        byName.set(name, newBit);
        bit = newBit;
        result.createdGroups++;
      }
      compiled.push(new CompiledTagRule(name, bit, pattern));
    }
    result.ruleCount = compiled.length;
    if (compiled.length === 0) {
      return result;
    }

    // ② 逐书算新掩码（只增不减）
    const books: BookTagRow[] = await this.loadBooks();
    for (let i = 0; i < books.length; i++) {
      const book: BookTagRow = books[i];
      const tags: string[] = splitTags(book.kind, book.customTag);
      if (tags.length === 0) {
        continue;
      }
      const next: number = autoGroupMaskFor(book.group, tags, compiled);
      if (next === book.group) {
        continue;
      }
      await this.store.executeSql(
        'update books set `group` = ? where bookUrl = ?', [next, book.bookUrl]);
      result.updatedBooks++;
    }
    return result;
  }

  /** 只取自动分组需要的四列，避免整表 select * 拉全字段 */
  private async loadBooks(): Promise<BookTagRow[]> {
    const rs = await this.store.querySql(
      'select bookUrl, kind, customTag, `group` from books', []);
    const out: BookTagRow[] = [];
    try {
      const idx: Map<string, number> = colIndex(rs);
      while (rs.goToNextRow()) {
        const row: BookTagRow = new BookTagRow();
        row.bookUrl = s(rs, idx, 'bookUrl');
        row.kind = s(rs, idx, 'kind');
        row.customTag = s(rs, idx, 'customTag');
        row.group = n(rs, idx, 'group');
        out.push(row);
      }
    } finally {
      rs.close();
    }
    return out;
  }
}
