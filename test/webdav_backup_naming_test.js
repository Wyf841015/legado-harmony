/**
 * WebDAV 备份两个 bug 的回归测试。
 *
 * 用户实测反馈（2026-12-03 19:xx）：
 *   ① 首页点「WebDAV 备份」→ 提示「请填写服务器地址」，可设置明明保存过
 *   ② WebDAV 恢复「拿不到远端备份文件」，云备份列表是空的
 *
 * 根因（读代码确认，不是猜）：
 *   ① 首页 HomePage 的 BackupViewModel 只 setPrefsContext/setWebDavPort，
 *      **从没调过 loadWebDavPrefs()**；备份页虽然调了，但 aboutToAppear 里只能
 *      fire-and-forget，用户点按钮常比它快。两条路都会让 wdBaseUrl 还是空串，
 *      于是 webDavFormError() 报「请填写服务器地址」。
 *      → 修法：加 ensureWebDavPrefsLoaded()，凡依赖地址的入口动手前先 await。
 *   ② 上传用 backupFileName()（legado_backup_<ts>.json，下划线、无设备名），
 *      而 listBackups() 按 BACKUP_FILE_PREFIX = 'legado-backup'（连字符）筛选
 *      → 自己传上去的文件永远列不出来。
 *      → 修法：上传改用 defaultFileName()（连字符+版本+设备名），
 *        并把筛选换成 isBackupFileName()（两套历史命名都认，老文件不消失）。
 *
 * 运行：node test/webdav_backup_naming_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const cache = new Map();

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

const FILE_STUBS = {
  [path.join(ETS, 'utils/FileUtils.ets')]: () => ({ FileUtils: {} }),
  [path.join(ETS, 'utils/Codec.ets')]: () => ({ Codec: {} }),
  [path.join(ETS, 'data/dao/BookSourceDao.ets')]: () => ({ BookSourceDao: class {} }),
  [path.join(ETS, 'data/dao/BookDao.ets')]: () => ({ BookDao: class {} }),
  [path.join(ETS, 'data/dao/ReplaceRuleDao.ets')]: () => ({
    ReplaceRuleDao: class {}, ReplaceRuleRow: class {}, REPLACE_RULE_DEFAULT_TIMEOUT: 60,
  }),
  [path.join(ETS, 'data/dao/BookmarkDao.ets')]: () => ({ BookmarkDao: class {} }),
  [path.join(ETS, 'data/dao/RssSourceDao.ets')]: () => ({ RssSourceDao: class {} }),
  [path.join(ETS, 'data/dao/ReadRecordDao.ets')]: () => ({
    ReadRecordDao: class {},
    ReadRecordDetailRow: class {
      constructor() {
        this.deviceId = ''; this.bookName = ''; this.bookAuthor = ''; this.date = '';
        this.readTime = 0; this.readWords = 0; this.firstReadTime = 0; this.lastReadTime = 0;
      }
    },
  }),
};

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (typeof spec === 'string' && !spec.startsWith('.')) {
      return {};
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (FILE_STUBS[target] !== undefined) {
      return FILE_STUBS[target]();
    }
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

let pass = 0;
let fail = 0;
function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' :
      ' -> ' + (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}
function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

async function main() {

const BM = loadEts(path.join(ETS, 'backup/BackupManager.ets'));
const { isBackupFileName, BackupManager, BACKUP_VERSION } = BM;
const vmSrc = fs.readFileSync(path.join(ETS, 'viewmodel/BackupViewModel.ets'), 'utf8');
const bmSrc = fs.readFileSync(path.join(ETS, 'backup/BackupManager.ets'), 'utf8');
const pageSrc = fs.readFileSync(path.join(ETS, 'pages/BackupPage.ets'), 'utf8');
const homeSrc = fs.readFileSync(path.join(ETS, 'pages/HomePage.ets'), 'utf8');

/* ═══════════ 1. isBackupFileName：两套历史命名都认 ═══════════ */
console.log('\n[1] isBackupFileName 认两套命名');
{
  // 连字符：defaultFileName 的产物（WebDAV 上传现在用这个）
  ok(isBackupFileName('legado-backup-v2-20261203-190000.json'), '连字符 + 版本 + 时间戳');
  ok(isBackupFileName('legado-backup-手机A-v2-20261203-190000.json'), '带设备名');
  // 下划线：backupFileName 的产物（本地备份 / 早期云端上传）
  ok(isBackupFileName('legado_backup_1764000000000.json'), '下划线老命名（这条不认就是用户报的 bug）');
  ok(isBackupFileName('legado_backup_1764000000000_手机A.json'), '下划线 + 设备名');

  ok(!isBackupFileName('readme.json'), '无关文件不算');
  ok(!isBackupFileName('legado_backup_1764.txt'), '后缀不是 .json 不算');
  ok(!isBackupFileName('legado-backup.json.bak'), '结尾不是 .json 不算');
  ok(!isBackupFileName(''), '空名不算');
  ok(isBackupFileName('  legado-backup-v2-x.json  '), '首尾空白容忍');
}

