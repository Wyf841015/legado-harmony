#!/usr/bin/env python3
"""按层核对：功能接口（viewmodel / repository / service / network / backup）有没有 UI 入口。
core/ 多是数据模型 getter，噪音太大，单独统计数量不逐条列。"""
import json
import os
import re
from collections import Counter, defaultdict

ROOT = os.environ.get('LEGADO_ROOT',
                      os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ETS = os.path.join(ROOT, 'entry/src/main/ets')
TEST = os.path.join(ROOT, 'test')
UI_DIRS = ('pages/', 'ui/', 'components/', 'entryability/')
# 重点层：这些是「功能接口」，缺 UI = 用户点不到
FOCUS = ('viewmodel/', 'data/repository/', 'service/', 'network/', 'backup/', 'net/',
         'data/remote/', 'data/sync/', 'worker/', 'tts/', 'audio/', 'js/')
SKIP = {
    'build', 'aboutToAppear', 'aboutToDisappear', 'onPageShow', 'onPageHide', 'onBackPress',
    'constructor', 'toString', 'toJSON', 'onReady', 'onForeground', 'onBackground',
    'onDestroy', 'onCreate', 'if', 'for', 'while', 'switch', 'catch', 'return', 'super',
}
CALL_RE = re.compile(r'([A-Za-z_]\w*)\s*\(')


def read(p):
    with open(p, encoding='utf-8', errors='replace') as f:
        return f.read()


def strip_comments(src):
    src = re.sub(r'/\*.*?\*/', '', src, flags=re.S)
    return re.sub(r'(?m)//.*$', '', src)


sources = {}
for dirpath, _d, files in os.walk(ETS):
    for fn in files:
        if fn.endswith('.ets'):
            full = os.path.join(dirpath, fn)
            sources[os.path.relpath(full, ETS)] = strip_comments(read(full))

ui_src = {r: s for r, s in sources.items() if r.startswith(UI_DIRS)}
be_src = {r: s for r, s in sources.items() if not r.startswith(UI_DIRS)}

ui_calls, be_calls, per_file = Counter(), Counter(), {}
for rel, src in ui_src.items():
    ui_calls.update(CALL_RE.findall(src))
for rel, src in be_src.items():
    c = Counter(CALL_RE.findall(src))
    per_file[rel] = c
    be_calls.update(c)
test_calls = Counter()
if os.path.isdir(TEST):
    for fn in os.listdir(TEST):
        if fn.endswith('.js'):
            test_calls.update(CALL_RE.findall(read(os.path.join(TEST, fn))))

# 解析类+方法
classes = []
for rel, src in be_src.items():
    cur, depth = None, 0
    for i, line in enumerate(src.splitlines(), 1):
        m_cls = re.match(r'^\s*export\s+(?:abstract\s+)?(?:class|struct)\s+(\w+)', line)
        if m_cls and cur is None:
            cur = {'name': m_cls.group(1), 'line': i, 'methods': []}
            depth = line.count('{') - line.count('}')
            continue
        if cur is not None:
            m_m = re.match(r'^ {2}(?:(?:private|public|protected|static|async|readonly|override)\s+)*'
                           r'([A-Za-z_]\w*)\s*\(', line)
            if m_m and m_m.group(1) not in SKIP:
                cur['methods'].append((m_m.group(1), i))
            depth += line.count('{') - line.count('}')
            if depth <= 0:
                classes.append((rel, cur))
                cur, depth = None, 0
    if cur is not None:
        classes.append((rel, cur))


def refs(name, own_file):
    """返回 (UI 调用, 后端其他文件调用, 测试调用, 同文件内部调用)。
    同文件内部调用必须单独算 —— 否则 `this.xxx()` 会被当成「没人用」。"""
    self_n = per_file.get(own_file, Counter()).get(name, 0)
    other = max(be_calls.get(name, 0) - self_n, 0)
    return (ui_calls.get(name, 0), other, test_calls.get(name, 0), max(self_n - 1, 0))


buckets = defaultdict(lambda: {'no_ui_no_be': [], 'no_ui_test': [], 'no_ui_be': []})
core_unused = 0
for rel, cls in classes:
    layer = rel.split('/')[0] + '/'
    focused = any(rel.startswith(p) for p in FOCUS)
    for mname, mline in cls['methods']:
        ui, be, t, self_n = refs(mname, rel)
        if ui > 0:
            continue
        row = {'file': rel, 'class': cls['name'], 'method': mname, 'line': mline,
               'be': be, 'test': t, 'self': self_n}
        dead = (be == 0 and t == 0 and self_n == 0)
        if not focused:
            if dead:
                core_unused += 1
            continue
        if dead:
            buckets[layer]['no_ui_no_be'].append(row)
        elif be == 0 and self_n == 0:
            buckets[layer]['no_ui_test'].append(row)
        else:
            buckets[layer]['no_ui_be'].append(row)

out = {'layers': {}, 'core_unused': core_unused,
       'ui_files': len(ui_src), 'be_files': len(be_src)}
for layer, b in sorted(buckets.items()):
    out['layers'][layer] = {k: v for k, v in b.items()}
json.dump(out, open(os.environ.get('AUDIT_OUT', '/tmp/audit_layers.json'), 'w'), ensure_ascii=False, indent=1)

print(f"UI {len(ui_src)} 文件 / 后端 {len(be_src)} 文件；core 层完全没人用的方法 {core_unused} 个（不逐条列）\n")
for layer, b in sorted(buckets.items()):
    a, t, i = b['no_ui_no_be'], b['no_ui_test'], b['no_ui_be']
    print(f"━━━━ {layer}  UI 未接：完全没人用 {len(a)} / 只有测试用 {len(t)} / 仅内部用 {len(i)}")
    for label, items in (('★ 完全没人用', a), ('☆ 只有测试在用', t)):
        for it in items[:25]:
            print(f"    {label}  {it['file']}:{it['line']:<5} {it['class']}.{it['method']}")
    print()
