# 书源解析能力对照与优化方案（2026-12-03）

> **执行状态（2026-12-03 续）：阶段 A + B 已落地**，见文末「六、落地记录」。
> 期间发现上一版报告有 **2 处误判**（`<js>` 整条规则、`js:` 前缀），已在文末更正。

> 结论先行：**不是"少几个语法"，是"20k 行手写引擎没有对照测试"**。
> 实测 103 条 legado 真实写法里过 97 条，缺的 6 条都能定位到行；
> 真正的风险在于 CssSelector / XPath / RuleAnalyzer **零测试覆盖**，
> 语义漂移（已抓到 1 处）在用户撞上新书源之前没人会发现。

---

## 一、对照方法

参考侧基线（`/vol2/1000/legado-ref`）—— 四个成熟引擎，不是手写：

| 能力 | 参考项目依赖 | 我们 |
| --- | --- | --- |
| CSS 选择器 | `org.jsoup.select.QueryParser`（Jsoup 全语法） | `rule/html/CssSelector.ets`（1289 行手写） |
| XPath | `javax.xml.xpath` + jsoup-xpath（W3C 1.0 全覆盖 + 扩展） | `rule/xpath/XPath.ets`（2122 行手写） |
| JSONPath | `com.jayway.jsonpath`（完整 + 脚本下标） | `rule/jsonpath/JsonPath.ets`（2024 行手写） |
| `@js` | **Rhino**（完整 ES5 + 部分 ES6，`modules:rhino`） | `rule/js/interp/*`（自写词法/语法/求值，~6.7k 行） |
| 规则串拆分 | `RuleAnalyzer.kt` + `AnalyzeRule.kt` | `rule/engine/RuleAnalyzer.ets` + `AnalyzeRule.ets` |

验证方式：`test/rule_conformance_probe.js` —— 把 legado 书源里**真实出现过的写法**逐条喂给
本工程四个引擎（用真实 VM/真实引擎，Node 里转译执行），打印**实际返回值**，不靠印象判断。

复跑：`node test/rule_conformance_probe.js`

---

## 二、实测结果

### 2.1 总览

```
97 通过 / 6 失败   （103 条）
```

失败清单（探针原始输出）：

```
1. CSS  [attr~=regex]  li[class~=it\w+]        → 0 个元素
2. CSS  :empty         li:empty                → 0 个元素（探针自身设计问题，HTML 里没有空元素）
3. CSS  :matches(…)    li:matches(.*[一二].*)   → 不支持的 CSS 伪类 ":matches"
4. CSS  :matchesOwn(…) li:matchesOwn(^四$)      → 不支持的 CSS 伪类 ":matchesown"
5. CSS  :containsData  div:containsData(正文)   → 不支持的 CSS 伪类 ":containsdata"
6. XPath $变量          //li[@data-k=$k]        → 空（引擎明确报「不支持 XPath 变量引用 "$"」）
```

### 2.2 逐引擎明细（通过项摘要）

**CSS**：`class / id / 标签+class / 后代 / 子 / 相邻兄弟 / 一般兄弟 / 逗号分组`、
`[a] [a=v] [a!=v] [a^=] [a$=] [a*=]`、`:eq :lt :gt :first-child :last-child :nth-child(2n+1)
:nth-of-type :not() :has() :contains :containsOwn`、`:nth-child(2 of .item)`、`*|E` 命名空间 —— 全部可用。

**XPath**：路径/谓词/轴/多路径/属性取值全部可用；函数 `text count last position contains
starts-with ends-with not string number boolean name local-name substring substring-before
substring-after translate sum floor ceiling round normalize-space string-length concat matches
lower-case upper-case true false` 全部可用；`(//li)[1]` 括号位次、`//li[1]` 每父节点独立编号
（书源依赖这个语义）都正确。

**JSONPath**：`$ .name [*] [?(@.p>10)] [?(@.t)] [?(@.n=~/x/)] ..name ..* [0] [-1] [1:3] [0,2]
length() min() avg() sum() keys() first() last()` 全部可用。

**@js**：`var/let/const`、箭头函数、IIFE、`try/catch/finally`、`switch`、`for-in`、模板字符串、
**解构、展开运算符、class、bind/call/apply**（文件头注释说"不支持"，实测已支持 —— 注释过时）、
`replace` 正则与 `$1` 反向引用、`split/map/join/match/trim/slice/substr/indexOf`、
`Array.filter/forEach/reduce/sort/concat`、`JSON.parse/stringify`、`Object.keys/assign/entries`、
`Math.*`、`Date`、`Set/Map`、`RegExp`、`toString(16)/toFixed/padEnd/trimStart`、
`?.` 可选链、`??` 空值合并、`matchAll/replaceAll/Array.at/Array.from`、`arguments`、
`String.raw`、`s` 标志 dotAll、**后行断言 `(?<=)`** —— 全部通过。
`java.*` 桥接面 90+ 方法（`ajax/getString/getElements/put/get/base64/md5/timeFormat/importScript/…`）齐全。

