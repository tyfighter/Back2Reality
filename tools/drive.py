"""
drive.py - run the emulator and talk to its console like a person would (expect-style)

    python tools/drive.py SCRIPT [--exe build/b2r.exe] [--timeout S] [-- emulator args...]

The emulator args name the machine (-- --system IP15 ...: docs/system.md).

The emulator runs from a copy, build/run/<exe name>_TAG.exe, so a rebuild can relink the original
while a session is going.

SCRIPT is a text file of steps, one per line:
    expect TEXT        wait until TEXT appears on the console (since the last match)
    fail TEXT          from here on, TEXT appearing on the console fails the run at once (an
                       expect waiting for something that can't come now: a guest that powered
                       off early shows the PROM's "System Maintenance Menu"); "fail" alone
                       forgets them
    send TEXT          type TEXT (\\r, \\n, \\e and \\xNN are expanded; a line ending isn't added)
    sendline TEXT      type TEXT and a carriage return.  Keep a line under 256 characters: the
                       guest's tty takes MAX_CANON = 256 bytes a line (IRIX's sys/param.h)
                       and loses the rest (2026-12-14: a 279-character line on IRIX 6.2 ran
                       without its last 24, its end marker among them, so the next expect waited
                       out its timeout)
    sleep SECONDS
    stamp NAME         append "<host time> NAME" to build/run/drive_stamps_TAG.txt
    stop [SECONDS]     close the emulator's console input and wait (default 60 s) for it to exit
                       by itself; with the emulator's -e that ends the run cleanly (-W written)
    mouse X Y [LMR]    (-G) move the mouse in the RealityEngine window to pixel X, Y of IRIX's screen,
                       however large the window shows it, with the buttons named held (none: all
                       up); the guest's serial mouse follows (sys/mouse.asm).  With more pipes the
                       window shows every display (pipe 1's are the pixels from X = 1280 on, pipe
                       2's from 2560, as --layout side has them)
    click X Y          mouse X Y, mouse X Y L, half a second, mouse X Y
    window N           (--pipes 2 or 3, with a window each: --layout docked or apart) the steps
                       after it go to pipe N's window, 0 (as at first), 1 or 2: its display's pixels
    type TEXT          (-G) type TEXT on the guest's keyboard (\r etc. expanded; shifted
                       characters press Shift), a key down and up each
    key NAME...        (-G) press and release keys by Windows virtual-key name or number
                       (Escape, F1, Return, 0x41...), together: all down, then all up
    give               (-G) the window is a person's from here on.  Once "mouse", "click", "type" or
                       "key" has sent it something, a click in it no longer captures the mouse and
                       keyboard; after "give" it does again, until the next of those steps
    shot N             (-G -W FILE) write the screen now, as FILE with _NNN before the extension
                       (pipe n's, with more: _NNN_pn)
    state N            (-G -K PREFIX) write the RealityEngine's state now as PREFIX_NNN.rcap: the
                       frame buffer, every plane, and what draws it (docs/re-renderer.md "Captures")
    capture N          (-G -K PREFIX) open PREFIX_NNN.rcap: the state now, then every word drawn,
                       until "capture stop" or the end of the run; gfxview PREFIX_NNN.rcap redraws it
    capture stop
    insert C,ID PATH   put PATH, a CD image or a folder (which becomes a CD), in the CD-ROM drive
                       C,ID (the emulator's -R C,ID) as the machine runs; what is in it goes out
                       first, and the guest is given the time to notice (host/media.asm).  With or
                       without -G.  A failure fails the run, as an expect's timeout does
    eject C,ID [anyway]  take out what is in the drive; IRIX keeps a mounted CD locked in, and
                       "anyway" takes it out all the same
    put [over|both] USER:DIR PATH...
                       copy PATHs, Windows files and folders, into IRIX as it runs, to the folder DIR
                       as the user USER (host/copy.asm, docs/files.md "Copies"), and wait until it is done.
                       Without DIR: the user's Desktop; without USER: whoever is logged in on the
                       screen.  What is there already under one of the names is written over, or the
                       new one gets a "~1", or (without a word) nothing is copied.  A PATH with
                       spaces is in "...".  A failure fails the run
    get [over|both] USER:DIR NAME... PATH
                       copy NAMEs, files, folders and patterns in IRIX's folder DIR, into the Windows
                       folder PATH
    drop [X Y] PATH... (-G) drop PATHs on the window, at its own pixel X, Y ("mouse"'s, as long as the
                       window is as large as IRIX's screen): what Windows sends it then.  They go to
                       what is there in IRIX (host/drop.asm), or else to the Desktop of whoever is
                       logged in; without X Y, always to that.  Waits for the log's line about it
    out FOLDER         (-G) the files that are dragged in IRIX now ("mouse X Y L" on an icon, and on
                       from there) go to FOLDER, a Windows folder, as if they had been dragged out of
                       the window (host/dragout.asm, docs/files.md "Drags out"), but without Windows' part of
                       it.  It ends IRIX's drag, not the button: "mouse X Y" comes after it
    share PATH [ro]    let IRIX use PATH, a Windows folder, as /host/NAME (the emulator's log says the
                       name; host/share.asm, docs/files.md "Shared folders"); ro: IRIX can only read it
    unshare NAME       not any more
    size WxH[,WxH...]  (-G) IRIX's desktop is that large when its X server next starts: a size a pipe, or
                       one for all of them (host/sizeui.asm)
    xrestart           (-G) IRIX's X server starts again, as the window's menu "Desktop size" has it (by
                       keys of SGI's: gfx/screen.inc WM_SCR_AGAIN): who is logged in on the screen isn't
                       any more, and the login screen comes back, in what "size" said
    try insert ... / try put ...  (any of these nine) the same, but a failure is only reported
    # comment

--set NAME=VALUE replaces @NAME@ in the script.  --tag TAG names the transcript/log files
build/run/drive_console_TAG.txt / build/run/drive_log_TAG.txt, so runs can go in parallel.

--control FILE keeps the emulator running after the script and takes more steps from FILE as
lines are appended to it after launch (the same step syntax; "quit" ends the run; lines appended
while the script is still running wait their turn).  That turns a run into an
interactive session for long dialogs (fx, inst): append a step, then read the transcript.
In that mode a timed-out expect is reported and the run goes on (the session is too valuable to
end over a prompt that didn't come).  Lines appended to FILE.now act at once, even while a step
is waiting: "send TEXT" / "sendline TEXT" type it now, "skip" ends the expect in progress as if
it had matched (a prompt hidden behind a pager, say), "quit" ends the run, "stop" closes the
emulator's input (with -e it stops itself and writes its reports: a wedged guest's registers,
with -r); "shot", "state" and
"capture" too (they are only messages to the window), and "insert", "eject", "put", "get", "drop",
"out", "share", "unshare", "size".

The whole console transcript goes to stdout as it arrives, and is also written to
build/run/drive_console.txt.  The emulator's log (stderr) goes to build/run/drive_log.txt.
Exit code: 0 if every expect matched, 1 on a timeout or if B2R ended first (the transcript says which).
"""
import argparse
import os
import re
import shutil
import struct
import subprocess
import sys
import threading
import time

