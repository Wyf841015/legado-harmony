/**
 * 猫耳FM音频书源规则端到端验证（用真实抓取的 JSON 数据）。
 * 运行：node test/maoer_source_e2e.js
 */
'use strict';
const U = require('./rule_test_util');
const fs = require('fs');
const path = require('path');

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name + (extra ? ' -> ' + extra : '')); }
}

const srcJson = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'maoer_audio_source.json'), 'utf8'))[0];
const { AnalyzeRule } = U.loadEts('rule/engine/AnalyzeRule.ets');

function ruleFor(json) {
  const a = new AnalyzeRule(null);
  a.setContent(typeof json === 'string' ? json : JSON.stringify(json), 'https://www.missevan.com/');
  return a;
}

console.log('== 1. 搜索规则 ==');
{
  const search = JSON.parse(fs.readFileSync('/tmp/s.json', 'utf8'));
  const a = ruleFor(search);
  const items = a.getElements(srcJson.ruleSearch.bookList);
  ok('bookList 解析出书籍列表', items.length >= 2, '实际 ' + items.length);
  if (items.length > 0) {
    const it = items[0];
    const name = a.getString(srcJson.ruleSearch.name, it);
    ok('name = 斗破苍穹', name.indexOf('斗破苍穹') >= 0, name);
    const bookUrl = a.getString(srcJson.ruleSearch.bookUrl, it);
    ok('bookUrl 带 drama_id', bookUrl.indexOf('drama_id=51060') >= 0, bookUrl);
    const intro = a.getString(srcJson.ruleSearch.intro, it);
    ok('intro 取到简介', intro.length > 10, intro.slice(0, 30));
  }
}

console.log('\n== 2. 详情规则 ==');
{
  const detail = JSON.parse(fs.readFileSync('/tmp/d.json', 'utf8'));
  const a = ruleFor(detail);
  const name = a.getString(srcJson.ruleBookInfo.name);
  ok('详情 name = 斗破苍穹', name.indexOf('斗破苍穹') >= 0, name);
  const intro = a.getString(srcJson.ruleBookInfo.intro);
  ok('详情 intro 取到', intro.length > 10, intro.slice(0, 30));
}

console.log('\n== 3. 目录规则 ==');
{
  const detail = JSON.parse(fs.readFileSync('/tmp/d.json', 'utf8'));
  const a = ruleFor(detail);
  const eps = a.getElements(srcJson.ruleToc.chapterList);
  ok('chapterList 解析出 675 集', eps.length === 675, '实际 ' + eps.length);
  if (eps.length > 0) {
    const cn = a.getString(srcJson.ruleToc.chapterName, eps[0]);
    ok('chapterName 取到', cn.length > 0, cn);
    const cu = a.getString(srcJson.ruleToc.chapterUrl, eps[0]);
    ok('chapterUrl 带 soundid=5483635', cu.indexOf('soundid=5483635') >= 0, cu);
  }
}

console.log('\n== 4. 正文规则（拿 m3u8 直链）==');
{
  const sound = JSON.parse(fs.readFileSync('/tmp/sound.json', 'utf8'));
  const a = ruleFor(sound);
  const url = a.getString(srcJson.ruleContent.content);
  ok('content 取到 m3u8 直链', url.indexOf('hls.m3u8') >= 0, url.slice(0, 80));
}

console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
process.exit(fail === 0 ? 0 : 1);
