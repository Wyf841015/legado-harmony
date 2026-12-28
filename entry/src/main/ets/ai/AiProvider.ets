/**
 * AI 提供方抽象（纯配置驱动，不绑具体厂商）
 *
 * 迁移自 legado:
 *   app/src/main/java/io/legado/app/data/repository/ai/AiProtocolHandler.kt（接口约定）
 *   app/src/main/java/io/legado/app/data/repository/ai/OpenAiChatHandler.kt（OpenAI 兼容协议实现）
 *   app/src/main/java/io/legado/app/data/repository/ai/AiSseUtils.kt（SSE 成帧）
 *   app/src/main/java/io/legado/app/data/repository/ai/AiRetryUtils.kt（重试交给 HttpClient）
 *   app/src/main/java/io/legado/app/data/entities/AiProviderProfile.kt / AiModelProfile.kt（配置字段）
 *
 * 与上游的差异（重要，别照着 Kotlin 习惯找对应物）：
 *   · 上游一个协议一个 Handler（OpenAI Chat / OpenAI Responses / Anthropic 三套）。
 *     本层只落 OpenAI Chat Completions 一套，但把 baseUrl / chatPath / authType / 自定义头
 *     全部做成配置 —— Anthropic、DeepSeek、Kimi、GLM、Ollama、vLLM 都能靠改配置跑通，
 *     不需要为每家写一个类。真需要换协议时再 implements AiProvider 加一个实现即可。
 *   · **流式是"假流式"**：@ohos.net.http 一次返回完整 body，没有流式 body 概念
 *     （上游 OkHttp 的 BufferedSource 可以边读边发）。所以 streamChat() 发的是
 *     `stream: true`，等 body 全部到齐后再按 SSE 规则**累加**成完整文本。
 *     行为差异：UI 拿不到增量回调（没有 onDelta），首字节延迟等于整段生成时间；
 *     好处是服务端仍按流式生成（不会因为长输出超时），且解析代码与真流式一致，
 *     将来平台支持流式 body 时只需换掉读取端。
 *   · 上游 KeyRotator（多 key 轮换）+ AiRetryUtils（指数退避）→ 这里重试交给
 *     net/HttpClient 自带的重试（按 5xx / 429 / 超时退避），本文件只做单次请求。
 *   · **API Key 绝不能出现在日志或异常里**：maskSecret / redactSecrets 是硬约束，
 *     抛错的上下文一律先脱敏再截断（AiProviderError 只带 provider 名 + 状态码 + 脱敏片段）。
 *
 * 配置字段命名对齐上游实体（AiProviderProfile / AiModelProfile），
 * 但本层不 import core/ —— AiProvider 是自包含的可测模块，
 * 由调用方把实体字段搬进 AiProviderConfig 即可（字段名一致，逐字段赋值即可）。
 */

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { HttpClient, HttpRequest, RequestMethod, StrResponse, RequestCancellation } from '../net/HttpClient';
import { JsonUtils } from '../utils/JsonUtils';
import { ChatRole, PromptMessage } from './PromptBuilder';
import {
  AiToolDefinition, AiToolCall, parseToolCalls, toolsToJson
} from './AiToolCalling';

// ───────────────────────── 常量 ─────────────────────────

/** 协议标识（持久化里存字符串，对齐上游 AiProtocol） */
export const AI_PROTOCOL_OPENAI_CHAT: string = 'openai_chat';

/** 上游也有这个协议值（AiProtocol.OPENAI_CHAT_COMPLETIONS），读旧配置时兼容 */
export const AI_PROTOCOL_OPENAI_CHAT_COMPLETIONS: string = 'openai_chat_completions';

/**
 * 图像生成协议标记。上游有一整套 images 协议，本工程**只实现文本对话**：
 * 选它只表示「这条配置是图像服务商」，调用侧会明确拒绝，不会假装能画图。
 */
export const AI_PROTOCOL_OPENAI_IMAGES: string = 'openai_images';
export const AI_SERVICE_TYPE_TEXT: string = 'text';
export const AI_SERVICE_TYPE_IMAGE: string = 'image';

/** 推理强度（对齐上游 AiReasoningLevel 的 storageValue） */
export const AI_REASONING_OFF: string = 'off';
export const AI_REASONING_AUTO: string = 'auto';
export const AI_REASONING_LOW: string = 'low';
export const AI_REASONING_MEDIUM: string = 'medium';
export const AI_REASONING_HIGH: string = 'high';
export const AI_REASONING_XHIGH: string = 'xhigh';
export const AI_REASONING_MAX: string = 'max';

/** 可发给服务端的推理档位（off/auto 不发参数） */
export const AI_REASONING_SENDABLE: string[] = [
  AI_REASONING_LOW, AI_REASONING_MEDIUM, AI_REASONING_HIGH, AI_REASONING_XHIGH, AI_REASONING_MAX
];

/** 默认 chat 路径（OpenAI 官方与绝大多数兼容实现一致） */
export const DEFAULT_CHAT_PATH: string = '/chat/completions';

/** 默认模型列表路径 */
export const DEFAULT_MODELS_PATH: string = '/models';

/** 默认请求超时：60s（长文摘要可能跑很久） */
export const DEFAULT_AI_TIMEOUT_MS: number = 60000;

/** 错误详情里保留的服务端响应片段上限（脱敏后） */
export const ERROR_SNIPPET_MAX: number = 300;

/** 脱敏后的固定占位符 */
export const REDACTED: string = '****';

/**
 * 环境变量式取 key 的语法前缀（上游 secretRef 的概念）。
 * 本层不支持从系统密钥库取，仅保留字段位，遇到就明确报错而不是静默用空串。
 */
export const SECRET_REF_PREFIX: string = 'secret://';

// ───────────────────────── 认证 ─────────────────────────

/** 认证方式。对齐上游 AiProviderProfile.AUTH_TYPE_* */
export enum AiAuthType {
  /** 不带认证头（本地 Ollama / vLLM 常见） */
  NONE = 'none',
  /** Authorization: Bearer <key> */
  BEARER = 'bearer',
  /** 自定义头，如 api-key: <key>（Azure / 部分国产平台） */
  HEADER = 'header'
}

export function authTypeFrom(value: string): AiAuthType {
  const lower: string = value.toLowerCase();
  if (lower === 'none') {
    return AiAuthType.NONE;
  }
  if (lower === 'header') {
    return AiAuthType.HEADER;
  }
  return AiAuthType.BEARER;
}

// ───────────────────────── 脱敏工具（纯函数，重点测） ─────────────────────────

/**
 * 打码：保留首尾各 4 位，中间替换；太短（≤8）就整体打码，不留可用信息。
 * 空串返回空串（不给"没配 key"这件事凭空造一个 ****）。
 */
export function maskSecret(secret: string): string {
  if (secret.length === 0) {
    return '';
  }
  if (secret.length <= 8) {
    return REDACTED;
  }
  return secret.substring(0, 4) + REDACTED + secret.substring(secret.length - 4);
}

/**
 * 把文本里出现的密钥抹掉，再顺手抹掉常见密钥格式（sk-xxx / Bearer xxx）。
 * 用于任何可能进日志或异常信息的字符串。
 */
export function redactSecrets(text: string, secret: string): string {
  let out: string = text;
  if (secret.length > 0) {
    out = out.split(secret).join(maskSecret(secret));
  }
  out = out.replace(/sk-[A-Za-z0-9_-]{6,}/g, 'sk-' + REDACTED);
  out = out.replace(/(Bearer\s+)[A-Za-z0-9\-._~+/]{6,}=*/g, '$1' + REDACTED);
  out = out.replace(/("(?:api[_-]?key|apiKey|authorization|token)"\s*:\s*")[^"]{6,}"/g,
    '$1' + REDACTED + '"');
  return out;
}

/** 压缩空白 + 截断，用于错误详情（先脱敏再截断，避免把密钥切一半反而漏不全） */
export function errorSnippet(text: string, secret: string, maxLen: number): string {
  const flat: string = redactSecrets(text, secret).split('\n').join(' ').split('\r').join(' ')
    .split('\t').join(' ').trim();
  const limit: number = maxLen > 0 ? maxLen : ERROR_SNIPPET_MAX;
  if (flat.length <= limit) {
    return flat;
  }
  return flat.substring(0, limit) + '…';
}

