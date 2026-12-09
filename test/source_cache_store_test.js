/**
 * SourceCacheStore 落盘与备份测试。
 *
 * 覆盖：
 *   [A] 内存语义（分源隔离、删除、纯内存模式不落盘）
 *   [B] 落盘：dirty → flushNow → AppPrefs 批量写（键带 sc: 前缀）、删除走 removeKeys
 *   [C] 载入：从 prefs 读回；prefs 空且无备份时什么也不做
 *   [D] 备份：原子写、30s 节流、force 绕过、自动恢复、损坏备份不抛错
 *
 * AppPrefs / FileUtils 都用桩，不碰真实磁盘与 preferences。
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report, stub } = U;

/* ─────────── 桩：AppPrefs（记录调用） ─────────── */
const prefsStore = new Map();     // 全量键（含前缀）→ 值
const calls = { setBatch: [], removeKeys: [], getByPrefix: [] };
stub('utils/AppPrefs.ets', {
  AppPrefs: {
    async getByPrefix(ctx, prefix) {
      calls.getByPrefix.push(prefix);
      const out = new Map();
      prefsStore.forEach((v, k) => {
        if (k.indexOf(prefix) === 0) out.set(k.substring(prefix.length), v);
      });
      return out;
    },
    async setBatch(ctx, entries) {
      // 复制真实实现的短路语义：空批不写
      if (!entries || entries.size === 0) return;
      calls.setBatch.push(entries.size);
      entries.forEach((v, k) => prefsStore.set(k, v));
    },
    async removeKeys(ctx, keys) {
      if (!keys || keys.length === 0) return;
      calls.removeKeys.push(keys.length);
      keys.forEach((k) => prefsStore.delete(k));
    },
  },
});

/* ─────────── 桩：FileUtils（虚拟磁盘） ─────────── */
const disk = new Map();
stub('utils/FileUtils.ets', {
  FileUtils: {
    isInited: () => true,
    filesDir: () => '/fake/files',
    async exist(p) { return disk.has(p); },
    async readTextAuto(p) { return disk.has(p) ? disk.get(p) : ''; },
    async writeTextAtomic(p, text) { disk.set(p, text); return true; },
  },
});

const { SourceCacheStore } = loadEts('rule/engine/SourceCacheStore.ets');
const ctx = { fake: true };

/** 清空所有状态（每个用例独立） */
function reset() {
  SourceCacheStore.clear();
  prefsStore.clear();
  disk.clear();
  calls.setBatch.length = 0;
  calls.removeKeys.length = 0;
  calls.getByPrefix.length = 0;
  // 备份节流时间戳是静态的，用例之间会互相影响 —— 用 force 备份的那些用例不受影响，
  // 需要测节流的用例自己保证「刚备份过」
}

