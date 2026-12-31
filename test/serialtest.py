"""What the Audio/Serial Option's ports lead to on the computer (host/serial.asm), without a serial port.

    python -I -X utf8 test/serialtest.py [build\\serialtest.dll] [SEED [TEST...]]      (build.ps1 -Test)

The module is loaded as a DLL (test/serialtest.asm).  This program is the board, which asks each port
once a millisecond, and Windows: a COM port that it plays itself (no port of the computer's is opened),
and pipes, which are Windows' real ones, with this program at their other end too.

  - --aso-port's words, good and bad ones, and what is opened for them;
  - a COM port: its rate and its form as the guest's termio has them, its lines both ways, a break both
    ways, characters with errors, sends that take their time, and one that fails;
  - a pipe: characters both ways, whole; nothing read while the guest holds RTS off; a program that goes
    and another one that comes; what is sent to nobody is gone, and holds nothing up.
"""
import ctypes
import os
import random
import struct
import sys
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(os.path.dirname(HERE), "build", "serialtest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
rnd = random.Random(SEED)
P, U16, U32, U64 = ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint32, ctypes.c_uint64
CB = ctypes.CFUNCTYPE(U64, *[U64] * 8)
M32, M64 = (1 << 32) - 1, (1 << 64) - 1
RTS, CTS, BRK, ERR, DTR, CD = 0x80, 0x40, 0x20, 0x10, 4, 1
PENDING = 997
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
k32.CreateFileW.restype = k32.CreateNamedPipeA.restype = P
k32.CreateFileW.argtypes = [ctypes.c_wchar_p, U32, U32, P, U32, U32, P]
k32.CreateNamedPipeA.argtypes = [P, U32, U32, U32, U32, U32, U32, P]
for name in ("ConnectNamedPipe", "ReadFile", "WriteFile"):
    getattr(k32, name).argtypes = [P, P] if name == "ConnectNamedPipe" else [P, P, U32, P, P]
for name in ("DisconnectNamedPipe", "CloseHandle"):
    getattr(k32, name).argtypes = [P]
k32.PeekNamedPipe.argtypes = [P, P, U32, P, P, P]
k32.FreeLibrary.argtypes = [P]


class Bad(Exception):
    pass


def need(ok, what, *args):
    if not ok:
        raise Bad(what % args if args else what)


def same(got, want, what, *args):
    if got != want:
        raise Bad("%s: %.300r, not %.300r" % (what % args if args else what, got, want))


class Com:
    """a serial port of a made-up computer's"""

    def __init__(self):
        self.said, self.lines, self.dcb, self.sent = [], 0, None, bytearray()
        self.come = []                                          # (character, its errors) or "break"
        self.on = {}                                            # what the guest has on: SETRTS and so on
        self.busy, self.slow, self.fails = None, 0, False       # a send that isn't done: (OVERLAPPED, how many)


class Sim:
    live = None

    def __init__(self):
        if Sim.live:
            Sim.live.free()
        Sim.live = self
        self.dll = ctypes.CDLL(DLL)
        self.coms, self.opened, self.err, self.crash, self.ms, self.real = {}, [], 0, None, 0, []
        names = ctypes.string_at(ctypes.addressof(ctypes.c_char.in_dll(self.dll, "g_names")), 4096).split(b"\0\0")[0].split(b"\0")
        table = (P * 64).in_dll(self.dll, "g_calls")
        self.funcs = []
        for i, n in enumerate(names):
            self.funcs.append(CB(self.catch(n.decode())))
            table[i] = ctypes.cast(self.funcs[-1], P).value
        self.plug = (U32 * 6).in_dll(self.dll, "asoser_plug")
        for name, args in (("ser_open", [ctypes.c_char_p]), ("ser_read", [U32, P, U32]), ("ser_room", [U32]), ("ser_put", [U32, U32]),
                           ("ser_kick", [U32]), ("ser_set", [U32, U32, U32]), ("ser_lines", [U32, U32]), ("ser_state", [U32])):
            getattr(self.dll, name).argtypes = args

    def free(self):
        Sim.live = None
        for h in self.real:
            k32.CloseHandle(h)
        self.funcs = []
        k32.FreeLibrary(self.dll._handle)

    def catch(self, name):
        def call(*a):
            try:
                return (getattr(self, "on_" + name)(*a) or 0) & M64
            except Exception as e:
                self.crash = self.crash or e
                return 0
        return call

    def ok(self):
        if self.crash:
            e, self.crash = self.crash, None
            raise e
        need(not U32.in_dll(self.dll, "g_crooked").value, "a call with a crooked stack")

    # the board
    def open(self, words):
        r = self.dll.ser_open(words.encode())
        self.ok()
        return r

    def read(self, port, n=20):
        b = (U16 * 24)(*[0x5a5a] * 24)
        r = self.dll.ser_read(port, b, n)
        self.ok()
        need(r <= min(n, 20) and list(b[r:]) == [0x5a5a] * (24 - r), "%d characters where %d were asked for", r, n)
        return list(b[:r])

    def put(self, port, text):
        """as the board: no more than there is room for; how many"""
        n = min(self.dll.ser_room(port), len(text))
        for c in text[:n]:
            self.dll.ser_put(port, c)
        self.dll.ser_kick(port)
        self.ok()
        return n

    # Windows' COM ports
    def on_CreateFileA(self, name, access, share, sec, how, flags, templ, _):
        name = ctypes.string_at(name)
        self.opened.append(name)
        same((access & M32, share & M32, how & M32, flags & M32, sec, templ), (0xc0000000, 0, 3, 0x40000000, 0, 0), "CreateFile")
        if name in (rb"\\.\COM7", rb"\\.\COM12", rb"\\.\NUL"):
            h = 0x1000 + 8 * len(self.coms)
            self.coms[h] = Com()
            self.coms[h].name = name
            return h
        self.err = 2
        return M64

    def on_SetupComm(self, h, i, o, *_):
        return 1

    def on_SetCommTimeouts(self, h, at, *_):
        same(struct.unpack("<5I", ctypes.string_at(at, 20)), (M32, 0, 0, 0, 0), "the time-outs")
        return self.coms[h].name != rb"\\.\NUL"

    def on_CreateEventA(self, sec, manual, state, name, *_):
        same((sec, manual & M32, state & M32, name), (0, 1, 0, 0), "CreateEvent")
        return 0x77

    def on_CloseHandle(self, h, *_):
        self.closed = h
        return 1

    def on_GetLastError(self, *_):
        return self.err

    def on_SetCommState(self, h, at, *_):
        d = ctypes.string_at(at, 28)
        self.coms[h].dcb = struct.unpack("<III", d[:12]) + struct.unpack("<BBB", d[18:21])
        return 1

    def on_EscapeCommFunction(self, h, what, *_):
        self.coms[h].said.append(what & M32)
        return 1

    def on_GetCommModemStatus(self, h, at, *_):
        U32.from_address(at).value = self.coms[h].lines
        return 1

    def on_ClearCommError(self, h, errors, stat, *_):
        c = self.coms[h]
        n, e = 0, 0
        while n < len(c.come) and c.come[n] != "break" and not c.come[n][1]:
            n += 1
        if c.come and c.come[0] == "break":
            c.come.pop(0)
            n, e = 0, 0x10
        elif n < len(c.come) and n == 0:                        # an error counts when its character is the next one
            e, n = c.come[0][1], 1
        U32.from_address(errors).value = e
        ctypes.memmove(stat, struct.pack("<3I", 0, n, 0), 12)
        return 1

    def on_ReadFile(self, h, at, n, got, ov, *_):
        n &= M32
        if h not in self.coms:
            r = k32.ReadFile(h, at, n, got, None)
            self.err = ctypes.get_last_error()
            return r
        c = self.coms[h]
        need(ov and U64.from_address(ov + 24).value == 0x77 and n <= len(c.come), "a read of %d, %d there", n, len(c.come))
        for i in range(n):
            ctypes.c_uint8.from_address(at + i).value = c.come.pop(0)[0]
        self.late = n
        if rnd.randrange(2):                                    # done at once, or a moment later: GetOverlappedResult
            U32.from_address(got).value = n
            return 1
        self.err = PENDING
        return 0

    def on_GetOverlappedResult(self, h, ov, got, wait, *_):
        U32.from_address(got).value = self.late
        return 1

    def on_WriteFile(self, h, at, n, done, ov, *_):
        n &= M32
        if h not in self.coms:
            r = k32.WriteFile(h, at, n, done, None)
            self.err = ctypes.get_last_error()
            return r
        c = self.coms[h]
        need(c.busy is None and ov, "a second send before the first is done")
        if c.fails:
            self.err = 22
            return 0
        c.sent += ctypes.string_at(at, n)
        if not c.slow:
            U64.from_address(ov).value, U64.from_address(ov + 8).value = 0, n
            return 1
        U64.from_address(ov).value = 0x103
        c.busy = ov, n
        self.err = PENDING
        return 0

    def done(self, c):
        ov, n = c.busy
        U64.from_address(ov + 8).value = n
        U64.from_address(ov).value = 0
        c.busy = None

    # its pipes: the real ones
    def on_CreateNamedPipeA(self, name, how, mode, n, o, i, t, sec):
        same((how & M32, mode & M32, n & M32, sec), (3, 9, 1, 0), "CreateNamedPipe")
        h = k32.CreateNamedPipeA(name, how & M32, mode & M32, n & M32, o & M32, i & M32, t & M32, None)
        self.err = ctypes.get_last_error()
        if h != M64:
            self.real.append(h)
        return h

    def on_ConnectNamedPipe(self, h, ov, *_):
        r = k32.ConnectNamedPipe(h, None)
        self.err = ctypes.get_last_error()
        return r

    def on_DisconnectNamedPipe(self, h, *_):
        return k32.DisconnectNamedPipe(h)


class Client:
    """a program that has the pipe open"""

    def __init__(self, name):
        self.h = k32.CreateFileW("\\\\.\\pipe\\" + name, 0xc0000000, 0, None, 3, 0, None)
        need(self.h not in (None, M64), "no pipe: %d", ctypes.get_last_error())

    def write(self, text):
        n = U32()
        need(k32.WriteFile(self.h, text, len(text), ctypes.byref(n), None), "a write to the pipe: %d", ctypes.get_last_error())
        return n.value

    def read(self):
        n = U32()
        need(k32.PeekNamedPipe(self.h, None, 0, None, ctypes.byref(n), None), "the pipe is gone: %d", ctypes.get_last_error())
        if not n.value:
            return b""
        b = ctypes.create_string_buffer(n.value)
        k32.ReadFile(self.h, b, n.value, ctypes.byref(n), None)
        return b.raw[:n.value]

    def close(self):
        k32.CloseHandle(self.h)


def t_words():
    s = Sim()
    for words, plug, name in (("72,loop", 1, None), ("77,loop", 1, None), ("73,COM7", 2, rb"\\.\COM7"), ("74,COM12", 2, rb"\\.\COM12")):
        s.opened.clear()
        same((s.open(words), s.plug[int(words[:2]) - 72], s.opened), (1, plug, [name] if name else []), words)
    before = list(s.plug)
    for words in ("", "72", "72,", "71,loop", "78,loop", "7,loop", "loop", ",loop", "72;loop", "4294967368,loop,", "72,COM9", "72,loopy", "72,pipe", "72,pipe:",
                  "72,NUL", "72," + "x" * 200, "72,pipe:" + "x" * 200):
        same(s.open(words), 0, "%.40s", words)
        same(list(s.plug), before, "%.40s: where the ports lead", words)
    same(s.closed, 0x1010, "NUL is closed again")


def t_com():
    s = Sim()
    same(s.open("75,COM7"), 1, "it opens")
    c, port = s.coms[0x1000], 3
    CS, PAR, ODD, TWO, HAND = 0x30, 0x100, 0x200, 0x40, 0x200000
    for lines in (0, RTS | DTR, DTR, RTS):
        s.dll.ser_lines(port, lines)
        for baud in (300, 9600, 38400, 115200):
            for cflag in (CS, 0x20 | PAR, 0x20 | PAR | ODD, 0x10 | TWO, CS | HAND, 0):
                s.dll.ser_set(port, baud, cflag)
                flags = 1 | (2 if cflag & PAR else 0) | (4 if cflag & HAND else 0) | (0x10 if lines & DTR else 0) | (0x1000 if lines & RTS else 0)
                same(c.dcb, (28, baud, flags, 5 + (cflag >> 4 & 3), 0 if not cflag & PAR else 1 if cflag & ODD else 2, 2 if cflag & TWO else 0), "the DCB")
        dcb, c.dcb = c.dcb, None
        s.dll.ser_set(port, 0, CS)
        same(c.dcb, None, "0 baud")
    s.dll.ser_lines(port, 0)
    c.said.clear()
    FUNCTION = {3: (RTS, 1), 4: (RTS, 0), 5: (DTR, 1), 6: (DTR, 0), 8: (BRK, 1), 9: (BRK, 0)}
    breaks, was = [], 0
    for lines in [RTS | DTR, RTS | DTR | BRK, RTS | DTR, DTR, 0, 0, BRK, 0] + [rnd.choice((0, RTS)) | rnd.choice((0, DTR)) | rnd.choice((0, BRK)) for _ in range(100)]:
        s.dll.ser_lines(port, lines)
        s.ok()
        if (was ^ lines) & BRK:
            breaks.append(8 if lines & BRK else 9)
        was, on = lines, {}
        for w in c.said:                                        # (what the port has on after all that was said)
            on.update([FUNCTION[w]])
        same(sum(bit for bit, v in on.items() if v), lines, "the lines")
    same([w for w in c.said if w > 7], breaks, "breaks: each begun and ended once")
    for bits, lines in ((0, 0), (0x10, CTS), (0x80, CD), (0xf0, CTS | CD), (0x60, 0)):
        c.lines = bits
        same(s.dll.ser_state(port), lines, "its lines")
    # what comes: with errors and breaks
    want = []
    for _ in range(3000):
        k = rnd.random()
        if k < 0.01:
            c.come.append("break")
            want.append(BRK << 8)
        else:
            ch, e = rnd.randrange(256), rnd.choice((4, 8)) if k < 0.03 else 0
            c.come.append((ch, e))
            want.append(ch | (ERR << 8 if e else 0))
    got, rounds = [], 0
    while c.come:
        got += s.read(port, rnd.randrange(1, 25))
        rounds += 1
        need(rounds < 4000, "it doesn't get on")
    same(got, want, "what comes in")
    same(s.read(port), [], "nothing more")
    # what goes out: the sends take 0 to 9 looks
    text, at, sent = rnd.randbytes(30000), 0, 0
    for i in range(20000):
        if at < len(text):
            at += s.put(port, text[at:at + rnd.randrange(400)])
        else:
            s.dll.ser_kick(port)
        if c.busy and not rnd.randrange(10):
            s.done(c)
        c.slow = rnd.randrange(2)
        if len(c.sent) == len(text) and not c.busy:
            break
    same(bytes(c.sent), text, "what goes out")
    s.dll.ser_kick(port)
    same(s.dll.ser_room(port), 4095, "all of its room again")
    c.slow, c.busy = 1, None                                    # one that never ends: the room runs out, nothing is lost
    c.sent.clear()
    n = 0
    for _ in range(50):
        n += s.put(port, text[n:n + 300])
    same((n, s.dll.ser_room(port)), (4095, 0), "the room")
    for _ in range(20):
        if c.busy:
            s.done(c)
        s.dll.ser_kick(port)
    same(bytes(c.sent), text[:4095], "it goes on")
    s.done(c) if c.busy else None
    c.slow, c.fails = 0, True
    s.dll.ser_kick(port)
    s.put(port, b"gone")
    c.fails = False
    s.put(port, b"here")
    s.dll.ser_kick(port)                                        # (it is counted at the next look)
    same((bytes(c.sent[4095:]), s.dll.ser_room(port)), (b"here", 4095), "after one that failed")
    s.ok()


def t_pipe():
    s = Sim()
    name = "b2r-serialtest-%d" % os.getpid()
    same(s.open("72,pipe:" + name), 1, "it opens")
    s.dll.ser_lines(0, RTS | DTR)

    def look(n=40):
        for _ in range(n):
            r = s.dll.ser_state(0)
            s.ok()
        return r
    same(look(), 0, "nobody there")
    same((s.put(0, b"to nobody"), s.dll.ser_room(0), s.read(0)), (9, 4095, []), "what is sent to nobody")
    for round in range(3):
        c = Client(name)
        same(look(), CTS | CD, "a program there, round %d", round)
        same(c.read(), b"", "what was sent before")
        text, back = rnd.randbytes(9000), rnd.randbytes(9000)
        got, seen, at, there = [], bytearray(), 0, 0
        for i in range(20000):
            if there < len(back) and there - len(got) < 3000:
                there += c.write(back[there:there + rnd.randrange(1, 300)])
            got += s.read(0, rnd.randrange(1, 21))
            at += s.put(0, text[at:at + rnd.randrange(30)])
            if not rnd.randrange(5):
                seen += c.read()
            if len(got) == len(back) and len(seen) == len(text):
                break
        same((bytes(got), bytes(seen)), (back, text), "both ways, round %d" % round)
        # a program that doesn't read: the pipe is full, then the port's own room; all of it comes when it reads
        text, at = rnd.randbytes(20000), 0
        for _ in range(100):
            at += s.put(0, text[at:at + 300])
        need(4095 < at < 16000, "%d taken with nobody reading", at)
        same(s.put(0, text[at:at + 5]), 0, "no more room")
        seen.clear()
        for _ in range(200):
            seen += c.read()
            s.dll.ser_kick(0)
        same(bytes(seen), text[:at], "then it reads")
        # RTS off: what the program writes waits
        s.dll.ser_lines(0, DTR)
        c.write(b"waits")
        same([s.read(0) for _ in range(20)], [[]] * 20, "with RTS off")
        s.dll.ser_lines(0, RTS | DTR)
        same(bytes(s.read(0)), b"waits", "with RTS on")
        c.write(b"its last words")
        c.close()
        got = []
        for _ in range(20):
            got += s.read(0, 5)
        same(bytes(got), b"its last words", "a program that has gone")
        same(look(), 0, "its carrier")
        same((s.put(0, b"to nobody"), s.dll.ser_room(0)), (9, 4095), "what is sent to nobody then")
    s.ok()


TESTS = [("--aso-port's words", t_words), ("a COM port", t_com), ("a pipe", t_pipe)]


def main():
    good = 0
    tests = [t for t in TESTS if not sys.argv[3:] or any(w in t[0] for w in sys.argv[3:])]
    for name, test in tests:
        rnd.seed("%d %s" % (SEED, name))
        try:
            test()
            print("ok   %s" % name)
            good += 1
        except Bad as e:
            line = [f.lineno for f in traceback.extract_tb(e.__traceback__) if f.name.startswith("t_")]
            print("BAD  %s: %s (line %s)" % (name, e, line[0] if line else "?"))
    if Sim.live:
        Sim.live.free()
    print("serialtest: %s" % ("good" if good == len(tests) else "%d of %d" % (good, len(tests))))
    return good != len(tests)


sys.exit(main())
