/**
 * 全量建表 DDL —— 迁移自 legado: app/src/main/java/io/legado/app/data/AppDatabase.kt
 * （version = 137，66 个 @Entity + 1 个 @DatabaseView）。列名、类型、默认值、主键、
 * 外键、索引全部按各 entities/*.kt 的 Room 注解逐个对齐，不是手写的近似版。
 *
 * 差异：
 *   · Room 的 exportSchema/identityHash 机制 → 鸿蒙 relationalStore 手动 DDL，
 *     版本号从 1 起（见 Migrations.ets），不重建 legado 那 137 条历史迁移
 *   · Room 自动生成的列顺序 = Kotlin 构造函数声明顺序，这里保持一致，便于逐列 diff
 *   · Kotlin enum → TEXT（Room 2.3+ 内建 EnumConverter 存的也是常量名字符串）
 *   · Kotlin `@TypeConverters`(GSON.toJson) 的字段（ReadConfig / *Rule / List<String>）
 *     → TEXT，存 JSON 字符串，与 legado 落盘格式一致
 *   · SQLite 类型映射：String→TEXT，Int/Long→INTEGER，Boolean→INTEGER(0/1)，Float/Double→REAL
 *   · DEFAULT 子句只来自 `@ColumnInfo(defaultValue = ...)`：Kotlin 侧的参数默认值
 *     是客户端行为，Room 不会写进 DDL，这里同样不写
 *   · 外键写在 DDL 里（与 Room 一致），但 SQLite 默认不启用外键约束，
 *     relationalStore 也不暴露 PRAGMA foreign_keys 开关 —— 级联删除要在 DAO/仓储层
 *     自己删（见 core/SearchBook.ets 的同名说明）
 *
 * 本文件零依赖（不 import 任何东西），DAO / 仓储层可以直接引用建表语句与表名常量。
 * 用法见 DbProvider.ets。
 */

/** 数据库文件名，与 legado AppDatabase.DATABASE_NAME 一致 */
export const DB_NAME: string = 'legado.db';

// ═══════════════════════ 表名常量 ═══════════════════════
/** legado AiArtifact.kt */
export const TABLE_AI_ARTIFACT: string = 'ai_artifacts';
/** legado AiChatConversation.kt */
export const TABLE_AI_CHAT_CONVERSATION: string = 'ai_chat_conversations';
/** legado AiChatMessage.kt */
export const TABLE_AI_CHAT_MESSAGE: string = 'ai_chat_messages';
/** legado AiMemory.kt */
export const TABLE_AI_MEMORY: string = 'ai_memory';
/** legado AiModelProfile.kt */
export const TABLE_AI_MODEL_PROFILE: string = 'ai_model_profiles';
/** legado AiPromptPreset.kt */
export const TABLE_AI_PROMPT_PRESET: string = 'ai_prompt_presets';
/** legado AiProviderProfile.kt */
export const TABLE_AI_PROVIDER_PROFILE: string = 'ai_provider_profiles';
/** legado AiTaskPreset.kt */
export const TABLE_AI_TASK_PRESET: string = 'ai_task_presets';
/** legado BgmPoolGroupEntity.kt */
export const TABLE_BGM_POOL_GROUP: string = 'bgm_pool_groups';
/** legado BgmPoolEntity.kt */
export const TABLE_BGM_POOL: string = 'bgm_pools';
/** legado BgmPoolMember.kt */
export const TABLE_BGM_POOL_MEMBER: string = 'bgm_pool_members';
/** legado BgmTrackEntity.kt */
export const TABLE_BGM_TRACK: string = 'bgm_tracks';
/** legado BgmSceneMark.kt */
export const TABLE_BGM_SCENE_MARK: string = 'bgm_scene_marks';
/** legado Book.kt */
export const TABLE_BOOK: string = 'books';
/** legado BookCastMemory.kt */
export const TABLE_BOOK_CAST_MEMORY: string = 'book_cast_memory';
/** legado BookChapter.kt */
export const TABLE_BOOK_CHAPTER: string = 'chapters';
/** legado BookContentProcess.kt */
export const TABLE_BOOK_CONTENT_PROCESS: string = 'book_content_processes';
/** legado BookGroup.kt */
export const TABLE_BOOK_GROUP: string = 'book_groups';
/** legado BookCharacterProfile.kt */
export const TABLE_BOOK_CHARACTER_PROFILE: string = 'book_character_profiles';
/** legado BookCharacterEvent.kt */
export const TABLE_BOOK_CHARACTER_EVENT: string = 'book_character_events';
/** legado BookCharacterRelation.kt */
export const TABLE_BOOK_CHARACTER_RELATION: string = 'book_character_relations';
/** legado BookKnowledgeEntry.kt */
export const TABLE_BOOK_KNOWLEDGE_ENTRY: string = 'book_knowledge_entries';
/** legado BookOutlineNode.kt */
export const TABLE_BOOK_OUTLINE_NODE: string = 'book_outline_nodes';
/** legado BookMarking.kt */
export const TABLE_BOOK_MARKING: string = 'book_marks';
/** legado BookSeries.kt */
export const TABLE_BOOK_SERIES: string = 'book_series';
/** legado BookSource.kt */
export const TABLE_BOOK_SOURCE: string = 'book_sources';
/** legado Bookmark.kt */
export const TABLE_BOOKMARK: string = 'bookmarks';
/** legado Cache.kt */
export const TABLE_CACHE: string = 'caches';
/** legado CastCharacter.kt */
export const TABLE_CAST_CHARACTER: string = 'cast_characters';
/** legado ChapterRoleAssignment.kt */
export const TABLE_CHAPTER_ROLE_ASSIGNMENT: string = 'chapter_role_assignments';
/** legado CloudTtsEngineEntity.kt */
export const TABLE_CLOUD_TTS_ENGINE: string = 'cloud_tts_engines';
/** legado Cookie.kt */
export const TABLE_COOKIE: string = 'cookies';
/** legado DictRule.kt */
export const TABLE_DICT_RULE: string = 'dictRules';
/** legado ExactChapterPageCountEntity.kt */
export const TABLE_EXACT_CHAPTER_PAGE_COUNT: string = 'exact_chapter_page_counts';
/** legado HighlightRule.kt */
export const TABLE_HIGHLIGHT_RULE: string = 'highlightRules';
/** legado HighlightTagRule.kt */
export const TABLE_HIGHLIGHT_TAG_RULE: string = 'highlight_tag_rules';
/** legado HomepageCustomSet.kt */
export const TABLE_HOMEPAGE_CUSTOM_SET: string = 'homepage_custom_sets';
/** legado HomepageModule.kt */
export const TABLE_HOMEPAGE_MODULE: string = 'homepage_modules';
/** legado HttpTTS.kt */
export const TABLE_HTTP_TTS: string = 'httpTTS';
/** legado KeyboardAssist.kt */
export const TABLE_KEYBOARD_ASSIST: string = 'keyboardAssists';
/** legado ReadAloudAudioDownload.kt */
export const TABLE_READ_ALOUD_AUDIO_DOWNLOAD: string = 'read_aloud_audio_downloads';
/** legado ReadAloudVoiceEntity.kt */
export const TABLE_READ_ALOUD_VOICE: string = 'read_aloud_voices';
/** legado BookVoiceBindingEntity.kt */
export const TABLE_BOOK_VOICE_BINDING: string = 'book_voice_bindings';
/** legado CoverAlbum（自定义封面相册；表为本工程新增，上游用 Room 表同名） */
/** 豆瓣元数据缓存（首页「累计阅读书籍价格」用） */
export const TABLE_DOUBAN_META_CACHE: string = 'douban_meta_cache';
export const TABLE_COVER_ALBUM: string = 'cover_albums';
/** legado CoverAlbumImage（相册内图片，按 dark 标记分浅色/深色两套） */
export const TABLE_COVER_ALBUM_IMAGE: string = 'cover_album_images';
/** legado ChapterSpeechAnalysisEntity.kt */
export const TABLE_CHAPTER_SPEECH_ANALYSIS: string = 'chapter_speech_analysis';
/** legado ChapterSpeechSegmentEntity.kt */
export const TABLE_CHAPTER_SPEECH_SEGMENT: string = 'chapter_speech_segments';
/** legado RegexCastGroup.kt */
export const TABLE_REGEX_CAST_GROUP: string = 'regex_cast_groups';
/** legado RegexCastRule.kt */
export const TABLE_REGEX_CAST_RULE: string = 'regex_cast_rules';
/** legado ReplaceRule.kt */
export const TABLE_REPLACE_RULE: string = 'replace_rules';
/** legado RssArticle.kt */
export const TABLE_RSS_ARTICLE: string = 'rssArticles';
/** legado RssReadRecord.kt */
export const TABLE_RSS_READ_RECORD: string = 'rssReadRecords';
/** legado RssSource.kt */
export const TABLE_RSS_SOURCE: string = 'rssSources';
/** legado RssStar.kt */
export const TABLE_RSS_STAR: string = 'rssStars';
/** legado RuleSub.kt */
export const TABLE_RULE_SUB: string = 'ruleSubs';
/** legado SearchBook.kt */
export const TABLE_SEARCH_BOOK: string = 'searchBooks';
/** legado SearchContentHistory.kt */
export const TABLE_SEARCH_CONTENT_HISTORY: string = 'search_content_history';
/** legado SearchKeyword.kt */
export const TABLE_SEARCH_KEYWORD: string = 'search_keywords';
/** legado Server.kt */
export const TABLE_SERVER: string = 'servers';
/** legado TagGroupRule.kt */
export const TABLE_TAG_GROUP_RULE: string = 'tag_group_rules';
/** legado TxtTocRule.kt */
export const TABLE_TXT_TOC_RULE: string = 'txtTocRules';
/** legado VoiceEffectPreset.kt */
export const TABLE_VOICE_EFFECT_PRESET: string = 'voice_effect_presets';
/** legado VoicePoolGroupEntity.kt */
export const TABLE_VOICE_POOL_GROUP: string = 'voice_pool_groups';
/** legado VoicePoolEntity.kt */
export const TABLE_VOICE_POOL: string = 'voice_pools';
/** legado VoicePoolMember.kt */
export const TABLE_VOICE_POOL_MEMBER: string = 'voice_pool_members';
/** legado ReadRecord.kt */
export const TABLE_READ_RECORD: string = 'readRecord';
/** legado ReadRecordDetail.kt */
export const TABLE_READ_RECORD_DETAIL: string = 'readRecordDetail';
/** legado ReadRecordSession.kt */
export const TABLE_READ_RECORD_SESSION: string = 'readRecordSession';
/** 派生的只读视图，对应 legado @DatabaseView("viewName = book_sources_part") */
export const VIEW_BOOK_SOURCE_PART: string = 'book_sources_part';

