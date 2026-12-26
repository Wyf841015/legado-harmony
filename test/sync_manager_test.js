/**
 * 同步体系升级守卫（P1-1）。
 *
 * 覆盖：
 *  ① 真执行 SyncTypes.ets 纯函数（冲突策略、设备合并、进度/划线合并、快照序列化、
 *     目录隔离、KOSync 百分比换算、URL 校验、稳定键）；
 *  ② 三后端静态守卫（本地分布式 KV / WebDAV 独立 sync 子目录 / KOSync REST 端点）；
 *  ③ 统一调度与阅读主链接入（ReaderPage / MarkingViewModel / 入口注册 / 设置项）。
 *
 * 运行：node test/sync_manager_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const read = (rel) => fs.readFileSync(path.join(__ROOT, rel), 'utf8');
const ETS = 'entry/src/main/ets/';
const SYNC = ETS + 'sync/';

let pass = 0;
let fail = 0;
function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' + extra));
  }
}
function contains(haystack, needle, label) {
  ok(haystack.indexOf(needle) >= 0, label, '找不到: ' + needle);
}

/** 就地 transpile .ets → CommonJS，加载纯逻辑模块 */
function loadEts(file) {
  const abs = path.join(__ROOT, file);
  const src = fs.readFileSync(abs, 'utf8');
  const code = ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
  const mod = { exports: {} };
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      return {};
    }
    const target = path.resolve(path.dirname(abs), spec);
    return loadEts(path.relative(__ROOT, target.endsWith('.ets') ? target : target + '.ets'));
  };
  new Function('exports', 'module', 'require', code)(mod.exports, mod, req);
  return mod.exports;
}

