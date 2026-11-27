"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.UmdParser = exports.UmdParseResult = exports.UmdBookInfo = exports.ZlibUmdInflater = exports.UMD_READ_CHUNK = exports.UMD_MAX_WARNINGS = exports.UMD_MAX_CONTENT_BYTES = exports.UMD_MAX_INFLATE_BYTES = exports.UMD_FALLBACK_CHAPTER_PREFIX = exports.UMD_WHOLE_BOOK_TITLE = exports.UMD_PARAGRAPH_SEP_CODE = exports.UMD_BLOCK_START = exports.UMD_DATA_HEADER_SIZE = exports.UMD_FUNC_HEADER_SIZE = exports.UMD_ID_LICENSE_KEY = exports.UMD_ID_CDS_KEY = exports.UMD_ID_PAGE_OFFSET = exports.UMD_ID_CHAPTER_TITLES = exports.UMD_ID_CHAPTER_OFFSETS = exports.UMD_ID_COVER = exports.UMD_ID_CONTENT_END = exports.UMD_ID_FILE_END = exports.UMD_META_CONTENT_LENGTH = exports.UMD_META_RETAILER = exports.UMD_META_PUBLISHER = exports.UMD_META_GENRE = exports.UMD_META_DAY = exports.UMD_META_MONTH = exports.UMD_META_YEAR = exports.UMD_META_AUTHOR = exports.UMD_META_TITLE = exports.UMD_ID_HEADER = exports.UMD_KIND_COMIC = exports.UMD_KIND_TEXT = exports.UMD_MARKER = exports.UMD_MAGIC = void 0;
const _kit_CoreFileKit_1 = require("@kit.CoreFileKit");
const _kit_BasicServicesKit_1 = require("@kit.BasicServicesKit");
const BookChapter_1 = require("../core/BookChapter");
const Codec_1 = require("../utils/Codec");
const FileUtils_1 = require("../utils/FileUtils");
const StringUtils_1 = require("../utils/StringUtils");
exports.UMD_MAGIC = [0x89, 0x9B, 0x9A, 0xDE];
exports.UMD_MARKER = 0x23;
exports.UMD_KIND_TEXT = 0x01;
exports.UMD_KIND_COMIC = 0x02;
exports.UMD_ID_HEADER = 0x01;
exports.UMD_META_TITLE = 0x02;
exports.UMD_META_AUTHOR = 0x03;
exports.UMD_META_YEAR = 0x04;
exports.UMD_META_MONTH = 0x05;
exports.UMD_META_DAY = 0x06;
exports.UMD_META_GENRE = 0x07;
exports.UMD_META_PUBLISHER = 0x08;
exports.UMD_META_RETAILER = 0x09;
exports.UMD_META_CONTENT_LENGTH = 0x0B;
exports.UMD_ID_FILE_END = 0x0C;
exports.UMD_ID_CONTENT_END = 0x81;
exports.UMD_ID_COVER = 0x82;
exports.UMD_ID_CHAPTER_OFFSETS = 0x83;
exports.UMD_ID_CHAPTER_TITLES = 0x84;
exports.UMD_ID_PAGE_OFFSET = 0x87;
exports.UMD_ID_CDS_KEY = 0xF0;
exports.UMD_ID_LICENSE_KEY = 0xF1;
exports.UMD_FUNC_HEADER_SIZE = 5;
exports.UMD_DATA_HEADER_SIZE = 9;
exports.UMD_BLOCK_START = 0x24;
exports.UMD_PARAGRAPH_SEP_CODE = 0x2029;
exports.UMD_WHOLE_BOOK_TITLE = '全文';
exports.UMD_FALLBACK_CHAPTER_PREFIX = '第 ';
exports.UMD_MAX_INFLATE_BYTES = 64 * 1024 * 1024;
exports.UMD_MAX_CONTENT_BYTES = 256 * 1024 * 1024;
const INFLATE_INITIAL = 64 * 1024;
exports.UMD_MAX_WARNINGS = 20;
exports.UMD_READ_CHUNK = 1 << 20;
class ZlibUmdInflater {
    async inflate(data) {
        if (data.length === 0) {
            return new Uint8Array(0);
        }
        const zip = _kit_BasicServicesKit_1.zlib.createZipSync();
        const source = toArrayBufferOf(data);
        let capacity = Math.max(INFLATE_INITIAL, data.length * 4);
        while (capacity <= exports.UMD_MAX_INFLATE_BYTES) {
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
        return new Uint8Array(0);
    }
}
exports.ZlibUmdInflater = ZlibUmdInflater;
class UmdBookInfo {
    constructor() {
        this.title = '';
        this.author = '';
        this.year = '';
        this.month = '';
        this.day = '';
        this.genre = '';
        this.publisher = '';
        this.retailer = '';
        this.declaredContentLength = 0;
        this.kind = exports.UMD_KIND_TEXT;
    }
}
exports.UmdBookInfo = UmdBookInfo;
class UmdParseResult {
    constructor() {
        this.chapters = [];
        this.info = new UmdBookInfo();
        this.chapterTexts = [];
        this.content = '';
        this.contentLength = 0;
        this.blockCount = 0;
        this.coverOffset = -1;
        this.coverLength = 0;
        this.isComic = false;
        this.warnings = [];
        this.error = '';
    }
}
exports.UmdParseResult = UmdParseResult;
class UmdCursor {
    constructor(data) {
        this.pos = 0;
        this.data = data;
    }
    remaining() {
        return this.data.length - this.pos;
    }
    has(count) {
        return this.pos + count <= this.data.length;
    }
    peek() {
        if (!this.has(1)) {
            return -1;
        }
        return this.data[this.pos] & 0xFF;
    }
    peekAt(offset) {
        const at = this.pos + offset;
        if (at < 0 || at >= this.data.length) {
            return -1;
        }
        return this.data[at] & 0xFF;
    }
    skip(count) {
        this.pos += count;
        if (this.pos > this.data.length) {
            this.pos = this.data.length;
        }
    }
}
class UmdParser {
    static defaultOptions(bookUrl) {
        return {
            bookUrl: bookUrl,
            bookName: '',
            inflater: null,
            maxContentBytes: exports.UMD_MAX_CONTENT_BYTES,
            extractText: true
        };
    }
    static async parseFile(filePath, options) {
        const opts = UmdParser.normalizeOptions(options);
        const size = await FileUtils_1.FileUtils.getLength(filePath);
        if (size <= 0) {
            const empty = new UmdParseResult();
            empty.error = '文件为空或不存在：' + filePath;
            empty.warnings.push(empty.error);
            return empty;
        }
        const bytes = await UmdParser.readWholeFile(filePath, size);
        if (bytes.length === 0) {
            const failed = new UmdParseResult();
            failed.error = '读取文件失败：' + filePath;
            failed.warnings.push(failed.error);
            return failed;
        }
        return UmdParser.parseBytes(bytes, opts);
    }
    static async parseBytes(bytes, options) {
        const opts = UmdParser.normalizeOptions(options);
        const result = new UmdParseResult();
        if (bytes.length < 16) {
            result.error = '不是 UMD 文件：长度不足 16 字节';
            result.warnings.push(result.error);
            return result;
        }
        if (!UmdParser.checkMagic(bytes)) {
            result.error = '不是 UMD 文件：文件头应为 89 9B 9A DE';
            result.warnings.push(result.error);
            return result;
        }
        const cursor = new UmdCursor(bytes);
        cursor.skip(4);
        let chapterOffsetKey = '';
        let chapterTitleKey = '';
        let coverKey = '';
        let contentIndexKey = '';
        let pageOffsetKeys = [];
        let bodyEnded = false;
        let sawFileEnd = false;
        const offsets = [];
        const titles = [];
        let sawOffsets = false;
        let sawTitles = false;
        const chunks = [];
        let contentBytes = 0;
        let overLimit = false;
        while (cursor.pos < bytes.length) {
            const mark = cursor.peek();
            if (mark === exports.UMD_MARKER) {
                if (cursor.pos + exports.UMD_FUNC_HEADER_SIZE > bytes.length) {
                    result.warnings.push('文件尾部残留 ' + (bytes.length - cursor.pos) + ' 字节不完整的功能块');
                    break;
                }
                const id = cursor.peekAt(1);
                const length = cursor.peekAt(4);
                if (length < exports.UMD_FUNC_HEADER_SIZE || cursor.pos + length > bytes.length) {
                    result.warnings.push('功能块 0x' + id.toString(16) + ' 长度字段异常（' + length + '），停止解析');
                    break;
                }
                const contentStart = cursor.pos + exports.UMD_FUNC_HEADER_SIZE;
                const contentEnd = cursor.pos + length;
                if (id === exports.UMD_ID_HEADER) {
                    if (contentEnd > contentStart) {
                        result.info.kind = bytes[contentStart] & 0xFF;
                    }
                    if (result.info.kind === exports.UMD_KIND_COMIC) {
                        result.isComic = true;
                        result.error = '漫画型 UMD 不支持：正文是图片块，阅读器一期没有图片排版通道';
                        result.warnings.push(result.error);
                        return result;
                    }
                }
                else if (id >= exports.UMD_META_TITLE && id <= exports.UMD_META_RETAILER) {
                    UmdParser.applyMetaText(id, bytes, contentStart, contentEnd, result.info);
                }
                else if (id === exports.UMD_META_CONTENT_LENGTH) {
                    result.info.declaredContentLength =
                        contentEnd - contentStart >= 4 ? UmdParser.u32leAt(bytes, contentStart) : 0;
                }
                else if (id === exports.UMD_ID_CHAPTER_OFFSETS) {
                    chapterOffsetKey = UmdParser.randKeyOf(bytes, contentStart, contentEnd);
                }
                else if (id === exports.UMD_ID_CHAPTER_TITLES) {
                    chapterTitleKey = UmdParser.randKeyOf(bytes, contentStart, contentEnd);
                }
                else if (id === exports.UMD_ID_CONTENT_END) {
                    contentIndexKey = UmdParser.randKeyOf(bytes, contentStart, contentEnd);
                    bodyEnded = true;
                }
                else if (id === exports.UMD_ID_COVER) {
                    coverKey = UmdParser.randKeyOf(bytes, contentStart, contentEnd);
                }
                else if (id === exports.UMD_ID_PAGE_OFFSET) {
                    const key = UmdParser.randKeyOf(bytes, contentStart + 2, contentEnd);
                    if (key.length > 0) {
                        pageOffsetKeys.push(key);
                    }
                }
                else if (id === exports.UMD_ID_FILE_END) {
                    sawFileEnd = true;
                    cursor.pos = contentEnd;
                    break;
                }
                cursor.pos = contentEnd;
                continue;
            }
            if (mark === exports.UMD_BLOCK_START) {
                if (cursor.pos + exports.UMD_DATA_HEADER_SIZE > bytes.length) {
                    result.warnings.push('文件尾部残留 ' + (bytes.length - cursor.pos) + ' 字节不完整的数据块');
                    break;
                }
                const randVal = UmdParser.randKeyOf(bytes, cursor.pos + 1, cursor.pos + 5);
                const length = UmdParser.u32leAt(bytes, cursor.pos + 5);
                if (length < exports.UMD_DATA_HEADER_SIZE || cursor.pos + length > bytes.length) {
                    result.warnings.push('数据块长度字段异常（' + length + '），停止解析');
                    break;
                }
                const dataStart = cursor.pos + exports.UMD_DATA_HEADER_SIZE;
                const dataEnd = cursor.pos + length;
                if (chapterOffsetKey.length > 0 && randVal === chapterOffsetKey) {
                    sawOffsets = UmdParser.readChapterOffsets(bytes, dataStart, dataEnd, offsets, result.warnings);
                }
                else if (chapterTitleKey.length > 0 && randVal === chapterTitleKey) {
                    sawTitles = UmdParser.readChapterTitles(bytes, dataStart, dataEnd, titles, result.warnings);
                }
                else if (coverKey.length > 0 && randVal === coverKey) {
                    result.coverOffset = dataStart;
                    result.coverLength = dataEnd - dataStart;
                }
                else if ((contentIndexKey.length > 0 && randVal === contentIndexKey)
                    || pageOffsetKeys.indexOf(randVal) >= 0) {
                }
                else if (!bodyEnded && !overLimit) {
                    const block = await UmdParser.inflateOrWarn(bytes.subarray(dataStart, dataEnd), opts, result);
                    if (block.length > 0) {
                        if (contentBytes + block.length > opts.maxContentBytes) {
                            result.warnings.push('正文解压后超过 ' + opts.maxContentBytes + ' 字节上限，后续块已丢弃');
                            overLimit = true;
                        }
                        else {
                            chunks.push(block);
                            contentBytes += block.length;
                            result.blockCount++;
                        }
                    }
                }
                cursor.pos = dataEnd;
                continue;
            }
            cursor.skip(1);
        }
        if (!sawFileEnd && !bodyEnded && contentBytes === 0) {
            result.warnings.push('没读到正文块，也没读到文件结束标记（0x0C）：文件可能被截断或不是文本型 UMD');
        }
        result.contentLength = contentBytes;
        const merged = UmdParser.concat(chunks, contentBytes);
        if (opts.extractText && merged.length > 0) {
            result.content = UmdParser.decodeContent(merged, result.warnings);
        }
        if (result.info.declaredContentLength > 0 && contentBytes > 0
            && Math.abs(result.info.declaredContentLength - contentBytes) > 16) {
            result.warnings.push('正文实际解压 ' + contentBytes + ' 字节，与头部声明的 '
                + result.info.declaredContentLength + ' 字节不一致（可能截断或块损坏）');
        }
        UmdParser.fillChapters(result, offsets, titles, sawOffsets, sawTitles, opts, merged);
        return result;
    }
    static chapterTextAt(result, index) {
        if (index < 0 || index >= result.chapterTexts.length) {
            return '';
        }
        return result.chapterTexts[index];
    }
    static async readChapterContent(filePath, chapter, options) {
        const result = await UmdParser.parseFile(filePath, options);
        if (result.error.length > 0) {
            return '';
        }
        return UmdParser.chapterTextAt(result, chapter.index);
    }
    static async readCover(filePath, result) {
        if (result.coverLength <= 0 || result.coverOffset < 0) {
            return new Uint8Array(0);
        }
        const bytes = await UmdParser.readWholeFile(filePath, result.coverOffset + result.coverLength);
        if (bytes.length < result.coverOffset + result.coverLength) {
            return new Uint8Array(0);
        }
        return bytes.subarray(result.coverOffset, result.coverOffset + result.coverLength);
    }
    static checkMagic(bytes) {
        if (bytes.length < exports.UMD_MAGIC.length) {
            return false;
        }
        for (let i = 0; i < exports.UMD_MAGIC.length; i++) {
            if ((bytes[i] & 0xFF) !== exports.UMD_MAGIC[i]) {
                return false;
            }
        }
        return true;
    }
    static applyMetaText(id, bytes, start, end, info) {
        if (end <= start) {
            return;
        }
        const text = StringUtils_1.StringUtils.trim(UmdParser.decodeUtf16Le(bytes.subarray(start, end)));
        if (id === exports.UMD_META_TITLE) {
            info.title = text;
        }
        else if (id === exports.UMD_META_AUTHOR) {
            info.author = text;
        }
        else if (id === exports.UMD_META_YEAR) {
            info.year = text;
        }
        else if (id === exports.UMD_META_MONTH) {
            info.month = text;
        }
        else if (id === exports.UMD_META_DAY) {
            info.day = text;
        }
        else if (id === exports.UMD_META_GENRE) {
            info.genre = text;
        }
        else if (id === exports.UMD_META_PUBLISHER) {
            info.publisher = text;
        }
        else if (id === exports.UMD_META_RETAILER) {
            info.retailer = text;
        }
    }
    static randKeyOf(bytes, start, end) {
        if (end - start < 4) {
            return '';
        }
        return Codec_1.Codec.toHex(bytes.subarray(end - 4, end));
    }
    static u32leAt(bytes, at) {
        if (at + 4 > bytes.length) {
            return 0;
        }
        const b0 = bytes[at] & 0xFF;
        const b1 = bytes[at + 1] & 0xFF;
        const b2 = bytes[at + 2] & 0xFF;
        const b3 = bytes[at + 3] & 0xFF;
        return b0 + b1 * 0x100 + b2 * 0x10000 + b3 * 0x1000000;
    }
    static readChapterOffsets(bytes, start, end, out, warnings) {
        const contentLength = end - start;
        if (contentLength < 4) {
            warnings.push('章节偏移块长度异常（' + contentLength + ' 字节），按无章节表处理');
            return false;
        }
        const count = Math.trunc(contentLength / 4);
        for (let i = 0; i < count; i++) {
            out.push(UmdParser.u32leAt(bytes, start + i * 4));
        }
        if (contentLength % 4 !== 0) {
            warnings.push('章节偏移块长度不是 4 的倍数（' + contentLength + '），末尾 ' + (contentLength % 4) + ' 字节已忽略');
        }
        return out.length > 0;
    }
    static readChapterTitles(bytes, start, end, out, warnings) {
        let pos = start;
        let guard = 0;
        while (pos < end && guard < 10000) {
            guard++;
            const length = bytes[pos] & 0xFF;
            if (length === 0) {
                out.push('');
                pos++;
                if (pos >= end) {
                    break;
                }
                continue;
            }
            if (length % 2 !== 0 || pos + 1 + length > end) {
                warnings.push('章节标题块在第 ' + (out.length + 1) + ' 条处结构异常（长度字节 ' + length
                    + '），后续标题已放弃');
                break;
            }
            out.push(StringUtils_1.StringUtils.trim(UmdParser.decodeUtf16Le(bytes.subarray(pos + 1, pos + 1 + length))));
            pos += 1 + length;
        }
        return out.length > 0;
    }
    static async inflateOrWarn(compressed, opts, result) {
        if (compressed.length === 0) {
            return new Uint8Array(0);
        }
        const inflater = opts.inflater === null ? new ZlibUmdInflater() : opts.inflater;
        try {
            const out = await inflater.inflate(compressed);
            if (out.length === 0) {
                if (result.warnings.length < exports.UMD_MAX_WARNINGS) {
                    result.warnings.push('有 1 个正文块解压为空（压缩数据 ' + compressed.length + ' 字节）');
                }
                return new Uint8Array(0);
            }
            return out;
        }
        catch (e) {
            const err = e;
            if (result.warnings.length < exports.UMD_MAX_WARNINGS) {
                result.warnings.push('正文块解压失败：' + err.message + '（已跳过该块）');
            }
            return new Uint8Array(0);
        }
    }
    static fillChapters(result, offsets, titles, sawOffsets, sawTitles, opts, content) {
        const count = sawOffsets ? offsets.length : (sawTitles ? titles.length : 0);
        if (count <= 0) {
            result.warnings.push('UMD 没有章节表（0x83/0x84 段缺失），整本书按一章处理');
            const whole = opts.extractText ? UmdParser.normalizeLineBreaks(result.content) : '';
            const chapter = new BookChapter_1.BookChapter();
            chapter.title = exports.UMD_WHOLE_BOOK_TITLE;
            chapter.index = 0;
            chapter.bookUrl = opts.bookUrl;
            chapter.url = (0, BookChapter_1.md5Encode16)(UmdParser.seedOf(opts) + '0' + chapter.title);
            chapter.start = 0;
            chapter.end = result.contentLength;
            chapter.wordCount = StringUtils_1.StringUtils.wordCountFormat(StringUtils_1.StringUtils.countWords(whole));
            result.chapters.push(chapter);
            if (opts.extractText) {
                result.chapterTexts.push(whole);
            }
            return;
        }
        if (sawOffsets && !sawTitles) {
            result.warnings.push('UMD 缺少章节标题段（0x84），章节名按序号生成');
        }
        if (!sawOffsets && sawTitles) {
            result.warnings.push('UMD 缺少章节偏移段（0x83），正文无法按章切分，只给出目录');
        }
        for (let i = 0; i < count; i++) {
            const chapter = new BookChapter_1.BookChapter();
            const rawTitle = i < titles.length ? StringUtils_1.StringUtils.trim(titles[i]) : '';
            chapter.title = rawTitle.length > 0
                ? rawTitle
                : exports.UMD_FALLBACK_CHAPTER_PREFIX + (i + 1) + ' 章';
            chapter.index = i;
            chapter.bookUrl = opts.bookUrl;
            chapter.url = (0, BookChapter_1.md5Encode16)(UmdParser.seedOf(opts) + i + chapter.title);
            const start = i < offsets.length ? offsets[i] : 0;
            const end = i + 1 < offsets.length ? offsets[i + 1] : result.contentLength;
            chapter.start = start;
            chapter.end = end >= start ? end : result.contentLength;
            let text = '';
            if (opts.extractText && content.length > 0) {
                text = UmdParser.sliceChapterText(content, start, chapter.end);
                result.chapterTexts.push(text);
            }
            chapter.wordCount = StringUtils_1.StringUtils.wordCountFormat(StringUtils_1.StringUtils.countWords(text));
            result.chapters.push(chapter);
        }
    }
    static sliceChapterText(content, start, end) {
        if (end <= start || start < 0 || start >= content.length) {
            return '';
        }
        const stop = Math.min(end, content.length);
        return UmdParser.normalizeLineBreaks(UmdParser.decodeUtf16Le(content.subarray(start, stop)));
    }
    static decodeUtf16Le(bytes) {
        if (bytes.length < 2) {
            return '';
        }
        let start = 0;
        if ((bytes[0] & 0xFF) === 0xFF && (bytes[1] & 0xFF) === 0xFE) {
            start = 2;
        }
        let out = '';
        for (let i = start; i + 1 < bytes.length; i += 2) {
            const code = (bytes[i] & 0xFF) | ((bytes[i + 1] & 0xFF) << 8);
            if (code === 0) {
                continue;
            }
            out += String.fromCharCode(code);
        }
        return out;
    }
    static decodeContent(bytes, warnings) {
        if (UmdParser.looksLikeUtf16Le(bytes)) {
            let text = UmdParser.decodeUtf16Le(bytes);
            text = UmdParser.normalizeLineBreaks(text);
            return text;
        }
        warnings.push('正文不是 UTF-16LE（奇数位几乎没有 0x00），按 UTF-8 解码');
        const text = Codec_1.Codec.utf8String(bytes);
        return UmdParser.normalizeLineBreaks(text);
    }
    static looksLikeUtf16Le(bytes) {
        const limit = Math.min(bytes.length, 8192);
        if (limit < 4) {
            return true;
        }
        const units = Math.trunc(limit / 2);
        let plausible = 0;
        for (let i = 0; i < units; i++) {
            const code = (bytes[i * 2] & 0xFF) | ((bytes[i * 2 + 1] & 0xFF) << 8);
            if (UmdParser.isPlausibleCodeUnit(code)) {
                plausible++;
            }
        }
        const ratio = units === 0 ? 1 : plausible / units;
        if (ratio >= 0.85) {
            return true;
        }
        return !Codec_1.Codec.isValidUtf8(bytes.subarray(0, limit));
    }
    static isPlausibleCodeUnit(code) {
        if (code === 0x09 || code === 0x0A || code === 0x0D) {
            return true;
        }
        if (code >= 0x20 && code <= 0x7E) {
            return true;
        }
        if (code >= 0xA0 && code <= 0x24F) {
            return true;
        }
        if (code >= 0x2000 && code <= 0x206F) {
            return true;
        }
        if (code >= 0x2E80 && code <= 0x303F) {
            return true;
        }
        if (code >= 0x3040 && code <= 0x9FFF) {
            return true;
        }
        if (code >= 0xD800 && code <= 0xDFFF) {
            return true;
        }
        if (code >= 0xF900 && code <= 0xFAFF) {
            return true;
        }
        return code >= 0xFF00 && code <= 0xFFEF;
    }
    static normalizeLineBreaks(text) {
        let s = text.replace(/\u2029/g, '\n');
        s = s.replace(/\u2028/g, '\n');
        s = s.replace(/\r\n?/g, '\n');
        s = s.replace(/\n{3,}/g, '\n\n');
        return StringUtils_1.StringUtils.trim(s);
    }
    static async readWholeFile(filePath, expectedSize) {
        const size = expectedSize > 0 ? expectedSize : await FileUtils_1.FileUtils.getLength(filePath);
        if (size <= 0) {
            return new Uint8Array(0);
        }
        const out = new Uint8Array(size);
        const file = await _kit_CoreFileKit_1.fileIo.open(filePath, _kit_CoreFileKit_1.fileIo.OpenMode.READ_ONLY);
        try {
            let pos = 0;
            while (pos < size) {
                const want = Math.min(exports.UMD_READ_CHUNK, size - pos);
                const buffer = new ArrayBuffer(want);
                const readOptions = { offset: pos, length: want };
                const readLen = await _kit_CoreFileKit_1.fileIo.read(file.fd, buffer, readOptions);
                if (readLen <= 0) {
                    break;
                }
                out.set(new Uint8Array(buffer, 0, readLen), pos);
                pos += readLen;
            }
            return pos === size ? out : out.subarray(0, pos);
        }
        finally {
            try {
                await _kit_CoreFileKit_1.fileIo.close(file);
            }
            catch (e) {
            }
        }
    }
    static concat(chunks, total) {
        if (total <= 0) {
            return new Uint8Array(0);
        }
        const out = new Uint8Array(total);
        let offset = 0;
        for (let i = 0; i < chunks.length; i++) {
            const chunk = chunks[i];
            out.set(chunk, offset);
            offset += chunk.length;
        }
        return subarrayOf(out, offset);
    }
    static seedOf(opts) {
        return opts.bookName.length > 0 ? opts.bookName : opts.bookUrl;
    }
    static normalizeOptions(options) {
        const base = UmdParser.defaultOptions(options === null || options === undefined ? '' : options.bookUrl);
        if (options === null || options === undefined) {
            return base;
        }
        base.bookName = options.bookName === undefined || options.bookName === null ? '' : options.bookName;
        base.inflater = options.inflater === undefined ? null : options.inflater;
        base.maxContentBytes = options.maxContentBytes !== undefined && options.maxContentBytes > 0
            ? options.maxContentBytes : exports.UMD_MAX_CONTENT_BYTES;
        base.extractText = options.extractText !== false;
        return base;
    }
}
exports.UmdParser = UmdParser;
function toArrayBufferOf(data) {
    const buffer = new ArrayBuffer(data.length);
    const view = new Uint8Array(buffer);
    view.set(data);
    return buffer;
}
function subarrayOf(data, length) {
    if (length >= data.length) {
        return data;
    }
    return data.subarray(0, length);
}
