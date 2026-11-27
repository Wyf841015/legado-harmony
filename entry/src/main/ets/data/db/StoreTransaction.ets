/**
 * 连接级事务守卫 —— 消除「仓储层 + DAO 层」双重 beginTransaction。
 *
 * 背景（2026-11-27 全面审查 P0-1）：
 *   BookRepository.addBook 调 runInTransaction() 开事务后，内部 bookDao.insert()
 *   又调 inTransaction() 对**同一个 RdbStore** 再开一次事务。SQLite 不支持嵌套 BEGIN：
 *   内层要么直接报错，要么内层 commit() 提前结束外层事务，导致 book + chapters
 *   的多表写入失去原子性，外层 rollBack() 也撤不回已经提交的写入。
 *   4 个仓储 + 2 个 DAO 都有这个结构。
 *
 * 修法：所有层统一走本守卫。模块级深度计数保证
 *   · 外层（depth 0→1）：真正 beginTransaction / commit / rollBack；
 *   · 内层（depth>0，嵌套）：直接执行 work，不开新事务，异常上抛由外层回滚。
 *
 * 取舍（诚实说明）：SQLite 单连接本就不支持并发事务。两个独立调用在 await 间隙
 *   交错时，后者会共用前者的事务（原子性仍在，但一次失败会连带回滚另一批写入）。
 *   本地阅读器写操作低频且串行，这个取舍远优于「嵌套 BEGIN 报错/提前提交」。
 *   真并发隔离需要 createTransaction() 的独立 Transaction 对象并全程用 tx.execute，
 *   那是更大的改造，留给后续。
 *
 * 迁移来源：无（本工程新增的基础设施，非 legado 上游代码）。
 */
import { relationalStore } from '@kit.ArkData';

/** 当前是否已有外层事务（模块级、同步判断；不与 Promise 链绑定，嵌套才不会被排到队尾） */
let txDepth: number = 0;

/**
 * 在 store 上执行一段事务性工作。可安全嵌套：内层不会二次 beginTransaction。
 * @param store 同一个 RdbStore 实例（仓储与它构造的 DAO 共享）
 * @param work  事务内的写操作；抛错则整体回滚
 */
export async function runStoreTransaction(
  store: relationalStore.RdbStore,
  work: () => Promise<void>
): Promise<void> {
  if (txDepth > 0) {
    // 已在调用方的事务里：只执行，不开/不提交事务，异常交给外层统一回滚
    txDepth++;
    try {
      await work();
    } finally {
      txDepth--;
    }
    return;
  }
  txDepth = 1;
  store.beginTransaction();
  try {
    await work();
    store.commit();
  } catch (raw) {
    try {
      store.rollBack();
    } catch (rb) {
      console.error('[StoreTransaction] 回滚失败: ' + String(rb));
    }
    throw raw as Error;
  } finally {
    txDepth = 0;
  }
}
