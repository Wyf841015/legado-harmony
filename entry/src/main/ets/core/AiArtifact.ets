/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/AiArtifact.kt（988 B）
 * 差异：
 *   · Room @Entity(tableName = "ai_artifacts") → relationalStore 表 ai_artifacts，
 *     建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_AI_ARTIFACT：**12 个列逐列对应**。
 *   · `chapterIndex: Int?` 是可空列 → number + **-1 表示 NULL**
 *     （'' 表示 null 是字符串列的约定，数字列没有 ''，所以用 -1 这个哨兵；
 *      真正写库时由表映射层把 -1 落成 NULL，读回来 NULL → -1，见 hasChapterIndex()）。
 *   · `output: String?` / `errorMessage: String?` → string，'' 等价于 null。
 *   · status 是 Int 列，取值见 AI_ARTIFACT_STATUS_*（对齐上游常量 STATUS_PENDING/RUNNING/SUCCESS/FAILED）。
 *   · Kotlin Parcelable → aiArtifactToJson() / aiArtifactFromJson()。
 *   · **不 import 其它 core 实体**（防循环依赖），只 import ai/ 层。
 *
 * 与 ai/ 层的对应关系（这张表就是 ai/AiTaskRunner 结果的缓存/复用表）：
 *   taskType        → AiTaskType（aiTaskTypeFrom 宽松解析）
 *   output          → TaskResult.text
 *   errorMessage    → TaskResult.error
 *   status          → TaskResult.ok（SUCCESS ↔ ok=true）
 *   bookUrl/chapterIndex/contentHash/promptHash/modelProfileId → 缓存键四要素
 *                     （matchesCache() 比对；AI 结果很贵，同一章同一模板同一模型不该重跑）
 *   modelProfileId  → 对应 AiModelProfile.id；TaskResult.model 是服务端回报的模型名，不是这一列
 *   schemaVersion   → 输出结构的版本号；结构升级后旧结果不算命中（待办：接 UI 时按它失效）
 *   createdAt/updatedAt → 行自己的时间，不进 TaskResult
 */
import { AiTaskType, aiTaskTypeFrom, TaskResult } from '../ai/AiTaskRunner';

/** 表名。与 legado Room @Entity(tableName = "ai_artifacts") 一致 */
export const AI_ARTIFACT_TABLE: string = 'ai_artifacts';

/** 状态列取值，对齐上游 AiArtifact.STATUS_* */
export const AI_ARTIFACT_STATUS_PENDING: number = 0;
export const AI_ARTIFACT_STATUS_RUNNING: number = 1;
export const AI_ARTIFACT_STATUS_SUCCESS: number = 2;
export const AI_ARTIFACT_STATUS_FAILED: number = 3;

/** 默认输出结构版本（对齐上游 schemaVersion = 1） */
export const AI_ARTIFACT_SCHEMA_VERSION: number = 1;

/** chapterIndex 的 NULL 哨兵（数字列没法用 '' 表达 null） */
export const AI_ARTIFACT_NO_CHAPTER: number = -1;

/** 一条 AI 任务产物（书/章节 + 提示词 + 模型 的缓存行） */
export class AiArtifact {
  /** **主键**：产物 id */
  id: string = '';

  /** 任务类型（AiTaskType 的字符串值） */
  taskType: string = '';

  /** 关联书籍（对应 books 表的 bookUrl；空串表示与书无关的任务） */
  bookUrl: string = '';

  /** 关联章节下标；-1 = NULL（整书级任务） */
  chapterIndex: number = AI_ARTIFACT_NO_CHAPTER;

  /** 输入正文的哈希（正文一变即失效） */
  contentHash: string = '';

  /** 提示词（模板 + 参数）的哈希 */
  promptHash: string = '';

  /** 生成时用的模型配置 id（对应 AiModelProfile.id） */
  modelProfileId: string = '';

  /** 状态，取值见 AI_ARTIFACT_STATUS_* */
  status: number = AI_ARTIFACT_STATUS_PENDING;

  /** 模型输出正文；失败时为 '' */
  output: string = '';

  /** 失败原因（已脱敏，形如 TaskResult.error） */
  errorMessage: string = '';

  /** 输出结构版本，见 AI_ARTIFACT_SCHEMA_VERSION */
  schemaVersion: number = AI_ARTIFACT_SCHEMA_VERSION;

