/**
 * WebDAV 设置持久化断言测试
 *
 * 运行：node test/webdav_prefs_persist_test.js
 *
 * 守的是用户报的「WebDAV 设置保存不了」。
 *
 * 根因：BackupPage 的 WebDAV 五个字段只活在 BackupViewModel 的普通字段里，
 * 页面没有任何保存入口，退出/重启就没了；页面底部的说明还写着
 * 「凭据只保存在本进程内，重启需重新填写」—— 那是现状描述，不是设计意图。
 * 而 RemoteBookPage 的注释甚至写着「连接信息沿用备份页保存的值」，
 * 可备份页从来没存过，所以两个页面的预填一直是坏的。
 *
 * 修法：BackupViewModel 增加 loadWebDavPrefs / saveWebDavPrefs，
 * 走 AppPrefs（应用私有 preferences）。**密码也落盘**（用户明确要求），
 * 口径与云 TTS 的 apiKey/secretKey 一致：私有目录 + 界面打码 + 不写日志 + 不导出。
 *
 * 本测试用假的 AppPrefs 做**真实往返**：存 → 造新实例（模拟重启）→ 读，
 * 断言五个字段（含密码）都能还原，并锁住 trim 口径与失败分支。
 */
'use strict';

const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const cache = new Map();

// ── 假 AppPrefs：内存 Map，模拟 preferences 的读写 ──
const prefStore = new Map();
let prefFailRead = false;
let prefFailWrite = false;
const fakeAppPrefs = {
  __esModule: true,
  PREF_LAST_BACKUP_AT: 'lastBackupAt',
  AppPrefs: {
    getString: async (ctx, key, def) => {
      if (prefFailRead) {
        throw new Error('模拟读取失败');
      }
      return prefStore.has(key) ? prefStore.get(key) : def;
    },
    setString: async (ctx, key, value) => {
      if (prefFailWrite) {
        throw new Error('模拟写入失败');
      }
      prefStore.set(key, value);
    },
    getNumber: async (ctx, key, def) => (prefStore.has(key) ? Number(prefStore.get(key)) : def),
    setNumber: async (ctx, key, value) => { prefStore.set(key, String(value)); },
  },
};

function makeSystemStub() {
  return new Proxy({}, {
    get(t, k) {
      if (k === '__esModule') return true;
      return function () { return undefined; };
    }
  });
}

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (spec.startsWith('@')) return makeSystemStub(spec);
    if (spec.endsWith('utils/AppPrefs')) return fakeAppPrefs;   // 用假实现，才能做往返
    if (!spec.startsWith('.')) return require(spec);
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) throw new Error('找不到模块: ' + spec);
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

const read = (rel) => fs.readFileSync(path.join(ETS, rel), 'utf8');

const Mod = loadEts(path.join(ETS, 'viewmodel/BackupViewModel.ets'));
const BackupViewModel = Mod.BackupViewModel;

/** 造一个 vm（两个 port 用空壳，本测试只碰 prefs） */
function newVm() {
  // 构造参数在 Node 里用不着，传 null 也不会被 load/save 触碰
  const vm = new BackupViewModel(null, null);
  vm.setPrefsContext({});   // 假 ctx：假 AppPrefs 不读它
  return vm;
}

