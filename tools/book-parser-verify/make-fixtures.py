#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
本地书解析器验证夹具生成器。

    python3 tools/book-parser-verify/make-fixtures.py

产出 tools/book-parser-verify/fixtures/：
  notes.md        Markdown 综合样本（frontmatter / 围栏 / 表格 / 列表 / 图片 / setext / 软换行）
  book.umd        合法 UMD（格式见下），3 章中文正文 + zlib 块 + 封面
  basic.pdf       经典 xref + Type1 Helvetica（单字节 WinAnsi）+ FlateDecode 内容流
  cid.pdf         Type0 / Identity-H + ToUnicode CMap（中文两字节）+ FlateDecode
  objstm.pdf      对象流（/Type/ObjStm）+ xref 流（/Type/XRef）—— 验证两条硬路径
  nocmap.pdf      Type0 / Identity-H 但**没有** ToUnicode（应报「字体不可解」且不输出乱码）
  enc.pdf         带 /Encrypt 的 PDF（应明确报「已加密」）
  real.pdf        本机真实 PDF 拷贝（真文件不崩的冒烟样本）

UMD 格式依据（两份独立文献互相印证）：
  · https://www.cnblogs.com/xianghang123/archive/2010/05/19/1739023.html
  · https://zhuanlan.zhihu.com/p/572973436
文件结构：magic 89 9B 9A DE + '#' + 01 00 00 08 + 类型(1=文本 2=漫画) + 2 随机字节
          + 9 段元数据（'#' + 2 字节类型 + 0x00 + 1 字节长度(=字符数*2+5) + UTF-16LE 内容）
          + 章节偏移（'#' + 0083 …）+ 章节标题（'#' + 0084 …）+ 正文 zlib 块（0x24 开头）
          + '#' + 0081 正文结束 + '#' + 0082 封面 + '#' + 000C 文件结束
"""
import os
import struct
import zlib
import shutil

HERE = os.path.dirname(os.path.abspath(__file__))
FIX = os.path.join(HERE, 'fixtures')
os.makedirs(FIX, exist_ok=True)


def w(name, data):
    p = os.path.join(FIX, name)
    with open(p, 'wb') as f:
        f.write(data if isinstance(data, bytes) else data.encode('utf-8'))
    print('  写出 %-14s %6d B' % (name, os.path.getsize(p)))
    return p


# ══════════════════════════════ Markdown ══════════════════════════════

NOTES_MD = """---
title: 测试笔记
tags: [md, fixture]
# 这一行是配置注释，不是章节标题
---

这是前言段落，出现在第一个章级标题之前。

它用来验证「首个标题前的内容归到前言一章」。

# 第一章 开始

这是第一章的正文。

第二段里有 **粗体**、*斜体*、`行内代码` 和 ~~删除线~~。

## 2.1 子节

子节正文（H2 默认也算章）。

- 列表项一
- 列表项二
  - 嵌套项

1. 有序一
2. 有序二

> 引用：这一行属于引用块。

```python
# 围栏里的 # 不是章节标题
def hello():
    return "1 < 2"
```

| 语言 | 用途 |
| --- | ---: |
| 中文 | 阅读 |
| English | read |

图片引用：![封面图](images/cover.png)

