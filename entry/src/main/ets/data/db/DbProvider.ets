/**
 * relationalStore 封装 —— 建库、取库、事务
 *
 * 迁移自 legado: app/src/main/java/io/legado/app/data/AppDatabase.kt
 * （Room.databaseBuilder + dbCallback.onCreate/onOpen + companion 常量）
 *
 * 差异：
 *   · Room.databaseBuilder(...).fallbackToDestructiveMigrationFrom(...).addMigrations(...)
 *     → 自己判断 store.version：0 = 全新建库（跑 Schema.ets），落后 = 跑 Migrations，
 *       超前 = 直接报错（静默降级会把列读歪，比崩更糟）
 *   · Room 的 allowMainThreadQueries() → 这里全部 API 都是 async，天然不阻塞 UI 线程
 *   · AppDatabase.dbCallback.onOpen 里那 14 条内置分组 → Schema.SQL_SEED_DEFAULT_BOOK_GROUPS
 *     （INSERT OR IGNORE，重复跑无副作用）
 *   · Room 的 @Transaction 注解 → inTransaction(work) 显式包一层
 *
 * 用法：
 *   await DbProvider.init(getContext(this));       // Ability onCreate 跑一次
 *   const store = DbProvider.getStore();           // 之后任何地方直接取
 *   await DbProvider.execute('update `books` set ...');
 *   const rs = await DbProvider.querySql('select * from `books` limit 10');
 *   await DbProvider.inTransaction(async (tx) => {  // 事务：抛错自动回滚
 *     await tx.execute('...');
 *   });
 *
 * 表名常量、建表 DDL 全部在 Schema.ets（零依赖），这里 `export * from './Schema'`
 * 转出去，DAO 层从 DbProvider 或 Schema 任一入口 import 都行。
 */

import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { DbMigration, MIGRATIONS, MIGRATIONS_LATEST_VERSION, MigrationResult, MigrationRunner } from './Migrations';
import * as Schema from './Schema';

// 表名常量 / 建表语句 / 种子数据一并转出，DAO 层不用同时 import 两个文件
export * from './Schema';

/** 数据库文件名（= Schema.DB_NAME，与 legado AppDatabase.DATABASE_NAME 一致） */
export const DB_NAME: string = Schema.DB_NAME;

/**
 * 当前工程期望的数据库版本。
 * 由 Migrations.ets 的迁移列表算出来（现在是 1 = 基线），不要手改。
 */
export const DB_VERSION: number = MIGRATIONS_LATEST_VERSION;

/**
 * 全局唯一 RdbStore 门面。
 * 全部成员静态，调用方不需要 new，也不该自己再 relationalStore.getRdbStore
 * —— 同一个库文件在一个进程里重复 open 会互相干扰（WAL 锁、版本管理）。
 */
export class DbProvider {

  private static store: relationalStore.RdbStore | null = null;
  /** 并发 init 时复用同一个打开流程，避免同时建库 */
  private static opening: Promise<relationalStore.RdbStore> | null = null;

  // ────────────────────────── 初始化 ──────────────────────────

  /**
   * 打开（首次则创建）数据库。幂等：重复调用直接返回已有实例。
   * 必须在任何 getStore() 之前执行一次（推荐 AbilityStage / Ability 的 onCreate）。
   */
  static async init(context: common.Context): Promise<relationalStore.RdbStore> {
    const cached: relationalStore.RdbStore | null = DbProvider.store;
    if (cached !== null) {
      return cached;
    }
    const inflight: Promise<relationalStore.RdbStore> | null = DbProvider.opening;
    if (inflight !== null) {
      return inflight;
    }
    const task: Promise<relationalStore.RdbStore> = DbProvider.open(context);
    DbProvider.opening = task;
    try {
      const store: relationalStore.RdbStore = await task;
      DbProvider.store = store;
      return store;
    } finally {
      DbProvider.opening = null;
    }
  }

  /** 真正打开库 + 对齐版本号 */
  private static async open(context: common.Context): Promise<relationalStore.RdbStore> {
    const config: relationalStore.StoreConfig = {
      name: Schema.DB_NAME,
      // 全部是本地单机数据，不做分布式/端云同步，S1 足够
      securityLevel: relationalStore.SecurityLevel.S1
    };
    const store: relationalStore.RdbStore = await relationalStore.getRdbStore(context, config);
    const current: number = store.version;
    if (current === 0) {
      await DbProvider.createSchema(store);
      console.info(`[DbProvider] 新建数据库 ${Schema.DB_NAME}，schema 版本 v${DB_VERSION}`);
    } else if (current < DB_VERSION) {
      const r: MigrationResult = await MigrationRunner.migrate(store, current, DB_VERSION);
      console.info(`[DbProvider] 迁移 v${r.fromVersion} -> v${r.toVersion}，执行 ${r.applied.length} 条`);
    } else if (current > DB_VERSION) {
      throw new Error(`DB_DOWNGRADE: 库版本 v${current} 高于应用支持版本 v${DB_VERSION}，`
        + '拒绝打开 —— 装回新版，或清数据（DbProvider.resetDatabase）');
    }
    // 每次开库都过一遍（幂等，没有 % 的书名会被直接跳过）。
    // 不能放进 createSchema —— 那只在全新建库时跑，老用户永远修不到。
    await DbProvider.fixEncodedBookNames(store);
    return store;
  }