/* ═══════════ 2. 两个命名函数的产物互相被认 ═══════════ */
console.log('\n[2] 上传名 / 本地名 都能被列表认出来');
{
  const remote = BackupManager.defaultFileName(1764000000000, '手机A');
  ok(remote.startsWith('legado-backup'), '远端名以连字符前缀开头', remote);
  ok(remote.indexOf('手机A') > 0, '远端名带设备名（多设备同目录可区分）', remote);
  ok(remote.indexOf(`v${BACKUP_VERSION}`) > 0, '远端名带版本号', remote);
  ok(isBackupFileName(remote), '远端名能被 listBackups 认出', remote);

  // 本地命名（backupFileName）的模板在 VM 里，这里按同口径构造一个真实值
  const local = 'legado_backup_1764000000000.json';
  ok(isBackupFileName(local), '本地命名也能被认出（老云端文件不会消失）');
  ok(vmSrc.indexOf('legado_backup_') > 0, 'VM 里确实存在下划线命名（本地/历史口径）');
}

/* ═══════════ 3. 源码接线：listBackups 用新判定 ═══════════ */
console.log('\n[3] listBackups 不再只认连字符前缀');
{
  const idx = bmSrc.indexOf('async listBackups(');
  ok(idx > 0, '找到 listBackups 实现');
  const body = bmSrc.slice(idx, idx + 700);
  ok(body.indexOf('isBackupFileName(entry.name)') > 0, '改用 isBackupFileName 判定');
  ok(body.indexOf("startsWith(BACKUP_FILE_PREFIX) && entry.name.endsWith('.json')") < 0,
    '旧的单前缀判定已移除');
}

/* ═══════════ 4. 上传走 BackupManager 的命名口径 ═══════════ */
console.log('\n[4] webDavBackup 上传名与列表口径一致');
{
  const idx = vmSrc.indexOf('async webDavBackup(');
  ok(idx > 0, '找到 webDavBackup');
  const body = vmSrc.slice(idx, vmSrc.indexOf('async webDavPullPreview('));
  ok(body.indexOf('BackupManager.defaultFileName(nowMs, this.wdDeviceName)') > 0,
    '上传用 defaultFileName(nowMs, wdDeviceName)');
  ok(body.indexOf('const name: string = backupFileName(nowMs)') < 0,
    '不再用只带下划线、无设备名的 backupFileName');
}