// ───────────────────────── 错误 ─────────────────────────

/**
 * 带上下文的 AI 调用错误。message 里只有：provider 名 + 阶段 + 状态码 + 已脱敏片段。
 * 绝不包含 apiKey（构造前必须走过 errorSnippet / redactSecrets）。
 */
export class AiProviderError extends Error {
  /** 提供方名（配置里的 name，便于多 provider 并存时定位） */
  providerName: string = '';
  /** 失败阶段（配置校验 / chat 请求 / 响应解析 …） */
  stage: string = '';
  /** HTTP 状态码；网络层失败或本地校验失败为 0 */
  statusCode: number = 0;
  /** 已脱敏的响应片段 */
  detail: string = '';

  constructor(providerName: string, stage: string, statusCode: number, detail: string) {
    super(AiProviderError.describe(providerName, stage, statusCode, detail));
    this.name = 'AiProviderError';
    this.providerName = providerName;
    this.stage = stage;
    this.statusCode = statusCode;
    this.detail = detail;
  }

  static describe(providerName: string, stage: string, statusCode: number, detail: string): string {
    const who: string = providerName.length > 0 ? providerName : '（未命名提供方）';
    const why: string = statusCode > 0 ? ('HTTP ' + statusCode) : '网络/本地错误';
    const tail: string = detail.length > 0 ? ('：' + detail) : '';
    return '[' + who + '] ' + stage + '失败（' + why + '）' + tail;
  }

  /** 是否值得重试（限流 / 服务端 5xx / 超时） */
  isRetryable(): boolean {
    return this.statusCode === 0 || this.statusCode === 429 ||
      (this.statusCode >= 500 && this.statusCode <= 599);
  }
}

/** 统一的错误信息提取（AI 错误已脱敏，其它异常也先截断，避免把请求体整段抛给用户） */
export class AiChatErrorText {
  static of(raw: Object): string {
    if (raw instanceof Error) {
      return raw.message.length > 0 ? raw.message : raw.name;
    }
    const text: string = String(raw);
    return text.length > ERROR_SNIPPET_MAX ? text.substring(0, ERROR_SNIPPET_MAX) + '…' : text;
  }
}

// ───────────────────────── 配置 ─────────────────────────

/**
 * 提供方配置。字段对齐上游 AiProviderProfile + AiModelProfile（模型相关的
 * model / temperature / maxTokens / contextWindow 拍平进来，少一层间接）。
 */
export class AiProviderConfig {
  /** 主键（对齐 AiProviderProfile.id） */
  id: string = '';
  /** 是否启用（ai_provider_profiles.enabled） */
  enabled: boolean = true;
  /** 模型档案能力位（来自 AiModelProfile.capabilityList；空表示未标注） */
  capabilities: string[] = [];
  /** 展示名，同时用于错误上下文 */
  name: string = '';
  /** 协议标识，见 AI_PROTOCOL_OPENAI_CHAT */
  protocol: string = AI_PROTOCOL_OPENAI_CHAT;
  /** 根地址，如 https://api.deepseek.com/v1 */
  baseUrl: string = '';
  /** 聊天补全路径，拼在 baseUrl 之后 */
  chatPath: string = DEFAULT_CHAT_PATH;
  /** 模型列表路径 */
  modelsPath: string = DEFAULT_MODELS_PATH;
  /** 模型列表完整地址（上游 AiProviderConfig.modelsUrl；'' → 用 baseUrl + modelsPath） */
  modelsUrl: string = '';
  /** 服务类型：text = 文本对话（本层唯一实现的），image = 仅作标记，调用侧拒绝 */
  serviceType: string = AI_SERVICE_TYPE_TEXT;
  /** 密钥；只在内存里，绝不进日志 */
  apiKey: string = '';
  /** 认证方式 */
  authType: AiAuthType = AiAuthType.BEARER;
  /** authType = HEADER 时的头名（默认 api-key） */
  apiKeyHeaderName: string = 'api-key';
  /** 默认模型 id（对齐 AiModelProfile.modelId） */
  model: string = '';
  /** 默认温度；<0 表示不发这个字段 */
  temperature: number = 0.7;
  /** 默认输出上限；<=0 表示不发这个字段（用服务端默认） */
  maxTokens: number = 0;
  /** 默认核采样；<0 表示不发（对齐上游 AiGenerationParams.topP） */
  topP: number = -1;
  /** 推理强度：off/auto 不发；low/medium/high/xhigh/max 按厂商映射到请求参数 */
  reasoningLevel: string = AI_REASONING_AUTO;
  /** 上下文窗口（对齐 AiModelProfile.contextWindow），供 PromptBuilder 算预算 */
  contextWindow: number = 0;
  /** 单次请求超时（ms） */
  timeoutMs: number = DEFAULT_AI_TIMEOUT_MS;
  /** 额外重试次数（交给 HttpClient） */
  retry: number = 0;
  /** 额外请求头（如 OpenRouter 的 HTTP-Referer） */
  extraHeaders: Map<string, string> = new Map<string, string>();

  /** 模型档案标注了某能力位才返回 true；未标注（空）按兼容旧行为放行 */
  supports(capability: string): boolean {
    return this.capabilities.length === 0 || this.capabilities.indexOf(capability) >= 0;
  }

  /** 配置自检；返回 '' 表示可用，否则返回中文原因（不含密钥） */
  validate(): string {
    if (this.serviceType === AI_SERVICE_TYPE_IMAGE) {
      return '图像生成服务商已记录，但本工程只实现文本对话，无法用它发起请求';
    }
    if (this.protocol.length > 0 && this.protocol !== AI_PROTOCOL_OPENAI_CHAT &&
      this.protocol !== AI_PROTOCOL_OPENAI_CHAT_COMPLETIONS) {
      return '协议 ' + this.protocol + ' 未实现（当前只支持 OpenAI Chat Completions）';
    }
    if (this.baseUrl.length === 0) {
      return 'baseUrl 未配置';
    }
    if (!AiProviderConfig.isHttpUrl(this.baseUrl)) {
      return 'baseUrl 必须以 http:// 或 https:// 开头';
    }
    if (this.authType !== AiAuthType.NONE && this.apiKey.length === 0) {
      return 'apiKey 未配置（认证方式=' + this.authType + '）';
    }
    if (this.apiKey.startsWith(SECRET_REF_PREFIX)) {
      return 'apiKey 是密钥引用（' + SECRET_REF_PREFIX + '），本层不支持解析，请填入明文或改用 authType=none';
    }
    if (this.model.length === 0) {
      return 'model 未配置';
    }
    return '';
  }