  /** 创建时间（毫秒） */
  createdAt: number = 0;

  /** 最后修改时间（毫秒） */
  updatedAt: number = 0;

  // ─────────────────── 派生访问 ───────────────────

  /** 任务类型枚举 */
  toTaskType(): AiTaskType {
    return aiTaskTypeFrom(this.taskType);
  }

  /** 是否按章节（false = 整书级任务，chapterIndex 为 NULL） */
  hasChapterIndex(): boolean {
    return this.chapterIndex >= 0;
  }

  isPending(): boolean {
    return this.status === AI_ARTIFACT_STATUS_PENDING;
  }

  isRunning(): boolean {
    return this.status === AI_ARTIFACT_STATUS_RUNNING;
  }

  isSuccess(): boolean {
    return this.status === AI_ARTIFACT_STATUS_SUCCESS;
  }

  isFailed(): boolean {
    return this.status === AI_ARTIFACT_STATUS_FAILED;
  }

  /** 是否已终结（成功或失败；PENDING/RUNNING 还在路上） */
  isFinished(): boolean {
    return this.isSuccess() || this.isFailed();
  }

  /** 是否可直接复用（成功 + 有正文） */
  isReusable(): boolean {
    return this.isSuccess() && this.output.trim().length > 0;
  }

  /** 状态中文名（UI/日志直接用，不含任何密钥） */
  statusName(): string {
    if (this.isPending()) {
      return '排队中';
    }
    if (this.isRunning()) {
      return '生成中';
    }
    if (this.isSuccess()) {
      return '已完成';
    }
    if (this.isFailed()) {
      return '失败';
    }
    return '未知（' + this.status.toString() + '）';
  }

  /**
   * 缓存命中判定：书 + 章节 + 任务类型 + 正文哈希 + 提示词哈希 + 模型 + 结构版本 全一致，
   * 且状态是成功。任一不符就不算命中（宁可重跑，别把旧结果当新结果）。
   */
  matchesCache(bookUrl: string, chapterIndex: number, taskType: string, contentHash: string,
    promptHash: string, modelProfileId: string, schemaVersion: number): boolean {
    if (!this.isReusable()) {
      return false;
    }
    if (this.schemaVersion !== schemaVersion) {
      return false;
    }
    if (this.bookUrl !== bookUrl || this.chapterIndex !== chapterIndex) {
      return false;
    }
    if (this.toTaskType() !== aiTaskTypeFrom(taskType)) {
      return false;
    }
    return this.contentHash === contentHash && this.promptHash === promptHash &&
      this.modelProfileId === modelProfileId;
  }

  /** 落库前校验：'' = 可用 */
  validate(): string {
    if (this.id.trim().length === 0) {
      return 'id 未配置';
    }
    if (this.taskType.trim().length === 0) {
      return 'taskType 未配置';
    }
    if (this.contentHash.trim().length === 0) {
      return 'contentHash 为空（没它无法判断缓存是否有效）';
    }
    if (this.promptHash.trim().length === 0) {
      return 'promptHash 为空';
    }
    if (this.modelProfileId.trim().length === 0) {
      return 'modelProfileId 为空';
    }
    if (this.status < AI_ARTIFACT_STATUS_PENDING || this.status > AI_ARTIFACT_STATUS_FAILED) {
      return 'status 取值非法（0~3）';
    }
    return '';
  }

  /** 拷贝 */
  clone(): AiArtifact {
    const out = new AiArtifact();
    out.id = this.id;
    out.taskType = this.taskType;
    out.bookUrl = this.bookUrl;
    out.chapterIndex = this.chapterIndex;
    out.contentHash = this.contentHash;
    out.promptHash = this.promptHash;
    out.modelProfileId = this.modelProfileId;
    out.status = this.status;
    out.output = this.output;
    out.errorMessage = this.errorMessage;
    out.schemaVersion = this.schemaVersion;
    out.createdAt = this.createdAt;
    out.updatedAt = this.updatedAt;
    return out;
  }

  /** 标记开始执行（PENDING → RUNNING） */
  markRunning(now: number): void {
    this.status = AI_ARTIFACT_STATUS_RUNNING;
    this.errorMessage = '';
    this.updatedAt = now > 0 ? now : Date.now();
    if (this.createdAt <= 0) {
      this.createdAt = this.updatedAt;
    }
  }