/** 全部表名（顺序 = 建表顺序，父表在前） */
export const ALL_TABLE_NAMES: string[] = [
  TABLE_BOOK,
  TABLE_BOOK_SERIES,
  TABLE_BOOK_GROUP,
  TABLE_BOOK_SOURCE,
  TABLE_BOOK_CHAPTER,
  TABLE_SEARCH_BOOK,
  TABLE_AI_ARTIFACT,
  TABLE_AI_CHAT_CONVERSATION,
  TABLE_AI_CHAT_MESSAGE,
  TABLE_AI_MEMORY,
  TABLE_AI_MODEL_PROFILE,
  TABLE_AI_PROMPT_PRESET,
  TABLE_AI_PROVIDER_PROFILE,
  TABLE_AI_TASK_PRESET,
  TABLE_BGM_POOL_GROUP,
  TABLE_BGM_POOL,
  TABLE_BGM_POOL_MEMBER,
  TABLE_BGM_TRACK,
  TABLE_BGM_SCENE_MARK,
  TABLE_BOOK_CAST_MEMORY,
  TABLE_BOOK_CONTENT_PROCESS,
  TABLE_BOOK_CHARACTER_PROFILE,
  TABLE_BOOK_CHARACTER_EVENT,
  TABLE_BOOK_CHARACTER_RELATION,
  TABLE_BOOK_KNOWLEDGE_ENTRY,
  TABLE_BOOK_OUTLINE_NODE,
  TABLE_BOOK_MARKING,
  TABLE_BOOKMARK,
  TABLE_CACHE,
  TABLE_CAST_CHARACTER,
  TABLE_CHAPTER_ROLE_ASSIGNMENT,
  TABLE_CLOUD_TTS_ENGINE,
  TABLE_COOKIE,
  TABLE_DICT_RULE,
  TABLE_EXACT_CHAPTER_PAGE_COUNT,
  TABLE_HIGHLIGHT_RULE,
  TABLE_HIGHLIGHT_TAG_RULE,
  TABLE_HOMEPAGE_CUSTOM_SET,
  TABLE_HOMEPAGE_MODULE,
  TABLE_HTTP_TTS,
  TABLE_KEYBOARD_ASSIST,
  TABLE_READ_ALOUD_AUDIO_DOWNLOAD,
  TABLE_READ_ALOUD_VOICE,
  TABLE_BOOK_VOICE_BINDING,
  TABLE_CHAPTER_SPEECH_ANALYSIS,
  TABLE_CHAPTER_SPEECH_SEGMENT,
  TABLE_REGEX_CAST_GROUP,
  TABLE_REGEX_CAST_RULE,
  TABLE_REPLACE_RULE,
  TABLE_RSS_ARTICLE,
  TABLE_RSS_READ_RECORD,
  TABLE_RSS_SOURCE,
  TABLE_RSS_STAR,
  TABLE_RULE_SUB,
  TABLE_SEARCH_CONTENT_HISTORY,
  TABLE_SEARCH_KEYWORD,
  TABLE_SERVER,
  TABLE_TAG_GROUP_RULE,
  TABLE_TXT_TOC_RULE,
  TABLE_VOICE_EFFECT_PRESET,
  TABLE_VOICE_POOL_GROUP,
  TABLE_VOICE_POOL,
  TABLE_VOICE_POOL_MEMBER,
  TABLE_READ_RECORD,
  TABLE_READ_RECORD_DETAIL,
  TABLE_READ_RECORD_SESSION,
];

// ═══════════════════════ 建表 DDL ═══════════════════════
/**
 * legado: entities/Book.kt @Entity(tableName = "books")
 * 主键：bookUrl ｜ 索引：name/author、durChapterTime ｜ 外键：无
 */
export const SQL_CREATE_BOOK: string = `CREATE TABLE IF NOT EXISTS \`books\` (
  \`bookUrl\` TEXT NOT NULL DEFAULT '',
  \`tocUrl\` TEXT NOT NULL DEFAULT '',
  \`origin\` TEXT NOT NULL DEFAULT 'loc_book',
  \`originName\` TEXT NOT NULL DEFAULT '',
  \`name\` TEXT NOT NULL DEFAULT '',
  \`author\` TEXT NOT NULL DEFAULT '',
  \`kind\` TEXT,
  \`customTag\` TEXT,
  \`seriesId\` TEXT,
  \`seriesOrder\` INTEGER NOT NULL DEFAULT 0,
  \`coverUrl\` TEXT,
  \`customCoverUrl\` TEXT,
  \`intro\` TEXT,
  \`customIntro\` TEXT,
  \`remark\` TEXT,
  \`charset\` TEXT,
  \`type\` INTEGER NOT NULL DEFAULT 0,
  \`group\` INTEGER NOT NULL DEFAULT 0,
  \`isPrivate\` INTEGER NOT NULL DEFAULT 0,
  \`latestChapterTitle\` TEXT,
  \`latestChapterTime\` INTEGER NOT NULL DEFAULT 0,
  \`lastCheckTime\` INTEGER NOT NULL DEFAULT 0,
  \`lastCheckCount\` INTEGER NOT NULL DEFAULT 0,
  \`totalChapterNum\` INTEGER NOT NULL DEFAULT 0,
  \`durChapterTitle\` TEXT,
  \`durChapterIndex\` INTEGER NOT NULL DEFAULT 0,
  \`durChapterPos\` INTEGER NOT NULL DEFAULT 0,
  \`durChapterTime\` INTEGER NOT NULL DEFAULT 0,
  \`wordCount\` TEXT,
  \`canUpdate\` INTEGER NOT NULL DEFAULT 1,
  \`disableReadRecord\` INTEGER NOT NULL DEFAULT 0,
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`originOrder\` INTEGER NOT NULL DEFAULT 0,
  \`variable\` TEXT,
  \`readConfig\` TEXT,
  \`syncTime\` INTEGER NOT NULL DEFAULT 0,
  \`listIntro\` TEXT,
  PRIMARY KEY(\`bookUrl\`)
)`;

/**
 * legado: entities/BookSeries.kt @Entity(tableName = "book_series")
 * 主键：name ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_BOOK_SERIES: string = `CREATE TABLE IF NOT EXISTS \`book_series\` (
  \`name\` TEXT NOT NULL,
  \`cover\` TEXT,
  PRIMARY KEY(\`name\`)
)`;

/**
 * legado: entities/BookGroup.kt @Entity(tableName = "book_groups")
 * 主键：groupId ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_BOOK_GROUP: string = `CREATE TABLE IF NOT EXISTS \`book_groups\` (
  \`groupId\` INTEGER NOT NULL,
  \`groupName\` TEXT NOT NULL,
  \`cover\` TEXT,
  \`order\` INTEGER NOT NULL,
  \`enableRefresh\` INTEGER NOT NULL DEFAULT 1,
  \`show\` INTEGER NOT NULL DEFAULT 1,
  \`bookSort\` INTEGER NOT NULL DEFAULT -1,
  \`isPrivate\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`groupId\`)
)`;

/**
 * legado: entities/BookSource.kt @Entity(tableName = "book_sources")
 * 主键：bookSourceUrl ｜ 索引：bookSourceUrl ｜ 外键：无
 */
export const SQL_CREATE_BOOK_SOURCE: string = `CREATE TABLE IF NOT EXISTS \`book_sources\` (
  \`bookSourceUrl\` TEXT NOT NULL,
  \`bookSourceName\` TEXT NOT NULL,
  \`bookSourceGroup\` TEXT,
  \`bookSourceType\` INTEGER NOT NULL,
  \`bookUrlPattern\` TEXT,
  \`customOrder\` INTEGER NOT NULL DEFAULT 0,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`enabledExplore\` INTEGER NOT NULL DEFAULT 1,
  \`jsLib\` TEXT,
  \`enabledCookieJar\` INTEGER DEFAULT 0,
  \`concurrentRate\` TEXT,
  \`header\` TEXT,
  \`loginUrl\` TEXT,
  \`loginUi\` TEXT,
  \`loginCheckJs\` TEXT,
  \`coverDecodeJs\` TEXT,
  \`bookSourceComment\` TEXT,
  \`variableComment\` TEXT,
  \`lastUpdateTime\` INTEGER NOT NULL,
  \`respondTime\` INTEGER NOT NULL,
  \`weight\` INTEGER NOT NULL,
  \`exploreUrl\` TEXT,
  \`exploreScreen\` TEXT,
  \`ruleExplore\` TEXT,
  \`searchUrl\` TEXT,
  \`ruleSearch\` TEXT,
  \`ruleBookInfo\` TEXT,
  \`ruleToc\` TEXT,
  \`ruleContent\` TEXT,
  \`ruleReview\` TEXT,
  \`eventListener\` INTEGER NOT NULL DEFAULT 0,
  \`customButton\` INTEGER NOT NULL DEFAULT 0,
  \`homepageModules\` TEXT,
  PRIMARY KEY(\`bookSourceUrl\`)
)`;

/**
 * legado: entities/BookChapter.kt @Entity(tableName = "chapters")
 * 主键：url/bookUrl ｜ 索引：bookUrl、bookUrl/index ｜ 外键：bookUrl→books
 */
export const SQL_CREATE_BOOK_CHAPTER: string = `CREATE TABLE IF NOT EXISTS \`chapters\` (
  \`url\` TEXT NOT NULL,
  \`title\` TEXT NOT NULL,
  \`isVolume\` INTEGER NOT NULL,
  \`tocLevel\` INTEGER NOT NULL DEFAULT 0,
  \`baseUrl\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`index\` INTEGER NOT NULL,
  \`isVip\` INTEGER NOT NULL,
  \`isPay\` INTEGER NOT NULL,
  \`resourceUrl\` TEXT,
  \`tag\` TEXT,
  \`wordCount\` TEXT,
  \`start\` INTEGER,
  \`end\` INTEGER,
  \`startFragmentId\` TEXT,
  \`endFragmentId\` TEXT,
  \`variable\` TEXT,
  \`reviewImg\` TEXT,
  PRIMARY KEY(\`url\`, \`bookUrl\`),
  FOREIGN KEY(\`bookUrl\`) REFERENCES \`books\`(\`bookUrl\`) ON UPDATE NO ACTION ON DELETE CASCADE
)`;

/**
 * legado: entities/SearchBook.kt @Entity(tableName = "searchBooks")
 * 主键：bookUrl ｜ 索引：bookUrl、origin ｜ 外键：origin→book_sources
 */
