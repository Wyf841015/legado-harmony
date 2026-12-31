/**
 * 1.5.1 版本号与应用内更新记录守卫。
 *
 * 覆盖：
 *  ① 版本号四处一致（AppScope/app.json5 1.5.1 / 1001501、两份 oh-package.json5、README）
 *  ② ReleaseNotes.ets / README.md / docs/CHANGELOG.md 三处 1.5.1 更新内容一致
 *  ③ 【新增】/【修复】/【优化】三类不加序号，具体内容连续编号
 *  ④ 升级后首次弹窗接线（EntryAbility + MainTabsPage + LaunchNotice + NoticeDialog）
 *  ⑤ 关于页手动查看当前 / 全部版本更新说明入口
 *
 * 运行：node test/release_notes_test.js
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');

const read = (rel) => fs.readFileSync(path.join(__ROOT, rel), 'utf8');
const ETS = 'entry/src/main/ets/';

let pass = 0, fail = 0;
function ok(cond, label, extra) {
  if (cond) { pass++; } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' :
      ' -> ' + (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}
function contains(haystack, needle, label) {
  ok(haystack.indexOf(needle) >= 0, label, '找不到: ' + needle);
}
function between(text, startMark, endMark) {
  const a = text.indexOf(startMark);
  if (a < 0) return '';
  const b = text.indexOf(endMark, a + startMark.length);
  return b < 0 ? text.slice(a) : text.slice(a, b);
}

/** 从 ReleaseNotes.ets 还原 NOTE_130 的纯文本 */
function noteFromEts(src, ver) {
  const startMark = `const NOTE_${ver.replace(/\./g, '')}: string =`;
  const a = src.indexOf(startMark);
  if (a < 0) return '';
  const next = src.indexOf('const NOTE_', a + startMark.length);
  const end = src.indexOf('const NOTES:', a + startMark.length);
  const cut = next >= 0 && (end < 0 || next < end) ? next : end;
  const body = cut < 0 ? src.slice(a) : src.slice(a, cut);
  const joined = body.split('\n')
    .map((l) => l.trim())
    .filter((l) => l.startsWith("'"))
    .map((l) => l.replace(/^\+?\s*'/, '').replace(/'\s*\+?\s*;?\s*$/, ''))
    .join('');
  return joined.replace(/\\n/g, '\n');
}

/** 抽取版本正文里的分类抬头与具体内容（去除编号与标点） */
function parseNotes(body) {
  const cats = [];
  const details = [];
  for (const raw of body.replace(/\r\n/g, '\n').split('\n')) {
    const line = raw.trim();
    const bracket = /^【([^】]+)】$/.exec(line);
    const bold = /^\*\*(新增|修复|优化)\*\*$/.exec(line);
    if (bracket !== null) {
      cats.push(`【${bracket[1]}】`);
    } else if (bold !== null) {
      cats.push(`【${bold[1]}】`);
    } else if (/^\d+\.\s+/.test(line)) {
      details.push(line.replace(/^\d+\.\s+/, '').replace(/[；。]$/, ''));
    }
  }
  return { cats, details };
}

