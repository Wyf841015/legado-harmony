/**
 * PCM → WAV 封装（纯函数，不 import 任何 @kit，可被 Node 转译后直接断言）。
 *
 * 为什么需要这一层：
 *   鸿蒙系统 TTS（@hms.ai.textToSpeech）通过 onData 回调吐的是**裸 PCM**，
 *   而本工程的播放链路（AvPlayerSink）把字节写成临时文件后交给 AVPlayer，
 *   AVPlayer 靠容器头识别格式 —— 裸 PCM 没有头，会被当成未知格式播不出来。
 *   加一个 44 字节的 RIFF/WAVE 头即可，不引入转码依赖。
 *
 * 采样参数：鸿蒙离线 TTS 的 PCM 输出为 16bit 单声道 24000Hz（实测口径）。
 * 若后续发现某机型不同，把采样率做成 SystemTtsEngine 的构造参数即可，
 * 本文件不假设调用方从哪来。
 */

/** WAV 头长度（标准 PCM，无扩展块） */
export const WAV_HEADER_BYTES: number = 44;

/** 鸿蒙系统 TTS 的默认 PCM 采样率 */
export const SYSTEM_TTS_SAMPLE_RATE: number = 24000;
/** 声道数（单声道） */
export const SYSTEM_TTS_CHANNELS: number = 1;
/** 位深 */
export const SYSTEM_TTS_BITS: number = 16;

function writeAscii(view: DataView, offset: number, text: string): void {
  for (let i: number = 0; i < text.length; i++) {
    view.setUint8(offset + i, text.charCodeAt(i) & 0xff);
  }
}

/**
 * 给 PCM 数据套一个 44 字节 WAV 头。
 *
 * @param pcm 裸 PCM 字节（小端 16bit）
 * @param sampleRate 采样率，默认 24000
 * @param channels 声道数，默认 1
 * @param bitsPerSample 位深，默认 16
 * @returns 带头的 WAV 字节；pcm 为空时返回空 ArrayBuffer（上层据此判失败）
 */
export function wavFromPcm(pcm: Uint8Array, sampleRate: number = SYSTEM_TTS_SAMPLE_RATE,
  channels: number = SYSTEM_TTS_CHANNELS, bitsPerSample: number = SYSTEM_TTS_BITS): ArrayBuffer {
  if (pcm === null || pcm === undefined || pcm.byteLength === 0) {
    return new ArrayBuffer(0);
  }
  const blockAlign: number = channels * bitsPerSample / 8;
  const byteRate: number = sampleRate * blockAlign;
  const dataSize: number = pcm.byteLength;
  const out: ArrayBuffer = new ArrayBuffer(WAV_HEADER_BYTES + dataSize);
  const view: DataView = new DataView(out);

  writeAscii(view, 0, 'RIFF');
  view.setUint32(4, 36 + dataSize, true);
  writeAscii(view, 8, 'WAVE');
  writeAscii(view, 12, 'fmt ');
  view.setUint32(16, 16, true);              // fmt 块长度
  view.setUint16(20, 1, true);               // PCM
  view.setUint16(22, channels, true);
  view.setUint32(24, sampleRate, true);
  view.setUint32(28, byteRate, true);
  view.setUint16(32, blockAlign, true);
  view.setUint16(34, bitsPerSample, true);
  writeAscii(view, 36, 'data');
  view.setUint32(40, dataSize, true);

  const bytes: Uint8Array = new Uint8Array(out);
  bytes.set(pcm, WAV_HEADER_BYTES);
  return out;
}

/**
 * 把多个 PCM 分片按顺序拼成一个 Uint8Array。
 * onData 是分片回调（每片几百毫秒），必须先收全再封 WAV，否则每片单独成文件会断句。
 */
export function concatChunks(chunks: Uint8Array[]): Uint8Array {
  let total: number = 0;
  for (let i: number = 0; i < chunks.length; i++) {
    total += chunks[i].byteLength;
  }
  const out: Uint8Array = new Uint8Array(total);
  let offset: number = 0;
  for (let i: number = 0; i < chunks.length; i++) {
    out.set(chunks[i], offset);
    offset += chunks[i].byteLength;
  }
  return out;
}