---

## 三、真实缺口（按影响排序）

### P0-1　CSS 缺三个 jsoup 伪类（书源会用）

| 伪类 | jsoup 语义 | 我们 |
| --- | --- | --- |
| `:matches(regex)` | 自身+子孙文本整体匹配正则 | 抛「不支持的 CSS 伪类」 |
| `:matchesOwn(regex)` | 仅自身直接文本匹配 | 同上 |
| `:containsData(text)` | 匹配 `data()`（含 script/style 内文本） | 同上 |

影响：写 `div:matches(第[一二三]章)` 这类规则的源，整条规则失效 → 表现为「解析不到列表/目录」。

### P0-2　`[attr~=regex]` 语义漂移（已实测）

jsoup 的 `~=` **就是正则匹配**；我们实测 `li[class~=it\w+]` 返回 0（`item` 明明含 `it`+字符），
而 `li[class~=^item$]` 返回 1 —— 说明我们做的是「整词/整串匹配」，跟 jsoup 不一致。
文件头注释写的是「正则与整词匹配取或」，实测也不是取或。

影响：`[href~=/book/\d+]` 这类规则静默失效（不报错，最难查）。

### P0-3　规则级测试为零

| 模块 | 行数 | 专属测试 |
| --- | --- | --- |
| `rule/html/CssSelector.ets` | 1289 | **0** |
| `rule/xpath/XPath.ets` | 2122 | **0** |
| `rule/jsonpath/JsonPath.ets` | 2024 | 仅被 `rss_core_test.js` 间接用到 |
| `rule/engine/RuleAnalyzer.ets` | 1002 | **0** |
| `rule/engine/AnalyzeRule.ets` | 3044 | 15 个测试间接引用（走 viewmodel） |

这是"能力不如参考项目"的结构性原因：参考侧靠 Jsoup/XPath/Rhino 的既有语义和它们的测试，
我们是手写子集，**没有任何东西在比较两者行为**。P0-2 就是这种漂移的样本。

### P1-1　JSONPath 脚本下标只认一种形式

只支持 `[(@.length-1)]`；`[(@.a+@.b)]` 这类任意表达式返回空。jayway 支持任意脚本。

### P1-2　`<js>…</js>` 作为**整条规则**时行为待对齐

实测 `rule = '<js>result+"!"</js>'` → **原样返回 HTML**（等于没走 JS）；
`js:code` 前缀 → 空串；而 `@js:` 后缀形态正常。
legado 的 `AppPattern.JS_PATTERN` 与我们相同（`<js>(…)</js>|@js:(…)`），
所以整条规则形态需要按 legado 的 splitRule 语义复核 —— `<js>` 块常出现在
**bookList / 目录规则**上，这条不齐会影响整类源。

### P2（书源里少见，但 Rhino 支持）

| 缺口 | 实测 |
| --- | --- |
| `Number.isInteger` / `Number.parseFloat` | 抛「不支持的内置函数」 |
| `Object.defineProperty` | 同上 |
| 对象字面量方法里的 `this` | `{v:'x',f:function(){return this.v}}.f()` → 报「读取 undefined 的 v」 |
| `replace` 用**命名组 + 回调** | `replace(/(?<num>\d+)/, function(m,g){…})` → 「Cannot convert object to primitive value」 |
| 标签语句 `outer:for(…) { break outer; }` | 词法报「无法解析的记号「:」」 |

---

## 四、优化方案

### 阶段 A（P0，预计 1 天，收益最大）

1. **补三个 CSS 伪类** —— `CssSelector` 里加 3 个求值器（`:matches` / `:matchesOwn` /
   `:containsData`），复用现有 `:contains` 的文本收集逻辑，约 40 行。
2. **修 `[attr~=]` 语义** —— 改成 jsoup 的纯正则语义（`~=` 一律按正则；
   非法正则时回退整词匹配，避免老规则炸）。约 15 行 + 测试。
3. **把探针升格为回归测试** —— 新建 `test/rule_conformance_test.js`：
   103 条全部断言化，已知缺口用「期望失败清单」显式登记（不静默放过）。
   加进 `test/run-all.js` 的关键清单。
4. **给三个引擎补独立语义测试**（各 20–30 条）：重点锁
   `//div[1]` 每父节点独立编号、`:eq(n)` 兄弟下标语义、`[attr~=]` 正则、
   `||` 空段回退、`##` 反向引用、`%%` 交叉。

### 阶段 B（P1，预计 1 天）

5. **`<js>` 整条规则** —— 先对照 legado 的 `RuleAnalyzer.splitRule` 确认语义
   （整条 `<js>` 走 JS、`result` = 当前 content），再改 `initRule`；用真实源验证。
6. **JSONPath 脚本下标通用化** —— `[(@.<表达式>)]` 交给现有 JS 求值器算（复用
   `evalJsSync`，成本低），失败仍返回空。

### 阶段 C（P2，按需）