  /** 全新建库：建表 → 建索引 → 建视图 → 灌内置分组 → 写版本号 */
  private static async createSchema(store: relationalStore.RdbStore): Promise<void> {
    for (const sql of Schema.ALL_CREATE_TABLE_SQL) {
      await store.executeSql(sql);
    }
    for (const sql of Schema.ALL_CREATE_INDEX_SQL) {
      await store.executeSql(sql);
    }
    for (const sql of Schema.ALL_CREATE_VIEW_SQL) {
      await store.executeSql(sql);
    }
    for (const sql of Schema.SQL_SEED_DEFAULT_BOOK_GROUPS) {
      await store.executeSql(sql);
    }
    store.version = DB_VERSION;
  }

  /** 是否已经 init 过 */
  static isInitialized(): boolean {
    return DbProvider.store !== null;
  }

  /**
   * 取库。没初始化直接抛错 —— 不要在这里偷懒自动 init：
   * 拿不到 Context 的调用点多在工具类里，偷偷失败比显式报错更难查。
   */
  static getStore(): relationalStore.RdbStore {
    const store: relationalStore.RdbStore | null = DbProvider.store;
    if (store === null) {
      throw new Error('DB_NOT_INITIALIZED: 先 await DbProvider.init(context)');
    }
    return store;
  }

  /** 等 init 跑完再取库（仓储层并发初期用得到） */
  /** 把历史上被百分号编码的书名解码回来（幂等） */
  private static async fixEncodedBookNames(store: relationalStore.RdbStore): Promise<void> {
    try {
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('books');
      const cols: Array<string> = ['bookUrl', 'name'];
      const rs: relationalStore.ResultSet = await store.query(pred, cols);
      const fixes: Array<string[]> = [];
      while (rs.goToNextRow()) {
        const url: string = rs.getString(rs.getColumnIndex('bookUrl'));
        const name: string = rs.getString(rs.getColumnIndex('name'));
        if (name.indexOf('%') < 0) {
          continue;
        }
        let decoded: string = name;
        try {
          decoded = decodeURIComponent(name);
        } catch (e) {
          continue;
        }
        if (decoded !== name && decoded.length > 0) {
          fixes.push([url, decoded]);
        }
      }
      rs.close();
      for (const pair of fixes) {
        const upd: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('books');
        upd.equalTo('bookUrl', pair[0]);
        const values: relationalStore.ValuesBucket = { 'name': pair[1] };
        await store.update(values, upd);
        console.info('[DB] 书名解码: ' + pair[0].substring(pair[0].length - 24) + ' -> ' + pair[1]);
      }
    } catch (raw) {
      console.warn('[DB] 书名解码失败（忽略）: ' + `${raw}`);
    }
  }

  static async awaitStore(): Promise<relationalStore.RdbStore> {
    const inflight: Promise<relationalStore.RdbStore> | null = DbProvider.opening;
    if (inflight !== null) {
      return inflight;
    }
    return DbProvider.getStore();
  }

  /** 当前库里的 schema 版本 */
  static getVersion(): number {
    return DbProvider.getStore().version;
  }

  // ────────────────────────── 语句执行 ──────────────────────────

  /**
   * 执行一条 SQL（DDL / INSERT / UPDATE / DELETE 都走这里）。
   * 一条语句一次调用 —— relationalStore 的 executeSql 不接受分号分隔的多条语句。
   */
  static async execute(sql: string, args?: Array<relationalStore.ValueType>): Promise<void> {
    await DbProvider.getStore().executeSql(sql, args);
  }

  /** 批量执行，按给定顺序；用不上事务的脚本（建表、种子数据）走这个 */
  static async executeAll(statements: string[]): Promise<void> {
    for (const sql of statements) {
      await DbProvider.getStore().executeSql(sql);
    }
  }