  static isHttpUrl(url: string): boolean {
    const lower: string = url.toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  /** 打码后的 key，可安全放进日志 */
  maskedApiKey(): string {
    return maskSecret(this.apiKey);
  }

  /** 可安全写日志的配置摘要 */
  describe(): string {
    return 'provider=' + (this.name.length > 0 ? this.name : this.id) +
      ' baseUrl=' + this.baseUrl +
      ' model=' + this.model +
      ' key=' + (this.apiKey.length > 0 ? this.maskedApiKey() : '（未配置）');
  }

  copy(): AiProviderConfig {
    const out = new AiProviderConfig();
    out.id = this.id;
    out.name = this.name;
    out.protocol = this.protocol;
    out.baseUrl = this.baseUrl;
    out.chatPath = this.chatPath;
    out.modelsPath = this.modelsPath;
    out.modelsUrl = this.modelsUrl;
    out.serviceType = this.serviceType;
    out.apiKey = this.apiKey;
    out.authType = this.authType;
    out.apiKeyHeaderName = this.apiKeyHeaderName;
    out.model = this.model;
    out.temperature = this.temperature;
    out.maxTokens = this.maxTokens;
    out.topP = this.topP;
    out.reasoningLevel = this.reasoningLevel;
    out.contextWindow = this.contextWindow;
    out.timeoutMs = this.timeoutMs;
    out.retry = this.retry;
    this.extraHeaders.forEach((value: string, key: string) => {
      out.extraHeaders.set(key, value);
    });
    return out;
  }
}

/**
 * 拼 URL：baseUrl 去尾斜杠 + path 补前导斜杠。path 本身是绝对 URL 时直接用它
 * （某些平台把完整地址塞在 chatPath 里）。
 */
export function resolveEndpoint(baseUrl: string, path: string): string {
  if (AiProviderConfig.isHttpUrl(path)) {
    return path;
  }
  let base: string = baseUrl;
  while (base.length > 0 && base.charAt(base.length - 1) === '/') {
    base = base.substring(0, base.length - 1);
  }
  if (path.length === 0) {
    return base;
  }
  const tail: string = path.charAt(0) === '/' ? path : ('/' + path);
  return base + tail;
}

// ───────────────────────── 请求 / 响应 ─────────────────────────

/** 一次 chat 调用的输入。model/temperature/maxTokens 留空则用配置默认值 */
export class ChatRequest {
  messages: PromptMessage[] = [];
  model: string = '';
  /** <0 → 用配置 */
  temperature: number = -1;
  /** <=0 → 用配置 */
  maxTokens: number = 0;
  /** <=0 → 不发 */
  topP: number = -1;
  /** true → 请求头 body 带 stream:true，响应按 SSE 累加 */
  stream: boolean = false;
  /** 可选取消令牌：UI「停止生成」用；null = 不可取消 */
  cancellation: RequestCancellation | null = null;
  /** 本轮暴露给模型的工具定义（空 = 不发起 function calling，行为与旧版完全一致） */
  tools: AiToolDefinition[] = [];
}

/** 一次 chat 调用的输出 */
export class ChatResponse {
  /** 模型输出正文 */
  text: string = '';
  /** 思考过程（DeepSeek-R1 / GLM 的 reasoning_content），没有则为空串 */
  reasoning: string = '';
  /** 服务端回报的模型名 */
  model: string = '';
  /** 'stop' / 'length' / '' */
  finishReason: string = '';
  promptTokens: number = 0;
  completionTokens: number = 0;
  totalTokens: number = 0;
  /** 原始响应体（调试用；调用方负责别把整段写进日志） */
  rawBody: string = '';
  /** 是否走的流式累加路径 */
  streamed: boolean = false;
  /** 累加到的 SSE 分块数（非流式为 0） */
  chunkCount: number = 0;
  /** 模型请求执行的工具调用（空 = 普通文本回复） */
  toolCalls: AiToolCall[] = [];

  /** 是否拿到了可用正文 */
  hasText(): boolean {
    return this.text.trim().length > 0;
  }

  /** 是否是「请执行工具」的回复（此时 text 常为空，不能按空内容报错） */
  hasToolCalls(): boolean {
    return this.toolCalls.length > 0;
  }
}

/** SSE 分片累计中的单条 tool_call（显式类，避免对象字面量类型） */
class ToolCallAccumulator {
  id: string = '';
  name: string = '';
  args: string = '';
}

// ───────────────────────── HTTP 传输抽象 ─────────────────────────

/** 传输层结果（网络失败也返回对象，不抛） */
export class AiHttpResult {
  ok: boolean = false;
  /** HTTP 状态码；网络层失败为 0 */
  code: number = 0;
  body: string = '';
  error: string = '';
  /** 耗时（ms） */
  callTime: number = 0;

  static success(code: number, body: string, callTime: number): AiHttpResult {
    const out = new AiHttpResult();
    out.ok = true;
    out.code = code;
    out.body = body;
    out.callTime = callTime;
    return out;
  }

  static failure(code: number, error: string, callTime: number): AiHttpResult {
    const out = new AiHttpResult();
    out.ok = false;
    out.code = code;
    out.error = error;
    out.callTime = callTime;
    return out;
  }
}

/**
 * 传输层接口。把 HTTP 抽出来，一是为了单测能注入假传输（不碰 @ohos.net.http），
 * 二是将来要换 WebSocket / gRPC 网关时不用动协议逻辑。
 */
export interface AiHttpTransport {
  postJson(url: string, body: string, headers: Map<string, string>,
    timeoutMs: number, retry: number, cancellation?: RequestCancellation | null): Promise<AiHttpResult>;
  /** 可选：拉模型列表用 GET。老的单测假传输没实现时，调用方明确报「传输不支持」。 */
  getJson?(url: string, headers: Map<string, string>,
    timeoutMs: number, retry: number, cancellation?: RequestCancellation | null): Promise<AiHttpResult>;
  /**
   * 可选：真流式 POST。每收到一块响应文本就调 onChunk，全部结束后返回聚合结果
   * （body 为完整原始 SSE 文本）。老的单测假传输未实现时回退 postJson。
   */
  postJsonStream?(url: string, body: string, headers: Map<string, string>,
    timeoutMs: number, retry: number, onChunk: (text: string) => void,
    cancellation?: RequestCancellation | null): Promise<AiHttpResult>;
  /** 可选：当前传输是否真的能边收边回调（默认 postJsonStream 存在即视为支持，测试假实现可不写） */
  supportsStreaming?(): boolean;
}

/** 默认传输：走 net/HttpClient（带限流 + 指数退避重试 + 字符集智能解码） */
export class HttpClientTransport implements AiHttpTransport {
  async postJson(url: string, body: string, headers: Map<string, string>,
    timeoutMs: number, retry: number,
    cancellation: RequestCancellation | null = null): Promise<AiHttpResult> {
    const startedAt: number = Date.now();
    const req = new HttpRequest(url);
    req.setMethod(RequestMethod.POST);
    req.setBody(body);
    req.useCookie = false; // 不污染书源的 cookie 域
    req.setTimeout(timeoutMs, timeoutMs);
    req.setRetry(retry);
    if (cancellation !== null) {
      req.cancellation = cancellation;
    }
    headers.forEach((value: string, key: string) => {
      req.header(key, value);
    });
    const resp: StrResponse = await HttpClient.request(req);
    const cost: number = resp.callTime > 0 ? resp.callTime : (Date.now() - startedAt);
    if (resp.ok) {
      return AiHttpResult.success(resp.code, resp.body, cost);
    }
    return AiHttpResult.failure(resp.code, resp.error.length > 0 ? resp.error : 'HTTP ' + resp.code, cost);
  }

  supportsStreaming(): boolean {
    try {
      return typeof http.createHttp === 'function';
    } catch (e) {
      return false;
    }
  }