7. `Number.*` / `Object.defineProperty` / 对象方法的 `this` 绑定 / 命名组回调 / 标签语句。
   建议先看真实源里出现频率再决定 —— 这几条我扫过的默认源里没有。

### 不建议做的事

- **不引入 ArkWeb 换掉解释器**：`@js` 段夹在同步规则链中间（`@css:.a@text@js:…`），
  换异步引擎要重排整条求值流水线，收益不抵风险（`docs/P2.6-js-engine-design.md` 已论证）。
- **不追求 Rhino 全覆盖**：按书源实际用法取子集、不支持就抛错（现状策略）是对的，
  只是要把「子集边界」用测试锁死，而不是靠注释。

---

## 五、复跑与跟踪

```bash
node test/rule_conformance_probe.js     # 探针：打印实际返回值 + 失败清单
```

阶段 A 完成后，探针的失败清单应只剩 P1/P2 项，且每条都在
`test/rule_conformance_test.js` 的「期望失败清单」里登记过。

---

## 六、落地记录（2026-12-03 续）

### 6.1 已修（本轮）

| # | 问题 | 修法 | 验证 |
| --- | --- | --- | --- |
| 1 | CSS 缺 `:matches` / `:matchesOwn` / `:containsData` | `CssSelector` 新增 `TextMatchSelector`（三种目标：text / ownText / data）；`CssSelectableNode` 接口补 `data()` | `css_selector_semantics_test` 40 断言 |
| 2 | `[attr~=regex]` 语义漂移（正则被当整词） | 根因是 `unquote()` 会解转义，把 `\w` 解成 `w`；改为 **REGEX 分支保留转义**（jsoup 就是把值当正则字面量），非法正则才退化为字面量包含 | `li[class~=it\w+]` 由 0 个元素 → 4 个 |
| 3 | JSONPath 脚本下标只认 `[(@.length-N)]` | 新增 `JPKind.SCRIPT_INDEX` + `scriptIndexBody()`；通用表达式交给 **@js 解释器**求值（`@` → 当前容器，以 JSON 注入），快路径保留 | `[(@.length*1-1)]` 由空 → 正确 |
| 4 | **`@put:{...}` 从未真正生效**（本轮新发现） | `@put` 在按 `@` 分段时就被切碎，且 AnalyzeRule 没有 putMap 字段。改：AnalyzeRule 补 `putMap` + `absorbPutRules()`（在分段**之前**抽走）+ 三条流水线开头 `applyPutRules()` | `@put:{"k":".item@data-id"}` 之后 `@get:{k}` 由空 → `1\n2\n3` |

`@put` 那条是这轮最有价值的发现：它是 **legado 书源里的常用写法**（把中间结果存起来复用），
我们这边一直是死代码，且没有任何报错 —— 属于「能力弱」里最难察觉的一类。

### 6.2 上一版报告的 2 处误判（更正）

| 上一版结论 | 实际 |
| --- | --- |
| 「`<js>…</js>` 作为整条规则时原样返回 HTML」 | **误判**。探针输出被截断到 80 字符，`!"` 被截掉了。实测 `<js>1+1</js>` → `2`、`<js>String(result).length+""</js>` → 正确长度，整条 `<js>` 一直是好的 |
| 「`js:` 前缀返回空」 | **不存在这个语法**。legado 只有 `<js>…</js>` 和 `@js:` 两种形态（`AppPattern.JS_PATTERN`），没有 `js:` 前缀。我们的探针用例本身写错了 |

### 6.3 新增测试（可复跑的基线）

| 文件 | 断言 | 覆盖 |
| --- | --- | --- |
| `test/rule_conformance_test.js` | **104** | 四引擎能力对照（由探针升格为断言；已知未支持项显式登记） |
| `test/css_selector_semantics_test.js` | **40** | `:eq/:lt/:gt` 兄弟下标语义、属性选择器族、三个新伪类、组合符、编译缓存、非法选择器 |
| `test/xpath_semantics_test.js` | **43** | 位置上下文（`//li[1]` 每父节点独立编号 vs `(//li)[1]`）、属性/text()/node() 取值差异、标量函数、轴、反向轴、错误处理 |
| `test/jsonpath_semantics_test.js` | **47** | 过滤器全组合、脚本下标（快路径 vs 通用路径一致性）、切片、尾部函数、三个取值口形态差异 |
| `test/rule_analyzer_semantics_test.js` | **36** | `@` 串联、`##` 反向引用、`&&/||/%%/-`、`@put/@get`、`<js>` 与 `@js:` 两种形态、前缀识别、setContent |
| `test/rule_test_util.js` | — | 公共加载器（.ets 转译 + ohos 桩），供上面 5 个文件复用 |

本轮之前：`CssSelector` / `XPath` / `RuleAnalyzer` 的**专属测试为 0**。

### 6.4 仍未做

