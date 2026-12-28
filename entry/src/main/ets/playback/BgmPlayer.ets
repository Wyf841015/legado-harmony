/**
 * 朗读背景音乐（BGM）播放与音频导入。
 *
 * 设计要点：
 *   · 独立 AVPlayer 音轨，与 TTS 的 AvPlayerSink 互不干扰（两者各自 release）；
 *   · BGM 是「锦上添花」，任何一步失败都静默降级，绝不阻断朗读；
 *   · 只播放应用私有目录下的副本路径（BgmTrack.path），不直接持有用户 picker 的
 *     file:// uri —— 部分 ROM 上 uri 权限不可持久化，原文件被移走也会让播放失败；
 *   · 循环播放由 AVPlayer.loop = true 承担，不需要 repeat 定时器。
 *
 * 与设置页的关系：
 *   · VoiceSettingsPage 调 pickBgmUris / importBgmTracks 导入音频并写 bgm_tracks；
 *   · ReadAloudPage 在朗读播放/暂停/停止时调 BgmPlayer.shared().applyFromPrefs(...)
 *     同步「朗读背景音乐池 + 音量」两项偏好。
 */
import media from '@ohos.multimedia.media';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { picker } from '@kit.CoreFileKit';
import { BgmTrack } from '../core/BgmPoolEntities';
import { BgmPoolDao } from '../data/dao/VoiceDao';
import { DbProvider } from '../data/db/DbProvider';
import {
  AppPrefs, PREF_READ_ALOUD_BGM_POOL, PREF_READ_ALOUD_BGM_VOLUME,
  DEFAULT_READ_ALOUD_BGM_VOLUME
} from '../utils/AppPrefs';

/** BGM 音频副本目录（相对 filesDir） */
export const BGM_DIR: string = 'bgm';
/** 支持的音频后缀 */
export const BGM_AUDIO_SUFFIXES: string[] = ['.mp3', '.wav', '.m4a', '.aac', '.ogg', '.flac'];

/** 打开文件选择器，让用户挑本地音频 */
export async function pickBgmUris(ctx: common.Context): Promise<string[]> {
  const options = new picker.DocumentSelectOptions();
  options.maxSelectNumber = 10;
  options.fileSuffixFilters = ['背景音乐 (.mp3,.wav,.m4a,.aac,.ogg,.flac)|.mp3,.wav,.m4a,.aac,.ogg,.flac'];
  const view = new picker.DocumentViewPicker(ctx as common.UIAbilityContext);
  return await view.select(options);
}

/** 从 uri 取显示名（去掉后缀给 UI 更干净，path 仍保留原名） */
function nameOfUri(uri: string): string {
  const clean: string = uri.split('?')[0];
  const slash: number = clean.lastIndexOf('/');
  return slash >= 0 ? clean.substring(slash + 1) : clean;
}

/** 后缀是否在白名单 */
export function isSupportedBgmName(name: string): boolean {
  const lower: string = name.toLowerCase();
  for (let i = 0; i < BGM_AUDIO_SUFFIXES.length; i++) {
    if (lower.endsWith(BGM_AUDIO_SUFFIXES[i])) {
      return true;
    }
  }
  return false;
}

/** 读一段 fd 到末尾（用于把 picker uri 的音频复制到应用私有目录） */
async function copyUriToDir(uri: string, destPath: string): Promise<number> {
  const src: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  const dst: fs.File = fs.openSync(destPath, fs.OpenMode.CREATE | fileModeTruncate());
  const buf: ArrayBuffer = new ArrayBuffer(64 * 1024);
  let total: number = 0;
  try {
    while (true) {
      const n: number = fs.readSync(src.fd, buf);
      if (n <= 0) {
        break;
      }
      fs.writeSync(dst.fd, buf, { offset: total, length: n });
      total += n;
    }
  } finally {
    fs.closeSync(src.fd);
    fs.closeSync(dst.fd);
  }
  return total;
}

function fileModeTruncate(): number {
  return fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY;
}