function main() {
  const appJson5 = read('AppScope/app.json5');
  const rootPkg = read('oh-package.json5');
  const entryPkg = read('entry/oh-package.json5');
  const readme = read('README.md');
  const changelog = read('docs/CHANGELOG.md');
  const releaseNotes = read(ETS + 'utils/ReleaseNotes.ets');
  const launchNotice = read(ETS + 'utils/LaunchNotice.ets');
  const noticeDialog = read(ETS + 'utils/NoticeDialog.ets');
  const entryAbility = read(ETS + 'entryability/EntryAbility.ets');
  const mainTabs = read(ETS + 'pages/MainTabsPage.ets');
  const aboutPage = read(ETS + 'pages/AboutPage.ets');

  console.log('\n[1] 版本号一致');
  contains(appJson5, '"versionCode": 1001501', 'versionCode 升到 1001501');
  contains(appJson5, '"versionName": "1.5.1"', 'versionName 升到 1.5.1');
  contains(rootPkg, '"version": "1.5.1"', '根 oh-package 版本 1.5.1');
  contains(entryPkg, '"version": "1.5.1"', 'entry oh-package 版本 1.5.1');
  contains(readme, '| 版本 | 1.5.1 |', 'README 现状版本 1.5.1');
  ok(!appJson5.includes('1.5.0') && !rootPkg.includes('1.5.0') && !entryPkg.includes('1.5.0'),
    '版本文件无 1.5.0 残留');
  contains(releaseNotes, "'1.5.1': NOTE_151", '更新记录注册 1.5.1');
  contains(releaseNotes, "'1.5.0': NOTE_150", '更新记录保留 1.5.0');
  contains(releaseNotes, "const VERSION_ORDER: string[] = ['1.5.1', '1.5.0', '1.4.0', '1.3.1', '1.3.0', '1.2.0']",
    '全部版本顺序包含 1.5.1、1.5.0、1.4.0、1.3.1、1.3.0 与 1.2.0');

  console.log('\n[2] 应用内更新记录与文档一致');
  const etsBody = noteFromEts(releaseNotes, '1.5.1');
  const readmeBody = between(readme, '### 1.5.1', '### 1.5.0');
  const changeBody = between(changelog, '## 1.5.1 更新', '## 1.5.0 更新').split('施工记录')[0];
  const etsParsed = parseNotes(etsBody);
  const readmeParsed = parseNotes(readmeBody);
  const changeParsed = parseNotes(changeBody);

  ok(etsParsed.cats.length === 3, '应用内更新记录恰好 3 类', etsParsed.cats);
  ok(readmeParsed.cats.length === 3, 'README 恰好 3 类', readmeParsed.cats);
  ok(changeParsed.cats.length === 3, 'CHANGELOG 恰好 3 类', changeParsed.cats);
  ok(JSON.stringify(etsParsed.cats) === JSON.stringify(['【新增】', '【修复】', '【优化】']),
    '类别顺序为新增 / 修复 / 优化');
  ok(JSON.stringify(etsParsed.cats) === JSON.stringify(readmeParsed.cats) &&
    JSON.stringify(etsParsed.cats) === JSON.stringify(changeParsed.cats),
    '三处类别抬头一致');
  ok(etsParsed.details.length >= 9, '具体内容不少于 9 条', etsParsed.details.length);
  ok(JSON.stringify(etsParsed.details) === JSON.stringify(readmeParsed.details),
    '应用内更新记录与 README 具体内容逐条一致');
  ok(JSON.stringify(etsParsed.details) === JSON.stringify(changeParsed.details),
    '应用内更新记录与 CHANGELOG 具体内容逐条一致');

  // 分类抬头不加序号 + 加粗
  const readmeNorm = readmeBody.replace(/\r\n/g, '\n');
  const changeNorm = changeBody.replace(/\r\n/g, '\n');
  for (const cat of ['新增', '修复', '优化']) {
    ok(readmeNorm.includes(`**${cat}**\n`), `README **${cat}** 加粗且无序号`);
    ok(changeNorm.includes(`**${cat}**\n`), `CHANGELOG **${cat}** 加粗且无序号`);
  }
  ok(!/^\s*\d+\.\s*【(新增|修复|优化)】/m.test(etsBody), '应用内分类抬头不参与编号');
  ok(etsBody.includes('【新增】\n1. '), '应用内具体内容带序号');
  ok(etsBody.includes('1.5.1 更新内容：\n'), '应用内首行版本副标题正确');

  console.log('\n[3] 首弹机制与弹窗格式');
  contains(launchNotice, 'release_notes_seen_${version}', '按版本号落盘已读标记');
  contains(launchNotice, 'let launchNoticeShowing: boolean = false;', '弹窗单飞防重');
  contains(launchNotice, 'AppPrefs.getNumber(ctx, ackKey, 0)', '启动时检查是否已读');
  contains(launchNotice, 'AppPrefs.setNumber(ctx, ackKey, 1)', '弹出前先落盘已读');
  contains(launchNotice, 'openNoticeDialog(uiContext, \'版本更新\', releaseNotesFor(version))',
    '按版本取更新说明并弹窗');
  contains(noticeDialog, 'export function buildNoticeItems(lines: string[]): NoticeItem[]',
    '存在分类/内容拆分函数');
  contains(noticeDialog, 'return /^【[^】]+】$/.test(line.trim());', '识别【新增】/【修复】/【优化】分类');
  contains(noticeDialog, '.fontWeight(FontWeight.Bold)', '分类抬头加粗');
  contains(noticeDialog, 'Text(`${item.order}.`)', '具体内容自动编号');
  contains(entryAbility, "import { showLaunchNotices } from '../utils/LaunchNotice';",
    'EntryAbility 导入首弹入口');
  contains(entryAbility, 'showLaunchNotices(win.getUIContext(), this.context)',
    '窗口就绪后触发首弹');
  contains(mainTabs, 'showLaunchNotices(this.getUIContext(), getContext(this))',
    '首页兜底触发首弹（内部单飞防重）');

  console.log('\n[4] 关于页手动查看入口');
  contains(aboutPage, "import { allReleaseNotes, releaseNotesFor } from '../utils/ReleaseNotes';",
    '关于页导入更新记录');
  contains(aboutPage, "import { showTextDialog } from '../utils/LaunchNotice';",
    '关于页导入说明弹窗');
  contains(aboutPage, 'showTextDialog(this.getUIContext(), `版本更新 ${this.versionName}`',
    '关于页可查看当前版本更新说明');
  contains(aboutPage, "showTextDialog(this.getUIContext(), '更新说明（全部版本）', allReleaseNotes(), true)",
    '关于页可查看全部版本更新说明');

  console.log(`\n通过 ${pass}，失败 ${fail}`);
  if (fail > 0) { process.exitCode = 1; }
}

main();