| 项 | 说明 |
| --- | --- |
| XPath `$变量` | jsoup-xpath 支持，我们未实现。语义上要宿主把书籍/章节变量表注入求值器，改动面比前面几项大，且真实书源极少用 → 保留在 `rule_conformance_test.js` 的 `EXPECTED_UNSUPPORTED` 里显式登记 |
| JSONPath `.length()` 跳过空数组 | jayway 会给 `0`，我们跳过该项（`[*].tags.length()` 少一项）。已在 `jsonpath_semantics_test` 里登记为已知差异 |
| JS 层 P2 缺口 | `Number.isInteger/parseFloat`、`Object.defineProperty`、对象字面量方法里的 `this`、命名组 replace 回调、标签语句 —— 按「真实书源是否用」再决定，扫过的默认源里没有 |
| 畸形脚本下标 | `[(@.badSyntax()]` 这类括号畸形写法会被忽略该段、不抛错，不保证返回空（既有行为） |

---

## 七、第二轮对照（同日续）：换维度查，再挖出 9 项

第一轮查的是「四种引擎的表达式写法」。第二轮换三个维度：

1. **拿实现清单做差集**，不靠印象 —— legado 的 jsoup 是 **1.16.2**（`gradle/libs.versions.toml:51`），
   本机有 1.15.3 的 jar，用 `unzip -l` 列出它的全部 `Evaluator$*` 内部类，就是权威伪类清单；
   jsoup 官方 Selector 文档再核一遍 `:is` / WholeText 系列。
2. **专挑「能跑但结果不对」** —— 占位实现（`return false` / `return true`）比抛错危险得多。
3. **URL 层**（`AnalyzeUrl`）和 JS 内置对象族，第一轮完全没碰。

探针：`test/rule_capability_probe2.js`，**163 条**表达式只打印不判定。

### 7.1 已修（本轮，两个 commit）

| 类别 | 问题 | 修法 |
| --- | --- | --- |
| CSS | 缺 `:is(选择器列表)` | `IsSelector`（`NotSelector` 的正向版） |
| CSS | 缺 `:nth-last-of-type(an+b)` | `typeIndexOfFromEnd` 本来就有，接上 `StructuralKind.NTH_LAST_OF_TYPE` |
| CSS | 缺 `:containsWholeText` / `:containsWholeOwnText` | 接口补 `wholeText()` / `wholeOwnText()`，`HtmlNode` 补 `wholeOwnText()` |
| CSS | 缺 `:matchesWholeText` / `:matchesWholeOwnText` | 同上；Whole* 一律**不折叠空白** |
| JS | **`[] instanceof Array` → false**（占位 `return ofBool(false)`） | 按构造器名 + 值类型真判 |
| JS | **`delete x.a` 不删**（占位 `return ofBool(true)`） | 对象删键、数组留洞（长度不变，同 JS 语义） |
| JS | `Object.fromEntries` / `Object.is` / `Array.of` 报「不支持的内置函数」 | 补齐 |
| JS | `Array.prototype.flatMap` 缺失（`flat` 一直有） | 补齐，展开一层 |
| 测试地基 | `@ohos.util` 是空桩 → `{{key}}` 编码、`java.encodeURI` 在测试里跑不起来 | 补 `TextEncoder`/`TextDecoder`/`Base64Helper`/`URL` 桩（**注意 Harmony 的 `encodeInto(input)` 只传一个参数**，与浏览器 Web API 不同） |

### 7.2 反向结论：这 5 个**不该**实现

`:parent` / `:header` / `:text` / `:checked` / `:link` —— 是 jQuery / Soupsieve 扩展，
**jsoup 没有**（1.15.3 jar 里没有对应 Evaluator 类，官方文档也查不到）。
实现了只会让「书源在 legado 跑不通、在我们这里跑通」→ 行为分叉比不支持更难查。
已写进 `css_selector_semantics_test.js` 当反向对照：这 5 个必须继续抛错。

### 7.3 一处有意放宽（登记）

`:contains(甲   乙)`：jsoup 只折叠**元素文本**、不折叠参数，所以匹配不到；
我们把参数也折叠了，能匹配。书源规则里的空白多半是随手打的，放宽更实用 —— 保留并显式登记。

### 7.4 仍未做（含理由）

| 项 | 为什么先不做 |
| --- | --- |
| 对象字面量 getter/setter（`{get x(){…}}`） | 要改 `parseObjectLiteral` + 解释器属性访问，真实书源基本不写 |
| `class … extends` | 要接原型链，解释器没有原型模型；书源里几乎不出现 |
| 标签语句（`outer: for(…){break outer}`） | 同上，罕见 |
| `Object.defineProperty` | 语义（enumerable/getter）在这套解释器里没有意义 |
| `regex.exec().groups` | 需要给数组挂额外属性；`replace` 回调里的 groups 已在上轮修好 |
| XPath `$变量` | 改动面大、真实书源极少用（见 6.4） |
| JSONPath `.length()` 跳过空数组 | jayway 给 0，我们跳项；已登记差异 |

### 7.5 本轮鉴定的「其实没问题」

