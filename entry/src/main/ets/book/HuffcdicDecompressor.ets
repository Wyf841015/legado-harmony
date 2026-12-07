/**
 * MOBI HUFF/CDIC 解压器（移植自 legado HuffcdicDecompressor.kt + CDICData.kt）。
 *
 * 关键点：Kotlin 用 64 位有符号 Long 做 mincode/maxcode 的比较
 * （`mincode shl (32 - i)` 可达 2^63），JS number 只有 53 位精度，
 * 这里全程用 BigInt 模拟 Long，避免码表比较错位。
 *
 * 用法：new HuffcdicDecompressor(huffRecord, cdicRecords).decompress(data)
 *   - huffRecord：PDB 第 mobiHeader.huffcdic 条记录（"HUFF" 开头）
 *   - cdicRecords：接下来的 numHuffcdic-1 条记录（"CDIC" 开头）
 */

interface CDICEntry {
  data: Uint8Array;
  decompressed: boolean;
}

const M32: bigint = 0xffffffffn; // (1<<32)-1

export class HuffcdicDecompressor {
  private table1: number[] = [];
  private mincodeTable: bigint[] = new Array<bigint>(33).fill(0n);
  private maxcodeTable: bigint[] = new Array<bigint>(33).fill(0n);
  private dictionary: CDICEntry[] = [];

  constructor(huff: Uint8Array, cdicRecords: Uint8Array[]) {
    this.init(huff, cdicRecords);
  }

  private init(huff: Uint8Array, cdicRecords: Uint8Array[]): void {
    if (HuffcdicDecompressor.ascii(huff, 0, 4) !== 'HUFF') {
      throw new Error('Invalid HUFF record');
    }
    const offset1: number = HuffcdicDecompressor.readU32(huff, 8);
    const offset2: number = HuffcdicDecompressor.readU32(huff, 12);

    // table1：256 个 32 位整数
    this.table1 = [];
    for (let i = 0; i < 256; i++) {
      this.table1.push(HuffcdicDecompressor.readU32(huff, offset1 + i * 4));
    }

    // mincode/maxcode 表：i=1..32，mincode shl (32-i) 用 BigInt
    for (let i = 1; i <= 32; i++) {
      const mincode: bigint = BigInt(HuffcdicDecompressor.readU32(huff, offset2 + (i - 1) * 8));
      const maxcode: bigint = BigInt(HuffcdicDecompressor.readU32(huff, offset2 + (i - 1) * 8 + 4));
      this.mincodeTable[i] = mincode << BigInt(32 - i);
      this.maxcodeTable[i] = ((maxcode + 1n) << BigInt(32 - i)) - 1n;
    }

    // CDIC 字典：每条记录一批 entry
    for (let r = 0; r < cdicRecords.length; r++) {
      const record: Uint8Array = cdicRecords[r];
      if (HuffcdicDecompressor.ascii(record, 0, 4) !== 'CDIC') {
        throw new Error('Invalid CDIC record');
      }
      const length: number = HuffcdicDecompressor.readU32(record, 4);
      const numEntries: number = HuffcdicDecompressor.readU32(record, 8);
      const codeLength: number = HuffcdicDecompressor.readU32(record, 12);
      const n: number = Math.min(1 << codeLength, numEntries - this.dictionary.length);

      for (let j = 0; j < n; j++) {
        const offset: number = HuffcdicDecompressor.readU16(record, length + j * 2);
        const x: number = HuffcdicDecompressor.readU16(record, offset);
        const len: number = x & 0x7fff;
        const decompressed: boolean = (x & 0x8000) !== 0;
        const data: Uint8Array = record.slice(offset + 2, offset + 2 + len);
        this.dictionary.push({ data: data, decompressed: decompressed });
      }
    }
  }

  decompress(data: Uint8Array): Uint8Array {
    const out: number[] = [];
    let bitsleft: number = data.length * 8;  // Kotlin: var bitsleft = data.size * 8
    let pos = 0;
    let x: bigint = HuffcdicDecompressor.readUIntX(data, pos, 8);
    let bitcount = 32;

    while (true) {
      if (bitcount <= 0) {
        pos += 4;
        x = HuffcdicDecompressor.readUIntX(data, pos, 8);
        bitcount += 32;
      }
      // code = (x shr bitcount) & 0xffffffff  —— 模拟 Java Long 的 shr（算术右移，但 & M32 取低 32 位）
      const code: bigint = (x >> BigInt(bitcount)) & M32;
      const t1: number = this.table1[Number(code >> 24n)];

      let codelen: number = t1 & 0x1f;
      let maxcode: bigint = ((BigInt(t1 >>> 8) + 1n) << BigInt(32 - codelen)) - 1n;

      if ((t1 & 0x80) === 0) {
        while (code < this.mincodeTable[codelen]) {
          codelen++;
        }
        maxcode = this.maxcodeTable[codelen];
      }

      bitcount -= codelen;
      bitsleft -= codelen;
      if (bitsleft < 0) {
        break;
      }

      const index: number = Number((maxcode - code) >> BigInt(32 - codelen));
      const entry: CDICEntry | undefined = this.dictionary[index];
      if (entry === undefined) {
        break;
      }
      if (!entry.decompressed) {
        entry.data = this.decompress(entry.data);
        entry.decompressed = true;
      }
      for (let k = 0; k < entry.data.length; k++) {
        out.push(entry.data[k]);
      }
    }

    return new Uint8Array(out);
  }

  /** 读最多 maxlen 字节组成无符号整数（BigInt 版，避免 64 位溢出） */
  private static readUIntX(bytes: Uint8Array, offset: number, maxlen: number): bigint {
    let value = 0n;
    let i = maxlen;
    let bytesLeft = bytes.length - offset;
    let p = offset;
    while (i-- > 0 && bytesLeft-- > 0 && p < bytes.length) {
      value = value | (BigInt(bytes[p]) << BigInt(i * 8));
      p++;
    }
    return value;
  }

  private static ascii(bytes: Uint8Array, offset: number, len: number): string {
    let s = '';
    for (let i = 0; i < len; i++) {
      s += String.fromCharCode(bytes[offset + i]);
    }
    return s;
  }

  private static readU16(bytes: Uint8Array, offset: number): number {
    return (bytes[offset] << 8) | bytes[offset + 1];
  }

  private static readU32(bytes: Uint8Array, offset: number): number {
    return ((bytes[offset] << 24) | (bytes[offset + 1] << 16) |
      (bytes[offset + 2] << 8) | bytes[offset + 3]) >>> 0;
  }
}