/** 用 AVPlayer 探测本地音频时长（毫秒）；探测失败返回 0 */
export async function probeAudioDurationMs(path: string): Promise<number> {
  let player: media.AVPlayer | null = null;
  let fd: number = -1;
  try {
    const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
    fd = file.fd;
    player = await media.createAVPlayer();
    const descriptor: media.AVFileDescriptor = {
      fd: fd,
      offset: 0,
      length: fs.statSync(path).size
    };
    const duration: number = await new Promise<number>((resolve: (v: number) => void,
      reject: (e: Object) => void): void => {
      if (player === null) {
        reject(new Error('no player'));
        return;
      }
      const timer: number = setTimeout((): void => {
        resolve(0);
      }, 3000);
      player.on('stateChange', (state: media.AVPlayerState): void => {
        if (state === 'prepared') {
          clearTimeout(timer);
          resolve(player === null ? 0 : player.duration);
        } else if (state === 'released') {
          clearTimeout(timer);
          resolve(0);
        }
      });
      player.on('error', (err: BusinessError): void => {
        clearTimeout(timer);
        resolve(0);
      });
      player.fdSrc = descriptor;
      player.prepare();
    });
    return duration > 0 ? duration : 0;
  } catch (e) {
    return 0;
  } finally {
    if (player !== null) {
      try {
        player.release();
      } catch (raw) {
        // 忽略释放失败
      }
    }
    if (fd >= 0) {
      try {
        fs.closeSync(fd);
      } catch (raw) {
        // 忽略关闭失败
      }
    }
  }
}

/**
 * 把选中的音频复制到 ${filesDir}/bgm，生成 BgmTrack 实体（未落库）。
 * 复制失败的项跳过，不抛给页面。
 */
export async function importBgmTracks(ctx: common.Context, uris: string[]): Promise<BgmTrack[]> {
  const dir: string = `${(ctx as common.UIAbilityContext).filesDir}/${BGM_DIR}`;
  try {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  } catch (e) {
      try {
        fs.mkdirSync(dir, true);
      } catch (raw) {
        return [];
      }
    }
  const out: BgmTrack[] = [];
  const now: number = Date.now();
  for (let i = 0; i < uris.length; i++) {
    const rawName: string = nameOfUri(uris[i]);
    if (!isSupportedBgmName(rawName)) {
      continue;
    }
    const id: string = `bt_${now}_${i}`;
    const safeName: string = rawName.replace(/[^a-zA-Z0-9._\-\u4e00-\u9fa5]/g, '_');
    const path: string = `${dir}/${id}_${safeName}`;
    try {
      const size: number = await copyUriToDir(uris[i], path);
      if (size <= 0) {
        continue;
      }
      const t = new BgmTrack();
      t.id = id;
      t.name = rawName.substring(0, rawName.lastIndexOf('.'));
      t.path = path;
      t.durationMs = await probeAudioDurationMs(path);
      t.sizeBytes = size;
      t.order = out.length;
      t.enabled = true;
      t.volume = 1;
      t.createdAt = now;
      t.updatedAt = now;
      out.push(t);
    } catch (e) {
      // 单个文件失败不影响其它文件
    }
  }
  return out;
}

/** 朗读 BGM 播放器单例（避免朗读页重建时多个音轨同时出声） */
export class BgmPlayer {
  private static instance: BgmPlayer | null = null;

  private player: media.AVPlayer | null = null;
  private fd: number = -1;
  private volume: number = DEFAULT_READ_ALOUD_BGM_VOLUME;
  private currentPath: string = '';
  private currentTrackVolume: number = 1;
  /** 用户暂停朗读时保留当前曲目，resume 时续播 */
  private paused: boolean = false;
  /** 当前池的全部可用曲目（多曲目按顺序轮播） */
  private playlist: BgmTrack[] = [];
  private playlistIndex: number = 0;

  static shared(): BgmPlayer {
    if (BgmPlayer.instance === null) {
      BgmPlayer.instance = new BgmPlayer();
    }
    return BgmPlayer.instance;
  }

  /** 从偏好设置同步：读「活跃 BGM 池 + 音量」，按朗读状态起播 / 暂停 / 停止 */
  async applyFromPrefs(ctx: common.Context, state: string): Promise<void> {
    if (state === 'stopped' || state === 'idle') {
      this.stop();
      return;
    }
    try {
      const poolId: string = await AppPrefs.getString(ctx, PREF_READ_ALOUD_BGM_POOL, '');
      const volume: number = await AppPrefs.getNumber(ctx, PREF_READ_ALOUD_BGM_VOLUME,
        DEFAULT_READ_ALOUD_BGM_VOLUME);
      this.volume = Math.min(1, Math.max(0, volume));
      if (poolId.length === 0) {
        this.stop();
        return;
      }
      const store = await DbProvider.awaitStore();
      const tracks: BgmTrack[] = await new BgmPoolDao(store).tracksOf(poolId);
      const usable: BgmTrack[] = [];
      for (let i = 0; i < tracks.length; i++) {
        if (tracks[i].enabled && tracks[i].path.length > 0) {
          usable.push(tracks[i]);
        }
      }
      if (usable.length === 0) {
        this.stop();
        return;
      }
      if (state === 'paused') {
        this.pause();
        return;
      }
      await this.start(usable, this.volume);
    } catch (e) {
      this.stop();
    }
  }