  /**
   * 真流式 POST：@ohos.net.http requestInStream + dataReceive。
   * onChunk 收到的是解码后的响应文本片段（可能把一帧 SSE 切在任意位置，由上层攒帧）。
   *
   * 两个关键点：
   * - requestInStream 的 Promise 可能只给响应码；必须等 dataEnd 事件才说明响应体收完，
   *   否则会在最后几块到达前 settled=true 并把它们丢掉。
   * - retry 只在尚未收到任何片段时重试；已经向 UI 发过增量后无法回滚气泡，直接失败。
   */
  async postJsonStream(url: string, body: string, headers: Map<string, string>,
    timeoutMs: number, retry: number, onChunk: (text: string) => void,
    cancellation: RequestCancellation | null = null): Promise<AiHttpResult> {
    const startedAt: number = Date.now();
    const extra: number = Number.isFinite(retry) && retry > 0 ? Math.floor(retry) : 0;
    const maxAttempts: number = Math.max(1, extra + 1);
    let lastFailure: AiHttpResult = AiHttpResult.failure(0, '网络请求失败', 0);

    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      if (RequestCancellation.isCancelled(cancellation)) {
        return AiHttpResult.failure(0, '已取消', Date.now() - startedAt);
      }
      let request: http.HttpRequest;
      try {
        request = http.createHttp();
      } catch (raw) {
        // Node 单测/未注入 NetworkKit 的平台没有 createHttp：退回普通请求（无增量但保持可用）
        return await this.postJson(url, body, headers, timeoutMs, retry, cancellation);
      }
      let statusCode: number = 0;
      let fullBody: string = '';
      let emitted: boolean = false;
      let dataEnded: boolean = false;
      let settled: boolean = false;
      let retryable: boolean = false;
      let result: AiHttpResult = AiHttpResult.failure(0, '网络请求失败', 0);
      const decoder = util.TextDecoder.create('utf-8');
      try {
        const headerObj: Record<string, string> = {};
        headers.forEach((value: string, key: string): void => {
          headerObj[key] = value;
        });
        request.on('dataReceive', (chunk: ArrayBuffer): void => {
          if (settled) {
            return;
          }
          try {
            const text: string = decoder.decodeToString(new Uint8Array(chunk), { stream: true });
            if (text.length > 0) {
              emitted = true;
              fullBody += text;
              try {
                onChunk(text);
              } catch (ignore) {
                // 回调异常不能打断网络读取
              }
            }
          } catch (ignore) {
            // 单块解码异常忽略，后续块继续
          }
        });
        request.on('dataEnd', (): void => {
          dataEnded = true;
        });
        const options: http.HttpRequestOptions = {
          method: http.RequestMethod.POST,
          header: headerObj,
          extraData: body,
          connectTimeout: timeoutMs,
          readTimeout: timeoutMs,
          expectDataType: http.HttpDataType.STRING,
          usingCache: false
        };
        if (cancellation !== null) {
          cancellation.bind(request);
        }
        statusCode = await request.requestInStream(url, options);
        if (statusCode >= 200 && statusCode < 300) {
          // 等待 dataEnd：Promise 可能只返回响应码，后面 dataReceive 还会继续到达
          while (!dataEnded) {
            if (RequestCancellation.isCancelled(cancellation)) {
              throw new Error('已取消');
            }
            await new Promise<void>((resolve: () => void): void => {
              setTimeout((): void => {
                resolve();
              }, 50);
            });
          }
          try {
            const tail: string = decoder.decodeToString(new Uint8Array(0), { stream: false });
            if (tail.length > 0) {
              fullBody += tail;
            }
          } catch (ignore) {
            // 冲刷尾巴失败忽略
          }
          settled = true;
          const cost: number = Date.now() - startedAt;
          return AiHttpResult.success(statusCode, fullBody, cost);
        }
        settled = true;
        const cost: number = Date.now() - startedAt;
        result = AiHttpResult.failure(statusCode, 'HTTP ' + statusCode, cost);
        if (statusCode >= 500 && !emitted && attempt + 1 < maxAttempts) {
          retryable = true;
        }
      } catch (raw) {
        settled = true;
        const cost: number = Date.now() - startedAt;
        if (RequestCancellation.isCancelled(cancellation)) {
          return AiHttpResult.failure(statusCode, '已取消', cost);
        }
        const e = raw as Error;
        const msg: string = e !== undefined && e !== null && e.message !== undefined
          ? e.message : `${raw}`;
        result = AiHttpResult.failure(statusCode, '网络请求失败：' + msg, cost);
        if (!emitted && attempt + 1 < maxAttempts) {
          retryable = true;
        }
      } finally {
        settled = true;
        if (cancellation !== null) {
          cancellation.unbind();
        }
        try {
          request.off('dataReceive');
        } catch (ignore) {
          // 解绑失败不影响结果
        }
        try {
          request.off('dataEnd');
        } catch (ignore) {
          // 解绑失败不影响结果
        }
        try {
          request.destroy();
        } catch (ignore) {
          // destroy 失败不影响结果
        }
      }
      lastFailure = result;
      if (!retryable) {
        return result;
      }
      // 指数退避重试（最多 1.5s）；取消在下轮开头检查/退避后退出
      const backoff: number = Math.min(1500, 250 * (attempt + 1));
      await new Promise<void>((resolve: () => void): void => {
        setTimeout((): void => {
          resolve();
        }, backoff);
      });
    }
    return lastFailure;
  }

  /** GET（拉 /models），复用同一套超时/重试/取消/解码逻辑 */
  async getJson(url: string, headers: Map<string, string>,
    timeoutMs: number, retry: number,
    cancellation: RequestCancellation | null = null): Promise<AiHttpResult> {
    const startedAt: number = Date.now();
    const req = new HttpRequest(url);
    req.setMethod(RequestMethod.GET);
    req.useCookie = false;
    req.setTimeout(timeoutMs, timeoutMs);
    req.setRetry(retry);
    if (cancellation !== null) {
      req.cancellation = cancellation;
    }
    headers.forEach((value: string, key: string) => {
      req.header(key, value);
    });
    const resp: StrResponse = await HttpClient.request(req);
    const cost: number = resp.callTime > 0 ? resp.callTime : (Date.now() - startedAt);
    if (resp.ok) {
      return AiHttpResult.success(resp.code, resp.body, cost);
    }
    return AiHttpResult.failure(resp.code, resp.error.length > 0 ? resp.error : 'HTTP ' + resp.code, cost);
  }
}

// ───────────────────────── 提供方接口 ─────────────────────────

/** 提供方抽象：只要能把消息发出去拿回一段文本 */
export interface AiProvider {
  chat(req: ChatRequest): Promise<ChatResponse>;
}

// ───────────────────────── 模型列表 / 连接测试 ─────────────────────────

/** 服务端 /models 返回的一条可用模型（对齐上游 AiAvailableModel） */
export class AiAvailableModel {
  id: string = '';
  name: string = '';
  contextWindow: number = 0;
  maxOutputTokens: number = 0;

  constructor(id: string, name: string, contextWindow: number = 0, maxOutputTokens: number = 0) {
    this.id = id;
    this.name = name;
    this.contextWindow = contextWindow;
    this.maxOutputTokens = maxOutputTokens;
  }
}

/** 一次「测试连接」的结果。对齐上游：测试 = 拉一次模型列表，成功即连通。 */
export class AiTestResult {
  ok: boolean = false;
  message: string = '';
  modelCount: number = 0;
  models: AiAvailableModel[] = [];
  costMs: number = 0;
}

/** 增量 SSE 解析：只负责把 `delta.content` 取出回调给 UI，最终结果仍由 parseSseResponse 生成 */
class SseDeltaState {
  private buffer: string = '';
  private onDelta: (delta: string) => void;
  private done: boolean = false;

  constructor(onDelta: (delta: string) => void) {
    this.onDelta = onDelta;
  }

  feed(chunk: string): void {
    if (this.done || chunk.length === 0) {
      return;
    }
    this.buffer += chunk;
    this.buffer = this.buffer.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    while (true) {
      const idx: number = this.buffer.indexOf('\n\n');
      if (idx < 0) {
        break;
      }
      const event: string = this.buffer.substring(0, idx);
      this.buffer = this.buffer.substring(idx + 2);
      this.consumeEvent(event);
    }
  }

  private consumeEvent(event: string): void {
    const lines: string[] = event.split('\n');
    const dataParts: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line: string = lines[i];
      if (line.startsWith('data:')) {
        dataParts.push(line.substring(5).replace(/^\s+/, ''));
      }
    }
    if (dataParts.length === 0) {
      return;
    }
    const payload: string = dataParts.join('\n').trim();
    if (payload.length === 0 || payload === '[DONE]') {
      if (payload === '[DONE]') {
        this.done = true;
      }
      return;
    }
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(payload);
    if (root === null) {
      return;
    }
    const choices: ESObject[] = JsonUtils.getArray(root, 'choices') ?? [];
    if (choices.length === 0) {
      return;
    }
    const first: Record<string, ESObject> | null = JsonUtils.parseObject(JsonUtils.stringify(choices[0]));
    if (first === null) {
      return;
    }
    const delta: Record<string, ESObject> | null = JsonUtils.getObject(first, 'delta');
    if (delta === null) {
      return;
    }
    const piece: string = OpenAiCompatProvider.extractContent(delta);
    if (piece.length > 0) {
      try {
        this.onDelta(piece);
      } catch (ignore) {
        // UI 回调异常不能打断解析
      }
    }
  }
}

