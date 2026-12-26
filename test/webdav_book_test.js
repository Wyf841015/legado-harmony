/**
 * 阅读 WebDAV 书籍专项守卫（多源 + HUKS 加密密码版）。
 *
 * 覆盖：
 *   1. 「我的」页入口位于 OPDS 书库正下方，路由到 RemoteBookPage；
 *   2. 多源交互：源列表、右上「+」添加、编辑、二次确认删除、点源进入目录；
 *   3. 密码加密保存：SecretVault.encryptSecret / WebDavSourceStore、加密开关、
 *      明文密码不落盘；
 *   4. 阅读闭环：BOOK_TYPE_LOCAL 标志位、分块写、直接阅读、已导入状态刷新、
 *      备份账号一键带入内存；
 *   5. RemoteBookViewModel 纯逻辑真执行。
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const read = (rel) => fs.readFileSync(path.join(__ROOT, rel), 'utf8');

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) {
      return {};
    }
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) {
      p += '.ets';
    }
    return loadEts(p);
  });
  return mod.exports;
}

let pass = 0;
let fail = 0;
const ok = (name, cond, extra) => {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`);
  }
};

const R = loadEts(path.join(ETS, 'viewmodel/RemoteBookViewModel.ets'));
const myPage = read('entry/src/main/ets/pages/MyPage.ets');
const remotePage = read('entry/src/main/ets/pages/RemoteBookPage.ets');
const pagesJson = read('entry/src/main/resources/base/profile/main_pages.json');
const sourceStore = read('entry/src/main/ets/net/WebDavSourceStore.ets');
const secretVault = read('entry/src/main/ets/utils/SecretVault.ets');

/* ═══════════ 1. 入口位置与路由 ═══════════ */
{
  const opdsAt = myPage.indexOf("title: 'OPDS 书库'");
  const davAt = myPage.indexOf("title: 'WebDAV 书库'");
  ok('「我的」页含 OPDS 书库入口', opdsAt >= 0);
  ok('「我的」页含 WebDAV 书库入口', davAt >= 0);
  ok('WebDAV 书库入口位于 OPDS 书库下方', opdsAt >= 0 && davAt > opdsAt);
  const davBlock = myPage.slice(davAt, davAt + 400);
  ok('WebDAV 书库入口跳转 RemoteBookPage', davBlock.includes("this.go('pages/RemoteBookPage')"));
  ok('WebDAV 书库有说明副标题', davBlock.includes('连接自己的 WebDAV 网盘阅读书籍'));
  ok('RemoteBookPage 已注册路由', pagesJson.includes('"pages/RemoteBookPage"'));
  ok('ImportLocalPage 保留原深层入口',
    read('entry/src/main/ets/pages/ImportLocalPage.ets').includes("url: 'pages/RemoteBookPage'"));
}

/* ═══════════ 1b. 书架「远程书籍」二级选择 ═══════════ */
{
  const bs = read('entry/src/main/ets/pages/BookshelfPage.ets');
  ok('书架菜单「远程书籍」不再直跳 ImportRemotePage',
    bs.indexOf("value: '远程书籍', action: () => { this.navTo('pages/ImportRemotePage'); }") < 0);
  ok('书架菜单「远程书籍」弹出 OPDS / WebDAV 选择',
    bs.includes("value: '远程书籍', action: () => { this.openRemoteChoice(); }") ||
    bs.includes("title: '远程书籍', action: () => { this.openRemoteChoice(); }"));
  ok('更多面板「远程书籍」也弹出选择',
    bs.includes("MdListItem({ title: '远程书籍', subtitle: '选择 OPDS 或 WebDAV 书库'")
    && bs.includes('this.openRemoteChoice();'));
  ok('存在 showRemoteChoice 状态与 BottomSheet',
    bs.includes('@State private showRemoteChoice: boolean = false;')
    && bs.includes('this.remoteChoiceSheetContent()'));
  ok('选择 OPDS 直接跳转 OpdsPage',
    bs.includes("this.goRemoteBookPage('pages/OpdsPage');"));
  ok('选择 WebDAV 直接跳转 RemoteBookPage',
    bs.includes("this.goRemoteBookPage('pages/RemoteBookPage');"));
  ok('返回键先关闭远程选择面板',
    bs.indexOf('onBackPress(): boolean {') >= 0
    && bs.substring(bs.indexOf('onBackPress(): boolean {'), bs.indexOf('onBackPress(): boolean {') + 200)
      .includes('if (this.showRemoteChoice)'));
}