  // ─────────────────── ↔ ai/ 层 ───────────────────

  /** 转成 ai/AiTaskRunner 的结果对象（缓存行 → 可直接展示的 TaskResult） */
  toTaskResult(): TaskResult {
    const out = new TaskResult();
    out.taskType = this.toTaskType();
    out.ok = this.isSuccess();
    out.text = this.output;
    out.error = this.isSuccess() ? '' : (this.errorMessage.length > 0
      ? this.errorMessage : (this.isFinished() ? '' : '任务尚未完成（' + this.statusName() + '）'));
    return out;
  }

  /**
   * 把一次执行结果写回本行（status/output/errorMessage/updatedAt 四列）。
   * 成功但正文为空按失败处理 —— 与 TaskResult.ok 的语义保持一致（resp.hasText()）。
   */
  applyResult(result: TaskResult, now: number): void {
    const ok: boolean = result.ok && result.text.trim().length > 0;
    this.status = ok ? AI_ARTIFACT_STATUS_SUCCESS : AI_ARTIFACT_STATUS_FAILED;
    this.output = ok ? result.text : '';
    this.errorMessage = ok ? '' : (result.error.length > 0 ? result.error : 'AI 返回了空内容');
    this.updatedAt = now > 0 ? now : Date.now();
    if (this.createdAt <= 0) {
      this.createdAt = this.updatedAt;
    }
  }

  /**
   * 造一行 PENDING 产物（缓存键四要素 + 归属信息一次填好）。
   * chapterIndex 传 -1（或 AI_ARTIFACT_NO_CHAPTER）表示整书级任务。
   */
  static newPending(id: string, taskType: string, bookUrl: string, chapterIndex: number,
    contentHash: string, promptHash: string, modelProfileId: string, now: number): AiArtifact {
    const out = new AiArtifact();
    out.id = id;
    out.taskType = taskType;
    out.bookUrl = bookUrl;
    out.chapterIndex = chapterIndex;
    out.contentHash = contentHash;
    out.promptHash = promptHash;
    out.modelProfileId = modelProfileId;
    out.status = AI_ARTIFACT_STATUS_PENDING;
    out.schemaVersion = AI_ARTIFACT_SCHEMA_VERSION;
    out.createdAt = now > 0 ? now : Date.now();
    out.updatedAt = out.createdAt;
    return out;
  }

  // ─────────────────── JSON ───────────────────

  aiArtifactToJson(): string {
    return JSON.stringify(this);
  }

  static aiArtifactFromJson(json: string): AiArtifact | null {
    if (json === null || json === undefined || json.length === 0) {
      return null;
    }
    let obj: Record<string, ESObject>;
    try {
      obj = JSON.parse(json) as Record<string, ESObject>;
    } catch (e) {
      return null;
    }
    if (obj === null || obj === undefined) {
      return null;
    }
    const out = new AiArtifact();
    if (typeof obj.id === 'string') {
      out.id = obj.id as string;
    }
    if (typeof obj.taskType === 'string') {
      out.taskType = obj.taskType as string;
    }
    if (typeof obj.bookUrl === 'string') {
      out.bookUrl = obj.bookUrl as string;
    }
    if (typeof obj.chapterIndex === 'number') {
      out.chapterIndex = obj.chapterIndex as number;
    }
    if (typeof obj.contentHash === 'string') {
      out.contentHash = obj.contentHash as string;
    }
    if (typeof obj.promptHash === 'string') {
      out.promptHash = obj.promptHash as string;
    }
    if (typeof obj.modelProfileId === 'string') {
      out.modelProfileId = obj.modelProfileId as string;
    }
    if (typeof obj.status === 'number') {
      out.status = obj.status as number;
    }
    if (typeof obj.output === 'string') {
      out.output = obj.output as string;
    }
    if (typeof obj.errorMessage === 'string') {
      out.errorMessage = obj.errorMessage as string;
    }
    if (typeof obj.schemaVersion === 'number') {
      out.schemaVersion = obj.schemaVersion as number;
    }
    if (typeof obj.createdAt === 'number') {
      out.createdAt = obj.createdAt as number;
    }
    if (typeof obj.updatedAt === 'number') {
      out.updatedAt = obj.updatedAt as number;
    }
    return out;
  }
}
