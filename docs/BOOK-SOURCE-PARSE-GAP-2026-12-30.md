# 书源解析能力提升：规则引擎两处真实缺陷修复 + 全量三段式审计口径校正（2026-12-30）

## 一、这轮做了什么

承接「找书源规则，研究提高书源解析能力」。方法仍是**真引擎探针 + 语料统计 + 定向测试**三件套，
不靠猜：把 `.workbuddy/tmp/sources.json` 的 4367 个启用源（`bookSource_cleaned.json` 2735 源的超集）
逐段喂给本工程真实解析引擎（`AnalyzeRule` + `CssSelector` / `XPath` / `JsonPath` / `JsParser` / `RegexRule`），
对照 `.reference/legado-with-MD3` 参考实现，定位**引擎侧**的真实缺口。

本轮结论：**发现并修复 2 处引擎缺陷 + 2 处 Java 正则翻译缺口 + 修正审计脚本 6 处口径误报**，
全量编译失败从 **42 降到 14（-67%）**，正文段编译失败归零。

## 二、修复 1：`##` 替换规则的守卫键碰撞（AnalyzeRule.ets）

### 根因
`applyReplace` 里给 `RegexRuleGuard` 的停用键只取了 `##` **之前**的查询串：

```ts
// 修复前
const guardKey = 'analyze:' + sr.rule;
```

书源里同一查询串下挂多条不同 `##` 替换是常态，例如：

```
id.c@html##<br>              ← 正常替换
id.c@html##(高风险回溯正则)   ← 会被风险分析判 RISKY 并 guard.disable(key)
```

`RegexRuleRunner.applyReplace` 一旦 `guard.isDisabled(key)` 就整条降级，
于是**一条被判高风险的规则，把同查询串下其它完全正常的替换连带停用**，
正文里 `<br>` 不再被清掉、HTML 标签残留 —— 表现为「这个源正文有乱码」，
但从源规则本身看不出任何问题，极难排查。

### 修复
守卫键覆盖整条 `##` 规则（查询串 + replaceRegex + replacement + replaceFirst 标记）：

```ts
const guardKey: string = 'analyze:' + sr.rule + RULE_SECTION_SEP + sr.replaceRegex
  + RULE_SECTION_SEP + sr.replacement + (sr.replaceFirst ? RULE_SECTION_SEP + 'first' : '');
```

同时把 `rule.raw` 补成完整 `##` 串，保证风险分析看到的是整条规则而非半截。

### 验证证据
探针场景「先喂风险正则、再喂同查询串正常正则」：
- 修复前：返回原文（正常替换被连带停用）
- 修复后：正确返回 `<div id="c">甲 乙丙</div>`

## 三、修复 2：`analyzeRisk` 字符类内转义误计原子（RegexRule.ets）

### 根因
`analyzeRisk` 的 `c === '\\'` 分支写在 `if (inClass)` **之前**，无条件 `bumpAtom(frames)`：

```ts
if (c === '\\') { /* ... */ RegexRule.bumpAtom(frames); /* ... */ }
```

但字符类里的转义（`[^\u4E00-\u9FA5\s]` 中的 `\u` `\s`）已经由 `[` 记过一个原子，
这里再记一次会让该分支原子数**虚高**。后果是
`(?:[^\u4E00-\u9FA5\s]|[一二三]){4,}` 这类两个等长分支被误判成
「量化组或分支长度不一」→ 整条判 RISKY → **正常的中文正文净化规则被降级为字面替换，净化失效**。

### 修复
1. `bumpAtom` 加 `if (!inClass)` 守卫；
2. 新增 `escapeLength` / `hexRunLength`：原先 `\u4E00` 只前进 2 个字符，
   剩余 `4E00` 被当成 4 个字面量原子（同样虚高）。现在正确跳过
   `\uXXXX` / `\u{...}` / `\xXX` / `\cX` / `\p{...}`。

### 验证证据
| 模式 | 修复前 | 修复后 |
|---|---|---|
| `(?:[^\u4E00-\u9FA5\s]\|[一二三]){4,}` | RISKY（误判） | ok |
| `(?:[\s\d]\|[abc]){4,}` | RISKY | ok |
| `(a\|aa)+` / `(a+)+` / `(a*)*b` / `(\s*&nbsp;\s*)+` / `(\n.*)+` | RISKY | RISKY（未放宽） |
| `\u4E00+` / `\x41+` / `\p{L}+` / `\u{1F600}+` | 原子数错 | 正常 |

