/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/AiMemory.kt（636 B）
 * 差异：
 *   · Room @Entity(tableName = "ai_memory", primaryKeys = ["conversationId", "key"]) →
 *     relationalStore 表 ai_memory，建表 DDL 见 data/db/Schema.ets 的 SQL_CREATE_AI_MEMORY：
 *     **4 个列逐列对应，复合主键 (conversationId, key)，没有自增 id**（上游也没有）。
 *   · conversationId = '' 表示**全局记忆**（上游注释：`""` for global memories），
 *     所以本类没有「id」字段，用 primaryKey() 表达唯一性（两个主键拼起来，永不冲突）。
 *   · Kotlin Parcelable → aiMemoryToJson() / aiMemoryFromJson()。
 *   · **不 import 其它 core 实体**（防循环依赖），只 import ai/ 层的纯函数 PromptBuilder
 *     （用于把这些记忆注入 system 提示词时估 token，避免撑爆上下文）。
 *
 * 与 ai/ 层的对应关系：
 *   本表没有直接对应的 ai/ 类型 —— 上游把记忆拼进 system prompt，本层同样走这条路：
 *     · toSystemPromptLine()          单条记忆 → 一行 `- key：value`（可读、可断言）
 *     · applyToSystemPrompt(base)     把这些行接到 system prompt 末尾（空基座就只返回记忆块）
 *     · estimatedTokens()             PromptBuilder.estimateTokens 口径的占用，
 *                                     调用方拿它和 PromptBudget 对账，别把记忆塞到爆
 *   会话记忆按 conversationId 分组，全局记忆（isGlobal）任何会话都带上 —— 选择逻辑留在调用方，
 *   本实体只负责「一行怎么长、占多少 token」，不猜上下文。
 */
import { PromptBuilder } from '../ai/PromptBuilder';

/** 表名。与 legado Room @Entity(tableName = "ai_memory") 一致 */
export const AI_MEMORY_TABLE: string = 'ai_memory';

/** 全局记忆的 conversationId 值（上游注释里就是这个约定：空串表示全局） */
export const AI_MEMORY_GLOBAL_CONVERSATION: string = '';

/** 注入 system prompt 时记忆块的标题行 */
export const AI_MEMORY_PROMPT_HEADER: string = '已知的长期记忆：';

/** 复合主键分隔符（用不可打印控制字符，正常 key 里不会出现） */
const MEMORY_KEY_SEPARATOR: string = '\u0001';

/** 一条长期记忆（会话级或全局的键值对，注入 system prompt 供模型参考） */
export class AiMemory {
  /** **复合主键 1**：所属会话 id；'' = 全局记忆 */
  conversationId: string = AI_MEMORY_GLOBAL_CONVERSATION;

  /** **复合主键 2**：记忆键（如「读者偏好」「主角别名」） */
  key: string = '';

  /** 记忆值 */
  value: string = '';

  /** 最后修改时间（毫秒） */
  updatedAt: number = 0;

  // ─────────────────── 派生访问 ───────────────────

  /** 是否全局记忆（任何会话都该带上） */
  isGlobal(): boolean {
    return this.conversationId.length === 0;
  }

  /** 复合主键（`conversationId` + 分隔符 + `key`） */
  primaryKey(): string {
    return AiMemory.composeKey(this.conversationId, this.key);
  }

  /** 复合主键拼接（静态版，供 Map 索引使用） */
  static composeKey(conversationId: string, key: string): string {
    return conversationId + MEMORY_KEY_SEPARATOR + key;
  }

  /** 是否同一行（复合主键相等） */
  hasSameKey(conversationId: string, key: string): boolean {
    return this.conversationId === conversationId && this.key === key;
  }

  /** 是否比另一条更新 */
  isNewerThan(other: AiMemory): boolean {
    return this.updatedAt > other.updatedAt;
  }

  /** 写入 / 覆盖 */
  set(value: string, now: number): void {
    this.value = value;
    this.updatedAt = now > 0 ? now : Date.now();
  }

  /** 落库前校验：'' = 可用（key 是复合主键的一部分，不能空；conversationId 允许空 = 全局） */
  validate(): string {
    if (this.key.trim().length === 0) {
      return 'key 不能为空（它是复合主键的一部分）';
    }
    if (this.value.length === 0) {
      return 'value 为空（要删记忆请直接删行）';
    }
    return '';
  }

