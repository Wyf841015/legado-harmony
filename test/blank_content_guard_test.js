/**
 * 「正文只有标题 + <p></p>」故障的两个判定回归。
 *
 * 真机现场（松鹤阅读 / QQ 阅读 API 书源，bookid=1100468914）：
 *   · DB 目录只剩 1 个占位章，标题是详情页 lastChapter「手游·角色传记（下）」，
 *     URL body 里 `"ChapterSeqNo": []` 空数组；
 *   · 用空 seq 请求 → `{"ret":0,"data":{}}`；
 *   · 正文规则 `<p>{{$.data.Content[0].Content}}</p>` 取值失败但模板外壳吐出 `<p></p>`；
 *   · 旧判空只认 `<!doctype`/`<html`，`<p></p>` 逃过 → 写进缓存 → 界面显示空标签。
 *
 * 本测试覆盖两处修复判定（都是 ReadBookViewModel 的静态方法，Node 可直接跑）：
 *   · isBlankHtmlShell  —— 空 HTML 外壳识别（不误伤纯图片章）
 *   · isPlaceholderToc  —— 占位章脏目录识别（不误伤合法单章 / 带值 body）
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const VM = loadEts('viewmodel/ReadBookViewModel.ets').ReadBookViewModel;
const { BookChapter } = loadEts('core/BookChapter.ets');

function blank(text) { return VM.isBlankHtmlShell(text); }

function main() {
  console.log('\n[A] isBlankHtmlShell —— 空 HTML 外壳');

  // 真机现象的那一个
  ok(blank('<p></p>'), '<p></p> 判为空外壳');
  ok(blank(''), '空串判为空外壳');

  // 嵌套 / 空白 / 实体
  ok(blank('<div><p></p></div>'), '嵌套空标签判为空');
  ok(blank('<p> </p>'), '纯空格空标签判为空');
  ok(blank('<br/>'), '纯 br 判为空');
  ok(blank('<p>&nbsp;</p>'), '&nbsp; 空标签判为空（去实体顺序回归）');
  ok(blank('<div><p>&nbsp;</p></div>'), '嵌套 + 实体判为空');
  ok(blank('  \n <p></p>  '), '带外围空白判为空');

  // 反例：这些绝不能判空（否则误伤真实正文 / 图片章）
  ok(!blank('<p>正文内容在此</p>'), '有文字不判空');
  ok(!blank('<div>第一章 正文</div><p>更多</p>'), '多段文字不判空');
  ok(!blank('<p><img src="a.jpg"></p>'), '纯图片章不判空');
  ok(!blank('<p><video src="a.mp4"></video></p>'), '视频章不判空');
  ok(!blank('<p>实</p><p></p>'), '部分段落为空但整体有正文不判空');

  console.log('\n[B2] stripHtmlIfNeeded —— 裸闭合标签也要清洗');
  {
    const vm = new VM();
    // 真机现象：JSON 书源 `<p>{{content}}</p>`，content 自带 </p>，旧触发条件
    // 只认带空格的 `<p `，导致整段不清洗，末尾显示字面 </p>。
    eq(vm.stripHtmlIfNeeded('<p>第一段</p><p>第二段</p>'), '第一段\n第二段',
      '裸 <p>/</p> 触发清洗并分段');
    eq(vm.stripHtmlIfNeeded('正文里有个 </p> 残留'), '正文里有个 \n 残留',
      '正文中孤立 </p> 也被清掉');
    ok(vm.stripHtmlIfNeeded('纯文本没有标签，含 < 和 > 符号').indexOf('没有标签') >= 0,
      '无 HTML 标记的纯文本原样保留');
  }

  console.log('\n[B] isPlaceholderToc —— 占位章脏目录');

  function chapter(url) {
    const c = new BookChapter();
    c.url = url;
    return c;
  }

  // 真机那条占位章 URL（带换行 + 空数组）
  const dirtyUrl = 'https://novel.html5.qq.com/be-api/content/ads-read,{\n'
    + '\t"method": "POST",\n'
    + '\t"body": {"Scene": "chapter", "ContentAnchorBatch": [{\n'
    + '\t\t"BookID": "1100468914",\n'
    + '\t\t"ChapterSeqNo": []\n'
    + '\t}]}\n'
    + '}';
  ok(VM.isPlaceholderToc([chapter(dirtyUrl)]), '真机占位章 URL 被识别');

  // 空数组带空白
  ok(VM.isPlaceholderToc([chapter('https://a.com/x,{"body":{"ids":[ ]}}')]),
    '空数组带空白也被识别');

  // 反例
  ok(!VM.isPlaceholderToc([chapter('https://a.com/x')]), '纯 URL 不误判');
  ok(!VM.isPlaceholderToc([chapter('https://a.com/x,{"body":{"ids":[1]}}')]),
    'body 有值不误判');
  ok(!VM.isPlaceholderToc([
    chapter('https://a.com/x,{"body":{"ids":[]}}'),
    chapter('https://a.com/y'),
  ]), '多章目录不误判（判据要求恰好 1 章）');

  report();
}

main();