/* ═══════════ 2. 多源 + HUKS 加密密码 ═══════════ */
{
  ok('引入 WebDavSource / WebDavSourceStore',
    remotePage.includes("import { WebDavSource, WebDavSourceStore } from '../net/WebDavSourceStore'"));
  ok('引入 SecretVault.encryptSecret',
    remotePage.includes("import { encryptSecret } from '../utils/SecretVault'"));
  ok('源列表用 @State sources 驱动', remotePage.includes('@State private sources: WebDavSource[] = []'));
  ok('打开源列表/目录使用 loadSources 与 onPageShow 一致',
    remotePage.includes('void this.loadSources();') && remotePage.includes('await WebDavSourceStore.load(ctx)'));
  ok('右上「+」添加源', remotePage.includes("accessibilityDescription('添加 WebDAV 源')")
    && remotePage.includes('this.openAddForm();'));
  ok('源列表支持编辑', remotePage.includes('this.openEditForm(src);'));
  ok('源列表二次确认删除', remotePage.includes('pendingDeleteId === src.id')
    && remotePage.includes('await WebDavSourceStore.remove(ctx, src.id)'));
  ok('点源进入目录', remotePage.includes('void this.openSource(src);')
    && remotePage.includes('await WebDavSourceStore.passwordOf(src)'));
  ok('返回源列表', remotePage.includes('this.backToSources();'));
  ok('表单含名称/地址/账号/密码/目录', remotePage.includes("placeholder: '源名称（如 坚果云书库）'")
    && remotePage.includes('placeholder: \'https://dav.example.com/dav\'')
    && remotePage.includes("placeholder: '账号'")
    && remotePage.includes("'密码（留空=沿用原密码）'")
    && remotePage.includes("placeholder: '书库目录（留空=根目录，默认 books）'"));
  ok('表单含「加密保存密码」开关', remotePage.includes("Text('加密保存密码')")
    && remotePage.includes('Toggle({ type: ToggleType.Switch, isOn: this.savePassword })'));
  ok('保存源时调用 encryptSecret 加密密码', remotePage.includes('pwdEnc = await encryptSecret(this.newPassword);'));
  ok('加密密码写入 WebDavSourceStore.upsert',
    remotePage.includes('new WebDavSource(name, url, username, dir, pwdEnc)')
    && remotePage.includes('await WebDavSourceStore.upsert(ctx, src)'));
  ok('编辑改地址/账号时清理旧稳定键',
    remotePage.includes('this.editingId !== src.id')
    && remotePage.includes('await WebDavSourceStore.remove(ctx, this.editingId)'));
  ok('源列表显示密码加密状态', remotePage.includes("'密码已加密' : '未保存密码'"));
  ok('未保存密码的源可在目录态临时输入连接',
    remotePage.includes("placeholder: '输入 WebDAV 密码'") && remotePage.includes('this.activePassword = v;'));
  ok('SecretVault 使用 HUKS 设备级密钥',
    secretVault.includes("import { huks } from '@kit.UniversalKeystoreKit'")
    && secretVault.includes('huks.generateKeyItem(VAULT_KEY_ALIAS, options)'));
  ok('SecretVault 使用随机 IV + AES-CBC-PKCS7',
    secretVault.includes('generateRandomSync(IV_BYTES)')
    && secretVault.includes('HUKS_PADDING_PKCS7')
    && secretVault.includes('HUKS_MODE_CBC'));
  ok('密文 token 为 base64(IV)|base64(cipher)',
    secretVault.includes('Codec.base64EncodeBytes(iv) + CIPHER_SEPARATOR + Codec.base64EncodeBytes(finishRes.outData)'));
  ok('WebDavSourceStore 持久化键为 webdavSources',
    sourceStore.includes("export const PREF_WEBDAV_SOURCES: string = 'webdavSources'"));
  ok('WebDavSource 稳定键 = md5(url + 账号)',
    sourceStore.includes('return Codec.md5(url.trim() + \'\\u0001\' + username.trim());'));
  ok('WebDavSourceStore 只存密文 pwdEnc，不存明文密码',
    sourceStore.includes("'pwdEnc': s.pwdEnc") && !sourceStore.includes("'password'"));
}

