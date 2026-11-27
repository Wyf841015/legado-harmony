# 技术债清单

记录**明知不理想但刻意保留**的项，每条都附「为什么不改」与「什么时候该改」。

---

## TD-1 `core/TxtTocRule`(class) 与 `book/TxtParser` 内联 interface 双份

**现状**：`core/TxtTocRule.ets` 是 class（字段带默认值）；`book/TxtParser.ets` 内联了同名字段结构的 interface，并内置 26 条规则字面量。

**为什么保留**：
- TxtParser 的 `BUILTIN_TOC_RULES` 是 **26 条对象字面量**（`{ name, chapterRule, … }`）。
  class 不能用对象字面量赋值 —— TS 要求实例必须 `new`，或至少满足全部成员。
- 若改 class，26 条内置规则 + `builtinRules()` 里的 `copy` 构造 + 用户规则序列化都要改成 `new` 再逐字段赋值，
  **纯增量代码、零功能收益**，而 TxtParser 目前 60 条运行时断言全过。
- 更关键：TxtParser 刻意**零 import**（不依赖 core/），避免 book → core → rule 的循环风险。

**什么时候改**：等 P4 的书源/目录设置页需要把用户规则落库时，让**调用方**做转换
（`TxtParser.parseFile(path, { userRules: fromCoreRules(coreRules) })`），TxtParser 侧不动。

---

## TD-2 `data/dao/ReplaceRuleDao.ReplaceRuleRow` 未替换为 `core/ReplaceRule`

**现状**：DAO 里定义了 `ReplaceRuleRow implements ChapterReplaceRule`，与 `core/ReplaceRule.ets` 字段一致但类型是两份。

**为什么保留（这里 subagent 的判断是错的）**：
- subagent 报告说「可无痛切换、只需删掉同名常量」。实际核过源码后发现：
- `core/ReplaceRule.ets` **明确不 `implements ChapterReplaceRule`**，注释写的理由是
  「实体之间不互相 import，避免循环依赖」。
- 而 `ReplaceRuleRow` 存在的意义正是**做适配器**：DAO 返回 Row，Row 实现 `ChapterReplaceRule`，
  供 `BookChapter.getDisplayTitle(replaceRules: ChapterReplaceRule[])` 消费。
- 也就是说 `ReplaceRuleRow` **不是临时替代品，是架构上必要的桥接层**。删了它，
  `core/ReplaceRule` 就必须 import `core/BookChapter` 拿接口 → 循环依赖（BookChapter 已 import ReplaceRule 语义）。

**什么时候改**：如果将来把接口 `ChapterReplaceRule` 抽到独立文件（如 `core/contracts/ChapterReplaceRule.ets`），
两边都能 import 而不成环，那时才能合并。

---

## TD-3 UI 层 `build()` 体无类型检查

不是债，是**平台限制**。详见 `UI-layer-verification-limits.md`。
应对：逻辑挪出 build()，变成可检查的普通方法/ViewModel。

---

## TD-4 `Alignment.Center` 在组件里用数值常量 `4`

**现状**：`.compiler` 里没有 ArkUI 的 `Alignment` 枚举声明（只有 `@ohos.*`/`@kit.*`），
`ui/` 组件层用数值 `4` 代替 `Alignment.Center`。

**为什么保留**：数值枚举在真机等价；引入 ArkUI 声明又会让 `build()` 体报语法错（见 TD-3）。

**什么时候改**：如果能解决 ets 语法转换，或官方提供可被 TS 消费的枚举声明。

---

## TD-5 `.compiler/types/arkui/` 34 个声明文件不入库

在 `.gitignore` 的 `types/` 范围内。用途仅作 API 签名速查（`grep fontSize types/arkui/common.d.ts`）。
重新拉取命令见 `UI-layer-verification-limits.md` §4。

---

## TD-6 主会话修改共享基础设施会打断并行 subagent

**发生过**：我为了验证 `--ui` 方案改了 `.compiler/check.js`，中途语法错误持续约一分钟，
并行运行的 subagent 在日志里观测到 `SyntaxError: missing )` 并报告「不是我改的」。

**规则**：并行 subagent 运行期间**不要动** `.compiler/`、`data/db/Schema.ets`、`CONVENTIONS.md`
这类被所有 agent 读的共享文件。要改就等它们全部返回。
