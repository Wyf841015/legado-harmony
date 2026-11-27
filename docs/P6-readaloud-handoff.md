# P6 朗读引擎交接说明

> 范围：`entry/src/main/ets/readaloud/` 下的**纯逻辑层**。
> UI 与真机播放器**尚未实现**（`build()` 体无法被静态检查，见 `docs/UI-layer-verification-limits.md`），
> 本文说明「已做完什么 / 怎么接播放器 / 哪些只能上真机」。

---

## 1. 文件与职责

| 文件 | 行数 | 职责 | 依赖 |
|---|---:|---|---|
| `SpeechSplitter.ets` | 536 | 长文本切句（句末标点 / 引号收尾 / 括号保护 / 数字缩写 / 省略号 / 超长降级硬切），产出 `SpeechSegment{text,start,end,index}` | **零 import** |
| `TtsEngine.ets` | 912 | 引擎接口 `TtsEngine` + `HttpTtsEngine`（url 模板 `{{speakText}}`/`{{speakSpeed}}`/`{{speakSpeedTimes}}`/`{{speakVoice}}`）+ `CloudTtsEngine`（OpenAI / Azure SSML / 通用 JSON）+ `TtsEngineError` | `utils/JsonUtils`（纯） |
| `HttpTtsTransport.ets` | 201 | 真正的网络出口：`BinaryTtsTransport`（`@kit.NetworkKit` + ARRAY_BUFFER）/ `TextTtsTransport`（`net/HttpClient`） | `@kit.NetworkKit`、`net/HttpClient` |
| `SpeechCache.ets` | 426 | 合成音频缓存：key（书+章+段+引擎+音色+倍速+正文签名）、分片路径、读写编排 | **零 import** |
| `FileSpeechCacheStore.ets` | 178 | 缓存的文件系统后端（原子写、递归列举）+ `Md5SpeechHasher` | `utils/FileUtils`、`utils/Codec` |
| `ReadAloudController.ets` | 851 | 播放状态机（IDLE/PLAYING/PAUSED/STOPPED）、70% 预取、跨章衔接、空章跳过、代次校验 | 上面三个纯逻辑文件 |

**只有 `HttpTtsTransport.ets` / `FileSpeechCacheStore.ets` 碰 `@kit.*`** —— 其余四个文件可在 Node 里直接转译跑断言。

---

## 2. 注入点（播放器层要实现这 4 个接口）

```typescript
// 播放器（必须自己实现，本任务刻意不 import @kit.MediaKit）
export interface AudioSink {
  play(data: ArrayBuffer): Promise<void>;
  stop(): void;
  onEnd(cb: () => void): void;
}

// 章节来源（接 ChapterCache / ChapterRepository）
export interface ReadAloudChapterSource {
  loadChapter(chapterIndex: number): Promise<ReadAloudChapter | null>;
}

// 引擎网络出口（一般直接用 createTtsTransport(format)）
export interface TtsTransport {
  send(request: TtsHttpRequest): Promise<TtsHttpResponse>;
}

// 缓存后端（一般直接用 createFileSpeechCache()）
export interface SpeechCacheStore {
  read(rel: string): Promise<Uint8Array | null>;
  write(rel: string, data: Uint8Array): Promise<void>;
  remove(rel: string): Promise<boolean>;
  list(dir: string): Promise<string[]>;
}
```

装配示例（真机侧，AVPlayer 封装成 AudioSink）：

```typescript
const sink = new AvPlayerSink();                       // 待写：@kit.MediaKit
const engine = new HttpTtsEngine(profile,              // profile 从 core/HttpTTS 实体抄字段
  createTtsTransport(TtsResponseFormat.RAW));
const ctrl = new ReadAloudController(sink, engine, chapterSource, createFileSpeechCache());
ctrl.setListener(pageListener);
ctrl.setConfig(cfg);                                   // bookUrl / engineKey / voice / speed
await ctrl.start(chapterIndex, segmentIndex);

// 播放器 on('timeUpdate') 里：ctrl.reportProgress(ReadAloudController.progressRatioOf(pos, dur));
```

