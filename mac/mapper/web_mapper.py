"""Local settings for the N1 remote. No web access to raw keyboard input."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import signal
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from hermes_mode import HermesMode, foreground, overlay

HERE = Path(__file__).resolve().parent
BUILD = 'n1-mapper-20261130.1'
KEY = 'UserKeyMapping'
SRC, DST = 'HIDKeyboardModifierMappingSrc', 'HIDKeyboardModifierMappingDst'
MATCH = json.dumps({'VendorID': 93, 'ProductID': 1, 'Product': '斐讯遥控器',
                    'Transport': 'Bluetooth Low Energy'}, ensure_ascii=False)


def usage(page, key):
    return (page << 32) | key


def valid_source(value):
    if type(value) is not int:
        return False
    page, key = divmod(value, 1 << 32)
    return (page == 7 and 4 <= key <= 255) or (page == 12 and 1 <= key <= 1023)


K = {**{i + 4: c for i, c in enumerate('ABCDEFGHIJKLMNOPQRSTUVWXYZ')},
     **{i + 30: c for i, c in enumerate('1234567890')},
     **{i + 58: f'F{i+1}' for i in range(12)},
     **{i + 104: f'F{i+13}' for i in range(12)},
     40:'回车', 41:'Esc', 42:'退格', 43:'Tab', 44:'空格', 45:'-', 46:'=',
     47:'[', 48:']', 49:'反斜杠', 51:';', 52:'单引号', 53:'反引号', 54:',', 55:'.',
     56:'/', 73:'Insert', 74:'Home', 75:'Page Up', 76:'Delete', 77:'End', 78:'Page Down',
     79:'方向右', 80:'方向左', 81:'方向下', 82:'方向上',
     224:'左 Ctrl', 225:'左 Shift', 226:'左 Option', 227:'左 Command',
     228:'右 Ctrl', 229:'右 Shift', 230:'右 Option', 231:'右 Command'}
MEDIA = {0x30:'电源', 0x40:'菜单', 0xCD:'播放／暂停', 0xE2:'静音',
         0xE9:'音量加', 0xEA:'音量减', 0x223:'主页', 0x224:'返回'}
# Consumer usages verified to produce actual keyboard events on this device.
MAPPABLE_MEDIA = {usage(12, key) for key in (0x40, 0xE9, 0xEA, 0x223, 0x224)}
TARGETS = {usage(7, key): name for key, name in K.items()}
PRESET = [('up','方向上',82), ('down','方向下',81), ('left','方向左',80),
          ('right','方向右',79), ('ok','确认 / OK',None), ('back','返回',None),
          ('home','主页',None), ('menu','菜单',None), ('volup','音量加',None),
          ('voldown','音量减',None), ('voice','语音键',62), ('power','电源',None)]


def name_of(value):
    if value is None:
        return '待识别'
    page, key = divmod(value, 1 << 32)
    return (K if page == 7 else MEDIA).get(key, '未命名 HID 按键')


def can_map(source):
    return valid_source(source) and (source >> 32 == 7 or source in MAPPABLE_MEDIA)


class Conflict(Exception):
    pass


class Offline(Exception):
    pass


def parse_mapping(text):
    rows = list(re.finditer(r'^\s*([0-9a-f]+)\s+UserKeyMapping\s+(.*)$', text, re.I | re.M))
    if not rows and text.strip().startswith('RegistryID') and len(text.strip().splitlines()) == 1:
        raise Offline('Mini 暂时没有读到遥控器。可按一下实体键唤醒。')
    if len(rows) != 1:
        raise Conflict('系统没有返回唯一的斐讯遥控器；为了不改错设备，未写入。')
    value = text[rows[0].start(2):].strip()
    if value == '(null)' or re.fullmatch(r'\(\s*\)', value):
        return {}
    pairs = {}
    if not (value.startswith('(') and value.endswith(')')):
        raise Conflict('无法识别系统当前的映射格式，未覆盖。')
    entries = re.findall(r'\{([^{}]*)\}', value)
    residue = re.sub(r'\{[^{}]*\}', '', value[1:-1]).replace(',', '').strip()
    if not entries or residue:
        raise Conflict('无法识别系统当前的映射格式，未覆盖。')
    for entry in entries:
        pattern = rf'({SRC}|{DST})\s*=\s*(0x[0-9a-fA-F]+|[0-9]+)\s*;'
        fields = re.findall(pattern, entry)
        if len(fields) != 2 or set(k for k, _ in fields) != {SRC, DST} or re.sub(pattern, '', entry).strip():
            raise Conflict('系统存在无法识别的映射，未覆盖。')
        d = {k: int(v, 16 if v.startswith('0x') else 10) for k, v in fields}
        if d[SRC] in pairs:
            raise Conflict('系统存在重复映射，未覆盖。')
        pairs[d[SRC]] = d[DST]
    return pairs


class NativeHID:
    offline, conflict = Offline, Conflict

    def __init__(self, learn_path):
        self.learn_path = learn_path

    def _property(self, *args):
        try:
            r = subprocess.run(['/usr/bin/hidutil', 'property', '--matching', MATCH, *args],
                               text=True, capture_output=True, check=True, timeout=4)
        except (subprocess.SubprocessError, OSError) as exc:
            raise Conflict('无法调用 macOS 按键服务；没有确认写入。') from exc
        return r.stdout

    def read(self):
        return parse_mapping(self._property('--get', KEY))

    def write(self, mapping):
        payload = json.dumps({KEY: [{SRC: src, DST: dst} for src, dst in sorted(mapping.items())]})
        if parse_mapping(self._property('--set', payload)) != mapping or self.read() != mapping:
            raise Conflict('系统读回与目标配置不一致；没有确认写入。')

    def learn(self, expected=None):
        if expected is not None and not valid_source(expected):
            raise ValueError('原始按键无效。')
        args = [str(self.learn_path)]
        if expected is None:
            args.append('--skip-voice')
        else:
            page, key = divmod(expected, 1 << 32)
            args.extend(('--expect', str(page), str(key)))
        try:
            r = subprocess.run(args, capture_output=True, text=True, timeout=23)
        except (subprocess.SubprocessError, OSError) as exc:
            raise Conflict('按键识别程序没有正常返回。') from exc
        result = re.search(r'^KEY (\d+) (\d+)$', r.stdout, re.M)
        if r.returncode == 0 and result:
            value = usage(*(int(num) for num in result.groups()))
            if valid_source(value):
                return value
        if 'OFFLINE' in r.stdout:
            raise Offline('没找到斐讯遥控器。请唤醒后再试。')
        if 'OPEN_ERROR' in r.stdout:
            raise Conflict('macOS 未允许读取这只遥控器的按键。可先配置已知键；识别需要检查「输入监控」。')
        if 'TIMEOUT_OTHER' in r.stdout:
            raise ValueError('收到了其他按键，但没有等到所选按键。请短按图上高亮的那颗键；语音键请单独选择识别。')
        if 'TIMEOUT' in r.stdout:
            raise ValueError('没有收到实体按键。可先按一下唤醒遥控器，再点识别并短按所选键。原映射没改。')
        raise Conflict('未能从唯一的斐讯遥控器读取按键。')


class Mapper:
    def __init__(self, path, hid):
        self.path, self.hid = path, hid
        self.lock, self.capture = threading.RLock(), threading.Lock()
        self.hermes = None
        self.rows = {ident: {'id': ident, 'label': label, 'source': usage(7, code) if code else None,
                             'observed': False, 'target': None} for ident, label, code in PRESET}
        if path.exists():
            saved = json.loads(path.read_text())
            if saved['schema'] != 1:
                raise ValueError('无法打开未知版本的按键设置')
            for row in saved['rows']:
                if (row['source'] is not None and not valid_source(row['source'])) or (
                    row['target'] is not None and (row['target'] not in TARGETS or row['source'] is None)
                ) or not re.fullmatch(r'[a-z0-9_-]{1,64}', row['id']):
                    raise ValueError('无法安全导入按键设置')
                self.rows[row['id']] = row

    @staticmethod
    def mapping(rows):
        return {r['source']: r['target'] for r in rows.values() if r['target'] is not None}

    def _save(self, rows):
        fd, tmp = tempfile.mkstemp(dir=self.path.parent, prefix='.mapper-')
        try:
            with os.fdopen(fd, 'w', encoding='utf-8') as stream:
                json.dump({'schema': 1, 'rows': list(rows.values())}, stream, ensure_ascii=False, indent=2)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(tmp, self.path)
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)

    def sync(self, reapply=True):
        with self.lock:
            saved = self.mapping(self.rows)
            current = self.hid.read()
            if self.hermes and current == overlay(saved):
                if self.hermes.enabled:
                    return ('connected', 'Hermes 模式')
                if reapply:
                    self.hid.write(saved)
                return ('connected', '已连接 · 正在恢复普通模式')
            if current == saved:
                return ('connected', '映射已同步' if saved else '已连接 · 当前使用原始按键')
            if current:
                raise Conflict('系统存在其他工具设置的斐讯映射；本工具未覆盖。')
            if not reapply:
                return ('connected', '已连接 · 正在重新应用保存的映射')
            self.hid.write(saved)
            return ('connected', '已重新应用保存的映射')

    def snapshot(self):
        with self.lock:
            try:
                status, message = self.sync(reapply=False)
            except (Offline, Conflict) as exc:
                status, message = ('offline' if isinstance(exc, Offline) else 'conflict'), str(exc)
            return {'build': BUILD, 'status': status, 'message': message,
                    'hermes': self.hermes.summary() if self.hermes else None, 'rows': [
                {**r, 'source_name': name_of(r['source']), 'can_map': can_map(r['source']),
                 'code': f'{r["source"] >> 32:02X}:{r["source"] & 0xFFFFFFFF:02X}' if r['source'] else None,
                 'evidence':'已识别' if r['observed'] else ('旧版记录' if r['id']=='voice' else (
                     '参考 · 待确认' if r['source'] is not None else '待识别'))}
                for r in self.rows.values()], 'targets': TARGETS}

    def _replace(self, next_rows):
        if self.hermes and self.hermes.enabled:
            raise Conflict('请先关闭 Hermes 模式，再改普通映射。')
        old_map, next_map = self.mapping(self.rows), self.mapping(next_rows)
        if next_map != old_map:
            current = self.hid.read()
            if current and current != old_map:
                raise Conflict('系统存在其他工具设置的斐讯映射；本工具未覆盖。')
            try:
                self.hid.write(next_map)
            except (Offline, Conflict):
                try:
                    if self.hid.read() == next_map:
                        self.hid.write(current)
                except (Offline, Conflict):
                    pass
                raise
            try:
                self._save(next_rows)
            except OSError:
                if self.hid.read() == next_map:
                    self.hid.write(current)
                raise
        else:
            self._save(next_rows)
        self.rows = next_rows

    def change(self, ident, target):
        with self.lock:
            if ident not in self.rows:
                raise ValueError('未知的实体按键。')
            row = self.rows[ident]
            if target is not None:
                if type(target) is not int or target not in TARGETS:
                    raise ValueError('请从支持的按键中选择。')
                source = row['source']
                if source is None:
                    raise ValueError('先识别这个实体键。')
                if not can_map(source):
                    raise ValueError('已识别这个按键，但尚未验证它的重映射输出。')
                if any(r['source'] == source and r['id'] != ident and r['target'] is not None for r in self.rows.values()):
                    raise ValueError('另一颗已配置的按键报告了同一原始键码，macOS 无法区分它们。')
                if target == source:
                    target = None
            self._replace({**self.rows, ident: {**row, 'target': target}})

    def restore(self):
        with self.lock:
            self._replace({ident: {**row, 'target': None} for ident, row in self.rows.items()})

    def learn(self, ident, label=None):
        if not self.capture.acquire(blocking=False):
            raise Conflict('已有一个按键正在识别。')
        try:
            with self.lock:
                if self.hermes and self.hermes.enabled:
                    raise Conflict('请先关闭 Hermes 模式，再识别实体键。')
                if ident not in self.rows:
                    if ident != 'new' or not isinstance(label, str):
                        raise ValueError('未指定实体按键。')
                    label = label.strip()
                    if not 1 <= len(label) <= 30 or any(ord(c) < 32 for c in label):
                        raise ValueError('请为实体键输入 1–30 个字符。')
                    ident = secrets.token_hex(8)
                else:
                    label = self.rows[ident]['label']
                expected = self.rows.get(ident, {}).get('source')
            source = self.hid.learn(expected)
            if expected is not None and source != expected:
                raise ValueError('收到的不是所选按键，原映射没改。')
            with self.lock:
                previous = self.rows.get(ident, {})
                if previous.get('capture_status') == 'no_bluetooth_report' and any(
                    r['id'] != ident and r['source'] == source for r in self.rows.values()
                ):
                    raise ValueError('只收到了另一颗已知按键的信号，没有确认这颗键的独立蓝牙信号。')
                target = self.rows.get(ident, {}).get('target')
                if target is not None and source != self.rows[ident]['source']:
                    raise ValueError('捕获的按键与这行原始键不同。要换绑实体键，请先恢复这行映射。')
                if any(r['source'] == source and r['id'] != ident and r['target'] is not None for r in self.rows.values()):
                    raise ValueError('这个原始键码已用于另一行映射。请先恢复另一行。')
                row = {'id':ident, 'label':label, 'source':source, 'observed':True,
                       'target':None if source == target else target}
                self._replace({**self.rows, ident: row})
                return row
        finally:
            self.capture.release()


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        self.request.settimeout(28)
        super().setup()

    def log_message(self, *_args):
        pass

    def reply(self, status, typ, blob):
        self.send_response(status)
        self.send_header('Content-Type', typ)
        self.send_header('Content-Length', str(len(blob)))
        self.send_header('Cache-Control','no-store')
        self.send_header('X-Content-Type-Options','nosniff')
        self.send_header('Referrer-Policy','no-referrer')
        self.send_header('Content-Security-Policy', "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'")
        self.end_headers()
        self.wfile.write(blob)

    def send_json(self, status, body):
        self.reply(status, 'application/json; charset=utf-8', json.dumps(body, ensure_ascii=False).encode())

    def expected_host(self):
        return f'127.0.0.1:{self.server.server_port}'

    def allowed_host(self):
        return self.headers.get_all('Host') == [self.expected_host()]

    def do_GET(self):
        if not self.allowed_host():
            return self.send_json(403, {'error':'请使用 Mini 本机地址。'})
        if self.path == '/api/state':
            return self.send_json(200, {**self.server.mapper.snapshot(), 'nonce':self.server.nonce})
        files = {'/':('Visual/visual.html','text/html; charset=utf-8'),
                 '/visual/studio.css':('Visual/studio.css','text/css; charset=utf-8'),
                 '/visual/studio.js':('Visual/studio.js','text/javascript; charset=utf-8'),
                 '/visual/remote-front.svg':('Visual/remote-front.svg','image/svg+xml')}
        if self.path in files:
            file, mime = files[self.path]
            return self.reply(200, mime, (HERE / file).read_bytes())
        self.send_json(404, {'error':'页面不存在。'})

    def do_POST(self):
        if not self.allowed_host() or self.headers.get_all('Origin') != ['http://'+self.expected_host()] or not secrets.compare_digest(
                self.headers.get('X-N1-Nonce', '').encode(), self.server.nonce.encode()):
            return self.send_json(403, {'error':'拒绝跨站请求；请刷新本机页面。'})
        if self.headers.get_content_type() != 'application/json' or self.headers.get('Transfer-Encoding'):
            return self.send_json(400, {'error':'请求格式不正确。'})
        mapper = self.server.mapper
        try:
            size = int(self.headers.get('Content-Length', '-1'))
            if not 1 <= size <= 4096:
                raise ValueError('请求长度不正确。')
            body = json.loads(self.rfile.read(size))
            if not isinstance(body, dict):
                raise ValueError('请求格式不正确。')
            if self.path == '/api/learn':
                row = mapper.learn(body.get('id'), body.get('label'))
                return self.send_json(200, {'id': row['id']})
            if self.path == '/api/map' and 'target' in body:
                mapper.change(body.get('id'), body['target'])
            elif self.path == '/api/hermes' and mapper.hermes and 'enabled' in body:
                with mapper.lock:
                    mapper.hermes.set_enabled(body['enabled'])
            elif self.path == '/api/restore':
                mapper.restore()
            else:
                return self.send_json(404, {'error':'操作不存在。'})
            self.send_json(200, mapper.snapshot())
        except (Offline, Conflict) as exc:
            self.send_json(409, {'error':str(exc)})
        except (ValueError, TypeError, KeyError) as exc:
            self.send_json(400, {'error':str(exc)})
        except OSError:
            self.send_json(500, {'error':'未能保存本机设置。'})


def serve(state, port, helper):
    if not state.parent.is_dir():
        raise RuntimeError('本机状态目录不存在；没有在其他磁盘创建配置。')
    lock = (state.parent / '.web-mapper.lock').open('a')
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    mapper = Mapper(state, NativeHID(helper))
    done = threading.Event()
    remote_watch = HERE / 'remote-watch'
    if remote_watch.is_file():
        mapper.hermes = HermesMode(state.with_name('hermes-mode.json'), remote_watch, mapper.hid,
                                   mapper.lock, lambda: mapper.mapping(mapper.rows))
    with ThreadingHTTPServer(('127.0.0.1', port), Handler) as server:
        server.nonce, server.mapper = secrets.token_urlsafe(24), mapper
        def sync_loop():
            while not done.is_set():
                if mapper.hermes or mapper.mapping(mapper.rows):
                    try:
                        mapper.sync()
                    except (Offline, Conflict):
                        pass
                done.wait(3)
        th = threading.Thread(target=sync_loop, daemon=True)
        th.start()
        http_thread = None
        workspace_notifications = workspace_observer = None
        if mapper.hermes:
            from AppKit import NSWorkspace, NSWorkspaceDidActivateApplicationNotification
            from CoreFoundation import CFRunLoopRunInMode, kCFRunLoopDefaultMode
            foreground()  # Initialize NSWorkspace on the Cocoa main thread.
            workspace_notifications = NSWorkspace.sharedWorkspace().notificationCenter()
            workspace_observer = workspace_notifications.addObserverForName_object_queue_usingBlock_(
                NSWorkspaceDidActivateApplicationNotification, None, None, lambda _note: mapper.hermes.wake())
            mapper.hermes.start()
        def stop(_sig, _frame):
            done.set()
            if not mapper.hermes:
                threading.Thread(target=server.shutdown, daemon=True).start()
        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        print(f'{BUILD} http://127.0.0.1:{server.server_port}', flush=True)
        try:
            if mapper.hermes:
                http_thread = threading.Thread(target=server.serve_forever, name='n1-http', daemon=True)
                http_thread.start()
                while not done.is_set():
                    # AppKit's frontmost state can remain stale when the main
                    # thread is occupied by the Python HTTP selector.
                    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, False)
                    done.wait(0.05)
            else:
                server.serve_forever()
        finally:
            done.set()
            if workspace_observer is not None:
                workspace_notifications.removeObserver_(workspace_observer)
            if http_thread is not None:
                server.shutdown()
                http_thread.join(timeout=4)
            if mapper.hermes:
                mapper.hermes.stop()
            th.join(timeout=9)
            lock.close()


if __name__ == '__main__':
    options = argparse.ArgumentParser()
    options.add_argument('--state', type=Path, required=True)
    options.add_argument('--helper', type=Path, default=HERE / 'learn')
    options.add_argument('--port', type=int, default=18765)
    args = options.parse_args()
    serve(args.state, args.port, args.helper)