**安全性未降低**：真正的回溯风险形态（嵌套量词、或分支长度不一）仍全部判 RISKY。

## 四、Java 正则翻译补齐（RegexRule.ets）

书源正则段大量沿用 Java（legado 宿主）语法，JS 直接编译失败会退化为**字面串替换**，
规则等于不生效。本轮补齐：

| 语法 | 处理 |
|---|---|
| `\x{0028}` / `\x{1F600}` | 新增翻译：按码点转 `\uHHHH`；超 BMP 用 UTF-16 代理对（`\x{1F600}` → `\uD83D\uDE00`）；非法十六进制原样保留并标 issue |
| 中段内联标志 `(?i)` / `(?s)` | Java 允许出现在任意位置，JS 直接语法错 → 统一提升为全局 flags，并标 issue 说明作用域被放大 |
| 占有量词 `[。！？]++` | **故意不翻译**（见下） |

### 为什么故意不翻译占有量词
等价改写要插入一个捕获组（`a++` → `(?=(a+))\1`），会让其后所有 `$N` / `\N` 的**编号整体偏移**，
替换串语义被**静默改错**。而语料统计显示：81619 个 `##` 段中剥除 `<js>` 混淆脚本后，
真实正则段含占有量词仅 16 条，且只有 `(^|[。！？]++”?+)` 一种形态（3 个源）。
收益远小于「静默改错替换结果」的风险 → 保持编译失败、退化为字面替换（**宁可规则不生效，也不改错结果**）。
（曾实现该改写，探针发现 `\0` 分组编号错误后整体回退。）

## 五、审计脚本口径修正（test/local_source_triad_audit.js）

审计此前的「编译失败」大量是**审计口径误报**而非引擎缺口，本轮逐条校正：

1. `checkRegex` 改用引擎真实 `RegexRule.translatePattern`（原先只翻内联标志，
   导致 `\x{0028}` / `\Q..\E` / `\R` / `\h` / `\v` / `\p{Alpha}` 被误判失败）。
2. `compileRule` 先按 `##` 切分：head 走 `splitTop` + `compileSelector`，`##` 段单独 `checkRegex`
   （原先把 `##` 段内的 `|` / `||` 组合符当选择器编译）。
3. `compileSelector(raw, mode)` 新增 `sr.mode` 参数：mode=1→xpath、2→json、6→Get；
   不再忽略源里显式声明的规则模式。
4. 新增裸 JS 片段跳过（`/^(var|const|let|function|if|for|while|return)\s/` 与 `<js>` / `<webJs>`）。
5. Tailwind 简写判定放宽为 `/^(class|tag|id|text)\.\s*\S/`（`class. ` 简写不再当 CSS 报错）。
6. XPath 模式不再用 `firstAt` 截断 `@`（属性轴 `@title`）。
7. 新增 `looksLikeJsonPath(sel)`：要求含 `..` / `[*]` / `.*` 且逐段校验字段名，
   避免 `JsonPath.compile` 的宽松吞掉 `div:nth-child(` 这类真 CSS 错误。

> 注：改用 `translatePattern` 后曾「修完反而变严」，新暴露 7 条中段 `(?i)` 失败
> —— 定位为**真实引擎缺口**并已修复（见第四节），不是审计问题。

## 六、全量三段式审计最终数据（4367 源）

| 段 | 规则字段数 | 缺字段 | 编译失败 | 求值异常 |
|---|---|---|---|---|
| 搜索 search | 25513 | 1787 | 4 | 0 |
| 详情 detail | 21343 | 1239 | 9 | 0 |
| 目录 toc | 11386 | 1715 | 1 | 0 |
| 正文 content | 3840 | 574 | **0** | 0 |

- 必填字段合规（按引擎回退语义）：search 3767 / detail 3128 / toc 3758 / content 3793
- 四段全齐 **3072 / 4367**；有问题的源 1301（绝大多数是「可选字段为空」而非真坏）
- 编译失败合计 **42 → 14（-67%）**，耗时 44s

### 剩余 14 条逐条核实：全部是**源本身写法问题**，非引擎缺口

