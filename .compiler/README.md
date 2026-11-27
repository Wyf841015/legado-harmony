# 最小 ArkTS 编译检测系统

在没有 DevEco / hvigorw / ohpm / 真机的机器上，对 HarmonyOS ArkTS 工程做**真正的类型检查**。

不需要下载 3.4GB 的完整 SDK，只用 ~55MB（ArkTS 前端 38MB + API 声明 16MB）。

```bash
./run.sh                # 检查工程里全部 .ets
./run.sh --verbose      # 不截断（默认每文件最多显示 15 条）
./run.sh --raw          # 不过滤 ArkUI struct 语义类误报
./run.sh --refresh      # SDK 升级后重拉 API 声明
./run.sh path/to/X.ets  # 只查指定文件
```

首次运行会自动装依赖并拉声明（几十秒到几分钟，取决于网络）。

---

## 它能抓什么 / 抓不到什么

| 能抓 | 抓不到（诚实边界） |
|---|---|
| 语法错误 | ArkUI 声明式渲染语义（`build()` 内的 UI 树） |
| 类型不匹配、成员/方法不存在 | struct 的调用语义（`AppIcon({...})` 这种） |
| 函数参数个数/类型不符 | 装饰器（`@State` 等）的真实行为 |
| 未定义符号、**漏 import** | `.so` 原生层（NAPI）的实现正确性 |
| 模块找不到 / 路径写错 | `$r()` / `$rawfile()` 资源引用是否存在 |
| 接口实现缺失、重写签名不符 | 三方包 `@ohos/webrtc` 的 WebRTC 运行时行为 |
| struct 内**非 builder** 的逻辑与业务方法 | 运行期问题（空指针、并发、权限） |

一句话：**它相当于 `tsc --noEmit` 的鸿蒙版**，能替代真机编译发现"编不过"的问题；不能替代真机跑通。

---

## 它已经抓到过的真问题

1. **`model/AudioSvc.ets` 使用 `BusinessError` 却没有 import** —— `(err: BusinessError, capturer) => {...}` 里 `BusinessError` 未导入。真机 `hvigorw` 会报 `Cannot find name 'BusinessError'`。已修复（补 `import { BusinessError } from '@kit.BasicServicesKit'`）。

这类"漏 import"是本工具最高频的收益：写完新代码忘了加 import，肉眼很难发现。

---

## 为什么不是"下载完整 SDK"

| 方案 | 体积 | 可行性 |
|---|---|---|
| DevEco Command Line Tools | 需华为账号登录下载，GB 级 | 本机无法自动获取 |
| OpenHarmony SDK 整体包 | **3.4GB** 下载 + 8~10GB 解压 | 磁盘 17GB 可用勉强，7GB 内存跑 hvigor 易 OOM |
| **本方案** | **55MB** | ✓ 已跑通 |

关键在于：**"检测代码是否有错误"不需要出 HAP，只需要 ArkTS 前端 + 类型声明**。

## 原理

```
project/**/*.ets
     │
     ├─ 预处理 ① struct → class
     │         ② build()/@Builder 方法体清空
     │
     ├─ ohos-typescript（鸿蒙官方 TypeScript fork 4.9.5）
     │     └─ 完整语义分析（strict 模式）
     │
     ├─ 类型声明
     │     ├─ types/api/*.d.ts        ← OpenHarmony interface_sdk-js（真实）
     │     ├─ types/kits/@kit.*.d.ts  ← 官方 kit 聚合入口（真实）
     │     ├─ types/third/webrtc/     ← ohpm @ohos/webrtc@1.0.2（真实 + 重建具名导出）
     │     └─ types/stub/*.d.ts       ← ArkUI 全局、装饰器、`.so`（手写）
     │
     └─ 诊断 → 按文件分组 → 过滤已知误报
```

### 为什么要预处理

- **`struct`**：ArkUI 的 `struct` 在 AST 上等价 class，但 TS parser 不认识这个关键字 → 换成 `class`。
- **`build()` / `@Builder` 方法体清空**：`Column() { ... }.width('100%')` 是 ets-loader 的**扩展语法**（trailing-builder），TS parser 直接报语法错。试图把它重排成合法 TS 会在嵌套/链式上产出成百上千条假语法错误，把真错误彻底埋掉（实测第一版重排方案产生 264 条假错误）。
  由于 ArkUI 组件本来就被 stub 成 `any`，builder 体内也无法做有效语义检查 —— **清空不损失检查能力，却让假阳性归零**。方法签名、字段、全部业务方法（含业务逻辑）仍然完整检查。

### 已过滤的「必然误报」

| 码 | 原因 | 判定依据 |
|---|---|---|
| TS2348 / TS2351 | ArkUI 组件调用 `AppIcon({...})`：TS 认为 class 不可直接调用，而 ArkUI 就是这么用的 | 语义差异 |
| TS2339（**仅当类型是本工程的 struct**） | struct 上的框架注入方法（`getUIContext` 等）在 TS 里不存在 | 语义差异 |
| TS2503 `Cannot find namespace 'webrtc'` | ArkTS 允许 default 导入名当类型命名空间；已用 `types/stub/webrtc-namespace.d.ts` 的全局 namespace 打通，不再需要过滤 | 已修复 |

**注意 TS2339 的过滤范围**：最初按错误码一刀切，结果把真正的拼写错误（`this.methodThatDoesntExist()`）也一起丢了 —— 反向验证发现的。现在只有「消息里提到的类型确实是本工程某个 struct」时才过滤。

