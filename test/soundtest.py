"""The Audio/Serial Option's sound on its way to Windows (host/sound.asm), tested without Windows.

    python -I -X utf8 test/soundtest.py [build\\soundtest.dll] [SEED [TEST...]]      (build.ps1 -Test)

The module is loaded as a DLL (test/soundtest.asm), and this program is all that is around it: Windows'
sound with its objects, its real-time work queue and its events; the outputs, each with a clock of its own;
the board, which hands its samples over as its own clock says; and the time, which goes by only as the test
wants it.  Nothing is played.

  - samples at the output's own rate come out as they went in, every one, with nothing between them;
  - another rate: how much of a sine comes out as the sine, how much of what the output can't have is left;
  - one, two and four samples a frame, on outputs with one to eight channels; the volume;
  - two clocks some hundred parts in a million apart, and samples that come late: no gap, and no more in
    waiting than there has to be; a hold-up of a few milliseconds is made up for, a longer one is one gap;
  - an output that goes away, another one picked, none at all for a while, one that is slow to start;
  - the exclusive mode: its formats, the length its hardware wants, an output that somebody else has, and
    that it is let go when the board is quiet;
  - the file; --sound's words; the callers' rounding mode; that everything is given back at the end.
"""
import array
import ctypes
import math
import os
import random
import shutil
import struct
import sys
import tempfile
import threading
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(os.path.dirname(HERE), "build", "soundtest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
rnd = random.Random(SEED)
P, U32, U64, I32 = ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint64, ctypes.c_int32
CB = ctypes.CFUNCTYPE(U64, *[U64] * 7)
k32 = ctypes.WinDLL("kernel32")
k32.FreeLibrary.argtypes = [P]
base = tempfile.mkdtemp(prefix="b2r-soundtest-")
M32 = (1 << 32) - 1
SEC = 10_000_000                                        # the time is in 100 ns
MS = SEC // 1000
GONE, NOTFOUND, IN_USE, UNALIGNED, UNSUPPORTED = 0x88890004, 0x80070490, 0x8889000A, 0x88890019, 0x88890008
SILENT = 2


class Bad(Exception):
    pass


def need(ok, what, *args):
    if not ok:
        raise Bad(what % args if args else what)


def same(got, want, what, *args):
    if got != want:
        raise Bad("%s: %.300r, not %.300r" % (what % args if args else what, got, want))


class Out:
    """an output of the computer's.  alone: the exclusive mode's formats (bits, those that count, 1 the long form),
    its shortest period in 100 ns, the multiple of frames its hardware wants"""

    def __init__(self, rate=48000, ch=2, mask=3, usual=480, shortest=480, buffers=2, ppm=0.0, slow=0, early=False,
                 alone=((24, 24, 1),), alone_min=3 * MS, align=1, taken=False, short_fails=False):
        self.rate, self.ch, self.mask, self.usual, self.shortest, self.buffers = rate, ch, mask, usual, shortest, buffers
        self.ppm, self.slow, self.early, self.alone, self.alone_min, self.align = ppm, slow, early, alone, alone_min, align
        self.taken, self.short_fails, self.gone = taken, short_fails, False
        self.heard = bytearray()                        # everything that came out of it, and in which form
        self.form = None
        self.dry = 0                                    # periods it had nothing for

    def floats(self):
        a = array.array("f")
        a.frombytes(bytes(self.heard))
        return a

    def ints(self):
        n = self.form[0] // 8
        b = bytes(self.heard)
        return [int.from_bytes(b[i:i + n], "little", signed=True) for i in range(0, len(b), n)]


class Client:
    def __init__(self, sim, out):
        self.sim, self.out, self.mode, self.data, self.running, self.event = sim, out, None, bytearray(), False, None
        self.bufn = self.fb = self.next = 0
        self.failed, self.whole = False, 0
        self.scratch = None

    def padding(self):
        return len(self.data) // self.fb


class Sim:
    """Windows and the board"""
    live = None
    count = 0

    def __init__(self, word="auto", out=None, rate=48000, spf=2, opens=1):
        if Sim.live:
            Sim.live.free()
        Sim.live = self
        Sim.count += 1
        self.path = os.path.join(base, "sound%d.dll" % Sim.count)
        shutil.copy(DLL, self.path)
        self.dll = ctypes.CDLL(self.path)
        self.crash, self.t, self.log, self.refs = None, 0, "", {}
        self.keep, self.coms, self.flags, self.memory = [], 0, {}, {}
        self.out, self.clients, self.notify, self.item, self.later = out, [], None, None, None
        self.main = threading.get_ident()
        self.go, self.back, self.waits, self.thread, self.ended = threading.Semaphore(0), threading.Semaphore(0), None, None, False
        self.files, self.at, self.missing = {}, {}, set()
        names = ctypes.string_at(ctypes.addressof(ctypes.c_char.in_dll(self.dll, "g_names")), 2048).split(b"\0\0")[0].split(b"\0")
        table = (P * 64).in_dll(self.dll, "g_calls")
        self.funcs = {}
        for i, n in enumerate(names):
            f = self.wrap(getattr(self, "on_" + n.decode()))
            table[i] = ctypes.cast(f, P).value
            self.funcs[n.decode()] = table[i]
        for n, res, args in (("snd_open", U32, [ctypes.c_char_p]), ("snd_close", None, []), ("snd_format", None, [U32, U32]),
                             ("snd_words", None, [P, U32]), ("snd_running", None, [U32]), ("gain", None, [P]),
                             ("call_mx", U32, [P, P, U64, U32])):
            f = getattr(self.dll, n)
            f.restype, f.argtypes = res, args
        # the board: its rate, its samples, its clock
        self.rate, self.spf, self.tick, self.pos, self.pushed, self.last, self.board_next = rate, spf, SEC // 4000, 0.0, 0, 0, 0
        self.playing, self.hold, self.jitter, self.signal = False, 0, 0, None
        self.word = ctypes.create_string_buffer(word.encode())
        same(self.dll.snd_open(self.word), opens, "snd_open(%r)", word)
        self.ok()
        self.volume(1.0, 1.0)
        self.dll.snd_format(rate, spf)
        self.ok()

    # ── what the module calls ──
    def wrap(self, f):
        def call(*a):
            try:
                return (f(*a) or 0) & ((1 << 64) - 1)
            except Exception as e:                      # (it goes on to the test that is running)
                self.crash = self.crash or e
                return 0x80004005
        c = CB(call)
        self.keep.append(c)
        return c

    def ok(self):
        if self.crash:
            e, self.crash = self.crash, None
            raise e

    def var(self, name, kind=U32):
        return kind.in_dll(self.dll, name).value

    def object(self, name, methods):
        """an object of Windows' with these methods, by their numbers"""
        thunks, funcs = (P * 160).in_dll(self.dll, "g_thunks"), (P * 160).in_dll(self.dll, "g_com")

        def nothing(slot):
            def f(*_):
                raise Bad("%s: method %d is called" % (name, slot))
            return f
        vt = (P * 24)()
        obj = (P * 1)(ctypes.addressof(vt))
        me = ctypes.addressof(obj)
        self.refs[me] = [1, name]

        def release(*_):
            self.refs[me][0] -= 1
            need(self.refs[me][0] >= 0, "%s: released too often", name)
            if self.refs[me][0] == 0 and "gone" in methods:
                methods["gone"]()
            return self.refs[me][0]
        for slot in range(24):
            f = methods.get(slot) or (release if slot == 2 else None)
            if f:
                need(self.coms < 160, "too many objects")
                funcs[self.coms] = ctypes.cast(self.wrap(f), P).value
                vt[slot] = thunks[self.coms]
                self.coms += 1
            else:
                if not hasattr(self, "nothing"):
                    self.nothing = {}
                if slot not in self.nothing:
                    funcs[self.coms] = ctypes.cast(self.wrap(nothing(slot)), P).value
                    self.nothing[slot] = thunks[self.coms]
                    self.coms += 1
                vt[slot] = self.nothing[slot]
        self.keep += [vt, obj]
        return me

    def put(self, at, v, kind=U64):
        kind.from_address(at).value = v

    def on_LoadLibraryExA(self, name, _, flags, *a):
        same(flags & M32, 0x800, "LoadLibraryExA's flags")
        n = ctypes.string_at(name).decode()
        need(n in ("ole32.dll", "rtworkq.dll"), "%s is loaded", n)
        return 0 if n in self.missing else 0x1000

    def on_GetProcAddress(self, _, name, *a):
        return self.funcs[ctypes.string_at(name).decode()]

    def on_CreateThread(self, _, size, fn, arg, *a):
        f = ctypes.CFUNCTYPE(U32, U64)(fn)

        def body():
            self.go.acquire()
            f(arg)
            self.ended, self.waits = True, None
            self.back.release()
        self.thread = threading.Thread(target=body, daemon=True)
        self.thread.start()
        self.waits = (None, 0)
        return 0x2000

    def on_CreateEventA(self, _, manual, state, name, *a):
        same((manual & M32, state & M32), (0, 0), "an event")
        h = 0x3000 + 4 * len(self.flags)
        self.flags[h] = False
        return h

    def on_SetEvent(self, h, *a):
        need(h in self.flags, "SetEvent(%#x)", h)
        self.flags[h] = True
        return 1

    def on_CloseHandle(self, h, *a):
        self.files[h]["open"] = False
        return 1

    def on_WaitForSingleObject(self, h, ms, *a):
        ms &= M32
        if threading.get_ident() != self.main:
            if self.take(h):
                return 0
            if not ms:
                return 0x102
            self.waits = (h, self.t + ms * MS)          # the test goes on until that is over
            self.back.release()
            self.go.acquire()
            return 0 if self.take(h) else 0x102
        end = self.t + ms * MS                          # the test's own thread: the other one runs meanwhile
        while True:
            if h == 0x2000 and self.ended or h != 0x2000 and self.take(h):
                return 0
            if self.t >= end or not self.waits:
                raise Bad("the module's thread is stuck")
            if not self.poll():
                self.t = min(end, self.waits[1])

    def take(self, h):
        need(h in self.flags, "a wait for %#x", h)
        r, self.flags[h] = self.flags[h], False
        return r

    def poll(self):
        """what can go on now goes on: the queue's callback, the module's thread"""
        any_ = False
        while True:
            if self.item and self.flags[self.item[0]] and (self.later is None or self.t >= self.later):
                h, result = self.item
                self.item, self.later, self.flags[h] = None, None, False
                cb = result["callback"]
                vt = U64.from_address(cb).value
                same(ctypes.WINFUNCTYPE(I32, U64, U64)(U64.from_address(vt + 8 * 4).value)(cb, result["at"]), 0, "Invoke")
            elif self.waits and (self.waits[0] is None or self.flags.get(self.waits[0]) or self.t >= self.waits[1]):
                self.go.release()
                self.back.acquire()
            else:
                return any_
            any_ = True

    def on_QueryPerformanceCounter(self, at, *a):
        self.put(at, self.t)
        return 1

    def on_QueryPerformanceFrequency(self, at, *a):
        self.put(at, SEC)
        return 1

    def on_log_str(self, at, *a):
        self.log += ctypes.string_at(at).decode()

    def on_log_dec(self, v, *a):
        self.log += "%d" % (v & M32)

    def on_log_hex32(self, v, *a):
        self.log += "%08x" % (v & M32)

    def on_log_nl(self, *a):
        self.log += "\n"

    def on_log_flush(self, *a):
        pass

    # ole32, rtworkq
    def on_CoInitializeEx(self, _, how, *a):
        need(threading.get_ident() != self.main, "CoInitializeEx on the emulator's thread")
        same(how & M32, 0, "CoInitializeEx")
        self.com = True

    def on_CoTaskMemFree(self, at, *a):
        self.memory.pop(at)

    def on_CoCreateInstance(self, cls, outer, ctx, iid, at, *a):
        need(self.com, "COM isn't started")
        same(ctypes.string_at(cls, 4), struct.pack("<I", 0xbcde0395), "the class")

        def endpoint(_, flow, role, at, *a):
            same((flow & M32, role & M32), (0, 0), "GetDefaultAudioEndpoint")
            if not self.out:
                self.put(at, 0)
                return NOTFOUND
            out = self.out
            self.put(at, self.object("device", {3: lambda _, iid, ctx, params, at, *a: self.client(out, iid, at)}))

        def register(_, cb, *a):
            self.notify = cb

        def unregister(_, cb, *a):
            same(cb, self.notify, "who unregisters")
            self.notify = None
        self.put(at, self.object("enumerator", {4: endpoint, 6: register, 7: unregister}))

    def on_RtwqStartup(self, *a):
        self.queue = 1

    def on_RtwqLockSharedWorkQueue(self, cls, prio, task, queue, *a):
        same(ctypes.wstring_at(cls), "Pro Audio", "the queue's class")
        self.put(task, 0, U32)
        self.put(queue, 0x77, U32)

    def on_RtwqCreateAsyncResult(self, obj, cb, state, at, *a):
        me = self.object("result", {})
        self.at[me] = {"callback": cb, "at": me}
        self.put(at, me)

    def on_RtwqPutWaitingWorkItem(self, h, prio, result, key, *a):
        need(self.item is None, "two items at once")
        need(self.refs[result][0] > 0, "an item with a result that was given back")
        same(h, self.running().event, "the item's event")
        self.item = (h, self.at[result])

    def on_RtwqUnlockWorkQueue(self, q, *a):
        same(q & M32, 0x77, "the queue")

    def on_RtwqShutdown(self, *a):
        self.queue = 0

    # an output's stream
    def running(self):
        need(self.clients, "no stream")
        return self.clients[-1]

    def client(self, out, iid, at):
        same(ctypes.string_at(iid, 4), struct.pack("<I", 0x7ed4ee07), "Activate's IAudioClient3")
        if out.gone:
            return GONE
        c = Client(self, out)
        self.clients.append(c)

        def fmt(at):
            tag, ch, rate, avg, ba, bits, extra = struct.unpack("<HHIIHHH", ctypes.string_at(at, 18))
            valid, mask, sub = bits, 3, tag
            if tag == 0xfffe:
                same(extra, 22, "cbSize")
                valid, mask, sub = struct.unpack("<HII", ctypes.string_at(at + 18, 10))
                same(ctypes.string_at(at + 28, 12), bytes.fromhex("000010008000 00aa00389b71"), "the format's GUID")
            same((ba, avg), (ch * bits // 8, rate * ba), "the format's sizes")
            return dict(ch=ch, rate=rate, bits=bits, valid=valid, long=int(tag == 0xfffe), sub=sub, mask=mask)

        def initialize(_, mode, flags, dur, period, f, guid, *a):
            same((mode & M32, flags & M32, guid), (1, 0x40000, 0), "Initialize")
            same(dur, period, "the exclusive mode's two lengths")
            need(not c.failed and c.mode is None, "Initialize on a client that was used")
            f = fmt(f)
            need((f["bits"], f["valid"], f["long"]) in out.alone and f["rate"] == out.rate, "a format that wasn't asked for")
            need(dur >= out.alone_min, "a period shorter than the output can")
            if out.taken:
                c.failed = True
                return IN_USE
            n = round(dur * out.rate / SEC)
            if n % out.align:
                c.bufn, c.failed = n + -n % out.align, True
                return UNALIGNED
            c.mode, c.bufn, c.fb, c.period = "alone", n, f["ch"] * f["bits"] // 8, n
            out.form = (f["bits"], f["valid"], f["long"])

        def size(_, at, *a):
            need(c.bufn, "GetBufferSize before Initialize")
            self.put(at, c.bufn, U32)

        def pad(_, at, *a):
            same(c.mode, "shared", "GetCurrentPadding's mode")
            if out.gone:
                return GONE
            self.put(at, c.padding(), U32)

        def supported(_, mode, f, close, *a):
            same((mode & M32, close), (1, 0), "IsFormatSupported")
            f = fmt(f)
            same((f["ch"], f["mask"], f["sub"], f["rate"]), (2, 3, 1, out.rate), "the format asked for")
            return 0 if (f["bits"], f["valid"], f["long"]) in out.alone else UNSUPPORTED

        def mix(_, at, *a):
            b = ctypes.create_string_buffer(struct.pack("<HHIIHHHHI", 0xfffe, out.ch, out.rate, out.rate * out.ch * 4, out.ch * 4, 32, 22, 32, out.mask)
                                            + bytes.fromhex("0300000000001000800000aa00389b71"), 40)
            self.memory[ctypes.addressof(b)] = b
            self.put(at, ctypes.addressof(b))

        def device_period(_, usual, least, *a):
            self.put(usual, 10 * MS)
            self.put(least, out.alone_min)

        def start(_, *a):
            need(c.mode and c.event and not c.running, "Start")
            need(c.mode == "shared" or len(c.data) == c.bufn * c.fb, "alone, its first buffer has to be there")
            need(self.item, "nobody waits for the output's event")
            c.running, c.next = True, self.t + out.slow
            if c.mode == "alone" and not out.slow:
                self.flags[c.event] = True

        def stop(_, *a):
            c.running = False

        def reset(_, *a):
            need(not c.running, "Reset while it runs")
            c.data.clear()

        def event(_, h, *a):
            c.event = h

        def service(_, iid, at, *a):
            same(ctypes.string_at(iid, 4), struct.pack("<I", 0xf294acfc), "GetService's IAudioRenderClient")
            self.put(at, self.object("render client", {3: buffer, 4: release}))

        def buffer(_, n, at, *a):
            n &= M32
            if out.gone:
                return GONE
            need(c.whole == 0, "GetBuffer twice")
            if c.mode == "alone":
                need(n == c.bufn and len(c.data) < 2 * c.bufn * c.fb, "alone: a buffer of %d, %d are waiting", n, len(c.data))
            else:
                need(0 < n <= c.bufn - c.padding(), "GetBuffer(%d) with %d of %d in it", n, c.padding(), c.bufn)
            c.scratch = ctypes.create_string_buffer(b"\xa5" * (n * c.fb + 16), n * c.fb + 16)
            c.whole = n
            self.put(at, ctypes.addressof(c.scratch))

        def release(_, n, flags, *a):
            n &= M32
            same(n, c.whole, "ReleaseBuffer")
            c.whole = 0
            raw = c.scratch.raw
            same(raw[n * c.fb:], b"\xa5" * 16, "what is behind the buffer")
            need(flags & M32 in (0, SILENT), "ReleaseBuffer's flags")
            c.data += bytes(n * c.fb) if flags & SILENT else raw[:n * c.fb]

        def engine(_, f, usual, step, least, most, *a):
            f = fmt(f)
            same((f["rate"], f["ch"], f["sub"]), (out.rate, out.ch, 3), "the engine's format")
            for at, v in ((usual, out.usual), (step, 16), (least, out.shortest), (most, out.usual)):
                self.put(at, v, U32)

        def shared(_, flags, period, f, guid, *a):
            same((flags & M32, guid), (0x40000, 0), "InitializeSharedAudioStream")
            period &= M32
            need(period in (out.usual, out.shortest), "a period of %d", period)
            if out.short_fails and period != out.usual:
                return 0x88890028
            fmt(f)
            c.mode, c.period, c.bufn, c.fb, out.form = "shared", period, out.buffers * period, 4 * out.ch, (32, 32, 1)

        def gone():
            need(not c.running, "a stream is given back while it runs")
            self.clients.remove(c)
        self.put(at, self.object("client", {3: initialize, 4: size, 6: pad, 7: supported, 8: mix, 9: device_period, 10: start, 11: stop,
                                            12: reset, 13: event, 14: service, 18: engine, 20: shared, "gone": gone}))

    # files
    def on_CreateFileA(self, name, access, *a):
        h = 0x5000 + 4 * len(self.files)
        self.files[h] = dict(name=ctypes.string_at(name).decode(), data=bytearray(), at=0, open=True)
        return h

    def on_WriteFile(self, h, at, n, wrote, *a):
        f, n = self.files[h], n & M32
        f["data"][f["at"]:f["at"] + n] = ctypes.string_at(at, n)
        f["at"] += n
        self.put(wrote, n, U32)
        return 1

    def on_SetFilePointer(self, h, to, high, how, *a):
        same((high, how & M32), (0, 0), "SetFilePointer")
        self.files[h]["at"] = to & M32
        return to & M32

    # ── the board and the time ──
    def volume(self, left, right):
        self.dll.gain((ctypes.c_float * 2)(left, right))

    def feed(self, frames):
        """the board's samples from now on, over and over: a list of frames"""
        self.signal = (U32 * (len(frames) * self.spf))(*[v & 0xffffff | rnd.getrandbits(8) << 24 for f in frames for v in f])
        self.cycle = len(frames)

    def play(self, on=True):
        self.playing, self.last = on, self.t
        self.dll.snd_running(int(on))
        self.poll()
        self.ok()

    def push(self):
        dt, self.last = self.t - self.last, self.t
        self.pos += dt / SEC * self.rate * (1 + self.var("g_snd_trim", I32) / 2 ** 32)
        n = int(self.pos) - self.pushed
        while n > 0:
            at = self.pushed % self.cycle
            k = min(n, self.cycle - at, 65536 // self.spf)
            self.dll.snd_words(ctypes.addressof(self.signal) + 4 * at * self.spf, k * self.spf)
            self.pushed += k
            n -= k

    def period_over(self, c):
        """the output has played a period: the next one is taken, and its event comes"""
        n = c.period * c.fb
        if c.out.early:
            self.flags[c.event] = True
            self.poll()
        if len(c.data) < n:
            c.out.dry += 1
        c.out.heard += c.data[:n].ljust(n, b"\0")
        del c.data[:n]
        if not c.out.early:
            self.flags[c.event] = True

    def run(self, ms, each=None):
        end = self.t + round(ms * MS)
        while True:
            c = next((c for c in self.clients if c.running), None)
            at = min(end, self.board_next if self.playing else end, c.next if c else end, self.later or end,
                     self.waits[1] if self.waits and self.waits[0] else end)
            self.t = max(self.t, math.ceil(at))
            if self.playing and self.t >= self.board_next:
                if self.t >= self.hold:
                    self.push()
                self.board_next = self.t + self.tick + (rnd.randrange(self.jitter) if self.jitter else 0)
            if c and self.t >= c.next:
                c.next += c.period * SEC / (c.out.rate * (1 + c.out.ppm / 1e6))
                if not c.out.gone:
                    self.period_over(c)
            self.poll()
            self.ok()
            if each:
                each()
            if self.t >= end:
                return

    def pick(self, out):
        """the person picks another output (None: the last one is unplugged)"""
        self.out = out
        vt = U64.from_address(self.notify).value
        f = ctypes.WINFUNCTYPE(I32, U64, U32, U32, P)(U64.from_address(vt + 8 * 6).value)
        for flow, role in ((1, 0), (0, 2), (0, 1), (0, 0)):
            same(f(self.notify, flow, role, None), 0, "OnDefaultDeviceChanged")

    def close(self):
        self.dll.snd_close()
        self.ok()
        left = [n for r, n in self.refs.values() if r]
        same((left, len(self.memory), self.notify, self.item, len(self.clients)), ([], 0, None, None, 0), "what is left at the end")
        if self.thread:
            need(self.ended and not self.queue, "the module's thread and the queue have ended")
        same(ctypes.c_uint32.in_dll(self.dll, "g_crooked").value, 0, "calls with a crooked stack")

    def free(self):
        Sim.live = None
        if self.thread and not self.ended:              # (a test that broke off: its thread waits for ever)
            return
        k32.FreeLibrary(self.dll._handle)


# ── what came out ───────────────────────────────────────────────────────────────────────────────
def noise(n, spf=2):
    """frames of random 24-bit samples, none of them 0"""
    return [tuple(rnd.randrange(1, 1 << 23) * rnd.choice((1, -1)) for _ in range(spf)) for _ in range(n)]


def silent(frames):
    return next((i for i, f in enumerate(frames) if any(f)), len(frames))


def frames_of(values, ch):
    return [tuple(values[i:i + ch]) for i in range(0, len(values), ch)]


def in_order(got, frames, what, scale=1 / 2 ** 23, end=0):
    """got, after silence, is the board's frames one after the other: how many"""
    a = silent(got)
    need(a < len(got), "%s: nothing was heard", what)
    want = [tuple(v * scale for v in f) for f in frames]
    where = {f: i for i, f in enumerate(want)}
    need(got[a] in where, "%s: the first frame isn't the board's: %r", what, got[a])
    i = where[got[a]]
    for k in range(a, len(got) - end):
        if got[k] != want[i % len(want)]:
            raise Bad("%s: frame %d is %r, not %r" % (what, k, got[k], want[i % len(want)]))
        i += 1
    return len(got) - a


def sine(rate, hz, n, level=0.5):
    """whole periods of it, nearly: n frames, the same on both sides"""
    n = round(round(n * hz / rate) * rate / hz)
    k = round(n * hz / rate)
    return [(round(level * 8388607 * math.sin(2 * math.pi * k * i / n)),) * 2 for i in range(n)], k / n * rate


def rest(v, cycles):
    """v's part that is a sine with so many periods a sample: its height; and how high the rest is, in dB of 1"""
    w = 2 * math.pi * cycles
    s, c = [math.sin(w * i) for i in range(len(v))], [math.cos(w * i) for i in range(len(v))]
    a = [[sum(x * y for x, y in zip(p, q)) for q in (s, c)] for p in (s, c)]
    b = [sum(x * y for x, y in zip(p, v)) for p in (s, c)]
    d = a[0][0] * a[1][1] - a[0][1] * a[1][0]
    x, y = (b[0] * a[1][1] - b[1] * a[0][1]) / d, (a[0][0] * b[1] - a[1][0] * b[0]) / d
    r = math.sqrt(sum((q - x * p - y * k) ** 2 for q, p, k in zip(v, s, c)) / len(v))
    return math.hypot(x, y), 20 * math.log10(max(r, 1e-12))


def quality(m):
    return "%d gaps, %d slower, %d dry" % (m.var("runouts"), m.var("slower"), m.dry())


Sim.dry = lambda self: self.out.dry if self.out else 0


# ── the tests ───────────────────────────────────────────────────────────────────────────────────
def t_exact():
    """equal rates: what goes in comes out"""
    for rate, usual, shortest, early in ((48000, 480, 480, False), (48000, 480, 128, False), (44100, 448, 448, False),
                                         (96000, 960, 256, False), (48000, 480, 480, True)):
        what = "%d Hz, %d frames%s" % (rate, shortest, ", told early" if early else "")
        m = Sim("auto", Out(rate=rate, usual=usual, shortest=shortest, early=early, buffers=3 if early else 2), rate=rate)
        need("%d Hz, 2 channels, a period of %d us" % (rate, shortest * 1000000 // rate) in m.log, "%s: the log: %s", what, m.log)
        f = noise(20011)
        m.feed(f)
        m.play()
        m.run(3000)
        same((m.var("runouts"), m.var("slower")), (0, 0), "%s: gaps and slower periods", what)
        need(m.out.dry <= 2 + early, "%s: %d periods without a sound", what, m.out.dry)
        got = frames_of(m.out.floats(), 2)
        n = in_order(got, f, what)
        # in waiting: a period in the output's buffer (told early: two), one in the ring, and the margin
        late = m.pushed - n
        need(late <= shortest * (3 + early) + rate * 3 // 1000, "%s: %d frames in waiting", what, late)
        m.play(False)
        m.run(100)
        got = frames_of(m.out.floats(), 2)
        a = silent(got)
        same(len([1 for x in got[a:] if any(x)]), m.pushed, "%s: all of them, to the last", what)
        m.close()


def t_rates():
    """another rate: a sine is a sine, and what the output can't have isn't heard"""
    for rate, out, hz, least in ((44100, 48000, 997, 90), (44100, 48000, 15000, 80), (48000, 44100, 997, 90), (48000, 44100, 15000, 78),
                                 (8000, 48000, 440, 78), (22050, 48000, 5000, 78), (32000, 44100, 997, 88), (48000, 96000, 10000, 80),
                                 (48000, 192000, 997, 88)):
        m = Sim("auto", Out(rate=out, usual=out // 100, shortest=out // 100), rate=rate)
        f, hz = sine(rate, hz, rate)
        m.feed(f)
        m.play()
        m.run(700)
        v = m.out.floats()[0::2][-out // 5 // 1:]
        a, r = rest(v, hz / out)
        snr = 20 * math.log10(0.5 / math.sqrt(2)) - r
        need(abs(20 * math.log10(a / 0.5)) < 0.2, "%d Hz on %d: a sine of %.0f Hz is %.4f high", rate, out, hz, a)
        need(snr >= least, "%d Hz on %d: a sine of %.0f Hz, the rest %.1f dB below it", rate, out, hz, snr)
        m.close()
    m = Sim("auto", Out(rate=44100, usual=441, shortest=441), rate=48000)    # above half the output's rate
    f, hz = sine(48000, 23700, 48000)
    m.feed(f)
    m.play()
    m.run(500)
    v = m.out.floats()[0::2][-8820:]
    r = 10 * math.log10(max(sum(x * x for x in v) / len(v), 1e-20)) - 20 * math.log10(0.5 / math.sqrt(2))
    need(r < -60, "a tone the output can't have is only %.1f dB lower", -r)
    m.close()


def t_layouts():
    """the board's samples a frame, the output's channels"""
    q = [0x100000, 0x200000, 0x300000, 0x400000]
    s = [v / 2 ** 23 for v in q]
    h = 0.70710678
    for spf, ch, mask, want in ((1, 2, 3, [s[0]] * 2), (2, 2, 3, s[:2]), (4, 2, 3, [s[0] + h * s[2], s[1] + h * s[3]]),
                                (2, 1, 4, [(s[0] + s[1]) / 2]), (4, 1, 4, [sum(s) / 2]),
                                (2, 4, 0x33, s[:2] + [0, 0]), (4, 4, 0x33, s), (4, 6, 0x3f, s[:2] + [0, 0] + s[2:]),
                                (4, 6, 0x60f, s[:2] + [0, 0] + s[2:]), (2, 8, 0x63f, s[:2] + [0] * 6),
                                (4, 8, 0x63f, s[:2] + [0, 0] + s[2:] + [0, 0]), (4, 6, 0xf | 0x600 | 0x100, None)):
        m = Sim("auto", Out(ch=ch, mask=mask), spf=spf)
        need(" %d channels" % ch in m.log, "the log: %s", m.log)
        m.feed([tuple(q[:spf])] * 100)
        m.play()
        m.run(200)
        got = frames_of(m.out.floats(), ch)[-1]
        if want is None:                                # (a mask with fewer bits than channels: only that it holds)
            want = got
        need(max(abs(a - b) for a, b in zip(got, want)) < 1e-6, "%d samples on %d channels (mask %#x): %r, not %r", spf, ch, mask, got, want)
        m.volume(0.5, 0.25)
        m.run(100)
        got = frames_of(m.out.floats(), ch)[-1]
        if ch >= 2:
            need(abs(got[0] - want[0] / 2) < 1e-6 and abs(got[1] - want[1] / 4) < 1e-6, "the volume: %r", got)
        m.close()


def t_clocks():
    """two clocks, and samples that come a little late"""
    for period, ppm, jitter, rate in ((480, 0, 0, 48000), (480, 250, 0, 48000), (480, -250, 0, 44100), (128, 300, 0, 48000),
                                      (480, 100, MS, 48000), (128, -100, MS, 44100), (144, 50, MS // 2, 48000)):
        what = "a period of %d, %+d ppm, up to %.1f ms late" % (period, ppm, jitter / MS)
        m = Sim("auto", Out(shortest=period, ppm=ppm), rate=rate)
        f, hz = sine(rate, 441, rate // 4)
        m.feed(f)
        m.play()
        m.jitter = jitter
        levels, trims = [], []

        def look():
            if m.t > 5 * SEC:
                levels.append((m.var("r_put") - m.var("r_get")) & M32)
                trims.append(m.var("g_snd_trim", I32) / 2 ** 32 * 1e6)
        m.run(20000, look)
        same(m.var("runouts"), 0, "%s: gaps", what)
        need(m.var("slower") <= (12 if jitter else 0), "%s: %d periods were slower", what, m.var("slower"))
        need(m.out.dry <= 2, "%s: dry %d times", what, m.out.dry)
        most = period + 48 * (m.var("margin") / 1000 + 1.5 + 2 * jitter / MS)
        need(sorted(levels)[len(levels) * 99 // 100] <= most, "%s: %d frames wait in the ring, %d at most", what, max(levels), most)
        trim = sum(trims) / len(trims)
        need(abs(trim - ppm) < 30, "%s: the board's clock goes %+.1f ppm", what, trim)
        need(max(trims) - min(trims) < (2500 if not jitter else 12000), "%s: the board's clock goes from %+.0f to %+.0f ppm", what, min(trims), max(trims))
        if not jitter:                                  # the pitch is the output's own: the sine is one to the end
            v = m.out.floats()[0::2][-9600:]
            a, r = rest(v, hz / 48000)
            need(r < -85, "%s: the rest is at %.1f dB", what, r)
        m.close()


def t_holdups():
    """the emulator is held up: a little, and the sound goes on without a gap; for long, and there is one"""
    for period, ms, gaps in ((480, 2, 0), (480, 3, 0), (128, 1.5, 0), (480, 60, 1), (128, 40, 1), (480, 400, 1)):
        what = "a period of %d, held up for %g ms" % (period, ms)
        m = Sim("auto", Out(shortest=period))
        f, hz = sine(48000, 200, 4800)
        m.feed(f)
        m.play()
        m.run(2000 + rnd.randrange(1000) / 100)
        before = len(m.out.heard) // 8
        m.hold = m.t + round(ms * MS)
        m.run(3000)
        same(m.var("runouts"), gaps, "%s: gaps (%d slower)", what, m.var("slower"))
        v = m.out.floats()[0::2]
        step = max(abs(v[i] - v[i - 1]) for i in range(before - 1000, len(v)))
        full = 0.5 * 2 * math.pi * hz / 48000
        if not gaps:
            need(step < full * 1.05, "%s: a jump of %.4f, where the sine has %.4f", what, step, full)
        m.run(3000)
        need((m.var("r_put") - m.var("r_get")) & M32 < period + 48 * 6, "%s: %d frames still wait after 6 s", what,
             (m.var("r_put") - m.var("r_get")) & M32)
        same(m.var("runouts"), gaps, "%s: gaps later on", what)
        m.close()
        need(gaps == 0 or " gaps, " in m.log, "%s: the log says it: %s", what, m.log)


def t_late():
    """the queue's thread comes late to an event: the buffer is kept fuller, and not for ever"""
    m = Sim("auto", Out(shortest=128, buffers=4))
    f = noise(9001)
    m.feed(f)
    m.play()
    m.run(1000)
    same(m.var("level"), 128, "the buffer's level")
    c = m.running()
    m.later = m.t + 6 * MS                              # (more than two periods)
    m.run(200)
    need(m.var("level") > 128, "the buffer's level after a late event: %d", m.var("level"))
    m.run(10000 * 128 / 48 * 2 + 3000)
    same(m.var("level"), 128, "the buffer's level half a minute later")
    m.close()


def t_start():
    """an output that takes its time to start: the silence before the first sound is not waited for later"""
    m = Sim("auto", Out(slow=80 * MS))
    f = [(0, 0)] * 3000 + noise(200000)                 # (62 ms of silence)
    m.feed(f)
    m.play()
    m.run(150)
    need((m.var("r_put") - m.var("r_get")) & M32 < 480 * 2 + 48 * 20, "%d frames wait", (m.var("r_put") - m.var("r_get")) & M32)
    m.run(2500)
    need((m.var("r_put") - m.var("r_get")) & M32 < 480 + 48 * 3, "%d frames still wait", (m.var("r_put") - m.var("r_get")) & M32)
    in_order(frames_of(m.out.floats(), 2), f, "a slow start")
    same(m.var("runouts"), 0, "gaps")
    m.close()


def t_changes():
    """outputs come and go"""
    m = Sim("auto", None)
    need("no output (0x%08x)" % NOTFOUND in m.log, "the log: %s", m.log)
    same(m.var("g_snd_out"), 1, "the run is on the host's time all the same")
    f = noise(30011)
    m.feed(f)
    m.play()
    m.run(1500)
    m.out = a = Out()                                   # (without a word: it is found all the same)
    m.run(4000)
    in_order(frames_of(a.floats(), 2), f, "an output that came later")
    b = Out(rate=44100, usual=441, shortest=441, ch=6, mask=0x3f)
    m.pick(b)
    m.run(1000)
    need(silent(frames_of(b.floats(), 6)) < 4410, "the other output is heard")
    n = len(a.heard)
    m.run(100)
    same(len(a.heard), n, "the first one is quiet")
    b.gone = True                                       # pulled out, and another one is there
    m.pick(c := Out())
    m.run(1000)
    in_order(frames_of(c.floats(), 2), f, "the third output")
    c.gone, m.out = True, None                          # and none, without a word
    m.run(5000)
    same(m.var("d_rate"), 0, "no output")
    m.out = d = Out(short_fails=True, shortest=128)     # one that can't do its own shortest period
    m.run(4000)
    in_order(frames_of(d.floats(), 2), f, "the fourth output")
    same(m.var("d_period"), 480, "its period")
    m.close()


def t_quiet():
    """a stream runs only while there is something to hear"""
    m = Sim("auto", Out())
    m.feed(noise(5000))
    m.run(20000)
    same(len(m.out.heard), 0, "before the board plays")
    m.play()
    m.run(500)
    need(m.running().running, "it plays")
    for _ in range(3):                                  # (IRIX stops the channel between two sounds)
        m.play(False)
        m.run(4000)
        need(m.running().running, "it goes on for a while")
        m.play()
        m.run(200)
    m.play(False)
    m.run(12000)
    need(not m.running().running, "it has stopped")
    m.play()
    m.run(300)
    need(m.running().running and any(m.out.floats()[-960:]), "it plays again")
    m.close()


def t_alone():
    """the exclusive mode"""
    for form in ((24, 24, 1), (32, 24, 1), (32, 32, 1), (16, 16, 1), (16, 16, 0)):
        o = Out(alone=(form,), rate=48000)
        m = Sim("exclusive", o)
        need("48000 Hz, 2 channels, a period of 3000 us, for this program alone" in m.log, "%r: the log: %s", form, m.log)
        same(len(m.clients), 0, "%r: other programs have the output until the board plays", form)
        f = noise(7001)
        m.feed(f)
        m.play()
        m.run(1000)
        got = frames_of(o.ints(), 2)
        same(o.form, form, "the format")
        if form[0] == 16:                               # (rounded)
            a = silent(got)
            w = [tuple(max(-32768, min(32767, round(v / 256))) for v in x) for x in f]
            i = next(i for i in range(len(w)) if w[i:i + 5] == got[a:a + 5])
            need(all(max(abs(p - q) for p, q in zip(got[a + k], w[(i + k) % len(w)])) <= 1 for k in range(len(got) - a)), "%r: rounded", form)
        else:
            in_order(got, f, "%r" % (form,), scale=1 if form[0] == 24 else 256)
        same((m.var("runouts"), m.var("slower"), o.dry), (0, 0, 0), "%r: gaps, slower periods, dry", form)
        need(m.pushed - (len(got) - silent(got)) <= 144 * 3 + 48 * 3, "%r: %d frames in waiting", form, m.pushed - (len(got) - silent(got)))
        m.volume(4.0, 4.0)                              # (too loud: the highest there is, not something else)
        m.feed([(0x7fffff, -0x800000)] * 100)
        m.run(200)
        top = 1 << (form[1] if form[0] != 32 else 24) - 1
        same(o.ints()[-2:], [(top - 1) << (8 if form[0] == 32 else 0), -top << (8 if form[0] == 32 else 0)], "%r: too loud", form)
        m.play(False)
        m.run(5000)
        same(len(m.clients), 0, "%r: the output is let go", form)
        m.volume(1.0, 1.0)
        m.feed(f)
        m.play()
        n = len(o.heard)
        m.run(500)
        need(any(o.heard[n:]), "%r: it plays again", form)
        m.close()
    o = Out(align=128, alone_min=26667)                 # the hardware wants a multiple of 128 frames
    m = Sim("exclusive", o)
    m.feed(f)
    m.play()
    m.run(500)
    same((m.var("d_excl"), m.running().bufn, m.var("d_period")), (1, 128, 128), "128 frames")
    m.close()
    o = Out(align=128)
    m = Sim("exclusive", o)
    m.feed(f)
    m.play()
    m.run(500)
    same((m.var("d_excl"), m.running().bufn, m.var("d_period")), (1, 256, 256), "144 frames, and the hardware wants 256")
    in_order(frames_of(o.ints(), 2), f, "256 frames", scale=1)
    m.close()
    for o, code in ((Out(alone=()), UNSUPPORTED), (Out(taken=True), IN_USE)):    # not to be had: the shared way
        m = Sim("exclusive", o)
        if code == UNSUPPORTED:
            need("(not in the exclusive mode: 0x%08x)" % code in m.log, "the log: %s", m.log)
        m.feed(f)
        m.play()
        m.run(500)
        same((m.var("d_excl"), m.var("d_form"), m.running().mode), (0, 0, "shared"), "the shared way")
        in_order(frames_of(o.floats(), 2), f, "the shared way")
        m.close()


def t_mute():
    for word in ("mute", "exclusive,mute"):
        m = Sim(word, Out())
        m.feed(noise(1000))
        m.play()
        m.run(500)
        need(len(m.out.heard) > 48000 * 0.4 * 6, "%s: the stream runs", word)
        need(not any(m.out.heard), "%s: and nothing is heard", word)
        m.close()


def t_words():
    """--sound's words, and what isn't one"""
    for word, opens in (("none", 1), ("no", 0), ("autos", 0), ("", 0), ("exclusive,", 0), ("mute,exclusive", 0), ("x" * 300 + ".wav", 0), ("a.wav", 1)):
        m = Sim(word, Out(), opens=opens)
        same(len(m.log), 0, "%r: the log", word)
        m.feed(noise(100))
        m.play()
        m.run(20)
        m.close()
        same(len(m.files), int(word == "a.wav"), "%r: files", word)


def t_file():
    """the samples as they are, a file for each format"""
    for name, second in (("a.wav", "a-2.wav"), (r"c:\some.dir\sound", r"c:\some.dir\sound-2"), ("b.c.wav", "b.c-2.wav")):
        m = Sim(name, None)
        same(m.var("g_snd_out"), 0, "a file needs no time of the host's")
        m.volume(0.1, 0.1)
        f, g = noise(5000), noise(700, 4)
        m.feed(f)
        m.play()
        m.run(1500)
        n = m.pushed
        m.dll.snd_format(8000, 4)
        m.dll.snd_words((U32 * 2800)(*[v & M32 for x in g for v in x]), 2800)
        m.close()
        files = list(m.files.values())
        same([(x["name"], x["open"]) for x in files], [(name, False), (second, False)], "the files")
        for x, frames, count, rate in ((files[0], f, n, 48000), (files[1], g, 700, 8000)):
            d, ch = bytes(x["data"]), len(frames[0])
            same(struct.unpack("<4sI4s4sIHHIIHH4sI", d[:44]), (b"RIFF", 36 + count * ch * 3, b"WAVE", b"fmt ", 16, 1, ch, rate, rate * ch * 3, ch * 3, 24,
                                                                b"data", count * ch * 3), "%s's header" % x["name"])
            want = b"".join((v & 0xffffff).to_bytes(3, "little") for i in range(count) for v in frames[i % len(frames)])
            need(d[44:] == want, "%s's samples", x["name"])


def t_callers():
    """a CPU's thread calls with its guest's rounding and flags: they are kept, and don't count"""
    heard = []
    for mx in (0x1f80, 0x7f80, 0x3fa0, 0x5fbf):
        m = Sim("auto", Out(), rate=44100)
        w = (U32 * 8820)(*[round(4e6 * math.sin(i // 2 / 7)) & M32 for i in range(8820)])
        m.hold = 1 << 60                                # (the test itself hands the samples over)
        m.play()
        words = ctypes.cast(m.dll.snd_words, P).value
        for i in range(5):
            same(m.dll.call_mx(words, ctypes.addressof(w) + 4 * 882 * i, 882, mx), mx, "MXCSR %#x after the call", mx)
        ring = m.var("r_put")
        need(ring > 2300, "%d frames in the ring", ring)
        m.run(100)
        heard.append(bytes(m.out.heard))
        m.play(False)
        m.close()
    need(all(h == heard[0] for h in heard), "the same whatever the caller's rounding")


def t_missing():
    """a Windows without one of the DLLs, or without a function in one"""
    for dll, func in (("ole32.dll", None), ("rtworkq.dll", None), (None, "CoTaskMemFree"), (None, "RtwqShutdown")):
        class Bare(Sim):
            def on_LoadLibraryExA(self, name, *a):
                return 0 if ctypes.string_at(name).decode() == dll else super().on_LoadLibraryExA(name, *a)

            def on_GetProcAddress(self, h, name, *a):
                return 0 if ctypes.string_at(name).decode() == func else super().on_GetProcAddress(h, name, *a)
        m = Bare("auto", Out())
        need("no way to Windows' outputs" in m.log, "the log: %s", m.log)
        m.feed(noise(100))
        m.play()
        m.run(100)
        m.close()


TESTS = [("equal rates", t_exact), ("other rates", t_rates), ("channels and the volume", t_layouts), ("two clocks", t_clocks),
         ("hold-ups", t_holdups), ("a late thread", t_late), ("a slow start", t_start), ("outputs come and go", t_changes), ("quiet", t_quiet),
         ("the exclusive mode", t_alone), ("mute", t_mute), ("--sound's words", t_words), ("the file", t_file), ("the callers' rounding", t_callers),
         ("no work queue", t_missing)]


def main():
    good = 0
    tests = [t for t in TESTS if not sys.argv[3:] or any(w in t[0] for w in sys.argv[3:])]
    for name, test in tests:
        rnd.seed("%d %s" % (SEED, name))
        try:
            test()
            print("ok   %s" % name, flush=True)
            good += 1
        except Bad as e:
            line = [f.lineno for f in traceback.extract_tb(e.__traceback__) if f.name.startswith("t_")]
            print("BAD  %s: %s (line %s)" % (name, e, line[0] if line else "?"), flush=True)
    if Sim.live:
        Sim.live.free()
    shutil.rmtree(base, ignore_errors=True)
    print("soundtest: %s" % ("good" if good == len(tests) else "%d of %d" % (good, len(tests))), flush=True)
    os._exit(good != len(tests))                        # (a broken test's thread still waits)


main()