// ───────────────────────── OpenAI 兼容实现 ─────────────────────────

/**
 * OpenAI 兼容实现（/chat/completions）。厂商差异全靠配置：
 *   DeepSeek  : baseUrl=https://api.deepseek.com/v1, model=deepseek-chat
 *   Kimi      : baseUrl=https://api.moonshot.cn/v1, model=moonshot-v1-8k
 *   GLM       : baseUrl=https://open.bigmodel.cn/api/paas/v4, model=glm-4
 *   Ollama    : baseUrl=http://127.0.0.1:11434/v1, authType=none, model=qwen2.5
 */
export class OpenAiCompatProvider implements AiProvider {
  private config: AiProviderConfig;
  private transport: AiHttpTransport;

  constructor(config: AiProviderConfig, transport?: AiHttpTransport) {
    this.config = config;
    this.transport = transport !== undefined && transport !== null
      ? transport : new HttpClientTransport();
  }

  /** 配置只读访问（返回副本，防止外部改到正在用的配置） */
  getConfig(): AiProviderConfig {
    return this.config.copy();
  }

  /**
   * 拉取模型列表。URL 优先级与上游 OpenAiChatHandler 一致：
   * modelsUrl（完整地址） > baseUrl + modelsPath > baseUrl + /models。
   * 认证头与 chat 共用 composeHeaders（含自定义头），避免「测试能过、实际请求缺头」。
   */
  async fetchModels(cancellation: RequestCancellation | null = null): Promise<AiAvailableModel[]> {
    const name: string = this.config.name.length > 0 ? this.config.name : this.config.id;
    if (this.config.serviceType === AI_SERVICE_TYPE_IMAGE) {
      throw new AiProviderError(name, '拉取模型', 0, '图像服务商未移植，无法调用');
    }
    if (this.config.baseUrl.length === 0 || !AiProviderConfig.isHttpUrl(this.config.baseUrl)) {
      throw new AiProviderError(name, '拉取模型', 0, 'baseUrl 必须以 http:// 或 https:// 开头');
    }
    if (this.transport.getJson === undefined) {
      throw new AiProviderError(name, '拉取模型', 0, '当前传输层不支持 GET');
    }
    const url: string = OpenAiCompatProvider.resolveModelsUrl(this.config);
    let res: AiHttpResult;
    try {
      res = await this.transport.getJson!(url, OpenAiCompatProvider.composeHeaders(this.config),
        this.config.timeoutMs, this.config.retry, cancellation);
    } catch (e) {
      const err = e as Error;
      const msg: string = err !== undefined && err !== null && err.message !== undefined
        ? err.message : '未知传输层异常';
      throw new AiProviderError(name, '拉取模型', 0,
        errorSnippet(msg, this.config.apiKey, ERROR_SNIPPET_MAX));
    }
    if (!res.ok) {
      const raw: string = res.body.length > 0 ? res.body : res.error;
      throw new AiProviderError(name, '拉取模型', res.code,
        errorSnippet(raw, this.config.apiKey, ERROR_SNIPPET_MAX));
    }
    return OpenAiCompatProvider.parseModelsResponse(res.body, this.config.apiKey);
  }

  /** 测试连接 = 拉一次模型列表（上游 AiProviderEditViewModel.testConnection 同款） */
  async testConnection(cancellation: RequestCancellation | null = null): Promise<AiTestResult> {
    const out = new AiTestResult();
    const startedAt: number = Date.now();
    try {
      const models: AiAvailableModel[] = await this.fetchModels(cancellation);
      out.ok = true;
      out.models = models;
      out.modelCount = models.length;
      out.message = models.length > 0
        ? `AI 连接测试成功（共找到 ${models.length} 个模型）` : 'AI 连接测试成功，但未找到任何模型';
    } catch (e) {
      out.ok = false;
      out.message = 'AI 连接测试失败: ' + AiChatErrorText.of(e);
    }
    out.costMs = Date.now() - startedAt;
    return out;
  }

  async chat(req: ChatRequest): Promise<ChatResponse> {
    return await this.execute(req, req.stream);
  }

  /**
   * 流式版本。传 onDelta 且传输层支持 postJsonStream 时，真实增量回调；
   * 否则退回完整 body 后解析（老假传输/不支持流式平台仍可用）。
   */
  async streamChat(req: ChatRequest, onDelta: ((delta: string) => void) | null = null): Promise<ChatResponse> {
    if (onDelta !== null) {
      const canStream: boolean = this.transport.postJsonStream !== undefined
        && (this.transport.supportsStreaming === undefined || this.transport.supportsStreaming());
      if (!canStream) {
        // 上层想要真流式但当前传输不支持（测试替身 / 无 NetworkKit 平台）：
        // 退回非流式请求，保证聊天仍可用（UI 会走原有分段显示）。
        return await this.execute(req, false, null);
      }
    }
    return await this.execute(req, true, onDelta);
  }

  private async execute(req: ChatRequest, stream: boolean,
    onDelta: ((delta: string) => void) | null = null): Promise<ChatResponse> {
    const name: string = this.config.name.length > 0 ? this.config.name : this.config.id;

    // ① 配置自检（不含密钥）
    const problem: string = this.config.validate();
    if (problem.length > 0) {
      throw new AiProviderError(name, '配置校验', 0, problem);
    }
    // ② 消息非空
    if (req.messages.length === 0) {
      throw new AiProviderError(name, '请求校验', 0, 'messages 为空');
    }
    // ③ 模型必须能定下来
    const model: string = req.model.length > 0 ? req.model : this.config.model;
    if (model.length === 0) {
      throw new AiProviderError(name, '请求校验', 0, '既没有请求级 model 也没有配置级 model');
    }

    const url: string = resolveEndpoint(this.config.baseUrl, this.config.chatPath);
    const body: string = OpenAiCompatProvider.composeChatRequestBody(req, this.config, stream, model);
    const headers: Map<string, string> = OpenAiCompatProvider.composeHeaders(this.config);

    // ④ 发请求；传输层异常也要变成带上下文的错（且已脱敏）
    let res: AiHttpResult;
    const canStream: boolean = stream && onDelta !== null && this.transport.postJsonStream !== undefined
      && (this.transport.supportsStreaming === undefined || this.transport.supportsStreaming());
    const deltaParser: SseDeltaState | null = canStream ? new SseDeltaState(onDelta as (delta: string) => void) : null;
    try {
      if (canStream && this.transport.postJsonStream !== undefined) {
        res = await this.transport.postJsonStream(url, body, headers, this.config.timeoutMs,
          this.config.retry, (text: string): void => {
            if (deltaParser !== null) {
              deltaParser.feed(text);
            }
          }, req.cancellation);
      } else {
        res = await this.transport.postJson(url, body, headers, this.config.timeoutMs,
          this.config.retry, req.cancellation);
      }
    } catch (e) {
      const err = e as Error;
      const msg: string = err !== undefined && err !== null && err.message !== undefined
        ? err.message : '未知传输层异常';
      throw new AiProviderError(name, 'chat 请求', 0,
        errorSnippet(msg, this.config.apiKey, ERROR_SNIPPET_MAX));
    }

    // ⑤ 非 2xx：带状态码 + 脱敏片段
    if (!res.ok) {
      const raw: string = res.body.length > 0 ? res.body : res.error;
      throw new AiProviderError(name, stream ? 'chat 流式请求' : 'chat 请求', res.code,
        errorSnippet(raw, this.config.apiKey, ERROR_SNIPPET_MAX));
    }

    // ⑥ 解析
    const parsed: ChatResponse = stream
      ? OpenAiCompatProvider.parseSseResponse(res.body, name, this.config.apiKey)
      : OpenAiCompatProvider.parseChatResponse(res.body, name, this.config.apiKey);
    if (parsed.model.length === 0) {
      parsed.model = model;
    }
    parsed.rawBody = res.body;
    return parsed;
  }

  // ── 纯函数部分（不碰网络，Node 里可直接断言） ──