/* ═══════════ 3. 阅读闭环修复 ═══════════ */
{
  ok('本地书类型必须或上 BOOK_TYPE_LOCAL',
    remotePage.includes('| BOOK_TYPE_LOCAL'),
    '漏掉该位会导致阅读时按在线书源取正文、一片空白');
  ok('导入 BOOK_TYPE_LOCAL 常量',
    remotePage.includes('BOOK_TYPE_LOCAL } from \'../core/Book\''));
  ok('按 toc.imageBook 判定漫画/图片书',
    remotePage.includes('toc.imageBook ? BOOK_TYPE_IMAGE : BOOK_TYPE_TEXT'));
  ok('大文件分块写（1MB 独立 ArrayBuffer）',
    remotePage.includes('CHUNK_WRITE_BYTES') && remotePage.includes('chunk.buffer.slice('));
  ok('落地文件名清洗防路径穿越',
    remotePage.includes('replace(/[\\\\/:*?"<>|]/g, \'_\')'));
  ok('目录输入用 normalizeDir 规范化（修复字符串 replace 误用）',
    remotePage.includes('this.newDir = normalizeDir(v);'));
  ok('用 ViewModel 路径工具',
    remotePage.includes('baseNameOf, normalizeDir') && remotePage.includes('normalizeDir(row.path)'));
  ok('已导入书显示「阅读」按钮',
    remotePage.includes("Text('阅读')") && remotePage.includes('this.openReader(row)'));
  ok('已导入书显示「更新」按钮',
    remotePage.includes("Text('更新')") && remotePage.includes('this.importFile(row)'));
  ok('阅读按钮直达 ReaderPage',
    remotePage.includes("url: 'pages/ReaderPage'") && remotePage.includes('bookUrl: this.localPathOf(row.name)'));
  ok('已导入状态整体替换数组触发刷新',
    remotePage.includes('this.importedPaths = paths;') && remotePage.includes('this.importedPaths = this.importedPaths.concat'));
  ok('刷新已导入状态在列目录成功后调用', remotePage.includes('void this.refreshImported();'));
  ok('一键带入备份账号',
    remotePage.includes('applyBackupAccount(') && remotePage.includes("Button('带入备份账号')"));
  ok('密码不写回 webdavPassword 键',
    remotePage.indexOf('AppPrefs.setString(ctx, PREF_WD_BACKUP_PASSWORD') < 0);
  ok('源表单说明密码经 HUKS 加密',
    remotePage.includes('密码 HUKS 加密') && remotePage.includes('保存在系统安全存储中，不落明文'));
}

/* ═══════════ 4. ViewModel 纯逻辑真执行 ═══════════ */
{
  ok('支持 EPUB', R.isBookFile('三体.epub') === true);
  ok('支持 TXT', R.isBookFile('book.txt') === true);
  ok('支持 PDF', R.isBookFile('scan.PDF') === true);
  ok('拒绝图片', R.isBookFile('cover.jpg') === false);
  ok('normalizeDir 去首尾斜杠', R.normalizeDir('///books/nav/') === 'books/nav');
  ok('normalizeDir 折叠 ..', R.normalizeDir('books/../novel/a') === 'novel/a');
  ok('joinDir 正确拼接', R.joinDir('/books/', '/子目录/') === 'books/子目录');
  ok('parentDir 回退上一级', R.parentDir('books/子目录') === 'books');
  ok('parentDir 根目录仍为空', R.parentDir('books') === '');
  ok('breadcrumbsOf 生成面包屑', R.breadcrumbsOf('a/b/c').join('|') === 'a|a/b|a/b/c');
  const rows = [
    new R.RemoteEntryRow('a.epub', 'a.epub', false, 1024),
    new R.RemoteEntryRow('books', 'books', true, 0),
  ];
  const sorted = R.sortEntries(rows);
  ok('目录排在文件前', sorted[0].isDir === true && sorted[1].isDir === false);
  ok('导入标记正确', sorted[1].importable === true && sorted[0].importable === false);
}

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail === 0 ? 0 : 1);
