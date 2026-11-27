"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.StringUtils = void 0;
const HTML_ENTITIES = (() => {
    const m = new Map();
    m.set('nbsp', ' ');
    m.set('amp', '&');
    m.set('lt', '<');
    m.set('gt', '>');
    m.set('quot', '"');
    m.set('apos', '\'');
    m.set('ldquo', '“');
    m.set('rdquo', '”');
    m.set('lsquo', '‘');
    m.set('rsquo', '’');
    m.set('hellip', '…');
    m.set('mdash', '—');
    m.set('ndash', '–');
    m.set('middot', '·');
    m.set('bull', '•');
    m.set('times', '×');
    m.set('divide', '÷');
    m.set('copy', '©');
    m.set('reg', '®');
    m.set('trade', '™');
    m.set('deg', '°');
    m.set('plusmn', '±');
    m.set('laquo', '«');
    m.set('raquo', '»');
    m.set('emsp', ' ');
    m.set('ensp', ' ');
    m.set('thinsp', ' ');
    m.set('zwj', '');
    m.set('zwnj', '');
    return m;
})();
const CHN_NUM_MAP = (() => {
    const m = new Map();
    const simple = '零一二三四五六七八九十';
    for (let i = 0; i <= 10; i++) {
        m.set(simple.charAt(i), i);
    }
    const formal = '〇壹贰叁肆伍陆柒捌玖拾';
    for (let i = 0; i <= 10; i++) {
        m.set(formal.charAt(i), i);
    }
    m.set('两', 2);
    m.set('百', 100);
    m.set('佰', 100);
    m.set('千', 1000);
    m.set('仟', 1000);
    m.set('万', 10000);
    m.set('亿', 100000000);
    return m;
})();
const CHN_DIGITS = '〇零一二三四五六七八九壹贰叁肆伍陆柒捌玖';
class StringUtils {
    static isEmpty(s) {
        return s === null || s === undefined || s.length === 0;
    }
    static isBlank(s) {
        if (s === null || s === undefined) {
            return true;
        }
        return StringUtils.trim(s).length === 0;
    }
    static safeTrim(s) {
        if (s === null || s === undefined) {
            return '';
        }
        return StringUtils.trim(s);
    }
    static trim(s) {
        if (s === null || s === undefined || s.length === 0) {
            return '';
        }
        const len = s.length;
        let start = 0;
        let end = len - 1;
        while (start <= end) {
            const c = s.charCodeAt(start);
            if (c > 0x20 && c !== 0x3000 && c !== 0xA0) {
                break;
            }
            start++;
        }
        while (end >= start) {
            const c = s.charCodeAt(end);
            if (c > 0x20 && c !== 0x3000 && c !== 0xA0) {
                break;
            }
            end--;
        }
        if (start > end) {
            return '';
        }
        return (start > 0 || end < len - 1) ? s.substring(start, end + 1) : s;
    }
    static toFirstCapital(str) {
        if (str === null || str === undefined || str.length === 0) {
            return '';
        }
        return str.substring(0, 1).toUpperCase() + str.substring(1);
    }
    static repeat(str, n) {
        if (n <= 0 || str.length === 0) {
            return '';
        }
        let out = '';
        for (let i = 0; i < n; i++) {
            out += str;
        }
        return out;
    }
    static removeUTFCharacters(data) {
        if (data === null || data === undefined) {
            return '';
        }
        return data.replace(/\\u([0-9a-fA-F]{4})/g, (match, hex) => {
            const code = Number.parseInt(hex, 16);
            return Number.isNaN(code) ? match : String.fromCharCode(code);
        });
    }
    static toCharStrings(text) {
        const out = [];
        if (text === null || text === undefined) {
            return out;
        }
        let i = 0;
        while (i < text.length) {
            const unit = text.charCodeAt(i);
            if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < text.length) {
                const next = text.charCodeAt(i + 1);
                if (next >= 0xDC00 && next <= 0xDFFF) {
                    out.push(text.substring(i, i + 2));
                    i += 2;
                    continue;
                }
            }
            out.push(text.charAt(i));
            i++;
        }
        return out;
    }
    static codePointLength(text) {
        return StringUtils.toCharStrings(text).length;
    }
    static memorySizeEstimate(s) {
        if (s === null || s === undefined) {
            return 0;
        }
        return 40 + 2 * s.length;
    }
    static isChinese(text) {
        if (text === null || text === undefined) {
            return false;
        }
        return /[\u4e00-\u9fa5]/.test(text);
    }
    static isAllChinese(text) {
        const s = StringUtils.trim(text);
        if (s.length === 0) {
            return false;
        }
        return /^[\u4e00-\u9fa5]+$/.test(s);
    }
    static chineseCount(text) {
        if (text === null || text === undefined || text.length === 0) {
            return 0;
        }
        const matched = text.match(/[\u4e00-\u9fa5]/g);
        return matched === null ? 0 : matched.length;
    }
    static chineseRatio(text) {
        const s = StringUtils.trim(text);
        const total = StringUtils.codePointLength(s);
        if (total === 0) {
            return 0;
        }
        return StringUtils.chineseCount(s) / total;
    }
    static countWords(text) {
        const plain = StringUtils.delHtmlTag(text);
        if (plain.length === 0) {
            return 0;
        }
        let count = 0;
        let inLatinWord = false;
        let i = 0;
        while (i < plain.length) {
            const code = plain.charCodeAt(i);
            const isCjk = StringUtils.isCjkCode(code);
            const isLatin = (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
            if (isCjk) {
                count++;
                inLatinWord = false;
                i++;
                continue;
            }
            if (isLatin) {
                if (!inLatinWord) {
                    count++;
                    inLatinWord = true;
                }
                i++;
                continue;
            }
            inLatinWord = false;
            i++;
        }
        return count;
    }
    static charCount(text) {
        const plain = StringUtils.delHtmlTag(text);
        let n = 0;
        for (let i = 0; i < plain.length; i++) {
            const c = plain.charCodeAt(i);
            if (c > 0x20 && c !== 0x3000 && c !== 0xA0) {
                n++;
            }
        }
        return n;
    }
    static wordCountFormat(words) {
        if (words <= 0) {
            return '';
        }
        if (words > 10000) {
            const wan = words / 10000;
            let text = wan.toFixed(1);
            if (text.endsWith('.0')) {
                text = text.substring(0, text.length - 2);
            }
            return text + '万字';
        }
        return words.toString() + '字';
    }
    static wordCountFormatText(wc) {
        if (wc === null || wc === undefined) {
            return '';
        }
        if (!StringUtils.isNumeric(wc)) {
            return wc;
        }
        const n = Number.parseInt(wc, 10);
        if (Number.isNaN(n)) {
            return wc;
        }
        return StringUtils.wordCountFormat(n);
    }
    static isCjkCode(code) {
        if (code >= 0x4E00 && code <= 0x9FFF) {
            return true;
        }
        if (code >= 0x3400 && code <= 0x4DBF) {
            return true;
        }
        if (code >= 0xF900 && code <= 0xFAFF) {
            return true;
        }
        if (code >= 0x3040 && code <= 0x30FF) {
            return true;
        }
        return false;
    }
    static levenshteinDistance(a, b) {
        const sa = StringUtils.toCharStrings(a === null || a === undefined ? '' : a);
        const sb = StringUtils.toCharStrings(b === null || b === undefined ? '' : b);
        const n = sa.length;
        const m = sb.length;
        if (n === 0) {
            return m;
        }
        if (m === 0) {
            return n;
        }
        let prev = new Array(m + 1);
        let cur = new Array(m + 1);
        for (let j = 0; j <= m; j++) {
            prev[j] = j;
        }
        for (let i = 1; i <= n; i++) {
            cur[0] = i;
            const ca = sa[i - 1];
            for (let j = 1; j <= m; j++) {
                const cost = ca === sb[j - 1] ? 0 : 1;
                const del = prev[j] + 1;
                const ins = cur[j - 1] + 1;
                const sub = prev[j - 1] + cost;
                let min = del < ins ? del : ins;
                if (sub < min) {
                    min = sub;
                }
                cur[j] = min;
            }
            const swap = prev;
            prev = cur;
            cur = swap;
        }
        return prev[m];
    }
    static similarity(a, b) {
        const sa = StringUtils.safeTrim(a);
        const sb = StringUtils.safeTrim(b);
        if (sa.length === 0 && sb.length === 0) {
            return 1;
        }
        if (sa === sb) {
            return 1;
        }
        const maxLen = Math.max(sa.length, sb.length);
        if (maxLen === 0) {
            return 1;
        }
        const dist = StringUtils.levenshteinDistance(sa, sb);
        const ratio = 1 - dist / maxLen;
        return ratio < 0 ? 0 : ratio;
    }
    static isSimilar(a, b, threshold) {
        return StringUtils.similarity(a, b) >= threshold;
    }
    static chapterNameKey(name) {
        let s = StringUtils.safeTrim(name);
        if (s.length === 0) {
            return '';
        }
        s = s.replace(/第[0-9零一二三四五六七八九十百千万两]+[章节卷回幕]/g, '');
        s = s.replace(/[（(【\[][^）)】\]]*[）)】\]]/g, '');
        s = s.replace(/[卷部篇]/g, '');
        s = s.replace(/[\s:：·—\-_,，。！!？?]+/g, '');
        return s;
    }
    static isSameChapterName(a, b, threshold) {
        const ka = StringUtils.chapterNameKey(a);
        const kb = StringUtils.chapterNameKey(b);
        if (ka.length === 0 || kb.length === 0) {
            return StringUtils.safeTrim(a) === StringUtils.safeTrim(b);
        }
        if (ka === kb) {
            return true;
        }
        return StringUtils.similarity(ka, kb) >= threshold;
    }
    static delHtmlTag(html) {
        if (html === null || html === undefined || html.length === 0) {
            return '';
        }
        let s = html;
        if (s.indexOf('<') < 0 && s.indexOf('&') < 0) {
            return StringUtils.collapseSpace(s);
        }
        s = s.replace(/<!--[\s\S]*?-->/g, '');
        s = s.replace(/<script[\s\S]*?<\/script>/gi, '');
        s = s.replace(/<style[\s\S]*?<\/style>/gi, '');
        s = s.replace(/<br\s*\/?>/gi, '\n');
        s = s.replace(/<\/(p|div|h[1-6]|li|tr|section|article|blockquote)>/gi, '\n');
        s = s.replace(/<(p|div|h[1-6]|li|tr|section|article|blockquote)(\s[^>]*)?>/gi, '\n');
        s = s.replace(/<[^>]*>/g, '');
        s = StringUtils.decodeHtmlEntities(s);
        return StringUtils.collapseSpace(s);
    }
    static decodeHtmlEntities(text) {
        if (text === null || text === undefined || text.indexOf('&') < 0) {
            return text;
        }
        let out = text.replace(/&#x([0-9a-fA-F]+);/g, (m, hex) => {
            const code = Number.parseInt(hex, 16);
            if (Number.isNaN(code) || code < 0 || code > 0x10FFFF) {
                return m;
            }
            return String.fromCodePoint(code);
        });
        out = out.replace(/&#(\d+);/g, (m, dec) => {
            const code = Number.parseInt(dec, 10);
            if (Number.isNaN(code) || code < 0 || code > 0x10FFFF) {
                return m;
            }
            return String.fromCodePoint(code);
        });
        out = out.replace(/&([a-zA-Z][a-zA-Z0-9]*);/g, (m, name) => {
            const hit = HTML_ENTITIES.get(name.toLowerCase());
            return hit === undefined ? m : hit;
        });
        return out;
    }
    static collapseSpace(text) {
        let s = text.replace(/[ \t\u00a0\u3000]+/g, ' ');
        s = s.replace(/\r\n?/g, '\n');
        s = s.replace(/\n{3,}/g, '\n\n');
        s = s.replace(/ *\n */g, '\n');
        return StringUtils.trim(s);
    }
    static escapeRegex(text) {
        if (text === null || text === undefined) {
            return '';
        }
        return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    }
    static quoteReplacementJs(text) {
        if (text === null || text === undefined || text.indexOf('$') < 0) {
            return text === null || text === undefined ? '' : text;
        }
        return text.replace(/\$/g, '$$$$');
    }
    static quoteBackslashJs(text) {
        if (text === null || text === undefined || text.indexOf('\\') < 0) {
            return text === null || text === undefined ? '' : text;
        }
        let out = '';
        for (let i = 0; i < text.length; i++) {
            const c = text.charAt(i);
            out += c === '\\' ? '\\\\' : c;
        }
        return out;
    }
    static escapeForJs(text) {
        if (text === null || text === undefined) {
            return '';
        }
        let s = text.replace(/\\/g, '\\\\');
        s = s.replace(/"/g, '\\"');
        s = s.replace(/'/g, '\\\'');
        s = s.replace(/\n/g, '\\n');
        s = s.replace(/\r/g, '\\r');
        s = s.replace(/\t/g, '\\t');
        s = s.replace(/\u2028/g, '\\u2028');
        s = s.replace(/\u2029/g, '\\u2029');
        return s;
    }
    static halfToFull(input) {
        if (input === null || input === undefined || input.length === 0) {
            return '';
        }
        let out = '';
        for (let i = 0; i < input.length; i++) {
            const code = input.charCodeAt(i);
            if (code === 32) {
                out += String.fromCharCode(12288);
                continue;
            }
            if (code >= 33 && code <= 126) {
                out += String.fromCharCode(code + 65248);
                continue;
            }
            out += input.charAt(i);
        }
        return out;
    }
    static fullToHalf(input) {
        if (input === null || input === undefined || input.length === 0) {
            return '';
        }
        let out = '';
        for (let i = 0; i < input.length; i++) {
            const code = input.charCodeAt(i);
            if (code === 12288) {
                out += ' ';
                continue;
            }
            if (code >= 65281 && code <= 65374) {
                out += String.fromCharCode(code - 65248);
                continue;
            }
            out += input.charAt(i);
        }
        return out;
    }
    static chineseNumToInt(chNum) {
        if (chNum === null || chNum === undefined || chNum.length === 0) {
            return -1;
        }
        const cn = StringUtils.toCharStrings(chNum);
        if (cn.length > 1) {
            let allDigits = true;
            for (let i = 0; i < cn.length; i++) {
                if (CHN_DIGITS.indexOf(cn[i]) < 0) {
                    allDigits = false;
                    break;
                }
            }
            if (allDigits) {
                let digits = '';
                for (let i = 0; i < cn.length; i++) {
                    const v = CHN_NUM_MAP.get(cn[i]);
                    if (v === undefined) {
                        return -1;
                    }
                    digits += v.toString();
                }
                const n = Number.parseInt(digits, 10);
                return Number.isNaN(n) ? -1 : n;
            }
        }
        let result = 0;
        let tmp = 0;
        let billion = 0;
        for (let i = 0; i < cn.length; i++) {
            const tmpNum = CHN_NUM_MAP.get(cn[i]);
            if (tmpNum === undefined) {
                return -1;
            }
            if (tmpNum === 100000000) {
                result += tmp;
                result *= tmpNum;
                billion = billion * 100000000 + result;
                result = 0;
                tmp = 0;
                continue;
            }
            if (tmpNum === 10000) {
                result += tmp;
                result *= tmpNum;
                tmp = 0;
                continue;
            }
            if (tmpNum >= 10) {
                if (tmp === 0) {
                    tmp = 1;
                }
                result += tmpNum * tmp;
                tmp = 0;
                continue;
            }
            if (i >= 2 && i === cn.length - 1) {
                const prev = CHN_NUM_MAP.get(cn[i - 1]);
                if (prev !== undefined && prev > 10) {
                    tmp = tmpNum * prev / 10;
                    continue;
                }
            }
            tmp = tmp * 10 + tmpNum;
        }
        result += tmp + billion;
        return result;
    }
    static stringToInt(str) {
        if (str === null || str === undefined) {
            return -1;
        }
        const num = StringUtils.fullToHalf(str).replace(/\s+/g, '');
        if (num.length === 0) {
            return -1;
        }
        const n = Number.parseInt(num, 10);
        if (!Number.isNaN(n) && /^-?[0-9]+$/.test(num)) {
            return n;
        }
        return StringUtils.chineseNumToInt(num);
    }
    static isContainNumber(text) {
        if (text === null || text === undefined) {
            return false;
        }
        return /[0-9]+/.test(text);
    }
    static isNumeric(text) {
        if (text === null || text === undefined) {
            return false;
        }
        return /^-?[0-9]+$/.test(text);
    }
    static isAbsUrl(url) {
        if (url === null || url === undefined) {
            return false;
        }
        const low = url.toLowerCase();
        return low.startsWith('http://') || low.startsWith('https://');
    }
    static isUri(uri) {
        if (uri === null || uri === undefined) {
            return false;
        }
        return uri.toLowerCase().startsWith('file://') || StringUtils.isContentScheme(uri);
    }
    static isContentScheme(uri) {
        if (uri === null || uri === undefined) {
            return false;
        }
        return uri.startsWith('content://');
    }
    static isDataUrl(text) {
        if (text === null || text === undefined) {
            return false;
        }
        return /^data:image\/.*?;base64,.*/.test(text);
    }
    static isJson(text) {
        const s = StringUtils.safeTrim(text);
        if (s.length < 2) {
            return false;
        }
        const first = s.charAt(0);
        const last = s.charAt(s.length - 1);
        return (first === '{' && last === '}') || (first === '[' && last === ']');
    }
    static isJsonObject(text) {
        const s = StringUtils.safeTrim(text);
        return s.length >= 2 && s.charAt(0) === '{' && s.charAt(s.length - 1) === '}';
    }
    static isJsonArray(text) {
        const s = StringUtils.safeTrim(text);
        return s.length >= 2 && s.charAt(0) === '[' && s.charAt(s.length - 1) === ']';
    }
    static isXml(text) {
        const s = StringUtils.safeTrim(text);
        return s.length >= 2 && s.charAt(0) === '<' && s.charAt(s.length - 1) === '>';
    }
    static isTrue(text, nullIsTrue) {
        const s = StringUtils.safeTrim(text);
        if (s.length === 0 || s.toLowerCase() === 'null') {
            return nullIsTrue;
        }
        return !/^(?:false|no|not|0|0\.0)$/i.test(s);
    }
    static splitNotBlank(text, separators) {
        const out = [];
        if (text === null || text === undefined) {
            return out;
        }
        if (separators.length === 0) {
            const one = StringUtils.trim(text);
            if (one.length > 0) {
                out.push(one);
            }
            return out;
        }
        let cur = '';
        let i = 0;
        while (i < text.length) {
            let matched = 0;
            for (let j = 0; j < separators.length; j++) {
                const sep = separators[j];
                if (sep.length > 0 && text.startsWith(sep, i)) {
                    matched = sep.length;
                    break;
                }
            }
            if (matched > 0) {
                const piece = StringUtils.trim(cur);
                if (piece.length > 0) {
                    out.push(piece);
                }
                cur = '';
                i += matched;
                continue;
            }
            cur += text.charAt(i);
            i++;
        }
        const last = StringUtils.trim(cur);
        if (last.length > 0) {
            out.push(last);
        }
        return out;
    }
    static cnCompare(a, b) {
        const sa = a === null || a === undefined ? '' : a;
        const sb = b === null || b === undefined ? '' : b;
        return sa.localeCompare(sb);
    }
    static compareByCodePoint(a, b) {
        const sa = a === null || a === undefined ? '' : a;
        const sb = b === null || b === undefined ? '' : b;
        const len = Math.min(sa.length, sb.length);
        for (let i = 0; i < len; i++) {
            const ca = sa.charCodeAt(i);
            const cb = sb.charCodeAt(i);
            if (ca !== cb) {
                return ca < cb ? -1 : 1;
            }
        }
        return sa.length - sb.length;
    }
}
exports.StringUtils = StringUtils;
