"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.PdfParser = exports.PdfPageNode = exports.PdfTextExtractor = exports.PdfFontDecoder = exports.PdfSimpleEncoding = exports.PdfDocument = exports.PdfXrefEntry = exports.ZlibPdfInflater = exports.PdfFlate = exports.PdfLexer = exports.PdfValue = exports.PdfValueKind = exports.PdfParseResult = exports.PdfDocInfo = exports.PDF_MAX_STREAM_BYTES = exports.PDF_MAX_TREE_DEPTH = exports.PDF_COLUMN_JUMP_WARN = exports.PDF_MAX_FORM_DEPTH = exports.PDF_TJ_SPACE_THRESHOLD = exports.PDF_MAX_WARNINGS = exports.PDF_MIN_TEXT_CHARS = exports.PDF_DEFAULT_MAX_PAGES = exports.PDF_MAX_FILE_BYTES = exports.PDF_PAGE_RANGE_SEP = exports.PDF_PAGE_TITLE_SUFFIX = exports.PDF_PAGE_TITLE_PREFIX = void 0;
const BookChapter_1 = require("../core/BookChapter");
const _kit_BasicServicesKit_1 = require("@kit.BasicServicesKit");
const Codec_1 = require("../utils/Codec");
const FileUtils_1 = require("../utils/FileUtils");
const StringUtils_1 = require("../utils/StringUtils");
exports.PDF_PAGE_TITLE_PREFIX = '第 ';
exports.PDF_PAGE_TITLE_SUFFIX = ' 页';
exports.PDF_PAGE_RANGE_SEP = '-';
exports.PDF_MAX_FILE_BYTES = 256 * 1024 * 1024;
exports.PDF_DEFAULT_MAX_PAGES = 5000;
exports.PDF_MIN_TEXT_CHARS = 24;
exports.PDF_MAX_WARNINGS = 30;
exports.PDF_TJ_SPACE_THRESHOLD = -180;
exports.PDF_MAX_FORM_DEPTH = 4;
exports.PDF_COLUMN_JUMP_WARN = 20;
exports.PDF_MAX_TREE_DEPTH = 64;
exports.PDF_MAX_STREAM_BYTES = 128 * 1024 * 1024;
const INFLATE_INITIAL = 64 * 1024;
class PdfDocInfo {
    constructor() {
        this.title = '';
        this.author = '';
        this.subject = '';
        this.keywords = '';
        this.creator = '';
        this.producer = '';
        this.creationDate = '';
    }
}
exports.PdfDocInfo = PdfDocInfo;
class PdfParseResult {
    constructor() {
        this.chapters = [];
        this.pageTexts = [];
        this.pageCount = 0;
        this.textPageCount = 0;
        this.totalLength = 0;
        this.pdfVersion = '';
        this.info = new PdfDocInfo();
        this.encrypted = false;
        this.scanned = false;
        this.usedXrefStream = false;
        this.usedObjectStream = false;
        this.fontWarnings = [];
        this.warnings = [];
        this.error = '';
    }
}
exports.PdfParseResult = PdfParseResult;
var PdfValueKind;
(function (PdfValueKind) {
    PdfValueKind[PdfValueKind["NULL"] = 0] = "NULL";
    PdfValueKind[PdfValueKind["BOOLEAN"] = 1] = "BOOLEAN";
    PdfValueKind[PdfValueKind["NUMBER"] = 2] = "NUMBER";
    PdfValueKind[PdfValueKind["STRING"] = 3] = "STRING";
    PdfValueKind[PdfValueKind["NAME"] = 4] = "NAME";
    PdfValueKind[PdfValueKind["ARRAY"] = 5] = "ARRAY";
    PdfValueKind[PdfValueKind["DICT"] = 6] = "DICT";
    PdfValueKind[PdfValueKind["STREAM"] = 7] = "STREAM";
    PdfValueKind[PdfValueKind["REF"] = 8] = "REF";
    PdfValueKind[PdfValueKind["KEYWORD"] = 9] = "KEYWORD";
})(PdfValueKind = exports.PdfValueKind || (exports.PdfValueKind = {}));
class PdfValue {
    constructor(kind) {
        this.kind = PdfValueKind.NULL;
        this.numValue = 0;
        this.boolValue = false;
        this.textValue = '';
        this.bytesValue = new Uint8Array(0);
        this.items = [];
        this.dict = null;
        this.dataStart = 0;
        this.dataEnd = 0;
        this.refNum = 0;
        this.refGen = 0;
        this.kind = kind;
    }
    static ofNumber(value) {
        const v = new PdfValue(PdfValueKind.NUMBER);
        v.numValue = value;
        return v;
    }
    static ofName(name) {
        const v = new PdfValue(PdfValueKind.NAME);
        v.textValue = name;
        return v;
    }
    static ofRef(num, gen) {
        const v = new PdfValue(PdfValueKind.REF);
        v.refNum = num;
        v.refGen = gen;
        return v;
    }
    static ofString(bytes) {
        const v = new PdfValue(PdfValueKind.STRING);
        v.bytesValue = bytes;
        v.textValue = PdfValue.decodeTextBytes(bytes);
        return v;
    }
    static ofKeyword(word) {
        const v = new PdfValue(PdfValueKind.KEYWORD);
        v.textValue = word;
        return v;
    }
    static ofArray(items) {
        const v = new PdfValue(PdfValueKind.ARRAY);
        v.items = items;
        return v;
    }
    static ofDict(dict) {
        const v = new PdfValue(PdfValueKind.DICT);
        v.dict = dict;
        return v;
    }
    static ofStream(dict, start, end) {
        const v = new PdfValue(PdfValueKind.STREAM);
        v.dict = dict;
        v.dataStart = start;
        v.dataEnd = end;
        return v;
    }
    get(key) {
        if (this.dict === null) {
            return null;
        }
        const hit = this.dict.get(key);
        return hit === undefined ? null : hit;
    }
    has(key) {
        return this.dict !== null && this.dict.has(key);
    }
    isName(name) {
        return this.kind === PdfValueKind.NAME && this.textValue === name;
    }
    keyIsName(key, name) {
        const v = this.get(key);
        return v !== null && v.isName(name);
    }
    asNumber(fallback) {
        return this.kind === PdfValueKind.NUMBER ? this.numValue : fallback;
    }
    asText() {
        if (this.kind === PdfValueKind.STRING || this.kind === PdfValueKind.NAME
            || this.kind === PdfValueKind.KEYWORD) {
            return this.textValue;
        }
        return '';
    }
    static decodeTextBytes(bytes) {
        if (bytes.length >= 2 && (bytes[0] & 0xFF) === 0xFE && (bytes[1] & 0xFF) === 0xFF) {
            let out = '';
            for (let i = 2; i + 1 < bytes.length; i += 2) {
                out += String.fromCharCode(((bytes[i] & 0xFF) << 8) | (bytes[i + 1] & 0xFF));
            }
            return out;
        }
        let out = '';
        for (let i = 0; i < bytes.length; i++) {
            out += String.fromCharCode(bytes[i] & 0xFF);
        }
        return out;
    }
}
exports.PdfValue = PdfValue;
function isPdfWhitespace(code) {
    return code === 0x00 || code === 0x09 || code === 0x0A || code === 0x0C || code === 0x0D || code === 0x20;
}
function isPdfDelimiter(code) {
    return code === 0x28 || code === 0x29 || code === 0x3C || code === 0x3E || code === 0x5B
        || code === 0x5D || code === 0x7B || code === 0x7D || code === 0x2F || code === 0x25;
}
function hexValueOf(code) {
    if (code >= 48 && code <= 57) {
        return code - 48;
    }
    if (code >= 65 && code <= 70) {
        return code - 55;
    }
    if (code >= 97 && code <= 102) {
        return code - 87;
    }
    return -1;
}
class PdfLexer {
    constructor(data, pos) {
        this.pos = 0;
        this.depth = 0;
        this.data = data;
        this.pos = pos;
    }
    atEnd() {
        return this.pos >= this.data.length;
    }
    skipWhitespace() {
        while (this.pos < this.data.length) {
            const code = this.data[this.pos] & 0xFF;
            if (isPdfWhitespace(code)) {
                this.pos++;
                continue;
            }
            if (code === 0x25) {
                while (this.pos < this.data.length) {
                    const c = this.data[this.pos] & 0xFF;
                    this.pos++;
                    if (c === 0x0A || c === 0x0D) {
                        break;
                    }
                }
                continue;
            }
            break;
        }
    }
    peek() {
        return this.pos < this.data.length ? (this.data[this.pos] & 0xFF) : -1;
    }
    readValue() {
        if (this.depth > 64) {
            return new PdfValue(PdfValueKind.NULL);
        }
        this.skipWhitespace();
        if (this.pos >= this.data.length) {
            return new PdfValue(PdfValueKind.NULL);
        }
        const code = this.data[this.pos] & 0xFF;
        if (code === 0x2F) {
            return PdfValue.ofName(this.readName());
        }
        if (code === 0x28) {
            return PdfValue.ofString(this.readLiteralString());
        }
        if (code === 0x3C) {
            if (this.pos + 1 < this.data.length && (this.data[this.pos + 1] & 0xFF) === 0x3C) {
                return this.readDictOrStream();
            }
            return PdfValue.ofString(this.readHexString());
        }
        if (code === 0x5B) {
            return this.readArray();
        }
        if (code === 0x5D || code === 0x3E || code === 0x29) {
            this.pos++;
            return new PdfValue(PdfValueKind.NULL);
        }
        if (code === 0x7B || code === 0x7D) {
            this.pos++;
            return new PdfValue(PdfValueKind.NULL);
        }
        if ((code >= 48 && code <= 57) || code === 0x2B || code === 0x2D || code === 0x2E) {
            return this.readNumberOrRef();
        }
        const word = this.readKeyword();
        if (word === 'true') {
            const v = new PdfValue(PdfValueKind.BOOLEAN);
            v.boolValue = true;
            v.numValue = 1;
            return v;
        }
        if (word === 'false') {
            const v = new PdfValue(PdfValueKind.BOOLEAN);
            v.boolValue = false;
            return v;
        }
        if (word === 'null' || word.length === 0) {
            return new PdfValue(PdfValueKind.NULL);
        }
        return PdfValue.ofKeyword(word);
    }
    readName() {
        if (this.peek() === 0x2F) {
            this.pos++;
        }
        let out = '';
        while (this.pos < this.data.length) {
            const code = this.data[this.pos] & 0xFF;
            if (isPdfWhitespace(code) || isPdfDelimiter(code)) {
                break;
            }
            if (code === 0x23 && this.pos + 2 < this.data.length) {
                const hi = hexValueOf(this.data[this.pos + 1] & 0xFF);
                const lo = hexValueOf(this.data[this.pos + 2] & 0xFF);
                if (hi >= 0 && lo >= 0) {
                    out += String.fromCharCode((hi << 4) | lo);
                    this.pos += 3;
                    continue;
                }
            }
            out += String.fromCharCode(code);
            this.pos++;
        }
        return out;
    }
    readLiteralString() {
        if (this.peek() === 0x28) {
            this.pos++;
        }
        const out = [];
        let nest = 1;
        while (this.pos < this.data.length) {
            const code = this.data[this.pos] & 0xFF;
            this.pos++;
            if (code === 0x5C) {
                if (this.pos >= this.data.length) {
                    break;
                }
                const esc = this.data[this.pos] & 0xFF;
                this.pos++;
                if (esc === 0x6E) {
                    out.push(0x0A);
                }
                else if (esc === 0x72) {
                    out.push(0x0D);
                }
                else if (esc === 0x74) {
                    out.push(0x09);
                }
                else if (esc === 0x62) {
                    out.push(0x08);
                }
                else if (esc === 0x66) {
                    out.push(0x0C);
                }
                else if (esc === 0x28 || esc === 0x29 || esc === 0x5C) {
                    out.push(esc);
                }
                else if (esc === 0x0A || esc === 0x0D) {
                    if (esc === 0x0D && this.pos < this.data.length && (this.data[this.pos] & 0xFF) === 0x0A) {
                        this.pos++;
                    }
                }
                else if (esc >= 48 && esc <= 55) {
                    let value = esc - 48;
                    let count = 1;
                    while (count < 3 && this.pos < this.data.length) {
                        const next = this.data[this.pos] & 0xFF;
                        if (next < 48 || next > 55) {
                            break;
                        }
                        value = value * 8 + (next - 48);
                        this.pos++;
                        count++;
                    }
                    out.push(value & 0xFF);
                }
                else {
                    out.push(esc);
                }
                continue;
            }
            if (code === 0x28) {
                nest++;
                out.push(code);
                continue;
            }
            if (code === 0x29) {
                nest--;
                if (nest === 0) {
                    break;
                }
                out.push(code);
                continue;
            }
            if (code === 0x0D) {
                if (this.pos < this.data.length && (this.data[this.pos] & 0xFF) === 0x0A) {
                    this.pos++;
                }
                out.push(0x0A);
                continue;
            }
            out.push(code);
        }
        return toUint8(out);
    }
    readHexString() {
        if (this.peek() === 0x3C) {
            this.pos++;
        }
        const nibbles = [];
        while (this.pos < this.data.length) {
            const code = this.data[this.pos] & 0xFF;
            this.pos++;
            if (code === 0x3E) {
                break;
            }
            if (isPdfWhitespace(code)) {
                continue;
            }
            const v = hexValueOf(code);
            if (v >= 0) {
                nibbles.push(v);
            }
        }
        if (nibbles.length % 2 !== 0) {
            nibbles.push(0);
        }
        const out = new Uint8Array(nibbles.length / 2);
        for (let i = 0; i < out.length; i++) {
            out[i] = ((nibbles[i * 2] << 4) | nibbles[i * 2 + 1]) & 0xFF;
        }
        return out;
    }
    readArray() {
        if (this.peek() === 0x5B) {
            this.pos++;
        }
        this.depth++;
        const items = [];
        let guard = 0;
        while (this.pos < this.data.length && guard < 1000000) {
            guard++;
            this.skipWhitespace();
            const code = this.peek();
            if (code === 0x5D) {
                this.pos++;
                break;
            }
            if (code < 0) {
                break;
            }
            const before = this.pos;
            const value = this.readValue();
            if (this.pos === before) {
                this.pos++;
                continue;
            }
            items.push(value);
        }
        this.depth--;
        return PdfValue.ofArray(items);
    }
    readDictOrStream() {
        this.pos += 2;
        this.depth++;
        const dict = new Map();
        let guard = 0;
        while (this.pos < this.data.length && guard < 100000) {
            guard++;
            this.skipWhitespace();
            const code = this.peek();
            if (code < 0) {
                break;
            }
            if (code === 0x3E && this.pos + 1 < this.data.length
                && (this.data[this.pos + 1] & 0xFF) === 0x3E) {
                this.pos += 2;
                break;
            }
            if (code !== 0x2F) {
                this.pos++;
                continue;
            }
            const key = this.readName();
            const value = this.readValue();
            dict.set(key, value);
        }
        this.depth--;
        const save = this.pos;
        this.skipWhitespace();
        if (this.matchesWord('stream')) {
            let start = this.pos + 6;
            if (start < this.data.length && (this.data[start] & 0xFF) === 0x0D) {
                start++;
            }
            if (start < this.data.length && (this.data[start] & 0xFF) === 0x0A) {
                start++;
            }
            const declared = dict.get('Length') === undefined ? null : dict.get('Length');
            let end = -1;
            if (declared !== null && declared.kind === PdfValueKind.NUMBER) {
                const candidate = start + declared.numValue;
                if (candidate <= this.data.length && this.endstreamNear(candidate)) {
                    end = candidate;
                }
            }
            if (end < 0) {
                end = this.scanEndstream(start);
            }
            this.pos = end;
            const after = this.scanEndstreamEnd(end);
            this.pos = after;
            return PdfValue.ofStream(dict, start, end);
        }
        this.pos = save;
        return PdfValue.ofDict(dict);
    }
    matchesWord(word) {
        if (this.pos + word.length > this.data.length) {
            return false;
        }
        for (let i = 0; i < word.length; i++) {
            if ((this.data[this.pos + i] & 0xFF) !== word.charCodeAt(i)) {
                return false;
            }
        }
        const after = this.pos + word.length;
        if (after >= this.data.length) {
            return true;
        }
        const code = this.data[after] & 0xFF;
        return isPdfWhitespace(code) || isPdfDelimiter(code);
    }
    endstreamNear(candidate) {
        let pos = candidate;
        let guard = 0;
        while (pos < this.data.length && guard < 8) {
            guard++;
            const code = this.data[pos] & 0xFF;
            if (isPdfWhitespace(code)) {
                pos++;
                continue;
            }
            break;
        }
        const saved = this.pos;
        this.pos = pos;
        const ok = this.matchesWord('endstream');
        this.pos = saved;
        return ok;
    }
    scanEndstream(start) {
        const needle = 'endstream';
        let i = start;
        while (i + needle.length <= this.data.length) {
            if ((this.data[i] & 0xFF) === 0x65) {
                let hit = true;
                for (let k = 0; k < needle.length; k++) {
                    if ((this.data[i + k] & 0xFF) !== needle.charCodeAt(k)) {
                        hit = false;
                        break;
                    }
                }
                if (hit) {
                    let end = i;
                    if (end > start && (this.data[end - 1] & 0xFF) === 0x0A) {
                        end--;
                    }
                    if (end > start && (this.data[end - 1] & 0xFF) === 0x0D) {
                        end--;
                    }
                    return end;
                }
            }
            i++;
        }
        return this.data.length;
    }
    scanEndstreamEnd(from) {
        const needle = 'endstream';
        let i = from;
        while (i + needle.length <= this.data.length) {
            if ((this.data[i] & 0xFF) === 0x65) {
                let hit = true;
                for (let k = 0; k < needle.length; k++) {
                    if ((this.data[i + k] & 0xFF) !== needle.charCodeAt(k)) {
                        hit = false;
                        break;
                    }
                }
                if (hit) {
                    return i + needle.length;
                }
            }
            i++;
        }
        return this.data.length;
    }
    readNumberOrRef() {
        const first = this.readNumberToken();
        const save = this.pos;
        this.skipWhitespace();
        if (this.peek() >= 48 && this.peek() <= 57) {
            const secondStart = this.pos;
            const gen = this.readNumberToken();
            this.skipWhitespace();
            if (this.peek() === 0x52) {
                this.pos++;
                const after = this.peek();
                if (after < 0 || isPdfWhitespace(after) || isPdfDelimiter(after)) {
                    return PdfValue.ofRef(Math.trunc(first), Math.trunc(gen));
                }
            }
            this.pos = secondStart;
        }
        this.pos = save;
        return PdfValue.ofNumber(first);
    }
    readNumberToken() {
        let sign = 1;
        if (this.peek() === 0x2D) {
            sign = -1;
            this.pos++;
        }
        else if (this.peek() === 0x2B) {
            this.pos++;
        }
        let intPart = 0;
        let fracPart = 0;
        let fracScale = 1;
        let seenDigit = false;
        let seenDot = false;
        while (this.pos < this.data.length) {
            const code = this.data[this.pos] & 0xFF;
            if (code >= 48 && code <= 57) {
                seenDigit = true;
                if (seenDot) {
                    fracScale = fracScale * 10;
                    fracPart = fracPart * 10 + (code - 48);
                }
                else {
                    intPart = intPart * 10 + (code - 48);
                }
                this.pos++;
                continue;
            }
            if (code === 0x2E && !seenDot) {
                seenDot = true;
                this.pos++;
                continue;
            }
            break;
        }
        if (!seenDigit) {
            return 0;
        }
        return sign * (intPart + (fracScale > 1 ? fracPart / fracScale : 0));
    }
    readKeyword() {
        let out = '';
        while (this.pos < this.data.length) {
            const code = this.data[this.pos] & 0xFF;
            if (isPdfWhitespace(code) || isPdfDelimiter(code)) {
                break;
            }
            out += String.fromCharCode(code);
            this.pos++;
        }
        if (out.length === 0) {
            this.pos++;
        }
        return out;
    }
}
exports.PdfLexer = PdfLexer;
function toUint8(values) {
    const out = new Uint8Array(values.length);
    for (let i = 0; i < values.length; i++) {
        out[i] = values[i] & 0xFF;
    }
    return out;
}
class PdfHuffman {
    constructor() {
        this.counts = [];
        this.symbols = [];
    }
    initTables(lengths) {
        const counts = new Array(16);
        for (let i = 0; i < 16; i++) {
            counts[i] = 0;
        }
        for (let i = 0; i < lengths.length; i++) {
            counts[lengths[i]]++;
        }
        counts[0] = 0;
        const offsets = new Array(16);
        let sum = 0;
        for (let i = 1; i < 16; i++) {
            offsets[i] = sum;
            sum += counts[i];
        }
        const symbols = new Array(sum);
        for (let i = 0; i < lengths.length; i++) {
            if (lengths[i] !== 0) {
                symbols[offsets[lengths[i]]] = i;
                offsets[lengths[i]]++;
            }
        }
        this.counts = counts;
        this.symbols = symbols;
    }
}
class PdfBitReader {
    constructor(data, pos) {
        this.pos = 0;
        this.bitBuf = 0;
        this.bitCnt = 0;
        this.data = data;
        this.pos = pos;
    }
    bits(n) {
        while (this.bitCnt < n) {
            if (this.pos >= this.data.length) {
                const partial = this.bitBuf & ((1 << this.bitCnt) - 1);
                this.bitBuf = 0;
                this.bitCnt = 0;
                return partial & ((1 << n) - 1);
            }
            this.bitBuf = (this.bitBuf | ((this.data[this.pos] & 0xFF) << this.bitCnt)) >>> 0;
            this.pos++;
            this.bitCnt += 8;
        }
        const value = this.bitBuf & ((1 << n) - 1);
        this.bitBuf = this.bitBuf >>> n;
        this.bitCnt -= n;
        return value;
    }
    align() {
        const drop = this.bitCnt & 7;
        this.bitBuf = this.bitBuf >>> drop;
        this.bitCnt -= drop;
    }
    byte() {
        if (this.bitCnt >= 8) {
            const v = this.bitBuf & 0xFF;
            this.bitBuf = this.bitBuf >>> 8;
            this.bitCnt -= 8;
            return v;
        }
        if (this.pos >= this.data.length) {
            return -1;
        }
        const v = this.data[this.pos] & 0xFF;
        this.pos++;
        return v;
    }
    decode(h) {
        let code = 0;
        let first = 0;
        let index = 0;
        for (let len = 1; len < 16; len++) {
            code |= this.bits(1);
            const count = h.counts[len];
            if (code - first < count) {
                return h.symbols[index + (code - first)];
            }
            index += count;
            first = (first + count) << 1;
            code = code << 1;
        }
        return -1;
    }
}
class PdfByteSink {
    constructor() {
        this.data = new Uint8Array(4096);
        this.length = 0;
    }
    push(value) {
        if (this.length >= this.data.length) {
            const grown = new Uint8Array(this.data.length * 2);
            grown.set(this.data, 0);
            this.data = grown;
        }
        this.data[this.length] = value & 0xFF;
        this.length++;
    }
    copyBack(distance, count) {
        let from = this.length - distance;
        if (from < 0) {
            from = 0;
        }
        for (let i = 0; i < count; i++) {
            const value = this.data[from + i];
            this.push(value);
        }
    }
    result() {
        return this.data.subarray(0, this.length);
    }
}
class PdfFlate {
    static inflate(data) {
        if (data.length === 0) {
            return new Uint8Array(0);
        }
        const out = PdfFlate.inflateFrom(data, 0);
        if (out.length > 0) {
            return out;
        }
        if (data.length > 2 && (data[0] & 0xFF) === 0x78) {
            return PdfFlate.inflateFrom(data, 2);
        }
        return new Uint8Array(0);
    }
    static inflateFrom(data, start) {
        const reader = new PdfBitReader(data, start);
        const sink = new PdfByteSink();
        let guard = 0;
        while (reader.pos <= data.length && guard < 100000) {
            guard++;
            const final = reader.bits(1);
            const type = reader.bits(2);
            if (type === 0) {
                reader.align();
                const len = (reader.byte() & 0xFF) | ((reader.byte() & 0xFF) << 8);
                const nlen = (reader.byte() & 0xFF) | ((reader.byte() & 0xFF) << 8);
                if (((len ^ 0xFFFF) & 0xFFFF) !== nlen) {
                    return sink.result();
                }
                for (let i = 0; i < len; i++) {
                    const b = reader.byte();
                    if (b < 0) {
                        return sink.result();
                    }
                    sink.push(b);
                }
            }
            else if (type === 1 || type === 2) {
                let lit;
                let dist;
                if (type === 1) {
                    const built = PdfFlate.fixedTables();
                    lit = built[0];
                    dist = built[1];
                }
                else {
                    const dynamic = PdfFlate.readDynamicTables(reader);
                    if (dynamic === null) {
                        return sink.result();
                    }
                    lit = dynamic[0];
                    dist = dynamic[1];
                }
                if (!PdfFlate.inflateBlock(reader, sink, lit, dist)) {
                    return sink.result();
                }
            }
            else {
                return sink.result();
            }
            if (final === 1) {
                break;
            }
        }
        return sink.result();
    }
    static fixedTables() {
        if (PdfFlate.fixedLit === null || PdfFlate.fixedDist === null) {
            const litLengths = new Array(288);
            for (let i = 0; i < 288; i++) {
                if (i < 144) {
                    litLengths[i] = 8;
                }
                else if (i < 256) {
                    litLengths[i] = 9;
                }
                else if (i < 280) {
                    litLengths[i] = 7;
                }
                else {
                    litLengths[i] = 8;
                }
            }
            const distLengths = new Array(30);
            for (let i = 0; i < 30; i++) {
                distLengths[i] = 5;
            }
            const lit = new PdfHuffman();
            lit.initTables(litLengths);
            const dist = new PdfHuffman();
            dist.initTables(distLengths);
            PdfFlate.fixedLit = lit;
            PdfFlate.fixedDist = dist;
        }
        return [PdfFlate.fixedLit, PdfFlate.fixedDist];
    }
    static readDynamicTables(reader) {
        const hlit = reader.bits(5) + 257;
        const hdist = reader.bits(5) + 1;
        const hclen = reader.bits(4) + 4;
        const codeLengths = new Array(19);
        for (let i = 0; i < 19; i++) {
            codeLengths[i] = 0;
        }
        for (let i = 0; i < hclen; i++) {
            codeLengths[PdfFlate.CODE_LENGTH_ORDER[i]] = reader.bits(3);
        }
        const codeTree = new PdfHuffman();
        codeTree.initTables(codeLengths);
        const lengths = new Array(hlit + hdist);
        let index = 0;
        while (index < hlit + hdist) {
            const sym = reader.decode(codeTree);
            if (sym < 0) {
                return null;
            }
            if (sym < 16) {
                lengths[index] = sym;
                index++;
                continue;
            }
            let repeat = 0;
            let value = 0;
            if (sym === 16) {
                if (index === 0) {
                    return null;
                }
                value = lengths[index - 1];
                repeat = 3 + reader.bits(2);
            }
            else if (sym === 17) {
                value = 0;
                repeat = 3 + reader.bits(3);
            }
            else if (sym === 18) {
                value = 0;
                repeat = 11 + reader.bits(7);
            }
            else {
                return null;
            }
            for (let i = 0; i < repeat && index < hlit + hdist; i++) {
                lengths[index] = value;
                index++;
            }
        }
        const litLengths = lengths.slice(0, hlit);
        const distLengths = lengths.slice(hlit, hlit + hdist);
        const lit = new PdfHuffman();
        lit.initTables(litLengths);
        const dist = new PdfHuffman();
        dist.initTables(distLengths);
        return [lit, dist];
    }
    static inflateBlock(reader, sink, lit, dist) {
        let guard = 0;
        while (guard < 10000000) {
            guard++;
            const sym = reader.decode(lit);
            if (sym < 0) {
                return false;
            }
            if (sym < 256) {
                sink.push(sym);
                continue;
            }
            if (sym === 256) {
                return true;
            }
            const lengthIndex = sym - 257;
            if (lengthIndex < 0 || lengthIndex >= PdfFlate.LENGTH_BASE.length) {
                return false;
            }
            const length = PdfFlate.LENGTH_BASE[lengthIndex]
                + reader.bits(PdfFlate.LENGTH_EXTRA[lengthIndex]);
            const distSym = reader.decode(dist);
            if (distSym < 0 || distSym >= PdfFlate.DIST_BASE.length) {
                return false;
            }
            const distance = PdfFlate.DIST_BASE[distSym]
                + reader.bits(PdfFlate.DIST_EXTRA[distSym]);
            if (distance <= 0 || distance > sink.length) {
                return false;
            }
            sink.copyBack(distance, length);
        }
        return true;
    }
}
exports.PdfFlate = PdfFlate;
PdfFlate.fixedLit = null;
PdfFlate.fixedDist = null;
PdfFlate.LENGTH_BASE = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
];
PdfFlate.LENGTH_EXTRA = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
];
PdfFlate.DIST_BASE = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
];
PdfFlate.DIST_EXTRA = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
];
PdfFlate.CODE_LENGTH_ORDER = [
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
];
class ZlibPdfInflater {
    async inflate(data) {
        if (data.length === 0) {
            return new Uint8Array(0);
        }
        if (data.length > 2 && (data[0] & 0xFF) !== 0x78) {
            return PdfFlate.inflate(data);
        }
        const zip = _kit_BasicServicesKit_1.zlib.createZipSync();
        const source = toArrayBuffer(data);
        let capacity = Math.max(INFLATE_INITIAL, data.length * 4);
        while (capacity <= exports.PDF_MAX_STREAM_BYTES) {
            const dest = new ArrayBuffer(capacity);
            try {
                const info = await zip.uncompress(dest, source, data.length);
                const size = info.destLen > 0 ? info.destLen : capacity;
                return new Uint8Array(dest, 0, size);
            }
            catch (e) {
            }
            capacity = capacity * 2;
        }
        return PdfFlate.inflate(data);
    }
}
exports.ZlibPdfInflater = ZlibPdfInflater;
function toArrayBuffer(data) {
    const buffer = new ArrayBuffer(data.length);
    const view = new Uint8Array(buffer);
    view.set(data);
    return buffer;
}
class PdfXrefEntry {
    constructor(type, field1, field2) {
        this.type = 0;
        this.field1 = 0;
        this.field2 = 0;
        this.type = type;
        this.field1 = field1;
        this.field2 = field2;
    }
}
exports.PdfXrefEntry = PdfXrefEntry;
class PdfObjectStream {
    constructor() {
        this.offsets = new Map();
        this.data = new Uint8Array(0);
        this.first = 0;
    }
}
class PdfDocument {
    constructor(bytes, inflater) {
        this.warnings = [];
        this.xref = new Map();
        this.trailer = new PdfValue(PdfValueKind.DICT);
        this.cache = new Map();
        this.objectStreams = new Map();
        this.usedXrefStream = false;
        this.usedObjectStream = false;
        this.bytes = bytes;
        this.inflater = inflater;
    }
    async load() {
        let ok = false;
        const startXref = this.findStartXref();
        if (startXref > 0) {
            ok = await this.loadFromXrefChain(startXref);
        }
        if (!ok || this.xref.size === 0) {
            this.warnings.push('交叉引用表读取失败，改为全文件扫描重建对象索引（较慢但能读到内容）');
            this.rebuildByScan();
        }
        await this.expandObjectStreams();
    }
    findStartXref() {
        const needle = 'startxref';
        const from = Math.max(0, this.bytes.length - 4096);
        let best = -1;
        for (let i = this.bytes.length - needle.length; i >= from; i--) {
            let hit = true;
            for (let k = 0; k < needle.length; k++) {
                if ((this.bytes[i + k] & 0xFF) !== needle.charCodeAt(k)) {
                    hit = false;
                    break;
                }
            }
            if (hit) {
                best = i;
                break;
            }
        }
        if (best < 0) {
            return -1;
        }
        const lexer = new PdfLexer(this.bytes, best + needle.length);
        lexer.skipWhitespace();
        const value = lexer.readValue();
        return value.kind === PdfValueKind.NUMBER ? Math.trunc(value.numValue) : -1;
    }
    async loadFromXrefChain(startOffset) {
        let offset = startOffset;
        let guard = 0;
        let first = true;
        while (offset > 0 && offset < this.bytes.length && guard < 64) {
            guard++;
            const trailer = await this.readXrefSection(offset);
            if (trailer === null) {
                return !first;
            }
            if (first) {
                this.trailer = trailer;
                first = false;
            }
            const prev = trailer.get('Prev');
            const prevOffset = prev === null ? 0 : Math.trunc(prev.asNumber(0));
            offset = prevOffset;
        }
        return true;
    }
    async readXrefSection(offset) {
        const lexer = new PdfLexer(this.bytes, offset);
        lexer.skipWhitespace();
        if (lexer.matchesWord('xref')) {
            return this.readClassicXref(lexer);
        }
        return await this.readXrefStreamAt(offset);
    }
    readClassicXref(lexer) {
        lexer.pos += 4;
        let guard = 0;
        while (guard < 10000) {
            guard++;
            lexer.skipWhitespace();
            if (lexer.matchesWord('trailer')) {
                lexer.pos += 7;
                const trailer = lexer.readValue();
                return trailer.kind === PdfValueKind.DICT ? trailer : null;
            }
            const first = lexer.readValue();
            if (first.kind !== PdfValueKind.NUMBER) {
                return null;
            }
            const count = lexer.readValue();
            if (count.kind !== PdfValueKind.NUMBER) {
                return null;
            }
            const startNum = Math.trunc(first.numValue);
            const total = Math.trunc(count.numValue);
            for (let i = 0; i < total; i++) {
                const offsetValue = lexer.readValue();
                const genValue = lexer.readValue();
                const flag = lexer.readValue();
                if (offsetValue.kind !== PdfValueKind.NUMBER) {
                    break;
                }
                const num = startNum + i;
                if (this.xref.has(num)) {
                    continue;
                }
                if (flag.asText() === 'n' || (flag.kind === PdfValueKind.KEYWORD && flag.textValue === 'n')) {
                    this.xref.set(num, new PdfXrefEntry(1, Math.trunc(offsetValue.numValue), Math.trunc(genValue.numValue)));
                }
                else {
                    this.xref.set(num, new PdfXrefEntry(0, 0, 0));
                }
            }
        }
        return null;
    }
    async readXrefStreamAt(offset) {
        const obj = this.parseIndirectObjectAt(offset);
        if (obj === null || obj.kind !== PdfValueKind.STREAM) {
            return null;
        }
        this.usedXrefStream = true;
        const data = await this.decodeStream(obj);
        const widths = obj.get('W');
        const defaultSize = obj.get('Size') === null
            ? 0 : Math.trunc(obj.get('Size').asNumber(0));
        if (widths === null || widths.kind !== PdfValueKind.ARRAY || widths.items.length < 3) {
            return obj;
        }
        const w0 = Math.trunc(widths.items[0].asNumber(0));
        const w1 = Math.trunc(widths.items[1].asNumber(0));
        const w2 = Math.trunc(widths.items[2].asNumber(0));
        const rowLength = w0 + w1 + w2;
        if (rowLength <= 0 || data.length < rowLength) {
            return obj;
        }
        const indexPairs = [];
        const index = obj.get('Index');
        if (index !== null && index.kind === PdfValueKind.ARRAY) {
            for (let i = 0; i < index.items.length; i++) {
                indexPairs.push(Math.trunc(index.items[i].asNumber(0)));
            }
        }
        else {
            indexPairs.push(0);
            indexPairs.push(defaultSize);
        }
        let cursor = 0;
        for (let p = 0; p + 1 < indexPairs.length; p += 2) {
            const startNum = indexPairs[p];
            const count = indexPairs[p + 1];
            for (let i = 0; i < count && cursor + rowLength <= data.length; i++) {
                const type = w0 === 0 ? 1 : readBigEndian(data, cursor, w0);
                const f1 = readBigEndian(data, cursor + w0, w1);
                const f2 = readBigEndian(data, cursor + w0 + w1, w2);
                cursor += rowLength;
                const num = startNum + i;
                if (this.xref.has(num)) {
                    continue;
                }
                this.xref.set(num, new PdfXrefEntry(type, f1, f2));
            }
        }
        return obj;
    }
    rebuildByScan() {
        const needle = ' obj';
        let i = 0;
        const len = this.bytes.length;
        while (i + 4 < len) {
            const code = this.bytes[i] & 0xFF;
            if (code !== 0x6F) {
                i++;
                continue;
            }
            if ((this.bytes[i + 1] & 0xFF) !== 0x62 || (this.bytes[i + 2] & 0xFF) !== 0x6A) {
                i++;
                continue;
            }
            const after = this.bytes[i + 3] & 0xFF;
            if (!isPdfWhitespace(after) && !isPdfDelimiter(after)) {
                i++;
                continue;
            }
            let back = i - 1;
            while (back >= 0 && isPdfWhitespace(this.bytes[back] & 0xFF)) {
                back--;
            }
            const genEnd = back;
            while (back >= 0 && this.bytes[back] >= 48 && this.bytes[back] <= 57) {
                back--;
            }
            const genStart = back + 1;
            while (back >= 0 && isPdfWhitespace(this.bytes[back] & 0xFF)) {
                back--;
            }
            const numEnd = back;
            while (back >= 0 && this.bytes[back] >= 48 && this.bytes[back] <= 57) {
                back--;
            }
            const numStart = back + 1;
            if (numEnd < numStart || genEnd < genStart) {
                i += 3;
                continue;
            }
            const num = Number.parseInt(Codec_1.Codec.utf8String(this.bytes.subarray(numStart, numEnd + 1)), 10);
            const gen = Number.parseInt(Codec_1.Codec.utf8String(this.bytes.subarray(genStart, genEnd + 1)), 10);
            if (Number.isNaN(num) || Number.isNaN(gen)) {
                i += 3;
                continue;
            }
            let objStart = i + 3;
            while (objStart < len && isPdfWhitespace(this.bytes[objStart] & 0xFF)) {
                objStart++;
            }
            this.xref.set(num, new PdfXrefEntry(1, numStart, gen));
            i = objStart;
        }
        const trailerValue = this.lastTrailerDict();
        if (trailerValue !== null) {
            this.trailer = trailerValue;
            return;
        }
        const root = this.findCatalogByScan();
        if (root !== null) {
            const dict = new Map();
            dict.set('Root', root);
            this.trailer = PdfValue.ofDict(dict);
        }
    }
    lastTrailerDict() {
        const needle = 'trailer';
        let found = -1;
        let i = this.bytes.length - needle.length;
        while (i >= 0) {
            let hit = true;
            for (let k = 0; k < needle.length; k++) {
                if ((this.bytes[i + k] & 0xFF) !== needle.charCodeAt(k)) {
                    hit = false;
                    break;
                }
            }
            if (hit) {
                found = i;
                break;
            }
            i--;
        }
        if (found < 0) {
            return null;
        }
        const lexer = new PdfLexer(this.bytes, found + needle.length);
        const value = lexer.readValue();
        return value.kind === PdfValueKind.DICT ? value : null;
    }
    findCatalogByScan() {
        const nums = [];
        this.xref.forEach((entry, num) => {
            nums.push(num);
        });
        nums.sort((a, b) => a - b);
        for (let i = 0; i < nums.length; i++) {
            const obj = this.getObject(nums[i]);
            if (obj !== null && obj.keyIsName('Type', 'Catalog')) {
                return PdfValue.ofRef(nums[i], 0);
            }
        }
        return null;
    }
    async expandObjectStreams() {
        const streamNums = [];
        this.xref.forEach((entry, num) => {
            if (entry.type === 2) {
                streamNums.push(entry.field1);
            }
        });
        const seen = [];
        for (let i = 0; i < streamNums.length; i++) {
            const key = streamNums[i].toString();
            if (seen.indexOf(key) >= 0) {
                continue;
            }
            seen.push(key);
            const stream = await this.loadObjectStream(streamNums[i]);
            if (stream !== null) {
                this.usedObjectStream = true;
            }
        }
    }
    async loadObjectStream(num) {
        const cached = this.objectStreams.get(num);
        if (cached !== undefined) {
            return cached;
        }
        const obj = this.getObject(num);
        if (obj === null || obj.kind !== PdfValueKind.STREAM) {
            return null;
        }
        const data = await this.decodeStream(obj);
        if (data.length === 0) {
            return null;
        }
        const count = Math.trunc(obj.get('N') === null ? 0 : obj.get('N').asNumber(0));
        const first = Math.trunc(obj.get('First') === null ? 0 : obj.get('First').asNumber(0));
        const stream = new PdfObjectStream();
        stream.data = data;
        stream.first = first;
        const lexer = new PdfLexer(data, 0);
        for (let i = 0; i < count && !lexer.atEnd(); i++) {
            const objNum = lexer.readValue();
            const offset = lexer.readValue();
            if (objNum.kind !== PdfValueKind.NUMBER || offset.kind !== PdfValueKind.NUMBER) {
                break;
            }
            stream.offsets.set(Math.trunc(objNum.numValue), Math.trunc(offset.numValue));
        }
        this.objectStreams.set(num, stream);
        return stream;
    }
    getObject(num) {
        const cached = this.cache.get(num);
        if (cached !== undefined) {
            return cached;
        }
        const entry = this.xref.get(num);
        if (entry === undefined) {
            return null;
        }
        let value = null;
        if (entry.type === 1) {
            value = this.parseIndirectObjectAt(entry.field1);
        }
        else if (entry.type === 2) {
            value = this.objectFromStream(entry.field1, num);
        }
        if (value === null) {
            value = this.findObjectByScan(num);
        }
        if (value !== null) {
            this.cache.set(num, value);
        }
        return value;
    }
    objectFromStream(streamNum, num) {
        const stream = this.objectStreams.get(streamNum);
        if (stream === undefined) {
            return null;
        }
        const offset = stream.offsets.get(num);
        if (offset === undefined) {
            return null;
        }
        const lexer = new PdfLexer(stream.data, stream.first + offset);
        const value = lexer.readValue();
        return value;
    }
    parseIndirectObjectAt(offset) {
        if (offset < 0 || offset >= this.bytes.length) {
            return null;
        }
        const lexer = new PdfLexer(this.bytes, offset);
        const numValue = lexer.readValue();
        if (numValue.kind !== PdfValueKind.NUMBER) {
            return null;
        }
        lexer.readValue();
        const keyword = lexer.readValue();
        if (keyword.kind !== PdfValueKind.KEYWORD || keyword.textValue !== 'obj') {
            return null;
        }
        return lexer.readValue();
    }
    findObjectByScan(num) {
        let i = 0;
        const len = this.bytes.length;
        while (i + 4 < len) {
            if ((this.bytes[i] & 0xFF) !== 0x6F) {
                i++;
                continue;
            }
            if ((this.bytes[i + 1] & 0xFF) !== 0x62 || (this.bytes[i + 2] & 0xFF) !== 0x6A) {
                i++;
                continue;
            }
            let back = i - 1;
            while (back >= 0 && isPdfWhitespace(this.bytes[back] & 0xFF)) {
                back--;
            }
            const genEnd = back;
            while (back >= 0 && this.bytes[back] >= 48 && this.bytes[back] <= 57) {
                back--;
            }
            while (back >= 0 && isPdfWhitespace(this.bytes[back] & 0xFF)) {
                back--;
            }
            const numEnd = back;
            while (back >= 0 && this.bytes[back] >= 48 && this.bytes[back] <= 57) {
                back--;
            }
            const numStart = back + 1;
            if (numEnd > numStart) {
                const text = Codec_1.Codec.utf8String(this.bytes.subarray(numStart, numEnd + 1));
                if (text === num.toString()) {
                    const found = this.parseIndirectObjectAt(numStart);
                    if (found !== null) {
                        return found;
                    }
                }
            }
            i += 3;
        }
        return null;
    }
    resolve(value) {
        if (value === null) {
            return null;
        }
        if (value.kind === PdfValueKind.REF) {
            return this.getObject(value.refNum);
        }
        return value;
    }
    async decodeStream(stream) {
        if (stream.kind !== PdfValueKind.STREAM) {
            return new Uint8Array(0);
        }
        const raw = this.bytes.subarray(stream.dataStart, Math.min(stream.dataEnd, this.bytes.length));
        let data = raw;
        const filters = [];
        const filterValue = this.resolve(stream.get('Filter'));
        if (filterValue !== null) {
            if (filterValue.kind === PdfValueKind.NAME) {
                filters.push(filterValue.textValue);
            }
            else if (filterValue.kind === PdfValueKind.ARRAY) {
                for (let i = 0; i < filterValue.items.length; i++) {
                    filters.push(filterValue.items[i].asText());
                }
            }
        }
        if (filters.length === 0) {
            return data;
        }
        const params = this.resolve(stream.get('DecodeParms'));
        let parms = params;
        if (params !== null && params.kind === PdfValueKind.ARRAY) {
            parms = params.items.length > 0 ? this.resolve(params.items[0]) : null;
        }
        for (let i = 0; i < filters.length; i++) {
            const filter = filters[i];
            if (filter === 'FlateDecode' || filter === 'Fl') {
                data = await this.inflateWithFallback(data);
                data = PdfDocument.applyPredictor(data, parms);
            }
            else if (filter === 'ASCIIHexDecode' || filter === 'AHx') {
                data = PdfDocument.decodeAsciiHex(data);
            }
            else if (filter === 'ASCII85Decode' || filter === 'A85') {
                data = PdfDocument.decodeAscii85(data);
            }
            else if (filter === 'RunLengthDecode' || filter === 'RL') {
                data = PdfDocument.decodeRunLength(data);
            }
            else {
                if (this.warnings.length < exports.PDF_MAX_WARNINGS) {
                    this.warnings.push('流过滤器 ' + filter + ' 未实现（该流已跳过；文本层不受影响）');
                }
                return new Uint8Array(0);
            }
            if (data.length > exports.PDF_MAX_STREAM_BYTES) {
                this.warnings.push('流解压后超过 ' + exports.PDF_MAX_STREAM_BYTES + ' 字节上限，已截断');
                data = data.subarray(0, exports.PDF_MAX_STREAM_BYTES);
            }
        }
        return data;
    }
    async inflateWithFallback(data) {
        try {
            const out = await this.inflater.inflate(data);
            if (out.length > 0) {
                return out;
            }
        }
        catch (e) {
        }
        const fallback = PdfFlate.inflate(data);
        if (fallback.length === 0 && this.warnings.length < exports.PDF_MAX_WARNINGS) {
            this.warnings.push('有 1 个 FlateDecode 流解压失败（数据可能截断）');
        }
        return fallback;
    }
    static applyPredictor(data, parms) {
        if (parms === null || parms.kind !== PdfValueKind.DICT) {
            return data;
        }
        const predictor = Math.trunc(parms.get('Predictor') === null ? 1 : parms.get('Predictor').asNumber(1));
        if (predictor <= 1) {
            return data;
        }
        const colors = Math.trunc(parms.get('Colors') === null ? 1 : parms.get('Colors').asNumber(1));
        const bpc = Math.trunc(parms.get('BitsPerComponent') === null ? 8 : parms.get('BitsPerComponent').asNumber(8));
        const columns = Math.trunc(parms.get('Columns') === null ? 1 : parms.get('Columns').asNumber(1));
        const bpp = Math.max(1, Math.trunc((colors * bpc + 7) / 8));
        const rowLength = Math.max(1, Math.trunc((columns * colors * bpc + 7) / 8));
        if (predictor === 2) {
            const out = new Uint8Array(data.length);
            out.set(data, 0);
            const rows = Math.trunc(data.length / rowLength);
            for (let r = 0; r < rows; r++) {
                const base = r * rowLength;
                for (let i = bpp; i < rowLength; i++) {
                    out[base + i] = ((out[base + i] & 0xFF) + (out[base + i - bpp] & 0xFF)) & 0xFF;
                }
            }
            return out;
        }
        const stride = rowLength + 1;
        const rows = Math.trunc(data.length / stride);
        const out = new Uint8Array(rows * rowLength);
        const prior = new Uint8Array(rowLength);
        for (let r = 0; r < rows; r++) {
            const filterType = data[r * stride] & 0xFF;
            const src = r * stride + 1;
            for (let i = 0; i < rowLength; i++) {
                const raw = data[src + i] & 0xFF;
                const left = i >= bpp ? (out[r * rowLength + i - bpp] & 0xFF) : 0;
                const up = prior[i] & 0xFF;
                const upLeft = i >= bpp ? (prior[i - bpp] & 0xFF) : 0;
                let value = raw;
                if (filterType === 1) {
                    value = raw + left;
                }
                else if (filterType === 2) {
                    value = raw + up;
                }
                else if (filterType === 3) {
                    value = raw + Math.trunc((left + up) / 2);
                }
                else if (filterType === 4) {
                    value = raw + PdfDocument.paeth(left, up, upLeft);
                }
                out[r * rowLength + i] = value & 0xFF;
            }
            for (let i = 0; i < rowLength; i++) {
                prior[i] = out[r * rowLength + i];
            }
        }
        return out;
    }
    static paeth(a, b, c) {
        const p = a + b - c;
        const pa = Math.abs(p - a);
        const pb = Math.abs(p - b);
        const pc = Math.abs(p - c);
        if (pa <= pb && pa <= pc) {
            return a;
        }
        return pb <= pc ? b : c;
    }
    static decodeAsciiHex(data) {
        const nibbles = [];
        for (let i = 0; i < data.length; i++) {
            const code = data[i] & 0xFF;
            if (code === 0x3E) {
                break;
            }
            if (isPdfWhitespace(code)) {
                continue;
            }
            const v = hexValueOf(code);
            if (v >= 0) {
                nibbles.push(v);
            }
        }
        if (nibbles.length % 2 !== 0) {
            nibbles.push(0);
        }
        const out = new Uint8Array(nibbles.length / 2);
        for (let i = 0; i < out.length; i++) {
            out[i] = ((nibbles[i * 2] << 4) | nibbles[i * 2 + 1]) & 0xFF;
        }
        return out;
    }
    static decodeAscii85(data) {
        const out = [];
        let tuple = [];
        let i = 0;
        if (data.length >= 2 && (data[0] & 0xFF) === 0x3C && (data[1] & 0xFF) === 0x7E) {
            i = 2;
        }
        for (; i < data.length; i++) {
            const code = data[i] & 0xFF;
            if (isPdfWhitespace(code)) {
                continue;
            }
            if (code === 0x7E) {
                break;
            }
            if (code === 0x7A && tuple.length === 0) {
                out.push(0, 0, 0, 0);
                continue;
            }
            if (code < 0x21 || code > 0x75) {
                continue;
            }
            tuple.push(code - 33);
            if (tuple.length === 5) {
                let value = 0;
                for (let k = 0; k < 5; k++) {
                    value = value * 85 + tuple[k];
                }
                out.push((value >>> 24) & 0xFF, (value >>> 16) & 0xFF, (value >>> 8) & 0xFF, value & 0xFF);
                tuple = [];
            }
        }
        if (tuple.length > 0) {
            const missing = 5 - tuple.length;
            while (tuple.length < 5) {
                tuple.push(84);
            }
            let value = 0;
            for (let k = 0; k < 5; k++) {
                value = value * 85 + tuple[k];
            }
            const bytes = [(value >>> 24) & 0xFF, (value >>> 16) & 0xFF, (value >>> 8) & 0xFF, value & 0xFF];
            for (let k = 0; k < 4 - missing; k++) {
                out.push(bytes[k]);
            }
        }
        return toUint8(out);
    }
    static decodeRunLength(data) {
        const out = [];
        let i = 0;
        while (i < data.length) {
            const length = data[i] & 0xFF;
            i++;
            if (length === 128) {
                break;
            }
            if (length < 128) {
                for (let k = 0; k <= length && i < data.length; k++) {
                    out.push(data[i] & 0xFF);
                    i++;
                }
                continue;
            }
            const repeat = 257 - length;
            if (i >= data.length) {
                break;
            }
            const value = data[i] & 0xFF;
            i++;
            for (let k = 0; k < repeat; k++) {
                out.push(value);
            }
        }
        return toUint8(out);
    }
}
exports.PdfDocument = PdfDocument;
function readBigEndian(data, at, width) {
    let value = 0;
    for (let i = 0; i < width; i++) {
        value = value * 256 + (data[at + i] & 0xFF);
    }
    return value;
}
const WIN_ANSI_HIGH = [
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
];
const GLYPH_NAMES = (() => {
    const m = new Map();
    m.set('space', 0x20);
    m.set('exclam', 0x21);
    m.set('quotedbl', 0x22);
    m.set('numbersign', 0x23);
    m.set('dollar', 0x24);
    m.set('percent', 0x25);
    m.set('ampersand', 0x26);
    m.set('quotesingle', 0x27);
    m.set('parenleft', 0x28);
    m.set('parenright', 0x29);
    m.set('asterisk', 0x2A);
    m.set('plus', 0x2B);
    m.set('comma', 0x2C);
    m.set('hyphen', 0x2D);
    m.set('period', 0x2E);
    m.set('slash', 0x2F);
    m.set('zero', 0x30);
    m.set('one', 0x31);
    m.set('two', 0x32);
    m.set('three', 0x33);
    m.set('four', 0x34);
    m.set('five', 0x35);
    m.set('six', 0x36);
    m.set('seven', 0x37);
    m.set('eight', 0x38);
    m.set('nine', 0x39);
    m.set('colon', 0x3A);
    m.set('semicolon', 0x3B);
    m.set('less', 0x3C);
    m.set('equal', 0x3D);
    m.set('greater', 0x3E);
    m.set('question', 0x3F);
    m.set('at', 0x40);
    m.set('bracketleft', 0x5B);
    m.set('backslash', 0x5C);
    m.set('bracketright', 0x5D);
    m.set('asciicircum', 0x5E);
    m.set('underscore', 0x5F);
    m.set('braceleft', 0x7B);
    m.set('bar', 0x7C);
    m.set('braceright', 0x7D);
    m.set('asciitilde', 0x7E);
    m.set('quoteleft', 0x2018);
    m.set('quoteright', 0x2019);
    m.set('quotedblleft', 0x201C);
    m.set('quotedblright', 0x201D);
    m.set('endash', 0x2013);
    m.set('emdash', 0x2014);
    m.set('bullet', 0x2022);
    m.set('ellipsis', 0x2026);
    m.set('dagger', 0x2020);
    m.set('daggerdbl', 0x2021);
    m.set('perthousand', 0x2030);
    m.set('guilsinglleft', 0x2039);
    m.set('guilsinglright', 0x203A);
    m.set('florin', 0x0192);
    m.set('ff', 0xFB00);
    m.set('fi', 0xFB01);
    m.set('fl', 0xFB02);
    m.set('Euro', 0x20AC);
    m.set('trademark', 0x2122);
    m.set('copyright', 0x00A9);
    m.set('registered', 0x00AE);
    m.set('degree', 0x00B0);
    m.set('plusminus', 0x00B1);
    m.set('mu', 0x00B5);
    m.set('multiply', 0x00D7);
    m.set('divide', 0x00F7);
    m.set('germandbls', 0x00DF);
    m.set('AE', 0x00C6);
    m.set('ae', 0x00E6);
    m.set('OE', 0x0152);
    m.set('oe', 0x0153);
    m.set('Oslash', 0x00D8);
    m.set('oslash', 0x00F8);
    const upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    const lower = 'abcdefghijklmnopqrstuvwxyz';
    for (let i = 0; i < 26; i++) {
        m.set(upper.charAt(i), 0x41 + i);
        m.set(lower.charAt(i), 0x61 + i);
    }
    return m;
})();
function glyphToUnicode(name) {
    const hit = GLYPH_NAMES.get(name);
    if (hit !== undefined) {
        return hit;
    }
    if (name.length >= 7 && name.startsWith('uni')) {
        const code = Number.parseInt(name.substring(3, 7), 16);
        if (!Number.isNaN(code)) {
            return code;
        }
    }
    if (name.length >= 5 && name.charAt(0) === 'u') {
        const code = Number.parseInt(name.substring(1), 16);
        if (!Number.isNaN(code)) {
            return code;
        }
    }
    return -1;
}
var PdfSimpleEncoding;
(function (PdfSimpleEncoding) {
    PdfSimpleEncoding[PdfSimpleEncoding["LATIN"] = 0] = "LATIN";
    PdfSimpleEncoding[PdfSimpleEncoding["WIN_ANSI"] = 1] = "WIN_ANSI";
    PdfSimpleEncoding[PdfSimpleEncoding["DIFFERENCES"] = 2] = "DIFFERENCES";
})(PdfSimpleEncoding = exports.PdfSimpleEncoding || (exports.PdfSimpleEncoding = {}));
class PdfFontDecoder {
    constructor() {
        this.name = '';
        this.twoByte = false;
        this.hasToUnicode = false;
        this.decodable = true;
        this.reason = '';
        this.reported = false;
        this.map = new Map();
        this.simpleEncoding = PdfSimpleEncoding.LATIN;
        this.differences = new Map();
        this.ucs2Passthrough = false;
    }
    decode(bytes, unmapped) {
        if (!this.decodable) {
            unmapped[0] += this.twoByte ? Math.trunc(bytes.length / 2) : bytes.length;
            return '';
        }
        let out = '';
        if (this.twoByte) {
            for (let i = 0; i + 1 < bytes.length; i += 2) {
                const code = ((bytes[i] & 0xFF) << 8) | (bytes[i + 1] & 0xFF);
                const hit = this.map.get(code);
                if (hit !== undefined) {
                    out += hit;
                }
                else if (this.ucs2Passthrough) {
                    out += String.fromCharCode(code);
                }
                else {
                    unmapped[0]++;
                }
            }
            return out;
        }
        for (let i = 0; i < bytes.length; i++) {
            const code = bytes[i] & 0xFF;
            const hit = this.map.get(code);
            if (hit !== undefined) {
                out += hit;
                continue;
            }
            const mapped = this.decodeSimpleByte(code);
            if (mapped.length > 0) {
                out += mapped;
            }
            else {
                unmapped[0]++;
            }
        }
        return out;
    }
    decodeSimpleByte(code) {
        if (this.simpleEncoding === PdfSimpleEncoding.DIFFERENCES) {
            const mapped = this.differences.get(code);
            if (mapped !== undefined && mapped > 0) {
                return String.fromCharCode(mapped);
            }
        }
        if (this.simpleEncoding === PdfSimpleEncoding.WIN_ANSI && code >= 0x80 && code <= 0x9F) {
            return String.fromCharCode(WIN_ANSI_HIGH[code - 0x80]);
        }
        if (code >= 0x20 && code !== 0x7F) {
            return String.fromCharCode(code);
        }
        return '';
    }
}
exports.PdfFontDecoder = PdfFontDecoder;
class PdfTextState {
    constructor() {
        this.lines = [];
        this.current = '';
        this.lastY = 0;
        this.inText = false;
        this.font = null;
        this.fontSize = 1;
        this.unmapped = 0;
        this.columnJumps = 0;
        this.fontNames = [];
    }
    pushText(text) {
        if (text.length === 0) {
            return;
        }
        this.current += text;
    }
    newline() {
        const trimmed = StringUtils_1.StringUtils.trim(this.current);
        if (trimmed.length > 0) {
            this.lines.push(trimmed);
        }
        this.current = '';
    }
    finish() {
        this.newline();
        return this.lines.join('\n');
    }
}
class PdfTextExtractor {
    constructor(doc) {
        this.doc = doc;
    }
    async extractPage(contents, resources, pageIndex, result) {
        const data = await this.contentBytes(contents);
        if (data.length === 0) {
            return '';
        }
        const state = new PdfTextState();
        const fonts = new Map();
        await this.preloadFonts(resources, fonts);
        await this.run(data, resources, fonts, state, 0, pageIndex, result);
        const text = PdfTextExtractor.normalize(state.finish());
        this.reportUnmappedFonts(fonts, state, pageIndex, result);
        if (state.columnJumps >= exports.PDF_COLUMN_JUMP_WARN) {
            if (result.warnings.length < exports.PDF_MAX_WARNINGS) {
                result.warnings.push('第 ' + (pageIndex + 1) + ' 页有 ' + state.columnJumps
                    + ' 处横向大跳（> ' + state.fontSize.toFixed(1) + ' 倍字号），疑似多栏/表格排版；'
                    + '文本按内容流顺序拼接，未做版面重排');
            }
        }
        return text;
    }
    async contentBytes(contents) {
        if (contents === null) {
            return new Uint8Array(0);
        }
        const resolved = this.doc.resolve(contents);
        if (resolved === null) {
            return new Uint8Array(0);
        }
        if (resolved.kind === PdfValueKind.ARRAY) {
            const parts = [];
            let total = 0;
            for (let i = 0; i < resolved.items.length; i++) {
                const one = this.doc.resolve(resolved.items[i]);
                if (one === null || one.kind !== PdfValueKind.STREAM) {
                    continue;
                }
                const bytes = await this.doc.decodeStream(one);
                if (bytes.length > 0) {
                    parts.push(bytes);
                    parts.push(PdfTextExtractor.NEWLINE_BYTES);
                    total += bytes.length + 1;
                }
            }
            const merged = new Uint8Array(total);
            let offset = 0;
            for (let i = 0; i < parts.length; i++) {
                merged.set(parts[i], offset);
                offset += parts[i].length;
            }
            return merged;
        }
        if (resolved.kind === PdfValueKind.STREAM) {
            return this.doc.decodeStream(resolved);
        }
        return new Uint8Array(0);
    }
    async preloadFonts(resources, out) {
        const res = this.doc.resolve(resources);
        if (res === null || res.kind !== PdfValueKind.DICT) {
            return;
        }
        const fontDict = this.doc.resolve(res.get('Font'));
        if (fontDict === null || fontDict.kind !== PdfValueKind.DICT || fontDict.dict === null) {
            return;
        }
        const keys = [];
        fontDict.dict.forEach((value, key) => {
            keys.push(key);
        });
        for (let i = 0; i < keys.length; i++) {
            const fontValue = this.doc.resolve(fontDict.get(keys[i]));
            if (fontValue === null) {
                continue;
            }
            out.set(keys[i], await this.buildDecoder(fontValue));
        }
    }
    async buildDecoder(font) {
        const decoder = new PdfFontDecoder();
        const baseFont = this.doc.resolve(font.get('BaseFont'));
        decoder.name = baseFont === null ? '(未命名字体)' : baseFont.asText();
        const subtype = this.doc.resolve(font.get('Subtype'));
        const subtypeName = subtype === null ? '' : subtype.asText();
        const isType0 = subtypeName === 'Type0';
        decoder.twoByte = isType0;
        const toUnicode = this.doc.resolve(font.get('ToUnicode'));
        if (toUnicode !== null && toUnicode.kind === PdfValueKind.STREAM) {
            const cmap = await this.doc.decodeStream(toUnicode);
            if (cmap.length > 0) {
                const parsed = PdfTextExtractor.parseCMap(cmap);
                if (parsed.size > 0) {
                    decoder.map = parsed;
                    decoder.hasToUnicode = true;
                    if (!isType0) {
                        decoder.twoByte = PdfTextExtractor.cmapCodeWidth(cmap) >= 2;
                    }
                }
            }
        }
        if (isType0) {
            const encoding = this.doc.resolve(font.get('Encoding'));
            const encodingName = encoding === null ? '' : encoding.asText();
            const ucs2 = encodingName.indexOf('UCS2') >= 0 || encodingName.indexOf('UTF16') >= 0;
            decoder.ucs2Passthrough = ucs2;
            if (!decoder.hasToUnicode && !ucs2) {
                decoder.decodable = false;
                decoder.reason = '无 ToUnicode CMap（编码 ' + (encodingName.length > 0 ? encodingName : 'Identity-H')
                    + '），PDF 里只存字形编号，强行输出会是乱码，故跳过该字体文本';
            }
            return decoder;
        }
        const encoding = this.doc.resolve(font.get('Encoding'));
        if (encoding !== null) {
            if (encoding.kind === PdfValueKind.NAME) {
                if (encoding.textValue === 'WinAnsiEncoding') {
                    decoder.simpleEncoding = PdfSimpleEncoding.WIN_ANSI;
                }
            }
            else if (encoding.kind === PdfValueKind.DICT) {
                const base = this.doc.resolve(encoding.get('BaseEncoding'));
                if (base !== null && base.asText() === 'WinAnsiEncoding') {
                    decoder.simpleEncoding = PdfSimpleEncoding.WIN_ANSI;
                }
                const differences = this.doc.resolve(encoding.get('Differences'));
                if (differences !== null && differences.kind === PdfValueKind.ARRAY) {
                    let code = 0;
                    for (let i = 0; i < differences.items.length; i++) {
                        const item = differences.items[i];
                        if (item.kind === PdfValueKind.NUMBER) {
                            code = Math.trunc(item.numValue);
                            continue;
                        }
                        const glyph = item.asText();
                        if (glyph.length === 0) {
                            continue;
                        }
                        const mapped = glyphToUnicode(glyph);
                        if (mapped > 0) {
                            decoder.differences.set(code, mapped);
                        }
                        code++;
                    }
                    if (decoder.differences.size > 0) {
                        decoder.simpleEncoding = PdfSimpleEncoding.DIFFERENCES;
                    }
                }
            }
        }
        return decoder;
    }
    async run(data, resources, fonts, state, depth, pageIndex, result) {
        const lexer = new PdfLexer(data, 0);
        const operands = [];
        let guard = 0;
        while (lexer.pos < data.length && guard < 2000000) {
            guard++;
            lexer.skipWhitespace();
            if (lexer.pos >= data.length) {
                break;
            }
            const before = lexer.pos;
            const value = lexer.readValue();
            if (lexer.pos === before) {
                lexer.pos++;
                continue;
            }
            if (value.kind !== PdfValueKind.KEYWORD) {
                operands.push(value);
                if (operands.length > 64) {
                    operands.shift();
                }
                continue;
            }
            const op = value.textValue;
            if (op === 'BI') {
                this.skipInlineImage(lexer);
                operands.length = 0;
                continue;
            }
            await this.applyOperator(op, operands, resources, fonts, state, depth, pageIndex, result);
            operands.length = 0;
        }
    }
    async applyOperator(op, operands, resources, fonts, state, depth, pageIndex, result) {
        if (op === 'BT') {
            state.inText = true;
            state.lastY = 0;
            return;
        }
        if (op === 'ET') {
            state.inText = false;
            state.newline();
            return;
        }
        if (op === 'Tf') {
            const name = operands.length >= 2 ? operands[operands.length - 2].asText() : '';
            const size = operands.length >= 1
                ? operands[operands.length - 1].asNumber(1) : 1;
            state.fontSize = size === 0 ? 1 : Math.abs(size);
            const hit = fonts.get(name);
            state.font = hit === undefined ? null : hit;
            if (state.font !== null && state.fontNames.indexOf(state.font.name) < 0) {
                state.fontNames.push(state.font.name);
            }
            return;
        }
        if (op === 'Td' || op === 'TD') {
            const tx = operands.length >= 2 ? operands[operands.length - 2].asNumber(0) : 0;
            const ty = operands.length >= 1 ? operands[operands.length - 1].asNumber(0) : 0;
            if (Math.abs(ty) > 0.01) {
                state.newline();
                state.lastY = ty;
            }
            else if (tx > state.fontSize * 1.5) {
                state.columnJumps++;
                state.pushText(' ');
            }
            return;
        }
        if (op === 'Tm') {
            const f = operands.length >= 6 ? operands[operands.length - 1].asNumber(0) : 0;
            const e = operands.length >= 6 ? operands[operands.length - 4].asNumber(0) : 0;
            if (state.inText && Math.abs(f - state.lastY) > 0.5) {
                state.newline();
            }
            else if (state.inText && e > 0 && state.current.length > 0
                && Math.abs(f - state.lastY) <= 0.5 && e > state.fontSize * 1.5) {
                state.columnJumps++;
                state.pushText(' ');
            }
            state.lastY = f;
            return;
        }
        if (op === 'T*') {
            state.newline();
            return;
        }
        if (op === 'Tj') {
            if (operands.length >= 1) {
                this.showString(operands[operands.length - 1], state);
            }
            return;
        }
        if (op === "'" || op === '\u0027') {
            state.newline();
            if (operands.length >= 1) {
                this.showString(operands[operands.length - 1], state);
            }
            return;
        }
        if (op === '"') {
            state.newline();
            if (operands.length >= 1) {
                this.showString(operands[operands.length - 1], state);
            }
            return;
        }
        if (op === 'TJ') {
            if (operands.length < 1) {
                return;
            }
            const array = operands[operands.length - 1];
            if (array.kind !== PdfValueKind.ARRAY) {
                return;
            }
            for (let i = 0; i < array.items.length; i++) {
                const item = array.items[i];
                if (item.kind === PdfValueKind.STRING) {
                    this.showString(item, state);
                }
                else if (item.kind === PdfValueKind.NUMBER) {
                    if (item.numValue <= exports.PDF_TJ_SPACE_THRESHOLD) {
                        state.pushText(' ');
                    }
                }
            }
            return;
        }
        if (op === 'Do') {
            await this.runFormXObject(operands, resources, fonts, state, depth, pageIndex, result);
            return;
        }
    }
    showString(value, state) {
        if (value.kind !== PdfValueKind.STRING) {
            return;
        }
        const bytes = value.bytesValue;
        if (bytes.length === 0) {
            return;
        }
        if (state.font === null) {
            let out = '';
            for (let i = 0; i < bytes.length; i++) {
                const code = bytes[i] & 0xFF;
                if (code >= 0x20 && code < 0x7F) {
                    out += String.fromCharCode(code);
                }
            }
            state.pushText(out);
            return;
        }
        const unmapped = [0];
        const text = state.font.decode(bytes, unmapped);
        state.unmapped += unmapped[0];
        state.pushText(text);
    }
    async runFormXObject(operands, resources, fonts, state, depth, pageIndex, result) {
        if (operands.length < 1 || depth >= exports.PDF_MAX_FORM_DEPTH) {
            return;
        }
        const name = operands[operands.length - 1].asText();
        const res = this.doc.resolve(resources);
        if (res === null) {
            return;
        }
        const xobjects = this.doc.resolve(res.get('XObject'));
        if (xobjects === null || xobjects.kind !== PdfValueKind.DICT) {
            return;
        }
        const xobject = this.doc.resolve(xobjects.get(name));
        if (xobject === null || xobject.kind !== PdfValueKind.STREAM) {
            return;
        }
        if (!xobject.keyIsName('Subtype', 'Form')) {
            return;
        }
        const data = await this.doc.decodeStream(xobject);
        if (data.length === 0) {
            return;
        }
        const innerResources = xobject.get('Resources') === null
            ? resources : xobject.get('Resources');
        const innerFonts = new Map();
        await this.preloadFonts(innerResources, innerFonts);
        innerFonts.forEach((decoder, key) => {
            fonts.set(key, decoder);
        });
        await this.run(data, innerResources, fonts, state, depth + 1, pageIndex, result);
        state.newline();
    }
    skipInlineImage(lexer) {
        const data = lexer.data;
        let i = lexer.pos;
        let idAt = -1;
        while (i + 2 < data.length) {
            if ((data[i] & 0xFF) === 0x49 && (data[i + 1] & 0xFF) === 0x44) {
                const before = i === 0 ? 0x20 : (data[i - 1] & 0xFF);
                const after = i + 2 < data.length ? (data[i + 2] & 0xFF) : 0x20;
                if (isPdfWhitespace(before) && isPdfWhitespace(after)) {
                    idAt = i;
                    break;
                }
            }
            if ((data[i] & 0xFF) === 0x45 && (data[i + 1] & 0xFF) === 0x49) {
                break;
            }
            i++;
        }
        if (idAt < 0) {
            lexer.pos = data.length;
            return;
        }
        let j = idAt + 3;
        let eiAt = -1;
        while (j + 1 < data.length) {
            if ((data[j] & 0xFF) === 0x45 && (data[j + 1] & 0xFF) === 0x49) {
                const before = j === 0 ? 0x20 : (data[j - 1] & 0xFF);
                const after = j + 2 < data.length ? (data[j + 2] & 0xFF) : 0x20;
                if (isPdfWhitespace(before) && (isPdfWhitespace(after) || isPdfDelimiter(after))) {
                    eiAt = j;
                    break;
                }
            }
            j++;
        }
        lexer.pos = eiAt < 0 ? data.length : eiAt + 2;
    }
    reportUnmappedFonts(fonts, state, pageIndex, result) {
        fonts.forEach((decoder) => {
            if (decoder.decodable || decoder.reported) {
                return;
            }
            decoder.reported = true;
            if (result.fontWarnings.length < exports.PDF_MAX_WARNINGS) {
                result.fontWarnings.push('第 ' + (pageIndex + 1) + ' 页 /' + decoder.name + '：' + decoder.reason);
            }
        });
        if (state.unmapped > 0 && result.warnings.length < exports.PDF_MAX_WARNINGS) {
            result.warnings.push('第 ' + (pageIndex + 1) + ' 页有 ' + state.unmapped
                + ' 个字符因字体缺 ToUnicode 映射无法解码（已跳过，不会输出乱码）');
        }
    }
    static parseCMap(cmap) {
        const out = new Map();
        const lexer = new PdfLexer(cmap, 0);
        let mode = '';
        let stage = 0;
        let srcCode = 0;
        let lo = 0;
        let hi = 0;
        let guard = 0;
        while (lexer.pos < cmap.length && guard < 400000) {
            guard++;
            lexer.skipWhitespace();
            if (lexer.pos >= cmap.length) {
                break;
            }
            const before = lexer.pos;
            const value = lexer.readValue();
            if (lexer.pos === before) {
                lexer.pos++;
                continue;
            }
            if (value.kind === PdfValueKind.KEYWORD) {
                const word = value.textValue;
                if (word === 'beginbfchar') {
                    mode = 'bfchar';
                    stage = 0;
                }
                else if (word === 'beginbfrange') {
                    mode = 'bfrange';
                    stage = 0;
                }
                else if (word === 'endbfchar' || word === 'endbfrange') {
                    mode = '';
                    stage = 0;
                }
                continue;
            }
            if (mode === 'bfchar') {
                if (value.kind !== PdfValueKind.STRING) {
                    continue;
                }
                if (stage === 0) {
                    srcCode = PdfTextExtractor.codeFromBytes(value.bytesValue);
                    stage = 1;
                }
                else {
                    out.set(srcCode, PdfTextExtractor.unicodeFromBytes(value.bytesValue));
                    stage = 0;
                }
                continue;
            }
            if (mode === 'bfrange') {
                if (stage === 0) {
                    if (value.kind === PdfValueKind.STRING) {
                        lo = PdfTextExtractor.codeFromBytes(value.bytesValue);
                        stage = 1;
                    }
                    continue;
                }
                if (stage === 1) {
                    if (value.kind === PdfValueKind.STRING) {
                        hi = PdfTextExtractor.codeFromBytes(value.bytesValue);
                        stage = 2;
                    }
                    continue;
                }
                if (value.kind === PdfValueKind.STRING) {
                    PdfTextExtractor.fillRange(out, lo, hi, PdfTextExtractor.unicodeFromBytes(value.bytesValue));
                    stage = 0;
                    continue;
                }
                if (value.kind === PdfValueKind.ARRAY) {
                    for (let i = 0; i < value.items.length; i++) {
                        const code = lo + i;
                        if (code > hi) {
                            break;
                        }
                        const item = value.items[i];
                        if (item.kind === PdfValueKind.STRING) {
                            out.set(code, PdfTextExtractor.unicodeFromBytes(item.bytesValue));
                        }
                    }
                    stage = 0;
                    continue;
                }
                stage = 0;
                continue;
            }
        }
        return out;
    }
    static fillRange(out, lo, hi, base) {
        if (base.length === 0) {
            return;
        }
        const head = base.substring(0, base.length - 1);
        const last = base.charCodeAt(base.length - 1);
        for (let code = lo; code <= hi; code++) {
            const offset = code - lo;
            if (last + offset > 0xFFFF) {
                break;
            }
            out.set(code, head + String.fromCharCode(last + offset));
        }
    }
    static codeFromBytes(bytes) {
        let value = 0;
        for (let i = 0; i < bytes.length && i < 4; i++) {
            value = value * 256 + (bytes[i] & 0xFF);
        }
        return value;
    }
    static unicodeFromBytes(bytes) {
        if (bytes.length < 2) {
            if (bytes.length === 1) {
                return String.fromCharCode(bytes[0] & 0xFF);
            }
            return '';
        }
        let out = '';
        for (let i = 0; i + 1 < bytes.length; i += 2) {
            out += String.fromCharCode(((bytes[i] & 0xFF) << 8) | (bytes[i + 1] & 0xFF));
        }
        return out;
    }
    static cmapCodeWidth(cmap) {
        const needle = 'begincodespacerange';
        const text = Codec_1.Codec.utf8String(cmap);
        const at = text.indexOf(needle);
        if (at < 0) {
            return 2;
        }
        const lexer = new PdfLexer(cmap, at + needle.length);
        const value = lexer.readValue();
        if (value.kind === PdfValueKind.STRING && value.bytesValue.length > 0) {
            return value.bytesValue.length;
        }
        return 2;
    }
    static normalize(text) {
        if (text.length === 0) {
            return '';
        }
        let s = text;
        s = s.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '');
        s = s.replace(/\u00A0/g, ' ');
        s = s.replace(/[ \t]{2,}/g, ' ');
        s = s.replace(/ *\n */g, '\n');
        s = s.replace(/\n{3,}/g, '\n\n');
        return StringUtils_1.StringUtils.trim(s);
    }
}
exports.PdfTextExtractor = PdfTextExtractor;
PdfTextExtractor.NEWLINE_BYTES = (() => {
    const bytes = new Uint8Array(1);
    bytes[0] = 0x0A;
    return bytes;
})();
class PdfPageNode {
    constructor() {
        this.value = new PdfValue(PdfValueKind.DICT);
        this.resources = null;
    }
}
exports.PdfPageNode = PdfPageNode;
class PdfParser {
    static defaultOptions(bookUrl) {
        return {
            bookUrl: bookUrl,
            bookName: '',
            pagesPerChapter: 1,
            maxFileBytes: exports.PDF_MAX_FILE_BYTES,
            maxPages: exports.PDF_DEFAULT_MAX_PAGES,
            extractText: true,
            inflater: null
        };
    }
    static async parseFile(filePath, options) {
        const opts = PdfParser.normalizeOptions(options);
        const result = new PdfParseResult();
        const size = await FileUtils_1.FileUtils.getLength(filePath);
        result.totalLength = size;
        if (size <= 0) {
            result.error = '文件为空或不存在：' + filePath;
            result.warnings.push(result.error);
            return result;
        }
        if (size > opts.maxFileBytes) {
            result.error = 'PDF 文件 ' + size + ' 字节，超过 ' + opts.maxFileBytes
                + ' 字节上限（文本层抽取需要整份文件入内存做随机访问）';
            result.warnings.push(result.error);
            return result;
        }
        const bytes = await FileUtils_1.FileUtils.readBytes(filePath);
        if (bytes.length === 0) {
            result.error = '读取文件失败：' + filePath;
            result.warnings.push(result.error);
            return result;
        }
        return PdfParser.parseBytes(bytes, opts);
    }
    static async parseBytes(bytes, options) {
        const opts = PdfParser.normalizeOptions(options);
        const result = new PdfParseResult();
        result.totalLength = bytes.length;
        const headerVersion = PdfParser.readHeaderVersion(bytes);
        if (headerVersion.length === 0) {
            result.error = '不是 PDF 文件：找不到 %PDF- 文件头';
            result.warnings.push(result.error);
            return result;
        }
        result.pdfVersion = headerVersion;
        const inflater = opts.inflater === null ? new ZlibPdfInflater() : opts.inflater;
        const doc = new PdfDocument(bytes, inflater);
        try {
            await doc.load();
        }
        catch (e) {
            const err = e;
            result.error = 'PDF 结构解析失败：' + err.message;
            result.warnings.push(result.error);
            return result;
        }
        for (let i = 0; i < doc.warnings.length && result.warnings.length < exports.PDF_MAX_WARNINGS; i++) {
            result.warnings.push(doc.warnings[i]);
        }
        result.usedXrefStream = doc.usedXrefStream;
        result.usedObjectStream = doc.usedObjectStream;
        const encrypt = doc.resolve(doc.trailer.get('Encrypt'));
        if (encrypt !== null) {
            result.encrypted = true;
            result.error = 'PDF 已加密（/Encrypt），本解析器不实现 RC4/AES 解密，无法读取文本层';
            result.warnings.push(result.error);
            return result;
        }
        result.info = PdfParser.readInfo(doc);
        const pages = [];
        const root = doc.resolve(doc.trailer.get('Root'));
        const pagesRoot = root === null ? null : doc.resolve(root.get('Pages'));
        if (pagesRoot !== null) {
            PdfParser.collectPages(doc, pagesRoot, null, pages, 0, opts.maxPages);
        }
        if (pages.length === 0) {
            PdfParser.collectPagesByScan(doc, pages, opts.maxPages, result.warnings);
        }
        result.pageCount = pages.length;
        if (result.pageCount === 0) {
            result.error = 'PDF 里没有找到页面（页树与对象表都不可用）';
            result.warnings.push(result.error);
            return result;
        }
        if (pages.length >= opts.maxPages) {
            result.warnings.push('页数达到上限 ' + opts.maxPages + '，只解析了前 ' + pages.length + ' 页');
        }
        const extractor = new PdfTextExtractor(doc);
        if (opts.extractText) {
            for (let i = 0; i < pages.length; i++) {
                const page = pages[i];
                let text = '';
                try {
                    const contents = page.value.get('Contents');
                    text = await extractor.extractPage(contents, page.resources, i, result);
                }
                catch (e) {
                    const err = e;
                    if (result.warnings.length < exports.PDF_MAX_WARNINGS) {
                        result.warnings.push('第 ' + (i + 1) + ' 页抽文本失败：' + err.message);
                    }
                }
                result.pageTexts.push(text);
                if (text.length >= exports.PDF_MIN_TEXT_CHARS) {
                    result.textPageCount++;
                }
            }
        }
        let totalChars = 0;
        for (let i = 0; i < result.pageTexts.length; i++) {
            totalChars += result.pageTexts[i].length;
        }
        if (opts.extractText && totalChars === 0) {
            result.scanned = true;
            result.error = 'PDF 没有文本层（' + result.pageCount + ' 页全部抽不到文字，疑似扫描件/纯图片 PDF）。'
                + '本解析器不做 OCR';
            result.warnings.push(result.error);
        }
        else if (opts.extractText && result.textPageCount > 0 && result.textPageCount < result.pageCount) {
            result.warnings.push('有 ' + (result.pageCount - result.textPageCount)
                + ' 页没有文本层（扫描页或纯图片页），这些页是空的');
        }
        PdfParser.fillChapters(result, opts);
        return result;
    }
    static async readChapterContent(filePath, chapter, options) {
        const result = await PdfParser.parseFile(filePath, options);
        if (result.pageTexts.length === 0) {
            return '';
        }
        return PdfParser.pagesText(result.pageTexts, chapter.start, chapter.end);
    }
    static pagesText(pageTexts, start, end) {
        const from = Math.max(0, start);
        const to = Math.min(pageTexts.length, end);
        if (to <= from) {
            return '';
        }
        const parts = [];
        for (let i = from; i < to; i++) {
            const text = pageTexts[i];
            if (text.length > 0) {
                parts.push(text);
            }
        }
        return parts.join('\n\n');
    }
    static pagesHtml(pageTexts, start, end) {
        const text = PdfParser.pagesText(pageTexts, start, end);
        if (text.length === 0) {
            return '';
        }
        const lines = text.split('\n');
        let html = '';
        for (let i = 0; i < lines.length; i++) {
            const line = StringUtils_1.StringUtils.trim(lines[i]);
            if (line.length === 0) {
                continue;
            }
            html += '<p>' + PdfParser.escapeHtml(line) + '</p>';
        }
        return html;
    }
    static readHeaderVersion(bytes) {
        const limit = Math.min(bytes.length - 5, 1024);
        for (let i = 0; i <= limit; i++) {
            if ((bytes[i] & 0xFF) !== 0x25) {
                continue;
            }
            if ((bytes[i + 1] & 0xFF) !== 0x50 || (bytes[i + 2] & 0xFF) !== 0x44
                || (bytes[i + 3] & 0xFF) !== 0x46 || (bytes[i + 4] & 0xFF) !== 0x2D) {
                continue;
            }
            let version = '';
            for (let k = i + 5; k < bytes.length && k < i + 12; k++) {
                const code = bytes[k] & 0xFF;
                if ((code >= 48 && code <= 57) || code === 0x2E) {
                    version += String.fromCharCode(code);
                    continue;
                }
                break;
            }
            return version;
        }
        return '';
    }
    static readInfo(doc) {
        const info = new PdfDocInfo();
        const dict = doc.resolve(doc.trailer.get('Info'));
        if (dict === null) {
            return info;
        }
        const read = (key) => {
            const value = doc.resolve(dict.get(key));
            return value === null ? '' : StringUtils_1.StringUtils.trim(value.asText());
        };
        info.title = read('Title');
        info.author = read('Author');
        info.subject = read('Subject');
        info.keywords = read('Keywords');
        info.creator = read('Creator');
        info.producer = read('Producer');
        info.creationDate = read('CreationDate');
        return info;
    }
    static collectPages(doc, node, inheritedResources, out, depth, maxPages) {
        if (node === null || depth > exports.PDF_MAX_TREE_DEPTH || out.length >= maxPages) {
            return;
        }
        if (node.kind !== PdfValueKind.DICT && node.kind !== PdfValueKind.STREAM) {
            return;
        }
        const resources = node.get('Resources') !== null
            ? node.get('Resources') : inheritedResources;
        const typeName = node.get('Type') === null ? '' : node.get('Type').asText();
        if (typeName === 'Page') {
            const page = new PdfPageNode();
            page.value = node;
            page.resources = resources;
            out.push(page);
            return;
        }
        const kids = doc.resolve(node.get('Kids'));
        if (kids === null || kids.kind !== PdfValueKind.ARRAY) {
            if (node.get('Contents') !== null) {
                const page = new PdfPageNode();
                page.value = node;
                page.resources = resources;
                out.push(page);
            }
            return;
        }
        for (let i = 0; i < kids.items.length; i++) {
            if (out.length >= maxPages) {
                return;
            }
            const kidRef = kids.items[i];
            const kid = doc.resolve(kidRef);
            PdfParser.collectPages(doc, kid, resources, out, depth + 1, maxPages);
        }
    }
    static collectPagesByScan(doc, out, maxPages, warnings) {
        const nums = [];
        doc.xref.forEach((entry, num) => {
            nums.push(num);
        });
        nums.sort((a, b) => a - b);
        for (let i = 0; i < nums.length && out.length < maxPages; i++) {
            const obj = doc.getObject(nums[i]);
            if (obj === null) {
                continue;
            }
            if (!obj.keyIsName('Type', 'Page')) {
                continue;
            }
            const page = new PdfPageNode();
            page.value = obj;
            const resources = obj.get('Resources');
            page.resources = resources;
            out.push(page);
        }
        if (out.length > 0) {
            warnings.push('页树不可用，按对象号顺序兜底收集到 ' + out.length + ' 页（顺序可能与实际不同）');
        }
    }
    static fillChapters(result, opts) {
        const perChapter = opts.pagesPerChapter > 0 ? Math.trunc(opts.pagesPerChapter) : 1;
        const urlSeed = opts.bookName.length > 0 ? opts.bookName : opts.bookUrl;
        const total = result.pageCount;
        let index = 0;
        let pageIndex = 0;
        while (pageIndex < total) {
            const end = Math.min(total, pageIndex + perChapter);
            const chapter = new BookChapter_1.BookChapter();
            chapter.title = perChapter === 1
                ? exports.PDF_PAGE_TITLE_PREFIX + (pageIndex + 1) + exports.PDF_PAGE_TITLE_SUFFIX
                : exports.PDF_PAGE_TITLE_PREFIX + (pageIndex + 1) + exports.PDF_PAGE_RANGE_SEP + end + exports.PDF_PAGE_TITLE_SUFFIX;
            chapter.index = index;
            chapter.bookUrl = opts.bookUrl;
            chapter.url = (0, BookChapter_1.md5Encode16)(urlSeed + index + chapter.title);
            chapter.start = pageIndex;
            chapter.end = end;
            chapter.wordCount = StringUtils_1.StringUtils.wordCountFormat(StringUtils_1.StringUtils.countWords(PdfParser.pagesText(result.pageTexts, pageIndex, end)));
            result.chapters.push(chapter);
            index++;
            pageIndex = end;
        }
    }
    static escapeHtml(text) {
        let s = text.replace(/&/g, '&amp;');
        s = s.replace(/</g, '&lt;');
        s = s.replace(/>/g, '&gt;');
        return s;
    }
    static normalizeOptions(options) {
        const base = PdfParser.defaultOptions(options === null || options === undefined ? '' : options.bookUrl);
        if (options === null || options === undefined) {
            return base;
        }
        base.bookName = options.bookName === undefined || options.bookName === null ? '' : options.bookName;
        base.pagesPerChapter = options.pagesPerChapter !== undefined && options.pagesPerChapter > 0
            ? Math.trunc(options.pagesPerChapter) : 1;
        base.maxFileBytes = options.maxFileBytes !== undefined && options.maxFileBytes > 0
            ? options.maxFileBytes : exports.PDF_MAX_FILE_BYTES;
        base.maxPages = options.maxPages !== undefined && options.maxPages > 0
            ? Math.trunc(options.maxPages) : exports.PDF_DEFAULT_MAX_PAGES;
        base.extractText = options.extractText !== false;
        base.inflater = options.inflater === undefined ? null : options.inflater;
        return base;
    }
}
exports.PdfParser = PdfParser;
