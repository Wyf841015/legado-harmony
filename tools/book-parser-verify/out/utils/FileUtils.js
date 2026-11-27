
const fs = require('fs');
class FileUtils {
  static async getLength(p) {
    try { return fs.statSync(p).size; } catch (e) { return 0; }
  }
  static async readHead(p, maxBytes) {
    const fd = fs.openSync(p, 'r');
    try {
      const buf = Buffer.alloc(Math.min(maxBytes, fs.statSync(p).size));
      const n = fs.readSync(fd, buf, 0, buf.length, 0);
      return new Uint8Array(buf.subarray(0, n));
    } finally { fs.closeSync(fd); }
  }
  static async readBytes(p) {
    try { return new Uint8Array(fs.readFileSync(p)); } catch (e) { return new Uint8Array(0); }
  }
  static async exist(p) { try { fs.accessSync(p); return true; } catch (e) { return false; } }
  static async isFile(p) { try { return fs.statSync(p).isFile(); } catch (e) { return false; } }
  static getName(p) { return String(p).split('/').pop(); }
  static getPath(root, subs) { return [root].concat(subs).join('/'); }
}
module.exports = { FileUtils };
