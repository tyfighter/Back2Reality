"""The machine's Ethernet on the computer's network (host/net.asm), without a network.

    python -I -X utf8 test/nettest.py [build\\nettest.dll] [SEED [TEST...]]      (build.ps1 -Test)

The module is loaded as a DLL (test/nettest.asm).  This program is the board, which takes and gives
frames, and it is the computer: its adapters, its clocks, and Npcap, whose handles it plays itself (no
adapter is opened, no frame sent).  The module's two threads are threads of this program's.  Each runs
only when it is told to, up to the next call in which it would wait, so a test is the same every time.

  - --ether's words, what Npcap is asked for, and what is said when that fails;
  - frames from the wire: padding, FCS, checksums, large sends cut into segments, a full ring;
  - frames to the wire, and the filter that follows the guest's address;
  - an adapter that goes away and comes back, one that isn't there yet, and a computer that sleeps.
"""
import ctypes
import os
import random
import struct
import sys
import threading
import traceback
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(os.path.dirname(HERE), "build", "nettest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
rnd = random.Random(SEED)
P, U32, U64 = ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint64
CB = ctypes.CFUNCTYPE(U64, *[U64] * 8)
M32, M64 = (1 << 32) - 1, (1 << 64) - 1
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
k32.FreeLibrary.argtypes = [P]
GUEST = bytes.fromhex("080069150001")
PCAP = ("pcap_create pcap_set_snaplen pcap_set_promisc pcap_set_timeout pcap_set_immediate_mode pcap_set_buffer_size pcap_activate pcap_geterr "
        "pcap_setfilter pcap_freecode pcap_sendpacket pcap_next_ex pcap_lib_version pcap_close pcap_compile GetAdaptersAddresses").split()
AWAY = 2000                                                     # (host/net.asm's: ms between two tries)


class Bad(Exception):
    pass


def need(ok, what, *args):
    if not ok:
        raise Bad(what % args if args else what)


def same(got, want, what, *args):
    if got != want:
        raise Bad("%s: %.300r, not %.300r" % (what % args if args else what, got, want))


class Adapter:
    def __init__(self, name, desc, guid, kind=6, up=1, gateway=1):
        self.name, self.desc, self.guid, self.kind, self.up, self.gateway = name, desc, guid, kind, up, gateway

    @property
    def device(self):
        return "\\Device\\NPF_" + self.guid


WIRED = Adapter("Ethernet", "A Wired Adapter", "{11111111-2222-3333-4444-555555555555}")
WIRED2 = Adapter("Ethernet 2", "Another Wired Adapter", "{66666666-2222-3333-4444-555555555555}")
SWITCH = Adapter("vEthernet (x)", "A Switch of Software", "{77777777-2222-3333-4444-555555555555}", gateway=0)
UNPLUGGED = Adapter("Ethernet 3", "A Wired Adapter without its Cable", "{88888888-2222-3333-4444-555555555555}", up=2)
WIFI = Adapter("Wi-Fi", "A Wireless Adapter", "{99999999-2222-3333-4444-555555555555}", kind=71)


class Handle:
    """one of Npcap's: what was asked of it, and whether its adapter is still there"""

    def __init__(self, device):
        self.device, self.asked, self.active, self.filter, self.closed, self.dead, self.err = device, {}, False, None, False, None, b""


class Thread:
    """one of the module's: it runs when it is told to, up to where it waits"""

    def __init__(self, sim, start, arg):
        self.sim, self.start, self.arg = sim, start, arg
        self.go, self.there, self.at, self.ended = threading.Semaphore(0), threading.Semaphore(0), None, False
        threading.Thread(target=self.run, daemon=True).start()
        self.there.acquire()

    def run(self):
        self.sim.here.thread = self
        self.wait(("start",))
        ctypes.CFUNCTYPE(U32, P)(self.start)(self.arg)
        self.ended, self.at = True, ("ended",)
        self.there.release()

    def wait(self, at):
        """(on the thread) it waits here, until the test lets it go on"""
        self.at = at
        self.there.release()
        self.go.acquire()

    def step(self):
        need(not self.ended, "a thread has ended")
        self.go.release()
        need(self.there.acquire(timeout=10), "a thread that doesn't wait anywhere (last: %r)", self.at)
        self.sim.ok()
        return self.at


class Sim:
    live = None

    def __init__(self, adapters=(SWITCH, UNPLUGGED, WIRED), npcap=True):
        if Sim.live:
            Sim.live.free()
        Sim.live = self
        self.dll = ctypes.CDLL(DLL)
        self.here = threading.local()
        self.adapters, self.npcap, self.lacks, self.refuses, self.warns, self.no_filter, self.fails = list(adapters), npcap, (), None, None, False, None
        self.handles, self.opened, self.crash, self.log, self.threads, self.mem = {}, [], None, "", [], {}
        self.kicked, self.ms, self.asleep, self.keep, self.sent, self.looked, self.come = False, 1000000, 0, [], [], 0, []
        names = ctypes.string_at(ctypes.addressof(ctypes.c_char.in_dll(self.dll, "g_names")), 4096).split(b"\0\0")[0].split(b"\0")
        table = (P * 80).in_dll(self.dll, "g_calls")
        self.funcs = []
        for i, n in enumerate(names):
            self.funcs.append(CB(self.catch(n.decode())))
            table[i] = ctypes.cast(self.funcs[-1], P).value
        thunks = (U64 * len(PCAP)).in_dll(self.dll, "g_pcap")
        self.addr = {n: thunks[i] for i, n in enumerate(PCAP)}
        for name, args in (("net_open", [ctypes.c_char_p, P]), ("net_filter", [P, U32]), ("net_tx", [P, U32]), ("net_tx_room", []),
                           ("net_tx_kick", []), ("net_rx_pop", []), ("net_rx_peek", []), ("net_report", []), ("net_crc", [P, U32])):
            getattr(self.dll, name).argtypes = args
        self.dll.net_rx_peek.restype = P
        self.dll.net_crc.restype = U32

    def free(self):
        Sim.live = None                                         # (its threads stay where they wait, for good)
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

    # ── the board ──
    def open(self, name="Ethernet"):
        self.word = name.encode("mbcs")                         # (the module keeps its address: it is the command line's)
        r = self.dll.net_open(self.word, ctypes.create_string_buffer(GUEST))
        self.ok()
        if not r:
            same(len(self.threads), 2, "its threads")
            self.rx, self.tx = self.threads
            self.rx.step(), self.tx.step()
        return r

    def frames(self):
        """what came from the wire since"""
        got = []
        while True:
            p = self.dll.net_rx_peek()
            self.ok()
            if not p:
                return got
            n = U32.from_address(p).value
            need(64 <= n <= 1518, "a frame of %d bytes", n)
            f = ctypes.string_at(p + 8, n)
            same(f[-4:], struct.pack("<I", zlib.crc32(f[:-4])), "its FCS")
            got.append(f[:-4])
            self.dll.net_rx_pop()

    def wire(self, *frames):
        """these arrive, one a read"""
        for f in frames:
            same(self.rx.at[0], "read", "the receive thread")
            self.come = [f]
            self.rx.step()

    def quiet(self):
        """a read that ends without a frame"""
        same(self.rx.at[0], "read", "the receive thread")
        self.ms += 100
        return self.rx.step()

    def send(self, *frames):
        for f in frames:
            need(self.dll.net_tx_room(), "no room")
            self.dll.net_tx(ctypes.create_string_buffer(bytes(f), len(f)), len(f))
        self.dll.net_tx_kick()
        self.ok()

    def said(self):
        """the log since the last time"""
        t, self.log = self.log, ""
        return t

    # ── Windows ──
    def on_GetSystemDirectoryA(self, to, room, *_):
        ctypes.memmove(to, b"C:\\WINDOWS\\system32\0", 20)
        return 19

    def on_LoadLibraryExA(self, name, zero, flags, *_):
        same((ctypes.string_at(name), zero, flags & M32), (b"C:\\WINDOWS\\system32\\Npcap\\wpcap.dll", 0, 8), "LoadLibraryEx")
        return 0x10000 if self.npcap else 0

    def on_LoadLibraryA(self, name, *_):
        same(ctypes.string_at(name), b"iphlpapi.dll", "LoadLibrary")
        return 0x20000

    def on_GetProcAddress(self, dll, name, *_):
        name = ctypes.string_at(name).decode()
        same(dll, 0x20000 if name == "GetAdaptersAddresses" else 0x10000, "the DLL of %s", name)
        return 0 if name in self.lacks else self.addr[name]

    def on_os_valloc(self, n, *_):
        b = ctypes.create_string_buffer(n & M32)
        self.mem[ctypes.addressof(b)] = b
        return ctypes.addressof(b)

    def on_os_vfree(self, p, *_):
        need(p in self.mem, "memory given back that isn't any")
        self.keep.append(self.mem.pop(p))

    def on_GetAdaptersAddresses(self, family, flags, zero, to, psize, *_):
        same((family & M32, flags & M32, zero), (0, 0x8e, 0), "GetAdaptersAddresses")
        self.looked += 1
        size = U32.from_address(psize)
        need_ = 448 * len(self.adapters) + 65536 * 2
        if size.value < need_:                                  # (more than is there at first)
            size.value = need_
            return 111
        if not self.adapters:
            return 232
        for i, a in enumerate(self.adapters):
            at = to + 448 * i
            texts = [ctypes.create_string_buffer(a.guid.encode()), ctypes.create_unicode_buffer(a.desc), ctypes.create_unicode_buffer(a.name)]
            self.keep += texts
            last = i == len(self.adapters) - 1
            for off, v in ((8, 0 if last else at + 448), (0x10, ctypes.addressof(texts[0])), (0x40, ctypes.addressof(texts[1])),
                           (0x48, ctypes.addressof(texts[2])), (0xd0, 1 if a.gateway else 0)):
                U64.from_address(at + off).value = v
            U32.from_address(at + 0x64).value, U32.from_address(at + 0x68).value = a.kind, a.up
        return 0

    def on_WideCharToMultiByte(self, page, flags, text, n, to, room, default, used):
        same((page & M32, flags & M32, n & M32, default, used), (0, 0, M32, 0, 0), "WideCharToMultiByte")
        if not text:
            return 0
        t = ctypes.wstring_at(text).encode("mbcs", "replace") + b"\0"
        need(len(t) <= room & M32, "no room for a name")
        ctypes.memmove(to, t, len(t))
        return len(t)

    def on_CreateEventA(self, sec, manual, set_, name, *_):
        same((sec, manual & M32, set_ & M32, name), (0, 0, 0, 0), "CreateEvent")
        return 0x77

    def on_SetEvent(self, h, *_):
        same(h, 0x77, "SetEvent")
        self.kicked = True
        return 1

    def on_os_thread(self, start, arg, stack, *_):
        self.threads.append(Thread(self, start, arg))
        return 0x99

    def on_WaitForSingleObject(self, h, ms, *_):
        same((h, ms & M32), (0x77, M32), "WaitForSingleObject")
        while not self.kicked:
            self.here.thread.wait(("kick",))
        self.kicked = False

    def on_Sleep(self, ms, *_):
        t = self.here.thread
        while ms & M32 == M32:
            t.wait(("for good",))
        t.wait(("sleep", ms & M32))

    def on_GetTickCount64(self, *_):
        return self.ms + self.asleep

    def on_QueryUnbiasedInterruptTime(self, to, *_):
        U64.from_address(to).value = self.ms * 10000
        return 1

    # ── Npcap ──
    def handle(self, h):
        need(h in self.handles, "a handle that isn't any: %x", h)
        need(not self.handles[h].closed, "a handle that is closed")
        return self.handles[h]

    def text(self, t):
        self.keep.append(ctypes.create_string_buffer(t))
        return ctypes.addressof(self.keep[-1])

    def on_pcap_create(self, device, err, *_):
        device = ctypes.string_at(device).decode()
        self.opened.append(device)
        h = 0x5000 + 16 * len(self.opened)
        self.handles[h] = Handle(device)
        return h

    def ask(self, what, h, v):
        h = self.handle(h)
        need(not h.active, "%s of an active handle", what)
        h.asked[what] = v & M32

    def on_pcap_set_snaplen(self, h, v, *_):
        self.ask("snaplen", h, v)

    def on_pcap_set_promisc(self, h, v, *_):
        self.ask("promisc", h, v)

    def on_pcap_set_timeout(self, h, v, *_):
        self.ask("timeout", h, v)

    def on_pcap_set_immediate_mode(self, h, v, *_):
        self.ask("immediate", h, v)

    def on_pcap_set_buffer_size(self, h, v, *_):
        self.ask("buffer", h, v)

    def on_pcap_activate(self, h, *_):
        h = self.handle(h)
        if self.refuses:
            h.err = self.refuses
            return -1
        if h.device not in [a.device for a in self.adapters]:
            h.err = b"No such device exists"
            return -5
        h.active = True
        if self.warns:
            h.err = self.warns
            return 2
        return 0

    def on_pcap_geterr(self, h, *_):
        return self.text(self.handle(h).err)

    def on_pcap_compile(self, h, prog, text, optimize, mask, *_):
        h = self.handle(h)
        need(h.active, "a filter for a handle that isn't active")
        same(mask & M32, M32, "pcap_compile's mask")
        text = ctypes.string_at(text).decode()
        if optimize & M32 and "!= 0" in text or self.no_filter:
            h.err = b"expression rejects all packets"
            return -1
        h.text = text
        U64.from_address(prog).value = 0x1234
        return 0

    def on_pcap_setfilter(self, h, prog, *_):
        h = self.handle(h)
        same(U64.from_address(prog).value, 0x1234, "the filter's program")
        h.filter = h.text
        return 0

    def on_pcap_freecode(self, prog, *_):
        same(U64.from_address(prog).value, 0x1234, "the filter's program")
        U64.from_address(prog).value = 0

    def on_pcap_lib_version(self, *_):
        return self.text(b"Npcap version 1.90")

    def on_pcap_next_ex(self, h, phdr, pdata, *_):
        x = self.handle(h)
        need(x.active and x.filter, "a read without a filter")
        self.here.thread.wait(("read", h))
        x = self.handle(h)
        if x.dead:
            x.err = x.dead
            return -1
        if not self.come:
            return 0
        f = self.come.pop(0)
        hdr, data = ctypes.create_string_buffer(struct.pack("<4I", 1, 2, len(f), len(f))), ctypes.create_string_buffer(f, len(f))
        self.keep = self.keep[-50:] + [hdr, data]
        U64.from_address(phdr).value, U64.from_address(pdata).value = ctypes.addressof(hdr), ctypes.addressof(data)
        return 1

    def on_pcap_sendpacket(self, h, data, n, *_):
        x = self.handle(h)
        need(x.active, "a send on a handle that isn't active")
        if x.dead or self.fails:
            x.err = x.dead or self.fails
            return -1
        self.sent.append(ctypes.string_at(data, n & M32))
        return 0

    def on_pcap_close(self, h, *_):
        self.handle(h).closed = True

    # ── the log ──
    def on_log_str(self, p, *_):
        self.log += ctypes.string_at(p).decode("latin-1")

    def on_log_dec(self, v, *_):
        self.log += str(v)

    def on_log_hex8(self, v, *_):
        self.log += "%02x" % (v & 255)

    def on_log_hex32(self, v, *_):
        self.log += "%08x" % (v & M32)

    def on_log_hex64(self, v, *_):
        self.log += "%016x" % v

    def on_log_char(self, v, *_):
        self.log += chr(v & 255)

    def on_log_nl(self, *_):
        self.log += "\n"

    def on_log_flush(self, *_):
        pass

    def living(self):
        return [h for h in self.handles.values() if not h.closed]


# ── frames ──
def csum(b):
    b += b"\0" * (len(b) & 1)
    s = sum(struct.unpack(">%dH" % (len(b) // 2), b))
    while s >> 16:
        s = (s & 0xffff) + (s >> 16)
    return s ^ 0xffff


def ether(payload, kind=0x800, to=GUEST, frm=bytes.fromhex("020000112233")):
    return to + frm + struct.pack(">H", kind) + payload


def ip(proto, l4, ident=0x1234, frag=0, opts=b"", right=True):
    """an IPv4 datagram, with its checksums or with wrong ones, as the computer's own sends have them"""
    src, dst = b"\xc0\0\2\1", b"\xc0\0\2\2"
    if proto in (6, 17):
        at = 16 if proto == 6 else 6
        l4 = l4[:at] + b"\0\0" + l4[at + 2:]
        c = csum(src + dst + struct.pack(">HH", proto, len(l4)) + l4)
        if proto == 17 and not c:
            c = 0xffff
        l4 = l4[:at] + struct.pack(">H", c if right else c ^ 0x55aa) + l4[at + 2:]
    h = struct.pack(">BBHHHBBH", 0x45 + len(opts) // 4, 0, 20 + len(opts) + len(l4), ident & 0xffff, frag, 64, proto, 0) + src + dst + opts
    c = csum(h)
    return h[:10] + struct.pack(">H", c if right else c ^ 0x1111) + h[12:] + l4


def tcp(data, seq=1000, flags=0x18, opts=b""):
    return struct.pack(">HHIIBBHHH", 80, 1234, seq & M32, 77, (20 + len(opts)) // 4 << 4, flags, 8192, 0, 0) + opts + data


def udp(data):
    return struct.pack(">HHHH", 53, 1234, 8 + len(data), 0) + data


def padded(f):
    return f + b"\0" * (60 - len(f))


# ── the tests ──
RX = {"snaplen": 262144, "promisc": 1, "timeout": 100, "immediate": 1, "buffer": 8 << 20}
MINE = "(ether dst 08:00:69:15:00:01 or ether multicast) and not ether src 08:00:69:15:00:01"


def t_open():
    for name in ("Ethernet", "eTHERNET", "a wired adapter", "{11111111-2222-3333-4444-555555555555}", "auto", "AUTO"):
        s = Sim()
        same(s.open(name), 0, "--ether %s", name)
        same(s.opened, [WIRED.device] * 2, "what %s opens", name)
        rx, tx = s.living()
        same(rx.asked, RX, "what the receive handle is asked for")
        same((tx.asked["promisc"], tx.asked["buffer"]), (0, 64 << 10), "what the send handle is asked for")
        same(rx.filter, MINE, "its filter")
        need("!= 0" in tx.filter, "the send handle takes frames: %s", tx.filter)
        same(s.said(), "net: the LANCE is on Ethernet (A Wired Adapter); the guest is 08:00:69:15:00:01; Npcap version 1.90\n", "the log")
        same(s.rx.at[0], "read", "the receive thread"), same(s.tx.at, ("kick",), "the send thread")
    s = Sim(npcap=False)
    same(s.open(), 1, "without Npcap")
    need("needs Npcap (npcap.com)" in s.said(), "nothing about Npcap")
    s = Sim()
    s.lacks = ("pcap_set_immediate_mode",)
    same(s.open(), 1, "an old wpcap.dll")
    same(s.said(), "net: Npcap's wpcap.dll has no pcap_set_immediate_mode\n", "what is said")
    s = Sim()
    s.refuses = b"Error opening adapter: Access is denied. (5)"
    same(s.open(), 1, "a refusal")
    same((s.said(), len(s.threads)), ("net: Npcap: Error opening adapter: Access is denied. (5)\n", 0), "what is said")
    s = Sim()
    s.no_filter = True
    same(s.open(), 1, "no filter")
    same(s.said(), "net: Npcap: expression rejects all packets\n", "what is said")
    s = Sim()
    s.warns = b"it isn't promiscuous"
    same(s.open(), 0, "a warning")
    need("net: Npcap's warning: it isn't promiscuous\n" in s.said(), "no warning")


def t_receive():
    s = Sim()
    s.open()
    plain = [ether(b"\x01\x02\x03", 0x806), ether(bytes(range(200)), 0x86dd), ether(b"x" * 46), ether(b"y" * 1500, 0x6003), ether(b"", 0x9000)]
    s.wire(*plain)
    same(s.frames(), [padded(f) for f in plain], "frames that aren't IPv4")
    s.wire(b"short", ether(b"z" * 1501, 0x86dd), ether(ip(17, udp(b"q" * 2000))))
    same(s.frames(), [], "frames that are no frames, or too long")
    for n in range(300):
        body = rnd.randbytes(rnd.choice((0, 1, 2, 3, 4, 17, 46, 100, 1000, 1001, rnd.randrange(1400))))
        ident, opts = rnd.randrange(65536), rnd.choice((b"", b"\1" * 4, b"\1" * 40))
        kind = rnd.choice("tcp udp icmp more last".split())
        frag = {"more": 0x2000, "last": 0x0123}.get(kind, rnd.choice((0, 0x4000)))
        l4 = {"tcp": tcp(body, rnd.randrange(1 << 32), rnd.randrange(256), rnd.choice((b"", b"\1" * 12))), "icmp": b"\x08\0\1\2" + body}.get(kind, udp(body))
        proto = {"tcp": 6, "icmp": 1}.get(kind, 17)
        want = ether(ip(proto, l4, ident, frag, opts))
        wrong = ether(ip(proto, l4, ident, frag, opts, False))
        if kind in ("more", "last"):                            # (a fragment's checksum is the whole datagram's)
            want = want[:34 + len(opts)] + wrong[34 + len(opts):]
        end = b"\x77" * rnd.choice((0, 0, 5))                   # (what an adapter left behind the datagram)
        s.wire(rnd.choice((want, wrong)) + end if want[34 + len(opts):] == wrong[34 + len(opts):] or rnd.random() < .5 else wrong + end)
        got, = s.frames()
        same(got, padded(want + end), "%s of %d bytes, options of %d", kind, len(body), len(opts))
    d = struct.unpack(">H", ether(ip(17, udp(b"ab\0\0")))[40:42])[0]
    f = ether(ip(17, udp(b"ab" + struct.pack(">H", d))))        # one whose checksum comes to 0, which would say that there is none
    same(f[40:42], b"\xff\xff", "the test's own datagram")
    s.wire(f[:40] + b"\x12\x34" + f[42:])
    same(s.frames(), [padded(f)], "a checksum of 0")
    bad = bytearray(ether(ip(17, udp(b"abc" * 30))))
    bad[17] = 200                                               # longer than the frame is
    s.wire(bytes(bad))
    same(s.frames(), [bytes(bad)], "a datagram that says it is longer than the frame")


def segments(ident, seq, flags, opts, topts, data):
    """a large send as the adapter would have cut it"""
    most, out = 1500 - 20 - len(opts) - 20 - len(topts), []
    for at in range(0, len(data), most):
        f = flags
        if at:
            f &= 0x7f
        if at + most < len(data):
            f &= ~9
        out.append(ether(ip(6, tcp(data[at:at + most], seq + at, f, topts), ident + at // most, 0x4000, opts)))
    return out


def t_cut():
    s = Sim()
    s.open()
    for n in range(60):
        opts, topts = rnd.choice((b"", b"\1" * 8)), rnd.choice((b"", b"\1" * 12))
        data = rnd.randbytes(rnd.choice((1461, 1500, 2920, 2921, 4000, 65000, rnd.randrange(1461, 65000))))
        ident, seq, flags = rnd.randrange(65536), rnd.randrange(1 << 32), rnd.randrange(256)
        whole = ether(ip(6, tcp(data, seq, flags, topts), ident, 0x4000, opts, False))
        want = segments(ident, seq, flags, opts, topts, data)
        s.wire(whole)
        got = s.frames()
        same(len(got), len(want), "segments of %d bytes", len(data))
        for i, (g, w) in enumerate(zip(got, want)):
            same(g, padded(w), "segment %d of %d", i, len(want))
    f = ether(b"z" * 100, 0x86dd)
    s.wire(*[f] * 1030)
    same(len(s.frames()), 1024, "what a full ring holds")
    s.wire(ether(b"short", 0x806))                              # (where a longer one was)
    same(s.frames(), [padded(ether(b"short", 0x806))], "the ring after that")
    s.dll.net_report()
    need("6 lost to a full ring" in s.said(), "the count of what was lost")


def t_send():
    s = Sim()
    s.open()
    some = [rnd.randbytes(rnd.choice((14, 60, 61, 1514, rnd.randrange(14, 1514)))) for _ in range(300)]
    for i in range(0, 300, 100):
        s.send(*some[i:i + 100])
        same(s.tx.step(), ("kick",), "the send thread")
    same(s.sent, some, "what was sent")
    s.sent = []
    for i in range(256):
        need(s.dll.net_tx_room(), "no room for frame %d", i)
        s.dll.net_tx(ctypes.create_string_buffer(b"%04d" % i * 4, 16), 16)
    same(s.dll.net_tx_room(), 0, "room in a full ring")
    s.dll.net_tx_kick()
    s.tx.step()
    same((s.sent, s.dll.net_tx_room()), ([b"%04d" % i * 4 for i in range(256)], 1), "a full ring, sent")
    s.send(b"w" * 1600)
    s.tx.step()
    same(len(s.sent[-1]), 1514, "a frame that is too long")
    s.dll.net_report()
    need("net: sent 557 frames (0 failed)" in s.said(), "the count")


def t_filter():
    s = Sim()
    s.open()
    h, = [h for h in s.living() if h.asked["promisc"]]
    other = bytes.fromhex("08006909abcd")
    for mac, prom, want in ((GUEST, 0, MINE), (other, 0, MINE.replace("15:00:01", "09:ab:cd")), (other, 0x8000, "not ether src 08:00:69:09:ab:cd"),
                            (other, 1, "not ether src 08:00:69:09:ab:cd"), (GUEST, 0, MINE)):
        s.dll.net_filter(ctypes.create_string_buffer(mac), prom)
        s.quiet()
        same(h.filter, want, "the filter for %s, %d", mac.hex(), prom)
    s.ok()


GONE = b"PacketReceivePacket error: The device has been removed. (1617)"


def lose(s):
    """the adapter goes, and what was open on it is dead"""
    s.adapters.remove(WIRED)
    for h in s.living():
        h.dead = GONE


def t_gone():
    hello = ether(b"hello", 0x806)
    for first in ("read", "send"):
        s = Sim()
        s.open()
        s.said()
        old = s.living()
        s.wire(hello)
        same(s.frames(), [padded(hello)], "a frame before")
        lose(s)
        if first == "send":                                     # a send finds it out first
            s.send(b"a" * 60)
            same(s.tx.step(), ("sleep", AWAY), "the send thread, its adapter gone")
        same(s.rx.step(), ("sleep", AWAY), "the receive thread, its adapter gone")
        same([h.closed for h in old], [False] * 2, "handles closed at once")
        same(s.frames(), [], "frames then")
        same(s.said(), "net: the adapter is away (%s); the machine is on the network again when it is back\n" % GONE.decode(), "what is said")
        for i in range(700):                                    # the guest goes on sending: nothing is held up
            s.send(b"b" * 60)
        if first == "read":
            same(s.tx.step(), ("sleep", AWAY), "the send thread")
        for i in range(3):
            same((s.rx.step(), s.tx.step()), (("sleep", AWAY),) * 2, "try %d", i)
        same((s.living(), s.frames(), s.said()), ([], [], ""), "while it is away")
        s.adapters.append(WIRED)
        same((s.rx.step()[0], s.tx.step()), ("read", ("kick",)), "the threads, the adapter back")
        same([h.filter for h in s.living()], [MINE, old[1].filter], "the new handles' filters")
        same(s.living()[0].asked, RX, "what the new receive handle is asked for")
        s.wire(hello)
        same(s.frames(), [padded(hello)], "a frame after")
        same(s.said(), "net: the machine is on the network: Ethernet (A Wired Adapter)\n", "what is said then")
        s.sent = []
        s.send(b"c" * 60)
        s.tx.step()
        same(s.sent, [b"c" * 60], "a frame sent after")
        s.dll.net_report()
        need("net: sent 1 frames (%d failed)" % (701 if first == "send" else 700) in s.said(), "the count")
    # one that comes back before anyone has looked for it, and a filter that changes meanwhile
    s = Sim()
    s.open()
    for h in s.living():
        h.dead = GONE
    s.rx.step()
    s.dll.net_filter(ctypes.create_string_buffer(GUEST), 1)
    same(s.rx.step()[0], "read", "the receive thread")
    s.quiet()
    same([h.filter for h in s.living() if h.asked["promisc"]], ["not ether src 08:00:69:15:00:01"], "its filter")
    # Npcap isn't ready yet when the adapter is there again
    s.living()[-1].dead = GONE
    s.refuses = b"Error opening adapter: The system cannot find the device specified. (20)"
    same([s.rx.step() for _ in range(5)], [("sleep", AWAY)] * 5, "while Npcap refuses")
    s.refuses = None
    same(s.rx.step()[0], "read", "the receive thread, later")


def t_refused():
    """an adapter that takes nothing with another station's address (many wireless ones don't)"""
    s = Sim()
    s.open()
    s.said()
    s.fails = b"send error: PacketSendPacket failed: A device attached to the system is not functioning. (31)"
    for i in range(3):
        s.send(b"a" * 60, b"b" * 60)
        same((s.tx.step(), s.tx.step()), (("sleep", AWAY), ("sleep", AWAY)), "the send thread, twice refused")
        same(s.tx.step(), ("kick",), "the send thread then")
        same((s.frames(), s.said()), ([], "" if i else "net: sending fails: %s\n" % s.fails.decode()), "what is said")
        s.wire(ether(b"hello", 0x806))
        same((len(s.frames()), s.rx.at[0]), (1, "read"), "what is received")
    s.dll.net_report()
    need("net: sent 0 frames (6 failed)" in s.said(), "the count")


def t_none():
    hello = ether(b"hello", 0x806)
    for name, why, others in (("auto", "net: --ether auto: no Ethernet adapter is up with a default gateway (Wi-Fi takes no frames from a second machine)\n", [SWITCH, WIFI]),
                              ("Ethernet", "net: --ether: no host adapter called Ethernet\n", [WIRED2]), ("Ethernet", "net: --ether: no host adapter called Ethernet\n", [])):
        s = Sim(others)
        same(s.open(name), 0, "--ether %s without that adapter", name)
        want = why + "net: the host's adapters (--ether takes the name, the description or the {GUID}):\n" + "".join("net:   %s  (%s)  %s\n" % (a.name, a.desc, a.guid) for a in others)
        same(s.said(), want + "net: the machine runs without the network until there is one\n", "what is said")
        same((s.rx.at, s.tx.at, s.opened), (("sleep", AWAY), ("sleep", AWAY), []), "the threads")
        for _ in range(300):
            s.send(b"b" * 60)
        same((s.rx.step(), s.tx.step(), s.frames()), (("sleep", AWAY), ("sleep", AWAY), []), "the threads later")
        s.adapters.insert(0, WIRED)
        same((s.rx.step()[0], s.tx.step()), ("read", ("kick",)), "the threads with the adapter")
        s.wire(hello)
        same((s.frames(), s.said()), ([padded(hello)], "net: the machine is on the network: Ethernet (A Wired Adapter)\n"), "a frame, and what is said")
        same(s.opened, [WIRED.device] * 2, "what was opened")
    # automatic: another adapter than before
    s = Sim([WIRED])
    s.open("auto")
    lose(s)
    s.rx.step(), s.tx.step(), s.frames()
    s.adapters.append(WIRED2)
    s.rx.step(), s.tx.step()
    same([h.device for h in s.living()], [WIRED2.device] * 2, "the other adapter")
    same((s.frames(), s.said().split("\n")[-2]), ([], "net: the machine is on the network: Ethernet 2 (Another Wired Adapter)"), "what is said")
    # Npcap has never let us: Windows would ask the person each time
    s = Sim([])
    s.open("auto")
    s.said()
    s.adapters.append(WIRED)
    s.refuses = b"The helper program must be allowed to make changes to your device"
    same((s.rx.step(), s.tx.step(), len(s.opened)), (("for good",), ("for good",), 2), "the threads that were refused")
    same((s.frames(), s.said()), ([], "net: Npcap: The helper program must be allowed to make changes to your device\n"), "what is said")
    for _ in range(300):
        s.send(b"b" * 60)


def t_sleep():
    hello = ether(b"hello", 0x806)
    s = Sim()
    s.open()
    s.said()
    for _ in range(50):
        s.ms += rnd.choice((0, 16))
        s.quiet()
    s.asleep += 999
    same((s.quiet()[0], len(s.opened)), ("read", 2), "a second isn't a sleep")
    old = s.living()
    s.asleep += 3600 * 1000                                     # an hour, and no error anywhere
    same(s.quiet(), ("sleep", AWAY), "the receive thread after a sleep")
    same((s.frames(), s.said()), ([], "net: the adapter is away (this PC has slept); the machine is on the network again when it is back\n"), "what is said")
    same((s.rx.step()[0], s.tx.step(), s.tx.step()), ("read", ("sleep", AWAY), ("kick",)), "the threads")
    same(([h.closed for h in old], len(s.living())), ([True] * 2, 2), "the handles")
    s.wire(hello)
    same((s.frames(), s.said()), ([padded(hello)], "net: the machine is on the network: Ethernet (A Wired Adapter)\n"), "a frame, and what is said")
    same([s.quiet()[0] for _ in range(20)], ["read"] * 20, "the time after")


TESTS = [("--ether's words", t_open), ("frames from the wire", t_receive), ("large sends", t_cut), ("frames to the wire", t_send), ("the filter", t_filter),
         ("an adapter that goes away", t_gone), ("sends that fail", t_refused), ("no adapter yet", t_none), ("a sleep", t_sleep)]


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
    print("nettest: %s" % ("good" if good == len(tests) else "%d of %d" % (good, len(tests))))
    sys.stdout.flush()
    os._exit(good != len(tests))                                # (the module's threads wait for good)


main()