async function main() {
  /* ─────────── [A] 内存语义 ─────────── */
  console.log('\n[A] 内存语义（未 attach：纯内存模式）');
  {
    reset();
    SourceCacheStore.put('srcA', 'k', 'v1');
    eq(SourceCacheStore.get('srcA', 'k'), 'v1', '未 attach 也能读写（纯内存）');
    eq(calls.setBatch.length, 0, '未 attach 不落盘');
    SourceCacheStore.put('srcB', 'k', 'v2');
    eq(SourceCacheStore.get('srcA', 'k'), 'v1', 'A 源的值不被 B 源覆盖');
    eq(SourceCacheStore.get('srcB', 'k'), 'v2', 'B 源独立');
    SourceCacheStore.delete('srcA', 'k');
    eq(SourceCacheStore.get('srcA', 'k'), '', '删除后读空');
    eq(SourceCacheStore.get('srcB', 'k'), 'v2', '删除不波及别的源');
  }
  {
    reset();
    eq(SourceCacheStore.fullKey('', 'k'), 'k', '空源 key 不加前缀');
    eq(SourceCacheStore.fullKey('s', 'k'), 's@k', '有源 key 加隔离前缀');
    eq(SourceCacheStore.loginHeaderKey('s'), 'loginHeader_s', '登录头键与上游字面量一致');
    eq(SourceCacheStore.loginInfoKey('s'), 'loginInfo_s', '登录信息键一致');
  }

  /* ─────────── [B] 落盘 ─────────── */
  console.log('\n[B] 落盘到 prefs');
  reset();
  SourceCacheStore.attach(ctx);
  SourceCacheStore.put('srcA', 'k', 'v1');
  eq(SourceCacheStore.dirtySize(), 1, 'put 后进待落盘队列');
  await SourceCacheStore.flushNow();
  eq(calls.setBatch.length, 1, '一次批量写（只 flush 一次）');
  eq(prefsStore.get('sc:srcA@k'), 'v1', '键带 sc: 前缀落进 prefs');
  eq(SourceCacheStore.dirtySize(), 0, '落盘后队列清空');

  SourceCacheStore.delete('srcA', 'k');
  eq(SourceCacheStore.dirtySize(), 1, '删除也进队列');
  await SourceCacheStore.flushNow();
  eq(calls.removeKeys.length, 1, '删除走 removeKeys');
  eq(prefsStore.has('sc:srcA@k'), false, 'prefs 里键被删');

  /* ─────────── [C] 载入 ─────────── */
  console.log('\n[C] 载入');
  reset();
  prefsStore.set('sc:s1@device', 'dev-1');
  prefsStore.set('sc:s1@sign', '2026-12-09');
  prefsStore.set('otherSetting', '不该被读到');
  SourceCacheStore.attach(ctx);
  await SourceCacheStore.loadAll();
  eq(SourceCacheStore.get('s1', 'device'), 'dev-1', 'loadAll 读回普通键');
  eq(SourceCacheStore.get('s1', 'sign'), '2026-12-09', 'loadAll 读回第二个键');
  eq(SourceCacheStore.get('', 'otherSetting'), '', '非 sc: 前缀的键不会被读进来');

  {
    // prefs 空且无备份 → 什么也不恢复
    reset();
    SourceCacheStore.attach(ctx);
    await SourceCacheStore.loadAll();
    eq(SourceCacheStore.size(), 0, 'prefs 空且无备份时无数据');
  }

  /* ─────────── [D] 备份 ─────────── */
  console.log('\n[D] 备份与恢复');
  reset();
  SourceCacheStore.attach(ctx);
  SourceCacheStore.put('srcA', 'dev', 'device-9');
  SourceCacheStore.put('srcB', 'token', 'tk-1');
  await SourceCacheStore.flushNow();   // 首次落盘会顺带写备份
  const path = SourceCacheStore.backupPath();
  ok(disk.has(path), '备份文件已写出', path);
  {
    const payload = JSON.parse(disk.get(path));
    eq(payload.version, 1, '备份带 version');
    eq(payload.entries['srcA@dev'], 'device-9', '备份含 A 源数据');
    eq(payload.entries['srcB@token'], 'tk-1', '备份含 B 源数据');
    eq(payload.count, 2, '备份带条目数');
  }

  eq(await SourceCacheStore.backup(false), false, '30s 内非强制备份被节流');
  eq(await SourceCacheStore.backup(true), true, 'force 备份不受节流限制');

  {
    // 模拟「应用数据被清」：prefs 与内存都空，但备份文件还在
    prefsStore.clear();
    SourceCacheStore.clear();
    await SourceCacheStore.loadAll();
    eq(SourceCacheStore.get('srcA', 'dev'), 'device-9', 'prefs 空时从备份自动恢复');
    eq(SourceCacheStore.get('srcB', 'token'), 'tk-1', '恢复后 B 源数据也在');
  }

  {
    SourceCacheStore.clear();
    const n = await SourceCacheStore.restoreFromBackup();
    eq(n, 2, 'restoreFromBackup 返回恢复条目数');
  }

  {
    disk.set(SourceCacheStore.backupPath(), '{坏 JSON');
    SourceCacheStore.clear();
    const n = await SourceCacheStore.restoreFromBackup();
    eq(n, 0, '备份损坏返回 0（不抛错）');
  }

  {
    // 备份里的空值不恢复
    disk.set(SourceCacheStore.backupPath(),
      JSON.stringify({ version: 1, entries: { 'x': '', 'y': 'ok' } }));
    SourceCacheStore.clear();
    const n = await SourceCacheStore.restoreFromBackup();
    eq(n, 1, '空值条目被跳过');
    eq(SourceCacheStore.getRaw('y'), 'ok', '非空条目恢复');
  }

  report('SourceCacheStore 落盘与备份');
}

main().catch((e) => {
  console.error('测试异常终止：', e && e.message ? e.message : e);
  process.exit(1);
});