export const SQL_CREATE_SEARCH_BOOK: string = `CREATE TABLE IF NOT EXISTS \`searchBooks\` (
  \`bookUrl\` TEXT NOT NULL,
  \`origin\` TEXT NOT NULL,
  \`originName\` TEXT NOT NULL,
  \`type\` INTEGER NOT NULL,
  \`name\` TEXT NOT NULL,
  \`author\` TEXT NOT NULL,
  \`kind\` TEXT,
  \`coverUrl\` TEXT,
  \`intro\` TEXT,
  \`wordCount\` TEXT,
  \`latestChapterTitle\` TEXT,
  \`tocUrl\` TEXT NOT NULL,
  \`time\` INTEGER NOT NULL,
  \`variable\` TEXT,
  \`originOrder\` INTEGER NOT NULL,
  \`chapterWordCountText\` TEXT,
  \`chapterWordCount\` INTEGER NOT NULL DEFAULT -1,
  \`respondTime\` INTEGER NOT NULL DEFAULT -1,
  PRIMARY KEY(\`bookUrl\`),
  FOREIGN KEY(\`origin\`) REFERENCES \`book_sources\`(\`bookSourceUrl\`) ON UPDATE NO ACTION ON DELETE CASCADE
)`;

/**
 * legado: entities/AiArtifact.kt @Entity(tableName = "ai_artifacts")
 * 主键：id ｜ 索引：bookUrl/chapterIndex/taskType、contentHash/promptHash/modelProfileId ｜ 外键：无
 */
export const SQL_CREATE_AI_ARTIFACT: string = `CREATE TABLE IF NOT EXISTS \`ai_artifacts\` (
  \`id\` TEXT NOT NULL,
  \`taskType\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER,
  \`contentHash\` TEXT NOT NULL,
  \`promptHash\` TEXT NOT NULL,
  \`modelProfileId\` TEXT NOT NULL,
  \`status\` INTEGER NOT NULL,
  \`output\` TEXT,
  \`errorMessage\` TEXT,
  \`schemaVersion\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/AiChatConversation.kt @Entity(tableName = "ai_chat_conversations")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_AI_CHAT_CONVERSATION: string = `CREATE TABLE IF NOT EXISTS \`ai_chat_conversations\` (
  \`id\` TEXT NOT NULL,
  \`title\` TEXT NOT NULL,
  \`reasoningLevel\` TEXT NOT NULL,
  \`modelProfileId\` TEXT,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/AiChatMessage.kt @Entity(tableName = "ai_chat_messages")
 * 主键：id ｜ 索引：conversationId/createdAt ｜ 外键：无
 */
export const SQL_CREATE_AI_CHAT_MESSAGE: string = `CREATE TABLE IF NOT EXISTS \`ai_chat_messages\` (
  \`id\` TEXT NOT NULL,
  \`conversationId\` TEXT NOT NULL,
  \`role\` TEXT NOT NULL,
  \`partsJson\` TEXT NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`branchIndex\` INTEGER NOT NULL,
  \`isSelected\` INTEGER NOT NULL,
  \`parentMessageId\` TEXT,
  \`thinkingDuration\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/AiMemory.kt @Entity(tableName = "ai_memory")
 * 主键：conversationId/key ｜ 索引：conversationId ｜ 外键：无
 */
export const SQL_CREATE_AI_MEMORY: string = `CREATE TABLE IF NOT EXISTS \`ai_memory\` (
  \`conversationId\` TEXT NOT NULL,
  \`key\` TEXT NOT NULL,
  \`value\` TEXT NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`conversationId\`, \`key\`)
)`;

/**
 * legado: entities/AiModelProfile.kt @Entity(tableName = "ai_model_profiles")
 * 主键：id ｜ 索引：providerId ｜ 外键：无
 */
export const SQL_CREATE_AI_MODEL_PROFILE: string = `CREATE TABLE IF NOT EXISTS \`ai_model_profiles\` (
  \`id\` TEXT NOT NULL,
  \`providerId\` TEXT NOT NULL,
  \`displayName\` TEXT NOT NULL,
  \`modelId\` TEXT NOT NULL,
  \`contextWindow\` INTEGER NOT NULL,
  \`maxOutputTokens\` INTEGER NOT NULL,
  \`capabilities\` TEXT NOT NULL,
  \`defaultParamsJson\` TEXT,
  \`enabled\` INTEGER NOT NULL,
  \`sortNumber\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/AiPromptPreset.kt @Entity(tableName = "ai_prompt_presets")
 * 主键：id ｜ 索引：taskType/enabled/sortNumber ｜ 外键：无
 */
export const SQL_CREATE_AI_PROMPT_PRESET: string = `CREATE TABLE IF NOT EXISTS \`ai_prompt_presets\` (
  \`id\` TEXT NOT NULL,
  \`taskType\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`instruction\` TEXT NOT NULL,
  \`enabled\` INTEGER NOT NULL,
  \`builtIn\` INTEGER NOT NULL,
  \`sortNumber\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/AiProviderProfile.kt @Entity(tableName = "ai_provider_profiles")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_AI_PROVIDER_PROFILE: string = `CREATE TABLE IF NOT EXISTS \`ai_provider_profiles\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`protocol\` TEXT NOT NULL,
  \`baseUrl\` TEXT NOT NULL,
  \`modelsUrl\` TEXT,
  \`apiKey\` TEXT NOT NULL,
  \`authType\` TEXT NOT NULL,
  \`secretRef\` TEXT,
  \`headersJson\` TEXT,
  \`chatPath\` TEXT,
  \`responsesPath\` TEXT,
  \`messagesPath\` TEXT,
  \`modelsPath\` TEXT,
  \`customHeadersJson\` TEXT,
  \`enabled\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/AiTaskPreset.kt @Entity(tableName = "ai_task_presets")
 * 主键：id ｜ 索引：taskType、modelProfileId ｜ 外键：无
 */
export const SQL_CREATE_AI_TASK_PRESET: string = `CREATE TABLE IF NOT EXISTS \`ai_task_presets\` (
  \`id\` TEXT NOT NULL,
  \`taskType\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`modelProfileId\` TEXT NOT NULL,
  \`promptTemplate\` TEXT NOT NULL,
  \`paramsJson\` TEXT,
  \`chunkPolicyJson\` TEXT,
  \`enabled\` INTEGER NOT NULL,
  \`isDefault\` INTEGER NOT NULL,
  \`sortNumber\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BgmPoolEntities.kt @Entity(tableName = "bgm_pool_groups")
 * 主键：id ｜ 索引：parentId、parentId/name ｜ 外键：无
 */
export const SQL_CREATE_BGM_POOL_GROUP: string = `CREATE TABLE IF NOT EXISTS \`bgm_pool_groups\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`parentId\` TEXT NOT NULL DEFAULT '',
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BgmPoolEntities.kt @Entity(tableName = "bgm_pools")
 * 主键：id ｜ 索引：name、groupId/order ｜ 外键：无
 */
export const SQL_CREATE_BGM_POOL: string = `CREATE TABLE IF NOT EXISTS \`bgm_pools\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`groupId\` TEXT NOT NULL DEFAULT '',
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BgmPoolEntities.kt @Entity(tableName = "bgm_pool_members")
 * 主键：poolId/trackId ｜ 索引：trackId、poolId ｜ 外键：无
 */
export const SQL_CREATE_BGM_POOL_MEMBER: string = `CREATE TABLE IF NOT EXISTS \`bgm_pool_members\` (
  \`poolId\` TEXT NOT NULL,
  \`trackId\` TEXT NOT NULL,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  PRIMARY KEY(\`poolId\`, \`trackId\`)
)`;

/**
 * legado: entities/BgmPoolEntities.kt @Entity(tableName = "bgm_tracks")
 * 主键：id ｜ 索引：name ｜ 外键：无
 */
export const SQL_CREATE_BGM_TRACK: string = `CREATE TABLE IF NOT EXISTS \`bgm_tracks\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`path\` TEXT NOT NULL,
  \`durationMs\` INTEGER NOT NULL DEFAULT 0,
  \`sizeBytes\` INTEGER NOT NULL DEFAULT 0,
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`volume\` REAL NOT NULL DEFAULT 1.0,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BgmSceneMark.kt @Entity(tableName = "bgm_scene_marks")
 * 主键：bookUrl/chapterIndex/paragraphOrdinal ｜ 索引：bookUrl/chapterIndex、bookUrl ｜ 外键：无
 */
export const SQL_CREATE_BGM_SCENE_MARK: string = `CREATE TABLE IF NOT EXISTS \`bgm_scene_marks\` (
  \`bookUrl\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER NOT NULL,
  \`paragraphOrdinal\` INTEGER NOT NULL,
  \`poolName\` TEXT NOT NULL DEFAULT '',
  \`trackName\` TEXT NOT NULL DEFAULT '',
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`volume\` REAL NOT NULL DEFAULT 1.0,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`bookUrl\`, \`chapterIndex\`, \`paragraphOrdinal\`)
)`;

/**
 * legado: entities/BookCastMemory.kt @Entity(tableName = "book_cast_memory")
 * 主键：bookUrl ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_BOOK_CAST_MEMORY: string = `CREATE TABLE IF NOT EXISTS \`book_cast_memory\` (
  \`bookUrl\` TEXT NOT NULL,
  \`memory\` TEXT NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`bookUrl\`)
)`;

/**
 * legado: entities/BookContentProcess.kt @Entity(tableName = "book_content_processes")
 * 主键：id ｜ 索引：bookUrl/chapterIndex/enabled/sortOrder、bookUrl/kind、aiArtifactId ｜ 外键：无
 */