  /**
   * 查询，返回 ResultSet —— 调用方负责 rs.close()。
   * 大表用 queryByStepSql：API 26 的 queryByStep 不预先统计总行数，
   * 几万行的 chapters 不要用 querySql（Room 那边等价于 count(*) 后再游标遍历）。
   */
  static async querySql(sql: string,
    args?: Array<relationalStore.ValueType>): Promise<relationalStore.ResultSet> {
    return DbProvider.getStore().querySql(sql, args);
  }

  /** 逐行遍历的大结果集查询（API 26 queryByStep，不算总行数） */
  static async queryByStepSql(sql: string,
    args?: Array<relationalStore.ValueType>): Promise<relationalStore.ResultSet> {
    return DbProvider.getStore().queryByStep(sql, args);
  }

  /** 取第一行第一列的数字，常用于 count(*) —— 没数据返回 0 */
  static async queryNumber(sql: string, args?: Array<relationalStore.ValueType>): Promise<number> {
    const rs: relationalStore.ResultSet = await DbProvider.getStore().querySql(sql, args);
    try {
      if (!rs.goToFirstRow()) {
        return 0;
      }
      return rs.getDouble(0);
    } finally {
      rs.close();
    }
  }

  /** 取第一行第一列的字符串，没数据返回 '' */
  static async queryString(sql: string, args?: Array<relationalStore.ValueType>): Promise<string> {
    const rs: relationalStore.ResultSet = await DbProvider.getStore().querySql(sql, args);
    try {
      if (!rs.goToFirstRow()) {
        return '';
      }
      return rs.getString(0);
    } finally {
      rs.close();
    }
  }

  // ────────────────────────── 事务 ──────────────────────────

  /**
   * 开一个显式事务。IMMEDIATE：创建即开始写事务，
   * 避免 DEFERRED 那种「读着读着升级成写锁」导致的 SQLITE_BUSY。
   */
  static async beginTransaction(): Promise<relationalStore.Transaction> {
    const options: relationalStore.TransactionOptions = {
      transactionType: relationalStore.TransactionType.IMMEDIATE
    };
    return DbProvider.getStore().createTransaction(options);
  }

  /**
   * 事务包装：work 正常返回则提交，抛错则回滚并把原错误抛出去。
   *
   * 注意：relationalStore 的 Transaction 只对「用同一个事务对象执行」的语句生效，
   * 事务里必须用 tx.execute / tx.insert / tx.querySql，不能退回 DbProvider.execute
   * （那走的是连接本身，不在事务里）。
   * 另：事务对象在 commit/rollback 之后即失效，不要往外传。
   */
  static async inTransaction<T>(work: (tx: relationalStore.Transaction) => Promise<T>): Promise<T> {
    const tx: relationalStore.Transaction = await DbProvider.beginTransaction();
    let result: T;
    try {
      result = await work(tx);
    } catch (raw) {
      const err = raw as BusinessError;
      try {
        await tx.rollback();
      } catch (rbRaw) {
        const rbErr = rbRaw as BusinessError;
        console.error(`[DbProvider] 回滚失败 code=${rbErr.code} ${rbErr.message}`);
      }
      console.error(`[DbProvider] 事务执行失败已回滚 code=${err.code} ${err.message}`);
      throw new Error(`[DbProvider] 事务执行失败 code=${err.code} ${err.message}`);
    }
    await tx.commit();
    return result;
  }

  /** 事务版批量执行：一串 SQL 要么全成功要么全不生效 */
  static async executeAllInTransaction(statements: string[]): Promise<void> {
    await DbProvider.inTransaction(async (tx: relationalStore.Transaction): Promise<void> => {
      for (const sql of statements) {
        await tx.execute(sql);
      }
    });
  }

  // ────────────────────────── 维护 ──────────────────────────

  /**
   * 删掉全部表/视图再按最新 DDL 重建。
   * 只有「用户主动清空数据」「测试用例」两种场景该调，业务代码不要碰。
   */
  static async resetDatabase(): Promise<void> {
    const store: relationalStore.RdbStore = DbProvider.getStore();
    for (const sql of Schema.ALL_DROP_SQL) {
      await store.executeSql(sql);
    }
    store.version = 0;
    await DbProvider.createSchema(store);
  }

  /** 关闭库。主要用于测试与「退出登录清数据」这类需要释放文件句柄的场景 */
  static async close(): Promise<void> {
    const store: relationalStore.RdbStore | null = DbProvider.store;
    DbProvider.store = null;
    DbProvider.opening = null;
    if (store !== null) {
      await store.close();
    }
  }
}

/** 当前定义的迁移条数（诊断用：库里版本落后又没有迁移时先看它） */
export const MIGRATION_COUNT: number = MIGRATIONS.length;

/** 具名再导出一次 DbMigration，方便仓储层写自己的迁移工具 */
export type { DbMigration };