  /**
   * 模型列表地址。上游优先级：modelsPath（非空且非默认）> modelsUrl > baseUrl + /models。
   * 本工程 modelsPath 默认是 '/models'，此时不能盖掉预设填的 modelsUrl（如 DeepSeek 的独立域名）。
   */
  static resolveModelsUrl(config: AiProviderConfig): string {
    const path: string = config.modelsPath.trim();
    if (path.length > 0 && path !== DEFAULT_MODELS_PATH) {
      return resolveEndpoint(config.baseUrl, path);
    }
    if (config.modelsUrl.trim().length > 0) {
      return config.modelsUrl.trim();
    }
    return resolveEndpoint(config.baseUrl, DEFAULT_MODELS_PATH);
  }

  /**
   * 解析 OpenAI 风格 {"data":[{"id":...,"display_name":...}]}。
   * 兼容 displayName/name、context_window/contextWindow、max_tokens/maxTokens，
   * 以及部分网关直接返回 id 字符串数组的形状。脏数据跳过，不让一条坏记录毁掉整批。
   */
  static parseModelsResponse(body: string, apiKey: string): AiAvailableModel[] {
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(body);
    if (root === null) {
      throw new AiProviderError('models', '响应解析', 0,
        '模型列表不是合法 JSON：' + errorSnippet(body, apiKey, 120));
    }
    const apiError: string = OpenAiCompatProvider.extractApiError(root);
    if (apiError.length > 0) {
      throw new AiProviderError('models', '服务端报错', 0, errorSnippet(apiError, apiKey, ERROR_SNIPPET_MAX));
    }
    const rawItems: ESObject[] = JsonUtils.getArray(root, 'data') ?? [];
    const out: AiAvailableModel[] = [];
    for (let i = 0; i < rawItems.length; i++) {
      const raw: ESObject = rawItems[i];
      if (typeof raw === 'string') {
        const id: string = (raw as string).trim();
        if (id.length > 0) {
          out.push(new AiAvailableModel(id, id));
        }
        continue;
      }
      const obj: Record<string, ESObject> | null = JsonUtils.parseObject(JsonUtils.stringify(raw));
      if (obj === null) {
        continue;
      }
      const id: string = JsonUtils.getString(obj, 'id', '').trim();
      if (id.length === 0) {
        continue;
      }
      const name: string = JsonUtils.getString(obj, 'display_name',
        JsonUtils.getString(obj, 'displayName', JsonUtils.getString(obj, 'name', id)));
      const window: number = OpenAiCompatProvider.readInt(obj, 'context_window',
        OpenAiCompatProvider.readInt(obj, 'contextWindow', 0));
      const maxTokens: number = OpenAiCompatProvider.readInt(obj, 'max_tokens',
        OpenAiCompatProvider.readInt(obj, 'maxTokens', 0));
      out.push(new AiAvailableModel(id, name.length > 0 ? name : id, window, maxTokens));
    }
    return out;
  }

  private static readInt(obj: Record<string, ESObject>, key: string, def: number): number {
    const raw: ESObject = obj[key];
    if (typeof raw === 'number') {
      const n: number = raw as number;
      return Number.isFinite(n) ? Math.trunc(n) : def;
    }
    if (typeof raw === 'string') {
      const n: number = Number.parseInt(raw as string, 10);
      return Number.isNaN(n) ? def : n;
    }
    return def;
  }

  /** 组装请求头（内容里含 apiKey，**绝不可整体打日志**，要打就用 config.describe()） */
  static composeHeaders(config: AiProviderConfig): Map<string, string> {
    const headers = new Map<string, string>();
    headers.set('content-type', 'application/json; charset=utf-8');
    headers.set('accept', 'application/json');
    if (config.authType === AiAuthType.BEARER && config.apiKey.length > 0) {
      headers.set('authorization', 'Bearer ' + config.apiKey);
    } else if (config.authType === AiAuthType.HEADER && config.apiKey.length > 0) {
      const headerName: string = config.apiKeyHeaderName.length > 0
        ? config.apiKeyHeaderName : 'api-key';
      headers.set(headerName, config.apiKey);
    }
    // 上游 AiProviderRegistry 给 OpenCode 会话注入 x-opencode-session；没有会话概念时用配置 id 稳定标识，
    // 用户自定义头可覆盖（与上游 customHeaders 优先级一致）。
    if ((config.id + ' ' + config.name + ' ' + config.baseUrl).toLowerCase().indexOf('opencode') >= 0) {
      headers.set('x-opencode-session', config.id);
    }
    config.extraHeaders.forEach((value: string, key: string) => {
      headers.set(key, value);
    });
    return headers;
  }

  /** 组装 /chat/completions 请求体 JSON */
  static composeChatRequestBody(req: ChatRequest, config: AiProviderConfig,
    stream: boolean, model: string): string {
    const temperature: number = req.temperature >= 0 ? req.temperature : config.temperature;
    const maxTokens: number = req.maxTokens > 0 ? req.maxTokens : config.maxTokens;
    const topP: number = req.topP >= 0 ? req.topP : config.topP;

    const parts: string[] = [];
    parts.push('"model":' + OpenAiCompatProvider.jsonString(model));
    parts.push('"messages":' + OpenAiCompatProvider.jsonMessages(req.messages));
    if (temperature >= 0) {
      parts.push('"temperature":' + OpenAiCompatProvider.jsonNumber(temperature));
    }
    if (maxTokens > 0) {
      parts.push('"max_tokens":' + Math.trunc(maxTokens).toString());
    }
    if (topP >= 0) {
      parts.push('"top_p":' + OpenAiCompatProvider.jsonNumber(topP));
    }
    const reasoning: string = AI_REASONING_SENDABLE.indexOf(config.reasoningLevel) >= 0
      ? config.reasoningLevel : '';
    if (reasoning.length > 0) {
      const identity: string = (config.id + ' ' + config.name + ' ' + config.baseUrl).toLowerCase();
      if (identity.indexOf('mimo') >= 0 || identity.indexOf('xiaomi') >= 0) {
        // 上游 AiReasoningLevel.effortFor：MiMo 不认 reasoning_effort，发了会被忽略/报错
      } else if (identity.indexOf('glm') >= 0 || identity.indexOf('zhipu') >= 0 ||
        identity.indexOf('bigmodel') >= 0) {
        // 上游 applyZhipuThinking：GLM 用 thinking 对象而不是 reasoning_effort
        parts.push('"thinking":' +
          '{"type":"enabled","output_config":{"effort":' + OpenAiCompatProvider.jsonString(reasoning) + '}}');
      } else {
        parts.push('"reasoning_effort":' + OpenAiCompatProvider.jsonString(reasoning));
      }
    }
    if (stream) {
      parts.push('"stream":true');
    }
    // 工具定义：空数组不发，保持与旧版请求体逐字节一致；非空按 OpenAI tools 形状序列化
    if (req.tools.length > 0) {
      parts.push('"tools":' + toolsToJson(req.tools));
    }
    return '{' + parts.join(',') + '}';
  }

  static jsonMessages(messages: PromptMessage[]): string {
    const items: string[] = [];
    for (let i = 0; i < messages.length; i++) {
      const one: PromptMessage = messages[i];
      const role: string = one.role === ChatRole.SYSTEM ? 'system'
        : (one.role === ChatRole.ASSISTANT ? 'assistant'
          : (one.role === ChatRole.TOOL ? 'tool' : 'user'));
      if (one.role === ChatRole.TOOL) {
        // 工具结果回灌：{"role":"tool","tool_call_id":"call_x","content":"..."}
        items.push('{"role":"tool","tool_call_id":' + OpenAiCompatProvider.jsonString(one.toolCallId) +
          ',"content":' + OpenAiCompatProvider.jsonString(one.content) + '}');
      } else if (one.role === ChatRole.ASSISTANT && one.toolCallsJson.length > 0) {
        // 助手发起工具调用：content 为 null（OpenAI 约定），带 tool_calls 数组
        items.push('{"role":"assistant","content":null,"tool_calls":' + one.toolCallsJson + '}');
      } else {
        items.push('{"role":' + OpenAiCompatProvider.jsonString(role) +
          ',"content":' + OpenAiCompatProvider.jsonString(one.content) + '}');
      }
    }
    return '[' + items.join(',') + ']';
  }

