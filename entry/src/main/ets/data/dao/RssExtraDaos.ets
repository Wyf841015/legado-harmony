/**
 * 订阅相关两张附属表的 DAO：收藏（rssStars）与规则订阅（ruleSubs）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   · data/dao/RssStarDao.kt  → RssStarDao（路由 MainRouteRssFavorites「订阅 → 收藏」）
 *   · data/dao/RuleSubDao.kt  → RuleSubDao（路由 MainRouteRuleSub「订阅 → 规则」）
 *
 * 表名用 Schema 的 TABLE_RSS_STAR / TABLE_RULE_SUB 常量（本工程表名有两种风格，
 * 一律以常量为准，不按类名猜）。
 *
 * 联合主键提醒：rssStars 主键是 (origin, link)，所以删除/更新必须两个键一起用。
 *
 * 约定与其它 DAO 一致：只发 SQL，不持有事务。
 */
import { relationalStore } from '@kit.ArkData';
import { RssStar } from '../../core/RssStar';
import { RuleSub } from '../../core/RuleSub';
import { TABLE_RSS_STAR, TABLE_RULE_SUB } from '../db/Schema';

function buildColumnIndex(rs: relationalStore.ResultSet): Map<string, number> {
  const names: Array<string> = rs.getColumnNames();
  const index = new Map<string, number>();
  for (let i = 0; i < names.length; i++) {
    index.set(names[i], i);
  }
  return index;
}

function readStr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): string {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return '';
  }
  return rs.getString(i);
}

function readNum(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string): number {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return 0;
  }
  return rs.getLong(i);
}

function readBoolOr(rs: relationalStore.ResultSet, idx: Map<string, number>, name: string, def: boolean): boolean {
  const i = idx.get(name);
  if (i === undefined || rs.isColumnNull(i)) {
    return def;
  }
  return rs.getLong(i) !== 0;
}

function boolValue(v: boolean): number {
  return v ? 1 : 0;
}

// ═══════════════════════════ 收藏（rssStars） ═══════════════════════════

/** rssStars 全列（顺序即绑定顺序；主键是 origin + link） */
const STAR_COLUMNS: string[] = [
  'origin', 'sort', 'title', 'starTime', 'link', 'pubDate', 'description',
  'content', 'image', 'group', 'variable', 'type', 'durPos'
];

