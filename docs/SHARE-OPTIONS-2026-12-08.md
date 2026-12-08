# 多渠道分享方案调研（2026-12-08）

> 结论先行：**HarmonyOS 上「多渠道分享」不需要引入任何开源库**。
> 系统自带 Share Kit 就是那条「把内容交给系统、由用户在面板里选微信/QQ/邮件/中转站」的路，
> 零依赖、零版权义务，且接收方列表由系统维护，应用不用适配任何一家 IM。

## 一、候选方案对比

| 方案 | 来源 / 许可证 | 是否适用本工程 | 结论 |
| --- | --- | --- | --- |
| **Share Kit（`@kit.ShareKit` → `systemShare`）** | HarmonyOS 官方系统能力，API 12+ | ✅ 直接可用，无第三方代码 | **采用** |
| `social_share` | Flutter 插件，MIT，上游 `ShekarMudaliyar/social_share` | ❌ 仅 Flutter/Dart，ArkTS 原生工程用不了 | 不引入 |
| `kmp-share-kit`（AtomGit `oh-tpc/kmp-share-kit`） | KMP 适配项目，内部只是转调 `systemShare` | ❌ 本工程不是 KMP | 不引入 |
| 微信 / QQ 开放平台 SDK | 厂商 SDK，需 AppID + 企业资质 + 包名签名备案 | ⚠️ 需商务资质，且不开源 | 不引入 |
| 自绘「分享面板」弹窗 | 自研 | ❌ 需要自己维护目标应用列表，反而不如系统面板全 | 不做 |

补充说明：

- **定向分享**（直接跳微信/QQ 某个会话）在鸿蒙上走 `openLink` + `module.json5` 的
  `querySchemes: ["weixin", "mqq"]`，这不是「分享代码」，而是目标应用自己声明的深链能力；
  对方不认就跳不过去，且拿不到可靠的「分享成功」回调。通用场景没有必要。
- Share Kit 的系统面板内置「复制」「保存到中转站」「打印」等动作，**连复制兜底都是系统给的**。

## 二、版权与合规

- 使用系统 API 不构成「引入第三方开源代码」，不产生 MIT/Apache 的 NOTICE 保留义务；
  代码里只在注释标明「HarmonyOS Share Kit（系统能力）」即可。
- 若将来确实需要引入开源包，准入条件写在这里，避免下次重新讨论：
  1. 许可证必须是 **Apache-2.0 / MIT / BSD** 之一（GPL/AGPL 一律不进，本工程主体是 GPL-3.0
     迁移代码，混入 AGPL 会污染分发条款）；
  2. 必须在 `docs/THIRD-PARTY-NOTICES.md`（或等价文件）登记：仓库地址、版本/commit、许可证全文链接；
  3. 源文件头保留原始版权声明，不改写作者信息。

## 三、本工程实现

文件：`entry/src/main/ets/pages/ReaderPage.ets`

```ts
const data = new systemShare.SharedData({
  utd: utd.UniformDataType.TEXT,     // 纯文本：本地书没有 URL 也能分享
  content: `${书名} · ${章节名}\n${章节链接}`,
  title: `${书名} · ${章节名}`,
  description: '来自「阅读」的章节分享'
});
new systemShare.ShareController(data)
  .show(ctx, { previewMode: systemShare.SharePreviewMode.DETAIL });
```

- 入口：阅读器「更多 → 分享」（`core/ReaderActions.ets`，`implemented: true`）。
- 内容：书名 · 章节名 + 原文链接（本地书没有链接时只有前者）。
- 降级：`ShareController.show()` 失败（系统里没有任何可接收文本的应用）时，
  自动走 `copyChapterLink()` 复制到剪贴板并 toast，不会出现「点了没反应」。
- 版本要求：`compatibleSdkVersion 26.0.0`，远高于 Share Kit 的最低 API 12。