  static jsonNumber(value: number): string {
    if (!Number.isFinite(value)) {
      return '0';
    }
    return value.toString();
  }

  /** JSON 字符串转义（不依赖 JSON.stringify，保证转义表可被断言） */
  static jsonString(text: string): string {
    const out: string[] = ['"'];
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      const code: number = text.charCodeAt(i);
      if (ch === '"') {
        out.push('\\"');
      } else if (ch === '\\') {
        out.push('\\\\');
      } else if (ch === '\n') {
        out.push('\\n');
      } else if (ch === '\r') {
        out.push('\\r');
      } else if (ch === '\t') {
        out.push('\\t');
      } else if (code < 0x20) {
        out.push('\\u' + OpenAiCompatProvider.hex4(code));
      } else {
        out.push(ch);
      }
    }
    out.push('"');
    return out.join('');
  }

  static hex4(code: number): string {
    const digits: string = '0123456789abcdef';
    const n: number = code & 0xffff;
    return digits.charAt((n >> 12) & 0xf) + digits.charAt((n >> 8) & 0xf) +
      digits.charAt((n >> 4) & 0xf) + digits.charAt(n & 0xf);
  }

  /**
   * 从响应体里抠出服务端错误信息（OpenAI 风格 {"error":{"message":...,"code":...}}）。
   * 不是这个形状返回空串。
   */
  static extractApiError(root: Record<string, ESObject>): string {
    const errValue: ESObject = root['error'];
    if (errValue === null || errValue === undefined) {
      return '';
    }
    const errObj: Record<string, ESObject> | null = JsonUtils.parseObject(
      JsonUtils.stringify(errValue));
    if (errObj === null) {
      const asString: string = JsonUtils.toStringValue(errValue, '');
      return asString;
    }
    const message: string = JsonUtils.getString(errObj, 'message', '');
    if (message.length > 0) {
      return message;
    }
    const code: string = JsonUtils.getString(errObj, 'code', '');
    return code.length > 0 ? code : 'AI 提供方返回了错误对象';
  }

  /** message.content 可能是字符串，也可能是 [{type:'text',text:'...'}] 数组 */
  static extractContent(msg: Record<string, ESObject>): string {
    const raw: ESObject = msg['content'];
    if (raw === null || raw === undefined) {
      return '';
    }
    if (typeof raw === 'string') {
      return raw as string;
    }
    if (Array.isArray(raw)) {
      const parts: ESObject[] = raw as ESObject[];
      const texts: string[] = [];
      for (let i = 0; i < parts.length; i++) {
        const part: ESObject = parts[i];
        const partObj: Record<string, ESObject> | null = JsonUtils.parseObject(
          JsonUtils.stringify(part));
        if (partObj !== null) {
          const text: string = JsonUtils.getString(partObj, 'text', '');
          if (text.length > 0) {
            texts.push(text);
          }
        }
      }
      return texts.join('');
    }
    return '';
  }

  /** 解析非流式响应体 */
  static parseChatResponse(body: string, providerName: string, apiKey: string): ChatResponse {
    const root: Record<string, ESObject> | null = JsonUtils.parseObject(body);
    if (root === null) {
      throw new AiProviderError(providerName, '响应解析', 0,
        '响应不是合法 JSON 对象：' + errorSnippet(body, apiKey, 120));
    }
    const apiError: string = OpenAiCompatProvider.extractApiError(root);
    if (apiError.length > 0) {
      throw new AiProviderError(providerName, '服务端报错', 0,
        errorSnippet(apiError, apiKey, ERROR_SNIPPET_MAX));
    }

    const out = new ChatResponse();
    out.model = JsonUtils.getString(root, 'model', '');
    const choices: ESObject[] = JsonUtils.getArray(root, 'choices') ?? [];
    if (choices.length === 0) {
      throw new AiProviderError(providerName, '响应解析', 0,
        'choices 为空：' + errorSnippet(body, apiKey, 120));
    }
    const first: Record<string, ESObject> | null = JsonUtils.parseObject(
      JsonUtils.stringify(choices[0]));
    if (first === null) {
      throw new AiProviderError(providerName, '响应解析', 0, 'choices[0] 不是对象');
    }

    out.finishReason = JsonUtils.getString(first, 'finish_reason', '');
    const message: Record<string, ESObject> | null = JsonUtils.getObject(first, 'message');
    if (message !== null) {
      out.text = OpenAiCompatProvider.extractContent(message);
      const reasoning: string = JsonUtils.getString(message, 'reasoning_content', '');
      out.reasoning = reasoning.length > 0 ? reasoning : JsonUtils.getString(message, 'reasoning', '');
      // tool_calls：模型请求执行的工具；text 可能为空，这是合法的
      out.toolCalls = parseToolCalls(message);
    } else {
      // 兼容旧版 /completions 形状
      out.text = JsonUtils.getString(first, 'text', '');
    }

    if (out.text.trim().length === 0 && !out.hasToolCalls()) {
      if (out.reasoning.length > 0) {
        throw new AiProviderError(providerName, '响应解析', 0,
          '只返回了思考内容（reasoning），未返回正文；该模型可能需要关闭 thinking');
      }
      throw new AiProviderError(providerName, '响应解析', 0, 'AI 返回了空内容');
    }

    const usage: Record<string, ESObject> | null = JsonUtils.getObject(root, 'usage');
    if (usage !== null) {
      out.promptTokens = JsonUtils.getInt(usage, 'prompt_tokens', 0);
      out.completionTokens = JsonUtils.getInt(usage, 'completion_tokens', 0);
      out.totalTokens = JsonUtils.getInt(usage, 'total_tokens',
        out.promptTokens + out.completionTokens);
    }
    return out;
  }

  /**
   * 把 SSE 文本成帧成若干条 `data:` 载荷（不含 [DONE]）。
   * 规则按 SSE 规范：空行分隔事件、`data:` 前缀（可多行拼接）、`:` 开头是注释、[DONE] 结束。
   */
  static parseSseData(body: string): string[] {
    const out: string[] = [];
    const lines: string[] = body.split('\n');
    let buffer: string[] = [];
    const flush = (): boolean => {
      if (buffer.length === 0) {
        return true;
      }
      const payload: string = buffer.join('\n').trim();
      buffer = [];
      if (payload.length === 0) {
        return true;
      }
      if (payload === '[DONE]') {
        return false;
      }
      out.push(payload);
      return true;
    };
    for (let i = 0; i < lines.length; i++) {
      let line: string = lines[i];
      if (line.length > 0 && line.charAt(line.length - 1) === '\r') {
        line = line.substring(0, line.length - 1);
      }
      if (line.length === 0) {
        if (!flush()) {
          return out;
        }
        continue;
      }
      if (line.charAt(0) === ':') {
        continue;
      }
      if (line.startsWith('data:')) {
        buffer.push(line.substring(5).replace(/^\s+/, ''));
      }
    }
    flush();
    return out;
  }

  /** 解析流式响应体（把 SSE 分块累加成完整文本） */
  static parseSseResponse(body: string, providerName: string, apiKey: string): ChatResponse {
    const payloads: string[] = OpenAiCompatProvider.parseSseData(body);
    const out = new ChatResponse();
    out.streamed = true;
    const texts: string[] = [];
    const thinkings: string[] = [];
    // SSE 的 tool_calls 是分片累计的：按 index 归集 id / name / arguments 片段
    const toolAcc: Map<number, ToolCallAccumulator> = new Map();
    for (let i = 0; i < payloads.length; i++) {
      const root: Record<string, ESObject> | null = JsonUtils.parseObject(payloads[i]);
      if (root === null) {
        continue;
      }
      const apiError: string = OpenAiCompatProvider.extractApiError(root);
      if (apiError.length > 0) {
        throw new AiProviderError(providerName, '流式分块报错', 0,
          errorSnippet(apiError, apiKey, ERROR_SNIPPET_MAX));
      }
      const model: string = JsonUtils.getString(root, 'model', '');
      if (model.length > 0) {
        out.model = model;
      }
      const usage: Record<string, ESObject> | null = JsonUtils.getObject(root, 'usage');
      if (usage !== null) {
        out.promptTokens = JsonUtils.getInt(usage, 'prompt_tokens', out.promptTokens);
        out.completionTokens = JsonUtils.getInt(usage, 'completion_tokens', out.completionTokens);
        out.totalTokens = JsonUtils.getInt(usage, 'total_tokens',
          out.promptTokens + out.completionTokens);
      }
      const choices: ESObject[] = JsonUtils.getArray(root, 'choices') ?? [];
      if (choices.length === 0) {
        continue;
      }
      const first: Record<string, ESObject> | null = JsonUtils.parseObject(
        JsonUtils.stringify(choices[0]));
      if (first === null) {
        continue;
      }
      const finish: string = JsonUtils.getString(first, 'finish_reason', '');
      if (finish.length > 0) {
        out.finishReason = finish;
      }
      const delta: Record<string, ESObject> | null = JsonUtils.getObject(first, 'delta');
      if (delta !== null) {
        const piece: string = OpenAiCompatProvider.extractContent(delta);
        if (piece.length > 0) {
          texts.push(piece);
          out.chunkCount++;
        }
        const reasoning: string = JsonUtils.getString(delta, 'reasoning_content', '');
        if (reasoning.length > 0) {
          thinkings.push(reasoning);
        }
        // tool_calls 分片：{"index":0,"id":"call_x","function":{"name":"...","arguments":"..."}}
        const tcRaw: ESObject = delta['tool_calls'];
        if (Array.isArray(tcRaw)) {
          const tcs: ESObject[] = tcRaw as ESObject[];
          for (let t = 0; t < tcs.length; t++) {
            const tcObj: Record<string, ESObject> | null = JsonUtils.parseObject(
              JsonUtils.stringify(tcs[t]));
            if (tcObj === null) {
              continue;
            }
            const idx: number = OpenAiCompatProvider.readInt(tcObj, 'index', 0);
            let acc: ToolCallAccumulator | undefined = toolAcc.get(idx);
            if (acc === undefined) {
              acc = new ToolCallAccumulator();
              toolAcc.set(idx, acc);
            }
            const idPiece: string = JsonUtils.getString(tcObj, 'id', '');
            if (idPiece.length > 0) {
              acc.id = idPiece;
            }
            const fn: Record<string, ESObject> | null = JsonUtils.getObject(tcObj, 'function');
            if (fn !== null) {
              const namePiece: string = JsonUtils.getString(fn, 'name', '');
              if (namePiece.length > 0) {
                acc.name += namePiece;
              }
              const argsPiece: string = JsonUtils.getString(fn, 'arguments', '');
              if (argsPiece.length > 0) {
                acc.args += argsPiece;
              }
            }
          }
        }
      } else {
        const msg: Record<string, ESObject> | null = JsonUtils.getObject(first, 'message');
        if (msg !== null) {
          const piece: string = OpenAiCompatProvider.extractContent(msg);
          if (piece.length > 0) {
            texts.push(piece);
            out.chunkCount++;
          }
        }
      }
    }
    out.text = texts.join('');
    out.reasoning = thinkings.join('');
    // 归并分片 tool_calls（按 index 升序，保证回灌顺序稳定）
    const indices: number[] = Array.from(toolAcc.keys()).sort((a: number, b: number): number => a - b);
    for (let i = 0; i < indices.length; i++) {
      const acc = toolAcc.get(indices[i])!;
      if (acc.name.length === 0) {
        continue;
      }
      out.toolCalls.push(new AiToolCall(
        acc.id.length > 0 ? acc.id : ('call_' + indices[i].toString()),
        acc.name, acc.args.length > 0 ? acc.args : '{}'));
    }
    if (out.text.trim().length === 0 && !out.hasToolCalls()) {
      if (out.reasoning.length > 0) {
        throw new AiProviderError(providerName, '流式累加', 0,
          '只累加到思考内容，没有正文；该模型可能需要关闭 thinking');
      }
      throw new AiProviderError(providerName, '流式累加', 0,
        'SSE 分块里没有可用正文（分块数 ' + payloads.length + '）');
    }
    return out;
  }
}