| 探针项 | 实测 |
| --- | --- |
| `AnalyzeUrl` 13 条（`{{key}}`/`{{page}}`/`{{java.encodeURI(key)}}`/相对路径/协议相对/URL 里塞 `<js>` 和 `@js:`/`,{method:POST}` 选项/webView 选项/已编码串不二次编码） | 全通过 |
| JS 作用域变量 11 条（`result`/`baseUrl`/`title`/`src`/`key`/`page`/`book.name`/`chapter.title`/`source.bookSourceName`/`cookie`/`cache`） | 全通过 |
| XPath 34 条（标量函数、节点函数、轴、谓词、`//text()`、`//@*`、`(//li)[2]`） | 全通过 |
| JSONPath 30 条（`max/min/avg/sum/keys/first/last`、`in/nin/subsetof/anyof/noneof/size/empty`、`=~` 正则、切片、`$..*`） | 全通过 |
| JavaScript 163 条里的其余 140+ 条（模板串、`String.raw`、可选链、`??`、`for-of/in`、`try/finally`、`in`、展开、`Set`） | 通过 |

### 7.6 踩坑留档（下次别再犯）

1. **枚举成员写错在 Node 沙箱里是静默的**：写成 `JsNodeType.IDENTIFIER`（实际叫 `IDENT`）→
   取到 `undefined` → 比较永假 → 分支照跑、结果永假，Node 里零报错。
   **是 ArkTS 编译期拦下来的**。→ 改 `.ets` 必须跑一遍 `hvigor` build，Node 单测过不算数。
2. **AST 形状别靠猜**：`x.a` 是 `MEMBER`（`children=[对象]`，属性名在 `node.text`），
   `x[0]` 才是 `INDEX`（`children=[对象, 下标]`）。
3. 探针本身也会错：第一轮把 `<js>` 判成「原样返回 HTML」，其实是输出截断到 80 字符把 `!"` 截掉了。
   → 探针要么打印完整值，要么改断言。

---

## 八、第三轮核对：改用真实书源当依据（同日续）

前两轮的用例**都是我挑的**，只能证明「我想到的写法支持」。第三轮换成外部依据：

### 8.1 语料与手段

语料：**30 个真实书源 / 660 条规则串 / 1272 个分段**
（`Orokapei/BookSource`、`rektpartyaftermath/Legado-booksource-collection`、legado 自带 `defaultData`）

两个新脚本：

| 脚本 | 做什么 | 说明 |
| --- | --- | --- |
| `test/rule_corpus_audit.js` | 逐段喂**真实引擎编译**，编译不过即缺口 | 不需要网络；失败天然带真实出现次数 |
| `test/rule_real_source_e2e.js` | 抄真实规则 + 对应夹具**求值**，断言输出 | 26 条断言，覆盖 10 条真实规则 |

审计脚本自己踩了 4 个坑（都记在文件注释里）：`@` 前缀被 trim 掉、`{{}}` 没先抽再切、
`||` 在 JS 段内被当组合符、元素索引语法（`!`/`[..]`）被当选择器。

### 8.2 真缺口 2 个（已修）

| 缺口 | 真实来源 | 影响 |
| --- | --- | --- |
| **`java.encodeURI` 忽略 charset** | 笔趣阁 / 晋江文学城 / 九猫小说 用 `{{java.encodeURI(key,"gbk")}}` | 关键词恒按 UTF-8 编，GBK 站点搜索必然失效 |
| **`@put:{key:"rule"}` 宽松 JSON 不解析** | NovelBin / Scribblehub 用 `@put:{bookid:"div@data-novel-id"}` | `@put` **静默失效**（不报错，变量永远空） |

修法：
* `JavaBridge.encodeURI(str, charset?)` + `Codec.percentEncodeAsciiSafe(bytes, safe, spaceAsPlus)`
  —— 真机不需要 GBK 查表，`util.TextEncoder.create('gbk')` 原生支持 gb18030/gbk/gb2312
  （OpenHarmony `js_util_module` 明确列出），`Codec.encodeBytes` 早就在用，缺的只是 `encodeURI` 没接第二参数。
* `SourceRule.parseStringMap` 加第二级宽松解析（裸 key / 单引号 / 裸值 / 多键），对齐 legado 的 GSON 宽松模式。

### 8.3 反向结论：这些「以为是缺口」其实都对

| 特性 | 实测 |
| --- | --- |
| 元素列表索引语法 | `p!-1` 排除、`p.-1` 负数、`p.0:2` 区间、`p[0,2]` 多下标、`p[0:3:2]` 步长、`p[!0,1]`、`tag./class./id./children/text.` 前缀 —— **全都已支持** |
| `@html` | = 剔除 script/style 的 outerHtml，与 legado `AnalyzeByJSoup` 逐字一致（我们原本就是对的） |
| `@all` / 未知 `@字段` | `@all` 不剔除 script；未知字段退化成属性读取 —— 同 legado |
| `{{@css:…}}` 内嵌规则 | 支持（legado 的 `innerRule` 用法），实测 `{{@css:meta[...] @content}}` 出值正确 |
| 多行 `<js>` + JS 里含 `\|\|` / 正则 / 数组 | 支持 |
| `&&` / `\|\|` / `%%` / `##` 组合 | 支持 |
| POST 表单 charset 编码 | 支持 —— 走 `encodedForm`（`body` 字段保持原样是对的，我一开始查错了字段） |

