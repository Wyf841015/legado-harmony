# ArkTS 编码规范（所有 subagent 必须遵守）

## 0. 目标平台

**HarmonyOS 7.0 = API 26**（本项目基线，不做向下兼容）

```json5
// build-profile.json5
"compileSdkVersion": "26.0.0",
"targetSdkVersion": "26.0.0",
"compatibleSdkVersion": "26.0.0",
```

要点：

- 从 26.0.0 起鸿蒙 API 版本号改用 **SemVer 三段式字符串**，旧格式 `"6.1.1(24)"` 那种写法在 26 已不再使用
- 版本大小关系（别按字符串比）：`26.2.0 > 26.1.0 > 26.0.1 > 26.0.0 > 6.1.1(24) > 6.1.0(23) > 6.0.0(20)`
- **可以放心使用 `@since 26.x` 的 API**，不需要 `deviceInfo.apiAvailable()` 守卫（因为 compatible 就是 26）
- `.compiler/types/api/` 里的声明是 upstream master，已含 **144 个文件 / 2967 处** `@since 26.x` 标注
- API 26 带来的关键能力（本项目要用到的）：
  - `@ohos.arkui.uiMaterial` — 沉浸材质 / 液态玻璃（`ImmersiveMaterial`、`ImmersiveStyle`、`MaterialLevel`、`isImmersiveMaterialSupported()`）
  - `@ohos.multimedia.media` — 127 处 26 新接口（播放器要用的新能力先查这个文件）
  - `@ohos.data.relationalStore` — 44 处 26 新接口（数据库层优先用新 API）
  - `@ohos.util` / `@ohos.util.json` — 编解码与 JSON 新能力

## 1. 语言硬规则

ArkTS 不是 TypeScript。以下是**编译期就会失败**的写法：

| 禁止 | 替代 |
|---|---|
| `any` / `unknown` 当字段类型 | 定义 interface，或用 `ESObject`（仅在对接动态 JS 时） |
| `@ts-ignore` / `@ts-expect-error` | 修到真通过 |
| 裸对象字面量赋给非 interface 类型 | 先声明 `interface X {...}` 再 `const a: X = {...}` |
| `Object.assign({}, a, b)` 拼类型 | 显式构造目标类型的实例 |
| 结构化类型鸭子赋值 | 显式 `implements` |
| `for...in` 遍历数组 | `for (let i = 0; i < arr.length; i++)` 或 `for (const x of arr)` |
| 动态属性 `obj[key] = v`（key 非索引签名） | 用 `Map<string, T>` 或 `Record` 语义的显式类 |
| 函数重载声明 `function f(a: string): void; function f(a: number): void;` | 单签名 + 可选参数，或分成 `fStr` / `fNum` |
| 交叉类型 `A & B` | 定义新 interface 显式列出全部字段 |

## 2. 文件与命名

- 一个文件一个主类/主接口组，文件名 = 主导出的 PascalCase，后缀 `.ets`
- 每个文件顶部写来源注释：

```typescript
/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/Book.kt
 * 差异：Room @Entity → relationalStore 表；字段类型按 ArkTS 收窄
 */
```

- 导出统一 `export class Xxx` / `export interface Xxx`
- 常量用 `export const XXX_YYY: T = ...`，全大写 + 下划线
- 私有字段用 `private`，不用 `#`

## 3. 数据模型约定

- **所有持久化实体**：`export class Xxx` 带无参构造函数，字段全部给默认值（relationalStore 反序列化需要）
- 主键统一 `id: number = 0`
- 可选字段用 `?:`，但**赋值前必须判空**，不要依赖 `!`
- 枚举用 `export enum`，不用字符串联合类型

示例：

```typescript
export class Book {
  id: number = 0;
  bookUrl: string = '';
  name: string = '';
  author: string = '';
  /** 0=未读 1=在读 2=读完 */
  readStatus: number = 0;
  latestChapterTime: number = 0;
  /** 自定义封面，空串表示用 origin */
  customCoverUrl: string = '';
}
```

## 4. 异步与并发

- 文件/DB/网络 IO 一律 `async`/`await`
- 不用回调嵌套；不用 `Promise` 裸构造（除非包第三方回调）
- 并发限流用显式信号量类，不要依赖第三方

## 5. 鸿蒙 API 使用

- 优先用 `@kit.*` 新包名（API 12 规范），如：
  - `import { http } from '@kit.NetworkKit'`
  - `import { relationalStore } from '@kit.ArkData'`
  - `import { fileIo as fs } from '@kit.CoreFileKit'`
  - `import { util } from '@kit.ArkTS'`
- 用了某个 API 就必须在 `.compiler/types/api/` 里有对应 `.d.ts`。缺了先跑：
  ```bash
  cd .compiler && node fetch-types.js
  ```
- 不确定某 API 是否存在时，**先 grep 声明文件**，不要凭记忆写：
  ```bash
  grep -rn "函数名" .compiler/types/api/ | head
  ```

## 6. 验证

每个任务交付前必须跑通：

```bash
cd /vol3/1000/hermes/legado-harmony/.compiler && ./run.sh
```

- **0 个错误**才算完成
- `TS28040` 类诊断（API 版本提示）可忽略
- 其他任何错误都要修掉，不许留 `TODO: fix type`

## 7. 参考 legado 源码

不要 clone 整个仓库（103 MB 且网络不稳），按需拉单个文件：

```bash
curl -sL --tlsv1.2 "https://raw.githubusercontent.com/HapeLee/legado-with-MD3/main/app/src/main/java/io/legado/app/data/entities/Book.kt"
```

若 raw 域名超时，改用 GitHub API（base64 解码）：

```bash
curl -sL --tlsv1.2 "https://api.github.com/repos/HapeLee/legado-with-MD3/contents/<path>" | python3 -c "import sys,json,base64;print(base64.b64decode(json.load(sys.stdin)['content']).decode())"
```

## 8. 不做的事

- **不改** `AppScope/`、`build-profile.json5`、模块级 `build-profile.json5`（主会话统一管理）
- **不动** `.compiler/`（类型检查基础设施）
- 不引入 npm/ohpm 第三方依赖（本机无 ohpm，装了也验证不了）
- 不写"占位实现"然后声称完成 —— 函数体要么真实现，要么明确 `throw new Error('NOT_IMPLEMENTED: 原因')`
