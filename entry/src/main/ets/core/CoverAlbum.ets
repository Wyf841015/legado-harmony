/**
 * 封面相册实体。
 *
 * 迁移来源（GPL-3.0，legado 上游 HapeLee/legado-with-MD3）：
 *   domain/model/CoverAlbum.kt
 *     data class CoverAlbum(id, name, lightImages: List<CoverAlbumImage>, darkImages)
 *     data class CoverAlbumImage(id, fileName, path)
 *
 * 结构差异（有意为之）：
 *   上游把 lightImages / darkImages 两个 List 直接放在 CoverAlbum 里（Room + TypeConverter 存 JSON）。
 *   本工程拆成两张表：cover_albums（相册）+ cover_album_images（图，用 dark 列区分浅/深）。
 *   理由：塞 JSON 数组的话，「按相册查图」「删单张「切深浅」都得把整列反序列化再写回，
 *   而相册内图片有独立增删需求。用外键表 + 索引查询是更直白的做法。
 *
 * path 存的是**沙箱内相对路径**，不是绝对路径 —— 应用沙箱根在升级/迁移后会变，
 * 存绝对路径会让整库图片失联。
 */

/** 相册里的一张图 */
export class CoverAlbumImage {
  id: string = '';
  albumId: string = '';
  fileName: string = '';
  /** 沙箱内相对路径（相对应用 filesDir） */
  path: string = '';
  /** true = 夜间/深色专用图 */
  dark: boolean = false;
  sortNumber: number = 0;
  createdAt: number = 0;
}

/** 一个相册 */
export class CoverAlbum {
  id: string = '';
  name: string = '';
  sortNumber: number = 0;
  createdAt: number = 0;
  updatedAt: number = 0;
}
