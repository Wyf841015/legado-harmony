/**
 * 真实书源规则的**端到端**验证（第三轮核对的第二半）。
 *
 * 编译审计只证明「能解析」，不证明「能求值」。这里直接从语料里抄真实规则，
 * 配一份结构对应的内容，跑我们真正的 AnalyzeRule，断言输出。
 *
 * 语料来源：
 *   Orokapei/BookSource、rektpartyaftermath/Legado-booksource-collection、
 *   legado 自带 defaultData/bookSources.json
 * 每条用例都标注了出自哪个书源、哪个字段 —— 便于回查。
 *
 * 运行：node test/rule_real_source_e2e.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const evaluator = new SyncJsEvaluator(false);

/** java.net.URLEncoder 的保留字符集（与 JavaBridge 内一致） */
const FORM_SAFE = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-*_';

function rule(content, isJson) {
  const r = new AnalyzeRule(evaluator);
  r.setContent(content, 'https://site.com/book/1');
  return r;
}

/** 元素上下文：列表规则选中的元素里再求值（书源 chapterName/bookUrl 的真实用法） */
function ruleIn(content, ctx) {
  const outer = new AnalyzeRule(evaluator);
  outer.setContent(content, 'https://site.com/book/1');
  const els = outer.getElements(ctx);
  if (els.length === 0) {
    throw new Error('ctx 未命中：' + ctx);
  }
  const r = new AnalyzeRule(evaluator);
  r.setContent(els[0], 'https://site.com/book/1');
  return r;
}

/**
 * 用例：{from, field, rule, content, json, expect}
 * content 用最小但结构对应的夹具 —— 规则里的选择器/路径必须真命中。
 */