  /** 起播/续播（暂停中且当前曲目仍在本次播放列表里则直接 resume） */
  async start(tracks: BgmTrack[], volume: number): Promise<void> {
    const usable: BgmTrack[] = [];
    for (let i = 0; i < tracks.length; i++) {
      if (tracks[i].path.length > 0) {
        usable.push(tracks[i]);
      }
    }
    if (usable.length === 0) {
      this.stop();
      return;
    }
    this.volume = Math.min(1, Math.max(0, volume));
    if (this.paused && this.player !== null && this.currentPath.length > 0) {
      let stillInList: boolean = false;
      for (let i = 0; i < usable.length; i++) {
        if (usable[i].path === this.currentPath) {
          stillInList = true;
          break;
        }
      }
      if (stillInList) {
        this.paused = false;
        try {
          this.player.setVolume(this.volume * this.currentTrackVolume);
          this.player.play();
        } catch (e) {
          this.stop();
        }
        return;
      }
    }
    this.playlist = usable;
    this.playlistIndex = 0;
    await this.playTrackAt(0);
  }

  /** 释放当前 AVPlayer/fd（不清 playlist，供切歌和 stop 共用） */
  private releasePlayer(): void {
    const player: media.AVPlayer | null = this.player;
    const fd: number = this.fd;
    this.player = null;
    this.fd = -1;
    if (player !== null) {
      try {
        player.stop();
      } catch (e) {
        // 已经 completed 的播放器 stop 会抛，忽略
      }
      try {
        player.release();
      } catch (e) {
        // 忽略
      }
    }
    if (fd >= 0) {
      try {
        fs.closeSync(fd);
      } catch (e) {
        // 忽略
      }
    }
  }

  /** 播 playlist[index]；多曲目时播完自动切下一首（循环整个列表） */
  private async playTrackAt(index: number): Promise<void> {
    if (index < 0 || index >= this.playlist.length) {
      return;
    }
    const chosen: BgmTrack = this.playlist[index];
    if (chosen.path.length === 0) {
      return;
    }
    this.releasePlayer();
    this.playlistIndex = index;
    this.currentPath = chosen.path;
    this.currentTrackVolume = chosen.volume > 0 ? Math.min(1, chosen.volume) : 1;
    let player: media.AVPlayer | null = null;
    let fd: number = -1;
    try {
      const file: fs.File = fs.openSync(chosen.path, fs.OpenMode.READ_ONLY);
      fd = file.fd;
      player = await media.createAVPlayer();
      player.loop = this.playlist.length <= 1;
      const thisPlayer: media.AVPlayer = player;
      player.on('error', (): void => {
        if (this.player === thisPlayer) {
          this.stop();
        }
      });
      player.on('stateChange', (state: media.AVPlayerState): void => {
        if (state === 'completed' && this.player === thisPlayer && this.playlist.length > 1) {
          const next: number = (this.playlistIndex + 1) % this.playlist.length;
          this.playTrackAt(next).catch((): void => {
            this.stop();
          });
        }
      });
      const descriptor: media.AVFileDescriptor = {
        fd: fd,
        offset: 0,
        length: fs.statSync(chosen.path).size
      };
      await new Promise<void>((resolve: () => void, reject: (e: Object) => void): void => {
        if (player === null) {
          reject(new Error('no player'));
          return;
        }
        const timer: number = setTimeout((): void => {
          resolve();
        }, 6000);
        player.on('stateChange', (state: media.AVPlayerState): void => {
          if (state === 'prepared') {
            clearTimeout(timer);
            try {
              player?.setVolume(this.volume * this.currentTrackVolume);
            } catch (raw) {
              // 不支持设音量不算失败，保持默认音量继续播
            }
            player?.play();
            resolve();
          }
        });
        player.fdSrc = descriptor;
        player.prepare();
      });
      this.player = player;
      this.fd = fd;
      this.paused = false;
    } catch (e) {
      if (player !== null) {
        try {
          player.release();
        } catch (raw) {
          // 忽略
        }
      }
      if (fd >= 0) {
        try {
          fs.closeSync(fd);
        } catch (raw) {
          // 忽略
        }
      }
      this.player = null;
      this.fd = -1;
      this.currentPath = '';
      this.currentTrackVolume = 1;
      this.paused = false;
    }
  }

  /** 暂停 BGM（保留播放器与 fd） */
  pause(): void {
    if (this.player === null || this.paused) {
      return;
    }
    try {
      this.player.pause();
      this.paused = true;
    } catch (e) {
      this.stop();
    }
  }

  /** 停止并释放播放器与 fd */
  stop(): void {
    this.playlist = [];
    this.playlistIndex = 0;
    this.releasePlayer();
    this.currentPath = '';
    this.currentTrackVolume = 1;
    this.paused = false;
  }
}