export const SQL_CREATE_BOOK_CONTENT_PROCESS: string = `CREATE TABLE IF NOT EXISTS \`book_content_processes\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER,
  \`kind\` TEXT NOT NULL,
  \`stage\` TEXT NOT NULL,
  \`target\` TEXT NOT NULL,
  \`anchorJson\` TEXT NOT NULL,
  \`actionJson\` TEXT NOT NULL,
  \`styleJson\` TEXT,
  \`source\` TEXT NOT NULL,
  \`aiArtifactId\` TEXT,
  \`sourceContentHash\` TEXT,
  \`enabled\` INTEGER NOT NULL,
  \`sortOrder\` INTEGER NOT NULL,
  \`status\` INTEGER NOT NULL,
  \`schemaVersion\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BookKnowledge.kt @Entity(tableName = "book_character_profiles")
 * 主键：id ｜ 索引：bookUrl/name、bookUrl/updatedAt ｜ 外键：无
 */
export const SQL_CREATE_BOOK_CHARACTER_PROFILE: string = `CREATE TABLE IF NOT EXISTS \`book_character_profiles\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`aliasesJson\` TEXT NOT NULL,
  \`avatarUri\` TEXT,
  \`tagsJson\` TEXT NOT NULL,
  \`role\` TEXT NOT NULL,
  \`voiceGender\` TEXT NOT NULL DEFAULT 'unknown',
  \`voiceAgeBand\` TEXT NOT NULL DEFAULT 'unknown',
  \`personality\` TEXT NOT NULL,
  \`summary\` TEXT NOT NULL,
  \`status\` INTEGER NOT NULL,
  \`source\` TEXT NOT NULL,
  \`confidence\` REAL NOT NULL,
  \`schemaVersion\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BookKnowledge.kt @Entity(tableName = "book_character_events")
 * 主键：id ｜ 索引：bookUrl/characterId/chapterIndex、bookUrl/chapterIndex ｜ 外键：无
 */
export const SQL_CREATE_BOOK_CHARACTER_EVENT: string = `CREATE TABLE IF NOT EXISTS \`book_character_events\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`characterId\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER,
  \`chapterTitle\` TEXT NOT NULL,
  \`eventTimeText\` TEXT NOT NULL,
  \`content\` TEXT NOT NULL,
  \`importance\` INTEGER NOT NULL,
  \`sourceTextHash\` TEXT,
  \`evidenceJson\` TEXT NOT NULL,
  \`source\` TEXT NOT NULL,
  \`confidence\` REAL NOT NULL,
  \`schemaVersion\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BookKnowledge.kt @Entity(tableName = "book_character_relations")
 * 主键：id ｜ 索引：bookUrl/fromCharacterId/toCharacterId、bookUrl/fromCharacterId、bookUrl/toCharacterId ｜ 外键：无
 */
export const SQL_CREATE_BOOK_CHARACTER_RELATION: string = `CREATE TABLE IF NOT EXISTS \`book_character_relations\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`fromCharacterId\` TEXT NOT NULL,
  \`toCharacterId\` TEXT NOT NULL,
  \`relationType\` TEXT NOT NULL,
  \`summary\` TEXT NOT NULL,
  \`attitude\` TEXT NOT NULL,
  \`evidenceJson\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER,
  \`status\` INTEGER NOT NULL,
  \`source\` TEXT NOT NULL,
  \`confidence\` REAL NOT NULL,
  \`schemaVersion\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BookKnowledge.kt @Entity(tableName = "book_knowledge_entries")
 * 主键：id ｜ 索引：bookUrl/type/priority、bookUrl/title ｜ 外键：无
 */
export const SQL_CREATE_BOOK_KNOWLEDGE_ENTRY: string = `CREATE TABLE IF NOT EXISTS \`book_knowledge_entries\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`type\` TEXT NOT NULL,
  \`title\` TEXT NOT NULL,
  \`keywordsJson\` TEXT NOT NULL,
  \`content\` TEXT NOT NULL,
  \`scopeStartChapter\` INTEGER,
  \`scopeEndChapter\` INTEGER,
  \`priority\` INTEGER NOT NULL,
  \`source\` TEXT NOT NULL,
  \`confidence\` REAL NOT NULL,
  \`evidenceJson\` TEXT NOT NULL,
  \`schemaVersion\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BookKnowledge.kt @Entity(tableName = "book_outline_nodes")
 * 主键：id ｜ 索引：bookUrl/nodeType/startChapterIndex/endChapterIndex、bookUrl/parentId/order ｜ 外键：无
 */
export const SQL_CREATE_BOOK_OUTLINE_NODE: string = `CREATE TABLE IF NOT EXISTS \`book_outline_nodes\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`parentId\` TEXT,
  \`nodeType\` TEXT NOT NULL,
  \`title\` TEXT NOT NULL,
  \`summary\` TEXT NOT NULL,
  \`startChapterIndex\` INTEGER,
  \`endChapterIndex\` INTEGER,
  \`order\` INTEGER NOT NULL,
  \`source\` TEXT NOT NULL,
  \`confidence\` REAL NOT NULL,
  \`schemaVersion\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/BookMarking.kt @Entity(tableName = "book_marks")
 * 主键：id ｜ 索引：bookUrl/chapterIndex ｜ 外键：无
 */
export const SQL_CREATE_BOOK_MARKING: string = `CREATE TABLE IF NOT EXISTS \`book_marks\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`bookName\` TEXT NOT NULL DEFAULT '',
  \`bookAuthor\` TEXT NOT NULL DEFAULT '',
  \`chapterIndex\` INTEGER,
  \`anchorJson\` TEXT NOT NULL,
  \`styleJson\` TEXT,
  \`note\` TEXT NOT NULL,
  \`chapterName\` TEXT NOT NULL,
  \`enabled\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/Bookmark.kt @Entity(tableName = "bookmarks")
 * 主键：time ｜ 索引：bookName/bookAuthor ｜ 外键：无
 */
export const SQL_CREATE_BOOKMARK: string = `CREATE TABLE IF NOT EXISTS \`bookmarks\` (
  \`time\` INTEGER NOT NULL,
  \`bookName\` TEXT NOT NULL,
  \`bookAuthor\` TEXT NOT NULL DEFAULT '',
  \`bookUrl\` TEXT NOT NULL DEFAULT '',
  \`chapterIndex\` INTEGER NOT NULL,
  \`chapterPos\` INTEGER NOT NULL,
  \`chapterName\` TEXT NOT NULL,
  \`bookText\` TEXT NOT NULL,
  \`content\` TEXT NOT NULL,
  PRIMARY KEY(\`time\`)
)`;

/**
 * legado: entities/Cache.kt @Entity(tableName = "caches")
 * 主键：key ｜ 索引：key ｜ 外键：无
 */
export const SQL_CREATE_CACHE: string = `CREATE TABLE IF NOT EXISTS \`caches\` (
  \`key\` TEXT NOT NULL,
  \`value\` TEXT,
  \`deadline\` INTEGER NOT NULL,
  PRIMARY KEY(\`key\`)
)`;

/**
 * legado: entities/CastCharacter.kt @Entity(tableName = "cast_characters")
 * 主键：id ｜ 索引：bookUrl/name/poolLabel、bookUrl ｜ 外键：无
 */
export const SQL_CREATE_CAST_CHARACTER: string = `CREATE TABLE IF NOT EXISTS \`cast_characters\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`poolLabel\` TEXT NOT NULL,
  \`voiceId\` TEXT NOT NULL,
  \`voiceEffect\` TEXT NOT NULL DEFAULT '',
  \`sortOrder\` INTEGER NOT NULL DEFAULT 0,
  \`bubbleRuleJson\` TEXT NOT NULL DEFAULT '',
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/ChapterRoleAssignment.kt @Entity(tableName = "chapter_role_assignments")
 * 主键：bookUrl/chapterIndex/quoteOrdinal ｜ 索引：bookUrl/chapterIndex、characterId ｜ 外键：无
 */
export const SQL_CREATE_CHAPTER_ROLE_ASSIGNMENT: string = `CREATE TABLE IF NOT EXISTS \`chapter_role_assignments\` (
  \`bookUrl\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER NOT NULL,
  \`quoteOrdinal\` INTEGER NOT NULL,
  \`characterId\` TEXT NOT NULL,
  \`characterName\` TEXT NOT NULL,
  \`voicePoolLabel\` TEXT NOT NULL,
  \`voiceEffect\` TEXT NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`bookUrl\`, \`chapterIndex\`, \`quoteOrdinal\`)
)`;

/**
 * legado: entities/CloudTtsEngineEntity.kt @Entity(tableName = "cloud_tts_engines")
 * 主键：id ｜ 索引：provider/enabled ｜ 外键：无
 */
export const SQL_CREATE_CLOUD_TTS_ENGINE: string = `CREATE TABLE IF NOT EXISTS \`cloud_tts_engines\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`provider\` TEXT NOT NULL,
  \`baseUrl\` TEXT NOT NULL DEFAULT '',
  \`apiKey\` TEXT NOT NULL DEFAULT '',
  \`secretKey\` TEXT NOT NULL DEFAULT '',
  \`region\` TEXT NOT NULL DEFAULT '',
  \`appId\` TEXT NOT NULL DEFAULT '',
  \`model\` TEXT NOT NULL DEFAULT '',
  \`optionsJson\` TEXT NOT NULL DEFAULT '{}',
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/Cookie.kt @Entity(tableName = "cookies")
 * 主键：url ｜ 索引：url ｜ 外键：无
 */
export const SQL_CREATE_COOKIE: string = `CREATE TABLE IF NOT EXISTS \`cookies\` (
  \`url\` TEXT NOT NULL,
  \`cookie\` TEXT NOT NULL,
  PRIMARY KEY(\`url\`)
)`;

/**
 * legado: entities/DictRule.kt @Entity(tableName = "dictRules")
 * 主键：name ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_DICT_RULE: string = `CREATE TABLE IF NOT EXISTS \`dictRules\` (
  \`name\` TEXT NOT NULL,
  \`urlRule\` TEXT NOT NULL,
  \`showRule\` TEXT NOT NULL,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`sortNumber\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`name\`)
)`;

/**
 * legado: entities/ExactChapterPageCountEntity.kt @Entity(tableName = "exact_chapter_page_counts")
 * 主键：bookId/chapterId/layoutSignature ｜ 索引：bookId/layoutSignature ｜ 外键：bookId→books
 */
export const SQL_CREATE_EXACT_CHAPTER_PAGE_COUNT: string = `CREATE TABLE IF NOT EXISTS \`exact_chapter_page_counts\` (
  \`bookId\` TEXT NOT NULL,
  \`chapterId\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER NOT NULL,
  \`contentHash\` INTEGER NOT NULL,
  \`layoutSignature\` INTEGER NOT NULL,
  \`engineVersion\` INTEGER NOT NULL,
  \`pageCount\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`bookId\`, \`chapterId\`, \`layoutSignature\`),
  FOREIGN KEY(\`bookId\`) REFERENCES \`books\`(\`bookUrl\`) ON UPDATE NO ACTION ON DELETE CASCADE
)`;

