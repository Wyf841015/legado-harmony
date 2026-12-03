/**
 * 分组管理逻辑（书架 → 分组管理页）。纯 relationalStore 读写，不放 UI 逻辑。
 * 上游：BookGroup.kt / BookshelfOverlay.GroupManageSheet（GPL-3.0）。
 *
 * 约定：groupId < 0 是内置虚拟分组（只读）；自定义分组 groupId >= 1，
 * 新建时取现有最大值 + 1。删除分组只删 book_groups 行，不删书籍。
 *
 * ⚠️ 全部用 executeSql/querySql 原生 SQL（工程标准，见 SmallRuleDaos）：
 * `order` 是 SQL 保留字，必须带反引号；ValuesBucket/RdbPredicates 方式会
 * 「SQLite: Generic error: Insert failed」（真机实测新建分组失败）。
 */
import { relationalStore } from '@kit.ArkData';
import { TABLE_BOOK_GROUP } from '../data/db/Schema';

/** 页面展示用分组行 */
export class GroupRow {
  groupId: number = 0;
  groupName: string = '';
  order: number = 0;
  isBuiltIn: boolean = false;
  isPrivate: boolean = false;

  constructor(groupId: number, groupName: string, order: number, isBuiltIn: boolean,
    isPrivate: boolean = false) {
    this.groupId = groupId;
    this.groupName = groupName;
    this.order = order;
    this.isBuiltIn = isBuiltIn;
    this.isPrivate = isPrivate;
  }
}

export class GroupManager {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private static reasonOf(raw: ESObject): string {
    if (raw !== null && raw !== undefined && raw.message !== undefined) {
      return String(raw.message);
    }
    return String(raw);
  }

  /** 列出全部分组，内置在前（按 order），自定义在后 */
  async list(): Promise<GroupRow[]> {
    // 用 CASE 把内置（groupId<0）排前面，再按 order；反引号包 order
    const sql: string = `select groupId, groupName, \`order\` from ${TABLE_BOOK_GROUP} ` +
      `order by case when groupId < 0 then 0 else 1 end, \`order\` asc`;
    const cursor: relationalStore.ResultSet = await this.store.querySql(sql, []);
    const out: GroupRow[] = [];
    try {
      while (cursor.goToNextRow()) {
        const id: number = cursor.getLong(cursor.getColumnIndex('groupId'));
        const name: string = cursor.getString(cursor.getColumnIndex('groupName'));
        const orderIdx: number = cursor.getColumnIndex('order');
        const order: number = orderIdx >= 0 ? cursor.getLong(orderIdx) : 0;
        out.push(new GroupRow(id, name, order, id < 0));
      }
    } finally {
      cursor.close();
    }
    // 私密标记单独查：老库若没有 isPrivate 列也不影响上面的分组列表
    const flags: Map<number, boolean> = await this.readPrivateFlags();
    for (const row of out) {
      row.isPrivate = flags.get(row.groupId) === true;
    }
    return out;
  }

  /** 读各分组的私密标记。任何异常都降级为「全部公开」，绝不阻断分组列表 */
  private async readPrivateFlags(): Promise<Map<number, boolean>> {
    const flags: Map<number, boolean> = new Map<number, boolean>();
    let cursor: relationalStore.ResultSet | null = null;
    try {
      cursor = await this.store.querySql(
        `select groupId, isPrivate from ${TABLE_BOOK_GROUP}`, []);
      const idIdx: number = cursor.getColumnIndex('groupId');
      const privIdx: number = cursor.getColumnIndex('isPrivate');
      if (idIdx < 0 || privIdx < 0) {
        return flags;
      }
      while (cursor.goToNextRow()) {
        flags.set(cursor.getLong(idIdx), cursor.getLong(privIdx) !== 0);
      }
    } catch (e) {
      // 老库无 isPrivate 列或查询失败：保持空表，UI 按公开处理
    } finally {
      if (cursor !== null) {
        cursor.close();
      }
    }
    return flags;
  }

