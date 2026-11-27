/**
 * 迁移自 legado: app/src/main/java/io/legado/app/data/entities/BookGroup.kt
 * 差异：
 *   · Room @Entity(tableName = "book_groups") → relationalStore 表 book_groups
 *   · @Parcelize / Parcelable → 普通 class
 *   · **主键是 groupId（Long→number），不是自增 id**；负值保留给内置虚拟分组，与 legado 完全一致
 *   · groupId 默认值 Kotlin 0b1（=1）→ 写成 1 并注释，避免二进制字面量在 ArkTS 的可读性问题
 *   · cover: String? → string 默认 ''（空串表示未设置封面）
 *   · 默认值 Date.now() 无；enableRefresh/show 默认 true，bookSort 默认 -1（表示跟随全局），isPrivate 默认 false
 *   · companion object 常量 → 本文件 export const BOOK_GROUP_ID_*
 *   · getManageName(context) 依赖 Android R.string → 改为 getManageName() 返回内置中文后缀
 *     （资源在 ArkTS 层由 UI 自行 i18n，此处只保证“哪个分组配哪个后缀”的映射关系不丢）
 *   · hashCode()/equals() → hashCodeValue()/equalsGroup()（ArkTS 不允许 override Object 方法）
 */

/** 表名，与 legado 保持一致，便于备份互导 */
export const BOOK_GROUP_TABLE: string = 'book_groups';

// ── 内置分组 ID（负值，与 legado companion object 完全一致，不可改） ──

/** 书架根（收纳系列的根节点） */
export const BOOK_GROUP_ID_ROOT: number = -100;
/** 全部书籍 */
export const BOOK_GROUP_ID_ALL: number = -1;
/** 本地书 */
export const BOOK_GROUP_ID_LOCAL: number = -2;
/** 音频书 */
export const BOOK_GROUP_ID_AUDIO: number = -3;
/** 网络书（未分组） */
export const BOOK_GROUP_ID_NET_NONE: number = -4;
/** 本地书（未分组） */
export const BOOK_GROUP_ID_LOCAL_NONE: number = -5;
/** 视频书。与上游（legado-E / Archive）保持一致：-6，避免备份互导时分组对不上 */
export const BOOK_GROUP_ID_VIDEO: number = -6;
/** 漫画 */
export const BOOK_GROUP_ID_MANGA: number = -7;
/** 文本小说 */
export const BOOK_GROUP_ID_TEXT: number = -8;
/** 更新失败 */
export const BOOK_GROUP_ID_ERROR: number = -11;
/** 在读 */
export const BOOK_GROUP_ID_READING: number = -20;
/** 未读 */
export const BOOK_GROUP_ID_UNREAD: number = -21;
/** 已读完 */
export const BOOK_GROUP_ID_READ_FINISHED: number = -22;
/** 已读完（连载中，有新章） */
export const BOOK_GROUP_ID_READ_FINISHED_UPDATE: number = -23;
/** 已读完（已完结） */
export const BOOK_GROUP_ID_READ_FINISHED_COMPLETE: number = -24;

/** 分组名 + 内置后缀，对应 Kotlin 内嵌 data class GroupNameInfo */
export class GroupNameInfo {
  groupName: string = '';

  /** 内置分组后缀（如「全部」「本地」）；普通自定义分组为空串（Kotlin 侧为 null） */
  suffix: string = '';

  constructor(groupName: string, suffix: string) {
    this.groupName = groupName;
    this.suffix = suffix;
  }

  /** 展示串：「分组名 后缀」，后缀为空时只有分组名 */
  display(): string {
    if (this.suffix.length === 0) {
      return this.groupName;
    }
    return this.groupName.length === 0 ? this.suffix : `${this.groupName} ${this.suffix}`;
  }
}

/** 书架分组（自定义标签） */
export class BookGroup {
  /** 分组 ID。**主键**，负值见 BOOK_GROUP_ID_*，用户新建分组从 0 起分配 */
  groupId: number = 1;

