"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Codec = void 0;
const _kit_ArkTS_1 = require("@kit.ArkTS");
const _kit_CryptoArchitectureKit_1 = require("@kit.CryptoArchitectureKit");
const HEX_UPPER = '0123456789ABCDEF';
const HEX_LOWER = '0123456789abcdef';
const URI_SAFE_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~!$&'()*+,;=:@/?";
const COMPONENT_SAFE_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()";
const UNEXPECTED_SUFFIX = ['php', 'html'];
class Codec {
    static utf8Bytes(text) {
        const encoder = new _kit_ArkTS_1.util.TextEncoder();
        return encoder.encodeInto(text);
    }
    static utf8String(bytes) {
        if (bytes.length === 0) {
            return '';
        }
        const decoder = _kit_ArkTS_1.util.TextDecoder.create('utf-8');
        return decoder.decodeToString(bytes);
    }
    static toHex(bytes) {
        return Codec.bytesToHex(bytes, false);
    }
    static toHexUpper(bytes) {
        return Codec.bytesToHex(bytes, true);
    }
    static bytesToHex(bytes, upper) {
        const table = upper ? HEX_UPPER : HEX_LOWER;
        let out = '';
        for (let i = 0; i < bytes.length; i++) {
            const v = bytes[i] & 0xFF;
            out += table.charAt(v >> 4) + table.charAt(v & 0x0F);
        }
        return out;
    }
    static fromHex(hex) {
        let src = hex;
        if (src.startsWith('0x') || src.startsWith('0X')) {
            src = src.substring(2);
        }
        if (src.length % 2 !== 0) {
            src = '0' + src;
        }
        const out = new Uint8Array(src.length / 2);
        for (let i = 0; i < out.length; i++) {
            const hi = Codec.hexValue(src.charCodeAt(i * 2));
            const lo = Codec.hexValue(src.charCodeAt(i * 2 + 1));
            out[i] = ((hi << 4) | lo) & 0xFF;
        }
        return out;
    }
    static isHex(text) {
        if (text.length === 0) {
            return false;
        }
        for (let i = 0; i < text.length; i++) {
            if (Codec.hexValue(text.charCodeAt(i)) < 0) {
                return false;
            }
        }
        return true;
    }
    static hexValue(code) {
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
    static base64Encode(text) {
        return Codec.base64EncodeBytes(Codec.utf8Bytes(text));
    }
    static base64EncodeBytes(bytes) {
        if (bytes.length === 0) {
            return '';
        }
        const helper = new _kit_ArkTS_1.util.Base64Helper();
        return helper.encodeToStringSync(bytes, _kit_ArkTS_1.util.Type.BASIC);
    }
    static base64Decode(text) {
        const bytes = Codec.base64DecodeBytes(text);
        return Codec.utf8String(bytes);
    }
    static base64DecodeBytes(text) {
        let src = text;
        if (src.indexOf('\n') >= 0 || src.indexOf('\r') >= 0 || src.indexOf(' ') >= 0 || src.indexOf('\t') >= 0) {
            src = src.replace(/[\s]/g, '');
        }
        if (src.length === 0) {
            return new Uint8Array(0);
        }
        const urlSafe = src.indexOf('-') >= 0 || src.indexOf('_') >= 0;
        const rem = src.length % 4;
        if (rem === 2) {
            src += '==';
        }
        else if (rem === 3) {
            src += '=';
        }
        const helper = new _kit_ArkTS_1.util.Base64Helper();
        const type = urlSafe ? _kit_ArkTS_1.util.Type.BASIC_URL_SAFE : _kit_ArkTS_1.util.Type.BASIC;
        return helper.decodeSync(src, type);
    }
    static base64UrlEncode(text) {
        let out = Codec.base64Encode(text);
        out = out.replace(/\+/g, '-').replace(/\//g, '_');
        return out.replace(/=+$/g, '');
    }
    static base64UrlDecode(text) {
        let src = text.replace(/-/g, '+').replace(/_/g, '/');
        return Codec.base64Decode(src);
    }
    static md5(text) {
        return Codec.md5Bytes(Codec.utf8Bytes(text));
    }
    static md5Bytes(bytes) {
        return Codec.toHex(Codec.digestBytes('MD5', bytes));
    }
    static md5Upper(text) {
        return Codec.toHexUpper(Codec.digestBytes('MD5', Codec.utf8Bytes(text)));
    }
    static md5_16(text) {
        const full = Codec.md5(text);
        return full.length === 32 ? full.substring(8, 24) : full;
    }
    static sha1(text) {
        return Codec.toHex(Codec.digestBytes('SHA1', Codec.utf8Bytes(text)));
    }
    static sha256(text) {
        return Codec.toHex(Codec.digestBytes('SHA256', Codec.utf8Bytes(text)));
    }
    static digestBytes(algName, bytes) {
        const md = _kit_CryptoArchitectureKit_1.cryptoFramework.createMd(algName);
        const input = { data: bytes };
        md.updateSync(input);
        const out = md.digestSync();
        return out.data;
    }
    static encodeUri(text) {
        return Codec.percentEncode(text, URI_SAFE_CHARS);
    }
    static encodeUriComponent(text) {
        return Codec.percentEncode(text, COMPONENT_SAFE_CHARS);
    }
    static decodeUri(text) {
        return Codec.percentDecode(text, 'UTF-8');
    }
    static decodeUriComponent(text) {
        return Codec.percentDecode(text, 'UTF-8');
    }
    static percentDecode(text, charset) {
        if (text.indexOf('%') < 0) {
            return text;
        }
        const bytes = [];
        let i = 0;
        while (i < text.length) {
            const ch = text.charAt(i);
            if (ch === '%' && i + 2 < text.length) {
                const hi = Codec.hexValue(text.charCodeAt(i + 1));
                const lo = Codec.hexValue(text.charCodeAt(i + 2));
                if (hi >= 0 && lo >= 0) {
                    bytes.push(((hi << 4) | lo) & 0xFF);
                    i += 3;
                    continue;
                }
            }
            const unit = text.charCodeAt(i);
            if (unit < 0x80) {
                bytes.push(unit);
                i++;
            }
            else {
                const one = Codec.readCharAt(text, i);
                const encoded = Codec.utf8Bytes(one);
                for (let k = 0; k < encoded.length; k++) {
                    bytes.push(encoded[k]);
                }
                i += one.length;
            }
        }
        const slice = new Uint8Array(bytes.length);
        for (let k = 0; k < bytes.length; k++) {
            slice[k] = bytes[k];
        }
        return Codec.decodeBytes(slice, charset);
    }
    static percentEncodeBytes(bytes) {
        let out = '';
        for (let i = 0; i < bytes.length; i++) {
            const v = bytes[i] & 0xFF;
            out += '%' + HEX_UPPER.charAt(v >> 4) + HEX_UPPER.charAt(v & 0x0F);
        }
        return out;
    }
    static percentEncode(text, safeChars) {
        let out = '';
        let i = 0;
        while (i < text.length) {
            const one = Codec.readCharAt(text, i);
            i += one.length;
            if (one.length === 1) {
                const code = one.charCodeAt(0);
                if (code < 0x80 && safeChars.indexOf(one) >= 0) {
                    out += one;
                    continue;
                }
            }
            out += Codec.percentEncodeBytes(Codec.utf8Bytes(one));
        }
        return out;
    }
    static escape(text) {
        let out = '';
        for (let i = 0; i < text.length; i++) {
            const code = text.charCodeAt(i);
            const isDigit = code >= 48 && code <= 57;
            const isUpper = code >= 65 && code <= 90;
            const isLower = code >= 97 && code <= 122;
            if (isDigit || isUpper || isLower) {
                out += text.charAt(i);
                continue;
            }
            if (code < 16) {
                out += '%0' + code.toString(16);
            }
            else if (code < 256) {
                out += '%' + code.toString(16);
            }
            else {
                out += '%u' + code.toString(16);
            }
        }
        return out;
    }
    static replaceReservedChar(text) {
        let out = text.replace(/%/g, '%25');
        out = out.replace(/ /g, '%20');
        out = out.replace(/"/g, '%22');
        out = out.replace(/#/g, '%23');
        out = out.replace(/&/g, '%26');
        out = out.replace(/\(/g, '%28');
        out = out.replace(/\)/g, '%29');
        out = out.replace(/\+/g, '%2B');
        out = out.replace(/,/g, '%2C');
        out = out.replace(/\//g, '%2F');
        out = out.replace(/:/g, '%3A');
        out = out.replace(/;/g, '%3B');
        out = out.replace(/</g, '%3C');
        out = out.replace(/=/g, '%3D');
        out = out.replace(/>/g, '%3E');
        out = out.replace(/\?/g, '%3F');
        out = out.replace(/@/g, '%40');
        out = out.replace(/\\/g, '%5C');
        out = out.replace(/\|/g, '%7C');
        return out;
    }
    static getSuffix(str, defaultSuffix) {
        let s = str;
        const q = s.indexOf('?');
        if (q >= 0) {
            s = s.substring(0, q);
        }
        const h = s.indexOf('#');
        if (h >= 0) {
            s = s.substring(0, h);
        }
        const slash = s.lastIndexOf('/');
        if (slash >= 0) {
            s = s.substring(slash + 1);
        }
        const dot = s.lastIndexOf('.');
        if (dot < 0) {
            return defaultSuffix;
        }
        const suffix = s.substring(dot + 1);
        if (suffix.length === 0 || suffix.length > 5 || !/^[a-zA-Z\d]+$/.test(suffix)) {
            return defaultSuffix;
        }
        return suffix;
    }
    static isUnexpectedSuffix(suffix) {
        const low = suffix.toLowerCase();
        for (const one of UNEXPECTED_SUFFIX) {
            if (one === low) {
                return true;
            }
        }
        return false;
    }
    static normalizeCharsetName(name) {
        const raw = name.trim().toLowerCase();
        if (raw.length === 0) {
            return 'UTF-8';
        }
        const key = raw.replace(/[\s_.:'"\-]/g, '');
        switch (key) {
            case 'utf8':
            case 'unicode11utf8':
                return 'UTF-8';
            case 'utf16':
            case 'utf16le':
                return 'UTF-16LE';
            case 'utf16be':
                return 'UTF-16BE';
            case 'gbk':
            case 'cp936':
            case 'ms936':
            case 'windows936':
            case 'xgbk':
            case 'gb2312':
            case 'gb231280':
            case 'gb18030':
            case 'gbk18030':
                return 'GBK';
            case 'big5':
            case 'cp950':
            case 'xxbig5':
                return 'BIG5';
            case 'iso88591':
            case 'latin1':
            case 'l1':
            case 'usascii':
            case 'ascii':
            case 'iso8859':
                return 'iso-8859-1';
            case 'shiftjis':
            case 'sjis':
            case 'cp932':
                return 'shift_jis';
            case 'eucjp':
                return 'euc-jp';
            case 'euckr':
                return 'euc-kr';
            default:
                return 'UTF-8';
        }
    }
    static decodeBytes(bytes, charset) {
        if (bytes.length === 0) {
            return '';
        }
        const name = Codec.normalizeCharsetName(charset);
        try {
            const decoder = _kit_ArkTS_1.util.TextDecoder.create(name, { fatal: false });
            return decoder.decodeToString(bytes);
        }
        catch (e) {
            const fallback = _kit_ArkTS_1.util.TextDecoder.create('utf-8', { fatal: false });
            return fallback.decodeToString(bytes);
        }
    }
    static encodeBytes(text, charset) {
        const name = Codec.normalizeCharsetName(charset);
        try {
            const encoder = _kit_ArkTS_1.util.TextEncoder.create(name);
            return encoder.encodeInto(text);
        }
        catch (e) {
            return Codec.utf8Bytes(text);
        }
    }
    static detectBom(bytes) {
        if (bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
            return 'UTF-8';
        }
        if (bytes.length >= 2 && bytes[0] === 0xFF && bytes[1] === 0xFE) {
            return 'UTF-16LE';
        }
        if (bytes.length >= 2 && bytes[0] === 0xFE && bytes[1] === 0xFF) {
            return 'UTF-16BE';
        }
        return '';
    }
    static isValidUtf8(bytes) {
        let i = 0;
        while (i < bytes.length) {
            const b = bytes[i] & 0xFF;
            if (b < 0x80) {
                i++;
                continue;
            }
            let extra = 0;
            let min = 0;
            let cp = 0;
            if ((b & 0xE0) === 0xC0) {
                extra = 1;
                cp = b & 0x1F;
                min = 0x80;
            }
            else if ((b & 0xF0) === 0xE0) {
                extra = 2;
                cp = b & 0x0F;
                min = 0x800;
            }
            else if ((b & 0xF8) === 0xF0) {
                extra = 3;
                cp = b & 0x07;
                min = 0x10000;
            }
            else {
                return false;
            }
            if (i + extra > bytes.length - 1) {
                return false;
            }
            for (let k = 1; k <= extra; k++) {
                const nb = bytes[i + k] & 0xFF;
                if ((nb & 0xC0) !== 0x80) {
                    return false;
                }
                cp = (cp << 6) | (nb & 0x3F);
            }
            if (cp < min || cp > 0x10FFFF) {
                return false;
            }
            if (cp >= 0xD800 && cp <= 0xDFFF) {
                return false;
            }
            i += extra + 1;
        }
        return true;
    }
    static gbkPairRatio(bytes) {
        if (bytes.length === 0) {
            return 0;
        }
        let highBytes = 0;
        let validPairs = 0;
        let i = 0;
        while (i < bytes.length) {
            const b = bytes[i] & 0xFF;
            if (b < 0x80) {
                i++;
                continue;
            }
            highBytes++;
            if (b >= 0x81 && b <= 0xFE && i + 1 < bytes.length) {
                const t = bytes[i + 1] & 0xFF;
                const trailOk = (t >= 0x40 && t <= 0xFE && t !== 0x7F) || (t >= 0x30 && t <= 0x39);
                if (trailOk) {
                    validPairs++;
                    if (t >= 0x30 && t <= 0x39 && i + 3 < bytes.length) {
                        const b3 = bytes[i + 2] & 0xFF;
                        const b4 = bytes[i + 3] & 0xFF;
                        if (b3 >= 0x81 && b3 <= 0xFE && b4 >= 0x30 && b4 <= 0x39) {
                            i += 4;
                            continue;
                        }
                    }
                    i += 2;
                    continue;
                }
            }
            i += 1;
        }
        return highBytes === 0 ? 0 : validPairs / highBytes;
    }
    static big5PairRatio(bytes) {
        if (bytes.length === 0) {
            return 0;
        }
        let highBytes = 0;
        let validPairs = 0;
        let i = 0;
        while (i < bytes.length) {
            const b = bytes[i] & 0xFF;
            if (b < 0x80) {
                i++;
                continue;
            }
            highBytes++;
            if (b >= 0xA4 && b <= 0xF9 && i + 1 < bytes.length) {
                const t = bytes[i + 1] & 0xFF;
                if ((t >= 0x40 && t <= 0x7E) || (t >= 0xA1 && t <= 0xFE)) {
                    validPairs++;
                    i += 2;
                    continue;
                }
            }
            i++;
        }
        return highBytes === 0 ? 0 : validPairs / highBytes;
    }
    static detectCharset(bytes) {
        if (bytes.length === 0) {
            return { name: 'UTF-8', confidence: 0.3, reason: 'empty' };
        }
        const bom = Codec.detectBom(bytes);
        if (bom.length > 0) {
            return { name: bom, confidence: 1.0, reason: 'bom' };
        }
        if (bytes.length >= 4) {
            let zeroEven = 0;
            let zeroOdd = 0;
            const limit = Math.min(bytes.length, 512);
            for (let i = 0; i < limit; i++) {
                if (bytes[i] === 0) {
                    if (i % 2 === 0) {
                        zeroEven++;
                    }
                    else {
                        zeroOdd++;
                    }
                }
            }
            const halfLimit = limit / 2;
            if (zeroOdd > halfLimit * 0.6 && zeroEven < halfLimit * 0.1) {
                return { name: 'UTF-16LE', confidence: 0.85, reason: 'null-byte-pattern' };
            }
            if (zeroEven > halfLimit * 0.6 && zeroOdd < halfLimit * 0.1) {
                return { name: 'UTF-16BE', confidence: 0.85, reason: 'null-byte-pattern' };
            }
        }
        let hasHigh = false;
        for (let i = 0; i < bytes.length; i++) {
            if ((bytes[i] & 0x80) !== 0) {
                hasHigh = true;
                break;
            }
        }
        if (!hasHigh) {
            return { name: 'UTF-8', confidence: 0.9, reason: 'ascii' };
        }
        if (Codec.isValidUtf8(bytes)) {
            return { name: 'UTF-8', confidence: 0.95, reason: 'utf8-valid' };
        }
        const gbk = Codec.gbkPairRatio(bytes);
        const big5 = Codec.big5PairRatio(bytes);
        if (gbk >= 0.85 && gbk >= big5) {
            return { name: 'GBK', confidence: gbk, reason: 'gbk-pair' };
        }
        if (big5 >= 0.85) {
            return { name: 'BIG5', confidence: big5, reason: 'big5-pair' };
        }
        if (gbk > big5) {
            return { name: 'GBK', confidence: gbk, reason: 'gbk-pair-weak' };
        }
        return { name: 'UTF-8', confidence: 0.4, reason: 'fallback' };
    }
    static detectCharsetName(bytes) {
        return Codec.detectCharset(bytes).name;
    }
    static looksLikeGbk(bytes) {
        if (bytes.length === 0) {
            return false;
        }
        if (Codec.isValidUtf8(bytes) && Codec.hasMultiByteUtf8(bytes)) {
            return false;
        }
        return Codec.gbkPairRatio(bytes) >= 0.85;
    }
    static hasMultiByteUtf8(bytes) {
        for (let i = 0; i < bytes.length; i++) {
            if ((bytes[i] & 0x80) !== 0) {
                return true;
            }
        }
        return false;
    }
    static readCharAt(text, index) {
        if (index < 0 || index >= text.length) {
            return '';
        }
        const unit = text.charCodeAt(index);
        if (unit >= 0xD800 && unit <= 0xDBFF && index + 1 < text.length) {
            const next = text.charCodeAt(index + 1);
            if (next >= 0xDC00 && next <= 0xDFFF) {
                return text.substring(index, index + 2);
            }
        }
        return text.charAt(index);
    }
}
exports.Codec = Codec;
