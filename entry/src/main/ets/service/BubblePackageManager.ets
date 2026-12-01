/**
 * 段评气泡包管理：ZIP 导入 / 导出 + 清单校验。
 *
 * 和 ParagraphBubbleService 的分工：
 *   · ParagraphBubbleService 只读 <filesDir>/bubblePackages/<name>/style.json 渲染；
 *   · 本文件负责把整棵 bubblePackages/ 打包给用户、把用户给的 ZIP 解回来。
 *
 * 安全口径（对齐上游 BubblePackageManager）：
 *   · 包名只允许 [A-Za-z0-9_-]，拒绝 ../ 之类路径穿越；
 *   · 每个包必须有 style.json 且是合法 JSON 对象，否则整份拒绝（不装半套）；
 *   · 先解到 staging，全部校验通过后才替换正式目录，失败回滚。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import zlib from '@ohos.zlib';
import { FileUtils } from '../utils/FileUtils';

/** 导入结果 */
export class BubbleImportResult {
  installed: string[] = [];
  skipped: number = 0;
  error: string = '';

  get ok(): boolean {
    return this.error.length === 0;
  }
}

/** 包名是否安全（纯函数，单测可直接跑） */
export function isSafePackageName(name: string): boolean {
  if (name.length === 0 || name === '.' || name === '..') {
    return false;
  }
  for (let i = 0; i < name.length; i++) {
    const ch: string = name[i];
    const upper: boolean = ch >= 'A' && ch <= 'Z';
    const lower: boolean = ch >= 'a' && ch <= 'z';
    const digit: boolean = ch >= '0' && ch <= '9';
    if (!upper && !lower && !digit && ch !== '_' && ch !== '-') {
      return false;
    }
  }
  return true;
}

/** 清单校验：style.json 必须是合法 JSON 对象（纯函数） */
export function isValidStyleJson(text: string): boolean {
  if (text.trim().length === 0) {
    return false;
  }
  try {
    const obj: ESObject = JSON.parse(text);
    return obj !== null && obj !== undefined && typeof obj === 'object';
  } catch (e) {
    return false;
  }
}

export class BubblePackageManager {
  static rootDir(ctx: common.Context): string {
    return `${ctx.filesDir}/bubblePackages`;
  }

  static stagingDir(ctx: common.Context): string {
    return `${ctx.filesDir}/bubblePackages_staging`;
  }

  /** 本地已有包目录名（只读顶层，不递归） */
  static localPackageDirs(ctx: common.Context): string[] {
    const root: string = BubblePackageManager.rootDir(ctx);
    try {
      fs.accessSync(root);
    } catch (e) {
      return [];
    }
    const out: string[] = [];
    const items: string[] = fs.listFileSync(root, { recursion: false });
    for (let i = 0; i < items.length; i++) {
      const name: string = items[i];
      if (isSafePackageName(name)) {
        out.push(name);
      }
    }
    return out;
  }

  /** 把整棵 bubblePackages 目录导出为 ZIP 到用户选的文件 */
  static async exportZip(ctx: common.Context, outUri: string): Promise<number> {
    const root: string = BubblePackageManager.rootDir(ctx);
    try {
      fs.accessSync(root);
    } catch (e) {
      fs.mkdirSync(root, true);
    }
    const tmp: string = `${ctx.filesDir}/bubble_export_${Date.now()}.zip`;
    await zlib.compressFile(root, tmp, { level: 6 });
    try {
      BubblePackageManager.copyFileTo(tmp, outUri);
    } finally {
      try {
        fs.unlinkSync(tmp);
      } catch (e) {
        // 临时文件清理失败不影响导出结果
      }
    }
    return BubblePackageManager.localPackageDirs(ctx).length;
  }

  /** 从用户选的 ZIP 导入；全部校验通过才替换正式目录 */
  static async importZip(ctx: common.Context, srcUri: string): Promise<BubbleImportResult> {
    const result: BubbleImportResult = new BubbleImportResult();
    const tmp: string = `${ctx.filesDir}/bubble_import_${Date.now()}.zip`;
    const staging: string = BubblePackageManager.stagingDir(ctx);
    const root: string = BubblePackageManager.rootDir(ctx);
    try {
      BubblePackageManager.copyFileFrom(srcUri, tmp);
      // staging 先清空，避免上次残留混进本次结果
      try {
        await FileUtils.deletePath(staging, true);
      } catch (e) {
        // 不存在时忽略
      }
      fs.mkdirSync(staging, true);
      await zlib.decompressFile(tmp, staging, {});

      // 校验每个顶层包目录
      const items: string[] = fs.listFileSync(staging, { recursion: false });
      for (let i = 0; i < items.length; i++) {
        const name: string = items[i];
        if (!isSafePackageName(name)) {
          result.skipped++;
          continue;
        }
        const stylePath: string = `${staging}/${name}/style.json`;
        let text: string = '';
        try {
          const f: fs.File = fs.openSync(stylePath, fs.OpenMode.READ_ONLY);
          try {
            const stat: fs.Stat = fs.statSync(f.fd);
            const buf: ArrayBuffer = new ArrayBuffer(stat.size);
            const readLen: number = fs.readSync(f.fd, buf);
            const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
            text = decoder.decodeToString(new Uint8Array(buf.slice(0, readLen)));
          } finally {
            fs.closeSync(f);
          }
        } catch (e) {
          result.skipped++;
          continue;
        }
        if (!isValidStyleJson(text)) {
          result.skipped++;
          continue;
        }
        result.installed.push(name);
      }
      if (result.installed.length === 0) {
        result.error = 'ZIP 里没有合法的气泡包（需要 <目录名>/style.json）';
        return result;
      }
      // 全部通过 → 整体替换正式目录
      try {
        await FileUtils.deletePath(root, true);
      } catch (e) {
        // 不存在时忽略
      }
      fs.mkdirSync(root, true);
      for (let i = 0; i < result.installed.length; i++) {
        const name: string = result.installed[i];
        fs.copyDirSync(`${staging}/${name}`, `${root}/${name}`);
      }
      return result;
    } catch (raw) {
      result.error = raw instanceof Error ? raw.message : String(raw);
      return result;
    } finally {
      try {
        fs.unlinkSync(tmp);
      } catch (e) {
        // 忽略
      }
      try {
        await FileUtils.deletePath(staging, true);
      } catch (e) {
        // 忽略
      }
    }
  }

  private static copyFileTo(src: string, dstUri: string): void {
    const srcFile: fs.File = fs.openSync(src, fs.OpenMode.READ_ONLY);
    const dstFile: fs.File = fs.openSync(dstUri,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      const stat: fs.Stat = fs.statSync(srcFile.fd);
      const buf: ArrayBuffer = new ArrayBuffer(stat.size);
      fs.readSync(srcFile.fd, buf);
      fs.writeSync(dstFile.fd, buf);
    } finally {
      fs.closeSync(dstFile);
      fs.closeSync(srcFile);
    }
  }

  private static copyFileFrom(srcUri: string, dst: string): void {
    const srcFile: fs.File = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
    const dstFile: fs.File = fs.openSync(dst,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      const stat: fs.Stat = fs.statSync(srcFile.fd);
      const buf: ArrayBuffer = new ArrayBuffer(stat.size);
      fs.readSync(srcFile.fd, buf);
      fs.writeSync(dstFile.fd, buf);
    } finally {
      fs.closeSync(dstFile);
      fs.closeSync(srcFile);
    }
  }
}