| 数量 | 形态 | 判定 |
|---|---|---|
| 5 | `(^\|[。！？]++”?+)` 占有量词 | 源写法；引擎故意不翻译（第四节） |
| 2 | `##\##`（`\` 结尾） | 源写法非法，任意正则引擎都拒绝 |
| 1 | `+笔趣阁+ m.xxx.com}}`（`+` 开头） | 源把 URL 片段误写进正则段 |
| 1 | `#}} 📜 简介：{{@@[style=...]` | 源模板串被误当正则段 |
| 2 | `class=tag-small smallblue` | 应写 `class.`（Tailwind 简写）；引擎按 CSS 返回空 |
| 1 | 裸 `js:'https://...'` | 参考实现同样不识别 |
| 1 | `index.php?action=novel&id=7525` | URL 片段非选择器 |
| 1 | `<<js>`（多余 `<`） | 源写法笔误 |

## 七、测试与构建验证

- **新增** `test/regex_replace_guard_test.js`（47 断言）：
  `[A]` 守卫键隔离（同查询串多条 `##` 互不牵连，含不同 replacement 场景）；
  `[B]` 风险分析（CJK 长否定类不误判 + 5 类真回溯风险仍判 + 降级保留原文）；
  `[B2]` Java 语法翻译（`\x{}` / 代理对 / 非法十六进制 / 中段内联标志 / 占有量词保持失败）；
  `[C]` 审计口径（`##` 段含 `|`/`||` 引擎返回 `"2024"`、非法正则退化字面替换、
  Tailwind `class. ` 返回 `"TW"`、无前缀 JSONPath 正常、`{{}}` 模板串按字面拼接）。
- 定向测试全通过（未跑全量化 run-all.js）：
  `regex_replace_guard_test` 47/0、`xpath_semantics_test` 43/0、`safe_regex_test` 11/0、
  `css_selector_semantics_test` 56/0、`rule_analyzer_semantics_test` 61/0、
  `js-regex-safe-compile-test` 18/0、`rule_conformance_test` 131/0 —— **合计 367 断言 / 0 失败**。
- ArkTS 真实类型检查（`.compiler/run.sh`，ohos-typescript 4.9.5 + 14 kits / 329 api 声明）：
  `RegexRule.ets` **0 错误**；`AnalyzeRule.ets` **0 错误**。
  （唯一错误 `theme/ThemeTokens.ets:583 [TS2304] Cannot find name 'SwitchStyle'`
  经 `git status` 确认该文件本轮未改动，属既有问题。）

## 八、结论与后续建议

1. **本轮修复的都是「静默失效」型缺陷** —— 规则看起来完全正常，实际净化/替换悄悄不生效，
   从源 JSON 无法发现。这类缺陷只能靠真引擎探针 + 语料统计定位。
2. 引擎的**求值路径健壮**：全量求值异常 0，`[@js]` 求值失败均为「出错降级为空串 + warn」的
   设计行为（书源 JS 钩子是为特定站点页面写的，喂合成样本自然失败）。
3. 后续可考虑：为书源编辑页加**规则预检**（用 `translatePattern` + `analyzeRisk` 在保存时提示
   「此正则含 JS 不支持的占有量词，将退化为字面替换」），把这类静默失效在**编辑期**暴露出来，
   而不是等到正文出现乱码。

---

# 追加：书源编辑页「规则预检」落地（承接第八节建议 3）

## 九、做了什么

把上一节「后续可考虑」的规则预检做成**已接入书源编辑页**的功能。

### 新增 `entry/src/main/ets/rule/RulePrecheck.ets`

预检模块：把规则串喂给**本工程真实引擎**（与运行时同一套 `AnalyzeRule.splitSourceRule` 分段 +
`RegexRule.translatePattern` / `analyzeRisk` + `CssSelector` / `XPath` / `JsonPath` 编译 +
`JsParser.parse`），输出分级结论。

| 级别 | 文案 | 含义 | 触发 |
|---|---|---|---|
| `Error` | 失效 | 字段必然取不到值 | 选择器编译失败 / 规则无法分段 |
| `Warn` | 降级 | 会静默降级 | 正则编译失败退化字面替换、回溯风险被守卫整条停用、JS 语法错降级空串、必填字段缺失 |
| `Info` | 提示 | 语义差异或可优化 | Java→JS 翻译有副作用、`##` 后为空 |

**不阻塞保存**：规则作者可能故意写「会失效」的规则（调试期占位）。

### 口径铁律（都是踩过的坑）

