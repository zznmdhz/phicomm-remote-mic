"""Device-only, foreground-only shortcut mode. No global key tap, no web injection."""
import json
import os
import selectors
import socket
import subprocess
import tempfile
import threading
import time
from pathlib import Path

HERMES = Path('/Applications/Hermes.app')
BUNDLE = 'com.nousresearch.hermes'


def hid(page, usage):
    return page << 32 | usage


# Native macOS virtual-key codes, not USB usages, for outbound events.
# Draft clear is a deliberately private plugin shortcut, not Cmd+A/delete.
ACTIONS = {
    hid(7, 0x52): ('上一个对话', 64, 'mcsa'), hid(7, 0x51): ('下一个对话', 79, 'mcsa'),
    hid(7, 0x50): ('退格', 51, ''), hid(7, 0x4f): ('换行', 36, 's'),
    hid(12, 0x223): ('新建对话', 45, 'm'), hid(12, 0x224): ('清空未发送草稿', 80, 'mcsa'),
    hid(12, 0xe9): ('复制', 8, 'm'), hid(12, 0xea): ('粘贴', 9, 'm'),
    hid(7, 0x66): ('停止当前回复', 53, ''),
}


def overlay(normal):
    return {**normal, **dict.fromkeys(ACTIONS, hid(7, 0))}


def foreground():
    from AppKit import NSWorkspace
    app = NSWorkspace.sharedWorkspace().frontmostApplication()
    if app and app.bundleIdentifier() == BUNDLE and str(app.bundleURL().path()) == str(HERMES):
        return app.processIdentifier()
    return None


def post(pid, key, mods):
    import Quartz as q
    flags = {'c': q.kCGEventFlagMaskControl, 's': q.kCGEventFlagMaskShift,
             'm': q.kCGEventFlagMaskCommand, 'a': q.kCGEventFlagMaskAlternate}
    if not q.CGPreflightPostEventAccess():
        return False
    events = [q.CGEventCreateKeyboardEvent(None, key, down) for down in (True, False)]
    if not all(events) or foreground() != pid:
        return False
    for event in events:
        q.CGEventSetFlags(event, sum(flags[m] for m in mods))
        q.CGEventPostToPid(pid, event)
    return True


