/**
 * 宽松 JSON 解析（对齐 legado 里 GSON 的非严格模式）。
 *
 * 为什么需要它：真实书源的手写 JSON 选项大量不规范，
 * 实测某 3907 源合集里 1142 个 URL 选项段有 **190 个**不是严格 JSON，
 * 典型是**单引号键 + 内含双引号的 body**：
 *
 *   { 'method': 'POST', 'body': '{"keyword":"{{key}}","page_size":10}' }
 *
 * 这种写法 `repairJson` 的「整体换引号」修不了（一换就把 body 里的双引号毁掉），
 * 而 legado 用 GSON 宽松模式（JsonReader.setLenient）是能解析的 ——
 * 解析不出来我们就丢掉整个选项，method/charset/body/headers 全没了，
 * 于是 POST 变 GET，搜索直接失效。
 *
 * 支持：单/双引号字符串（含 \\ 转义）、无引号键、无引号裸值、
 *      数字/true/false/null、嵌套对象与数组、尾逗号。
 * 不支持也不会尝试：注释、多文档、`{{key}}` 这类未加引号的模板值
 * （它里面含 `{`/`{{`，GSON 同样解析不了，属于书源自身错误）。
 */
export class LenientJson {
  private static pos: number = 0;
  private static text: string = '';

  /** 解析入口：失败返回 null（不抛） */
  static parse(src: string): ESObject | null {
    LenientJson.text = src;
    LenientJson.pos = 0;
    try {
      LenientJson.skipSpace();
      const value: ESObject = LenientJson.parseValue();
      LenientJson.skipSpace();
      return value;
    } catch (e) {
      return null;
    }
  }

  /** 解析成对象；不是对象返回 null */
  static parseObject(src: string): Record<string, ESObject> | null {
    const value: ESObject | null = LenientJson.parse(src);
    if (value === null || value === undefined) {
      return null;
    }
    if (typeof value !== 'object' || Array.isArray(value)) {
      return null;
    }
    return value as Record<string, ESObject>;
  }

  private static skipSpace(): void {
    while (LenientJson.pos < LenientJson.text.length) {
      const c: string = LenientJson.text.charAt(LenientJson.pos);
      if (c === ' ' || c === '\t' || c === '\n' || c === '\r') {
        LenientJson.pos++;
      } else {
        break;
      }
    }
  }

  private static peek(): string {
    return LenientJson.pos < LenientJson.text.length
      ? LenientJson.text.charAt(LenientJson.pos) : '';
  }

  private static parseValue(): ESObject {
    LenientJson.skipSpace();
    const c: string = LenientJson.peek();
    if (c === '') {
      throw new Error('eof');
    }
    if (c === '{') {
      return LenientJson.parseObjectBody();
    }
    if (c === '[') {
      return LenientJson.parseArrayBody();
    }
    if (c === '"' || c === '\'') {
      return LenientJson.parseQuoted(c);
    }
    return LenientJson.parseBare();
  }

  private static parseObjectBody(): Record<string, ESObject> {
    const out: Record<string, ESObject> = {};
    LenientJson.pos++;  // '{'
    while (true) {
      LenientJson.skipSpace();
      let c: string = LenientJson.peek();
      if (c === '}') {
        LenientJson.pos++;
        return out;
      }
      if (c === ',') {  // 尾逗号 / 多余逗号
        LenientJson.pos++;
        continue;
      }
      // key：引号或裸串
      let key: string = '';
      if (c === '"' || c === '\'') {
        key = LenientJson.parseQuoted(c);
      } else {
        let buf: string = '';
        while (LenientJson.pos < LenientJson.text.length) {
          const ch: string = LenientJson.text.charAt(LenientJson.pos);
          if (ch === ':' || ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r') {
            break;
          }
          buf += ch;
          LenientJson.pos++;
        }
        key = buf;
      }
      LenientJson.skipSpace();
      if (LenientJson.peek() !== ':') {
        throw new Error('expected :');
      }
      LenientJson.pos++;
      const value: ESObject = LenientJson.parseValue();
      out[key] = value;
      LenientJson.skipSpace();
      c = LenientJson.peek();
      if (c === ',') {
        LenientJson.pos++;
        continue;
      }
      if (c === '}') {
        LenientJson.pos++;
        return out;
      }
      if (c === '') {
        throw new Error('eof in object');
      }
      // 其它字符：跳过继续（容忍少量脏字符）
      LenientJson.pos++;
    }
  }

  private static parseArrayBody(): ESObject[] {
    const out: ESObject[] = [];
    LenientJson.pos++;  // '['
    while (true) {
      LenientJson.skipSpace();
      const c: string = LenientJson.peek();
      if (c === ']') {
        LenientJson.pos++;
        return out;
      }
      if (c === ',') {
        LenientJson.pos++;
        continue;
      }
      if (c === '') {
        throw new Error('eof in array');
      }
      out.push(LenientJson.parseValue());
      LenientJson.skipSpace();
      const d: string = LenientJson.peek();
      if (d === ',') {
        LenientJson.pos++;
        continue;
      }
      if (d === ']') {
        LenientJson.pos++;
        return out;
      }
    }
  }

  private static parseQuoted(quote: string): string {
    let out: string = '';
    LenientJson.pos++;  // 开引号
    while (LenientJson.pos < LenientJson.text.length) {
      const c: string = LenientJson.text.charAt(LenientJson.pos);
      if (c === '\\') {
        const next: string = LenientJson.pos + 1 < LenientJson.text.length
          ? LenientJson.text.charAt(LenientJson.pos + 1) : '';
        if (next === 'n') {
          out += '\n';
        } else if (next === 't') {
          out += '\t';
        } else if (next === 'r') {
          out += '\r';
        } else if (next === 'u') {
          const hex: string = LenientJson.text.substring(LenientJson.pos + 2, LenientJson.pos + 6);
          const code: number = Number.parseInt(hex, 16);
          if (!Number.isNaN(code)) {
            out += String.fromCharCode(code);
            LenientJson.pos += 6;
            continue;
          }
          out += 'u';
        } else {
          out += next;
        }
        LenientJson.pos += 2;
        continue;
      }
      if (c === quote) {
        LenientJson.pos++;
        return out;
      }
      out += c;
      LenientJson.pos++;
    }
    throw new Error('unterminated string');
  }

  /** 裸值：到 , } ] 或空白为止；识别数字 / true / false / null，其余当字符串 */
  private static parseBare(): ESObject {
    let buf: string = '';
    while (LenientJson.pos < LenientJson.text.length) {
      const c: string = LenientJson.text.charAt(LenientJson.pos);
      if (c === ',' || c === '}' || c === ']' || c === '\n' || c === '\r'
        || c === ' ' || c === '\t') {
        break;
      }
      buf += c;
      LenientJson.pos++;
    }
    if (buf.length === 0) {
      throw new Error('empty bare value');
    }
    if (buf === 'true') {
      return true;
    }
    if (buf === 'false') {
      return false;
    }
    if (buf === 'null') {
      return null;
    }
    const num: number = Number(buf);
    if (!Number.isNaN(num) && buf.trim().length === buf.length) {
      return num;
    }
    return buf;
  }
}