### 已知项（非项目代码问题，单独计数）

| 码 | 原因 | 判定依据 |
|---|---|---|
| TS2416 `onDestroy` | SDK `master` 声明里 `UIAbility.onDestroy` 是 `void \| Promise<void>` 的**重载**，项目按旧版 SDK 的单一 `(): void` 写。ArkTS 接受，TS 的重载匹配不接受 | 声明版本差异 |
| TS7006 `Parameter 'err'` | OpenHarmony 的 `AsyncCallback<T>` 在当前 ohos-typescript 下把回调首参推成 `any`。**已用 12 行最小复现验证**：`ws.loadContent('p', (err) => err.code)` 同样报错，与项目代码无关 | 编译器差异 |

---

## 自证：它真的能抓错

注入 5 类典型错误后跑检测，全部命中：

```
✗ 2:7  [TS2420] Class 'Part' incorrectly implements interface 'IReq'. Property 'b' is missing…
✗ 5:10 [TS2339] Property 'noSuchMethod' does not exist on type 'T2'.
✗ 6:11 [TS2322] Type 'string' is not assignable to type 'number'.
✗ 7:15 [TS2304] Cannot find name 'UndefinedThing'.
✗ 8:10 [TS2554] Expected 2 arguments, but got 1.
═════ 5 个错误 / 5 条诊断 / 1 个文件 ═════
```

对当前这份 33 个 `.ets` 的被测工程（含全部本批改动）跑全量：**0 个错误**，55 条 `⚠ TS28040`（ArkTS 的"函数可能抛异常，建议 try/catch"提示，属 lint 级建议，非编译错误）。

---

## 迭代记录（为什么是现在这个样子）

调参过程中错误数从 **2522 → 310 → 56 → 37 → 29 → 19 → 2 → 0**，每一步的根因：

| 数量 | 主要噪声源 | 处置 |
|---|---|---|
| 2522 | 缺 `px2vp` 等 ArkUI 全局（949）、`Object is possibly undefined`（962）、builder 语法假错误（264） | 补全局 stub；关 `strictPropertyInitialization`；**放弃 builder 重排、改为清空方法体** |
| 310 | stub 生成了但没进 `rootFiles`（`declare` 不生效） | 把 `types/stub/*.d.ts` 加入 `createProgram` 的根文件 |
| 56 | `StorageProp` 缺失、`AppStorage.get<T>` 的 any 无法接泛型实参（TS2347） | 补装饰器；把 `AppStorage` 声明成带泛型方法的接口 |
| 37 | `@ohos/webrtc` 只有手写 stub | 从 ohpm 拉真实 `.har`，发现包入口是 `Index.ets` 而非 `.d.ts`，于是重建具名导出 |
| 29→19 | `webrtc.Xxx` 当类型命名空间（TS2503 ×17） | 生成全局 namespace，打通类型含义 |
| 2 | 见上「已知项」 | 单独分类 |

> 另有一个中途的判断错误值得记下：一度认为「`VideoRenderController` 在 1.0.2 不存在 → 依赖版本写错」，并改了 `oh-package.json5`。后来解压 `.har` 看 `Index.ets` 才发现 **1.0.2 也有**（只是不在 `.d.ts` 里），**已回退**。教训：ohpm 包的 `main` 若是 `.ets` 源文件，`.d.ts` 不能代表它的导出面。

---

## 文件说明

| 文件 | 作用 |
|---|---|
| `run.sh` | 一键入口（自动装依赖 + 拉声明 + 检查） |
| `check.js` | 主检查器：预处理 + 语义分析 + 报告 |
| `fetch-types.js` | 按工程实际 import 递归拉取官方 `.d.ts`（含相对路径依赖） |
| `stats.js` | 诊断错误码分布统计（调参用） |
| `probe-*.js` | 能力探测脚本（验证 struct/builder 支持度） |
| `types/api/` | 真实模块声明（自动拉取，勿手改） |
| `types/kits/` | 真实 kit 聚合入口（自动拉取） |
| `types/third/webrtc/` | `@ohos/webrtc@1.0.2` 的真实声明 + 重建的具名导出 |
| `types/stub/` | 手写兜底：ArkUI 全局/装饰器/`.so`/ArkTS 标量类型 |

---

## 排查与调参

**误报太多？** 加过滤规则：`check.js` 里的 `STRUCT_SEMANTIC_CODES`。

**漏报？** 通常是 stub 太宽松（`any`）。把对应声明改严即可，例如 `AppStorage.get<T>` 现按 `T` 声明（真实 SDK 是 `T | undefined`），改回就能查出空值风险。

**SDK 版本变了？** `./run.sh --refresh`。当前声明取自 interface_sdk-js `master`，比某个具体 API 版本可能偏新。

**换一个工程？** 改 `check.js` 顶部的 `PROJECT` / `SRC` 常量，再把 `fetch-types.js` 的 `ENTRY_MODULES` 换成新工程实际 import 的模块（用 `grep -rho "from '@[^']*'" --include=*.ets | sort -u` 得出）。

**依赖的 ohpm 包类型缺失？** 像 `@ohos/webrtc` 那样处理：从 `https://ohpm.openharmony.cn/ohpm/<name>` 取 tarball（`.har` 是 tar.gz），解压看 `oh-package.json5` 的 `main` 指向哪个入口，把 `.d.ts` 和（若有）`.ets` 源码里的具名导出一起放进 `types/third/<name>/`。