### 8.4 第三轮的教训

1. **「编译通过」不等于「求值正确」**：必须两段都做。审计只证明能解析；`@put` 那个缺口就是求值层面才暴露。
2. **审计脚本自己最容易错**：4 个 bug 全在脚本里，每次都表现为「引擎有缺口」。
   看到失败先问「这是脚本的问题还是引擎的问题」，用最小用例单跑一遍。
3. **拿真实数据当依据，胜过自己造用例**：`!` 排除语法我前两轮一次都没测到，因为它不出现在我造的用例里。
4. **真实书源会写「不规范」的东西**（裸 key JSON、`@` 塞在 `@put` 值里），
   而 legado 对这些是**宽松兼容**的。对齐这种「宽容度」跟对齐语法同等重要 —— 否则规则静默失效，比报错难查。

---

## 九、第四轮：3907 个真实书源全量核对（含活体页面）

语料：`legado.aoaostar.com/sources/b778fe6b.json`，**21MB / 3907 个书源 / 69327 条规则串 / 81516 个分段**。
语法分布：JSONPath 6628、组合符 4675、`{{}}` 3152、`@js:` 2107、`<js>` 1881、`!` 排除 1046、`@get` 956、`@put` 532。

三种手段各跑一遍：

| 手段 | 规模 | 结果 |
| --- | --- | --- |
| 编译审计 | 81516 段 | 失败 340 段（0.4%），**全部是 CSS 且全部可解释**；**XPath 0 / JSONPath 0 / JS 0 失败** |
| 求值冒烟 | 39300 次真实求值（HTML + JSON 各一遍） | **抛异常 0 次** |
| 活体解析 | 真实站点端到端 | 见 9.3 |

### 9.1 本轮唯一真缺口：URL 选项的混合引号 JSON（已修）

1142 个 URL 选项段里 **190 个不是严格 JSON**，其中 66 个是「单引号键 + 内含双引号的 body」：

```json
{ 'method': 'POST', 'body': '{"keyword":"{{key}}","page":10}' }
```

原实现的 `repairJson` 是「整体换引号」，一换就把 body 里的双引号毁掉 → 整段选项被丢弃
→ method / charset / body / headers 全没了 → **POST 变 GET，搜索完全失效**。

legado 用 GSON 宽松模式（`JsonReader.setLenient`）能解析，所以这是真差异。

修：新增 `utils/LenientJson.ets`（token 级宽松解析：单/双引号、裸 key、裸值、嵌套、尾逗号），
`AnalyzeUrl.parseJsonObjectLenient` 改成三级兜底：严格 → repairJson → LenientJson。

| 指标 | 修前 | 修后 |
| --- | --- | --- |
| 190 个不规范选项的解析成功数 | 124 | **172** |
| 1142 个选项段总体成功率 | 1076 | **1124（98.4%）** |

剩余 18 个是裸 `{{key}}` 值 / 被截断 / exploreUrl 结构误提取 —— GSON 同样解析不了，属书源自身错误，不硬凑。

### 9.2 340 个 CSS 失败的归类（全部非引擎缺口）

| 数量 | 类别 | 判定 |
| --- | --- | --- |
| 128 | 段以 `@` 开头（`@text` / `@href` / `@onclick`） | legado 对空 `elementsRule` 走 `element.data()` 分支，两边都拿不到值 → 行为等价 |
| 127 | 路径里有非选择器字符（`第{$.maxChapterId}章`、`'…'` 字符串、`##…##`） | 书源自身写错或我的审计未剥净 |
| 56 | 缺少主体/属性名 | 同上 |
| 14 | 空选择器（`+`） | 真实源里的占位值 |
| 8+ | 把 URL 当 CSS 伪类名 | 书源自身错误 |
| 1 | 无效正则 `/^?年^?/` | JS 里同样非法 |

### 9.3 活体解析（真实站点）

`test/rule_live_parse.js`：从书源构造请求（含 method/charset/body/headers）→ curl 取真实页面
→ `AnalyzeRule.getElements(bookList)` + 逐字段提取。

成功样例（酷我小说，JSON API 站点）：

```
请求 http://appi.kuwo.cn/novels/api/book/search?keyword=我的&pi=1&ps=30
页面 15143 字节 → bookList 命中 30 个元素
[1] {"name":"我的弟子全是大帝之资","author":"别让我通宵","bookUrl":"/novels/api/book/21884361401514004","kind":"玄幻,30"}
[2] {"name":"我的绝美老婆","author":"旺角黑夜","bookUrl":"/novels/api/book/3383398802651403","kind":"都市,30"}
```