def window_step(win, cmd, arg):
    """shot / state / capture: a message to the window, whichever it is (gfx/screen.asm wndproc;
    host/b2r.asm gfx_frame acts on it, each pipe's): WM_APP + n a shot, WM_APP + 1000 + code a
    capture request (b2r.asm capreq: n "capture n", 1000 "capture stop", 2000 + n "state n").
    True if it was one."""
    if cmd == 'shot':
        win.post(0x8000 + int(arg), 0, 0)
    elif cmd == 'state':
        win.post(0x8000 + 1000 + 2000 + int(arg), 0, 0)
    elif cmd == 'capture':
        win.post(0x8000 + 1000 + (1000 if arg.strip() == 'stop' else int(arg)), 0, 0)
    else:
        return False
    return True

class Control:
    """The emulator's control thread: requests to its message-only window, class b2r_control, found
    by process id (host/control.inc: MC_*)."""
    DRIVE = {2: 'IRIX keeps the CD in this drive locked in (eject it there, or "anyway")', 3: 'no such CD-ROM drive (-R)',     # host/media.asm: MR_*
             4: "it can't be read", 5: 'more than IRIX can read from a CD (2 GB)', 6: 'too many files or folders for a CD',
             7: "the CD's image can't be written to the temporary folder", 8: "the machine doesn't answer", 9: 'not a request'}
    COPY = {2: 'not everything', 3: 'stopped', 4: "IRIX doesn't answer (is it up? has it been set up for this? docs/guide.md)", 5: 'IRIX has no rshd running',      # host/copy.inc: CR_*
            6: "IRIX doesn't let B2R in", 7: "nobody is logged in on IRIX's screen", 8: "IRIX's folder can't be used", 9: "there isn't room for it",
            10: 'something of that name is there', 11: "Windows can't read it", 12: "Windows can't write it", 13: 'there is nothing of that name', 14: 'the connection broke off', 15: "IRIX's answer makes no sense",
            16: "that user may not write in IRIX's folder"}
    OUT = {2: 'nobody drags files in IRIX', 3: "IRIX's X server can't be asked (the log says why)", 4: "the drag in IRIX didn't end"}     # host/control.inc: OUT_*
    SHARE = {2: "it can't be shared", 3: 'too many folders are shared already', 4: 'it is shared already', 5: 'no memory',              # host/shareui.asm: SR_*
             6: 'no folder of that name is shared', 0: 'not a request'}
    SIZE = {2: "the raster managers there are can't show that (--rms), or it is under 640x480", 3: 'no such pipe, no display (-G), or no video format in its EEPROM',    # host/sizeui.asm: SZ_*
            4: "the machine doesn't answer", 5: 'not a size', 0: 'not a request'}

    def __init__(self, proc, timeout, win, log):
        import ctypes
        from ctypes import wintypes
        self.ct, self.wt, self.proc, self.timeout = ctypes, wintypes, proc, timeout
        self.win, self.log = win, log            # (the window, the emulator's log: for drop)
        self.u = ctypes.windll.user32
        self.u.FindWindowExW.argtypes = [wintypes.HWND, wintypes.HWND, wintypes.LPCWSTR, wintypes.LPCWSTR]
        self.u.FindWindowExW.restype = wintypes.HWND
        self.u.SendMessageTimeoutW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, ctypes.c_void_p, wintypes.UINT, wintypes.UINT, ctypes.c_void_p]
        self.u.SendMessageTimeoutW.restype = ctypes.c_ssize_t

    def window(self):
        for c in ('b2r_control', 'veduta_control', 'insane_control'):      # (the others: builds from before 2026-12-28 and 2026-12-26)
            h = None
            while h := self.u.FindWindowExW(-3, h, c, None):               # HWND_MESSAGE: its children
                p = self.wt.DWORD()
                self.u.GetWindowThreadProcessId(h, self.ct.byref(p))
                if p.value == self.proc.pid: return h

    def request(self, what, data):
        """the answer to MC_* what with the bytes data, a number; or why there is none, a string"""
        ct = self.ct
        end = time.time() + 20                   # (an emulator just started has no window yet)
        while not (h := self.window()):
            if self.proc.poll() is not None or time.time() > end:
                return 'no emulator'
            time.sleep(0.1)
        b = ct.create_string_buffer(data, len(data) + 2)
        cds = (ct.c_void_p * 3)(what, len(data), ct.cast(b, ct.c_void_p).value)      # COPYDATASTRUCT
        res = ct.c_size_t()
        if not self.u.SendMessageTimeoutW(h, 0x4a, 0, ct.byref(cds), 0, 120000, ct.byref(res)):
            return 'no answer from the emulator'
        return res.value

    def said(self, value, words):
        """(True, what came of it) or (False, why not)"""
        if isinstance(value, str): return False, value
        code, err = value & 0xffff, value >> 16
        if code == 1: return True, 'done'
        return False, words.get(code, 'answer %d' % code) + (': ' + self.ct.FormatError(err) if err else '')

    def drive(self, what, text):
        """what is 1 insert, 2 eject, 3 eject anyway"""
        return self.said(self.request(what, text.encode('utf-16-le')), self.DRIVE)

    def copy(self, what, strings):
        """what is 4 put, 5 get: the copy, to its end"""
        n = self.request(what, ('\0'.join(strings) + '\0\0').encode('utf-16-le'))
        if not n: return False, 'not a request'
        t = time.time()
        while not isinstance(n, str):
            a = self.request(6, n.to_bytes(4, 'little'))
            if a: return self.said(a, self.COPY)
            if time.time() - t > self.timeout:
                self.request(7, n.to_bytes(4, 'little'))
                return False, 'not done after %d s: stopped' % self.timeout
            time.sleep(0.02)
        return False, n

    def share(self, what, strings):
        """what is 8 share, 9 unshare"""
        return self.said(self.request(what, ('\0'.join(strings) + '\0').encode('utf-16-le')), self.SHARE)

    def size(self, text):
        """the pipes' desktops from their X servers' next start on: WxH[,WxH...]"""
        return self.said(self.request(12, text.encode('utf-16-le')), self.SIZE)

    def out(self, folder):
        """what is dragged in IRIX now is copied to that folder, and the drag ends"""
        a = self.request(10, (folder + '\0').encode('utf-16-le'))
        if a != 1: return False, a if isinstance(a, str) else 'not a request (is there a window, -G?)'
        t = time.time()
        while time.time() - t < self.timeout:
            a = self.request(11, b'')
            if isinstance(a, str): return False, a
            if a:
                what, worst, n = a & 0xff, a >> 8 & 0xff, a >> 16
                said = [self.OUT[what]] if what != 1 else []
                if n: said.append('%d of them: %s' % (n, 'done' if worst == 1 else self.COPY.get(worst, 'answer %d' % worst)))
                return (what, worst) == (1, 1), '; '.join(said)
            time.sleep(0.02)
        return False, 'not done after %d s' % self.timeout

    def drop(self, paths, at=None):
        """paths dropped on the window at that pixel, or on its frame, as Windows tells it (WM_DROPFILES),
        and what the log says then"""
        ct, k = self.ct, self.ct.windll.kernel32
        if not self.win.find(): return False, 'no window (-G)'
        data = struct.pack('<IiiII', 20, *(at or (0, 0)), at is None, 1) + ('\0'.join(paths) + '\0\0').encode('utf-16-le')     # a DROPFILES
        for f in (k.GlobalAlloc, k.GlobalLock): f.restype = ct.c_void_p
        for f in (k.GlobalLock, k.GlobalUnlock): f.argtypes = [ct.c_void_p]
        h = k.GlobalAlloc(0x42, ct.c_size_t(len(data)))                  # movable, zeros
        ct.memmove(k.GlobalLock(h), data, len(data))
        k.GlobalUnlock(h)
        start = os.path.getsize(self.log)
        self.win.post(0x233, h, 0)
        end = time.time() + self.timeout
        while time.time() < end and self.proc.poll() is None:
            with open(self.log, 'rb') as f:
                f.seek(start)
                said = [m.decode('utf-8', 'replace').strip() for m in re.findall(rb'(?:b2r|veduta|insane): ((?:not all of )?what was dropped .*|dropped into IRIX.*|(?:not )?copied into IRIX.*)\n', f.read())]
            if said and not said[-1].startswith('what was dropped goes'):
                return not said[-1].startswith('not '), '; '.join(said)
            time.sleep(0.05)
        return False, 'nothing in the log'

