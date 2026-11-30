/**
 * 文件管理 ViewModel（我的 → 其它 → 文件管理）。
 *
 * 对照 legado-with-MD3 上游：
 *   ui/main/MainRouteImportLocal（本地导入）+ 缓存/下载目录管理相关页面。
 *   上游没有单一「文件管理」页，本页承担两件事：查看应用占用的文件 + 清理。
 *
 * **安全边界（重要）**：只允许浏览/删除进程沙箱内的三个根目录
 * （filesDir / cacheDir / tempDir），任何不以前缀匹配的路径一律拒绝。
 * 这条约束在 isAllowedPath() 里单点实现，页面与 VM 都不得绕过。
 */
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FileUtils } from '../utils/FileUtils';

/** 可浏览的目录分组 */
export class FileGroup {
  key: string = '';
  label: string = '';
  path: string = '';

  constructor(key: string, label: string, path: string) {
    this.key = key;
    this.label = label;
    this.path = path;
  }
}

/** 面包屑的一级（name = 显示文案，path = 该级完整目录） */
export class BreadcrumbItem {
  name: string = '';
  path: string = '';

  constructor(name: string, path: string) {
    this.name = name;
    this.path = path;
  }
}

/** 一个文件/目录行 */
export class FileRow {
  name: string = '';
  fullPath: string = '';
  isDir: boolean = false;
  size: number = 0;
  /** 修改时间（毫秒） */
  mtimeMs: number = 0;
  /** 大小展示：`1.2 MB` / `340 KB` / `12 B` */
  sizeText: string = '';
  /** 时间展示：`11-27 20:31` */
  timeText: string = '';

  constructor(name: string, fullPath: string, isDir: boolean, size: number, mtimeMs: number,
    sizeText: string, timeText: string) {
    this.name = name;
    this.fullPath = fullPath;
    this.isDir = isDir;
    this.size = size;
    this.mtimeMs = mtimeMs;
    this.sizeText = sizeText;
    this.timeText = timeText;
  }
}