**诚实说明**：公共合集里大量书源已失效（域名迁移、403 反爬、`{"msg":"请输入搜索关键字"}` 这类接口改版、
Cloudflare 挑战），抽样 40 个源时多数失败都属**站点侧**，不是引擎问题。
能拿到真实页面的源里，规则命中并正确取到字段的已验过（酷我小说 30 条、思路客 1 条）。
要做规模化的活体对比，需要一个「当前有效」的源列表，而不是公共合集快照。

### 9.4 审计脚本这一轮又修了 4 处（都会伪装成「引擎缺口」）

1. **改用引擎自己的 `splitSourceRule` 分段** —— 它内部已 absorbPutRules / 抽 JS 段。
   自己按 `@` 切的话，`ruleBookInfo.init` 那种多行 `@put` 会碎成几十片。
2. `{{…}}` 内层改成「先当规则审，再当 JS 审」双试（真实源两种都大量用）。
3. 选择器从**第一个**顶层 `@` 截断 —— `h3@a@href` 是多级元素链，只砍最后一个会留下 `h3@a`。
4. 索引剥离要放在 `@` 截断**之后**（`td.5:4@text`）。

### 9.5 反向确认（这轮验证「都对」的一部分）

`@@` 前缀（`@@.channel@text`）、`@CSS:` / `@Json:` 大小写前缀、多级元素链、
多索引 `td.5:4`、`!` 排除、`{{@@.x@text}}`、`{{'\n'+'\u200b'}}`、
`{{/正则/.test(x)?a:b}}`、`{{$.field##正则##替换}}` —— 全部端到端通过。

---

## 十、第五轮：先筛活源，再跑端到端（含最大的一个真缺口）

上一轮的活体成功率没法看 —— 分母里混着一堆死站。这轮先筛活，再对比。

### 10.1 存活筛选（3907 源 → 416 可用）

新脚本 `test/rule_source_liveness.js`，两级筛选：

| 阶段 | 做法 | 结果 |
| --- | --- | --- |
| ① host 级 | 域名去重后各探一次（https 失败退 http），缓存结果 | **1738 个唯一域名 → 1083 存活（62%）** |
| ② 源级 | 活着的 host 上用真实关键词跑一次搜索，走我们自己的 `AnalyzeUrl` + `getElements(bookList)`，至少取到 1 条带书名才算可用 | **2094 个候选 → 416 个可用（19.9%）** |

源级失败分类：`search-failed` 1020（接口改版/403/超时）、`no-match` 636（页面在但规则不匹配，多为站点改版）、`no-name` 22。

产物：`/tmp/srccorpus/live_sources.json`（416 个可用源，含解析出的样例记录）。

### 10.2 本轮真缺口（**目前发现的最大一个**）：单段规则被当成选择器

真实写法（快眼看书、56书库等）：

```
ruleToc.chapterList : class.hide@tag.a     ← 选中 <a>
ruleToc.chapterName : text                 ← 只写一个裸词
ruleToc.chapterUrl  : href
```

legado 的 `AnalyzeByJSoup.getResultList` 里：

```kotlin
val last = rules.size - 1
for (i in 0 until last) { …按选择器选元素… }   // 只有一段时，循环一次都不跑
return getResultLast(elements /* = [当前元素] */, rules[last])  // 这一段当**字段/属性**
```

即：**单段规则永远是「对当前元素取字段」**，`text` → `element.text()`，
其余裸词 → `element.attr(它)`。

我们原来把单段一律当选择器 → 裸 `text` 去选 `<text>` 标签 → **恒空**。
真实语料里这种写法 **2899 处 / 906 个书源（23%）**，
症状是「目录解析出 1300 章，但每章名字都是空的，于是正文也取不到」。

修（`AnalyzeRule.cssChainString` 单段分支 + `isBareFieldToken`）：
裸词（已知字段名，或不含 `.` `#` `[` `:` `>` 空格等选择器字符的纯标识符）→ 按字段/属性；
带选择器特征的仍按选择器 —— 这比 legado **更宽松**（legado 会当 attr 取不到），
属超集，不破坏既有书源。

### 10.3 端到端深度解析（搜索 → 详情 → 目录 → 正文）

新脚本 `test/rule_live_deep_parse.js`，对可用源走完整链路，四段都真取到内容才算通过。

| 指标 | 结果 |
| --- | --- |
| 四段全通 | **19 / 25（76%）** |
| 详情页 | 22 / 25 |
| 目录 | 20 / 25 |
| 正文 | 20 / 25 |

样例（真实站点、真实章节）：

```
✓✓✓✓  快眼看书botaodz   目录 1314 章「第一卷 笼中雀 第一章 惊蛰」 正文 3028 字
✓✓✓✓  零零小说          目录 1096 章  正文 9642 字
✓✓✓✓  平凡文学          目录 1314 章  正文 3028 字
```