/* ═══════════ 5. 懒加载：入口动手前先把已存设置读回来 ═══════════ */
console.log('\n[5] ensureWebDavPrefsLoaded：地址为空时先读盘');
{
  ok(vmSrc.indexOf('async ensureWebDavPrefsLoaded()') > 0, '方法已定义');
  const body = vmSrc.slice(vmSrc.indexOf('async ensureWebDavPrefsLoaded()'),
    vmSrc.indexOf('async loadWebDavPrefs()'));
  ok(body.indexOf('this.wdBaseUrl.trim().length > 0') > 0, '已有值直接返回（不重复读盘）');
  ok(body.indexOf('prefsLoadPromise') > 0, '并发调用复用同一个 Promise');

  for (const fn of ['async webDavCheck(', 'async webDavBackup(']) {
    const i = vmSrc.indexOf(fn);
    ok(i > 0, `找到 ${fn.trim()}`);
    const seg = vmSrc.slice(i, i + 400);
    const lazy = seg.indexOf('await this.ensureWebDavPrefsLoaded()');
    const form = seg.indexOf('this.webDavFormError()');
    ok(lazy > 0, `${fn.trim()} 里调了懒加载`);
    ok(form > lazy, `${fn.trim()} 里懒加载必须在校验之前（否则仍然误报没填地址）`);
  }
}

/* ═══════════ 6. 首页这条路径也被覆盖 ═══════════ */
console.log('\n[6] 首页 WebDAV 卡片：入口不再依赖页面自己加载');
{
  ok(homeSrc.indexOf('this.bvm.webDavBackup(') > 0, '首页直接调 webDavBackup');
  ok(homeSrc.indexOf('this.bvm.webDavCheck(') > 0, '首页恢复前调 webDavCheck');
  ok(homeSrc.indexOf('loadWebDavPrefs') < 0,
    '首页本来就没加载设置 —— 正是靠 VM 里的懒加载兜住（这条断言锁住「不要指望页面预加载」）');
  // 首页必须注入 context，否则懒加载没有 prefs 可用
  ok(homeSrc.indexOf('setPrefsContext(getContext(this)') > 0, '首页注入了 context');
  ok(pageSrc.indexOf('setPrefsContext(getContext(this)') > 0, '备份页注入了 context');
}

/* ═══════════ 6b. 恢复失败必须给得出原因（不能只剩兜底文案） ═══════════ */
console.log('\n[6b] webDavPullPreview 的每条提前返回都写 previewError');
{
  const i = vmSrc.indexOf('async webDavPullPreview(');
  ok(i > 0, '找到 webDavPullPreview');
  // 注意：applyParsed 在 webDavPullPreview **之前**，不能拿它当结尾锚点（会切出空串）
  const body = vmSrc.slice(i, i + 3200);
  // 4 条提前返回：忙 / 没选文件 / 设置不全 / 端口为空
  const branches = [
    ['忙', '前一个操作超过 12 秒还没结束'],
    ['没选文件', '没有选中要恢复的备份文件'],
    ['设置不全', 'WebDAV 设置不完整'],
    ['端口为空', 'WebDAV 未装配（内部错误：端口为空）'],
  ];
  for (const [label, text] of branches) {
    ok(body.indexOf(text) >= 0, `${label}分支有自己的原因文案（${text}）`);
  }
  // 每条分支都必须落到 previewError 上，否则界面只能显示「远端备份解析失败」
  const peCount = (body.match(/this\.previewError =/g) || []).length;
  ok(peCount >= 4, '至少 4 处写 previewError（含兜底）', peCount);
  ok(body.indexOf("'远端备份解析失败（未提供原因）'") >= 0, '空原因兜底');
  ok(body.indexOf('await this.ensureWebDavPrefsLoaded()') > 0, '拉取前也先懒加载设置');
  ok(body.indexOf('waitBusyClear(12000)') > 0, 'busy 时排队等待，不直接丢掉这次点击');
  ok(vmSrc.indexOf('private async waitBusyClear(') > 0, 'VM 有 waitBusyClear 实现');
  ok(vmSrc.indexOf('function sleepMs(') > 0, '有 sleepMs 工具');

  // 三处入口都用排队代替静默 return
  for (const fn of ['async webDavCheck(', 'async webDavBackup(', 'async webDavPullPreview(']) {
    const j = vmSrc.indexOf(fn);
    const seg = vmSrc.slice(j, j + 1200);
    ok(seg.indexOf('waitBusyClear(12000)') > 0, `${fn.trim()} 撞 busy 时排队`);
    ok(!/if \(this\.busy\) \{\s*return;\s*\}/.test(seg), `${fn.trim()} 里不再有静默 return`);
  }

  // 首页先清旧列表，避免点上一轮残留项
  const hpFull = require('fs').readFileSync(
    require('path').join(__dirname, '../entry/src/main/ets/pages/HomePage.ets'), 'utf8');
  const lIdx = hpFull.indexOf('private loadWebDavList(');
  const lBody = hpFull.slice(lIdx, lIdx + 600);
  ok(lBody.indexOf('this.wdList = [];') > 0, '打开前先清空 wdList');
  ok(lBody.indexOf('this.bvm.webDavCheck()') > lBody.indexOf('this.wdList = [];'),
    '先清空再发起连接（顺序不能反）');
}