/**
 * legado: entities/HighlightRule.kt @Entity(tableName = "highlightRules")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_HIGHLIGHT_RULE: string = `CREATE TABLE IF NOT EXISTS \`highlightRules\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`pattern\` TEXT NOT NULL,
  \`sampleText\` TEXT NOT NULL,
  \`targetScope\` INTEGER NOT NULL,
  \`enabled\` INTEGER NOT NULL,
  \`position\` INTEGER NOT NULL,
  \`textColor\` INTEGER,
  \`bgColor\` INTEGER,
  \`underlineMode\` INTEGER NOT NULL,
  \`underlineColor\` INTEGER,
  \`underlineWidth\` REAL NOT NULL,
  \`underlineOffset\` REAL NOT NULL,
  \`underlineSvgPath\` TEXT,
  \`bgImage\` TEXT,
  \`bgImageFit\` INTEGER NOT NULL,
  \`bgImageScale\` REAL NOT NULL,
  \`configName\` TEXT,
  \`fontPath\` TEXT,
  \`fontWeight\` INTEGER NOT NULL,
  \`isItalic\` INTEGER NOT NULL,
  \`fontSizeOffset\` INTEGER NOT NULL,
  \`npLeft\` REAL NOT NULL,
  \`npRight\` REAL NOT NULL,
  \`npTop\` REAL NOT NULL,
  \`npBottom\` REAL NOT NULL,
  \`manualNineSlice\` INTEGER NOT NULL DEFAULT 1,
  \`letterSpacingBefore\` REAL NOT NULL DEFAULT 0,
  \`letterSpacingAfter\` REAL NOT NULL DEFAULT 0,
  \`lineSpacingTop\` REAL NOT NULL DEFAULT 0,
  \`lineSpacingBottom\` REAL NOT NULL DEFAULT 0,
  \`bgLengthOffsetLeft\` REAL NOT NULL DEFAULT 0,
  \`bgLengthOffsetRight\` REAL NOT NULL DEFAULT 0,
  \`borderColor\` INTEGER,
  \`borderWidth\` REAL NOT NULL DEFAULT 1,
  \`borderRadius\` REAL NOT NULL DEFAULT 4,
  \`textColorNight\` INTEGER,
  \`bgColorNight\` INTEGER,
  \`borderColorNight\` INTEGER,
  \`underlineColorNight\` INTEGER,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/HighlightTagRule.kt @Entity(tableName = "highlight_tag_rules")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_HIGHLIGHT_TAG_RULE: string = `CREATE TABLE IF NOT EXISTS \`highlight_tag_rules\` (
  \`id\` INTEGER NOT NULL,
  \`title\` TEXT NOT NULL,
  \`pattern\` TEXT NOT NULL,
  \`enabled\` INTEGER NOT NULL,
  \`order\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/HomepageCustomSet.kt @Entity(tableName = "homepage_custom_sets")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_HOMEPAGE_CUSTOM_SET: string = `CREATE TABLE IF NOT EXISTS \`homepage_custom_sets\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`sortOrder\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/HomepageModule.kt @Entity(tableName = "homepage_modules")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_HOMEPAGE_MODULE: string = `CREATE TABLE IF NOT EXISTS \`homepage_modules\` (
  \`id\` TEXT NOT NULL,
  \`sourceUrl\` TEXT NOT NULL,
  \`moduleKey\` TEXT NOT NULL,
  \`type\` TEXT NOT NULL,
  \`title\` TEXT NOT NULL,
  \`args\` TEXT,
  \`layoutConfig\` TEXT,
  \`url\` TEXT,
  \`isEnabled\` INTEGER NOT NULL,
  \`sortOrder\` INTEGER NOT NULL,
  \`customSetId\` TEXT,
  \`isUserCreated\` INTEGER NOT NULL,
  \`customTitle\` TEXT,
  \`customSetTitle\` TEXT,
  \`sourceJsonHash\` TEXT,
  \`syncedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/HttpTTS.kt @Entity(tableName = "httpTTS")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_HTTP_TTS: string = `CREATE TABLE IF NOT EXISTS \`httpTTS\` (
  \`id\` INTEGER NOT NULL,
  \`name\` TEXT NOT NULL,
  \`url\` TEXT NOT NULL,
  \`contentType\` TEXT,
  \`concurrentRate\` TEXT DEFAULT '0',
  \`loginUrl\` TEXT,
  \`loginUi\` TEXT,
  \`header\` TEXT,
  \`jsLib\` TEXT,
  \`enabledCookieJar\` INTEGER DEFAULT 0,
  \`loginCheckJs\` TEXT,
  \`speed\` INTEGER,
  \`synthesisThreadCount\` INTEGER NOT NULL DEFAULT 1,
  \`lastUpdateTime\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/KeyboardAssist.kt @Entity(tableName = "keyboardAssists")
 * 主键：type/key ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_KEYBOARD_ASSIST: string = `CREATE TABLE IF NOT EXISTS \`keyboardAssists\` (
  \`type\` INTEGER NOT NULL DEFAULT 0,
  \`key\` TEXT NOT NULL DEFAULT '',
  \`value\` TEXT NOT NULL DEFAULT '',
  \`serialNo\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`type\`, \`key\`)
)`;

/**
 * legado: entities/ReadAloudAudioDownload.kt @Entity(tableName = "read_aloud_audio_downloads")
 * 主键：bookUrl/chapterIndex ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_READ_ALOUD_AUDIO_DOWNLOAD: string = `CREATE TABLE IF NOT EXISTS \`read_aloud_audio_downloads\` (
  \`bookUrl\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER NOT NULL,
  \`title\` TEXT NOT NULL,
  \`files\` TEXT NOT NULL,
  \`createTime\` INTEGER NOT NULL,
  \`expectedSentenceCount\` INTEGER,
  PRIMARY KEY(\`bookUrl\`, \`chapterIndex\`)
)`;

/**
 * legado: entities/ReadAloudSpeech.kt @Entity(tableName = "read_aloud_voices")
 * 主键：id ｜ 索引：engineType/engineId/speakerId、enabled/displayName ｜ 外键：无
 */
export const SQL_CREATE_READ_ALOUD_VOICE: string = `CREATE TABLE IF NOT EXISTS \`read_aloud_voices\` (
  \`id\` TEXT NOT NULL,
  \`engineType\` TEXT NOT NULL,
  \`engineId\` TEXT NOT NULL DEFAULT '',
  \`speakerId\` TEXT NOT NULL DEFAULT '',
  \`displayName\` TEXT NOT NULL,
  \`traitsJson\` TEXT NOT NULL DEFAULT '[]',
  \`emotionCatalogJson\` TEXT NOT NULL DEFAULT '[]',
  \`managedBy\` TEXT NOT NULL DEFAULT 'user',
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`available\` INTEGER NOT NULL DEFAULT 1,
  \`excluded\` INTEGER NOT NULL DEFAULT 0,
  \`revision\` INTEGER NOT NULL DEFAULT 0,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/ReadAloudSpeech.kt @Entity(tableName = "book_voice_bindings")
 * 主键：bookUrl/subjectType/subjectId ｜ 索引：bookUrl/subjectType、voiceId ｜ 外键：无
 */
export const SQL_CREATE_BOOK_VOICE_BINDING: string = `CREATE TABLE IF NOT EXISTS \`book_voice_bindings\` (
  \`bookUrl\` TEXT NOT NULL,
  \`subjectType\` TEXT NOT NULL,
  \`subjectId\` TEXT NOT NULL,
  \`voiceId\` TEXT NOT NULL,
  \`locked\` INTEGER NOT NULL DEFAULT 0,
  \`source\` TEXT NOT NULL DEFAULT 'user',
  \`confidence\` REAL NOT NULL DEFAULT 1,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`bookUrl\`, \`subjectType\`, \`subjectId\`)
)`;

/**
 * legado: entities/ReadAloudSpeech.kt @Entity(tableName = "chapter_speech_analysis")
 * 主键：id ｜ 索引：bookUrl/chapterIndex/contentHash/resolverVersion、bookUrl/chapterIndex/updatedAt ｜ 外键：无
 */
export const SQL_CREATE_CHAPTER_SPEECH_ANALYSIS: string = `CREATE TABLE IF NOT EXISTS \`chapter_speech_analysis\` (
  \`id\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER NOT NULL,
  \`contentHash\` TEXT NOT NULL,
  \`resolverVersion\` TEXT NOT NULL,
  \`characterRevision\` TEXT NOT NULL DEFAULT '',
  \`status\` TEXT NOT NULL DEFAULT 'pending',
  \`error\` TEXT NOT NULL DEFAULT '',
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/ReadAloudSpeech.kt @Entity(tableName = "chapter_speech_segments")
 * 主键：id ｜ 索引：analysisId/paragraphIndex/start/end、bookUrl/chapterIndex/paragraphIndex、characterId ｜ 外键：无
 */
export const SQL_CREATE_CHAPTER_SPEECH_SEGMENT: string = `CREATE TABLE IF NOT EXISTS \`chapter_speech_segments\` (
  \`id\` TEXT NOT NULL,
  \`analysisId\` TEXT NOT NULL,
  \`bookUrl\` TEXT NOT NULL,
  \`chapterIndex\` INTEGER NOT NULL,
  \`paragraphIndex\` INTEGER NOT NULL,
  \`start\` INTEGER NOT NULL,
  \`end\` INTEGER NOT NULL,
  \`chapterPosition\` INTEGER NOT NULL,
  \`text\` TEXT NOT NULL,
  \`roleType\` TEXT NOT NULL,
  \`characterId\` TEXT,
  \`characterName\` TEXT NOT NULL DEFAULT '',
  \`emotion\` TEXT NOT NULL DEFAULT '',
  \`confidence\` REAL NOT NULL DEFAULT 0,
  \`source\` TEXT NOT NULL,
  \`userLocked\` INTEGER NOT NULL DEFAULT 0,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/RegexCastGroup.kt @Entity(tableName = "regex_cast_groups")
 * 主键：id ｜ 索引：parentId、parentId/name、parentId/order ｜ 外键：无
 */
export const SQL_CREATE_REGEX_CAST_GROUP: string = `CREATE TABLE IF NOT EXISTS \`regex_cast_groups\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`parentId\` TEXT NOT NULL DEFAULT '',
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/RegexCastRule.kt @Entity(tableName = "regex_cast_rules")
 * 主键：id ｜ 索引：enabled/order、groupId/order ｜ 外键：无
 */
export const SQL_CREATE_REGEX_CAST_RULE: string = `CREATE TABLE IF NOT EXISTS \`regex_cast_rules\` (
  \`id\` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`pattern\` TEXT NOT NULL,
  \`useRegex\` INTEGER NOT NULL DEFAULT 1,
  \`poolKind\` TEXT NOT NULL DEFAULT 'role',
  \`poolId\` TEXT NOT NULL DEFAULT '',
  \`itemId\` TEXT NOT NULL DEFAULT '',
  \`voiceEffect\` TEXT NOT NULL DEFAULT '',
  \`groupId\` TEXT NOT NULL DEFAULT '',
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`scope\` TEXT,
  \`excludeScope\` TEXT,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL
)`;

/**
 * legado: entities/ReplaceRule.kt @Entity(tableName = "replace_rules")
 * 主键：id ｜ 索引：id ｜ 外键：无
 */
export const SQL_CREATE_REPLACE_RULE: string = `CREATE TABLE IF NOT EXISTS \`replace_rules\` (
  \`id\` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
  \`name\` TEXT NOT NULL DEFAULT '',
  \`group\` TEXT,
  \`pattern\` TEXT NOT NULL DEFAULT '',
  \`replacement\` TEXT NOT NULL DEFAULT '',
  \`scope\` TEXT,
  \`scopeTitle\` INTEGER NOT NULL DEFAULT 0,
  \`scopeContent\` INTEGER NOT NULL DEFAULT 1,
  \`excludeScope\` TEXT,
  \`isEnabled\` INTEGER NOT NULL DEFAULT 1,
  \`isRegex\` INTEGER NOT NULL DEFAULT 1,
  \`timeoutMillisecond\` INTEGER NOT NULL DEFAULT 3000,
  \`sortOrder\` INTEGER NOT NULL DEFAULT 0
)`;