def control_step(control, cmd, arg):
    """insert, eject, put, get, drop, out, share, unshare, size: True done, False not (said), None: it
    isn't one."""
    if cmd in ('insert', 'eject'):
        drive, _, rest = arg.strip().partition(' ')
        rest = rest.strip().strip('"')
        if cmd == 'insert':
            ok, why = control.drive(1, drive + ',' + os.path.abspath(rest)) if rest else (False, 'insert C,ID PATH')
        else:
            ok, why = control.drive(3 if rest == 'anyway' else 2, drive)
    elif cmd in ('put', 'get', 'drop'):
        words = [q or w for q, w in re.findall(r'"([^"]*)"|(\S+)', arg)]
        how = words.pop(0) if cmd != 'drop' and words and words[0] in ('over', 'both') else ''
        if cmd == 'drop':
            at = (int(words.pop(0)), int(words.pop(0))) if len(words) > 2 and words[0].isdigit() and words[1].isdigit() else None
            ok, why = control.drop([os.path.abspath(w) for w in words], at) if words else (False, 'drop [X Y] PATH...')
        elif len(words) < 2 or ':' not in words[0]:
            ok, why = False, cmd + (' USER:DIR PATH...' if cmd == 'put' else ' USER:DIR NAME... PATH')
        else:
            user, _, folder = words.pop(0).partition(':')
            if cmd == 'put':
                ok, why = control.copy(4, [how, user, folder] + [os.path.abspath(w) for w in words])
            else:
                ok, why = control.copy(5, [how, user, folder, os.path.abspath(words[-1])] + words[:-1])
    elif cmd == 'out':
        folder = arg.strip().strip('"')
        ok, why = control.out(os.path.abspath(folder)) if folder else (False, 'out FOLDER')
    elif cmd == 'share':
        m = re.fullmatch(r'("[^"]+"|\S+)(\s+ro)?', arg.strip())
        ok, why = control.share(8, ['ro' if m[2] else '', os.path.abspath(m[1].strip('"'))]) if m else (False, 'share PATH [ro]')
    elif cmd == 'unshare':
        ok, why = control.share(9, [arg.strip()])
    elif cmd == 'size':
        ok, why = control.size(arg.strip())
    else:
        return None
    sys.stdout.write('\n[drive: %s %s: %s]\n' % (cmd, arg.strip(), why))
    sys.stdout.flush()
    return ok