  /** 新建自定义分组：groupId = max(现有自定义 id) + 1 */
  async add(name: string): Promise<number> {
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      throw new Error('分组名不能为空');
    }
    const rows: GroupRow[] = await this.list();
    let maxId: number = 0;
    for (let i = 0; i < rows.length; i++) {
      if (!rows[i].isBuiltIn && rows[i].groupId > maxId) {
        maxId = rows[i].groupId;
      }
    }
    const newId: number = maxId + 1;
    // 原生 SQL + ? 占位符；所有 NOT NULL 列显式给值
    const sql: string = `insert into ${TABLE_BOOK_GROUP} ` +
      `(groupId, groupName, cover, \`order\`, enableRefresh, \`show\`, bookSort, isPrivate) ` +
      `values (?, ?, ?, ?, ?, ?, ?, ?)`;
    const args: Array<relationalStore.ValueType> =
      [newId, trimmed, '', newId, 1, 1, -1, 0];
    try {
      await this.store.executeSql(sql, args);
    } catch (e) {
      throw new Error('新建分组失败：' + GroupManager.reasonOf(e as ESObject));
    }
    return newId;
  }

  /** 重命名（仅自定义分组） */
  async rename(id: number, name: string): Promise<void> {
    if (id < 0) {
      throw new Error('内置分组不可改名');
    }
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      throw new Error('分组名不能为空');
    }
    const sql: string = `update ${TABLE_BOOK_GROUP} set groupName = ? where groupId = ?`;
    try {
      await this.store.executeSql(sql, [trimmed, id]);
    } catch (e) {
      throw new Error('重命名失败：' + GroupManager.reasonOf(e as ESObject));
    }
  }

  /** 设/取消私密（仅自定义分组）。私密分组的书在书架默认视图隐藏，需二次确认展开 */
  async setPrivate(id: number, isPrivate: boolean): Promise<void> {
    if (id < 0) {
      throw new Error('内置分组不可设为私密');
    }
    const sql: string = `update ${TABLE_BOOK_GROUP} set isPrivate = ? where groupId = ?`;
    try {
      await this.store.executeSql(sql, [isPrivate ? 1 : 0, id]);
    } catch (e) {
      throw new Error('设置私密失败：' + GroupManager.reasonOf(e as ESObject));
    }
  }

  /** 删除（仅自定义分组；书籍不动） */
  async remove(id: number): Promise<void> {
    if (id < 0) {
      throw new Error('内置分组不可删除');
    }
    const sql: string = `delete from ${TABLE_BOOK_GROUP} where groupId = ?`;
    try {
      await this.store.executeSql(sql, [id]);
    } catch (e) {
      throw new Error('删除分组失败：' + GroupManager.reasonOf(e as ESObject));
    }
  }

  /**
   * 纯函数：该行是否处于「改名」编辑态。
   *
   * ⚠️ 哨兵值必须用 0，不能用 -1：内置分组的 groupId 是负数，其中
   * 「全部」正好是 -1（Schema.ets 的内置种子数据），用 -1 当「无编辑中」
   * 会让「全部」这一行永久被判为编辑态 —— 表现为分组管理页里「全部」
   * 变成一个空输入框 + 保存按钮，名字和「内置」标签都消失，
   * 点保存还会抛「内置分组不可改名」。
   */
  static isEditingRow(editingId: number, row: GroupRow): boolean {
    return editingId > 0 && row.groupId > 0 && editingId === row.groupId;
  }

  /** 纯函数：计算下一个 groupId（供测试，不碰 DB） */
  static nextIdOf(rows: GroupRow[]): number {
    let maxId: number = 0;
    for (let i = 0; i < rows.length; i++) {
      if (!rows[i].isBuiltIn && rows[i].groupId > maxId) {
        maxId = rows[i].groupId;
      }
    }
    return maxId + 1;
  }
}