(async () => {

/* ═══════════ 1. 往返：存 → 模拟重启 → 读回（含密码） ═══════════ */

{
  prefStore.clear();

  const vm1 = newVm();
  vm1.wdBaseUrl = '  https://dav.jianguoyun.com/dav  ';
  vm1.wdUsername = '  user@example.com  ';
  vm1.wdPassword = '  app-pass-with-spaces  ';   // 密码含首尾空格，验证不被 trim
  vm1.wdRemoteDir = '  backup/legado  ';
  vm1.wdDeviceName = '  Phone  ';

  const saved = await vm1.saveWebDavPrefs();
  eq(saved, true, 'saveWebDavPrefs 返回 true');

  // 落盘内容口径
  eq(prefStore.get('webdavBaseUrl'), 'https://dav.jianguoyun.com/dav', 'baseUrl 去首尾空格后入库');
  eq(prefStore.get('webdavUsername'), 'user@example.com', 'username 去首尾空格后入库');
  eq(prefStore.get('webdavPassword'), '  app-pass-with-spaces  ',
    '密码**不** trim（首尾空格可能是密码的一部分）');
  eq(prefStore.get('webdavBackupRemoteDir'), 'backup/legado', '备份远端目录单独一个键');
  eq(prefStore.get('webdavBackupDeviceName'), 'Phone', '设备名单独一个键');

  // 模拟「退出页面 / 重启应用」：全新实例
  const vm2 = newVm();
  eq(vm2.wdBaseUrl, '', '新实例初始为空（还没 load）');
  await vm2.loadWebDavPrefs();

  eq(vm2.wdBaseUrl, 'https://dav.jianguoyun.com/dav', '重启后地址还原');
  eq(vm2.wdUsername, 'user@example.com', '重启后账号还原');
  eq(vm2.wdPassword, '  app-pass-with-spaces  ', '重启后**密码**还原（用户明确要求落盘）');
  eq(vm2.wdRemoteDir, 'backup/legado', '重启后远端目录还原');
  eq(vm2.wdDeviceName, 'Phone', '重启后设备名还原');
}

/* ═══════════ 2. 键名与 RemoteBookPage 的互通 ═══════════ */

{
  prefStore.clear();
  // RemoteBookPage 读的是这两个键；备份页写同名键，它才有值可预填
  const vm = newVm();
  vm.wdBaseUrl = 'https://dav.example.com/dav';
  vm.wdUsername = 'alice';
  vm.wdPassword = 'pw';
  vm.wdRemoteDir = 'backup';
  await vm.saveWebDavPrefs();

  const rp = read('pages/RemoteBookPage.ets');
  ok(rp.indexOf("const PREF_WD_BASE_URL: string = 'webdavBaseUrl';") >= 0,
    'RemoteBookPage 读的 baseUrl 键名与备份页写入的一致');
  ok(rp.indexOf("const PREF_WD_USERNAME: string = 'webdavUsername';") >= 0,
    'RemoteBookPage 读的 username 键名与备份页写入的一致');
  eq(prefStore.get('webdavBaseUrl'), 'https://dav.example.com/dav',
    '备份页保存后，RemoteBookPage 的 "webdavBaseUrl" 能读到');

  // 远端目录必须分开：备份页不写 webdavRemoteDir，多源版书库用自己的源配置目录
  ok(rp.indexOf("const PREF_WD_REMOTE_DIR: string = 'webdavRemoteDir';") < 0,
    '多源版 RemoteBookPage 不再直接读写 webdavRemoteDir（目录由每个源独立配置）');
  ok(!prefStore.has('webdavRemoteDir'),
    '备份页不写 webdavRemoteDir（否则远程书籍页会被带到备份目录）');

  // 密码键只由备份页写；RemoteBookPage 只一键带入表单内存，源密码另由 HUKS 加密存放
  ok(rp.indexOf("const PREF_WD_BACKUP_PASSWORD: string = 'webdavPassword';") >= 0,
    'RemoteBookPage 可一键带入备份页已保存的密码到表单内存');
  ok(rp.indexOf('AppPrefs.setString(ctx, PREF_WD_BACKUP_PASSWORD') < 0,
    'RemoteBookPage 不把密码写回 preferences（行为不变）');
}

/* ═══════════ 3. 失败与降级 ═══════════ */

{
  prefStore.clear();

  // 没注入 context → 直接 false，不抛
  const noCtx = new BackupViewModel(null, null);
  eq(await noCtx.saveWebDavPrefs(), false, 'prefsCtx 为空时 save 返回 false 而不抛');
  await noCtx.loadWebDavPrefs();
  eq(noCtx.wdLastError, '', 'prefsCtx 为空时 load 静默返回，不写错误');

  // 写失败 → 返回 false 且给出错误文案（页面据此提示「保存失败」而不是「已保存」）
  prefFailWrite = true;
  const vmW = newVm();
  vmW.wdBaseUrl = 'https://a.example.com';
  const wOk = await vmW.saveWebDavPrefs();
  prefFailWrite = false;
  eq(wOk, false, '写入异常时 save 返回 false');
  ok(vmW.wdLastError.indexOf('保存 WebDAV 设置失败') >= 0, '写入异常时 wdLastError 有说明');

  // 读失败 → 不抛，错误进 wdLastError
  prefFailRead = true;
  const vmR = newVm();
  await vmR.loadWebDavPrefs();
  prefFailRead = false;
  ok(vmR.wdLastError.indexOf('读取已保存的 WebDAV 设置失败') >= 0, '读取异常时不抛，写进 wdLastError');
  eq(vmR.wdPassword, '', '读取失败时密码保持空（不会拿到脏值）');
}

/* ═══════════ 4. 页面接线：入口齐备 ═══════════ */

{
  const s = read('pages/BackupPage.ets');

  // 进页面就回填
  const appear = s.substring(s.indexOf('aboutToAppear(): void {'),
    s.indexOf('aboutToAppear(): void {') + 900);
  ok(appear.indexOf('this.vm.loadWebDavPrefs()') >= 0, 'aboutToAppear 里调 loadWebDavPrefs');

  // 有保存入口
  ok(s.indexOf("Button('保存设置'") >= 0, '页面上有「保存设置」按钮');
  ok(s.indexOf('this.doSaveWebDavPrefs()') >= 0, '按钮绑到 doSaveWebDavPrefs');

  // 测试连接连通后自动保存
  const check = s.substring(s.indexOf('private async runWebDavCheck'),
    s.indexOf('private async runWebDavCheck') + 700);
  ok(check.indexOf('await this.vm.webDavCheck()') >= 0, 'runWebDavCheck 里 await 真正的检查');
  ok(check.indexOf('if (this.vm.wdChecked)') >= 0, '只在真正连通时才保存');
  ok(check.indexOf('this.vm.saveWebDavPrefs()') >= 0, '连通后自动保存');

  // 顺序：先拿到结果再提示（老写法会把上一次结果当这一次提示）
  const iCheck = check.indexOf('await this.vm.webDavCheck()');
  const iToast = check.indexOf('wdCheckMessage.length > 0');
  ok(iToast > iCheck, '先 await 检查、再按结果提示，不会显示上一次的消息');

  // 说明文案不能再说「不保存密码」
  ok(s.indexOf('密码出于安全不保存') < 0, '页面说明已不再声称密码不保存');
  ok(s.indexOf('密码 / 远端目录 / 设备名都会保存') >= 0, '页面说明如实标注密码会保存');
}

/* ═══════════ 5. ViewModel 静态核对 ═══════════ */

{
  const s = read('viewmodel/BackupViewModel.ets');

  // import 必须在常量之前（ArkTS: arkts-no-misplaced-imports）
  // 判据直接取「常量块之后还有没有 import 行」—— 之前写成解析 lastImport 的绕法，误报过一次
  const constIdx = s.indexOf('const PREF_WD_BASE_URL');
  ok(constIdx > 0, '找得到常量块');
  const afterConst = s.substring(constIdx);
  const importAfter = afterConst.split('\n').filter((ln) => ln.startsWith('import '));
  eq(importAfter.length, 0,
    '常量块之后没有 import 行（ArkTS 不允许语句后再 import）');

  for (const k of ['webdavBaseUrl', 'webdavUsername', 'webdavPassword',
    'webdavBackupRemoteDir', 'webdavBackupDeviceName']) {
    ok(s.indexOf(`'${k}'`) >= 0, `键名 ${k} 已定义`);
  }

  // 密码写入不能走 trim
  const save = s.substring(s.indexOf('async saveWebDavPrefs'), s.indexOf('async saveWebDavPrefs') + 900);
  ok(save.indexOf('PREF_WD_PASSWORD, this.wdPassword)') >= 0, '写密码时不 trim');
  ok(save.indexOf('PREF_WD_USERNAME, this.wdUsername.trim()') >= 0, '写账号时 trim');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);

})();