const CASES = [
  {
    from: '笔趣阁(xbiquge.so)', field: 'ruleBookInfo.kind',
    rule: '{{@css:meta[property="og:novel:status"] @content}}\n{{@css:meta[property="og:novel:category"] @content}}',
    content: '<html><head><meta property="og:novel:status" content="连载中">'
      + '<meta property="og:novel:category" content="玄幻"></head><body></body></html>',
    expect: '连载中\n玄幻',
    note: '{{内嵌规则}} × 2 拼接（legado 的 innerRule 用法）',
  },
  {
    from: '笔趣阁(xbiquge.so)', field: 'ruleBookInfo.lastChapter',
    rule: '{{@css:meta[property="og:novel:latest_chapter_name"] @content}}'
      + '({{@css:meta[property="og:novel:update_time"] @content}})',
    content: '<html><head><meta property="og:novel:latest_chapter_name" content="第99章">'
      + '<meta property="og:novel:update_time" content="2026-12-04"></head></html>',
    expect: '第99章(2026-12-04)',
    note: '{{}} 与字面文本混排',
  },
  {
    from: '起点中文网', field: 'ruleToc.chapterName',
    rule: '@css:a @text',
    content: '<html><body><div id="list"><a href="/c/1">第一章 起点</a><a href="/c/2">第二章</a></div></body></html>',
    expect: '第一章 起点\n第二章',
    note: '前缀后的分段符前有空格（真实写法）',
  },
  {
    from: '🎇 WTR-LAB', field: 'ruleBookInfo.coverUrl',
    rule: "//script[@id='__NEXT_DATA__']/text()<js>\n"
      + 'const json = JSON.parse(result);\n'
      + 'result = json.props.pageProps.serie.serie_data.data.image;\n'
      + '</js>',
    content: '<html><body><script id="__NEXT_DATA__" type="application/json">'
      + '{"props":{"pageProps":{"serie":{"serie_data":{"data":{"image":"https://cdn/i.jpg"}}}}}}'
      + '</script></body></html>',
    expect: 'https://cdn/i.jpg',
    note: 'XPath + 多行 <js>（内含 JSON.parse / 点链）',
  },
  {
    from: '🎇 WTR-LAB', field: 'ruleToc.chapterName',
    rule: '#{{$.order}} - {{$.title}}<js>\n'
      + "function toTitleCase(s) {\n"
      + "  const lowers = ['a','an','and','the','of'];\n"
      + "  return s.split(' ').map(function(w, i, a) {\n"
      + '    if (i === 0 || lowers.includes(w) || (w.match(/[A-Z]/g)||[]).length >= 2) {\n'
      + '      return w;\n'
      + '    }\n'
      + '    return w.charAt(0).toUpperCase() + w.slice(1);\n'
      + "  }).join(' ');\n"
      + '}\n'
      + 'result = result.replace(/^#\\d+ - /, "");\n'
      + 'toTitleCase(result);\n'
      + '</js>',
    json: { order: 3, title: 'the lord of the rings' },
    expect: 'the Lord of the Rings',
    note: 'JSONPath → {{}} → 多行 <js>（JS 里含 || 与数组字面量）；'
      + '首词不转大小写是该书源自己的规则逻辑',
  },
  {
    from: '快眼看书botaodz', field: 'ruleToc.chapterName / chapterUrl',
    // 真实写法：列表规则选中 <a> 后，字段规则只写裸 `text` / 裸 `href`。
    // legado 的单段规则语义 = 对当前元素取字段/属性（getResultResult 的 when + attr 兜底）。
    rule: 'text',
    ctx: 'class.hide@tag.a',
    content: '<html><body><div class="hide"><a href="/c/1">第一章</a>'
      + '<a href="/c/2">第二章</a></div></body></html>',
    expect: '第一章',
    note: '裸 text：单段规则当字段（原来被当标签选择器 → 恒空）',
  },
  {
    from: '快眼看书botaodz', field: 'ruleToc.chapterUrl',
    rule: 'href',
    ctx: 'class.hide@tag.a',
    content: '<html><body><div class="hide"><a href="/c/1">第一章</a>'
      + '<a href="/c/2">第二章</a></div></body></html>',
    expect: '/c/1',
    note: '裸 href：单段裸词走 element.attr()',
  },
  {
    from: 'DivineDaoLibrary', field: 'ruleBookInfo.name',
    rule: "//h1/text()[not(ancestor::span[@class='rawtitle'])]<js>\n"
      + "result = result.replace(/\\n/g, ' ').replace(/\\s+/g, ' ').trim();\n"
      + '</js>',
    content: '<html><body><h1>  My   Novel\n Title </h1>'
      + "<span class='rawtitle'><h1>副标题</h1></span></body></html>",
    expect: 'My Novel Title',
    note: 'XPath 谓词 + not(ancestor::) + JS 折叠空白',
  },
  {
    from: 'Scribblehub', field: 'ruleSearch.bookUrl',
    // 原规则：put 的 value 是另一条规则（求值得到元素文本），随后 @href 对 span 取不到属性 → 空
    // 与 legado 行为一致，这里锁住「@put 侧效应生效、主结果为空」这个真实行为
    rule: '@css:span[id]@put:{"bookid":"span[id]"}@href',
    content: '<html><body><span id="42">书名</span></body></html>',
    expect: '',
    note: '@put 的 value 当规则求值（得到文本），@href 取不到 → 空；副效应见下方 @get 断言',
  },
  {
    from: '九猫小说', field: 'ruleContent.content',
    rule: '#chaptercontent@html##&nbsp;##',
    content: '<html><body><div id="chaptercontent"><p>第一段&nbsp;内容</p></div></body></html>',
    // legado 的 @html = 剔除 script/style 后的 outerHtml（含自身标签），我们一致
    // `##&nbsp;##` = 正则 `&nbsp;` 替换成空串（不是替换成空格）
    expect: '<div id="chaptercontent"><p>第一段内容</p></div>',
    note: '@html（剔除 script/style 的 outerHtml）+ ##正则##替换成空',
  },
  {
    from: '笔趣阁(biquge5200.cc)', field: 'ruleSearch.bookList',
    rule: '@css:.result-item',
    content: '<html><body><div class="result-item"><h3>书A</h3></div>'
      + '<div class="result-item"><h3>书B</h3></div></body></html>',
    note: '元素列表（getElements 路径，不是 getString）',
  },
];

