/**
 * 服务器（WebDAV 连接配置）DAO。
 *
 * 上游对应（GPL-3.0，legado）：data/dao/ServerDao.kt + data/entities/Server.kt
 *   observeAll / all（order by sortNumber）/ get(id) / insert / update / delete
 *
 * ⚠ 本工程的一条硬约束：**WebDAV 密码不落盘**。
 *   · `stripServerSecret()` 在写库前把 config JSON 里的 password 清空
 *   · 读出来的一定没有密码，页面仍要用户当场输入
 *   · 这样 servers 表可以放心做「多套连接配置切换」而不会存明文凭据
 *   上游是把 password 存进 servers.config 的；这里刻意偏离，理由是可安全审计性。
 */
import { relationalStore } from '@kit.ArkData';
import { Server, ServerWebDavConfig, SERVER_TYPE_WEBDAV } from '../../core/Server';
import { TABLE_SERVER } from '../db/Schema';

/** 写库前剥掉密码（返回新的 JSON 文本，不修改入参对象） */
export function stripServerSecret(configJson: string): string {
  if (configJson.trim().length === 0) {
    return '';
  }
  try {
    const parsed: ESObject = JSON.parse(configJson) as ESObject;
    if (parsed === null || parsed === undefined) {
      return '';
    }
    const obj = parsed as Record<string, ESObject>;
    const out: Record<string, ESObject> = {};
    const keys: string[] = Object.keys(obj);
    for (let i = 0; i < keys.length; i++) {
      const k: string = keys[i];
      if (k === 'password') {
        continue;
      }
      out[k] = obj[k];
    }
    return JSON.stringify(out);
  } catch (e) {
    // 脏 JSON 不原样入库：宁可当「未配置」，也不要把可能含密码的原文写进去
    return '';
  }
}

/** 库里这条配置是否含明文密码（自查用；正常应为 false） */
export function hasStoredSecret(configJson: string): boolean {
  if (configJson.trim().length === 0) {
    return false;
  }
  try {
    const parsed: ESObject = JSON.parse(configJson) as ESObject;
    if (parsed === null || parsed === undefined) {
      return false;
    }
    const obj = parsed as Record<string, ESObject>;
    const pw: ESObject = obj['password'];
    return typeof pw === 'string' && (pw as string).length > 0;
  } catch (e) {
    return false;
  }
}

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

export class ServerDao {
  private store: relationalStore.RdbStore;

  constructor(store: relationalStore.RdbStore) {
    this.store = store;
  }

  private mapRow(rs: relationalStore.ResultSet, idx: Map<string, number>): Server {
    const server: Server = new Server();
    server.id = n(rs, idx, 'id');
    server.name = s(rs, idx, 'name');
    const t: string = s(rs, idx, 'type');
    server.type = t.length > 0 ? t : SERVER_TYPE_WEBDAV;
    server.config = s(rs, idx, 'config');
    server.sortNumber = n(rs, idx, 'sortNumber');
    return server;
  }

  /** 全部服务器（按 sortNumber，相同时按 id 保证顺序稳定） */
  async all(): Promise<Server[]> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_SERVER} order by sortNumber, id`);
    const out: Server[] = [];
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

  async get(id: number): Promise<Server | null> {
    const rs = await this.store.querySql(
      `select * from ${TABLE_SERVER} where id = ?`, [id]);
    try {
      if (!rs.goToFirstRow()) {
        return null;
      }
      return this.mapRow(rs, colIndex(rs));
    } finally {
      rs.close();
    }
  }

  /** 新增/覆盖。**写库前一定会剥掉密码** */
  async upsert(server: Server): Promise<void> {
    if (server.id === 0) {
      server.ensureId(Date.now());
    }
    const safeConfig: string = stripServerSecret(server.config);
    await this.store.executeSql(
      `insert or replace into ${TABLE_SERVER} `
        + '(id, name, type, config, sortNumber) values (?, ?, ?, ?, ?)',
      [server.id, server.name, server.type, safeConfig, server.sortNumber]);
  }

  /**
   * 便捷方法：按 WebDAV 配置存一条。
   * 密码不写入（stripServerSecret 统一处理），页面下次要用户重填。
   */
  async saveWebDav(name: string, cfg: ServerWebDavConfig, sortNumber: number = 0): Promise<number> {
    const server: Server = new Server();
    server.ensureId(Date.now());
    server.name = name;
    server.type = SERVER_TYPE_WEBDAV;
    server.setWebDavConfig(cfg);
    server.sortNumber = sortNumber;
    await this.upsert(server);
    return server.id;
  }

  async delete(id: number): Promise<void> {
    await this.store.executeSql(`delete from ${TABLE_SERVER} where id = ?`, [id]);
  }

  async count(): Promise<number> {
    const rs = await this.store.querySql(`select count(1) as c from ${TABLE_SERVER}`);
    try {
      if (!rs.goToFirstRow()) {
        return 0;
      }
      return n(rs, colIndex(rs), 'c');
    } finally {
      rs.close();
    }
  }

  /** 下一个排序号（max + 1，空表为 0） */
  async nextSortNumber(): Promise<number> {
    const rs = await this.store.querySql(
      `select coalesce(max(sortNumber), -1) as m from ${TABLE_SERVER}`);
    try {
      if (!rs.goToFirstRow()) {
        return 0;
      }
      const m: number = n(rs, colIndex(rs), 'm');
      return m + 1;
    } finally {
      rs.close();
    }
  }
}

/** 服务器在 UI 上的显示名（未命名时用地址兜底，避免列表里全是空白项） */
export function serverLabelOf(server: Server): string {
  if (server.name.trim().length > 0) {
    return server.name;
  }
  const cfg: ServerWebDavConfig | null = server.getWebDavConfig();
  if (cfg !== null && cfg.url.length > 0) {
    return cfg.url;
  }
  return '未命名服务器';
}
