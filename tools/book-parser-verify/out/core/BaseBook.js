"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.BaseBook = exports.RuleVariableEntity = exports.splitNotBlank = exports.serializeVariableMap = exports.parseVariableMap = exports.BigVariableHub = exports.MemoryBigVariableStore = exports.BASE_BOOK_CUSTOM_VARIABLE = void 0;
exports.BASE_BOOK_CUSTOM_VARIABLE = 'custom';
class MemoryBigVariableStore {
    constructor() {
        this.table = new Map();
    }
    bookKey(bookUrl, key) {
        return 'b\u0001' + bookUrl + '\u0001' + key;
    }
    chapterKey(bookUrl, chapterUrl, key) {
        return 'c\u0001' + bookUrl + '\u0001' + chapterUrl + '\u0001' + key;
    }
    putBookVariable(bookUrl, key, value) {
        if (key.length === 0) {
            return;
        }
        this.table.set(this.bookKey(bookUrl, key), value);
    }
    getBookVariable(bookUrl, key) {
        const v = this.table.get(this.bookKey(bookUrl, key));
        return v === undefined ? '' : v;
    }
    removeBookVariable(bookUrl, key) {
        this.table.delete(this.bookKey(bookUrl, key));
    }
    putChapterVariable(bookUrl, chapterUrl, key, value) {
        if (key.length === 0) {
            return;
        }
        this.table.set(this.chapterKey(bookUrl, chapterUrl, key), value);
    }
    getChapterVariable(bookUrl, chapterUrl, key) {
        const v = this.table.get(this.chapterKey(bookUrl, chapterUrl, key));
        return v === undefined ? '' : v;
    }
    removeChapterVariable(bookUrl, chapterUrl, key) {
        this.table.delete(this.chapterKey(bookUrl, chapterUrl, key));
    }
    size() {
        return this.table.size;
    }
    clear() {
        this.table.clear();
    }
}
exports.MemoryBigVariableStore = MemoryBigVariableStore;
class BigVariableHub {
    static setStore(store) {
        BigVariableHub.inner = store;
    }
    static currentStore() {
        return BigVariableHub.inner;
    }
    static resetToMemoryStore() {
        BigVariableHub.inner = new MemoryBigVariableStore();
    }
    static putBookVariable(bookUrl, key, value) {
        BigVariableHub.inner.putBookVariable(bookUrl, key, value);
    }
    static getBookVariable(bookUrl, key) {
        return BigVariableHub.inner.getBookVariable(bookUrl, key);
    }
    static removeBookVariable(bookUrl, key) {
        BigVariableHub.inner.removeBookVariable(bookUrl, key);
    }
    static putChapterVariable(bookUrl, chapterUrl, key, value) {
        BigVariableHub.inner.putChapterVariable(bookUrl, chapterUrl, key, value);
    }
    static getChapterVariable(bookUrl, chapterUrl, key) {
        return BigVariableHub.inner.getChapterVariable(bookUrl, chapterUrl, key);
    }
    static removeChapterVariable(bookUrl, chapterUrl, key) {
        BigVariableHub.inner.removeChapterVariable(bookUrl, chapterUrl, key);
    }
}
exports.BigVariableHub = BigVariableHub;
BigVariableHub.inner = new MemoryBigVariableStore();
function parseVariableMap(variable) {
    const map = new Map();
    if (variable.length === 0) {
        return map;
    }
    try {
        const obj = JSON.parse(variable);
        const keys = Object.keys(obj);
        for (let i = 0; i < keys.length; i++) {
            const k = keys[i];
            const v = obj[k];
            if (typeof v === 'string') {
                map.set(k, v);
            }
        }
    }
    catch (e) {
        return map;
    }
    return map;
}
exports.parseVariableMap = parseVariableMap;
function serializeVariableMap(map) {
    if (map.size === 0) {
        return '';
    }
    let out = '{';
    let first = true;
    map.forEach((value, key) => {
        if (!first) {
            out += ',';
        }
        first = false;
        out += JSON.stringify(key) + ':' + JSON.stringify(value);
    });
    out += '}';
    return out;
}
exports.serializeVariableMap = serializeVariableMap;
function splitNotBlank(text, separators) {
    const out = [];
    if (text.length === 0 || separators.length === 0) {
        if (text.trim().length > 0) {
            out.push(text.trim());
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
            const piece = cur.trim();
            if (piece.length > 0) {
                out.push(piece);
            }
            cur = '';
            i += matched;
        }
        else {
            cur += text.charAt(i);
            i += 1;
        }
    }
    const tail = cur.trim();
    if (tail.length > 0) {
        out.push(tail);
    }
    return out;
}
exports.splitNotBlank = splitNotBlank;
class RuleVariableEntity {
    constructor() {
        this.variable = '';
    }
    variableMap() {
        return parseVariableMap(this.variable);
    }
    putVariable(key, value) {
        if (key.length === 0) {
            return false;
        }
        const map = this.variableMap();
        if (value.length > 0) {
            map.set(key, value);
        }
        this.variable = serializeVariableMap(map);
        return true;
    }
    getVariable(key) {
        if (key.length === 0) {
            return '';
        }
        const v = this.variableMap().get(key);
        return v === undefined ? '' : v;
    }
    removeVariable(key) {
        if (key.length === 0) {
            return false;
        }
        const map = this.variableMap();
        if (!map.has(key)) {
            return false;
        }
        map.delete(key);
        this.variable = serializeVariableMap(map);
        return true;
    }
}
exports.RuleVariableEntity = RuleVariableEntity;
class BaseBook extends RuleVariableEntity {
    constructor() {
        super(...arguments);
        this.name = '';
        this.author = '';
        this.bookUrl = '';
        this.kind = '';
        this.wordCount = '';
        this.infoHtml = '';
        this.tocHtml = '';
    }
    putVariable(key, value) {
        if (!super.putVariable(key, value)) {
            return false;
        }
        this.variable = serializeVariableMap(this.variableMap());
        return true;
    }
    putCustomVariable(value) {
        this.putVariable(exports.BASE_BOOK_CUSTOM_VARIABLE, value);
    }
    getCustomVariable() {
        return this.getVariable(exports.BASE_BOOK_CUSTOM_VARIABLE);
    }
    putBigVariable(key, value) {
        BigVariableHub.putBookVariable(this.bookUrl, key, value);
    }
    getBigVariable(key) {
        return BigVariableHub.getBookVariable(this.bookUrl, key);
    }
    getKindList() {
        const kindList = [];
        const wc = this.wordCount.trim();
        if (wc.length > 0) {
            kindList.push(wc);
        }
        const kinds = splitNotBlank(this.kind, [',', '\n']);
        for (let i = 0; i < kinds.length; i++) {
            kindList.push(kinds[i]);
        }
        return kindList;
    }
}
exports.BaseBook = BaseBook;
