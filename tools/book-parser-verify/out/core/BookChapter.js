"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.BookChapter = exports.findUrlParamSeparator = exports.resolveAbsoluteUrl = exports.md5Encode16 = exports.md5Hex = exports.ReplaceApplyResult = exports.CHINESE_CONVERT_S2T = exports.CHINESE_CONVERT_T2S = exports.CHINESE_CONVERT_NONE = exports.CHAPTER_TITLE_RN_REGEX = void 0;
const CjkConvert_1 = require("../utils/CjkConvert");
const BaseBook_1 = require("./BaseBook");
exports.CHAPTER_TITLE_RN_REGEX = /\s*[\r\n]+\s*/g;
exports.CHINESE_CONVERT_NONE = 0;
exports.CHINESE_CONVERT_T2S = 1;
exports.CHINESE_CONVERT_S2T = 2;
class ReplaceApplyResult {
    constructor(title) {
        this.title = '';
        this.disabledRules = [];
        this.errors = [];
        this.title = title;
    }
}
exports.ReplaceApplyResult = ReplaceApplyResult;
function utf8Bytes(text) {
    const out = [];
    for (let i = 0; i < text.length; i++) {
        const cp = text.codePointAt(i);
        const code = cp === undefined ? 0 : cp;
        if (code > 0xFFFF) {
            i += 1;
        }
        if (code < 0x80) {
            out.push(code);
        }
        else if (code < 0x800) {
            out.push(0xC0 | (code >> 6));
            out.push(0x80 | (code & 0x3F));
        }
        else if (code < 0x10000) {
            out.push(0xE0 | (code >> 12));
            out.push(0x80 | ((code >> 6) & 0x3F));
            out.push(0x80 | (code & 0x3F));
        }
        else {
            out.push(0xF0 | (code >> 18));
            out.push(0x80 | ((code >> 12) & 0x3F));
            out.push(0x80 | ((code >> 6) & 0x3F));
            out.push(0x80 | (code & 0x3F));
        }
    }
    return out;
}
const MD5_SHIFT = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
];
const MD5_K = [
    3614090360, 3905402710, 606105819, 3250441966, 4118548399, 1200080426, 2821735955,
    4249261313, 1770035416, 2336552879, 4294925233, 2304563134, 1804603682, 4254626195,
    2792965006, 1236535329, 4129170786, 3225465664, 643717713, 3921069994, 3593408605, 38016083,
    3634488961, 3889429448, 568446438, 3275163606, 4107603335, 1163531501, 2850285829,
    4243563512, 1735328473, 2368359562, 4294588738, 2272392833, 1839030562, 4259657740,
    2763975236, 1272893353, 4139469664, 3200236656, 681279174, 3936430074, 3572445317, 76029189,
    3654602809, 3873151461, 530742520, 3299628645, 4096336452, 1126891415, 2878612391,
    4237533241, 1700485571, 2399980690, 4293915773, 2240044497, 1873313359, 4264355552,
    2734768916, 1309151649, 4149444226, 3174756917, 718787259, 3951481745
];
function md5Hex(text) {
    const msg = utf8Bytes(text);
    const bitLen = msg.length * 8;
    const buf = [];
    for (let i = 0; i < msg.length; i++) {
        buf.push(msg[i]);
    }
    buf.push(0x80);
    while (buf.length % 64 !== 56) {
        buf.push(0);
    }
    const lo = bitLen % 4294967296;
    const hi = Math.floor(bitLen / 4294967296);
    for (let i = 0; i < 4; i++) {
        buf.push((lo >>> (8 * i)) & 0xFF);
    }
    for (let i = 0; i < 4; i++) {
        buf.push((hi >>> (8 * i)) & 0xFF);
    }
    let a0 = 0x67452301;
    let b0 = 0xEFCDAB89;
    let c0 = 0x98BADCFE;
    let d0 = 0x10325476;
    const m = new Array(16);
    for (let off = 0; off < buf.length; off += 64) {
        for (let j = 0; j < 16; j++) {
            const p = off + j * 4;
            m[j] = (buf[p] | (buf[p + 1] << 8) | (buf[p + 2] << 16) | (buf[p + 3] << 24)) | 0;
        }
        let a = a0;
        let b = b0;
        let c = c0;
        let d = d0;
        for (let i = 0; i < 64; i++) {
            let f = 0;
            let g = 0;
            if (i < 16) {
                f = (b & c) | (~b & d);
                g = i;
            }
            else if (i < 32) {
                f = (d & b) | (~d & c);
                g = (5 * i + 1) % 16;
            }
            else if (i < 48) {
                f = b ^ c ^ d;
                g = (3 * i + 5) % 16;
            }
            else {
                f = c ^ (b | ~d);
                g = (7 * i) % 16;
            }
            const tmp = d;
            d = c;
            c = b;
            const sum = (a + f + MD5_K[i] + m[g]) | 0;
            const rot = (sum << MD5_SHIFT[i]) | (sum >>> (32 - MD5_SHIFT[i]));
            b = (b + rot) | 0;
            a = tmp;
        }
        a0 = (a0 + a) | 0;
        b0 = (b0 + b) | 0;
        c0 = (c0 + c) | 0;
        d0 = (d0 + d) | 0;
    }
    let hex = '';
    const words = [a0, b0, c0, d0];
    for (let w = 0; w < words.length; w++) {
        for (let i = 0; i < 4; i++) {
            const byteVal = (words[w] >>> (8 * i)) & 0xFF;
            hex += (byteVal < 16 ? '0' : '') + byteVal.toString(16);
        }
    }
    return hex;
}
exports.md5Hex = md5Hex;
function md5Encode16(text) {
    return md5Hex(text).substring(8, 24);
}
exports.md5Encode16 = md5Encode16;
function splitScheme(url) {
    const idx = url.indexOf('://');
    if (idx <= 0) {
        return '';
    }
    return url.substring(0, idx + 3);
}
function removeDotSegments(path) {
    const leading = path.startsWith('/');
    const trailing = path.endsWith('/');
    const segs = path.split('/');
    const out = [];
    for (let i = 0; i < segs.length; i++) {
        const s = segs[i];
        if (s === '..') {
            if (out.length > 0) {
                out.pop();
            }
        }
        else if (s !== '.' && s.length > 0) {
            out.push(s);
        }
    }
    let res = out.join('/');
    if (leading) {
        res = '/' + res;
    }
    if (trailing && res.length > 0) {
        res += '/';
    }
    return res;
}
function resolveAbsoluteUrl(baseUrl, url) {
    const rel = url.trim();
    const base = baseUrl.trim();
    if (rel.length === 0) {
        return base;
    }
    if (splitScheme(rel).length > 0) {
        return rel;
    }
    const baseScheme = splitScheme(base);
    if (baseScheme.length === 0) {
        return rel;
    }
    if (rel.startsWith('//')) {
        return baseScheme.substring(0, baseScheme.length - 2) + rel;
    }
    const restOfBase = base.substring(baseScheme.length);
    const slashInRest = restOfBase.indexOf('/');
    const authority = slashInRest < 0 ? restOfBase : restOfBase.substring(0, slashInRest);
    const basePath = slashInRest < 0 ? '' : restOfBase.substring(slashInRest);
    const qPos = basePath.search(/[?#]/);
    const basePathOnly = qPos < 0 ? basePath : basePath.substring(0, qPos);
    if (rel.startsWith('/') || rel.startsWith('?') || rel.startsWith('#')) {
        if (rel.startsWith('/')) {
            return baseScheme + authority + removeDotSegments(rel);
        }
        return baseScheme + authority + basePathOnly + rel;
    }
    const lastSlash = basePathOnly.lastIndexOf('/');
    const dir = lastSlash <= 0 ? '/' : basePathOnly.substring(0, lastSlash + 1);
    const merged = dir + rel;
    const mergedQ = merged.search(/[?#]/);
    if (mergedQ < 0) {
        return baseScheme + authority + removeDotSegments(merged);
    }
    return baseScheme + authority + removeDotSegments(merged.substring(0, mergedQ)) + merged.substring(mergedQ);
}
exports.resolveAbsoluteUrl = resolveAbsoluteUrl;
function findUrlParamSeparator(url) {
    for (let i = 0; i < url.length; i++) {
        if (url.charAt(i) === ',' && url.charAt(i + 1) === '{') {
            return i;
        }
    }
    return -1;
}
exports.findUrlParamSeparator = findUrlParamSeparator;
function replaceAllLiteral(text, pattern, replacement) {
    if (pattern.length === 0) {
        return text;
    }
    return text.split(pattern).join(replacement);
}
function padNumber(value, width) {
    let s = Math.trunc(value).toString();
    while (s.length < width) {
        s = '0' + s;
    }
    return s;
}
class BookChapter extends BaseBook_1.RuleVariableEntity {
    constructor() {
        super(...arguments);
        this.url = '';
        this.title = '';
        this.isVolume = false;
        this.tocLevel = 0;
        this.baseUrl = '';
        this.bookUrl = '';
        this.index = 0;
        this.isVip = false;
        this.isPay = false;
        this.resourceUrl = '';
        this.tag = '';
        this.wordCount = '';
        this.start = 0;
        this.end = 0;
        this.startFragmentId = '';
        this.endFragmentId = '';
        this.reviewImg = '';
        this.titleMD5 = '';
        this.variableCache = new Map();
        this.variableCacheSource = '';
        this.variableCacheValid = false;
    }
    variableMap() {
        if (!this.variableCacheValid || this.variableCacheSource !== this.variable) {
            this.variableCache = (0, BaseBook_1.parseVariableMap)(this.variable);
            this.variableCacheSource = this.variable;
            this.variableCacheValid = true;
        }
        return this.variableCache;
    }
    putVariable(key, value) {
        if (key.length === 0) {
            return false;
        }
        const map = this.variableMap();
        if (value.length > 0) {
            map.set(key, value);
        }
        this.variable = (0, BaseBook_1.serializeVariableMap)(map);
        this.variableCacheSource = this.variable;
        this.variableCacheValid = true;
        return true;
    }
    putBigVariable(key, value) {
        BaseBook_1.BigVariableHub.putChapterVariable(this.bookUrl, this.url, key, value);
    }
    getBigVariable(key) {
        return BaseBook_1.BigVariableHub.getChapterVariable(this.bookUrl, this.url, key);
    }
    equals(other) {
        return other.url === this.url;
    }
    hashCode() {
        let h = 0;
        for (let i = 0; i < this.url.length; i++) {
            h = (h * 31 + this.url.charCodeAt(i)) | 0;
        }
        return h;
    }
    primaryStr() {
        return this.bookUrl + this.url;
    }
    hasLocation() {
        return this.start > 0 || this.end > 0
            || this.startFragmentId.length > 0 || this.endFragmentId.length > 0;
    }
    getDisplayTitle(replaceRules = [], useReplace = true, chineseConvert = true, chineseConverterType = exports.CHINESE_CONVERT_NONE) {
        return this.displayTitleResult(replaceRules, useReplace, chineseConvert, chineseConverterType).title;
    }
    displayTitleResult(replaceRules = [], useReplace = true, chineseConvert = true, chineseConverterType = exports.CHINESE_CONVERT_NONE) {
        let displayTitle = this.title.replace(exports.CHAPTER_TITLE_RN_REGEX, '');
        if (chineseConvert) {
            if (chineseConverterType === exports.CHINESE_CONVERT_T2S) {
                displayTitle = (0, CjkConvert_1.chineseToSimplified)(displayTitle);
            }
            else if (chineseConverterType === exports.CHINESE_CONVERT_S2T) {
                displayTitle = (0, CjkConvert_1.chineseToTraditional)(displayTitle);
            }
        }
        const result = new ReplaceApplyResult(displayTitle);
        if (!useReplace || replaceRules.length === 0) {
            return result;
        }
        for (let i = 0; i < replaceRules.length; i++) {
            const rule = replaceRules[i];
            if (rule.pattern.length === 0) {
                continue;
            }
            if (!rule.isEnabled) {
                continue;
            }
            try {
                const replaced = rule.isRegex
                    ? displayTitle.replace(new RegExp(rule.pattern, 'g'), rule.replacement)
                    : replaceAllLiteral(displayTitle, rule.pattern, rule.replacement);
                if (replaced.trim().length > 0) {
                    displayTitle = replaced;
                }
            }
            catch (e) {
                const err = e;
                rule.isEnabled = false;
                result.disabledRules.push(rule.name);
                result.errors.push(rule.name + ': ' + err.message);
            }
        }
        result.title = displayTitle;
        return result;
    }
    getAbsoluteURL() {
        if (this.url.startsWith(this.title) && this.isVolume) {
            return this.baseUrl;
        }
        const sep = findUrlParamSeparator(this.url);
        if (sep < 0) {
            return resolveAbsoluteUrl(this.baseUrl, this.url);
        }
        const before = this.url.substring(0, sep);
        const after = this.url.substring(sep + 1);
        return resolveAbsoluteUrl(this.baseUrl, before) + ',' + after;
    }
    ensureTitleMd5() {
        if (this.titleMD5.length === 0) {
            this.titleMD5 = md5Encode16(this.title);
        }
    }
    getFileName(suffix = 'nb') {
        this.ensureTitleMd5();
        return padNumber(this.index, 5) + '-' + this.titleMD5 + '.' + suffix;
    }
    getFontName() {
        this.ensureTitleMd5();
        return padNumber(this.index, 5) + '-' + this.titleMD5 + '.ttf';
    }
}
exports.BookChapter = BookChapter;
