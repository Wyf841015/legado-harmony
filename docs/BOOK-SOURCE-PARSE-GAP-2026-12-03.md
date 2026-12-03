# 书源解析能力对照与优化方案（2026-12-03）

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
