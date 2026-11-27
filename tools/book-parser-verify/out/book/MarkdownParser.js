"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.MarkdownParser = exports.MdWriter = exports.MdInlineOut = exports.MdChapterRange = exports.MarkdownParseResult = exports.MarkdownChapterContent = exports.MD_MAX_DATA_URI_KEEP = exports.MD_TOC_HINT = exports.MD_HEADING_VARIABLE_KEY = exports.MD_DEFAULT_MAX_CONTENT_CHARS = exports.MD_MAX_INTRO_LENGTH = exports.MD_DEFAULT_SAMPLE_BYTES = exports.MD_DEFAULT_CHUNK_SIZE = exports.MD_DEFAULT_MAX_CHAPTER_BYTES = exports.MD_PREFACE_TITLE = exports.MD_WHOLE_BOOK_TITLE = exports.MD_DEFAULT_MAX_LEVEL = exports.MD_DEFAULT_MIN_LEVEL = void 0;
const _kit_CoreFileKit_1 = require("@kit.CoreFileKit");
const BookChapter_1 = require("../core/BookChapter");
const Codec_1 = require("../utils/Codec");
const FileUtils_1 = require("../utils/FileUtils");
const StringUtils_1 = require("../utils/StringUtils");
exports.MD_DEFAULT_MIN_LEVEL = 1;
exports.MD_DEFAULT_MAX_LEVEL = 2;
exports.MD_WHOLE_BOOK_TITLE = '全文';
exports.MD_PREFACE_TITLE = '前言';
exports.MD_DEFAULT_MAX_CHAPTER_BYTES = 102400;
exports.MD_DEFAULT_CHUNK_SIZE = 512 * 1024;
exports.MD_DEFAULT_SAMPLE_BYTES = 512000;
exports.MD_MAX_INTRO_LENGTH = 500;
exports.MD_DEFAULT_MAX_CONTENT_CHARS = 4000000;
exports.MD_HEADING_VARIABLE_KEY = 'mdHeading';
exports.MD_TOC_HINT = '^#{1,2}\\s+\\S';
exports.MD_MAX_DATA_URI_KEEP = 2048;
const INLINE_MAX_DEPTH = 8;
const BLOCK_MAX_DEPTH = 8;
const ALLOWED_INLINE_HTML = /^<\/?(?:h[1-6]|p|em|strong|del|code|pre|blockquote|ul|ol|li|hr|br|a|img|span|sub|sup|b|i|s|mark)\b[^>]*\/?>$/i;
const UNSAFE_HTML_CONTAINER = /<(script|style|noscript|template|iframe|object|embed|svg|math|video|audio|canvas)\b[^>]*>[\s\S]*?<\/\1\s*>/gi;
const UNSAFE_HTML_UNCLOSED = /<(?:script|style|noscript|template|iframe|object|embed|svg|math|video|audio|canvas)\b[^>]*>[\s\S]*$/i;
const UNSAFE_HTML_TAG = /<\/?(?:script|style|noscript|template|iframe|object|embed|svg|math|video|audio|canvas)\b[^>]*\/?>/gi;
const HTML_BLOCK_START = /^ {0,3}<(?:[a-zA-Z][a-zA-Z0-9-]*|\/[a-zA-Z][a-zA-Z0-9-]*|!--|\?xml|!\[CDATA\[)/;
const HTML_BLOCK_END = /<\/(?:[a-zA-Z][a-zA-Z0-9-]*)>\s*$|^\s*$/;
const ATX_HEADING = /^ {0,3}(#{1,6})(?:[ \t]+(.*)|[ \t]*)$/;
const CLOSING_HASHES = /[ \t]+#+[ \t]*$/;
const SETEXT_UNDERLINE = /^ {0,3}(=+|-+)[ \t]*$/;
const FENCE_START = /^ {0,3}(`{3,}|~{3,})(.*)$/;
const HORIZONTAL_RULE = /^ {0,3}((?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$/;
const LIST_ITEM = /^( *)([-*+]|\d{1,9}[.)])(?:([ \t]+)(.*)|$)/;
const QUOTE_LINE = /^ {0,3}>[ \t]?(.*)$/;
const TABLE_DELIMITER = /^ {0,3}\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$/;
const LINK_DEFINITION = /^ {0,3}\[([^\]]{1,128})\]:[ \t]*(<[^>]*>|\S+)(?:[ \t]+["'(](.*)["')])?[ \t]*$/;
const FRONT_MATTER = /^---[ \t]*\r?\n[\s\S]*?\r?\n---[ \t]*(?:\r?\n|$)/;
class MarkdownChapterContent {
    constructor() {
        this.index = 0;
        this.url = '';
        this.title = '';
        this.text = '';
        this.html = '';
        this.charCount = 0;
        this.start = 0;
        this.end = 0;
    }
}
exports.MarkdownChapterContent = MarkdownChapterContent;
class MarkdownParseResult {
    constructor() {
        this.chapters = [];
        this.contents = [];
        this.charset = 'UTF-8';
        this.totalLength = 0;
        this.charCount = 0;
        this.intro = '';
        this.tocHint = exports.MD_TOC_HINT;
        this.warnings = [];
        this.error = '';
    }
}
exports.MarkdownParseResult = MarkdownParseResult;
class MdChapterRange {
    constructor(start, baseTitle, title, startsWithHeading) {
        this.start = 0;
        this.end = 0;
        this.title = '';
        this.baseTitle = '';
        this.startsWithHeading = false;
        this.subNumber = 0;
        this.charCount = 0;
        this.start = start;
        this.end = start;
        this.baseTitle = baseTitle;
        this.title = title;
        this.startsWithHeading = startsWithHeading;
    }
}
exports.MdChapterRange = MdChapterRange;
class MdScanState {
    constructor() {
        this.ranges = [];
        this.pending = null;
        this.cur = null;
        this.prefixRanges = [];
        this.prefixCur = null;
        this.prefixAdopted = false;
        this.prefixStart = -1;
        this.prefixChars = 0;
        this.prefixSample = '';
        this.inFence = false;
        this.fenceChar = 96;
        this.fenceLen = 0;
        this.inHtmlBlock = false;
        this.frontMatterChecked = false;
        this.frontMatterActive = false;
        this.lineNo = 0;
        this.totalChars = 0;
        this.blankTitleCount = 0;
        this.unclosedFenceAt = -1;
        this.carry = new Uint8Array(0);
        this.carryLen = 0;
        this.carryBase = 0;
    }
}
class MdInlineOut {
    constructor() {
        this.html = '';
        this.text = '';
    }
}
exports.MdInlineOut = MdInlineOut;
class MdWriter {
    constructor() {
        this.html = '';
        this.text = '';
    }
    textBreak() {
        if (this.text.length === 0) {
            return;
        }
        if (!this.text.endsWith('\n')) {
            this.text += '\n';
        }
        if (!this.text.endsWith('\n\n')) {
            this.text += '\n';
        }
    }
}
exports.MdWriter = MdWriter;
class MarkdownParser {
    static defaultOptions(bookUrl) {
        return {
            bookUrl: bookUrl,
            bookName: '',
            charset: '',
            minHeadingLevel: exports.MD_DEFAULT_MIN_LEVEL,
            maxHeadingLevel: exports.MD_DEFAULT_MAX_LEVEL,
            splitLongChapter: true,
            maxChapterBytes: exports.MD_DEFAULT_MAX_CHAPTER_BYTES,
            chunkSize: exports.MD_DEFAULT_CHUNK_SIZE,
            sampleBytes: exports.MD_DEFAULT_SAMPLE_BYTES,
            renderContents: true,
            maxContentChars: exports.MD_DEFAULT_MAX_CONTENT_CHARS
        };
    }
    static async parseFile(filePath, options) {
        const opts = MarkdownParser.normalizeOptions(options);
        const result = new MarkdownParseResult();
        const size = await FileUtils_1.FileUtils.getLength(filePath);
        result.totalLength = size;
        if (size <= 0) {
            result.error = '文件为空或不存在：' + filePath;
            result.warnings.push(result.error);
            return result;
        }
        const charset = await MarkdownParser.resolveCharset(filePath, opts, result.warnings);
        result.charset = charset;
        const state = new MdScanState();
        try {
            await MarkdownParser.scanFile(filePath, charset, opts, state);
        }
        catch (e) {
            const err = e;
            result.error = '扫描文件失败：' + err.message;
            result.warnings.push(result.error);
            return result;
        }
        MarkdownParser.closeLastLine(state, charset, opts);
        MarkdownParser.finishScan(state, size, opts, result.warnings);
        MarkdownParser.fillChapters(result, state, opts);
        if (opts.renderContents && result.chapters.length > 0) {
            await MarkdownParser.fillContentsFromFile(filePath, result, opts);
        }
        return result;
    }
    static parseText(markdown, options) {
        const opts = MarkdownParser.normalizeOptions(options);
        const result = new MarkdownParseResult();
        let text = markdown === null || markdown === undefined ? '' : markdown;
        if (text.charCodeAt(0) === 0xFEFF) {
            text = text.substring(1);
        }
        const charset = opts.charset.length > 0 ? Codec_1.Codec.normalizeCharsetName(opts.charset) : 'UTF-8';
        result.charset = charset;
        const bytes = Codec_1.Codec.encodeBytes(text, charset);
        result.totalLength = bytes.length;
        if (bytes.length === 0) {
            result.error = '文本内容为空';
            result.warnings.push(result.error);
            return result;
        }
        const state = new MdScanState();
        MarkdownParser.consumeChunk(state, bytes, charset, opts);
        MarkdownParser.closeLastLine(state, charset, opts);
        MarkdownParser.finishScan(state, bytes.length, opts, result.warnings);
        MarkdownParser.fillChapters(result, state, opts);
        if (opts.renderContents && result.chapters.length > 0) {
            let total = 0;
            let stopped = false;
            for (let i = 0; i < result.chapters.length; i++) {
                const chapter = result.chapters[i];
                if (stopped) {
                    break;
                }
                const slice = bytes.subarray(chapter.start, chapter.end);
                const body = MarkdownParser.chapterBody(Codec_1.Codec.decodeBytes(slice, charset), chapter);
                const content = MarkdownParser.renderChapterContent(body, chapter);
                total += content.text.length;
                if (total > opts.maxContentChars) {
                    stopped = true;
                    result.warnings.push('正文渲染到第 ' + (i + 1) + ' 章时超过 ' + opts.maxContentChars
                        + ' 字符上限，余下章节请按需调 readChapterContent()');
                }
                result.contents.push(content);
            }
        }
        return result;
    }
    static async readChapterContent(filePath, chapter, options) {
        const opts = MarkdownParser.normalizeOptions(options);
        const charset = opts.charset.length > 0
            ? Codec_1.Codec.normalizeCharsetName(opts.charset)
            : await MarkdownParser.resolveCharset(filePath, opts, []);
        const start = chapter.start;
        const end = chapter.end;
        if (end <= start) {
            return MarkdownParser.renderChapterContent('', chapter);
        }
        const bytes = await MarkdownParser.readByteRange(filePath, start, end);
        const raw = Codec_1.Codec.decodeBytes(bytes, charset);
        return MarkdownParser.renderChapterContent(MarkdownParser.chapterBody(raw, chapter), chapter);
    }
    static renderChapterContent(markdown, chapter) {
        const content = new MarkdownChapterContent();
        content.index = chapter.index;
        content.url = chapter.url;
        content.title = chapter.title;
        content.start = chapter.start;
        content.end = chapter.end;
        const writer = new MdWriter();
        MarkdownParser.renderBlocks(markdown, writer, 0);
        content.html = MarkdownParser.stripUnsafeHtml(writer.html);
        content.text = StringUtils_1.StringUtils.trim(writer.text);
        content.charCount = StringUtils_1.StringUtils.countWords(content.text);
        return content;
    }
    static toHtml(markdown) {
        const writer = new MdWriter();
        MarkdownParser.renderBlocks(markdown, writer, 0);
        return MarkdownParser.stripUnsafeHtml(writer.html);
    }
    static toPlainText(markdown) {
        const writer = new MdWriter();
        MarkdownParser.renderBlocks(markdown, writer, 0);
        return StringUtils_1.StringUtils.trim(writer.text);
    }
    static plainTextOfHtml(html) {
        if (html === null || html === undefined || html.length === 0) {
            return '';
        }
        let s = html;
        s = s.replace(UNSAFE_HTML_CONTAINER, '');
        s = s.replace(/<rt\b[^>]*>[\s\S]*?<\/rt\s*>/gi, '');
        s = s.replace(/<rp\b[^>]*>[\s\S]*?<\/rp\s*>/gi, '');
        s = s.replace(/<img\b[^>]*>/gi, (tag) => MarkdownParser.imagePlaceholderFromTag(tag));
        s = s.replace(/<br\s*\/?>/gi, '\n');
        s = s.replace(/<\/(?:p|div|h[1-6]|li|blockquote|pre|tr)>/gi, '\n');
        s = s.replace(/<(?:p|div|h[1-6]|li|blockquote|pre|tr)\b[^>]*>/gi, '\n');
        s = s.replace(/<[^>]*>/g, '');
        s = StringUtils_1.StringUtils.decodeHtmlEntities(s);
        return StringUtils_1.StringUtils.collapseSpace(s);
    }
    static async resolveCharset(filePath, opts, warnings) {
        if (opts.charset.length > 0) {
            return Codec_1.Codec.normalizeCharsetName(opts.charset);
        }
        const headBytes = opts.sampleBytes > 0 ? opts.sampleBytes : exports.MD_DEFAULT_SAMPLE_BYTES;
        const head = await FileUtils_1.FileUtils.readHead(filePath, headBytes);
        if (head.length === 0) {
            warnings.push('文件头读取失败，按 UTF-8 处理：' + filePath);
            return 'UTF-8';
        }
        const guess = Codec_1.Codec.detectCharset(head);
        if (guess.confidence < 0.6) {
            warnings.push('编码探测置信度较低（' + guess.name + '，依据 ' + guess.reason
                + '），如出现乱码请指定编码后重扫目录');
        }
        return guess.name;
    }
    static async scanFile(filePath, charset, opts, state) {
        const size = await FileUtils_1.FileUtils.getLength(filePath);
        const chunkSize = opts.chunkSize > 0 ? opts.chunkSize : exports.MD_DEFAULT_CHUNK_SIZE;
        const file = await _kit_CoreFileKit_1.fileIo.open(filePath, _kit_CoreFileKit_1.fileIo.OpenMode.READ_ONLY);
        try {
            let pos = 0;
            while (pos < size) {
                const want = Math.min(chunkSize, size - pos);
                const buffer = new ArrayBuffer(want);
                const readOptions = { offset: pos, length: want };
                const readLen = await _kit_CoreFileKit_1.fileIo.read(file.fd, buffer, readOptions);
                if (readLen <= 0) {
                    break;
                }
                const chunk = new Uint8Array(buffer, 0, readLen);
                MarkdownParser.consumeChunk(state, chunk, charset, opts);
                pos += readLen;
            }
        }
        finally {
            try {
                await _kit_CoreFileKit_1.fileIo.close(file);
            }
            catch (e) {
            }
        }
    }
    static consumeChunk(state, chunk, charset, opts) {
        if (chunk.length === 0) {
            return;
        }
        const unit = MarkdownParser.breakUnit(charset);
        const merged = new Uint8Array(state.carryLen + chunk.length);
        if (state.carryLen > 0) {
            merged.set(state.carry.subarray(0, state.carryLen), 0);
        }
        merged.set(chunk, state.carryLen);
        let lineBegin = 0;
        let i = 0;
        while (i + unit <= merged.length) {
            if (MarkdownParser.isBreakAt(merged, i, unit, charset)) {
                const lineEnd = i + unit;
                MarkdownParser.processLine(state, Codec_1.Codec.decodeBytes(merged.subarray(lineBegin, lineEnd), charset), state.carryBase + lineBegin, state.carryBase + lineEnd, opts);
                lineBegin = lineEnd;
                i = lineEnd;
                continue;
            }
            i += unit;
        }
        if (lineBegin > 0) {
            state.carry = merged.subarray(lineBegin);
            state.carryLen = merged.length - lineBegin;
            state.carryBase += lineBegin;
        }
        else {
            state.carry = merged;
            state.carryLen = merged.length;
        }
    }
    static closeLastLine(state, charset, opts) {
        if (state.carryLen <= 0) {
            return;
        }
        const tail = state.carry.subarray(0, state.carryLen);
        MarkdownParser.processLineOnly(state, Codec_1.Codec.decodeBytes(tail, charset), state.carryBase, state.carryBase + state.carryLen, opts);
        state.carryLen = 0;
        state.carry = new Uint8Array(0);
    }
    static processLineOnly(state, line, lineStart, lineEnd, opts) {
        MarkdownParser.handleLine(state, line, lineStart, lineEnd, false, exports.MD_DEFAULT_MAX_CHAPTER_BYTES, opts.minHeadingLevel, opts.maxHeadingLevel);
    }
    static processLine(state, line, lineStart, lineEnd, opts) {
        const splitLong = opts.splitLongChapter;
        const maxBytes = opts.maxChapterBytes > 0 ? opts.maxChapterBytes : exports.MD_DEFAULT_MAX_CHAPTER_BYTES;
        MarkdownParser.handleLine(state, line, lineStart, lineEnd, splitLong, maxBytes, opts.minHeadingLevel, opts.maxHeadingLevel);
    }
    static handleLine(state, rawLine, lineStart, lineEnd, splitLong, maxBytes, minLevel, maxLevel) {
        let line = rawLine;
        if (line.charCodeAt(0) === 0xFEFF) {
            line = line.substring(1);
        }
        while (line.endsWith('\n') || line.endsWith('\r')) {
            line = line.substring(0, line.length - 1);
        }
        state.lineNo++;
        const normalized = StringUtils_1.StringUtils.trim(line);
        const lineLen = line.length + 1;
        state.totalChars += lineLen;
        if (!state.frontMatterChecked) {
            state.frontMatterChecked = true;
            state.frontMatterActive = normalized === '---';
        }
        const inFrontMatter = state.frontMatterActive;
        if (state.frontMatterActive && state.lineNo > 1 && (normalized === '---' || normalized.length === 0)) {
            state.frontMatterActive = false;
        }
        if (state.inHtmlBlock) {
            if (normalized.length === 0 || HTML_BLOCK_END.test(line)) {
                state.inHtmlBlock = false;
            }
        }
        else if (!state.inFence && HTML_BLOCK_START.test(line)) {
            state.inHtmlBlock = true;
        }
        if (state.pending !== null) {
            state.cur = state.pending;
            state.pending = null;
        }
        const trimmedLeft = line.replace(/^[ \t]+/, '');
        const fenceMatch = FENCE_START.exec(line);
        if (fenceMatch !== null) {
            const marker = fenceMatch[1];
            const charCode = marker.charCodeAt(0);
            if (!state.inFence) {
                state.inFence = true;
                state.fenceChar = charCode;
                state.fenceLen = marker.length;
                state.unclosedFenceAt = lineStart;
            }
            else if (charCode === state.fenceChar && marker.length >= state.fenceLen
                && StringUtils_1.StringUtils.trim(fenceMatch[2]).length === 0) {
                state.inFence = false;
                state.unclosedFenceAt = -1;
            }
        }
        if (!state.inFence && !state.inHtmlBlock && !inFrontMatter) {
            const heading = MarkdownParser.headingLevel(line);
            if (heading >= minLevel && heading <= maxLevel) {
                const title = MarkdownParser.headingTitle(line);
                if (title.length === 0) {
                    state.blankTitleCount++;
                }
                if (title.length > 0) {
                    MarkdownParser.closeCurrent(state, lineStart);
                    if (state.ranges.length === 0) {
                        const adopted = MarkdownParser.adoptPrefixRanges(state, exports.MD_PREFACE_TITLE);
                        if (!adopted && state.prefixStart >= 0) {
                            const preface = new MdChapterRange(state.prefixStart, exports.MD_PREFACE_TITLE, exports.MD_PREFACE_TITLE, false);
                            preface.end = lineStart;
                            preface.charCount = state.prefixChars;
                            state.ranges.push(preface);
                        }
                    }
                    state.pending = new MdChapterRange(lineStart, title, title, true);
                    return;
                }
            }
        }
        if (state.cur === null) {
            if (normalized.length > 0 && !inFrontMatter) {
                if (state.prefixStart < 0) {
                    state.prefixStart = lineStart;
                }
                state.prefixChars += lineLen;
                if (state.prefixSample.length <= exports.MD_MAX_INTRO_LENGTH) {
                    state.prefixSample += line + '\n';
                }
            }
            if (splitLong) {
                let active = state.prefixCur;
                if (active === null) {
                    active = new MdChapterRange(0, exports.MD_WHOLE_BOOK_TITLE, exports.MD_WHOLE_BOOK_TITLE, false);
                    state.prefixCur = active;
                }
                active.charCount += lineLen;
                active.end = lineEnd;
                const used = lineEnd - active.start;
                if (!state.inFence && used > maxBytes && (normalized.length === 0 || used > maxBytes * 2)) {
                    const nextSub = active.subNumber === 0 ? 2 : active.subNumber + 1;
                    if (active.subNumber === 0) {
                        active.title = active.baseTitle + '(1)';
                    }
                    state.prefixRanges.push(active);
                    const fresh = new MdChapterRange(lineEnd, active.baseTitle, active.baseTitle + '(' + nextSub + ')', false);
                    fresh.subNumber = nextSub;
                    state.prefixCur = fresh;
                }
            }
            return;
        }
        const current = state.cur;
        current.charCount += lineLen;
        current.end = lineEnd;
        const usedBytes = lineEnd - current.start;
        if (splitLong && !state.inFence && usedBytes > maxBytes
            && (normalized.length === 0 || usedBytes > maxBytes * 2)) {
            const nextSub = current.subNumber === 0 ? 2 : current.subNumber + 1;
            if (current.subNumber === 0) {
                current.title = current.baseTitle + '(1)';
            }
            state.ranges.push(current);
            const fresh = new MdChapterRange(lineEnd, current.baseTitle, current.baseTitle + '(' + nextSub + ')', false);
            fresh.subNumber = nextSub;
            state.cur = fresh;
        }
    }
    static closeCurrent(state, end) {
        if (state.cur !== null) {
            state.cur.end = end;
            state.ranges.push(state.cur);
            state.cur = null;
        }
    }
    static adoptPrefixRanges(state, label) {
        if (state.prefixAdopted || state.prefixRanges.length === 0) {
            return false;
        }
        state.prefixAdopted = true;
        const active = state.prefixCur;
        if (active !== null && active.end > active.start) {
            state.prefixRanges.push(active);
        }
        const count = state.prefixRanges.length;
        for (let i = 0; i < count; i++) {
            const block = state.prefixRanges[i];
            block.title = count === 1 ? label : label + '(' + (i + 1) + ')';
            state.ranges.push(block);
        }
        state.prefixCur = null;
        return true;
    }
    static finishScan(state, totalBytes, opts, warnings) {
        if (state.pending !== null) {
            state.pending.end = totalBytes;
            state.ranges.push(state.pending);
            state.pending = null;
        }
        MarkdownParser.closeCurrent(state, totalBytes);
        if (state.ranges.length === 0 && !MarkdownParser.adoptPrefixRanges(state, exports.MD_WHOLE_BOOK_TITLE)) {
            if (totalBytes > 0) {
                const whole = new MdChapterRange(0, exports.MD_WHOLE_BOOK_TITLE, exports.MD_WHOLE_BOOK_TITLE, false);
                whole.end = totalBytes;
                whole.charCount = state.totalChars;
                state.ranges.push(whole);
                warnings.push('没有任何 ' + opts.minHeadingLevel + '~' + opts.maxHeadingLevel
                    + ' 级标题，整本书按一章处理');
            }
        }
        if (state.inFence) {
            warnings.push('围栏代码块到文件结尾仍未闭合（起始偏移 ' + Math.max(0, state.unclosedFenceAt)
                + '），其后的 # 行按代码处理、未参与切章');
        }
        if (state.blankTitleCount > 0) {
            warnings.push('有 ' + state.blankTitleCount + ' 个标题行内容为空，已跳过（不生成空标题章节）');
        }
    }
    static fillChapters(result, state, opts) {
        const urlSeed = opts.bookName.length > 0 ? opts.bookName : opts.bookUrl;
        const minLevel = opts.minHeadingLevel;
        const chapters = [];
        for (let i = 0; i < state.ranges.length; i++) {
            const range = state.ranges[i];
            if (range.end <= range.start) {
                continue;
            }
            const chapter = new BookChapter_1.BookChapter();
            chapter.title = range.title;
            chapter.start = range.start;
            chapter.end = range.end;
            chapter.index = chapters.length;
            chapter.bookUrl = opts.bookUrl;
            chapter.url = (0, BookChapter_1.md5Encode16)(urlSeed + chapter.index + chapter.title);
            chapter.wordCount = StringUtils_1.StringUtils.wordCountFormat(range.charCount);
            chapter.tocLevel = MarkdownParser.tocLevelOf(range.title, minLevel);
            if (range.startsWithHeading) {
                chapter.putVariable(exports.MD_HEADING_VARIABLE_KEY, '1');
            }
            chapters.push(chapter);
        }
        result.chapters = chapters;
        result.charCount = state.totalChars;
        let intro = StringUtils_1.StringUtils.trim(state.prefixSample);
        if (intro.length > exports.MD_MAX_INTRO_LENGTH) {
            intro = intro.substring(0, exports.MD_MAX_INTRO_LENGTH);
        }
        result.intro = intro;
    }
    static tocLevelOf(title, minLevel) {
        const level = MarkdownParser.headingLevel(title);
        if (level <= 0) {
            return 0;
        }
        const value = level - minLevel;
        return value > 0 ? value : 0;
    }
    static async fillContentsFromFile(filePath, result, opts) {
        let total = 0;
        for (let i = 0; i < result.chapters.length; i++) {
            const chapter = result.chapters[i];
            const bytes = await MarkdownParser.readByteRange(filePath, chapter.start, chapter.end);
            const raw = Codec_1.Codec.decodeBytes(bytes, result.charset);
            const body = MarkdownParser.chapterBody(raw, chapter);
            const content = MarkdownParser.renderChapterContent(body, chapter);
            total += content.text.length;
            result.contents.push(content);
            if (total > opts.maxContentChars && i + 1 < result.chapters.length) {
                result.warnings.push('正文渲染到第 ' + (i + 1) + ' 章时超过 ' + opts.maxContentChars
                    + ' 字符上限，余下 ' + (result.chapters.length - i - 1) + ' 章请按需调 readChapterContent()');
                break;
            }
        }
    }
    static chapterBody(raw, chapter) {
        let text = raw;
        if (text.charCodeAt(0) === 0xFEFF) {
            text = text.substring(1);
        }
        if (chapter.getVariable(exports.MD_HEADING_VARIABLE_KEY) === '1') {
            const nl = text.indexOf('\n');
            if (nl >= 0) {
                return text.substring(nl + 1);
            }
            return '';
        }
        return text;
    }
    static renderBlocks(markdown, writer, depth) {
        if (markdown === null || markdown === undefined || markdown.length === 0) {
            return;
        }
        if (depth > BLOCK_MAX_DEPTH) {
            MarkdownParser.emitPlainParagraph(markdown, writer);
            return;
        }
        let text = markdown;
        if (text.charCodeAt(0) === 0xFEFF) {
            text = text.substring(1);
        }
        if (depth === 0) {
            text = text.replace(FRONT_MATTER, '');
        }
        text = text.replace(/\r\n?/g, '\n');
        const lines = text.split('\n');
        const defs = MarkdownParser.collectLinkDefinitions(lines);
        let i = 0;
        while (i < lines.length) {
            const line = lines[i];
            if (StringUtils_1.StringUtils.trim(line).length === 0) {
                i++;
                continue;
            }
            if (i + 1 < lines.length && line.indexOf('|') >= 0 && TABLE_DELIMITER.test(lines[i + 1])
                && StringUtils_1.StringUtils.trim(lines[i + 1]).indexOf('-') >= 0) {
                const next = MarkdownParser.emitTable(lines, i, writer, defs);
                if (next > i) {
                    i = next;
                    continue;
                }
            }
            const fence = FENCE_START.exec(line);
            if (fence !== null) {
                i = MarkdownParser.emitFence(lines, i, fence, writer);
                continue;
            }
            const level = MarkdownParser.headingLevel(line);
            if (level > 0) {
                MarkdownParser.emitHeading(level, MarkdownParser.headingTitle(line), writer, defs);
                i++;
                continue;
            }
            if (i + 1 < lines.length && SETEXT_UNDERLINE.test(lines[i + 1])
                && StringUtils_1.StringUtils.trim(line).length > 0 && !LIST_ITEM.test(line)) {
                const marker = StringUtils_1.StringUtils.trim(lines[i + 1]);
                const setextLevel = marker.startsWith('=') ? 1 : 2;
                MarkdownParser.emitHeading(setextLevel, StringUtils_1.StringUtils.trim(line), writer, defs);
                i += 2;
                continue;
            }
            if (HORIZONTAL_RULE.test(line)) {
                writer.html += '<hr/>';
                writer.textBreak();
                i++;
                continue;
            }
            if (QUOTE_LINE.test(line)) {
                i = MarkdownParser.emitQuote(lines, i, writer, depth);
                continue;
            }
            if (LIST_ITEM.test(line)) {
                i = MarkdownParser.emitList(lines, i, writer, depth);
                continue;
            }
            if (MarkdownParser.indentWidth(line) >= 4 && !MarkdownParser.isBlankLine(line)) {
                i = MarkdownParser.emitIndentedCode(lines, i, writer);
                continue;
            }
            if (HTML_BLOCK_START.test(line)) {
                i = MarkdownParser.emitHtmlBlock(lines, i, writer);
                continue;
            }
            if (LINK_DEFINITION.test(line)) {
                i++;
                continue;
            }
            i = MarkdownParser.emitParagraph(lines, i, writer, defs);
        }
    }
    static emitParagraph(lines, from, writer, defs) {
        const parts = [];
        let i = from;
        while (i < lines.length) {
            const line = lines[i];
            if (StringUtils_1.StringUtils.trim(line).length === 0) {
                break;
            }
            if (i > from && MarkdownParser.startsNewBlock(lines, i)) {
                break;
            }
            parts.push(StringUtils_1.StringUtils.trim(line));
            i++;
        }
        const source = parts.join('\n');
        const out = new MdInlineOut();
        MarkdownParser.renderInline(source, defs, out, 0);
        if (out.html.length > 0) {
            writer.html += '<p>' + out.html + '</p>';
        }
        if (out.text.length > 0) {
            writer.text += out.text;
            writer.textBreak();
        }
        return i;
    }
    static emitPlainParagraph(text, writer) {
        const out = new MdInlineOut();
        MarkdownParser.renderInline(text, new Map(), out, INLINE_MAX_DEPTH);
        if (out.html.length > 0) {
            writer.html += '<p>' + out.html + '</p>';
        }
        if (out.text.length > 0) {
            writer.text += out.text;
            writer.textBreak();
        }
    }
    static startsNewBlock(lines, i) {
        const line = lines[i];
        if (FENCE_START.test(line) || MarkdownParser.headingLevel(line) > 0) {
            return true;
        }
        if (HORIZONTAL_RULE.test(line) || QUOTE_LINE.test(line) || LIST_ITEM.test(line)) {
            return true;
        }
        if (HTML_BLOCK_START.test(line)) {
            return true;
        }
        if (MarkdownParser.indentWidth(line) >= 4) {
            return true;
        }
        if (i + 1 < lines.length && SETEXT_UNDERLINE.test(lines[i + 1])) {
            return true;
        }
        return false;
    }
    static emitHeading(level, title, writer, defs) {
        const clean = StringUtils_1.StringUtils.trim(title.replace(CLOSING_HASHES, ''));
        if (clean.length === 0) {
            return;
        }
        const out = new MdInlineOut();
        MarkdownParser.renderInline(clean, defs, out, 0);
        const tag = 'h' + level;
        writer.html += '<' + tag + '>' + out.html + '</' + tag + '>';
        if (out.text.length > 0) {
            writer.text += out.text;
            writer.textBreak();
        }
    }
    static emitFence(lines, from, fence, writer) {
        const marker = fence[1];
        const markerChar = marker.charCodeAt(0);
        const markerLen = marker.length;
        const code = [];
        let i = from + 1;
        let closed = false;
        while (i < lines.length) {
            const line = lines[i];
            const closeMatch = FENCE_START.exec(line);
            if (closeMatch !== null) {
                const closeMarker = closeMatch[1];
                if (closeMarker.charCodeAt(0) === markerChar && closeMarker.length >= markerLen
                    && StringUtils_1.StringUtils.trim(closeMatch[2]).length === 0) {
                    closed = true;
                    i++;
                    break;
                }
            }
            code.push(line);
            i++;
        }
        if (!closed) {
            writer.textBreak();
        }
        const body = code.join('\n');
        if (StringUtils_1.StringUtils.trim(body).length > 0) {
            writer.html += '<pre><code>' + MarkdownParser.escapeHtml(body) + '</code></pre>';
            writer.text += body;
            writer.textBreak();
        }
        return i;
    }
    static emitIndentedCode(lines, from, writer) {
        const code = [];
        let i = from;
        while (i < lines.length) {
            const line = lines[i];
            if (StringUtils_1.StringUtils.trim(line).length === 0) {
                code.push('');
                i++;
                continue;
            }
            if (MarkdownParser.indentWidth(line) < 4) {
                break;
            }
            code.push(line.replace(/^(?: {4}|\t)/, ''));
            i++;
        }
        while (code.length > 0 && code[code.length - 1].length === 0) {
            code.pop();
        }
        const body = code.join('\n');
        if (body.length > 0) {
            writer.html += '<pre><code>' + MarkdownParser.escapeHtml(body) + '</code></pre>';
            writer.text += body;
            writer.textBreak();
        }
        return i;
    }
    static emitQuote(lines, from, writer, depth) {
        const inner = [];
        let i = from;
        while (i < lines.length) {
            const line = lines[i];
            const match = QUOTE_LINE.exec(line);
            if (match === null) {
                if (StringUtils_1.StringUtils.trim(line).length === 0) {
                    break;
                }
                if (inner.length > 0 && !MarkdownParser.startsNewBlock(lines, i)) {
                    inner.push(line);
                    i++;
                    continue;
                }
                break;
            }
            inner.push(match[1]);
            i++;
        }
        const innerWriter = new MdWriter();
        MarkdownParser.renderBlocks(inner.join('\n'), innerWriter, depth + 1);
        if (innerWriter.html.length > 0) {
            writer.html += '<blockquote>' + innerWriter.html + '</blockquote>';
        }
        if (innerWriter.text.length > 0) {
            writer.text += innerWriter.text;
            writer.textBreak();
        }
        return i;
    }
    static emitList(lines, from, writer, depth) {
        const first = LIST_ITEM.exec(lines[from]);
        if (first === null) {
            return from + 1;
        }
        const baseIndent = first[1].length;
        const ordered = /\d/.test(first[2]);
        let start = 1;
        if (ordered) {
            const digits = first[2].replace(/[.)]$/, '');
            const parsed = Number.parseInt(digits, 10);
            start = Number.isNaN(parsed) ? 1 : parsed;
        }
        const items = [];
        const itemMarks = [];
        let i = from;
        let looseFollow = false;
        while (i < lines.length) {
            const line = lines[i];
            const match = LIST_ITEM.exec(line);
            if (match !== null && match[1].length <= baseIndent + 1) {
                const isOrdered = /\d/.test(match[2]);
                if (isOrdered !== ordered && items.length > 0) {
                    break;
                }
                const content = match.length > 4 && match[4] !== undefined ? match[4] : '';
                items.push([content]);
                itemMarks.push(match[2]);
                i++;
                continue;
            }
            if (StringUtils_1.StringUtils.trim(line).length === 0) {
                if (i + 1 < lines.length && LIST_ITEM.test(lines[i + 1]) && items.length > 0) {
                    looseFollow = true;
                    i++;
                    continue;
                }
                break;
            }
            if (items.length === 0) {
                break;
            }
            if (MarkdownParser.indentWidth(line) > baseIndent) {
                const stripped = line.replace(/^[ \t]{0,9}/, '');
                items[items.length - 1].push(stripped);
                i++;
                continue;
            }
            break;
        }
        const htmlOpen = ordered
            ? (start > 1 ? '<ol start="' + start + '">' : '<ol>')
            : '<ul>';
        const htmlClose = ordered ? '</ol>' : '</ul>';
        let html = htmlOpen;
        for (let k = 0; k < items.length; k++) {
            const itemLines = items[k];
            const itemWriter = new MdWriter();
            MarkdownParser.renderBlocks(itemLines.join('\n'), itemWriter, depth + 1);
            let itemHtml = itemWriter.html;
            if (itemHtml.length === 0) {
                itemHtml = '<p></p>';
            }
            else if (!itemHtml.startsWith('<p>') && !itemHtml.startsWith('<ul>') && !itemHtml.startsWith('<ol>')) {
                itemHtml = '<p>' + itemHtml + '</p>';
            }
            html += '<li>' + itemHtml + '</li>';
            const bullet = ordered
                ? (start + k) + '. '
                : MarkdownParser.listBulletOf(itemMarks[k]);
            const itemText = StringUtils_1.StringUtils.trim(itemWriter.text);
            if (itemText.length > 0) {
                const lines = itemText.split('\n');
                let firstLine = true;
                for (let l = 0; l < lines.length; l++) {
                    const one = StringUtils_1.StringUtils.trim(lines[l]);
                    if (one.length === 0) {
                        continue;
                    }
                    writer.text += (firstLine ? bullet : StringUtils_1.StringUtils.repeat(' ', bullet.length)) + one + '\n';
                    firstLine = false;
                }
            }
        }
        html += htmlClose;
        if (looseFollow) {
        }
        writer.html += html;
        if (writer.text.length > 0) {
            writer.textBreak();
        }
        return i;
    }
    static listBulletOf(marker) {
        const ch = marker.charAt(0);
        if (ch === '-' || ch === '*' || ch === '+') {
            return '· ';
        }
        return '· ';
    }
    static emitTable(lines, from, writer, defs) {
        const header = MarkdownParser.splitTableRow(lines[from]);
        const aligns = MarkdownParser.tableAligns(lines[from + 1]);
        let i = from + 2;
        const rows = [];
        while (i < lines.length) {
            const line = lines[i];
            if (StringUtils_1.StringUtils.trim(line).length === 0 || line.indexOf('|') < 0) {
                break;
            }
            rows.push(MarkdownParser.splitTableRow(line));
            i++;
        }
        if (header.length === 0 && rows.length === 0) {
            return from;
        }
        MarkdownParser.emitTableRow(header, aligns, true, writer, defs);
        for (let r = 0; r < rows.length; r++) {
            MarkdownParser.emitTableRow(rows[r], aligns, false, writer, defs);
        }
        return i;
    }
    static emitTableRow(cells, aligns, strong, writer, defs) {
        if (cells.length === 0) {
            return;
        }
        let html = '<p>';
        let text = '';
        for (let c = 0; c < cells.length; c++) {
            if (c > 0) {
                html += ' | ';
                text += ' | ';
            }
            const out = new MdInlineOut();
            MarkdownParser.renderInline(cells[c], defs, out, 0);
            const align = c < aligns.length ? aligns[c] : 0;
            let cellHtml = out.html;
            if (strong) {
                cellHtml = '<strong>' + cellHtml + '</strong>';
            }
            if (align === 1) {
                cellHtml = '<span style="text-align:center">' + cellHtml + '</span>';
            }
            else if (align === 2) {
                cellHtml = '<span style="text-align:right">' + cellHtml + '</span>';
            }
            html += cellHtml;
            text += out.text;
        }
        html += '</p>';
        writer.html += html;
        if (StringUtils_1.StringUtils.trim(text).length > 0) {
            writer.text += text;
            writer.textBreak();
        }
    }
    static splitTableRow(line) {
        let s = StringUtils_1.StringUtils.trim(line);
        if (s.startsWith('|')) {
            s = s.substring(1);
        }
        if (s.endsWith('|') && !s.endsWith('\\|')) {
            s = s.substring(0, s.length - 1);
        }
        const out = [];
        let buf = '';
        for (let i = 0; i < s.length; i++) {
            const c = s.charAt(i);
            if (c === '\\' && i + 1 < s.length && s.charAt(i + 1) === '|') {
                buf += '|';
                i++;
                continue;
            }
            if (c === '|') {
                out.push(StringUtils_1.StringUtils.trim(buf));
                buf = '';
                continue;
            }
            buf += c;
        }
        out.push(StringUtils_1.StringUtils.trim(buf));
        return out;
    }
    static tableAligns(line) {
        const cells = MarkdownParser.splitTableRow(line);
        const out = [];
        for (let i = 0; i < cells.length; i++) {
            const cell = cells[i];
            const left = cell.startsWith(':');
            const right = cell.endsWith(':');
            if (left && right) {
                out.push(1);
            }
            else if (right) {
                out.push(2);
            }
            else if (left) {
                out.push(3);
            }
            else {
                out.push(0);
            }
        }
        return out;
    }
    static emitHtmlBlock(lines, from, writer) {
        const raw = [];
        let i = from;
        while (i < lines.length) {
            const line = lines[i];
            if (i > from && StringUtils_1.StringUtils.trim(line).length === 0) {
                break;
            }
            raw.push(line);
            i++;
        }
        const block = StringUtils_1.StringUtils.trim(raw.join('\n'));
        if (block.length > 0) {
            writer.html += block;
            const plain = MarkdownParser.plainTextOfHtml(block);
            if (plain.length > 0) {
                writer.text += plain;
                writer.textBreak();
            }
        }
        return i;
    }
    static collectLinkDefinitions(lines) {
        const defs = new Map();
        for (let i = 0; i < lines.length; i++) {
            const match = LINK_DEFINITION.exec(lines[i]);
            if (match !== null) {
                let url = match[2];
                if (url.startsWith('<') && url.endsWith('>')) {
                    url = url.substring(1, url.length - 1);
                }
                defs.set(match[1].toLowerCase(), url);
            }
        }
        return defs;
    }
    static renderInline(src, defs, out, depth) {
        if (src === null || src === undefined || src.length === 0) {
            return;
        }
        if (depth > INLINE_MAX_DEPTH) {
            out.html += MarkdownParser.escapeHtml(src);
            out.text += src;
            return;
        }
        const n = src.length;
        let i = 0;
        let buf = '';
        while (i < n) {
            const code = src.charCodeAt(i);
            if (code === 92) {
                if (i + 1 < n && MarkdownParser.isAsciiPunct(src.charCodeAt(i + 1))) {
                    buf += src.charAt(i + 1);
                    i += 2;
                    continue;
                }
                buf += '\\';
                i++;
                continue;
            }
            if (code === 96) {
                let run = 0;
                while (i + run < n && src.charCodeAt(i + run) === 96) {
                    run++;
                }
                const marker = src.substring(i, i + run);
                const close = src.indexOf(marker, i + run);
                if (close >= 0) {
                    let span = src.substring(i + run, close);
                    if (span.length > 1 && span.startsWith(' ') && span.endsWith(' ')) {
                        span = span.substring(1, span.length - 1);
                    }
                    span = span.replace(/\n/g, ' ');
                    MarkdownParser.flushText(buf, out);
                    buf = '';
                    out.html += '<code>' + MarkdownParser.escapeHtml(span) + '</code>';
                    out.text += span;
                    i = close + run;
                    continue;
                }
                buf += marker;
                i += run;
                continue;
            }
            if (code === 33 && i + 1 < n && src.charCodeAt(i + 1) === 91) {
                const parsed = MarkdownParser.parseLink(src, i + 1, defs, true);
                if (parsed !== null) {
                    MarkdownParser.flushText(buf, out);
                    buf = '';
                    MarkdownParser.emitImage(parsed, out);
                    i = parsed.endIndex;
                    continue;
                }
            }
            if (code === 91) {
                const parsed = MarkdownParser.parseLink(src, i, defs, false);
                if (parsed !== null) {
                    MarkdownParser.flushText(buf, out);
                    buf = '';
                    MarkdownParser.emitLink(parsed, defs, out, depth);
                    i = parsed.endIndex;
                    continue;
                }
            }
            if (code === 60) {
                const close = src.indexOf('>', i + 1);
                if (close > i) {
                    const inner = src.substring(i + 1, close);
                    if (MarkdownParser.isAutolink(inner)) {
                        MarkdownParser.flushText(buf, out);
                        buf = '';
                        const href = inner.indexOf('@') >= 0 && inner.indexOf('://') < 0
                            ? 'mailto:' + inner : inner;
                        out.html += '<a href="' + MarkdownParser.escapeAttr(href) + '">'
                            + MarkdownParser.escapeHtml(inner) + '</a>';
                        out.text += inner;
                        i = close + 1;
                        continue;
                    }
                    const tagText = src.substring(i, close + 1);
                    if (ALLOWED_INLINE_HTML.test(tagText)) {
                        MarkdownParser.flushText(buf, out);
                        buf = '';
                        out.html += tagText;
                        i = close + 1;
                        continue;
                    }
                }
                buf += '<';
                i++;
                continue;
            }
            if (code === 42 || code === 95) {
                const ch = src.charAt(i);
                const doubleBefore = i + 1 < n && src.charCodeAt(i + 1) === code;
                const prev = i > 0 ? src.charCodeAt(i - 1) : 32;
                const intrawordBlock = ch === '_' && MarkdownParser.isWordChar(prev);
                if (!intrawordBlock) {
                    const marker = doubleBefore ? ch + ch : ch;
                    const openAt = MarkdownParser.findClosingMarker(src, i + marker.length, marker);
                    if (openAt > i + marker.length) {
                        const inner = src.substring(i + marker.length, openAt);
                        if (inner.length > 0 && StringUtils_1.StringUtils.trim(inner).length > 0) {
                            MarkdownParser.flushText(buf, out);
                            buf = '';
                            const innerOut = new MdInlineOut();
                            MarkdownParser.renderInline(inner, defs, innerOut, depth + 1);
                            const tag = doubleBefore ? 'strong' : 'em';
                            out.html += '<' + tag + '>' + innerOut.html + '</' + tag + '>';
                            out.text += innerOut.text;
                            i = openAt + marker.length;
                            continue;
                        }
                    }
                }
                buf += src.charAt(i);
                i++;
                continue;
            }
            if (code === 126 && i + 1 < n && src.charCodeAt(i + 1) === 126) {
                const openAt = MarkdownParser.findClosingMarker(src, i + 2, '~~');
                if (openAt > i + 2) {
                    const inner = src.substring(i + 2, openAt);
                    MarkdownParser.flushText(buf, out);
                    buf = '';
                    const innerOut = new MdInlineOut();
                    MarkdownParser.renderInline(inner, defs, innerOut, depth + 1);
                    out.html += '<del>' + innerOut.html + '</del>';
                    out.text += innerOut.text;
                    i = openAt + 2;
                    continue;
                }
            }
            if (code === 38) {
                const entity = MarkdownParser.matchEntity(src, i);
                if (entity.length > 0) {
                    MarkdownParser.flushText(buf, out);
                    buf = '';
                    out.html += entity;
                    out.text += StringUtils_1.StringUtils.decodeHtmlEntities(entity);
                    i += entity.length;
                    continue;
                }
                buf += '&';
                i++;
                continue;
            }
            if (code === 10) {
                MarkdownParser.flushText(buf, out);
                buf = '';
                out.html += '<br/>';
                out.text += '\n';
                i++;
                continue;
            }
            buf += src.charAt(i);
            i++;
        }
        MarkdownParser.flushText(buf, out);
    }
    static flushText(buf, out) {
        if (buf.length === 0) {
            return;
        }
        out.html += MarkdownParser.escapeHtml(buf);
        out.text += buf;
    }
    static emitImage(link, out) {
        const src = link.url;
        const alt = link.label;
        if (src.length === 0) {
            return;
        }
        let srcAttr = src;
        if (src.startsWith('data:') && src.length > exports.MD_MAX_DATA_URI_KEEP) {
            srcAttr = src.substring(0, exports.MD_MAX_DATA_URI_KEEP);
        }
        out.html += '<img src="' + MarkdownParser.escapeAttr(srcAttr) + '" alt="'
            + MarkdownParser.escapeAttr(alt) + '"/>';
        const label = alt.length > 0 ? alt : src;
        out.text += '[图片: ' + label + ']';
    }
    static emitLink(link, defs, out, depth) {
        const innerOut = new MdInlineOut();
        MarkdownParser.renderInline(link.label, defs, innerOut, depth + 1);
        if (link.url.length === 0) {
            out.html += innerOut.html;
            out.text += innerOut.text;
            return;
        }
        out.html += '<a href="' + MarkdownParser.escapeAttr(link.url) + '">' + innerOut.html + '</a>';
        out.text += innerOut.text;
    }
    static parseLink(src, start, defs, isImage) {
        const n = src.length;
        if (start >= n || src.charCodeAt(start) !== 91) {
            return null;
        }
        let depth = 0;
        let i = start;
        let close = -1;
        while (i < n) {
            const c = src.charCodeAt(i);
            if (c === 92) {
                i += 2;
                continue;
            }
            if (c === 91) {
                depth++;
            }
            else if (c === 93) {
                depth--;
                if (depth === 0) {
                    close = i;
                    break;
                }
            }
            i++;
        }
        if (close < 0) {
            return null;
        }
        const label = src.substring(start + 1, close);
        const after = close + 1;
        if (after < n && src.charCodeAt(after) === 40) {
            let j = after + 1;
            let parenDepth = 1;
            let urlEnd = -1;
            while (j < n) {
                const c = src.charCodeAt(j);
                if (c === 92) {
                    j += 2;
                    continue;
                }
                if (c === 40) {
                    parenDepth++;
                }
                else if (c === 41) {
                    parenDepth--;
                    if (parenDepth === 0) {
                        urlEnd = j;
                        break;
                    }
                }
                j++;
            }
            if (urlEnd < 0) {
                return null;
            }
            let inner = StringUtils_1.StringUtils.trim(src.substring(after + 1, urlEnd));
            let url = inner;
            const spaceAt = MarkdownParser.firstSpaceOutsideAngle(inner);
            if (spaceAt > 0) {
                url = inner.substring(0, spaceAt);
            }
            if (url.startsWith('<') && url.endsWith('>')) {
                url = url.substring(1, url.length - 1);
            }
            url = MarkdownParser.unescapeUrl(url);
            return new MdLinkParse(label, url, urlEnd + 1, isImage);
        }
        if (after < n && src.charCodeAt(after) === 91) {
            const refClose = src.indexOf(']', after + 1);
            if (refClose > after) {
                let id = src.substring(after + 1, refClose);
                if (id.length === 0) {
                    id = label;
                }
                const hit = defs.get(id.toLowerCase());
                const url = hit === undefined ? '' : hit;
                return new MdLinkParse(label, url, refClose + 1, isImage);
            }
        }
        const hit = defs.get(label.toLowerCase());
        if (hit !== undefined) {
            return new MdLinkParse(label, hit, after, isImage);
        }
        return null;
    }
    static firstSpaceOutsideAngle(text) {
        let inAngle = false;
        for (let i = 0; i < text.length; i++) {
            const c = text.charAt(i);
            if (c === '<') {
                inAngle = true;
            }
            else if (c === '>') {
                inAngle = false;
            }
            else if (!inAngle && (c === ' ' || c === '\t' || c === '\n')) {
                return i;
            }
        }
        return -1;
    }
    static unescapeUrl(url) {
        let out = '';
        for (let i = 0; i < url.length; i++) {
            const c = url.charAt(i);
            if (c === '\\' && i + 1 < url.length) {
                out += url.charAt(i + 1);
                i++;
                continue;
            }
            out += c;
        }
        return out;
    }
    static findClosingMarker(src, from, marker) {
        let i = from;
        while (i < src.length) {
            const at = src.indexOf(marker, i);
            if (at < 0) {
                return -1;
            }
            const before = src.charAt(at - 1);
            const after = at + marker.length < src.length ? src.charAt(at + marker.length) : ' ';
            const innerOk = StringUtils_1.StringUtils.trim(src.substring(from, at)).length > 0;
            if (innerOk && before !== ' ' && before !== '\n' && after !== marker.charAt(0)) {
                return at;
            }
            i = at + marker.length;
        }
        return -1;
    }
    static matchEntity(src, at) {
        const semi = src.indexOf(';', at + 1);
        if (semi < 0 || semi - at > 12) {
            return '';
        }
        const body = src.substring(at + 1, semi);
        if (body.length === 0) {
            return '';
        }
        if (body.charAt(0) === '#') {
            const digits = body.substring(1);
            if (digits.length === 0) {
                return '';
            }
            const isHex = digits.charAt(0) === 'x' || digits.charAt(0) === 'X';
            const value = isHex ? digits.substring(1) : digits;
            if (!/^[0-9a-fA-F]+$/.test(value)) {
                return '';
            }
            return src.substring(at, semi + 1);
        }
        if (!/^[a-zA-Z][a-zA-Z0-9]*$/.test(body)) {
            return '';
        }
        return src.substring(at, semi + 1);
    }
    static isAutolink(inner) {
        if (/^(?:https?|ftp|mailto):/i.test(inner)) {
            return true;
        }
        return /^[^\s@<>]+@[^\s@<>]+\.[a-zA-Z]{2,}$/.test(inner);
    }
    static isAsciiPunct(code) {
        if (code >= 33 && code <= 47) {
            return true;
        }
        if (code >= 58 && code <= 64) {
            return true;
        }
        if (code >= 91 && code <= 96) {
            return true;
        }
        return code >= 123 && code <= 126;
    }
    static isWordChar(code) {
        if ((code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122)) {
            return true;
        }
        return code === 95;
    }
    static indentWidth(line) {
        let width = 0;
        for (let i = 0; i < line.length; i++) {
            const c = line.charAt(i);
            if (c === ' ') {
                width++;
                continue;
            }
            if (c === '\t') {
                width += 4;
                continue;
            }
            break;
        }
        return width;
    }
    static isBlankLine(line) {
        return StringUtils_1.StringUtils.trim(line).length === 0;
    }
    static headingLevel(line) {
        const match = ATX_HEADING.exec(line);
        if (match === null) {
            return 0;
        }
        return match[1].length;
    }
    static headingTitle(line) {
        const match = ATX_HEADING.exec(line);
        if (match === null) {
            return '';
        }
        const body = match[2] === undefined ? '' : match[2];
        return StringUtils_1.StringUtils.trim(body.replace(CLOSING_HASHES, ''));
    }
    static escapeHtml(text) {
        if (text === null || text === undefined || text.length === 0) {
            return '';
        }
        let s = text.replace(/&/g, '&amp;');
        s = s.replace(/</g, '&lt;');
        s = s.replace(/>/g, '&gt;');
        return s;
    }
    static escapeAttr(text) {
        return MarkdownParser.escapeHtml(text).replace(/"/g, '&quot;');
    }
    static stripUnsafeHtml(html) {
        if (html === null || html === undefined || html.length === 0) {
            return '';
        }
        let s = html.replace(UNSAFE_HTML_CONTAINER, '');
        s = s.replace(UNSAFE_HTML_UNCLOSED, '');
        s = s.replace(UNSAFE_HTML_TAG, '');
        return s;
    }
    static imagePlaceholderFromTag(tag) {
        const srcMatch = /src\s*=\s*"([^"]*)"/i.exec(tag);
        const altMatch = /alt\s*=\s*"([^"]*)"/i.exec(tag);
        const src = srcMatch === null ? '' : srcMatch[1];
        const alt = altMatch === null ? '' : altMatch[1];
        const label = alt.length > 0 ? alt : src;
        if (label.length === 0) {
            return '';
        }
        return '[图片: ' + label + ']';
    }
    static breakUnit(charset) {
        const upper = charset.toUpperCase();
        return upper.indexOf('UTF-16') === 0 ? 2 : 1;
    }
    static isBreakAt(data, index, unit, charset) {
        if (unit === 1) {
            return data[index] === 0x0A;
        }
        const upper = charset.toUpperCase();
        if (upper.endsWith('BE')) {
            return data[index] === 0x00 && data[index + 1] === 0x0A;
        }
        return data[index] === 0x0A && data[index + 1] === 0x00;
    }
    static async readByteRange(filePath, start, end) {
        const total = end - start;
        if (total <= 0) {
            return new Uint8Array(0);
        }
        const file = await _kit_CoreFileKit_1.fileIo.open(filePath, _kit_CoreFileKit_1.fileIo.OpenMode.READ_ONLY);
        try {
            const out = new Uint8Array(total);
            let pos = start;
            let offset = 0;
            while (pos < end) {
                const want = Math.min(exports.MD_DEFAULT_CHUNK_SIZE, end - pos);
                const buffer = new ArrayBuffer(want);
                const readOptions = { offset: pos, length: want };
                const readLen = await _kit_CoreFileKit_1.fileIo.read(file.fd, buffer, readOptions);
                if (readLen <= 0) {
                    break;
                }
                out.set(new Uint8Array(buffer, 0, readLen), offset);
                offset += readLen;
                pos += readLen;
            }
            return offset === total ? out : out.subarray(0, offset);
        }
        finally {
            try {
                await _kit_CoreFileKit_1.fileIo.close(file);
            }
            catch (e) {
            }
        }
    }
    static normalizeOptions(options) {
        const base = MarkdownParser.defaultOptions(options === null || options === undefined ? '' : options.bookUrl);
        if (options === null || options === undefined) {
            return base;
        }
        base.bookName = options.bookName === undefined || options.bookName === null ? '' : options.bookName;
        base.charset = options.charset === undefined || options.charset === null ? '' : options.charset;
        base.minHeadingLevel = MarkdownParser.clampLevel(options.minHeadingLevel, exports.MD_DEFAULT_MIN_LEVEL);
        base.maxHeadingLevel = MarkdownParser.clampLevel(options.maxHeadingLevel, exports.MD_DEFAULT_MAX_LEVEL);
        if (base.maxHeadingLevel < base.minHeadingLevel) {
            base.maxHeadingLevel = base.minHeadingLevel;
        }
        base.splitLongChapter = options.splitLongChapter !== false;
        base.maxChapterBytes = options.maxChapterBytes !== undefined && options.maxChapterBytes > 0
            ? options.maxChapterBytes : exports.MD_DEFAULT_MAX_CHAPTER_BYTES;
        base.chunkSize = options.chunkSize !== undefined && options.chunkSize > 0
            ? options.chunkSize : exports.MD_DEFAULT_CHUNK_SIZE;
        base.sampleBytes = options.sampleBytes !== undefined && options.sampleBytes > 0
            ? options.sampleBytes : exports.MD_DEFAULT_SAMPLE_BYTES;
        base.renderContents = options.renderContents !== false;
        base.maxContentChars = options.maxContentChars !== undefined && options.maxContentChars > 0
            ? options.maxContentChars : exports.MD_DEFAULT_MAX_CONTENT_CHARS;
        return base;
    }
    static clampLevel(value, fallback) {
        if (value === undefined || value === null || Number.isNaN(value)) {
            return fallback;
        }
        const v = Math.trunc(value);
        if (v < 1) {
            return 1;
        }
        if (v > 6) {
            return 6;
        }
        return v;
    }
}
exports.MarkdownParser = MarkdownParser;
class MdLinkParse {
    constructor(label, url, endIndex, isImage) {
        this.label = '';
        this.url = '';
        this.endIndex = 0;
        this.isImage = false;
        this.label = label;
        this.url = url;
        this.endIndex = endIndex;
        this.isImage = isImage;
    }
}