  /** 分组名 */
  groupName: string = '';

  /** 分组封面；空串表示未设置（对应 Kotlin null） */
  cover: string = '';

  /** 显示顺序，越小越靠前 */
  order: number = 0;

  /** 该分组是否参与书架下拉/批量刷新 */
  enableRefresh: boolean = true;

  /** 是否在书架显示 */
  show: boolean = true;

  /** 分组内书籍排序方式；-1 表示跟随全局设置 */
  bookSort: number = -1;

  /** 私密分组：组内书籍在非私密模式的书架里隐藏 */
  isPrivate: boolean = false;

  /** 是否为内置虚拟分组（ID 为负） */
  isBuiltIn(): boolean {
    return this.groupId < 0;
  }

  /**
   * 管理页展示名：内置分组带后缀，自定义分组只有组名。
   * 对应 Kotlin getManageName(context)，差异见文件头注释。
   */
  getManageName(): GroupNameInfo {
    switch (this.groupId) {
      case BOOK_GROUP_ID_ALL:
        return new GroupNameInfo(this.groupName, '全部');
      case BOOK_GROUP_ID_AUDIO:
        return new GroupNameInfo(this.groupName, '音频');
      case BOOK_GROUP_ID_LOCAL:
        return new GroupNameInfo(this.groupName, '本地');
      case BOOK_GROUP_ID_NET_NONE:
        return new GroupNameInfo(this.groupName, '网络未分组');
      case BOOK_GROUP_ID_LOCAL_NONE:
        return new GroupNameInfo(this.groupName, '本地未分组');
      case BOOK_GROUP_ID_MANGA:
        return new GroupNameInfo(this.groupName, '漫画');
      case BOOK_GROUP_ID_TEXT:
        return new GroupNameInfo(this.groupName, '小说');
      case BOOK_GROUP_ID_VIDEO:
        return new GroupNameInfo(this.groupName, '视频');
      case BOOK_GROUP_ID_ERROR:
        return new GroupNameInfo(this.groupName, '更新失败');
      case BOOK_GROUP_ID_READING:
        return new GroupNameInfo(this.groupName, '在读');
      case BOOK_GROUP_ID_UNREAD:
        return new GroupNameInfo(this.groupName, '未读');
      case BOOK_GROUP_ID_READ_FINISHED:
        return new GroupNameInfo(this.groupName, '已读完');
      case BOOK_GROUP_ID_READ_FINISHED_UPDATE:
        return new GroupNameInfo(this.groupName, '已读完·连载');
      case BOOK_GROUP_ID_READ_FINISHED_COMPLETE:
        return new GroupNameInfo(this.groupName, '已读完·完结');
      default:
        return new GroupNameInfo(this.groupName, '');
    }
  }

  /** 生效的书籍排序方式：bookSort < 0 时回退全局默认 */
  getRealBookSort(defaultBookSort: number): number {
    if (this.bookSort < 0) {
      return defaultBookSort;
    }
    return this.bookSort;
  }

  /** 等价于 Kotlin hashCode()：只用 groupId */
  hashCodeValue(): number {
    return this.groupId;
  }

  /** 等价于 Kotlin equals()：groupId 相同且其余字段全等才算同态（用于区分「有未保存修改」） */
  equalsGroup(other: BookGroup): boolean {
    return other.groupId === this.groupId
      && other.groupName === this.groupName
      && other.cover === this.cover
      && other.bookSort === this.bookSort
      && other.enableRefresh === this.enableRefresh
      && other.show === this.show
      && other.order === this.order
      && other.isPrivate === this.isPrivate;
  }

  /** 浅拷贝 */
  copy(): BookGroup {
    const g = new BookGroup();
    g.groupId = this.groupId;
    g.groupName = this.groupName;
    g.cover = this.cover;
    g.order = this.order;
    g.enableRefresh = this.enableRefresh;
    g.show = this.show;
    g.bookSort = this.bookSort;
    g.isPrivate = this.isPrivate;
    return g;
  }
}
