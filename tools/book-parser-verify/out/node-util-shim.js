
class TextEncoder {
  encodeInto(text) {
    const buf = Buffer.from(String(text), 'utf8');
    return new Uint8Array(buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.length));
  }
}
class TextDecoder {
  constructor(charset) { this.charset = normalize(charset || 'utf-8'); }
  static create(charset) { return new TextDecoder(charset); }
  decodeToString(bytes) {
    const buf = Buffer.from(bytes.buffer ? bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length) : bytes);
    try {
      return new TextDecoderReal(this.charset).decode(buf);
    } catch (e) {
      return buf.toString('utf8');
    }
  }
  decodeWithStream(bytes) { return this.decodeToString(bytes); }
}
const TextDecoderReal = require('util').TextDecoder;
function normalize(name) {
  const n = String(name).trim().toLowerCase().replace(/[_-]/g, '');
  if (n === 'utf8' || n === 'utf-8') return 'utf-8';
  if (n === 'gbk' || n === 'gb2312' || n === 'gb18030') return 'gb18030';
  if (n === 'big5') return 'big5';
  if (n === 'utf16le' || n === 'unicode') return 'utf-16le';
  if (n === 'utf16be') return 'utf-16be';
  return 'utf-8';
}
module.exports = { util: { TextEncoder, TextDecoder } };