/**
 * legado: entities/RssArticle.kt @Entity(tableName = "rssArticles")
 * 主键：origin/link/sort ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_RSS_ARTICLE: string = `CREATE TABLE IF NOT EXISTS \`rssArticles\` (
  \`origin\` TEXT NOT NULL,
  \`sort\` TEXT NOT NULL,
  \`title\` TEXT NOT NULL,
  \`order\` INTEGER NOT NULL,
  \`link\` TEXT NOT NULL,
  \`pubDate\` TEXT,
  \`description\` TEXT,
  \`content\` TEXT,
  \`image\` TEXT,
  \`group\` TEXT NOT NULL DEFAULT '默认分组',
  \`read\` INTEGER NOT NULL,
  \`variable\` TEXT,
  \`type\` INTEGER NOT NULL DEFAULT 0,
  \`durPos\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`origin\`, \`link\`, \`sort\`)
)`;

/**
 * legado: entities/RssReadRecord.kt @Entity(tableName = "rssReadRecords")
 * 主键：record ｜ 索引：origin ｜ 外键：无
 */
export const SQL_CREATE_RSS_READ_RECORD: string = `CREATE TABLE IF NOT EXISTS \`rssReadRecords\` (
  \`record\` TEXT NOT NULL,
  \`title\` TEXT,
  \`readTime\` INTEGER,
  \`read\` INTEGER NOT NULL,
  \`origin\` TEXT NOT NULL DEFAULT '',
  \`sort\` TEXT NOT NULL DEFAULT '',
  \`image\` TEXT,
  \`type\` INTEGER NOT NULL DEFAULT 0,
  \`durPos\` INTEGER NOT NULL DEFAULT 0,
  \`pubDate\` TEXT,
  PRIMARY KEY(\`record\`)
)`;

/**
 * legado: entities/RssSource.kt @Entity(tableName = "rssSources")
 * 主键：sourceUrl ｜ 索引：sourceUrl ｜ 外键：无
 */
export const SQL_CREATE_RSS_SOURCE: string = `CREATE TABLE IF NOT EXISTS \`rssSources\` (
  \`sourceUrl\` TEXT NOT NULL,
  \`sourceName\` TEXT NOT NULL,
  \`sourceIcon\` TEXT NOT NULL,
  \`sourceGroup\` TEXT,
  \`sourceComment\` TEXT,
  \`enabled\` INTEGER NOT NULL,
  \`variableComment\` TEXT,
  \`jsLib\` TEXT,
  \`enabledCookieJar\` INTEGER DEFAULT 0,
  \`concurrentRate\` TEXT,
  \`header\` TEXT,
  \`loginUrl\` TEXT,
  \`loginUi\` TEXT,
  \`loginCheckJs\` TEXT,
  \`coverDecodeJs\` TEXT,
  \`sortUrl\` TEXT,
  \`singleUrl\` INTEGER NOT NULL,
  \`articleStyle\` INTEGER NOT NULL DEFAULT 0,
  \`ruleArticles\` TEXT,
  \`ruleNextPage\` TEXT,
  \`ruleTitle\` TEXT,
  \`rulePubDate\` TEXT,
  \`ruleDescription\` TEXT,
  \`ruleImage\` TEXT,
  \`ruleLink\` TEXT,
  \`ruleContent\` TEXT,
  \`contentWhitelist\` TEXT,
  \`contentBlacklist\` TEXT,
  \`shouldOverrideUrlLoading\` TEXT,
  \`style\` TEXT,
  \`enableJs\` INTEGER NOT NULL DEFAULT 1,
  \`loadWithBaseUrl\` INTEGER NOT NULL DEFAULT 1,
  \`injectJs\` TEXT,
  \`preloadJs\` TEXT,
  \`startHtml\` TEXT,
  \`startStyle\` TEXT,
  \`startJs\` TEXT,
  \`showWebLog\` INTEGER NOT NULL DEFAULT 0,
  \`lastUpdateTime\` INTEGER NOT NULL DEFAULT 0,
  \`customOrder\` INTEGER NOT NULL DEFAULT 0,
  \`type\` INTEGER NOT NULL DEFAULT 0,
  \`preload\` INTEGER NOT NULL DEFAULT 0,
  \`cacheFirst\` INTEGER NOT NULL DEFAULT 0,
  \`searchUrl\` TEXT,
  \`redirectPolicy\` TEXT NOT NULL DEFAULT 'ASK_CROSS_ORIGIN',
  PRIMARY KEY(\`sourceUrl\`)
)`;

/**
 * legado: entities/RssStar.kt @Entity(tableName = "rssStars")
 * 主键：origin/link ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_RSS_STAR: string = `CREATE TABLE IF NOT EXISTS \`rssStars\` (
  \`origin\` TEXT NOT NULL,
  \`sort\` TEXT NOT NULL,
  \`title\` TEXT NOT NULL,
  \`starTime\` INTEGER NOT NULL,
  \`link\` TEXT NOT NULL,
  \`pubDate\` TEXT,
  \`description\` TEXT,
  \`content\` TEXT,
  \`image\` TEXT,
  \`group\` TEXT NOT NULL DEFAULT '默认分组',
  \`variable\` TEXT,
  \`type\` INTEGER NOT NULL DEFAULT 0,
  \`durPos\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`origin\`, \`link\`)
)`;

/**
 * legado: entities/RuleSub.kt @Entity(tableName = "ruleSubs")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_RULE_SUB: string = `CREATE TABLE IF NOT EXISTS \`ruleSubs\` (
  \`id\` INTEGER NOT NULL,
  \`name\` TEXT NOT NULL,
  \`url\` TEXT NOT NULL,
  \`type\` INTEGER NOT NULL,
  \`customOrder\` INTEGER NOT NULL,
  \`autoUpdate\` INTEGER NOT NULL,
  \`update\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/SearchContentHistory.kt @Entity(tableName = "search_content_history")
 * 主键：id ｜ 索引：bookName/bookAuthor/query ｜ 外键：无
 */
export const SQL_CREATE_SEARCH_CONTENT_HISTORY: string = `CREATE TABLE IF NOT EXISTS \`search_content_history\` (
  \`id\` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
  \`bookName\` TEXT DEFAULT '',
  \`bookAuthor\` TEXT DEFAULT '',
  \`query\` TEXT NOT NULL,
  \`time\` INTEGER NOT NULL
)`;

/**
 * legado: entities/SearchKeyword.kt @Entity(tableName = "search_keywords")
 * 主键：word ｜ 索引：word ｜ 外键：无
 */
export const SQL_CREATE_SEARCH_KEYWORD: string = `CREATE TABLE IF NOT EXISTS \`search_keywords\` (
  \`word\` TEXT NOT NULL,
  \`usage\` INTEGER NOT NULL,
  \`lastUseTime\` INTEGER NOT NULL,
  PRIMARY KEY(\`word\`)
)`;

/**
 * legado: entities/Server.kt @Entity(tableName = "servers")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_SERVER: string = `CREATE TABLE IF NOT EXISTS \`servers\` (
  \`id\` INTEGER NOT NULL,
  \`name\` TEXT NOT NULL,
  \`type\` TEXT NOT NULL,
  \`config\` TEXT,
  \`sortNumber\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/TagGroupRule.kt @Entity(tableName = "tag_group_rules")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_TAG_GROUP_RULE: string = `CREATE TABLE IF NOT EXISTS \`tag_group_rules\` (
  \`id\` INTEGER NOT NULL,
  \`pattern\` TEXT NOT NULL,
  \`groupName\` TEXT NOT NULL,
  \`order\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/TxtTocRule.kt @Entity(tableName = "txtTocRules")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_TXT_TOC_RULE: string = `CREATE TABLE IF NOT EXISTS \`txtTocRules\` (
  \`id\` INTEGER NOT NULL,
  \`name\` TEXT NOT NULL,
  \`chapterRule\` TEXT NOT NULL,
  \`volumeRule\` TEXT NOT NULL,
  \`example\` TEXT,
  \`serialNumber\` INTEGER NOT NULL,
  \`enable\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/VoiceEffectPreset.kt @Entity(tableName = "voice_effect_presets")
 * 主键：name ｜ 索引：enabled/order ｜ 外键：无
 */
export const SQL_CREATE_VOICE_EFFECT_PRESET: string = `CREATE TABLE IF NOT EXISTS \`voice_effect_presets\` (
  \`name\` TEXT NOT NULL,
  \`pitch\` REAL NOT NULL DEFAULT 1,
  \`speed\` REAL NOT NULL DEFAULT 1,
  \`reverbPreset\` INTEGER NOT NULL DEFAULT 0,
  \`metal\` INTEGER NOT NULL DEFAULT 0,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`builtin\` INTEGER NOT NULL DEFAULT 0,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`name\`)
)`;

/**
 * legado: entities/VoicePoolEntities.kt @Entity(tableName = "voice_pool_groups")
 * 主键：id ｜ 索引：parentId、parentId/name ｜ 外键：无
 */
export const SQL_CREATE_VOICE_POOL_GROUP: string = `CREATE TABLE IF NOT EXISTS \`voice_pool_groups\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`parentId\` TEXT NOT NULL DEFAULT '',
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/VoicePoolEntities.kt @Entity(tableName = "voice_pools")
 * 主键：id ｜ 索引：name、groupId/order、groupName/name ｜ 外键：无
 */
export const SQL_CREATE_VOICE_POOL: string = `CREATE TABLE IF NOT EXISTS \`voice_pools\` (
  \`id\` TEXT NOT NULL,
  \`name\` TEXT NOT NULL,
  \`groupId\` TEXT NOT NULL DEFAULT '',
  \`groupName\` TEXT NOT NULL,
  \`order\` INTEGER NOT NULL DEFAULT 0,
  \`enabled\` INTEGER NOT NULL,
  \`isDefault\` INTEGER NOT NULL,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL,
  PRIMARY KEY(\`id\`)
)`;

/**
 * legado: entities/VoicePoolEntities.kt @Entity(tableName = "voice_pool_members")
 * 主键：poolId/voiceId ｜ 索引：voiceId、poolId ｜ 外键：无
 */
export const SQL_CREATE_VOICE_POOL_MEMBER: string = `CREATE TABLE IF NOT EXISTS \`voice_pool_members\` (
  \`poolId\` TEXT NOT NULL,
  \`voiceId\` TEXT NOT NULL,
  \`enabled\` INTEGER NOT NULL DEFAULT 1,
  PRIMARY KEY(\`poolId\`, \`voiceId\`)
)`;