/** 字节 → 可读大小 */
function sizeTextOf(bytes: number): string {
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)} KB`;
  }
  if (bytes < 1024 * 1024 * 1024) {
    return `${(bytes / 1048576).toFixed(1)} MB`;
  }
  return `${(bytes / 1073741824).toFixed(2)} GB`;
}

function timeTextOf(ms: number): string {
  if (ms <= 0) {
    return '—';
  }
  const d: Date = new Date(ms);
  const mo: string = d.getMonth() + 1 < 10 ? `0${d.getMonth() + 1}` : `${d.getMonth() + 1}`;
  const da: string = d.getDate() < 10 ? `0${d.getDate()}` : `${d.getDate()}`;
  const hh: string = d.getHours() < 10 ? `0${d.getHours()}` : `${d.getHours()}`;
  const mi: string = d.getMinutes() < 10 ? `0${d.getMinutes()}` : `${d.getMinutes()}`;
  return `${mo}-${da} ${hh}:${mi}`;
}

@Observed
export class FileManageViewModel {
  /* ── 目录分组 ── */

  groups: FileGroup[] = [];
  activeKey: string = '';

  /* ── 当前目录 ── */

  /** 当前路径（'' = 尚未初始化） */
  currentPath: string = '';
  /** 上级路径（'' = 已是根） */
  parentPath: string = '';
  rows: FileRow[] = [];
  /** 文件名搜索词（上游 SearchView：name.contains(query)） */
  keyword: string = '';

  /* ── 状态 ── */

  isLoading: boolean = false;
  loadError: string = '';
  loadedOnce: boolean = false;
  lastMessage: string = '';

  /** 当前目录总占用（字节） */
  totalSize: number = 0;
  totalSizeText: string = '0 B';
  fileCount: number = 0;
  isEmpty: boolean = false;
  emptyText: string = '这个目录是空的';

  constructor() {
    this.initGroups();
  }

  /** 构造目录分组（依赖 FileUtils 已 initWithContext） */
  private initGroups(): void {
    const files: string = FileUtils.isInited() ? FileUtils.filesDir() : '';
    const cache: string = FileUtils.isInited() ? FileUtils.cacheDir() : '';
    const temp: string = FileUtils.isInited() ? FileUtils.tempDir() : '';
    const gs: FileGroup[] = [];
    if (files.length > 0) {
      gs.push(new FileGroup('backup', '备份', `${files}/backup`));
      gs.push(new FileGroup('audio', '听书音频', `${files}/readAloudAudio`));
      gs.push(new FileGroup('files', '应用数据', files));
    }
    if (cache.length > 0) {
      gs.push(new FileGroup('cache', '缓存', cache));
    }
    if (temp.length > 0) {
      gs.push(new FileGroup('temp', '临时', temp));
    }
    this.groups = gs;
    if (gs.length > 0) {
      this.activeKey = gs[0].key;
      this.currentPath = gs[0].path;
    }
  }

  /** 路径是否在允许的根目录内（安全边界，单点实现） */
  isAllowedPath(path: string): boolean {
    if (path.length === 0) {
      return false;
    }
    if (!FileUtils.isInited()) {
      return false;
    }
    const roots: string[] = [FileUtils.filesDir(), FileUtils.cacheDir(), FileUtils.tempDir()];
    for (let i = 0; i < roots.length; i++) {
      const r: string = roots[i];
      if (r.length > 0 && (path === r || path.startsWith(`${r}/`))) {
        return true;
      }
    }
    return false;
  }

  /** 该路径是否等于某个根目录（根目录本身不允许删除） */
  private isRootPath(path: string): boolean {
    if (!FileUtils.isInited()) {
      return true;
    }
    const roots: string[] = [FileUtils.filesDir(), FileUtils.cacheDir(), FileUtils.tempDir()];
    for (let i = 0; i < roots.length; i++) {
      if (roots[i].length > 0 && path === roots[i]) {
        return true;
      }
    }
    // 分组根（如 <files>/backup）也不允许删掉整个目录
    for (let i = 0; i < this.groups.length; i++) {
      if (this.groups[i].path === path) {
        return true;
      }
    }
    return false;
  }

  /** 切换分组 */
  switchGroup(key: string): void {
    for (let i = 0; i < this.groups.length; i++) {
      if (this.groups[i].key === key) {
        this.activeKey = key;
        this.currentPath = this.groups[i].path;
        this.loadDir().catch((e: Error) => {
          this.loadError = FileManageViewModel.reasonOf(e);
        });
        return;
      }
    }
  }

  /** 进入子目录 */
  enter(path: string): void {
    if (!this.isAllowedPath(path)) {
      this.lastMessage = '无权访问该路径';
      return;
    }
    this.currentPath = path;
    this.loadDir().catch((e: Error) => {
      this.loadError = FileManageViewModel.reasonOf(e);
    });
  }

  /** 返回上级 */
  goUp(): void {
    if (this.parentPath.length === 0) {
      return;
    }
    this.enter(this.parentPath);
  }

  /** 当前目录下的可见行（按文件名过滤，大小写不敏感） */
  visibleRows(): FileRow[] {
    const q: string = this.keyword.trim().toLowerCase();
    if (q.length === 0) {
      return this.rows;
    }
    const out: FileRow[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].name.toLowerCase().includes(q)) {
        out.push(this.rows[i]);
      }
    }
    return out;
  }

  setKeyword(value: string): void {
    this.keyword = value;
  }

  /**
   * 面包屑：把 currentPath 拆成可点击的层级（对齐上游 PathAdapter）。
   * 每项 { name, path }，path 为该级对应的完整目录，点任意级直接跳过去。
   */
  breadcrumbs(): BreadcrumbItem[] {
    const out: BreadcrumbItem[] = [];
    const path: string = this.currentPath;
    if (path.length === 0) {
      return out;
    }
    // 找最长匹配的分组根：面包屑只展示沙箱根以下的层级，根本身用分组标签
    let rootPath: string = '';
    let rootLabel: string = '/';
    for (let i = 0; i < this.groups.length; i++) {
      const g: FileGroup = this.groups[i];
      if ((path === g.path || path.startsWith(`${g.path}/`)) && g.path.length > rootPath.length) {
        rootPath = g.path;
        rootLabel = g.label;
      }
    }
    if (rootPath.length === 0) {
      return out;
    }
    out.push(new BreadcrumbItem(rootLabel, rootPath));
    if (path === rootPath) {
      return out;
    }
    const rest: string = path.substring(rootPath.length + 1);
    const segments: string[] = rest.split('/').filter((s: string): boolean => s.length > 0);
    let acc: string = rootPath;
    for (let i = 0; i < segments.length; i++) {
      acc += `/${segments[i]}`;
      out.push(new BreadcrumbItem(segments[i], acc));
    }
    return out;
  }

  static reasonOf(raw: Object): string {
    return raw instanceof Error ? raw.message : String(raw);
  }

  /** 列出当前目录 */
  async loadDir(): Promise<void> {
    if (!this.isAllowedPath(this.currentPath)) {
      this.loadError = '路径不在应用沙箱内，已阻止';
      this.rows = [];
      this.isEmpty = true;
      return;
    }
    this.isLoading = true;
    this.loadError = '';
    try {
      // 上级路径
      const roots: string[] = [FileUtils.filesDir(), FileUtils.cacheDir(), FileUtils.tempDir()];
      let root: string = '';
      for (let i = 0; i < roots.length; i++) {
        if (roots[i].length > 0 && this.currentPath.startsWith(roots[i])) {
          root = roots[i];
          break;
        }
      }
      this.parentPath = this.currentPath === root ? '' : this.currentPath.substring(0, this.currentPath.lastIndexOf('/'));

      // 目录不存在（如从未备份过）视作空目录，不报错
      let names: string[] = [];
      try {
        names = fs.listFileSync(this.currentPath);
      } catch (e) {
        names = [];
      }

      const rows: FileRow[] = [];
      let total: number = 0;
      let files: number = 0;
      for (let i = 0; i < names.length; i++) {
        const name: string = names[i];
        const full: string = `${this.currentPath}/${name}`;
        try {
          const st: fs.Stat = fs.statSync(full);
          const isDir: boolean = st.isDirectory();
          const size: number = isDir ? 0 : st.size;
          if (!isDir) {
            total += size;
            files++;
          }
          // st.mtime 单位是秒
          const mtimeMs: number = st.mtime * 1000;
          rows.push(new FileRow(name, full, isDir, size, mtimeMs,
            isDir ? '目录' : sizeTextOf(size), timeTextOf(mtimeMs)));
        } catch (e) {
          // 单个文件读取失败跳过，不阻断整目录
        }
      }
      // 目录在前，其余按修改时间倒序
      rows.sort((a: FileRow, b: FileRow): number => {
        if (a.isDir !== b.isDir) {
          return a.isDir ? -1 : 1;
        }
        return b.mtimeMs - a.mtimeMs;
      });
      this.rows = rows;
      this.totalSize = total;
      this.totalSizeText = sizeTextOf(total);
      this.fileCount = files;
      this.isEmpty = rows.length === 0;
      this.loadedOnce = true;
    } catch (raw) {
      this.loadError = FileManageViewModel.reasonOf(raw);
      this.rows = [];
      this.isEmpty = true;
    } finally {
      this.isLoading = false;
    }
  }

  /** 删除文件或目录（递归），返回是否成功 */
  async deletePath(row: FileRow): Promise<boolean> {
    if (!this.isAllowedPath(row.fullPath)) {
      this.lastMessage = '无权删除该路径';
      return false;
    }
    if (this.isRootPath(row.fullPath)) {
      this.lastMessage = '不能删除根目录';
      return false;
    }
    try {
      if (row.isDir) {
        fs.rmdirSync(row.fullPath);
      } else {
        fs.unlinkSync(row.fullPath);
      }
      await this.loadDir();
      this.lastMessage = `已删除 ${row.name}`;
      return true;
    } catch (raw) {
      const err = raw as BusinessError;
      this.lastMessage = `删除失败：${err.message}`;
      return false;
    }
  }

  /** 当前分组名 */
  activeLabel(): string {
    for (let i = 0; i < this.groups.length; i++) {
      if (this.groups[i].key === this.activeKey) {
        return this.groups[i].label;
      }
    }
    return '文件';
  }
}