class HermesMode:
    def __init__(self, path, helper, driver, lock, get_normal):
        self.path, self.helper, self.driver = path, helper, driver
        self.lock, self.get_normal = lock, get_normal
        self.enabled = path.exists() and json.loads(path.read_text()) == {'enabled': True}
        self.active = False
        self.detail = ''
        self.phase = 'starting'
        self.exiting = threading.Event()
        self.thread = None
        self.child = None
        self.wake_read, self.wake_write = socket.socketpair()
        self.wake_read.setblocking(False)
        self.wake_write.setblocking(False)

    def wake(self):
        try:
            self.wake_write.send(b'x')
        except (BlockingIOError, OSError):
            pass

    def summary(self):
        return {'enabled': self.enabled, 'active': self.active, 'detail': self.detail, 'phase': self.phase,
                'actions': {str(code): item[0] for code, item in ACTIONS.items()}}

    def set_enabled(self, value):
        if type(value) is not bool:
            raise ValueError('模式选择无效。')
        if value:
            import Quartz as q
            if not q.CGPreflightPostEventAccess() or not self.helper.is_file():
                raise ValueError('按键助手尚未具备运行条件；原映射未改。')
        if not value:
            try:
                self.restore()
            except self.driver.offline:
                self.active = False
        fd, temp = tempfile.mkstemp(prefix='.hermes-mode-', dir=self.path.parent)
        try:
            with os.fdopen(fd, 'w') as stream:
                json.dump({'enabled': value}, stream)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temp, self.path)
        finally:
            Path(temp).unlink(missing_ok=True)
        self.enabled = value
        self.wake()

    def restore(self):
        normal = self.get_normal()
        current = self.driver.read()
        if current == overlay(normal):
            self.driver.write(normal)
        self.active = False

    def accepts(self, actual, normal):
        return actual == normal or actual == overlay(normal)

    def sync(self, target_pid, ready):
        normal = self.get_normal()
        wanted = bool(self.enabled and target_pid and ready)
        current = self.driver.read()
        if self.accepts(current, normal) or not current:
            target = overlay(normal) if wanted else normal
            if target != current:
                self.driver.write(target)
            self.active = wanted
            self.detail = ''
        else:
            self.active = False
            self.detail = '发现其他设备映射，未覆盖。'

    def deliver(self, code, target_pid, emitter=post, focus=foreground):
        action = ACTIONS.get(code)
        if not (action and self.enabled and self.active and target_pid and focus() == target_pid):
            return False
        _, key, mods = action
        return emitter(target_pid, key, mods)

    def run(self):
        import Quartz as q
        ready = False
        buffer = b''
        retry_at = 0
        with selectors.DefaultSelector() as selector:
            selector.register(self.wake_read, selectors.EVENT_READ)
            try:
                while not self.exiting.is_set():
                    pid = foreground() if self.enabled else None
                    permitted = self.enabled and q.CGPreflightPostEventAccess()
                    phase = ('disabled' if not self.enabled else 'missing_post_access' if not permitted else
                             'waiting_focus' if not pid else 'waiting_device')
                    child = self.child
                    if child and (not permitted or child.poll() is not None):
                        selector.unregister(child.stdout)
                        self.stop_child()
                        ready, buffer = False, b''
                    # Observe this remote non-exclusively even outside Hermes;
                    # only apply the overlay or dispatch when Hermes is in front.
                    if permitted and self.child is None and time.monotonic() >= retry_at:
                        retry_at = time.monotonic() + 1
                        try:
                            self.child = subprocess.Popen([str(self.helper)], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
                            selector.register(self.child.stdout, selectors.EVENT_READ)
                        except OSError:
                            self.stop_child()
                    with self.lock:
                        try:
                            if self.enabled or self.active:
                                self.sync(pid, ready and bool(permitted))
                            if self.active:
                                phase = 'active'
                            elif self.detail:
                                phase = 'device_unavailable'
                            elif phase == 'missing_post_access':
                                self.detail = '按键后台无法发送系统按键；普通映射仍保留。'
                            self.phase = phase
                        except (RuntimeError, OSError, self.driver.offline, self.driver.conflict):
                            self.active, self.detail = False, '等待遥控器重新连接或映射恢复。'
                            self.phase = 'device_unavailable'
                    for key, _ in selector.select(0.35):
                        if key.fileobj is self.wake_read:
                            self.wake_read.recv(4096)
                            continue
                        data = os.read(key.fd, 2048)
                        if not data:
                            selector.unregister(key.fileobj)
                            self.stop_child()
                            ready, buffer = False, b''
                            continue
                        # Only deliver if this batch was read under an existing
                        # overlay. A startup/transition press may already have
                        # reached macOS as its ordinary key; never replay it.
                        dispatch = ready and self.active
                        buffer += data
                        while b'\n' in buffer:
                            line, buffer = buffer.split(b'\n', 1)
                            if line == b'READY':
                                ready = True
                            elif dispatch and line.startswith(b'PRESS ') and line[6:].isdigit() and not self.exiting.is_set():
                                with self.lock:
                                    self.deliver(int(line[6:]), pid)
            finally:
                self.stop_child()
                with self.lock:
                    try:
                        if self.enabled or self.active:
                            self.restore()
                    except (RuntimeError, OSError, self.driver.offline, self.driver.conflict):
                        self.active = False

    def stop_child(self):
        if self.child is not None:
            if self.child.poll() is None:
                self.child.terminate()
                try:
                    self.child.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    self.child.kill()
                    self.child.wait(timeout=1)
            self.child.stdout.close()
            self.child = None

    def start(self):
        self.thread = threading.Thread(target=self.run, name='n1-hermes-mode', daemon=True)
        self.thread.start()

    def stop(self):
        self.exiting.set()
        self.wake()
        if self.thread:
            self.thread.join(timeout=10)
        if not self.thread or not self.thread.is_alive():
            self.wake_read.close()
            self.wake_write.close()
