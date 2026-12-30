/**
 * AnalyzeRule 规则串语法测试（对照 legado 的 RuleAnalyzer / AnalyzeRule）。
 *
 * 这是「书源解析」最外层、也最影响体感的一层：`@` 串联、`##` 正则替换、
 * `&&/||/%%/!/-/+` 组合、`@put/@get` 变量、`{{}}` 内嵌、`<js>` / `@js:` 两种 JS 形态。
 *
 * 运行：node test/rule_analyzer_semantics_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const HTML = '<html><body>'
  + '<div class="list">'
  + '<div class="item" data-id="1">甲<b>副</b></div>'
  + '<div class="item" data-id="2">乙</div>'
  + '<div class="item" data-id="3">丙</div>'
  + '</div>'
  + '<p class="desc">第一段</p><p class="desc">第二段</p>'
  + '<a href="https://x.com/book/12">链</a>'
  + '</body></html>';

const JSONC = '{"data":{"list":[{"name":"书A","n":1},{"name":"书B","n":2}]},"code":0}';

const evaluator = new SyncJsEvaluator(false);

function rule(content, isJson) {
  const r = new AnalyzeRule(evaluator);
  r.setContent(content === undefined ? HTML : content, 'https://x.com');
  return r;
}

function main() {
  /* ── ① @ 串联：class → 属性 / 文本 / html ── */
  console.log('\n[1] @ 串联取值');
  eq(rule().getString('.item@text'), '甲副\n乙\n丙', '@text 合并多结果');
  eq(rule().getString('.item@data-id'), '1\n2\n3', '@属性名');
  eq(rule().getString('.item@ownText'), '甲\n乙\n丙', '@ownText 不含子元素');
  ok(rule().getString('.item@html').indexOf('<b>副</b>') >= 0, '@html 保留内层标签');
  eq(rule().getString('.item.0@text'), '甲副', '.0 下标');
  eq(rule().getString('.item[0]@text'), '甲副', '[0] 下标');
  eq(rule().getStringList('.item@text'), ['甲副', '乙', '丙'], 'getStringList');

  /* ── ② ## 正则替换 ── */
  console.log('\n[2] ## 正则替换');
  eq(rule().getString('.desc@text##第.段##X'), 'X\nX', '##正则##替换');
  eq(rule().getString('.desc@text##(第)(.)段##$1-$2'), '第-一\n第-二', '##反向引用 $1 $2');
  eq(rule().getString('.desc@text##第[一二]段##'), '\n', '##替换为空');

  /* ── ③ 组合规则 ── */
  console.log('\n[3] && || %% ! - +');
  eq(rule().getString('.desc@text&&.desc@text'), '第一段\n第二段\n第一段\n第二段', '&& 合并两段结果');
  eq(rule().getString('.nonexist@text||.desc@text'), '第一段\n第二段', '|| 前段为空时用后段');
  eq(rule().getString('.item@text%%.item@data-id'), '甲副\n乙\n丙\n1\n2\n3', '%% 交叉合并');
  eq(rule().getString('.item@text##副'), '甲\n乙\n丙', '- 排除：后缀正则过滤'); 

  /* ── ④ @put / @get / {{}} ── */
  console.log('\n[4] 变量与内嵌');
  {
    // @put 的值必须是**合法 JSON**（legado 对宽松写法只在 debug 里打警告）
    const r = rule();
    const got = r.getString('.item@put:{"k":".item@data-id"}@text');
    eq(r.getString('@get:{k}'), '1\n2\n3', '@put 写入后 @get 能取到');
    eq(got, '甲副\n乙\n丙', '@put 段本身不参与结果拼接');
    // 宽松写法 {k:rule}（key 不带引号）→ 走 legado 的宽松解析（GSON 宽松模式），**能**写入。
    // 真实书源在用这种写法：`@put:{bookid:"div@data-novel-id"}`（NovelBin / Scribblehub）。
    // 单引号值 / 裸值 / 多键
    {
      const multi = rule();
      multi.getString(".item@put:{a:'.item@data-id',b:.item@data-id}@text");
      eq(multi.getString('@get:{a}'), '1\n2\n3', "宽松 @put：单引号值");
      eq(multi.getString('@get:{b}'), '1\n2\n3', '宽松 @put：裸值');
    }
    const loose = rule();
    loose.getString('.item@put:{k:.item@data-id}@text');
    eq(loose.getString('@get:{k}'), '1\n2\n3', '宽松 @put（key 不带引号）也能写入');
  }
  eq(rule(JSONC, true).getString('{{$.code}}'), '0', '{{}} 段按 JS 求值');
  // 真机回归（松鹤阅读 API 书源）：目录 chapterUrl 把章节号内嵌进请求体
  // `url,{"body":{"ChapterSeqNo":[{{$.serialID}}]}}`。这种规则是相对于「当前元素」
  // 求值的：getString(rule, element) 时 {{$.serialID}} 必须取该元素的字段。
  // 旧实现 evalJsParam 里 getString(param, null) 丢了 element，退回整份文档根 →
  // 求值为空 → `[]` → 正文接口 data:{} → 用户只看到标题 + <p></p>。
  {
    const r = rule(JSONC, true);
    const elem = JSON.parse('{"serialID":7,"serialName":"第七章"}');
    eq(r.getString('api,{"body":{"seq":[{{$.serialID}}]}}', elem),
      'api,{"body":{"seq":[7]}}', 'URL 选项体内 {{$.字段}} 必须用当前元素求值');
    eq(r.getString('x{{$.serialID}}y', elem), 'x7y', '普通模板串内插也用当前元素');
    eq(r.getString('api?seq={{$.serialID}}&name={{$.serialName}}', elem),
      'api?seq=7&name=第七章', '多个内嵌字段都取当前元素');
  }
  // 注意：`{{}}` 不是 legado 的规则内插值语法（AppPattern.EXP_PATTERN 只在 AnalyzeUrl 侧用到），
  // 所以路径里出现 {{}} 会原样保留 —— 这是与参考实现一致的现状，不是缺口。
  eq(rule(JSONC, true).getString('$.data.list[{{$.code}}].name'), '$.data.list[0].name',
    '路径内 {{}} 不插值（legado 同样不支持）');

  /* ── ⑤ 自动识别 & 显式前缀 ── */
  console.log('\n[5] 前缀与自动识别');
  eq(rule().getString('//div[@class="item"]/@data-id'), '1\n2\n3', '// 自动按 XPath');
  eq(rule(JSONC, true).getString('$.data.list[*].name'), '书A\n书B', '$. 自动按 JSONPath');
  eq(rule().getString('@css:.item@text'), '甲副\n乙\n丙', '@css: 前缀');
  eq(rule().getString('@xpath://div[@class="item"]/@data-id'), '1\n2\n3', '@xpath: 前缀');
  eq(rule(JSONC, true).getString('@json:$.data.list[*].name'), '书A\n书B', '@json: 前缀');
  eq(rule().getString('@@.item@text'), '甲副\n乙\n丙', '@@ 强制当 HTML 解析');

  /* ── ⑥ 两种 JS 形态（legado 里都很常见） ── */
  console.log('\n[6] <js> 与 @js:');
  eq(rule().getString('<js>1+1</js>'), '2', '整条 <js> 规则');
  {
    // result 就是当前 content（这里是整段 HTML）——用长度断言避免把夹具大小写死
    const len = rule().getString('<js>String(result).length+""</js>');
    eq(len, String(HTML.length), '<js> 里 result = 当前 content');
    // <js> 里可直接处理 result
    eq(rule().getString('<js>String(result).indexOf("第一段")>=0 ? "命中" : "未命中"</js>'), '命中',
      '<js> 里可对 result 做判断');
  }
  eq(rule().getString(".desc@text@js:result+'!'"), '第一段\n第二段!', '@js: 后缀');
  eq(rule(JSONC, true).getString('$.data.list[*].name@js:result.replace(/\\n/g,",")'), '书A,书B',
    '@js: 接在 JSONPath 之后');

  /* ── ⑥b 纯对象内容上的多段链（真源回归：松鹤阅读 bookUrl → 详情 502） ── */
  console.log('\n[6b] 纯对象 + 多段规则（JSON 取值 → JS 变换 → URL 模板）');
  {
    // 搜索结果是 JSON 数组里的一条对象；规则要把它变成详情 API 地址。
    // 旧实现「纯对象只认首段」会让 bookUrl 停在 "468914"，被拼成搜索域名下的
    // 相对地址 → 详情 502。多段必须逐段串联，上一段 result 传给下一段。
    const ITEM = JSON.parse('{"author":"天蚕土豆","bid":"468914","title":"斗破苍穹"}');
    const r = new AnalyzeRule(evaluator);
    r.setContent(JSON.stringify({ booklist: [ITEM] }),
      'https://newopensearch.reader.qq.com/wechat?keyword=斗破', true);
    const chain = '$.bid\n<js>1100000000+parseInt(result)</js>\n' +
      'https://bookshelf.html5.qq.com/qbread/api/novel/intro-info?bookid={{result}}';
    eq(r.getString(chain, ITEM),
      'https://bookshelf.html5.qq.com/qbread/api/novel/intro-info?bookid=1100468914',
      '纯对象多段链：JSON→JS→URL 模板完整串联');
    eq(r.getAbsoluteUrl(r.getString(chain, ITEM).trim()),
      'https://bookshelf.html5.qq.com/qbread/api/novel/intro-info?bookid=1100468914',
      '绝对地址补全不再退回搜索域名');
    // 单段纯对象仍按键值直取，不能被多段流水线误伤
    eq(r.getString('$.bid', ITEM), '468914', '纯对象单段仍是键值直取');
  }

  /* ── ⑥c 规则前导 `-` / `+` 控制符（真源回归） ── */
  console.log('\n[6c] 前导 - / + 控制符');
  {
    // 上游约定列表规则开头的 `-` 表示倒序、`+` 正序，前缀本身不属于规则。
    // 但真实书源把它写进了搜索/目录/字段等任意规则字段，入口未必都剥过；
    // 引擎在分段入口统一剥一个字符，否则 CSS/XPath/JSONPath/JS 整条求值为空。
    const PH = '<html><body>'
      + '<div class="bookbox"><span class="bookname">书A</span></div>'
      + '<div class="bookbox"><span class="bookname">书B</span></div>'
      + '<div class="listmain"><dd><a href="/c/1">第一章</a></dd><dd><a href="/c/2">第二章</a></dd></div>'
      + '<ul class="mulu"><li><a href="/m/1">序章</a></li></ul>'
      + '</body></html>';
    const PJ = JSON.stringify({
      data: {
        bookList: [{ name: '书A', url: '/b/1' }, { name: '书B', url: '/b/2' }],
        comic_chapter: [{ name: '第1话', url: '/c/1' }, { name: '第2话', url: '/c/2' }],
      },
    });
    const pr = new AnalyzeRule(evaluator);
    pr.setContent(PH, 'https://x.com');
    eq(pr.getElements('+@css:.bookbox').length, 2, '+@css 搜索列表可解析');
    eq(pr.getString('+@css:.bookbox@text'), '书A\n书B', '+@css 字段取值');
    eq(pr.getStringList('+@css:.listmain dd a@text'), ['第一章', '第二章'], '+@css 目录列表');
    eq(pr.getStringList('+//ul[@class="mulu"]/li/a'), ['序章'], '+//XPath 目录列表');
    eq(pr.getString('+@css:.bookbox@text##书A##书B'), '书B\n书B', '+@css 后接 ## 替换');
    eq(pr.getString('+ @css:.bookbox@text'), '书A\n书B', '+ 后允许空白');
    eq(pr.getString('-@css:.bookbox@text'), '书A\n书B', '-@css 字段取值');
    eq(pr.getString('-@js:result.length'), String(PH.length), '-@js 整段 JS');
    eq(pr.getString('+@js:result.length'), String(PH.length), '+@js 整段 JS');
    eq(pr.getString('-<js>result.length</js>'), String(PH.length), '-<js> 整段 JS');

    const pj = new AnalyzeRule(evaluator);
    pj.setContent(PJ, 'https://x.com', true);
    eq(pj.getElements('-@JSon:$.data.bookList').length, 2, '-@JSon 搜索列表');
    eq(pj.getStringList('-$.data.comic_chapter.*').length, 2, '-JSONPath 目录列表');
    eq(pj.getStringList('$.data.comic_chapter.*').length, 2, '无前缀 JSONPath 对照');
    eq(pj.getString('-@js:result.length'), String(PJ.length), 'JSON 内容上的 -@js');
  }

  /* ── ⑦ 边界 ── */
  console.log('\n[7] 边界与容错');
  eq(rule().getString(''), '', '空规则 → 空串');
  eq(rule().getString('.nonexist@text'), '', '选择器无命中 → 空串');
  eq(rule().getStringList('.nonexist@text').length, 0, '无命中时列表为空');
  eq(rule().getString('@js:').length >= 0, true, '空 @js: 段不抛错');
  {
    const r = rule();
    const before = r.getString('.item@text');
    r.setContent('<div class="item">换了</div>', 'https://y.com');
    eq(r.getString('.item@text'), '换了', 'setContent 后按新内容解析');
    ok(before !== '换了', 'setContent 前的结果不同');
  }

  // 在线体检真机 OOM：病态书源让 indexOf 在 1.6 亿字符上复制出 300MB 连续 buffer。
  // 超长扫描必须走安全兜底，不能让原生字符串方法把进程打挂。
  {
    const huge = 'x'.repeat(4 * 1024 * 1024 + 1);
    eq(rule(huge).getString('<js>result.indexOf("缺")</js>'), '-1', '超长 indexOf 安全返回 -1');
    eq(rule(huge).getString('<js>result.lastIndexOf("缺")</js>'), '-1', '超长 lastIndexOf 安全返回 -1');
    eq(rule(huge).getString('<js>result.includes("缺")</js>'), 'false', '超长 includes 安全返回 false');
  }

  report('AnalyzeRule 规则串');
}

main();
