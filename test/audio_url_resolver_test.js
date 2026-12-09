/**
 * 有声书源播放地址解析单测（net/AudioUrlResolver.ets）。
 *
 * 对齐 legado 上游 AudioPlay.loadPlayUrl 语义：
 *   · 音频章节的播放地址 = ruleContent.content 的解析结果（不是 chapter.url）
 *   · 歌词 = ruleContent.subContent 的结果，写进 chapter.variable["lyric"]
 *   · 音频正文不做 HTML 净化；解析出整页 HTML 视为失败
 * 运行：node test/audio_url_resolver_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const { resolveFromHtml } = loadEts('net/AudioUrlResolver.ets');
const { BookSource } = loadEts('core/BookSource.ets');
const { BookChapter } = loadEts('core/BookChapter.ets');

const PAGE = 'https://audio.example.com/chapter/1.html';

function source(contentRule, subRule) {
  const s = new BookSource();
  s.bookSourceUrl = 'https://audio.example.com';
  s.bookSourceName = '测试音频源';
  s.ruleContent.content = contentRule;
  s.ruleContent.subContent = subRule === undefined ? '' : subRule;
  return s;
}
function chapter() {
  const c = new BookChapter();
  c.url = PAGE;
  c.title = '第1集';
  return c;
}

function main() {
  console.log('\n[1] JSON 音频 API：content 取播放地址');
  {
    const html = '{"url":"https://cdn.example.com/a.mp3","lyric":"[00:00]第一行\\n[00:05]第二行"}';
    const r = resolveFromHtml(html, PAGE, source('$.url', '$.lyric'), chapter(), null);
    eq(r.playUrl, 'https://cdn.example.com/a.mp3', 'JSON 规则取到播放地址');
    eq(r.lyric, '[00:00]第一行\n[00:05]第二行', 'subContent 取到歌词');
  }

  console.log('\n[2] 相对地址补全');
  {
    const html = '{"url":"/media/b.m4a"}';
    const r = resolveFromHtml(html, PAGE, source('$.url'), chapter(), null);
    eq(r.playUrl, 'https://audio.example.com/media/b.m4a', '根相对地址按章节页补全');
  }

  console.log('\n[3] 歌词写回 chapter.variable');
  {
    const c = chapter();
    const html = '{"url":"https://cdn.example.com/c.mp3","lyric":"歌词内容"}';
    const r = resolveFromHtml(html, PAGE, source('$.url', '$.lyric'), c, null);
    eq(r.lyric, '歌词内容', '返回歌词文本');
    eq(c.variableMap().get('lyric'), '歌词内容', 'chapter.variable["lyric"] 已写入');
  }

  console.log('\n[4] JS 规则：拼接/变换 URL');
  {
    const html = '{"id":"12345"}';
    const r = resolveFromHtml(html, PAGE,
      source('<js>"https://cdn.example.com/" + result + ".mp3"</js>'), chapter(), null);
    // result 是整份 JSON 内容，JS 里可取对象；用包含判断避免绑定形式细节
    ok(r.playUrl.length > 0 && r.playUrl.indexOf('cdn.example.com') >= 0,
      'JS 规则产出播放地址', JSON.stringify(r.playUrl));
  }

  console.log('\n[5] 失败与兜底');
  {
    const r0 = resolveFromHtml('', PAGE, source('$.url'), chapter(), null);
    eq(r0.playUrl, '', '空 HTML → 空地址');
    const r1 = resolveFromHtml('{}', PAGE, source(''), chapter(), null);
    eq(r1.playUrl, '', '无正文规则 → 空地址');
    const html = '<!doctype html><html><body>no rule match</body></html>';
    const r2 = resolveFromHtml(html, PAGE, source('body@html'), chapter(), null);
    eq(r2.playUrl, '', '解析出整页 HTML → 视为失败，不当作地址');
  }

  console.log('\n[6] CSS 规则（播放页 audio 标签）');
  {
    const html = '<audio src="https://cdn.example.com/d.mp3" controls></audio>';
    const r = resolveFromHtml(html, PAGE, source('audio@src'), chapter(), null);
    eq(r.playUrl, 'https://cdn.example.com/d.mp3', 'audio 标签 src 作为播放地址');
  }

  report('AudioUrlResolver 音频源解析');
}
main();