/**
 * legado: entities/readRecord/ReadRecord.kt @Entity(tableName = "readRecord")
 * 主键：deviceId/bookName/bookAuthor ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_READ_RECORD: string = `CREATE TABLE IF NOT EXISTS \`readRecord\` (
  \`deviceId\` TEXT NOT NULL,
  \`bookName\` TEXT NOT NULL,
  \`bookAuthor\` TEXT NOT NULL DEFAULT '',
  \`readTime\` INTEGER NOT NULL DEFAULT 0,
  \`lastRead\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`deviceId\`, \`bookName\`, \`bookAuthor\`)
)`;

/**
 * legado: entities/readRecord/ReadRecordDetail.kt @Entity(tableName = "readRecordDetail")
 * 主键：deviceId/bookName/bookAuthor/date ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_READ_RECORD_DETAIL: string = `CREATE TABLE IF NOT EXISTS \`readRecordDetail\` (
  \`deviceId\` TEXT NOT NULL,
  \`bookName\` TEXT NOT NULL,
  \`bookAuthor\` TEXT NOT NULL DEFAULT '',
  \`date\` TEXT NOT NULL,
  \`readTime\` INTEGER NOT NULL DEFAULT 0,
  \`readWords\` INTEGER NOT NULL DEFAULT 0,
  \`firstReadTime\` INTEGER NOT NULL DEFAULT 0,
  \`lastReadTime\` INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(\`deviceId\`, \`bookName\`, \`bookAuthor\`, \`date\`)
)`;

/**
 * legado: entities/readRecord/ReadRecordSession.kt @Entity(tableName = "readRecordSession")
 * 主键：id ｜ 索引：无 ｜ 外键：无
 */
export const SQL_CREATE_READ_RECORD_SESSION: string = `CREATE TABLE IF NOT EXISTS \`readRecordSession\` (
  \`id\` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
  \`deviceId\` TEXT NOT NULL,
  \`bookName\` TEXT NOT NULL,
  \`bookAuthor\` TEXT NOT NULL DEFAULT '',
  \`bookUrl\` TEXT NOT NULL DEFAULT '',
  \`startTime\` INTEGER NOT NULL,
  \`endTime\` INTEGER NOT NULL,
  \`words\` INTEGER NOT NULL
)`;

// ═══════════════════════ 索引 DDL ═══════════════════════
/**
 * 索引名沿用 Room 的生成规则 `index_<表名>_<列1>_<列2>`，
 * 与 legado 导出的 schema JSON 对得上，排查慢查询时可以直接搜同名。
 */
export const ALL_CREATE_INDEX_SQL: string[] = [
  `CREATE INDEX IF NOT EXISTS \`index_books_name_author\` ON \`books\`(\`name\`, \`author\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_books_durChapterTime\` ON \`books\`(\`durChapterTime\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_sources_bookSourceUrl\` ON \`book_sources\`(\`bookSourceUrl\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_chapters_bookUrl\` ON \`chapters\`(\`bookUrl\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_chapters_bookUrl_index\` ON \`chapters\`(\`bookUrl\`, \`index\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_searchBooks_bookUrl\` ON \`searchBooks\`(\`bookUrl\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_searchBooks_origin\` ON \`searchBooks\`(\`origin\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_ai_artifacts_bookUrl_chapterIndex_taskType\` ON \`ai_artifacts\`(\`bookUrl\`, \`chapterIndex\`, \`taskType\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_ai_artifacts_contentHash_promptHash_modelProfileId\` ON \`ai_artifacts\`(\`contentHash\`, \`promptHash\`, \`modelProfileId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_ai_chat_messages_conversationId_createdAt\` ON \`ai_chat_messages\`(\`conversationId\`, \`createdAt\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_ai_memory_conversationId\` ON \`ai_memory\`(\`conversationId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_ai_model_profiles_providerId\` ON \`ai_model_profiles\`(\`providerId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_ai_prompt_presets_taskType_enabled_sortNumber\` ON \`ai_prompt_presets\`(\`taskType\`, \`enabled\`, \`sortNumber\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_ai_task_presets_taskType\` ON \`ai_task_presets\`(\`taskType\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_ai_task_presets_modelProfileId\` ON \`ai_task_presets\`(\`modelProfileId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_bgm_pool_groups_parentId\` ON \`bgm_pool_groups\`(\`parentId\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_bgm_pool_groups_parentId_name\` ON \`bgm_pool_groups\`(\`parentId\`, \`name\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_bgm_pools_name\` ON \`bgm_pools\`(\`name\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_bgm_pools_groupId_order\` ON \`bgm_pools\`(\`groupId\`, \`order\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_bgm_pool_members_trackId\` ON \`bgm_pool_members\`(\`trackId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_bgm_pool_members_poolId\` ON \`bgm_pool_members\`(\`poolId\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_bgm_tracks_name\` ON \`bgm_tracks\`(\`name\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_bgm_scene_marks_bookUrl_chapterIndex\` ON \`bgm_scene_marks\`(\`bookUrl\`, \`chapterIndex\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_bgm_scene_marks_bookUrl\` ON \`bgm_scene_marks\`(\`bookUrl\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_content_processes_bookUrl_chapterIndex_enabled_sortOrder\` ON \`book_content_processes\`(\`bookUrl\`, \`chapterIndex\`, \`enabled\`, \`sortOrder\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_content_processes_bookUrl_kind\` ON \`book_content_processes\`(\`bookUrl\`, \`kind\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_content_processes_aiArtifactId\` ON \`book_content_processes\`(\`aiArtifactId\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_book_character_profiles_bookUrl_name\` ON \`book_character_profiles\`(\`bookUrl\`, \`name\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_character_profiles_bookUrl_updatedAt\` ON \`book_character_profiles\`(\`bookUrl\`, \`updatedAt\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_character_events_bookUrl_characterId_chapterIndex\` ON \`book_character_events\`(\`bookUrl\`, \`characterId\`, \`chapterIndex\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_character_events_bookUrl_chapterIndex\` ON \`book_character_events\`(\`bookUrl\`, \`chapterIndex\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_book_character_relations_bookUrl_fromCharacterId_toCharacterId\` ON \`book_character_relations\`(\`bookUrl\`, \`fromCharacterId\`, \`toCharacterId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_character_relations_bookUrl_fromCharacterId\` ON \`book_character_relations\`(\`bookUrl\`, \`fromCharacterId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_character_relations_bookUrl_toCharacterId\` ON \`book_character_relations\`(\`bookUrl\`, \`toCharacterId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_knowledge_entries_bookUrl_type_priority\` ON \`book_knowledge_entries\`(\`bookUrl\`, \`type\`, \`priority\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_knowledge_entries_bookUrl_title\` ON \`book_knowledge_entries\`(\`bookUrl\`, \`title\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_outline_nodes_bookUrl_nodeType_startChapterIndex_endChapterIndex\` ON \`book_outline_nodes\`(\`bookUrl\`, \`nodeType\`, \`startChapterIndex\`, \`endChapterIndex\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_outline_nodes_bookUrl_parentId_order\` ON \`book_outline_nodes\`(\`bookUrl\`, \`parentId\`, \`order\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_marks_bookUrl_chapterIndex\` ON \`book_marks\`(\`bookUrl\`, \`chapterIndex\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_bookmarks_bookName_bookAuthor\` ON \`bookmarks\`(\`bookName\`, \`bookAuthor\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_caches_key\` ON \`caches\`(\`key\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_cast_characters_bookUrl_name_poolLabel\` ON \`cast_characters\`(\`bookUrl\`, \`name\`, \`poolLabel\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_cast_characters_bookUrl\` ON \`cast_characters\`(\`bookUrl\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_chapter_role_assignments_bookUrl_chapterIndex\` ON \`chapter_role_assignments\`(\`bookUrl\`, \`chapterIndex\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_chapter_role_assignments_characterId\` ON \`chapter_role_assignments\`(\`characterId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_cloud_tts_engines_provider_enabled\` ON \`cloud_tts_engines\`(\`provider\`, \`enabled\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_cookies_url\` ON \`cookies\`(\`url\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_exact_chapter_page_counts_bookId_layoutSignature\` ON \`exact_chapter_page_counts\`(\`bookId\`, \`layoutSignature\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_read_aloud_voices_engineType_engineId_speakerId\` ON \`read_aloud_voices\`(\`engineType\`, \`engineId\`, \`speakerId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_read_aloud_voices_enabled_displayName\` ON \`read_aloud_voices\`(\`enabled\`, \`displayName\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_voice_bindings_bookUrl_subjectType\` ON \`book_voice_bindings\`(\`bookUrl\`, \`subjectType\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_book_voice_bindings_voiceId\` ON \`book_voice_bindings\`(\`voiceId\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_chapter_speech_analysis_bookUrl_chapterIndex_contentHash_resolverVersion\` ON \`chapter_speech_analysis\`(\`bookUrl\`, \`chapterIndex\`, \`contentHash\`, \`resolverVersion\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_chapter_speech_analysis_bookUrl_chapterIndex_updatedAt\` ON \`chapter_speech_analysis\`(\`bookUrl\`, \`chapterIndex\`, \`updatedAt\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_chapter_speech_segments_analysisId_paragraphIndex_start_end\` ON \`chapter_speech_segments\`(\`analysisId\`, \`paragraphIndex\`, \`start\`, \`end\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_chapter_speech_segments_bookUrl_chapterIndex_paragraphIndex\` ON \`chapter_speech_segments\`(\`bookUrl\`, \`chapterIndex\`, \`paragraphIndex\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_chapter_speech_segments_characterId\` ON \`chapter_speech_segments\`(\`characterId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_regex_cast_groups_parentId\` ON \`regex_cast_groups\`(\`parentId\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_regex_cast_groups_parentId_name\` ON \`regex_cast_groups\`(\`parentId\`, \`name\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_regex_cast_groups_parentId_order\` ON \`regex_cast_groups\`(\`parentId\`, \`order\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_regex_cast_rules_enabled_order\` ON \`regex_cast_rules\`(\`enabled\`, \`order\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_regex_cast_rules_groupId_order\` ON \`regex_cast_rules\`(\`groupId\`, \`order\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_replace_rules_id\` ON \`replace_rules\`(\`id\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_rssReadRecords_origin\` ON \`rssReadRecords\`(\`origin\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_rssSources_sourceUrl\` ON \`rssSources\`(\`sourceUrl\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_search_content_history_bookName_bookAuthor_query\` ON \`search_content_history\`(\`bookName\`, \`bookAuthor\`, \`query\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_search_keywords_word\` ON \`search_keywords\`(\`word\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_voice_effect_presets_enabled_order\` ON \`voice_effect_presets\`(\`enabled\`, \`order\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_voice_pool_groups_parentId\` ON \`voice_pool_groups\`(\`parentId\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_voice_pool_groups_parentId_name\` ON \`voice_pool_groups\`(\`parentId\`, \`name\`)`,
  `CREATE UNIQUE INDEX IF NOT EXISTS \`index_voice_pools_name\` ON \`voice_pools\`(\`name\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_voice_pools_groupId_order\` ON \`voice_pools\`(\`groupId\`, \`order\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_voice_pools_groupName_name\` ON \`voice_pools\`(\`groupName\`, \`name\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_voice_pool_members_voiceId\` ON \`voice_pool_members\`(\`voiceId\`)`,
  `CREATE INDEX IF NOT EXISTS \`index_voice_pool_members_poolId\` ON \`voice_pool_members\`(\`poolId\`)`,
];