def expand(t):
    t = re.sub(r'\\x([0-9a-fA-F]{2})', lambda m: chr(int(m.group(1), 16)), t)
    return t.replace('\\r', '\r').replace('\\n', '\n').replace('\\e', '\x1b')

class Window:
    """The emulator's RealityEngine window (gfx/screen.asm, class b2r_re), found by process id;
    mouse and screenshot messages are posted to it.  With a window a pipe, pipe self.pipe's, by its
    title ("B2R: RealityEngine pipe N ...")."""
    def __init__(self, pid):
        import ctypes
        from ctypes import wintypes
        self.u = ctypes.windll.user32
        self.u.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
        # per-monitor DPI aware, as the window is: otherwise Windows rescales the posted mouse
        # coordinates by the display scale (1.5 at 150%)
        self.u.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
        self.pid = pid; self.hwnd = None; self.ct = ctypes; self.wt = wintypes
        self.pipe = 0

    def find(self):
        if self.hwnd: return self.hwnd
        ct, wt = self.ct, self.wt
        found = []
        def cb(h, _):
            p = wt.DWORD()
            self.u.GetWindowThreadProcessId(h, ct.byref(p))
            name = ct.create_unicode_buffer(64)
            self.u.GetClassNameW(h, name, 64)
            if p.value == self.pid and name.value in ('b2r_re', 'veduta_re', 'insane_re'):     # (as above)
                title = ct.create_unicode_buffer(128)
                self.u.GetWindowTextW(h, title, 128)
                n = re.search(r'RealityEngine pipe (\d)', title.value)
                if n is None or int(n.group(1)) == self.pipe: found.append(h)
            return True
        self.u.EnumWindows(ct.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)(cb), 0)
        self.hwnd = found[0] if found else None
        return self.hwnd

    def post(self, msg, wp, lp):
        if not self.find():
            sys.stdout.write('\n[drive: no RealityEngine window]\n'); return
        self.u.PostMessageW(self.hwnd, msg, wp, lp)

    VK = {'escape': 0x1b, 'esc': 0x1b, 'return': 0x0d, 'enter': 0x0d, 'tab': 0x09, 'space': 0x20,
          'backspace': 0x08, 'shift': 0x10, 'control': 0x11, 'ctrl': 0x11, 'alt': 0x12,
          'left': 0x25, 'up': 0x26, 'right': 0x27, 'down': 0x28, 'home': 0x24, 'end': 0x23,
          'pageup': 0x21, 'pagedown': 0x22, 'insert': 0x2d, 'delete': 0x2e}
    EXT = {0x25, 0x26, 0x27, 0x28, 0x24, 0x23, 0x21, 0x22, 0x2d, 0x2e, 0x6f}           # (0x6f: the keypad's /)

    def keyev(self, vk, up):
        """WM_KEYDOWN / WM_KEYUP for virtual key vk, with its scan code (what the window reads)."""
        sc = self.u.MapVirtualKeyW(vk, 0)
        lp = 1 | sc << 16 | (1 << 24 if vk in self.EXT else 0) | ((3 << 30) if up else 0) | 1 << 25
        # (bit 25, reserved: scripted - the window takes it without capture, and won't capture until give())
        self.post(0x101 if up else 0x100, vk, lp)

    def keys(self, names):
        vks = []
        for n in names:
            v = self.VK.get(n.lower())
            if v is None and n.lower().startswith('f') and n[1:].isdigit(): v = 0x6f + int(n[1:])
            if v is None: v = int(n, 0) if n[:1].isdigit() else ord(n.upper()[0])
            vks.append(v)
        for v in vks: self.keyev(v, False)
        time.sleep(0.1)
        for v in reversed(vks): self.keyev(v, True)

    def type(self, text):
        for ch in text:
            r = self.u.VkKeyScanW(ord(ch))
            vk, shift = r & 0xff, (r >> 8) & 1
            if shift: self.keyev(0x10, False)
            self.keyev(vk, False); time.sleep(0.03); self.keyev(vk, True)
            if shift: self.keyev(0x10, True)
            time.sleep(0.05)

    def mouse(self, x, y, btn=''):
        wp = (1 if 'L' in btn else 0) | (2 if 'R' in btn else 0) | (0x10 if 'M' in btn else 0)
        wp |= 0x1000        # scripted: taken without capture; the window won't capture until give()
        self.post(0x200, wp, (y & 0xffff) << 16 | (x & 0xffff))     # WM_MOUSEMOVE

    def give(self):
        self.post(0x8000 + 4001, 0, 0)      # gfx/screen.inc WM_SCR_GIVE: a click captures again

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('script')
    ap.add_argument('--exe', default='build/b2r.exe')
    ap.add_argument('--timeout', type=float, default=600.0, help='seconds per expect')
    ap.add_argument('--set', action='append', default=[], help='NAME=VALUE for @NAME@')
    ap.add_argument('--tag', default='')
    ap.add_argument('--control', default='', help='after the script, take steps from this file')
    argv = sys.argv[1:]
    args = []
    if '--' in argv:                     # everything after -- goes to the emulator
        i = argv.index('--')
        argv, args = argv[:i], argv[i + 1:]
    a = ap.parse_args(argv)
    sfx = ('_' + a.tag) if a.tag else ''
    # Everything a run leaves goes into build/run, which can be emptied at any time.  The emulator runs
    # from a copy there (NAME_TAG.exe), so the build can relink the original while a session is going.
    os.makedirs('build/run', exist_ok=True)
    log = open('build/run/drive_log%s.txt' % sfx, 'wb')
    exe = os.path.join('build/run', os.path.basename(a.exe)[:-4] + sfx + '.exe')
    shutil.copyfile(a.exe, exe)
    if os.path.exists(a.exe[:-4] + '.pdb'):      # (and its symbols: tools/livestate.py finds them
        shutil.copyfile(a.exe[:-4] + '.pdb', exe[:-4] + '.pdb')   # beside the exe after a relink)
    p = subprocess.Popen([os.path.abspath(exe)] + args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log)
    buf = bytearray()
    lock = threading.Lock()
    tx = open('build/run/drive_console%s.txt' % sfx, 'wb')
    win = Window(p.pid)
    control = Control(p, a.timeout, win, log.name)
    subst = dict(kv.split('=', 1) for kv in a.set)

    def reader():
        while True:
            b = p.stdout.read1(4096) if hasattr(p.stdout, 'read1') else p.stdout.read(1)
            if not b:
                break
            with lock:
                buf.extend(b)
            tx.write(b)
            tx.flush()
            sys.stdout.write(b.decode('latin-1'))
            sys.stdout.flush()
    threading.Thread(target=reader, daemon=True).start()
    tlock = threading.Lock()
    fails = []                                   # (TEXT, the console position it counts from)
    skip = threading.Event()
    stop = threading.Event()

    def typ(data):
        with tlock:
            for ch in data:                      # one at a time: the UART has a 3-byte FIFO
                p.stdin.write(ch.encode('latin-1'))
                p.stdin.flush()
                time.sleep(0.02)

    def urgent():
        # FILE.now: steps that act at once (see the docstring)
        now = a.control + '.now'
        open(now, 'a').close()
        with open(now, encoding='utf-8') as f:
            f.seek(0, 2)
            while p.poll() is None:
                line = f.readline()
                if not line:
                    time.sleep(0.2)
                    continue
                cmd, _, arg = line.rstrip('\n').partition(' ')
                if cmd in ('send', 'sendline'):
                    typ(expand(arg) + ('\r' if cmd == 'sendline' else ''))
                elif cmd == 'skip':
                    skip.set()
                elif cmd == 'quit':
                    stop.set()
                    skip.set()
                elif cmd == 'stop':              # end the emulator's input: with -e it stops
                    try: p.stdin.close()         # itself, its reports (-r: registers) and all
                    except OSError: pass
                elif control_step(control, cmd, arg) is None:
                    window_step(win, cmd, arg)
    if a.control:
        threading.Thread(target=urgent, daemon=True).start()

    pos = 0
    ok = True

    if a.control:
        open(a.control, 'a').close()
        ctl_start = os.path.getsize(a.control)  # what's appended from launch on, even during the script

    def steps():
        # the script's steps, then (with --control) every line appended to the control file
        for line in open(a.script, encoding='utf-8'):
            yield line
        if not a.control:
            return
        with open(a.control, encoding='utf-8') as cf:
            cf.seek(ctl_start)
            while p.poll() is None and not stop.is_set():   # (FILE.now "quit" ends it)
                line = cf.readline()
                if not line:
                    time.sleep(0.2)
                    continue
                if line.strip() == 'quit':
                    return
                yield line

    for line in steps():
        if stop.is_set():
            break
        line = line.rstrip('\n')
        for k, v in subst.items():
            line = line.replace('@%s@' % k, v)
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        cmd, _, arg = line.partition(' ')
        if cmd == 'fail':
            with lock:
                if arg:
                    fails.append((expand(arg).encode('latin-1'), len(buf)))
                else:
                    fails.clear()
        elif cmd == 'expect':
            want = expand(arg).encode('latin-1')
            t0 = time.time()
            skip.clear()
            while True:
                with lock:
                    i = buf.find(want, pos)
                    bad = next((f for f, at in fails if buf.find(f, at) >= 0), None)
                if i >= 0:
                    pos = i + len(want)
                    break
                if bad is not None:
                    sys.stdout.write('\n[drive: %r appeared while waiting for %r]\n'
                                     % (bad.decode('latin-1'), arg))
                    ok = False
                    break
                if skip.is_set():                # FILE.now "skip"
                    with lock:
                        pos = len(buf)
                    break
                if p.poll() is not None:         # B2R has ended: if it failed, its log says why
                    said = open(log.name, encoding='utf-8', errors='replace').read().split('\n') if p.returncode else []
                    said = [l.strip()[:300] for l in said if l.strip()][-1:]
                    sys.stdout.write('\n[drive: B2R ended, exit code %d, while waiting for %r]\n' % (p.returncode, arg) + ''.join('[%s]\n' % l for l in said))
                    ok = False
                    break
                if time.time() - t0 > a.timeout and not a.control:
                    sys.stdout.write('\n[drive: timed out waiting for %r]\n' % arg)
                    ok = False
                    break
                if time.time() - t0 > a.timeout:  # control mode: say so, carry on
                    sys.stdout.write('\n[drive: timed out waiting for %r, going on]\n' % arg)
                    with lock:
                        pos = len(buf)
                    break
                time.sleep(0.05)
            if not ok or stop.is_set():
                break
        elif cmd in ('send', 'sendline'):
            typ(expand(arg) + ('\r' if cmd == 'sendline' else ''))
        elif cmd == 'sleep':
            time.sleep(float(arg))
        elif cmd == 'stop':                      # end of input: with -e the emulator stops itself
            try: p.stdin.close()
            except OSError: pass
            try: p.wait(timeout=float(arg) if arg else 60.0)
            except subprocess.TimeoutExpired: pass
            break
        elif cmd == 'mouse':                     # (the window's mouse messages carry the buttons)
            f = arg.split()
            win.mouse(int(f[0]), int(f[1]), f[2] if len(f) > 2 else '')
        elif cmd == 'click':
            x, y = map(int, arg.split()[:2])
            win.mouse(x, y); win.mouse(x, y, 'L'); time.sleep(0.5); win.mouse(x, y)
        elif cmd == 'window':                    # (found at the next step that needs it)
            win.pipe = int(arg); win.hwnd = None
        elif cmd == 'type':
            win.type(expand(arg))
        elif cmd == 'key':
            win.keys(arg.split())
        elif cmd == 'give':
            win.give()
        elif cmd == 'xrestart':
            win.post(0x8000 + 4003, 0, 0)        # gfx/screen.inc WM_SCR_AGAIN
        elif window_step(win, cmd, arg):         # shot, state, capture
            pass
        elif cmd in ('insert', 'eject', 'put', 'get', 'drop', 'out', 'share', 'unshare', 'size'):
            if not control_step(control, cmd, arg) and not a.control:
                ok = False
                break
        elif cmd == 'try' and control_step(control, *(arg.split(' ', 1) + [''])[:2]) is not None:
            pass
        elif cmd == 'stamp':                     # host wall-clock time, for timing guest work
            with open('build/run/drive_stamps%s.txt' % sfx, 'a') as sf:
                sf.write('%.3f %s\n' % (time.time(), arg))
        else:
            sys.stdout.write('\n[drive: unknown step %r]\n' % line)
    time.sleep(1)
    if '-e' in args:                     # -e: the emulator stops at its input's end, through its
        try:                             # exit path (the NVRAM)
            p.stdin.close()
        except OSError:
            pass
        try:
            p.wait(timeout=120)
        except subprocess.TimeoutExpired:
            sys.stdout.write('\n[drive: no exit 120 s after the input ended]\n')
    p.kill()
    p.wait()
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
