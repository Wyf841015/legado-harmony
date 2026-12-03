"""最小 WebDAV 服务器，用来复现「远端备份解析失败」。

行为尽量贴近坚果云/Nextcloud 这类真实服务：
  · PROPFIND Depth:1 返回 207 多状态 XML，href 是**百分号编码**的绝对路径，
    displayname 有时有、有时没有（两种都要能解析）
  · GET 返回 JSON；认证失败返回 401 + XML 错误体（不是 JSON）
  · 故意留一个内容不是 JSON 的坏文件，用来验证「解析失败」时的错误文案

用法：python3 fake_webdav.py 8899 &
"""
import base64
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8899
DAV_ROOT = '/dav/wyf/backup/'      # 云端备份目录（含中文用户名，模拟坚果云）
USER, PWD = 'wyf', 'secret'

GOOD = {
    'version': 2,
    'createdAt': 1764000000000,
    'bookSources': [{'bookSourceUrl': 'https://a.example.com', 'bookSourceName': '示例源'}],
    'books': [{'bookUrl': 'https://a.example.com/1', 'name': '测试书'}],
    'bookGroups': [{'groupId': 1, 'groupName': '小说', 'order': 0, 'show': True}],
    'replaceRules': [],
    'bookmarks': [{'bookName': '测试书', 'chapterIndex': 3, 'chapterPos': 42, 'time': 1764000000000}],
    'readRecords': [],
    'readRecordDetails': [],
    'readRecordSessions': [],
    'rssSources': [],
    'settings': {'themeMode': 1},
}


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, fmt, *a):
        import sys as _s
        _s.stderr.write('REQ %s %s | %s\n' % (self.command, self.path, fmt % a))
        _s.stderr.flush()

    def log_error(self, fmt, *a):
        import sys as _s
        _s.stderr.write('ERR %s %s | %s\n' % (self.command, self.path, fmt % a))
        _s.stderr.flush()

    # ── 认证 ──
    def _authed(self):
        head = self.headers.get('Authorization', '')
        if not head.startswith('Basic '):
            return False
        try:
            raw = base64.b64decode(head[6:]).decode('utf-8', 'replace')
        except Exception:
            return False
        return raw == f'{USER}:{PWD}'

    def _deny(self):
        body = ('<?xml version="1.0" encoding="utf-8"?>\n'
                '<d:error xmlns:d="DAV:"><d:message>not authorized</d:message></d:error>')
        self._reply(401, body, 'application/xml; charset=utf-8')

    def _reply(self, code, body, ctype='text/plain; charset=utf-8', extra=None):
        data = body.encode('utf-8') if isinstance(body, str) else body
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(data)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def _drain(self):
        n = int(self.headers.get('Content-Length', '0') or 0)
        if n > 0:
            self.rfile.read(n)

    def _path(self):
        p = self.path.split('?')[0]
        from urllib.parse import unquote
        return unquote(p)

    # ── 方法 ──
    def do_PROPFIND(self):
        self._drain()
        if not self._authed():
            return self._deny()
        from urllib.parse import quote
        want_dir = self._path()
        if not want_dir.endswith('/'):
            want_dir += '/'
        if want_dir != DAV_ROOT:
            return self._reply(404, 'not found')
        names = ['legado-backup-v2-20261203-190000.json',
                 'legado_backup_1764000000000.json',   # 老命名（下划线）
                 'broken.json',                        # 内容不是 JSON
                 'gzip.json',                          # 服务端 gzip 压过的内容
                 'empty.json']                         # 200 但响应体为空
        items = ['<d:response><d:href>%s</d:href><d:propstat><d:prop>'
                 '<d:resourcetype><d:collection/></d:resourcetype></d:prop>'
                 '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>'
                 % quote(want_dir)]
        for i, n in enumerate(names):
            href = quote(want_dir + n)
            disp = '' if i % 2 == 0 else '<d:displayname>%s</d:displayname>' % n
            items.append(
                '<d:response><d:href>%s</d:href><d:propstat><d:prop>'
                '<d:resourcetype/><d:getcontentlength>100</d:getcontentlength>'
                '%s</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>'
                % (href, disp))
        xml = ('<?xml version="1.0" encoding="utf-8"?>\n'
               '<d:multistatus xmlns:d="DAV:">%s</d:multistatus>' % ''.join(items))
        self._reply(207, xml, 'application/xml; charset=utf-8')

    def do_GET(self):
        if not self._authed():
            return self._deny()
        p = self._path()
        name = p[len(DAV_ROOT):] if p.startswith(DAV_ROOT) else ''
        if name == 'legado-backup-v2-20261203-190000.json':
            return self._reply(200, json.dumps(GOOD, ensure_ascii=False),
                               'application/json; charset=utf-8')
        if name == 'legado_backup_1764000000000.json':
            old = dict(GOOD)
            old['version'] = 1
            return self._reply(200, json.dumps(old, ensure_ascii=False),
                               'application/json; charset=utf-8')
        if name == 'gzip.json':
            import gzip as _gz
            raw = _gz.compress(json.dumps(GOOD, ensure_ascii=False).encode('utf-8'))
            return self._reply(200, raw, 'application/json',
                               {'Content-Encoding': 'gzip'})
        if name == 'empty.json':
            return self._reply(200, '', 'application/json')
        if name == 'broken.json':
            return self._reply(200, '<html><body>502 Bad Gateway</body></html>',
                               'text/html; charset=utf-8')
        return self._reply(404, 'not found')

    def do_PUT(self):
        if not self._authed():
            return self._deny()
        length = int(self.headers.get('Content-Length', '0'))
        self.rfile.read(length)
        self._reply(201, '')

    def do_MKCOL(self):
        if not self._authed():
            return self._deny()
        self._reply(201, '')


if __name__ == '__main__':
    srv = ThreadingHTTPServer(('127.0.0.1', PORT), Handler)
    print(f'fake webdav on http://127.0.0.1:{PORT}{DAV_ROOT}', flush=True)
    srv.serve_forever()