1. **字段类别分流**（`RuleFieldKind`）：`sourceRegex` / `replaceRegex` 是纯正则链，
   `preUpdateJs` / `formatJs` / `imageDecode` / `payAction` / `callBackJs` / `webJs` 是裸 JS，
   `checkKeyWord` / `imageStyle` / `canReName` 根本不是规则。
   一律当 CSS 选择器审会 100% 假阳性（实测 4367 源里 49 条，如 `.*\.(mp3|m4a).*` 被报「CSS 选择器缺少类名」）。
2. **带引擎分段标记回退**（`hasEngineSegments`）：值里有 `<js>` / `@js:` / `<webJs>` / `@webJs:` /
   `@css:` / `@xpath:` / `@json:` 时一律交给引擎分段，别按字段类别硬审
   （`replaceRegex` 实测 978 条里 65 条是 `<js>` 形态，整条按正则审会 45 条全假阳性）。
3. **参数剥离**（`maskRuleParams`）：检查 JS 前必须先剥 `{{...}}` / `@get:` / `$N`
   （引擎会先替换再求值），否则 4771 个真实 JS 段多出 141 条假失败。
4. **JS 失败定 Warn 而非 Error**：151 条解析失败里有 11 条是本工程解释器能力缺口
   （let/const/模板串/箭头函数参数解构），设备上无法用标准引擎交叉验证，标「必然错误」会误伤合法源。
5. **编译判定必须用 `translatePattern`**（不是裸 `new RegExp`）：Java 语法会先翻译，
   只翻内联标志会把 `\x{0028}` / `\Q..\E` / `\R` / `\h` / `\v` / `\p{Alpha}` 判成失败。
6. **XPath 不做 `firstAt` 截断**：`div[2]/div/h3/a/@title` 里的 `@title` 是属性轴，
   截断会砍成 `div[2]/div/h3/a/` 而误报编译失败。

### 语料验证（4367 源 / 68181 条规则）

最终结论数 **Error 6 / Warn 179 / Info 98**，与审计口径完全对齐
（审计 5 条 CSS 编译失败 + detail 段 9 条正则编译失败；第 6 条 Error 是 `bi.init = $`，
引擎实测 `getElement('$')` 返回 null、`getString('$')` 返回空串 —— **真阳性**）。
非选择器字段假阳性 **49 → 0**。

## 十、页面接入（`pages/BookSourceEditPage.ets`）

- **字段级实时预检**：改一条规则只审这一条，结论直接挂在该字段输入框下方（不用点按钮）。
- **整源预检**：规则页顶部「预检」按钮；首次进规则页自动跑一次；保存前再跑一次。
  汇总卡显示 `失效 N · 降级 N · 提示 N` + 结论清单（按级别、段序排序，超 40 条截断并说明总数）。
- **段折叠头带问题数**：折叠状态下也能看到哪一段有坑（按该段最高级别着色）。
- **保存拦截**：只有 **失效** 才弹二次确认（「返回修改」/「仍要保存」）；
  降级与提示不拦 —— 与「预检不阻塞保存」一致。

段名 / 段字段表 / 必填字段表抽到 `core/BookSourceEditForm.ets`
（`RULE_SECTION_TITLES` / `RULE_SECTION_FIELDS` / `RULE_SECTION_REQUIRED`），
页面与预检入参共用同一套下标，避免两边漂移。

## 十一、测试

- 新增 `test/rule_precheck_test.js`（**94 断言 / 0 失败**）：
  `[1]` 29 条合法写法必须静默（假阳性守卫，含 Tailwind 简写 / 无前缀 JSONPath / 字段访问链 /
  `{{}}` 模板串 / Java 码点与内联标志 / CJK 长否定类）；
  `[2]` 静默失效必须报出（占有量词 / 3 类回溯风险 / CSS 伪类未闭合 / `class=` 误写 / JS 语法错 / `##` 后为空）；
  `[3]` 字段类别分流；`[4]` 带引擎分段标记回退；`[5]` `maskRuleParams`；
  `[6]` 整源预检（必填 + 汇总）；`[7]` 级别文案；`[8]` 边界（空串 / null / undefined 零结论）。
- `test/book_source_edit_form_test.js` 扩到 **54 断言 / 0 失败**（新增第 8 组：段表与必填表，
  含「必填键必须存在于本段字段表」——拼错会导致永远报缺必填的假阳性）。
- ArkTS 类型检查：新增/改动符号零诊断（剩余诊断全是 `.compiler` 类型集不覆盖的
  ArkUI 组件层符号，与 `BookshelfPage.ets` 基线同源）。