链接：[示例站点](https://example.com/a?b=1&c=2)

---

# 第二章 进阶

第二章正文，含一个单独一行的软换行
这是软换行的第二行。

# 附录 A

附录正文。
"""

w('notes.md', NOTES_MD)


# ══════════════════════════════ UMD ══════════════════════════════

CHAPTERS = [
    ('第一章 起点', '这是第一章的正文。' * 20),
    ('第二章 发展', '这是第二章的正文，中文内容需要 UTF-16LE 解码。' * 20),
    ('第三章 终点', '这是第三章的正文。THE END.' * 20),
]


def u16(s):
    return s.encode('utf-16-le')


def func_block(type_id, content, arg1=0, arg2=0):
    """功能块：0x23 | 标识(2) | 未知(1) | 长度(1) | 内容（长度含 5 字节头，bioask 表-2）"""
    length = 5 + len(content)
    assert length <= 255, '功能块长度字段只有 1 字节'
    return bytes([0x23, type_id, arg1, arg2, length]) + content


def text_func_block(type_id, text):
    return func_block(type_id, u16(text))


def data_block(rand_val, content):
    """数据块：0x24 | RandVal(4) | 长度(4, 小端) | 内容（长度含 9 字节头，bioask 表-3）"""
    assert len(rand_val) == 4
    return bytes([0x24]) + rand_val + struct.pack('<I', 9 + len(content)) + content


def build_umd():
    content = b''
    offsets = []
    for _title, body in CHAPTERS:
        offsets.append(len(content))
        content += u16(body)

    out = bytearray()
    out += bytes([0x89, 0x9B, 0x9A, 0xDE])            # 魔数
    out += func_block(0x01, bytes([0x01]) + bytes([0x5A, 0x3C]))   # 文件头：类型(1)+随机(2)
    out += text_func_block(0x02, '测试之书')            # 标题
    out += text_func_block(0x03, '某作者')              # 作者
    out += text_func_block(0x04, '2026')                # 年
    out += text_func_block(0x05, '11')                  # 月
    out += text_func_block(0x06, '27')                  # 日
    out += text_func_block(0x07, '玄幻')                # 类型
    out += text_func_block(0x08, '某出版社')            # 出版社
    out += text_func_block(0x09, '某零售商')            # 零售商
    out += func_block(0x0B, struct.pack('<I', len(content)))       # 未压缩正文总长度

    # 章节偏移：功能块只放 RandVal，真实数据在紧跟的数据块里
    off_key = b'\x11\x22\x33\x44'
    out += func_block(0x83, off_key)
    out += data_block(off_key, b''.join(struct.pack('<I', o) for o in offsets))

    # 章节标题：功能块 + 数据块（每条 = 1 字节长度 + UTF-16LE 标题）
    title_key = b'\x55\x66\x77\x88'
    out += func_block(0x84, title_key)
    title_payload = b''
    for title, _ in CHAPTERS:
        t = u16(title)
        title_payload += bytes([len(t)]) + t
    out += data_block(title_key, title_payload)

    # 正文 zlib 块（3 块，块间夹未知填充字节，模拟真实文件）
    block_ids = []
    step = max(1, len(content) // 3 + 1)
    pieces = [content[i:i + step] for i in range(0, len(content), step)]
    for idx, piece in enumerate(pieces):
        rand = bytes([0xE0 + idx, 0x01, 0x02, 0x03])
        block_ids.append(rand)
        out += data_block(rand, zlib.compress(piece, 9))
        out += bytes([0x00, 0x00])          # 块间填充

    # 正文结束：功能块（放正文索引数据块的 RandVal）+ 索引数据块
    index_key = b'\xAA\xBB\xCC\xDD'
    out += func_block(0x81, index_key)
    out += data_block(index_key, b''.join(block_ids))

    # 封面：功能块（JPG 标志 + RandVal）+ 数据块
    cover = b'\xFF\xD8\xFF\xE0' + b'\x00\x10JFIF' + b'\x00' * 60
    cover_key = b'\x99\x88\x77\x66'
    out += func_block(0x82, bytes([0x01]) + cover_key)
    out += data_block(cover_key, cover)

    # 文件结束
    out += func_block(0x0C, struct.pack('<I', len(out) + 9))
    return bytes(out)


w('book.umd', build_umd())


# ══════════════════════════════ PDF ══════════════════════════════

def pdf_stream(dict_body, data, compress=True, raw_deflate=False):
    """构造一个流对象（默认 FlateDecode；raw_deflate=True 时写**裸 deflate**，无 zlib 头）"""
    if raw_deflate:
        payload = zlib.compressobj(9, zlib.DEFLATED, -15).compress(data) \
            + zlib.compressobj(9, zlib.DEFLATED, -15).flush()
        co = zlib.compressobj(9, zlib.DEFLATED, -15)
        payload = co.compress(data) + co.flush()
        compress = True
    else:
        payload = zlib.compress(data) if compress else data
    head = '<< ' + dict_body
    if compress:
        head += ' /Filter /FlateDecode'
    head += ' /Length %d >>' % len(payload)
    return head.encode('latin-1') + b'\nstream\n' + payload + b'\nendstream'


def assemble(objects, trailer_extra, root_num=1):
    """objects: {num: bytes(对象体)}；返回带经典 xref 的完整 PDF"""
    out = bytearray(b'%PDF-1.7\n%\xe2\xe3\xcf\xd3\n')
    offsets = {}
    for num in sorted(objects):
        offsets[num] = len(out)
        out += ('%d 0 obj\n' % num).encode('latin-1') + objects[num] + b'\nendobj\n'
    size = max(objects) + 1
    xref_at = len(out)
    out += ('xref\n0 %d\n' % size).encode('latin-1')
    out += b'0000000000 65535 f \n'
    for num in range(1, size):
        if num in offsets:
            out += ('%010d 00000 n \n' % offsets[num]).encode('latin-1')
        else:
            out += b'0000000000 65535 f \n'
    out += ('trailer\n<< /Size %d /Root %d 0 R %s >>\nstartxref\n%d\n%%%%EOF\n'
            % (size, root_num, trailer_extra, xref_at)).encode('latin-1')
    return bytes(out)


def make_basic():
    """经典表 + Helvetica（无 ToUnicode，走 WinAnsi 单字节回退）"""
    page1 = b'BT /F1 24 Tf 72 720 Td (Hello PDF) Tj ET\n' \
            b'BT /F1 12 Tf 72 690 Td (Line two of page one) Tj ET\n'
    page2 = b'BT /F1 18 Tf 72 720 Td (Second page) Tj ET\n' \
            b'BT /F1 12 Tf 72 690 Td [(Kerned) -400 (words)] TJ ET\n'
    objs = {
        1: b'<< /Type /Catalog /Pages 2 0 R >>',
        2: b'<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 /MediaBox [0 0 612 792] >>',
        3: b'<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 7 0 R >> >> >>',
        4: pdf_stream('', page1),
        5: b'<< /Type /Page /Parent 2 0 R /Contents 6 0 R /Resources << /Font << /F1 7 0 R >> >> >>',
        6: pdf_stream('', page2),
        7: b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
    }
    w('basic.pdf', assemble(objs, ''))


TO_UNICODE = """/CIDInit /ProcSet findresource begin
12 dict begin
begincmap
/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
/CMapName /Adobe-Identity-UCS def
/CMapType 2 def
1 begincodespacerange
<0000> <FFFF>
endcodespacerange
2 beginbfchar
<0001> <4E2D>
<0002> <6587>
endbfchar
1 beginbfrange
<0003> <0004> [<6D4B> <8BD5>]
endbfrange
2 beginbfchar
<0005> <7B2C>
<0006> <4E8C>
endbfchar
1 beginbfchar
<0007> <884C>
endbfchar
endcmap
CMapName currentdict /CMap defineresource pop
end
end
"""


def cid_font_objs(to_unicode_num):
    objs = {
        7: ('<< /Type /Font /Subtype /Type0 /BaseFont /TestSong /Encoding /Identity-H '
            '/DescendantFonts [8 0 R]' + (' /ToUnicode %d 0 R >>' % to_unicode_num if to_unicode_num else ' >>'))
           .encode('latin-1'),
        8: (b'<< /Type /Font /Subtype /CIDFontType2 /BaseFont /TestSong '
            b'/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /DW 1000 >>'),
    }
    if to_unicode_num:
        objs[to_unicode_num] = pdf_stream('', TO_UNICODE.encode('latin-1'))
    return objs


def make_cid():
    # <0001>中 <0002>文 <0003>测 <0004>试 / <0005>第 <0006>二 <0007>行
    page1 = b'BT /F1 20 Tf 72 720 Td <0001000200030004> Tj ET\n' \
            b'BT /F1 20 Tf 72 690 Td <000500060007> Tj ET\n'
    objs = {
        1: b'<< /Type /Catalog /Pages 2 0 R >>',
        2: b'<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>',
        3: b'<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 7 0 R >> >> >>',
        4: pdf_stream('', page1),
    }
    objs.update(cid_font_objs(10))
    w('cid.pdf', assemble(objs, ''))


def make_nocmap():
    """Identity-H 但没有 ToUnicode：文本层不可解，应报错而不是输出乱码"""
    page = b'BT /F1 20 Tf 72 720 Td <0001000200030004> Tj ET\n'
    objs = {
        1: b'<< /Type /Catalog /Pages 2 0 R >>',
        2: b'<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>',
        3: b'<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 7 0 R >> >> >>',
        4: pdf_stream('', page),
    }
    objs.update(cid_font_objs(None))
    w('nocmap.pdf', assemble(objs, ''))


def make_enc():
    page = b'BT /F1 12 Tf 72 720 Td (secret) Tj ET\n'
    objs = {
        1: b'<< /Type /Catalog /Pages 2 0 R >>',
        2: b'<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>',
        3: b'<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 7 0 R >> >> >>',
        4: pdf_stream('', page),
        7: b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
        9: b'<< /Filter /Standard /V 1 /R 2 /O <00> /U <00> /P -3904 >>',
    }
    w('enc.pdf', assemble(objs, '/Encrypt 9 0 R'))


def make_objstm():
    """
    对象流 + xref 流：把页面对象压在 /Type/ObjStm 里，交叉引用走 /Type/XRef 流。
    对象号：1 Catalog, 2 Pages, 3 Page, 4 Contents(stream), 5 Font, 7 XRef, 8 ObjStm
    """
    # 放进对象流里的普通对象（1..5），键值对形式
    inner = {
        1: b'<< /Type /Catalog /Pages 2 0 R >>',
        2: b'<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>',
        3: b'<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
        5: b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
    }
    header_parts = []
    body = bytearray()
    for num in sorted(inner):
        header_parts.append('%d %d' % (num, len(body)))
        body += inner[num] + b'\n'
    header = (' '.join(header_parts) + '\n').encode('latin-1')
    objstm_data = header + bytes(body)
    first = len(header)

    page_content = b'BT /F1 18 Tf 72 720 Td (Object stream page) Tj ET\n'

    out = bytearray(b'%PDF-1.7\n%\xe2\xe3\xcf\xd3\n')
    offsets = {}
    # 4: 内容流（普通对象，不压缩）
    offsets[4] = len(out)
    out += b'4 0 obj\n' + pdf_stream('', page_content) + b'\nendobj\n'
    # 6: 对象流容器
    offsets[6] = len(out)
    out += b'6 0 obj\n<< /Type /ObjStm /N %d /First %d' % (len(inner), first)
    out += b' /Filter /FlateDecode /Length ' + str(len(zlib.compress(objstm_data))).encode('latin-1')
    out += b' >>\nstream\n' + zlib.compress(objstm_data) + b'\nendstream\nendobj\n'
    # 7: xref 流（W = [1 4 2]，type 1 = offset，type 2 = objstm 号 + 索引）
    xref_at = len(out)
    # 条目：obj0 free, obj1..3,5 在 objstm 里, obj4 offset, obj6 offset, obj7 offset
    entries = []
    entries.append((0, 0, 0xFFFF))            # 0: free
    stm_index = {1: 0, 2: 1, 3: 2, 5: 3}
    for num in range(1, 8):
        if num in stm_index:
            entries.append((2, 6, stm_index[num]))
        elif num == 4:
            entries.append((1, offsets[4], 0))
        elif num == 6:
            entries.append((1, offsets[6], 0))
        elif num == 7:
            entries.append((1, xref_at, 0))
        else:
            entries.append((0, 0, 0xFFFF))
    raw = b''.join(struct.pack('>BIH', t, a, b) for (t, a, b) in entries)
    payload = zlib.compress(raw)
    out += (b'7 0 obj\n<< /Type /XRef /Size 8 /W [1 4 2] /Root 1 0 R'
            b' /Filter /FlateDecode /Length %d >>\nstream\n' % len(payload))
    out += payload + b'\nendstream\nendobj\n'
    out += ('startxref\n%d\n%%%%EOF\n' % xref_at).encode('latin-1')
    w('objstm.pdf', bytes(out))


def make_rawdeflate():
    """内容流用**裸 deflate**（无 2 字节 zlib 头）：验证 PdfFlate 兜底路径"""
    page = b'BT /F1 16 Tf 72 720 Td (Raw deflate content) Tj ET\n' \
           b'BT /F1 12 Tf 72 690 Td (no zlib header) Tj ET\n'
    objs = {
        1: b'<< /Type /Catalog /Pages 2 0 R >>',
        2: b'<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>',
        3: b'<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
        4: pdf_stream('', page, raw_deflate=True),
        5: b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
    }
    w('rawdeflate.pdf', assemble(objs, ''))


make_basic()
make_cid()
make_rawdeflate()
make_objstm()
make_nocmap()
make_enc()

# 本机真实 PDF（shared-mime-info 规范）：真文件不崩的冒烟样本
REAL_CANDIDATES = [
    '/usr/share/doc/shared-mime-info/shared-mime-info-spec.pdf',
    '/home/admin/.hermes/skills/research/research-paper-writing/templates/icml2026/example_paper.pdf',
    '/home/admin/.hermes/skills/research/research-paper-writing/templates/colm2025/colm2025_conference.pdf',
]
for cand in REAL_CANDIDATES:
    if os.path.exists(cand):
        shutil.copyfile(cand, os.path.join(FIX, 'real.pdf'))
        print('  写出 real.pdf ← %s (%d B)' % (cand, os.path.getsize(cand)))
        break
else:
    print('  ! 没找到本机真实 PDF，跳过 real.pdf')
