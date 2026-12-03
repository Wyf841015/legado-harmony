#!/usr/bin/env python3
"""模块级 + 方法级双重核对：后端哪些能力 UI 完全没接。

① 模块级：后端文件（排除 core/ 纯模型）有没有被任何 UI 文件 import
② 方法级：已被 import 的模块里，哪些公开方法在 UI 层零引用
③ ViewModel 字段：页面从不读取
"""
import json
import os
import re
from collections import Counter, defaultdict

ROOT = os.environ.get('LEGADO_ROOT',
                      os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ETS = os.path.join(ROOT, 'entry/src/main/ets')
TEST = os.path.join(ROOT, 'test')
UI_DIRS = ('pages/', 'ui/', 'components/', 'entryability/')
CALL_RE = re.compile(r'([A-Za-z_]\w*)\s*\(')
IMPORT_RE = re.compile(r"import\s*\{([^}]*)\}\s*from\s*['\"]([^'\"]+)['\"]")
SKIP = {
    'build', 'aboutToAppear', 'aboutToDisappear', 'onPageShow', 'onPageHide', 'onBackPress',
    'constructor', 'toString', 'toJSON', 'onReady', 'onForeground', 'onBackground',
    'onDestroy', 'onCreate', 'if', 'for', 'while', 'switch', 'catch', 'return', 'super',
}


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

# ── 每个后端文件被哪些 UI 文件 import ──
ui_imports_backend = defaultdict(set)     # backend file -> {ui file}
for rel, src in ui_src.items():
    for names, spec in IMPORT_RE.findall(src):
        if not spec.startswith('.'):
            continue
        target = os.path.normpath(os.path.join(os.path.dirname(rel), spec))
        for cand in (target + '.ets', target, os.path.join(target, 'index.ets')):
            if cand in sources:
                ui_imports_backend[cand].add(rel)
                break

# ── 解析类与方法 ──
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
    self_n = per_file.get(own_file, Counter()).get(name, 0)
    return (ui_calls.get(name, 0),
            max(be_calls.get(name, 0) - self_n, 0),
            test_calls.get(name, 0),
            max(self_n - 1, 0))


# 模块级：功能层里没有任何 UI import 的文件
FUNC_LAYERS = ('service/', 'net/', 'backup/', 'data/repository/', 'viewmodel/', 'tts/',
               'audio/', 'js/', 'sync/', 'web/')
no_ui_module = []
for rel in be_src:
    if not any(rel.startswith(p) for p in FUNC_LAYERS):
        continue
    if rel in ui_imports_backend:
        continue
    cls_names = [c['name'] for r, c in classes if r == rel]
    # 该文件里的类有没有被 UI 层按名字用到（可能经统一出口 re-export）
    used_by_name = [n for n in cls_names if ui_calls.get(n, 0) > 0
                    or any(n in s for s in ui_src.values())]
    no_ui_module.append({'file': rel, 'classes': cls_names,
                         'used_by_name': used_by_name,
                         'test_refs': sum(test_calls.get(n, 0) for n in cls_names)})

# 方法级：已接入模块里的 UI 零引用方法
half_wired = []
for rel, cls in classes:
    if not any(rel.startswith(p) for p in FUNC_LAYERS):
        continue
    if rel not in ui_imports_backend:
        continue
    for mname, mline in cls['methods']:
        ui, be, t, self_n = refs(mname, rel)
        if ui > 0:
            continue
        if be == 0 and t == 0 and self_n == 0:
            kind = '死代码（谁都不调）'
        elif be == 0 and self_n == 0:
            kind = '只有测试在调'
        else:
            kind = '后端内部在用（正常）'
        if kind == '后端内部在用（正常）':
            continue
        half_wired.append({'file': rel, 'class': cls['name'], 'method': mname,
                           'line': mline, 'kind': kind, 'test': t})

# ViewModel 字段页面未读取
vm_fields = []
for rel in [r for r in be_src if r.startswith('viewmodel/')]:
    for i, line in enumerate(be_src[rel].splitlines(), 1):
        m = re.match(r'^ {2}([a-zA-Z_]\w*)\s*:\s*[A-Za-z_][\w<>\[\]|]*\s*=', line)
        if not m:
            continue
        name = m.group(1)
        pat = re.compile(r'\.' + re.escape(name) + r'\b')
        if sum(len(pat.findall(s)) for s in ui_src.values()) == 0:
            vm_fields.append({'file': rel, 'field': name, 'line': i})

out = {'no_ui_module': no_ui_module, 'half_wired': half_wired, 'vm_fields': vm_fields,
       'ui_files': len(ui_src), 'be_files': len(be_src)}
json.dump(out, open(os.environ.get('AUDIT_OUT', '/tmp/audit_module.json'), 'w'), ensure_ascii=False, indent=1)

print(f"UI {len(ui_src)} 文件 / 后端 {len(be_src)} 文件\n")
print(f"━━━━ ① 功能层模块：没有任何 UI 文件 import（{len(no_ui_module)} 个）")
for it in sorted(no_ui_module, key=lambda x: x['file']):
    names = '/'.join(it['classes'][:3])
    tag = f"  ← UI 里出现过类名: {','.join(it['used_by_name'])}" if it['used_by_name'] else ''
    print(f"   {it['file']:<52} {names}{tag}")
print()
print(f"━━━━ ② 已接入模块中的「UI 零引用」方法（{len(half_wired)} 个）")
by_kind = defaultdict(list)
for it in half_wired:
    by_kind[it['kind']].append(it)
for kind, items in by_kind.items():
    print(f"\n  ── {kind}：{len(items)} 个")
    for it in items[:40]:
        t = f" [测试 {it['test']}]" if it['test'] else ''
        print(f"     {it['file']}:{it['line']:<5} {it['class']}.{it['method']}{t}")
    if len(items) > 40:
        print(f"     … 还有 {len(items) - 40} 个")
print()
print(f"━━━━ ③ ViewModel 公开字段：页面从不读取（{len(vm_fields)} 个）")
for it in vm_fields[:40]:
    print(f"   {it['file']}:{it['line']:<5} {it['field']}")