// ═══════════════════════ 视图 DDL ═══════════════════════
/**
 * legado: entities/BookSourcePart.kt @DatabaseView(viewName = "book_sources_part")
 * 书源列表页只读这几列，避免把 33 列大表整行捞进内存。
 * `(loginUrl is not null and trim(loginUrl) <> '')` 这类布尔表达式在 SQLite 里产出 0/1，
 * 读的时候按 INTEGER 取。
 */
export const SQL_CREATE_VIEW_BOOK_SOURCE_PART: string = `
CREATE VIEW IF NOT EXISTS \`book_sources_part\` AS
SELECT bookSourceUrl,
       bookSourceName,
       bookSourceGroup,
       customOrder,
       enabled,
       enabledExplore,
       (loginUrl IS NOT NULL AND TRIM(loginUrl) <> '') AS hasLoginUrl,
       lastUpdateTime,
       respondTime,
       weight,
       (exploreUrl IS NOT NULL AND TRIM(exploreUrl) <> '') AS hasExploreUrl
FROM book_sources`;

/** 全部视图 */
export const ALL_CREATE_VIEW_SQL: string[] = [SQL_CREATE_VIEW_BOOK_SOURCE_PART];

/**
 * 封面相册。
 *
 * 迁移来源（GPL-3.0，legado 上游）：domain/model/CoverAlbum.kt
 * `CoverAlbum(id, name, lightImages, darkImages)` —— 一个相册下挂两套图，
 * 所以图片拆到 cover_album_images 表，用 `dark` 区分浅色/深色，不存两个数组字段
 * （SQLite 里塞 JSON 数组会让「按相册查图」「删单张」都要全表反序列化）。
 */
export const SQL_CREATE_COVER_ALBUM: string = `
CREATE TABLE IF NOT EXISTS \`cover_albums\` (
  \`id\` TEXT NOT NULL PRIMARY KEY,
  \`name\` TEXT NOT NULL,
  \`sortNumber\` INTEGER NOT NULL DEFAULT 0,
  \`createdAt\` INTEGER NOT NULL,
  \`updatedAt\` INTEGER NOT NULL
)`;

/**
 * 相册内图片。path 是沙箱内相对路径（应用私有目录），不存绝对路径 ——
 * 应用升级/迁移后沙箱根会变，存绝对路径会导致整库图片失联。
 */
export const SQL_CREATE_COVER_ALBUM_IMAGE: string = `
CREATE TABLE IF NOT EXISTS \`cover_album_images\` (
  \`id\` TEXT NOT NULL PRIMARY KEY,
  \`albumId\` TEXT NOT NULL,
  \`fileName\` TEXT NOT NULL,
  \`path\` TEXT NOT NULL,
  \`dark\` INTEGER NOT NULL DEFAULT 0,
  \`sortNumber\` INTEGER NOT NULL DEFAULT 0,
  \`createdAt\` INTEGER NOT NULL
)`;

export const SQL_CREATE_INDEX_COVER_ALBUM_IMAGE_ALBUM: string =
  'CREATE INDEX IF NOT EXISTS \`index_coverAlbumImages_albumId\` ON \`cover_album_images\`(\`albumId\`)';


// ═══════════════════════ 组合执行入口 ═══════════════════════
/** 全部建表语句（顺序执行即可，父表在前） */
/** 豆瓣元数据缓存：首页「累计阅读书籍价格」靠它，避免每次进入都联网重拉 */
export const SQL_CREATE_DOUBAN_META_CACHE: string =
  'CREATE TABLE IF NOT EXISTS `douban_meta_cache` (' +
  '  `query` TEXT NOT NULL PRIMARY KEY,' +
  '  `title` TEXT NOT NULL DEFAULT \'\',' +
  '  `author` TEXT NOT NULL DEFAULT \'\',' +
  '  `price` TEXT NOT NULL DEFAULT \'\',' +
  '  `priceValue` REAL NOT NULL DEFAULT 0,' +
  '  `fetchedAt` INTEGER NOT NULL DEFAULT 0,' +
  '  `failed` INTEGER NOT NULL DEFAULT 0' +
  ')';

export const ALL_CREATE_TABLE_SQL: string[] = [
  SQL_CREATE_DOUBAN_META_CACHE,
  SQL_CREATE_BOOK,
  SQL_CREATE_BOOK_SERIES,
  SQL_CREATE_BOOK_GROUP,
  SQL_CREATE_BOOK_SOURCE,
  SQL_CREATE_BOOK_CHAPTER,
  SQL_CREATE_SEARCH_BOOK,
  SQL_CREATE_AI_ARTIFACT,
  SQL_CREATE_AI_CHAT_CONVERSATION,
  SQL_CREATE_AI_CHAT_MESSAGE,
  SQL_CREATE_AI_MEMORY,
  SQL_CREATE_AI_MODEL_PROFILE,
  SQL_CREATE_AI_PROMPT_PRESET,
  SQL_CREATE_AI_PROVIDER_PROFILE,
  SQL_CREATE_AI_TASK_PRESET,
  SQL_CREATE_BGM_POOL_GROUP,
  SQL_CREATE_BGM_POOL,
  SQL_CREATE_BGM_POOL_MEMBER,
  SQL_CREATE_BGM_TRACK,
  SQL_CREATE_BGM_SCENE_MARK,
  SQL_CREATE_BOOK_CAST_MEMORY,
  SQL_CREATE_BOOK_CONTENT_PROCESS,
  SQL_CREATE_BOOK_CHARACTER_PROFILE,
  SQL_CREATE_BOOK_CHARACTER_EVENT,
  SQL_CREATE_BOOK_CHARACTER_RELATION,
  SQL_CREATE_BOOK_KNOWLEDGE_ENTRY,
  SQL_CREATE_BOOK_OUTLINE_NODE,
  SQL_CREATE_BOOK_MARKING,
  SQL_CREATE_BOOKMARK,
  SQL_CREATE_CACHE,
  SQL_CREATE_CAST_CHARACTER,
  SQL_CREATE_CHAPTER_ROLE_ASSIGNMENT,
  SQL_CREATE_CLOUD_TTS_ENGINE,
  SQL_CREATE_COOKIE,
  SQL_CREATE_DICT_RULE,
  SQL_CREATE_EXACT_CHAPTER_PAGE_COUNT,
  SQL_CREATE_HIGHLIGHT_RULE,
  SQL_CREATE_HIGHLIGHT_TAG_RULE,
  SQL_CREATE_HOMEPAGE_CUSTOM_SET,
  SQL_CREATE_HOMEPAGE_MODULE,
  SQL_CREATE_HTTP_TTS,
  SQL_CREATE_KEYBOARD_ASSIST,
  SQL_CREATE_READ_ALOUD_AUDIO_DOWNLOAD,
  SQL_CREATE_READ_ALOUD_VOICE,
  SQL_CREATE_BOOK_VOICE_BINDING,
  SQL_CREATE_CHAPTER_SPEECH_ANALYSIS,
  SQL_CREATE_CHAPTER_SPEECH_SEGMENT,
  SQL_CREATE_REGEX_CAST_GROUP,
  SQL_CREATE_REGEX_CAST_RULE,
  SQL_CREATE_REPLACE_RULE,
  SQL_CREATE_RSS_ARTICLE,
  SQL_CREATE_RSS_READ_RECORD,
  SQL_CREATE_RSS_SOURCE,
  SQL_CREATE_RSS_STAR,
  SQL_CREATE_RULE_SUB,
  SQL_CREATE_SEARCH_CONTENT_HISTORY,
  SQL_CREATE_SEARCH_KEYWORD,
  SQL_CREATE_SERVER,
  SQL_CREATE_TAG_GROUP_RULE,
  SQL_CREATE_TXT_TOC_RULE,
  SQL_CREATE_VOICE_EFFECT_PRESET,
  SQL_CREATE_VOICE_POOL_GROUP,
  SQL_CREATE_VOICE_POOL,
  SQL_CREATE_VOICE_POOL_MEMBER,
  SQL_CREATE_READ_RECORD,
  SQL_CREATE_READ_RECORD_DETAIL,
  SQL_CREATE_READ_RECORD_SESSION,
  SQL_CREATE_COVER_ALBUM,
  SQL_CREATE_COVER_ALBUM_IMAGE,
];

/**
 * 造库脚本的完整执行顺序：建表 → 建索引 → 建视图。
 * DbProvider.init() 按这个顺序跑；Migrate 里加新表时把新语句 push 进对应数组。
 */
export const SCHEMA_ALL_SQL: string[] = ([] as string[]).concat(
  ALL_CREATE_TABLE_SQL, ALL_CREATE_INDEX_SQL, ALL_CREATE_VIEW_SQL);

// ═══════════════════════ 默认分组种子数据 ═══════════════════════
/**
 * legado AppDatabase.dbCallback.onOpen 里那 14 条 book_groups 内置分组。
 * groupId 是主键，INSERT OR IGNORE 保证反复执行不会重复插入，放在初始化里跑是安全的。
 * 顺序值是负数：排序时内置分组永远在用户自建分组之前。
 *
 * `order` 是 SQLite 关键字，必须反引号括起来；BookGroup.IdXxx 常量见 core/BookGroup.ets。
 */
export const SQL_SEED_DEFAULT_BOOK_GROUPS: string[] = [
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-1, '全部', -10, 1)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, enableRefresh, show)
   VALUES (-2, '本地', -9, 0, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-3, '音频', -8, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-4, '网络未分组', -7, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-5, '本地未分组', -6, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-6, '视频', -24, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-7, '漫画', -25, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-8, '小说', -26, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-11, '更新失败', -1, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-20, '在读', -30, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-21, '未读', -29, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-22, '已读', -28, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-23, '连载已读', -27, 0)`,
  `INSERT OR IGNORE INTO \`book_groups\` (groupId, groupName, \`order\`, show)
   VALUES (-24, '完本已读', -26, 0)`
];

// ═══════════════════════ 维护用 ═══════════════════════
/**
 * 删库重建（仅测试 / 用户主动清空书架时用）。
 * 只供 DbProvider.resetDatabase() 调用，业务代码不要碰。
 */
export const ALL_DROP_SQL: string[] = ([] as string[]).concat(
  [`DROP VIEW IF EXISTS \`${VIEW_BOOK_SOURCE_PART}\``],
  ALL_TABLE_NAMES.map((t: string) => `DROP TABLE IF EXISTS \`${t}\``));