// ───────────────────────── 服务商预设 ─────────────────────────

/** 对齐上游 AiProviderPreset：只填服务商字段，模型字段由模型编辑器填 */
export class AiProviderPreset {
  id: string = '';
  name: string = '';
  protocol: string = AI_PROTOCOL_OPENAI_CHAT;
  baseUrl: string = '';
  modelsUrl: string = '';
  modelName: string = '';
  modelId: string = '';

  constructor(id: string, name: string, baseUrl: string, modelsUrl: string,
    modelName: string, modelId: string, protocol: string = AI_PROTOCOL_OPENAI_CHAT) {
    this.id = id;
    this.name = name;
    this.baseUrl = baseUrl;
    this.modelsUrl = modelsUrl;
    this.modelName = modelName;
    this.modelId = modelId;
    this.protocol = protocol;
  }
}

/**
 * 上游 AiProviderPresets.items 中**本工程能落地**的 OpenAI Chat 协议项。
 * Responses / Anthropic Messages / 各家 images 协议本层没有 Handler，列在 unsupportedPresets()
 * 里让 UI 如实提示，不放进可选项造「选了没反应」的假开关。
 */
export const AI_PROVIDER_PRESETS: AiProviderPreset[] = [
  new AiProviderPreset('openai_chat', 'OpenAI', 'https://api.openai.com/v1',
    'https://api.openai.com/v1/models', 'GPT-4.1 mini', 'gpt-4.1-mini'),
  new AiProviderPreset('deepseek', 'DeepSeek', 'https://api.deepseek.com',
    'https://api.deepseek.com/models', 'DeepSeek Chat', 'deepseek-chat'),
  new AiProviderPreset('xiaomi_mimo', 'Xiaomi MiMo', 'https://api.xiaomimimo.com/v1',
    'https://api.xiaomimimo.com/v1/models', 'MiMo V2.5 Pro', 'mimo-v2.5-pro'),
  new AiProviderPreset('opencode_go', 'OpenCode Go', 'https://opencode.ai/zen/go/v1',
    'https://opencode.ai/zen/go/v1/models', 'DeepSeek V4.1 Flash', 'deepseek-v4-flash')
];

/** 上游有、本层无对应 Handler 的预设（UI 只展示名字，不让人误以为能用） */
export const AI_UNSUPPORTED_PRESET_NAMES: string[] = [
  'OpenAI Responses', 'Anthropic / DeepSeek Anthropic / MiMo Anthropic', '各家图像生成协议'
];

/** 把预设填进配置；模型名/模型 id 只作为「建议值」返回，是否落库由调用方决定 */
export function applyAiProviderPreset(config: AiProviderConfig, presetId: string): boolean {
  let found: AiProviderPreset | null = null;
  for (let i = 0; i < AI_PROVIDER_PRESETS.length; i++) {
    if (AI_PROVIDER_PRESETS[i].id === presetId) {
      found = AI_PROVIDER_PRESETS[i];
      break;
    }
  }
  if (found === null) {
    return false;
  }
  config.name = found.name;
  config.protocol = found.protocol;
  config.baseUrl = found.baseUrl;
  config.modelsUrl = found.modelsUrl;
  config.chatPath = DEFAULT_CHAT_PATH;
  config.modelsPath = DEFAULT_MODELS_PATH;
  config.serviceType = AI_SERVICE_TYPE_TEXT;
  return true;
}

// ───────────────────────── 工厂 ─────────────────────────

/**
 * 按配置造提供方。现在只有 OpenAI 兼容一种协议；
 * 将来加 Anthropic/Responses 时在这里分支，调用方不用改。
 */
export class AiProviderFactory {
  /** 返回具体类型（当前唯一实现），这样配置页能直接调 fetchModels/testConnection */
  static create(config: AiProviderConfig, transport?: AiHttpTransport): OpenAiCompatProvider {
    return new OpenAiCompatProvider(config, transport);
  }
}