**裸字段修复的直接效果**：快眼看书修复前是「目录 1314 章但首章名为空 → 正文失败」，
修复后四段全通。同一批 10 个源的四段全通数 7 → **9**。

剩余失败全部是站点侧：详情页 404/反爬（56书库、望书阁）、目录页改版（大帝小说库、阅读库）。

### 10.4 为什么这个缺口前面四轮都没发现

前四轮我审的是**编译**和**求值不抛异常** —— 裸 `text` 作为选择器语法完全合法（选 `<text>` 标签），
编译通过、求值也不抛错，只是**结果恒为空**。
这类「合法但语义错」的缺口，只有拿真实页面比对**取到的值**才暴露 —— 也就是必须走 10.3 这一层。

---

## 十一、全量端到端（416 个可用源）+ 失败归因

### 11.1 全量结果

`test/rule_deep_parse_batch.js`：并发 12，每 20 个源增量落盘，416 个源 **51 秒**跑完。

| 结论 | 数量 | 占比 |
| --- | --- | --- |
| **四段全通**（搜索 → 详情 → 目录 → 正文） | **160** | **38.5%** |
| ② 详情页不可用 | 87 | 20.9% |
| ③ 目录 0 章 | 69 | 16.6% |
| ② 详情页可读但字段全空 | 30 | 7.2% |
| ① 搜索无 bookUrl | 26 | 6.3% |
| ④ 正文过短 | 14 | 3.4% |
| ③ 目录页不可用 | 12 | 2.9% |
| ④ 正文页不可用 | 12 | 2.9% |
| ③ 目录有元素但取不到章节地址 | 6 | 1.4% |

（注：结果有波动 —— 同一批源连跑两次 160 / 163 四段全通，站点抖动所致，不是代码变化。）

### 11.2 归因：这些失败是谁的问题？

`test/rule_deep_parse_diagnose.js` 对 119 个「规则不匹配」的源回到真实页面判定：

判据：从规则里抠出有辨识度的 token，按**结构化**方式在页面里找
（`class.X` → `class="…X…"`、`id.X` → `id="X"`、`tag.X` → `<X`），
找不到 = 站点改版；找得到 = 继续用我们的引擎在真实页面上重跑一遍。

| 判定 | 数量 | 含义 |
| --- | --- | --- |
| `site-changed` | **74** | 选择器目标在页面里已不存在 → 书源过期，站点侧 |
| `no-token` | 18 | 规则是 JS/JSONPath，抠不出选择器 token，无法这样判 |
| `page-unavailable` | 7 | 页面此时取不到 |
| `engine-zero` | 15 | 目标存在但取到 0 个元素 |
| `engine-empty` | 3 | 目标存在但取到空值 |
| `engine-ok-now` | 2 | 重跑就取到了 → 上一次是瞬时失败 |

**15 + 3 那 18 个逐条看过了，没有一个是引擎缺口**：

| 数量 | 实际原因 |
| --- | --- |
| 12 | **前置 `-` 前缀**（`-.chapters p`、`-class.chapter__list-box@tag.li`、`-class.site-selector@option!0`）—— 这批源（话本小说 ×4、漫客栈 ×6、漫畫狗）来自同一作者谱系。legado 本体也不认：`getElementsSingle` 里 `beforeRule.split(".")` 后 `rules[0]` 是 `-class`，落进 `else -> temp.select("-class.…")`，jsoup 直接解析失败。**这是 fork 私有写法，语义不确定，不猜着实现**（猜错会静默给错值，比不支持更难查） |
| 2 | 啃书阁 `class.clearfix chapter-list@tag.li`：`clearfix` 还在，但 `chapter-list` 这个 class 已不存在（实测 `.chapter-list` 命中 0） → 站点改版 |
| 3 | 笔趣阁网 / SF轻小说 `text.查看全部章节@href`：`text.` 前缀本身我们是支持的（夹具已验证），是页面上那段文字没了 |
| 1 | po18gw `id.list-chapterAll@dd@a`：复查时站点已连接超时 |

### 11.3 顺带修掉的脚本问题

1. **书源没写 `ruleBookInfo` 时不该算失败** —— 阅读器会直接用搜索页数据。修前把 13 个这样的源误判成「详情页字段全空」。
2. **token 判据太粗**：一开始用裸 substring（`at` / `div` / `text` / `match`），这些泛词在页面里到处都是，
   把「站点改版」误判成「引擎问题」。改成结构化判据后，`site-changed` 从 58 升到 74，`engine-zero` 从 23 降到 15。

### 11.4 结论

3907 源 → 416 可用 → **160 个四段全通**，剩余失败经逐条归因：
**站点改版占绝大多数，另有 12 个 fork 私有语法**，没有发现新的引擎缺口。

这也说明一件事：拿公共合集快照做「解析能力」评分，上限被源的有效性压住了 ——
**同一批源在 legado 本体上跑，成功率不会比这个更高**（它们连 legado 的语法都不完全符合）。