function main() {
  const T = loadEts(SYNC + 'SyncTypes.ets');
  const provider = read(SYNC + 'SyncProvider.ets');
  const manager = read(SYNC + 'SyncManager.ets');
  const page = read(ETS + 'pages/SyncPage.ets');
  const reader = read(ETS + 'pages/ReaderPage.ets');
  const marking = read(ETS + 'viewmodel/MarkingViewModel.ets');
  const defs = read(ETS + 'settings/SettingsPageDefs.ets');
  const pagesJson = read('entry/src/main/resources/base/profile/main_pages.json');
  const backup = read(ETS + 'backup/BackupManager.ets');
  const backupPage = read(ETS + 'pages/BackupPage.ets');

  // ── ① 纯逻辑真执行 ──
  const B = T.SyncBackend;
  const P = T.ConflictPolicy;
  const D = T.SyncDirection;

  ok(T.syncKeyOf('斗破', '天蚕土豆') === T.syncKeyOf('斗破', '天蚕土豆'), '稳定键同书同键');
  ok(T.syncKeyOf('斗破', '天蚕土豆') !== T.syncKeyOf('斗破', '作者乙'), '稳定键不同作者不同键');
  ok(T.shouldAdopt(0, 1, P.NEWEST) === true, '本地从未读过时采用远端');
  ok(T.shouldAdopt(1000, 1001, P.NEWEST) === false, '1 秒容差内不采用远端');
  ok(T.shouldAdopt(1000, 3000, P.NEWEST) === true, '远端较新超过容差则采用');
  ok(T.shouldAdopt(1000, 99999, P.LOCAL) === false, '本地优先永不采用远端');
  ok(T.shouldAdopt(1000, 0, P.REMOTE) === false, '远端优先但远端为 0 不采用');
  ok(T.shouldAdopt(1000, 1, P.REMOTE) === true, '远端优先且有时间戳则采用');

  const devA = { id: 'a', name: '手机', platform: 'HarmonyOS', lastSyncAt: 100, lastChapter: 2 };
  const devB = { id: 'b', name: '平板', platform: 'HarmonyOS', lastSyncAt: 200, lastChapter: 5 };
  const devA2 = { id: 'a', name: '手机', platform: 'HarmonyOS', lastSyncAt: 300, lastChapter: 8 };
  const merged = T.mergeDevices([devA], [devB, devA2]);
  ok(merged.length === 2, '设备清单按 id 去重');
  ok(merged[0].id === 'a' && merged[0].lastSyncAt === 300, '设备清单保留较新时间戳');
  ok(merged[1].id === 'b', '设备清单按最近同步倒序');

  const prLocal = { name: '书A', author: '甲', chapterIndex: 10, chapterPos: 0, chapterTime: 1000, chapterTitle: '', updatedAt: 1000 };
  const prRemoteOld = { name: '书A', author: '甲', chapterIndex: 5, chapterPos: 0, chapterTime: 500, chapterTitle: '', updatedAt: 500 };
  const prRemoteNew = { name: '书A', author: '甲', chapterIndex: 20, chapterPos: 0, chapterTime: 3000, chapterTitle: '', updatedAt: 3000 };
  const prOther = { name: '书B', author: '乙', chapterIndex: 3, chapterPos: 0, chapterTime: 400, chapterTitle: '', updatedAt: 400 };
  const pmOld = T.mergeProgress([prLocal], [prRemoteOld], P.NEWEST);
  ok(pmOld.adopted === 0 && pmOld.entries.length === 1 && pmOld.entries[0].chapterIndex === 10, '合并进度：旧远端不覆盖本地');
  const pmNew = T.mergeProgress([prLocal], [prRemoteNew, prOther], P.NEWEST);
  ok(pmNew.adopted === 2 && pmNew.entries.length === 2, '合并进度：新远端与新增书均被采用');
  ok(T.mergeProgress([prLocal], [prRemoteNew], P.LOCAL).adopted === 0, '合并进度：本地优先不采用');
  ok(T.mergeProgress([prLocal], [prRemoteOld], P.REMOTE).adopted === 1, '合并进度：远端优先采用较旧远端');

  const anLocal = { name: '书A', author: '甲', updatedAt: 1000, json: '[]' };
  const anRemote = { name: '书A', author: '甲', updatedAt: 3000, json: '[{"id":"1"}]' };
  ok(T.mergeAnnotations([anLocal], [anRemote], P.NEWEST).adopted === 1, '合并划线：新远端被采用');
  ok(T.mergeAnnotations([anLocal], [anRemote], P.LOCAL).adopted === 0, '合并划线：本地优先不采用');

  const snap = T.emptySnapshot(devA);
  snap.progress = [prLocal];
  snap.annotations = [anLocal];
  const text = T.serializeSnapshot(snap);
  ok(text.length > 0, '快照序列化成功');
  const parsed = T.parseSnapshot(text);
  ok(parsed !== null && parsed.schema === T.SYNC_SCHEMA_VERSION, '快照解析成功');
  ok(parsed.progress.length === 1 && parsed.progress[0].name === '书A', '快照进度字段还原');
  ok(parsed.annotations.length === 1 && parsed.annotations[0].json === '[]', '快照划线字段还原');
  ok(T.parseSnapshot('') === null, '空快照返回 null');
  ok(T.parseSnapshot('{bad json') === null, '脏 JSON 返回 null');
  ok(T.parseSnapshot(JSON.stringify({ schema: 99, device: devA })) === null, '版本不匹配返回 null');
  ok(T.parseSnapshot(JSON.stringify({ schema: 1, device: { id: '' } })) === null, '缺设备 id 返回 null');

  ok(T.syncSubDir('legado') === 'legado/sync', '同步目录独立于备份根目录');
  ok(T.syncSubDir('') === 'sync', '空备份目录落到 sync 子目录');
  ok(T.syncSubDir('../../evil') === 'evil/sync', '同步目录清洗路径穿越');
  ok(T.percentageOf(5, 10) === 0.5, 'KOSync 百分比换算');
  ok(T.percentageOf(5, 0) === 0, '章节数为 0 时百分比为 0');
  ok(T.chapterIndexOf(0.5, 10) === 5, '百分比反推章节索引');
  ok(T.chapterIndexOf(1, 10) === 9, '百分比 1 不越界');
  ok(T.normalizeKoSyncUrl('https://dav.example.com///') === 'https://dav.example.com', 'KOSync URL 归一化');
  ok(T.normalizeKoSyncUrl('ftp://evil.com') === '', '拒绝非 http/https 地址');
  ok(T.syncOutcome(true, B.WEBDAV, D.BOTH, 'ok', 1, 2, [devA]).pushed === 1, '同步结果构造器');

  // ── ② 三后端静态守卫 ──
  contains(provider, "SyncBackend.LOCAL_KV", '保留本地分布式 KV 后端');
  contains(provider, "SyncBackend.WEBDAV", '包含 WebDAV 后端');
  contains(provider, "SyncBackend.KOSYNC", '包含 KOSync 后端');
  contains(provider, "syncSubDir(dav.remoteDir)", 'WebDAV 同步写独立 sync 子目录');
  contains(provider, "SYNC_SNAPSHOT_FILE: string = 'sync-snapshot.json'", '同步快照文件名与备份文件隔离');
  contains(provider, "mergeProgress(remote.progress, snap.progress, policy)", 'WebDAV 上传前按策略合并');
  contains(provider, "mergeAnnotations(remote.annotations, snap.annotations, policy)", 'WebDAV 合并划线');
  contains(provider, "/syncs/progress/${document}", 'KOSync 标准进度端点');
  contains(provider, "Authorization'] = `token ${this.config.kosyncApiKey}`", 'KOSync token 认证头');
  contains(provider, "Codec.md5(`${name}\\u0000${author}`)", 'KOSync 书籍标识采用书名+作者 MD5');
  contains(provider, "method: method", 'KOSync 使用 GET/PUT 请求');
  contains(provider, "await CrossDeviceProgress.write(this.ctx, p)", '本地 KV 后端写进度');
  contains(provider, "await CrossDeviceProgress.writeAnnotations", '本地 KV 后端写划线');
  contains(provider, "PREF_SYNC_DEVICES", '设备清单持久化键');

  // ── ③ 统一调度与主链接入 ──
  contains(manager, "await CrossDeviceProgress.write(ctx, p)", 'pushProgress 必写本地 KV 兜底');
  contains(manager, "await CrossDeviceProgress.writeAnnotations(ctx, a.name, a.author, a.json, a.updatedAt)", 'pushAnnotations 必写本地 KV');
  contains(manager, "SYNC_AUTO_THROTTLE_MS", '自动同步 30 秒节流');
  contains(manager, "let syncing: Promise<SyncOutcome> | null = null", '同步单飞锁');
  contains(manager, "PREF_SYNC_LAST_AT", '最近同步时间落盘');
  contains(manager, "PREF_SYNC_LAST_MESSAGE", '最近同步结果落盘');
  contains(manager, "export async function listSyncDevices", '设备列表接口');
  contains(manager, "export async function testSyncConnection", '连通性检查接口');
  contains(manager, "export async function saveSyncConfig", '同步配置持久化');
  contains(manager, "shouldAdopt(localTime, remoteTime, cfg.policy)", '冲突策略进入判定链路');
  contains(reader, "import { pushProgress, pullProgress, shouldAdoptProgress } from '../sync/SyncManager'", '阅读页接入统一同步');
  contains(reader, "pushProgress(getContext(this) as common.Context, remoteSnapshot)", '阅读页自动保存写同步');
  contains(reader, "await pullProgress(", '阅读页采用统一读进度');
  contains(marking, "from '../sync/SyncManager'", '划线页接入统一同步');
  contains(marking, "await syncPushAnnotations(", '划线页写同步');
  contains(marking, "await syncPullAnnotations(", '划线页读同步');
  contains(page, "struct SyncPage", '同步管理页存在');
  contains(page, "this.runSync(SyncDirection.BOTH)", '立即同步按钮');
  contains(page, "this.runSync(SyncDirection.PUSH)", '仅上传按钮');
  contains(page, "this.runSync(SyncDirection.PULL)", '仅下载按钮');
  contains(page, "this.testConnection()", '测试连接按钮');
  contains(page, "this.toggleAuto(on)", '自动同步开关');
  contains(page, "this.selectPolicy(which - 10)", '冲突策略选择');
  contains(page, "已记录设备", '设备列表展示');
  contains(page, "仅同步阅读百分比", 'KOSync 能力边界如实说明');
  ok(pagesJson.indexOf('pages/SyncPage') >= 0, '同步管理页已注册');
  contains(defs, "nav('同步管理'", '设置页同步入口');
  contains(defs, "'pages/SyncPage'", '设置页同步入口路由正确');
  contains(backupPage, "router.pushUrl({ url: 'pages/SyncPage' })", '备份页直达同步管理');
  ok(backup.indexOf("sync-snapshot.json") < 0, '未改动备份文件名体系');

  console.log(`通过 ${pass}，失败 ${fail}`);
  process.exitCode = fail > 0 ? 1 : 0;
}

main();