export class RssStarDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private async selectList(sql: string, args: Array<relationalStore.ValueType>): Promise<RssStar[]> {
    const rs = await this.store.querySql(sql, args);
    const out: RssStar[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        const s = new RssStar();
        s.origin = readStr(rs, idx, 'origin');
        s.link = readStr(rs, idx, 'link');
        s.sort = readStr(rs, idx, 'sort');
        s.title = readStr(rs, idx, 'title');
        s.starTime = readNum(rs, idx, 'starTime');
        s.pubDate = readStr(rs, idx, 'pubDate');
        s.description = readStr(rs, idx, 'description');
        s.content = readStr(rs, idx, 'content');
        s.image = readStr(rs, idx, 'image');
        s.group = readStr(rs, idx, 'group');
        s.type = readNum(rs, idx, 'type');
        s.durPos = readNum(rs, idx, 'durPos');
        out.push(s);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 全部收藏，按收藏时间倒序 */
  async all(): Promise<RssStar[]> {
    return await this.selectList(
      `select * from ${TABLE_RSS_STAR} order by starTime desc`, []);
  }

  /** 只取收藏的主键，给文章列表页判断收藏态用（不加载 content 大字段） */
  async allKeys(): Promise<RssStar[]> {
    return await this.selectList(
      `select origin, link from ${TABLE_RSS_STAR}`, []);
  }

  /** 关键字搜索（标题 / 来源 / 描述） */
  async search(keyword: string): Promise<RssStar[]> {
    if (keyword.length === 0) {
      return await this.all();
    }
    const like: string = `%${keyword}%`;
    return await this.selectList(
      `select * from ${TABLE_RSS_STAR} where title like ? or origin like ? or description like ? ` +
      `order by starTime desc`, [like, like, like]);
  }

  /** 分组清单 */
  async groupNames(): Promise<string[]> {
    const rs = await this.store.querySql(
      `select distinct \`group\` from ${TABLE_RSS_STAR} where \`group\` is not null and \`group\` != '' ` +
      `order by \`group\` asc`, []);
    const out: string[] = [];
    try {
      while (rs.goToNextRow()) {
        if (!rs.isColumnNull(0)) {
          out.push(rs.getString(0));
        }
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_RSS_STAR}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  async insert(...stars: RssStar[]): Promise<void> {
    for (let i = 0; i < stars.length; i++) {
      const s = stars[i];
      await this.store.executeSql(
        `insert or replace into ${TABLE_RSS_STAR}(${STAR_COLUMNS.join(', ')}) ` +
        `values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        [s.origin, s.sort, s.title, s.starTime, s.link, s.pubDate, s.description,
          s.content, s.image, s.group, '', s.type, s.durPos]);
    }
  }

  /**
   * 修改一条收藏的分组（上游 RssFavoriteRepository 的 changeGroup）。
   * group 传空串 = 清掉分组，回到「全部」。
   */
  async setGroup(origin: string, link: string, group: string): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_RSS_STAR} set \`group\` = ? where origin = ? and link = ?`,
      [group, origin, link]);
  }

  /** 批量给一组收藏加/去掉一个分组（上游 addGroup / removeGroup） */
  async setGroupFor(stars: RssStar[], group: string, add: boolean): Promise<void> {
    for (let i = 0; i < stars.length; i++) {
      const s: RssStar = stars[i];
      let next: string = group;
      if (add) {
        // 已在该组就跳过，避免重复写入
        const parts: string[] = RssStarDao.splitGroups(s.group);
        if (parts.indexOf(group) >= 0) {
          continue;
        }
        next = parts.length === 0 ? group : `${s.group},${group}`;
      } else {
        const parts: string[] = RssStarDao.splitGroups(s.group);
        const kept: string[] = parts.filter((g: string): boolean => g !== group);
        next = kept.join(',');
      }
      await this.setGroup(s.origin, s.link, next);
    }
  }

  /** 分组串拆分（上游 RssStar.splitGroupNames） */
  static splitGroups(value: string): string[] {
    if (value.length === 0) {
      return [];
    }
    return value.split(/[,;，；]/)
      .map((g: string): string => g.trim())
      .filter((g: string): boolean => g.length > 0);
  }

  /** 按联合主键删除一条 */
  async deleteOne(origin: string, link: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_RSS_STAR} where origin = ? and link = ?`, [origin, link]);
  }

  /** 删除某个订阅源下的全部收藏（删源时一并清理，避免收藏夹残留孤儿） */
  async deleteByOrigin(origin: string): Promise<void> {
    await this.store.executeSql(
      `delete from ${TABLE_RSS_STAR} where origin = ?`, [origin]);
  }

  async clear(): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_RSS_STAR}`, []);
  }
}

// ═══════════════════════════ 规则订阅（ruleSubs） ═══════════════════════════

/** ruleSubs 全列（第 0 项是主键 id） */
const RULE_SUB_COLUMNS: string[] = [
  'id', 'name', 'url', 'type', 'customOrder', 'autoUpdate', 'update'
];

export class RuleSubDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private async selectList(sql: string, args: Array<relationalStore.ValueType>): Promise<RuleSub[]> {
    const rs = await this.store.querySql(sql, args);
    const out: RuleSub[] = [];
    try {
      const idx = buildColumnIndex(rs);
      while (rs.goToNextRow()) {
        const r = new RuleSub();
        r.id = readNum(rs, idx, 'id');
        r.name = readStr(rs, idx, 'name');
        r.url = readStr(rs, idx, 'url');
        r.type = readNum(rs, idx, 'type');
        r.customOrder = readNum(rs, idx, 'customOrder');
        r.autoUpdate = readBoolOr(rs, idx, 'autoUpdate', true);
        r.update = readNum(rs, idx, 'update');
        out.push(r);
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 全部规则订阅（customOrder 升序 → 名称） */
  async all(): Promise<RuleSub[]> {
    return await this.selectList(
      `select * from ${TABLE_RULE_SUB} order by customOrder asc, name asc`, []);
  }

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(*) from ${TABLE_RULE_SUB}`, []);
    try {
      if (!rs.goToFirstRow() || rs.isColumnNull(0)) {
        return 0;
      }
      return rs.getLong(0);
    } finally {
      rs.close();
    }
  }

  /** id=0 交自增 */
  async insert(...subs: RuleSub[]): Promise<void> {
    for (let i = 0; i < subs.length; i++) {
      const r = subs[i];
      if (r.id === 0) {
        await this.store.executeSql(
          `insert into ${TABLE_RULE_SUB}(name, url, type, customOrder, autoUpdate, update) ` +
          `values(?, ?, ?, ?, ?, ?)`,
          [r.name, r.url, r.type, r.customOrder, boolValue(r.autoUpdate), r.update]);
      } else {
        await this.store.executeSql(
          `insert or replace into ${TABLE_RULE_SUB}(${RULE_SUB_COLUMNS.join(', ')}) values(?, ?, ?, ?, ?, ?, ?)`,
          [r.id, r.name, r.url, r.type, r.customOrder, boolValue(r.autoUpdate), r.update]);
      }
    }
  }

  async update(...subs: RuleSub[]): Promise<void> {
    for (let i = 0; i < subs.length; i++) {
      const r = subs[i];
      await this.store.executeSql(
        `update ${TABLE_RULE_SUB} set name = ?, url = ?, type = ?, customOrder = ?, ` +
        `autoUpdate = ?, \`update\` = ? where id = ?`,
        [r.name, r.url, r.type, r.customOrder, boolValue(r.autoUpdate), r.update, r.id]);
    }
  }

  async setAutoUpdate(id: number, autoUpdate: boolean): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_RULE_SUB} set autoUpdate = ? where id = ?`, [boolValue(autoUpdate), id]);
  }

  /** 记录一次更新时间（毫秒时间戳） */
  async markUpdated(id: number, at: number): Promise<void> {
    await this.store.executeSql(
      `update ${TABLE_RULE_SUB} set \`update\` = ? where id = ?`, [at, id]);
  }

  async deleteById(id: number): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_RULE_SUB} where id = ?`, [id]);
  }
}