/* ═══════════ 6c. 异常也必须落到界面读的字段（真因：写进了没人读的 wdLastError） ═══════════ */
console.log('\n[6c] 异常不再只写 wdLastError');
{
  const i = vmSrc.indexOf('async webDavPullPreview(');
  // 注意：applyParsed 在 webDavPullPreview **之前**，不能拿它当结尾锚点（会切出空串）
  const body = vmSrc.slice(i, i + 3200);
  const catchIdx = body.indexOf('} catch (raw) {');
  ok(catchIdx > 0, '找到 catch 分支');
  const catchBody = body.slice(catchIdx, body.indexOf('} finally', catchIdx));
  ok(/this\.previewError = /.test(catchBody), 'catch 里写了 previewError（界面会显示）', catchBody.slice(0, 120));
  ok(/this\.wdLastError = /.test(catchBody), 'wdLastError 仍保留（日志/排查用）');

  // 首页：错误详情依次退 previewError → wdLastError → 兜底
  const hpSrc = require('fs').readFileSync(
    require('path').join(__dirname, '../entry/src/main/ets/pages/HomePage.ets'), 'utf8');
  const hpIdx = hpSrc.indexOf('private pickWebDavBackup(');
  const hpBody = hpSrc.slice(hpIdx, hpIdx + 900);
  ok(hpBody.indexOf('this.bvm.wdLastError') > 0, '首页会退到 wdLastError 取原因');

  // 连接失败要同步 errorText（页面读这个）
  const checkIdx = vmSrc.indexOf('async webDavCheck(');
  const checkBody = vmSrc.slice(checkIdx, checkIdx + 1400);
  ok(checkBody.indexOf('this.errorText = this.wdCheckMessage') > 0, '连接失败写 errorText');
  ok(checkBody.indexOf('this.errorText = this.wdLastError') > 0, '连接异常也写 errorText');

  // 解析链路任何异常都要变成「带原因的结果」
  ok(bmSrc.indexOf('static parseSafe(') > 0, 'BackupManager 有 parseSafe');
  ok(bmSrc.indexOf('BackupManager.parseSafe(result.body)') > 0, '下载解析走 parseSafe');
}

/* ═══════════ 7. 恢复路径：拿不到文件时要能看到原因 ═══════════ */
console.log('\n[7] 列表为空时不是静默');
{
  const idx = vmSrc.indexOf('async webDavCheck(');
  // 窗口要够长：webDavCheck 里「刷新列表 + 拼连接结果文案」在函数尾部，
  // 原来只切 1200 字符，刚好切在 listBackups 之前，断言看不到后文就假失败。
  const body = vmSrc.slice(idx, idx + 2000);
  ok(/wdBackups\s*=\s*await this\.webDavPort\.listBackups/.test(body), '连接成功后刷新列表');
  ok(body.indexOf('远端备份 ${this.wdBackups.length} 个') > 0, '把「远端备份 N 个」写进连接结果文案');
}

}

main().then(() => {
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}, (err) => {
  console.log('\n测试脚本自身异常: ' + (err && err.stack ? err.stack : err));
  process.exit(2);
});