function main() {
  console.log('\n[1] 真实规则 → 真实内容 → 真实输出');
  for (const c of CASES) {
    let r;
    if (c.json !== undefined) {
      r = rule(JSON.stringify(c.json), true);
    } else if (c.ctx !== undefined) {
      r = ruleIn(c.content, c.ctx);
    } else {
      r = rule(c.content);
    }
    let got;
    try {
      got = r.getString(c.rule);
    } catch (e) {
      got = '✗ 抛错: ' + String(e && e.message).slice(0, 80);
    }
    const label = c.from + ' :: ' + c.field + '  (' + c.note + ')';
    if (c.expect !== undefined) {
      eq(got, c.expect, label);
    } else {
      ok(got.length > 0 && got.indexOf('✗') !== 0, label + ' → ' + JSON.stringify(got));
    }
    if (c.from === 'Scribblehub') {
      // @put 的副作用单独验证：存进去的是「另一条规则的求值结果」= 元素文本
      eq(r.getString('@get:{bookid}'), '书名', '@put 的值当规则求值后写入变量');
    }
  }

  /* ── 元素列表路径：真实书源用 getElements 而不是 getString ── */
  console.log('\n[2] 元素列表路径');
  {
    const r = rule('<html><body><div class="result-item"><h3>书A</h3><a href="/b/1">链A</a></div>'
      + '<div class="result-item"><h3>书B</h3><a href="/b/2">链B</a></div></body></html>');
    const els = r.getElements('.result-item');
    eq(els.length, 2, 'getElements 拿到 2 个容器');
    const inner = new AnalyzeRule(evaluator);
    const names = els.map((e) => {
      inner.setContent(e, 'https://site.com');
      return inner.getString('tag.h3@text');
    });
    eq(names, ['书A', '书B'], '逐个容器内取字段（书源 bookList 的标准玩法）');
    const hrefs = els.map((e) => {
      inner.setContent(e, 'https://site.com');
      return inner.getString('tag.a@href');
    });
    eq(hrefs, ['/b/1', '/b/2'], '相对地址原样返回（补全交给 AnalyzeUrl）');
  }

  /* ── java.put / java.get 跨字段状态 ── */
  console.log('\n[3] java.put / java.get（书源跨字段复用）');
  {
    const r = rule('<html><body><div class="id">7788</div><a class="x" href="/c/9">正文</a></body></html>');
    eq(r.getString('.id@text@js:java.put("bid", result); result'), '7788', 'java.put 返回值不吞原结果');
    eq(r.getString('@js:java.get("bid")'), '7788', 'java.get 能取回');
  }

  /* ── GBK 关键词编码：3 个真实书源用 java.encodeURI(key, "gbk") ── */
  console.log('\n[4] java.encodeURI 的 charset 参数（真实书源 GBK 搜索）');
  {
    const { Codec } = loadEts('utils/Codec.ets');
    const { JavaBridge } = loadEts('rule/js/JavaBridge.ets');
    const jb = new JavaBridge();

    // ① 字节级编码器自身：GBK「中」= D6 D0
    eq(Codec.percentEncodeAsciiSafe(new Uint8Array([0xD6, 0xD0]), FORM_SAFE, true), '%D6%D0',
      '字节级 percent 编码（GBK「中」→ %D6%D0）');
    eq(Codec.percentEncodeAsciiSafe(new Uint8Array([0x61, 0x20, 0x62]), FORM_SAFE, true), 'a+b',
      '空格编成 +（URLEncoder 语义）');

    // ② charset 必须真透传到 Codec.encodeBytes。
    //    真机的 util.TextEncoder.create('gbk') 支持 GBK（OpenHarmony js_util_module 明确列了
    //    gb18030/gbk/gb2312），Node 沙箱没有编码器，所以这里桩一个字节序列来验「透传 + 拼接」。
    const origEncodeBytes = Codec.encodeBytes.bind(Codec);
    let seenCharset = '';
    Codec.encodeBytes = (text, cs) => {
      seenCharset = cs;
      return new Uint8Array([0xD6, 0xD0]);
    };
    try {
      eq(jb.encodeURI('中', 'gbk'), '%D6%D0', 'encodeURI(关键词, "gbk") 按 GBK 编码');
      eq(seenCharset, 'gbk', 'charset 真的传到了 Codec.encodeBytes');
      eq(jb.encodeURI('中', 'GB2312'), '%D6%D0', 'GB2312 同样生效');
    } finally {
      Codec.encodeBytes = origEncodeBytes;
    }
    // ③ 不传 charset 时保持原语义（UTF-8 + 空格转 +）
    eq(jb.encodeURI('中'), '%E4%B8%AD', '不传 charset 走 UTF-8');
    eq(jb.encodeURI('a b'), 'a+b', '空格 → +');
  }

  /* ── AnalyzeUrl：charset 也要作用于 GET query 与 POST form ── */
  console.log('\n[5] AnalyzeUrl 的 charset 作用域');
  {
    const { AnalyzeUrl } = loadEts('rule/engine/AnalyzeUrl.ets');
    const { Codec } = loadEts('utils/Codec.ets');
    const origEncodeBytes = Codec.encodeBytes.bind(Codec);
    // 桩：GBK 下把「中」编成 D6 D0，其余保持 UTF-8（只为验证 charset 是否被用上）
    Codec.encodeBytes = (text, cs) => {
      if (cs !== undefined && /^gb/i.test(cs)) {
        const out = [];
        for (const ch of String(text)) {
          if (ch === '中') {
            out.push(0xD6, 0xD0);
          } else {
            for (const b of Buffer.from(ch, 'utf8')) {
              out.push(b);
            }
          }
        }
        return new Uint8Array(out);
      }
      return origEncodeBytes(text, cs);
    };
    try {
      const post = new AnalyzeUrl('/sscc/,{"charset":"gbk","method":"POST","body":"q={{key}}"}',
        { baseUrl: 'https://x.com', key: '中', page: 1, jsEvaluator: evaluator });
      post.parse();
      eq(post.charset, 'gbk', 'URL 选项里的 charset 被采用');
      eq(post.encodedForm, 'q=%D6%D0', 'POST 表单按 charset 编码');

      const get = new AnalyzeUrl('/s.php?q={{key}},{"charset":"gbk"}',
        { baseUrl: 'https://x.com', key: '中', page: 1, jsEvaluator: evaluator });
      get.parse();
      eq(get.encodedQuery, 'q=%D6%D0', 'GET query 按 charset 编码');
    } finally {
      Codec.encodeBytes = origEncodeBytes;
    }
  }

  /* ── URL 选项的三级 JSON 兜底（真实书源 190/1142 个选项段不规范） ── */
  console.log('\n[6] URL 选项的宽松解析');
  {
    const { UrlOption } = loadEts('rule/engine/AnalyzeUrl.ets');
    // ① 严格 JSON
    const a = UrlOption.parse(',{"method":"POST","body":"q=1","charset":"gbk"}');
    eq(a.method, 'POST', '严格 JSON：method');
    eq(a.body, 'q=1', '严格 JSON：body');
    eq(a.charset, 'gbk', '严格 JSON：charset');

    // ② 全单引号
    const b = UrlOption.parse(",{'method':'post','body':'searchkey={{key}}','charset':'gbk'}");
    ok(b !== null && b.method.toLowerCase() === 'post', '全单引号：method');
    eq(b.charset, 'gbk', '全单引号：charset');

    // ③ 混合引号（单引号键 + 内含双引号的 JSON body）—— 这一档原来整个选项会被丢掉
    const c = UrlOption.parse("{\n'method': 'POST',\n'body': '{\"keyword\":\"{{key}}\",\"page\":1}',\n'headers': {Referer: 'https://a.com'}\n}");
    ok(c !== null, '混合引号：整体能解析（原来返回 null）');
    eq(c.method, 'POST', '混合引号：method');
    eq(c.body, '{"keyword":"{{key}}","page":1}', '混合引号：body 里的双引号没被破坏');
    eq(c.headers.get('Referer'), 'https://a.com', '混合引号：嵌套 headers 的裸 key 也能取');

    // ④ 裸 {{key}} 这种连 GSON 都解析不了的，仍然失败（与 legado 一致，不硬凑）
    const d = UrlOption.parse(',{"method":"POST","body":{"keyword":{{key}}}}');
    ok(d === null, '裸 {{key}} 值解析失败（GSON 同样失败，属书源自身错误）');
  }

  report('真实书源端到端');
}

main();