`cfg` 里必须填的字段：`bookUrl`（缓存 key）、`engineKey`（缓存 key）、`voice`、`speed`。
`TtsEngine` 的 `synthesize(text, voice, speed)` 里 `speed` 是**倍速**（1.0 = 原速），
HTTP 源内部会换算成 legado 的 0..80 口径。

---

## 3. 已验证（可复现）

```bash
cd /vol3/1000/hermes/legado-harmony/.compiler && ./run.sh ../entry/src/main/ets/readaloud/SpeechSplitter.ets
# → 0 个错误

node test/readaloud_splitter_test.js    # 134 断言：切句规则 + 偏移不变式
node test/readaloud_engine_test.js      # 169 断言：引擎/缓存/状态机
```

断言覆盖的关键行为：

- 切句：句末标点（。！？；…/!?;）、引号收尾归属本句、括号内不断、小数 `3.14`、
  缩写 `Mr. / etc. / J. K.`、域名 `a.b`、省略号 `……`/`...`、超长降级到逗号再硬切、
  emoji 代理对不被切断、`text === content.substring(start, end)` 恒成立、段间不丢字。
- 引擎：模板替换（url 百分号编码 / body 原样）、语速换算、header 两种写法、
  裸音频 / JSON+base64 解码、401/500/网络错误/空响应都抛带**引擎名 + 状态码**的错。
- 缓存：key 稳定且字段隔离（含 `a|1` 这种恶意字段）、分片路径、读写清空统计、
  存储异常一律降级为「未命中」而不是抛。
- 状态机：播放推进、暂停/恢复/停止、next/previous/seek、70% 预取、预取命中不重复合成、
  跨章自动衔接、空章跳过、整本结束回 IDLE、合成失败切 PAUSED 且下次 resume 可重试、
  预取失败**不打断**当前播放、stop 之后飞行中的合成结果作废（代次校验）。

---

## 4. 只能上真机验证的

1. `BinaryTtsTransport`：`http.createHttp()` + `expectDataType: ARRAY_BUFFER` 拿到的字节是否等于真实音频。
2. `FileSpeechCacheStore`：目录创建、`rename` 原子性、权限、磁盘满时的降级路径。
3. 播放器本身：`AVPlayer` 的 `play/stop/on('stateChange')` 与 `AudioSink` 的映射，
   `onEnd` 是否真的在播放结束时触发一次（多触发会跳句 —— 建议真机侧加一次去重）。
4. 句级高亮：`SpeechSegment.start/end` 与阅读器视图的字符偏移是否同一套（含全角空格缩进）。
5. 章节衔接的听感：切章时是否有可感知间隙（当前实现会在跨章时**提前载入下一章**并预取其第一段，
   理论上无间隙；实测需听）。

---

## 5. 已知差异 / 未实现（明确声明）

- **不实现系统 TTS**（`TtsEngineKind.SYSTEM`）：需要 `@kit.MediaKit` 的 `textToSpeech`，
  真机才能验证；接口已留好，加一个 `SystemTtsEngine implements TtsEngine` 即可。
- `core/` 下的朗读实体（`ReadAloudSpeech` / `HttpTTS` / `CloudTtsEngineEntity` 等）在本分支**尚不存在**，
  因此本层不 import 它们，而是用自带的 `HttpTtsProfile` / `CloudTtsProfile`（字段与
  `HttpTTS.kt` / `CloudTtsEngineEntity.kt` 对齐：`name` / `header` / `contentType` / `speed` /
  `baseUrl` / `apiKey` / `model`）。实体落地后由装配处做一次字段拷贝即可（`url` → `urlTemplate`）。
- 暂停语义：`AudioSink` 只有 `stop()`，所以 `resume()` 从**当前句开头**重放。
  要实现句内续播，需要给 `AudioSink` 加 `pauseAt(ms)` / `seek(ms)`，并让 `play` 接受起始偏移。
- 未做多角色音色路由（`SpeechVoiceRouter`）、情绪、`:effect` 变声 —— 属下一阶段。
