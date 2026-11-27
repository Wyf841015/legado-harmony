# UI 层验证能力边界（实测结论）

> 结论先说：**ArkUI 的 `build()` 方法体无法用 TypeScript 类型检查验证**。
> 这是 ArkTS 语法与 TS parser 的结构性冲突，不是本工程配置缺失。
> 所以 P4 的几万行 UI 代码，**静态验证只能覆盖到「非 build 的业务逻辑方法」**。

---

## 1. 实测证据

### 1.1 默认模式（清空 build 体）
```typescript
@Component
export struct ProbeUI {
  build() {
    Column() {
      Text('x').fontSize('字符串不是数字').onClickNonsense(() => {})
    }
  }
}
```
注入 3 个明显错误（`fontSize` 传字符串、`backgroundColor` 传数字、调用不存在的方法）：
```
✓ 未发现错误
═════ 0 个错误 / 0 条诊断 / 0 个文件 ═════
```
**错在哪里都不知道** —— 因为 `blankBuilderBodies()` 把 `build() { … }` 整个换成 `build() {}`。

### 1.2 试着保留 build 体（`--ui` 模式）
拉下了 OpenHarmony 官方 34 个 ArkUI 组件声明（`api/@internal/component/ets/`，
`common.d.ts` 1.06 MB / `enums.d.ts` 158 KB / `units.d.ts` 60 KB，未压缩合计 2.9 MB），
改成保留 build 体后：
```
✗ 5:14 [TS1005] ';' expected.
✗ 9:13 [TS1005] ';' expected.
═════ 2 个错误 / 2 条诊断 / 1 个文件 ═════
```
只报**语法错误**，不报类型错误。

### 1.3 根因
```typescript
Column() {        // ← 这不是合法 TS
  Text('x')       //   函数调用后面直接跟 { } 块
}
```
ArkUI 的容器组件用「尾随块语法」挂子组件，这是 **ets-loader 的编译器扩展**，
标准 TypeScript parser 解析不了。要让它变成合法 TS 必须重写为
`Column({ children: [...] })` 之类 —— 这正是 ets-loader 做的工作，规模等同于自研前端编译器。

**所以 `blankBuilderBodies()` 的设计是对的**，注释里那句「builder 体内本就是 ArkUI 声明，
无法有效校验，清空不损失」是准确的。我这次尝试属于验证它，结论是不通。

---

## 2. 那么 UI 层能验什么、不能验什么

| 能验（默认模式已覆盖） | 不能验 |
|---|---|
| 业务逻辑方法（事件处理、数据转换、状态计算） | `build()` 内的 ArkUI 属性名与参数类型 |
| `@State`/`@Prop`/`@Link` 字段声明的类型 | 组件嵌套结构是否合法 |
| import / 模块解析 / 接口实现完整性 | `.onClick` 等事件回调签名是否匹配 |
| 类/接口/枚举定义与相互引用 | 样式值非法（如 `fontSize('abc')`） |
| struct 之间传参类型 | 布局属性的运行时行为 |

**关键做法**：把逻辑从 `build()` 里挪出来。所有会算错的代码（分页计算、进度换算、
列表过滤、格式转换）都写成普通方法或独立模块 —— 那样它们**能被真正检查**，
还能被 Node 转译后跑断言（本工程已用这个办法验证了 1000+ 条断言）。

---

## 3. 给真机测试方的交接

UI 层只能靠设备验证。重点清单：

1. **组件属性是否生效**：`.fontSize()` / `.backgroundColor()` 传错类型时 ArkUI 通常
   静默忽略（不崩），表现是「样式没生效」而不是报错 —— 需肉眼比对设计稿
2. **`@CustomDialog` 必须传 `customStyle: true`**，否则系统白底盖住自绘样式
3. **`@State` 嵌套对象不刷新**：`Book` 里嵌 `ReadConfig` 时，改内层字段可能不触发重绘，
   需拆扁平或加 `@Observed`+`@ObjectLink`
4. **`Alignment.Center` 用了数值常量 `4`**：`.compiler` 里没有 `Alignment` 枚举声明，
   组件层用数值替代。真机等价，但如果后续引入 ArkUI 声明要改回枚举
5. **拖拽与滚动抢事件**：`BottomSheet` 的拖拽手势只挂把手触控条，不挂整个面板

---

## 4. 保留的资料

`.compiler/types/arkui/` 保留了 34 个官方组件声明（2.9 MB，在 `.gitignore` 的 `types/`
范围内不入库）。用途：

- 查真实 API 签名（比查网页快）：`grep -n "fontSize" types/arkui/common.d.ts`
- 日后若有了 ets 语法转换能力，可直接启用 `--ui` 之外的方案

重新拉取命令：
```bash
BASE=https://raw.githubusercontent.com/openharmony/interface_sdk-js/master/api/@internal/component/ets
for f in units enums common text column row stack flex list scroll swiper image button \
         text_input canvas dialog navigation tabs grid progress checkbox toggle slider; do
  curl -sfL -o ".compiler/types/arkui/$f.d.ts" "$BASE/$f.d.ts"
done
```