  /** 拷贝 */
  clone(): AiMemory {
    const out = new AiMemory();
    out.conversationId = this.conversationId;
    out.key = this.key;
    out.value = this.value;
    out.updatedAt = this.updatedAt;
    return out;
  }

  // ─────────────────── → ai/ 层（system prompt 注入） ───────────────────

  /** 单条记忆的提示词行：`- key：value`（value 里的换行压成空格，保证一行一条） */
  toSystemPromptLine(): string {
    const flat: string = this.value.split('\n').join(' ').split('\r').join(' ').trim();
    return '- ' + this.key.trim() + '：' + flat;
  }

  /**
   * 把这条记忆接到 system prompt 后面。
   * base 为空 → 只返回「标题 + 这一行」；否则保留 base 原文再追加记忆块（不改动 base）。
   */
  applyToSystemPrompt(base: string): string {
    return AiMemory.appendBlock(base, [this.toSystemPromptLine()]);
  }

  /** 一组记忆的提示词块（不带标题，只有行）；空数组 → '' */
  static linesOf(memories: AiMemory[]): string[] {
    const out: string[] = [];
    for (let i = 0; i < memories.length; i++) {
      const one: AiMemory = memories[i];
      if (one.key.trim().length === 0 || one.value.length === 0) {
        continue;
      }
      out.push(one.toSystemPromptLine());
    }
    return out;
  }

  /** 把一批记忆拼进 system prompt（标题 + 每行一条；lines 为空则原样返回 base） */
  static appendBlock(base: string, lines: string[]): string {
    if (lines.length === 0) {
      return base;
    }
    const block: string = AI_MEMORY_PROMPT_HEADER + '\n' + lines.join('\n');
    const head: string = base.trim();
    return head.length > 0 ? (head + '\n\n' + block) : block;
  }

  /** 把一批记忆整体注入 system prompt（等价的便捷入口） */
  static injectIntoSystemPrompt(base: string, memories: AiMemory[]): string {
    return AiMemory.appendBlock(base, AiMemory.linesOf(memories));
  }

  /** 这条记忆注入后占多少 token（口径同 PromptBuilder：中文 ≈1 字 1 token） */
  estimatedTokens(): number {
    return PromptBuilder.estimateTokens(this.toSystemPromptLine());
  }

  /** 从一组记忆里挑出某会话该用的（会话内 + 全局；同一 key 以会话级优先） */
  static selectForConversation(memories: AiMemory[], conversationId: string): AiMemory[] {
    const byKey: Map<string, AiMemory> = new Map<string, AiMemory>();
    for (let i = 0; i < memories.length; i++) {
      const one: AiMemory = memories[i];
      if (one.key.trim().length === 0) {
        continue;
      }
      const scoped: boolean = one.conversationId === conversationId;
      if (!scoped && !one.isGlobal()) {
        continue;
      }
      const existing: AiMemory | undefined = byKey.get(one.key);
      if (existing === undefined) {
        byKey.set(one.key, one);
        continue;
      }
      // 会话级覆盖全局；同为会话级或同为全局时取更新的那条
      const existingScoped: boolean = existing.conversationId === conversationId;
      if (scoped && !existingScoped) {
        byKey.set(one.key, one);
      } else if (scoped === existingScoped && one.isNewerThan(existing)) {
        byKey.set(one.key, one);
      }
    }
    const out: AiMemory[] = [];
    byKey.forEach((one: AiMemory) => {
      out.push(one);
    });
    return out;
  }

  // ─────────────────── JSON ───────────────────

  aiMemoryToJson(): string {
    return JSON.stringify(this);
  }

  /** 解析失败返回 null；key 为空的记录视作脏数据（复合主键缺一半无法定位行） */
  static aiMemoryFromJson(json: string): AiMemory | null {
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
    const out = new AiMemory();
    if (typeof obj.conversationId === 'string') {
      out.conversationId = obj.conversationId as string;
    }
    if (typeof obj.key === 'string') {
      out.key = obj.key as string;
    }
    if (typeof obj.value === 'string') {
      out.value = obj.value as string;
    }
    if (typeof obj.updatedAt === 'number') {
      out.updatedAt = obj.updatedAt as number;
    }
    if (out.key.length === 0) {
      return null;
    }
    return out;
  }
}
