"""B2R's own machine on the guest's Ethernet (host/link.asm), tested without the emulator.

    python -I -X utf8 test/linktest.py [build\\linktest.dll] [SEED]      (build.ps1 -Test)

The module is loaded as a DLL (test/linktest.asm), and this program is the guest: it writes the
guest's frames byte by byte, and checks every frame that comes back, all of it: addresses, lengths,
checksums, padding, FCS, and what TCP allows (nothing past the window, nothing longer than the
MSS, acknowledgements that only go up).  The time is this program's too, a millisecond a step.

  - ARP, ping, what stays here and what the LAN may have, and what of the LAN's is let in;
  - a connection refused, unanswered, broken off; its ports; eight at once;
  - a little that is given, which waits for what is on its way, or may not;
  - streams both ways, of every awkward size, with a guest that reads slowly, closes its window,
    has a small MSS, and loses, repeats, reorders and delays frames; sequence numbers that pass
    2^32.  What arrives is what was sent, and both sides see the end;
  - datagrams for the servers' two ports, whole and in pieces, the pieces in any order, repeated,
    lost; the answers' pieces; questions asked again; other ports;
  - frames with bytes changed at random, their checksums made right again or not: nothing read past
    the frame (it ends at a page that can't be read), nothing wrong in a stream whose own frames
    weren't touched.
"""

import ctypes
import os
import random
import struct
import sys
import time
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build", "linktest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1

HOST_MAC, GUEST_MAC = bytes.fromhex("020000423252"), bytes.fromhex("080069170001")
HOST, GUEST = bytes([192, 0, 2, 254]), bytes([192, 0, 2, 1])
LAN = bytes([10, 1, 2, 3])
FIN, SYN, RST, PSH, ACK = 1, 2, 4, 8, 16
MSS, WND_MAX, MASK = 1460, 65535, 0xffffffff
FREE, ASKED, OPEN, DEAD = range(4)
SILENT, REFUSED, RESET = 1, 2, 3


class Bad(Exception):
    pass


def need(ok, what, *args):
    if not ok:
        raise Bad(what % args if args else what)


# ── the module ──────────────────────────────────────────────────────────────────────────────────

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
k32.VirtualAlloc.restype = ctypes.c_void_p
k32.VirtualAlloc.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_uint32]
k32.VirtualProtect.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_void_p]
lib = ctypes.WinDLL(DLL)
P, U = ctypes.c_void_p, ctypes.c_uint32
for name, res, args in (("link_tx", U, [P, U]), ("link_alien", U, [P, U]), ("link_tick", None, [ctypes.c_char_p]),
                        ("link_rx_peek", P, []), ("link_rx_pop", None, []), ("link_rx_drop", None, []),
                        ("link_open", P, [U]), ("link_put", U, [P, ctypes.c_char_p, U]), ("link_get", U, [P, P, U]),
                        ("link_shut", None, [P]), ("link_close", None, [P]), ("link_wait", None, [P, U, U]),
                        ("link_udp", P, [U]), ("link_answer", None, []), ("link_wake", U, []), ("link_pending", U, [])):
    f = getattr(lib, name)
    f.restype, f.argtypes = res, args
clock = ctypes.c_uint64.in_dll(lib, "g_dev_now")

# a page for the guest's frames, with one after it that can't be read
PAGE = 4096
page = k32.VirtualAlloc(None, 2 * PAGE, 0x3000, 4)
old = ctypes.c_uint32()
k32.VirtualProtect(page + PAGE, PAGE, 1, ctypes.byref(old))


class Conn(ctypes.Structure):
    """host/link.inc's tc_t, as far as a user reads it"""
    _pack_ = 1
    _layout_ = "ms"
    _fields_ = [("lport", U), ("rport", U), ("iss", U), ("irs", U), ("rip", U), ("mss", U), ("wnd", U), ("wmax", U),
                ("nxt", ctypes.c_uint64), ("top", ctypes.c_uint64), ("edge", ctypes.c_uint64), ("told", ctypes.c_uint64),
                ("due", ctypes.c_uint64), ("ackat", ctypes.c_uint64), ("rest", U * 6), ("pad0", U * 6),
                ("state", U), ("err", U), ("una", ctypes.c_uint64), ("got", ctypes.c_uint64), ("eof", U), ("finack", U),
                ("news", U), ("resent", U), ("pad1", U * 4 + 0 * [0] if False else U * 4),
                ("pad2", U * 2), ("want", U), ("fin", U), ("put", ctypes.c_uint64), ("taken", ctypes.c_uint64), ("waits", U),
                ("prompt", U)]


def conn(c):
    return Conn.from_address(c)


class Ud(ctypes.Structure):
    """host/link.inc's ud_t, as far as a server reads it"""
    _fields_ = [("state", U), ("ip", U), ("port", U), ("to", U), ("link", U * 7), ("len", U), ("alen", U)]


UD_ROOM = 9216
UD_DATA, UD_ADATA = 256 + 8, 256 + UD_ROOM + 8


def send(b):
    """the guest sends b: 1: it was for B2R's side only"""
    at = page + PAGE - len(b)
    ctypes.memmove(at, bytes(b), len(b))
    return lib.link_tx(at, len(b))


def tick(ms=1):
    clock.value += ms
    lib.link_tick(GUEST_MAC)


def received():
    """the frames that wait for the guest's LANCE, checked as far as Ethernet goes"""
    out = []
    while True:
        e = lib.link_rx_peek()
        if not e:
            return out
        n = U.from_address(e).value
        b = ctypes.string_at(e + 8, n)
        lib.link_rx_pop()
        need(64 <= n <= 1518, "a frame of %d bytes", n)
        need(struct.unpack("<I", b[-4:])[0] == zlib.crc32(b[:-4]), "an FCS")
        need(b[:6] == GUEST_MAC and b[6:12] == HOST_MAC, "a frame's addresses: %s", b[:12].hex())
        out.append(b[:-4])


# ── the guest's frames ──────────────────────────────────────────────────────────────────────────

def csum(b):
    if len(b) & 1:
        b += b"\0"
    s = sum(struct.unpack(">%dH" % (len(b) // 2), b))
    while s >> 16:
        s = (s & 0xffff) + (s >> 16)
    return s ^ 0xffff


def ether(kind, body, dst=HOST_MAC):
    return dst + GUEST_MAC + struct.pack(">H", kind) + body


def arp(op, spa, tpa, tha=bytes(6), dst=b"\xff" * 6):
    return ether(0x806, struct.pack(">HHBBH", 1, 0x800, 6, 4, op) + GUEST_MAC + spa + tha + tpa + bytes(18), dst)


def ip(proto, body, src=GUEST, dst=HOST, opts=b"", frag=0, ident=7):
    h = struct.pack(">BBHHHBBH4s4s", 0x40 | 5 + len(opts) // 4, 0, 20 + len(opts) + len(body), ident, frag, 60, proto, 0, src, dst) + opts
    return ether(0x800, h[:10] + struct.pack(">H", csum(h)) + h[12:] + body)


def udp(port, n=40):
    return struct.pack(">HHHH", 68, port, 8 + n, 0) + blob(n)


def pad(b):
    return b + bytes(max(0, 60 - len(b)))


def tcp(sport, dport, seq, ack, flags, wnd, data=b"", opts=b"", src=GUEST):
    h = struct.pack(">HHIIBBHHH", sport, dport, seq & MASK, ack & MASK, (5 + len(opts) // 4) << 4, flags, wnd, 0, 0) + opts + data
    s = csum(src + HOST + struct.pack(">HH", 6, len(h)) + h)
    return pad(ip(6, h[:16] + struct.pack(">H", s) + h[18:], src))


class Seg:
    """a TCP segment of B2R's, checked"""

    def __init__(self, b, guest=GUEST):
        need(b[12:14] == b"\x08\0", "not IP: %s", b[12:14].hex())
        h = b[14:34]
        need(h[0] == 0x45 and h[1] == 0, "IP's first bytes: %s", h[:2].hex())
        n, self.ident, frag, ttl, proto = struct.unpack(">HHHBB", h[2:10])
        need(csum(h) == 0, "IP's checksum")
        need(len(b) == max(60, 14 + n) and not any(b[14 + n:]), "IP's length %d in a frame of %d", n, len(b))
        need(frag == 0x4000 and ttl == 64 and proto == 6, "IP's header: %s", h.hex())
        need(h[12:16] == HOST and h[16:20] == guest, "IP's addresses: %s", h[12:20].hex())
        t = b[34:14 + n]
        need(csum(h[12:20] + struct.pack(">HH", 6, len(t)) + t) == 0, "TCP's checksum")
        self.sport, self.dport, self.seq, self.ack, off, self.flags, self.wnd, _, urg = struct.unpack(">HHIIBBHHH", t[:20])
        self.opts, self.data = t[20:(off >> 4) * 4], t[(off >> 4) * 4:]
        need(off & 15 == 0 and urg == 0, "TCP's header: %s", t[:20].hex())
        need(len(self.data) <= MSS, "%d bytes in a segment", len(self.data))


# ── a guest's end of a connection ───────────────────────────────────────────────────────────────

class Guest:
    """The side that answers: it sends `out`, takes in what comes (checked against `want` as it
    does), and closes after both, or at once with .half (as `rsh host command > file` would)."""

    def __init__(self, port, out=b"", want=None, mss=1460, window=61440, reads=1 << 30, isn=None, half=False, delack=3, addr=GUEST):
        self.port, self.out, self.want, self.mss, self.window, self.reads = port, out, want, mss, window, reads
        self.isn = random.getrandbits(32) if isn is None else isn
        self.half, self.delack, self.addr = half, delack, addr
        self.state, self.peer, self.una, self.nxt, self.got, self.unread = "listen", 0, 0, 0, bytearray(), 0
        self.finin = self.finout = self.finacked = False
        self.later, self.ackat, self.resend, self.told, self.wnd = {}, None, None, 0, 0
        self.q = []

    def room(self):
        return max(0, self.window - self.unread)

    def put(self, flags, data=b"", seq=None, opts=b""):
        if seq is None:
            seq = self.isn + 1 + self.nxt + (1 if self.finout else 0)
        w = min(self.room(), WND_MAX)
        ack = self.irs + 1 + len(self.got) + (1 if self.finin else 0)
        self.told = max(self.told, len(self.got) + w)
        self.ackat = None
        self.q.append(tcp(self.port, self.peer, seq, ack, flags | ACK, w, data, opts, self.addr))

    def take(self, s, now):
        """a segment comes"""
        if self.state == "listen":
            if not s.flags & SYN:
                return
            need(s.flags == SYN and s.ack == 0 and s.opts == struct.pack(">BBH", 2, 4, MSS) and not s.data, "the SYN: %r", vars(s))
            need(512 <= s.sport <= 1023, "a SYN from port %d", s.sport)
            self.peer, self.irs, self.state, self.wnd = s.sport, s.seq, "open", s.wnd
        if s.flags & SYN:
            need(s.seq == self.irs, "another SYN, with another number")
            self.told = len(self.got) + min(self.room(), WND_MAX)
            opts = b"" if self.mss is None else b"\x01\x01\x01\x01" + struct.pack(">BBH", 2, 4, self.mss)
            self.q.append(tcp(self.port, self.peer, self.isn, s.seq + 1, SYN | ACK, min(self.room(), WND_MAX), b"", opts, self.addr))
            self.resend = now + 700
            return
        need(s.flags & ACK, "a segment without ACK")
        if s.flags & RST:
            self.state = "reset"
            return
        at = (s.seq - self.irs - 1) & MASK                        # its place in the stream (short streams)
        if at > MASK // 2:
            at -= 1 << 32
        end = at + len(s.data)
        mss = min(self.mss or 536, MSS)
        need(len(s.data) <= mss, "%d bytes in a segment, where the MSS is %d", len(s.data), mss)
        need(end <= max(self.told, len(self.got) + 1, at + 1), "sent up to %d, where the window ends at %d", end, self.told)
        if self.want is not None:
            need(s.data == self.want[at:end], "wrong bytes at %d", at)
            need(not s.flags & FIN or end == len(self.want), "the end at %d of %d", end, len(self.want))
        # what it acknowledges
        a = (s.ack - self.isn - 1) & MASK
        full = self.nxt + (1 if self.finout else 0)
        need(a <= self.nxt + 1 and a <= max(full, self.una), "acknowledges %d of %d", a, full)
        if a > self.una or (self.finout and a == full and not self.finacked):
            if self.finout and a == full:
                self.finacked, a = True, self.nxt
            self.una, self.resend = min(a, self.nxt), None
        self.wnd = s.wnd
        # what it brings
        if s.data or s.flags & FIN:
            self.later[at] = max(self.later.get(at, (0, b"", 0)), (end, s.data, s.flags & FIN))
            here, moved = len(self.got), False
            while True:
                k = next((k for k in sorted(self.later) if k <= len(self.got) and not self.finin), None)
                if k is None:
                    break
                e, d, fin = self.later.pop(k)
                new = d[len(self.got) - k:]
                r = self.room()
                if len(new) > r:
                    new, fin = new[:r], 0                         # (no room: dropped)
                self.got += new
                self.unread += len(new)
                if fin:
                    self.finin = True
                moved = moved or bool(new) or bool(fin)
            if not moved or self.later or self.finin:
                self.put(0)                                       # at once: a repeat, a gap, the end
            elif self.ackat is None:
                self.ackat = now + self.delack
            elif len(self.got) - here and len(self.got) >= self.told - self.window + 2 * mss:
                self.put(0)

    def step(self, now):
        """its turn: read, acknowledge, send"""
        if self.state != "open":
            return
        if self.unread:
            w = min(self.room(), WND_MAX)
            self.unread -= min(self.unread, self.reads)
            if len(self.got) + min(self.room(), WND_MAX) - self.told >= min(2 * (self.mss or 536), self.window // 2) and not self.finin:
                self.put(0)
        if self.ackat is not None and now >= self.ackat:
            self.put(0)
        if self.resend is not None and now >= self.resend:
            self.nxt, self.finout, self.resend = self.una, False, None
        while True:
            n = min(len(self.out) - self.nxt, self.una + self.wnd - self.nxt, min(self.mss or 536, MSS))
            if n <= 0:
                break
            last = self.nxt + n == len(self.out)
            self.put(PSH if last else 0, self.out[self.nxt:self.nxt + n])
            self.nxt += n
        if self.nxt == len(self.out) and not self.finout and (self.half or self.finin) and self.una + self.wnd >= self.nxt:
            self.put(FIN)
            self.finout = True
        if self.resend is None and (self.una < self.nxt or (self.finout and not self.finacked) or
                                    (self.wnd == 0 and self.una < len(self.out))):
            self.resend = now + 500
            if self.wnd == 0 and self.una == self.nxt < len(self.out):
                self.put(0, self.out[self.nxt:self.nxt + 1])      # (a closed window: is it still?)

    def done(self):
        return self.finin and self.finacked


class Wire:
    """Frames on their way, either way: some get lost, some come twice, some late"""

    def __init__(self, lose=0.0, twice=0.0, late=0.0, delay=0):
        self.lose, self.twice, self.late, self.delay = lose, twice, late, delay
        self.q, self.n = [], 0

    def add(self, b, now):
        for _ in range(2 if random.random() < self.twice else 1):
            if random.random() < self.lose:
                continue
            at = now + self.delay + (random.randrange(1, 30) if random.random() < self.late else 0)
            self.q.append((at, self.n, b))
            self.n += 1

    def due(self, now):
        ready = sorted(x for x in self.q if x[0] <= now)
        self.q = [x for x in self.q if x[0] > now]
        return [x[2] for x in ready]


def talk(g, put, wire_in=None, wire_out=None, iss=None, limit=400000, chunk=None, reads=None, spoil=None):
    """one connection of B2R's to the guest g: it sends `put` and takes in all there is.  -> what
    it took in, how often something was sent again, how long it took (ms)"""
    c = lib.link_open(g.port)
    need(c, "no connection to be had")
    s = conn(c)
    if iss is not None:
        s.iss = iss
    need(s.prompt == 0, "a new connection that is prompt already")
    s.prompt = random.random() < .3                               # (given back like this)
    sent, took, shut, t0 = 0, bytearray(), False, clock.value
    wire_in, wire_out = wire_in or Wire(), wire_out or Wire()
    buf, acked = ctypes.create_string_buffer(1 << 16), None
    while True:
        tick()
        now = clock.value
        need(now - t0 < limit, "not done after %d ms: sent %d/%d (acknowledged %d, window %d), took %d/%d; the guest has %d, %s%s%s",
             limit, sent, len(put), s.una, s.wnd, len(took), len(g.out), len(g.got), g.state, " in" * g.finin, " out" * g.finout)
        for b in received():
            if spoil and b[34:36] != struct.pack(">H", s.lport):
                continue                                          # (an answer to what was spoilt)
            x = Seg(b, g.addr)
            if not x.flags & SYN:
                need(acked is None or (x.ack - acked) & MASK < 1 << 31, "an acknowledgement that goes back")
                acked = x.ack
            wire_out.add(b, now)
        for b in wire_out.due(now):
            g.take(Seg(b, g.addr), now)
        g.step(now)
        for b in g.q:
            wire_in.add(b, now)
            if spoil:
                spoil(b)
        g.q = []
        for b in wire_in.due(now):
            need(send(b) == 1, "a frame for B2R was let out")
        need(s.state != DEAD, "the connection died: %d", s.err)
        if s.state != OPEN:
            continue
        # the user's side
        if sent < len(put):
            part = put[sent:sent + (random.randrange(1, chunk) if chunk else 1 << 20)]
            sent += lib.link_put(c, part, len(part))
        elif not shut:
            lib.link_shut(c)
            shut = True
        eof = s.eof
        n = lib.link_get(c, buf, random.randrange(1, reads) if reads else len(buf))
        took += buf.raw[:n]
        if eof and not n and s.finack and (g.done() or g.state == "reset"):
            break
    again = s.resent
    lib.link_close(c)
    tick()
    rest = [Seg(b, g.addr) for b in received() if not spoil]
    need(all(x.flags == ACK for x in rest), "after a proper end: %s", [x.flags for x in rest])
    need(s.state == FREE and s.want == 0, "a connection that isn't given back")
    need(bytes(g.got) == put, "the guest has %d bytes of %d, or others", len(g.got), len(put))
    need(bytes(took) == g.out, "B2R has %d bytes of %d, or others", len(took), len(g.out))
    return bytes(took), again, clock.value - t0


# ── the tests ───────────────────────────────────────────────────────────────────────────────────

def blob(n):
    return random.randbytes(n)


def t_arp():
    need(send(arp(1, GUEST, HOST)) == 1, "a question about 192.0.2.254 was let out")
    r = received()
    need(len(r) == 1 and len(r[0]) == 60, "%d answers", len(r))
    need(r[0][12:42] == bytes.fromhex("0806000108000604 0002".replace(" ", "")) + HOST_MAC + HOST + GUEST_MAC + GUEST and not any(r[0][42:]),
         "the answer: %s", r[0].hex())
    for what, b, mine in (("about 192.0.2.9", arp(1, GUEST, bytes([192, 0, 2, 9])), 1), ("about itself", arp(1, GUEST, GUEST), 1),
                          ("about the LAN", arp(1, LAN, bytes([10, 1, 2, 1])), 0), ("an answer to the LAN", arp(2, LAN, bytes([10, 1, 2, 1])), 0),
                          ("about the LAN, from 192.0.2.1", arp(1, GUEST, LAN), 1), ("an answer to the LAN, from 192.0.2.1", arp(2, GUEST, LAN), 1),
                          ("another hardware", arp(1, GUEST, HOST)[:15] + b"\x06" + arp(1, GUEST, HOST)[16:], 0),
                          ("cut off", arp(1, GUEST, HOST)[:41], 0)):
        need(send(b) == mine, "ARP %s: %s", what, "let out" if mine else "kept in")
        need(not received(), "ARP %s: answered", what)


def t_ping():
    for n in list(range(0, 70)) + [999, 1000, 1471, 1472]:
        body = struct.pack(">BBHHH", 8, 0, 0, 77, n) + blob(n)
        body = body[:2] + struct.pack(">H", csum(body)) + body[4:]
        need(send(pad(ip(1, body))) == 1, "a ping was let out")
        r = received()
        need(len(r) == 1, "%d answers to a ping of %d bytes", len(r), n)
        t = r[0][34:34 + len(body)]
        need(csum(r[0][14:34]) == 0 and csum(t) == 0 and r[0][26:34] == HOST + GUEST and r[0][23] == 1, "the answer's headers")
        need(t[:2] == b"\0\0" and t[4:] == body[4:] and r[0][16:18] == struct.pack(">H", 20 + len(body)), "the answer's bytes")
    good = struct.pack(">BBHHH", 8, 0, 0, 1, 2) + blob(40)
    good = good[:2] + struct.pack(">H", csum(good)) + good[4:]
    f = ip(1, good)
    for what, b in (("with a wrong checksum", ip(1, good[:9] + bytes([good[9] ^ 1]) + good[10:])), ("with a wrong header", f[:22] + bytes([f[22] ^ 1]) + f[23:]),
                    ("in pieces", ip(1, good, frag=0x2000)), ("in pieces, a later one", ip(1, good, frag=3)), ("cut off", f[:-1]),
                    ("of version 6", f[:14] + b"\x65" + f[15:]), ("with a short header", f[:14] + b"\x44" + f[15:]),
                    ("that is an answer", ip(1, b"\0\0" + struct.pack(">H", csum(b"\0\0\0\0" + good[4:])) + good[4:])),
                    ("too long for Ethernet", ip(1, (lambda g: g[:2] + struct.pack(">H", csum(g)) + g[4:])(struct.pack(">BBHHH", 8, 0, 0, 1, 2) + blob(1490)))),
                    ("over UDP", ip(17, good))):
        need(send(b) == 1, "a ping %s was let out", what)
        need(not received(), "a ping %s was answered", what)
    need(send(pad(ip(1, good, opts=b"\x01\x01\x01\0"))) == 1 and len(received()) == 1, "a ping with IP options")


def t_lan():
    for what, b, mine in (("to the LAN", ip(6, blob(40), LAN, bytes([10, 1, 2, 9])), 0), ("to 192.0.2.77", ip(17, blob(40), GUEST, bytes([192, 0, 2, 77])), 1),
                          ("to 192.0.2.255", ip(17, blob(40), GUEST, bytes([192, 0, 2, 255])), 1),
                          ("to all, from 192.0.2.1", ip(17, udp(520), GUEST, b"\xff" * 4), 1), ("to a group, from 192.0.2.1", ip(2, blob(8), GUEST, bytes([224, 0, 0, 1])), 1),
                          ("to 192.0.3.1, from 192.0.2.1", ip(17, udp(53), GUEST, bytes([192, 0, 3, 1])), 1), ("from 192.0.3.1 to all", ip(17, udp(520), bytes([192, 0, 3, 1]), b"\xff" * 4), 0),
                          ("for DHCP, from 192.0.2.1", ip(17, udp(67), GUEST, b"\xff" * 4), 0), ("for DHCP, from 0.0.0.0", ip(17, udp(67), bytes(4), b"\xff" * 4), 0),
                          ("for DHCP, with options", ip(17, udp(67), GUEST, b"\xff" * 4, opts=b"\1" * 40), 0), ("for DHCP, a later piece", ip(17, udp(67), GUEST, b"\xff" * 4, frag=3), 1),
                          ("over TCP, to port 67", ip(6, udp(67), GUEST, b"\xff" * 4), 1), ("that ends in its options", ip(17, b"", GUEST, b"\xff" * 4, opts=b"\1" * 40)[:56], 1)):
        if not mine or what != "to 192.0.2.77":
            b = b"\0\x11\x22\x33\x44\x55" + b[6:]
        need(send(b) == mine, "a packet %s: %s", what, "let out" if mine else "kept in")
    need(send(ether(0x86dd, blob(60), b"\x33\x33\0\0\0\1")) == 0 and send(ether(0x8137, blob(60))) == 1, "other protocols")
    need(send(blob(14)) == 0 and send(b"") == 0 and not received(), "very short frames")
    for what, b, bad in (("from 192.0.2.5", ip(6, blob(40), bytes([192, 0, 2, 5]), LAN), 1), ("to 192.0.2.5", ip(6, blob(40), LAN, bytes([192, 0, 2, 5])), 1),
                         ("the LAN's", ip(6, blob(40), LAN, LAN), 0), ("ARP's, about 192.0.2.254", arp(1, LAN, HOST), 1), ("ARP's, from 192.0.2.254", arp(2, HOST, LAN), 1),
                         ("ARP's, the LAN's", arp(1, LAN, LAN), 0), ("IPv6's", ether(0x86dd, blob(60)), 0), ("short", b"\0" * 41, 0)):
        at = page + PAGE - len(b)
        ctypes.memmove(at, b, len(b))
        need(lib.link_alien(at, len(b)) == bad, "from the LAN, %s: %s", what, "let in" if bad else "kept out")


def ask(port, answer=None, limit=20000):
    """a connection that isn't to become one: -> its end's .err, the SYNs it sent (when, to whom)"""
    c = lib.link_open(port)
    s, t0, syns = conn(c), clock.value, []
    while s.state != DEAD:
        tick()
        need(clock.value - t0 < limit, "asks for ever")
        for b in received():
            x = Seg(b, b[30:34])
            syns.append((clock.value - t0, b[30:34], x))
            if answer:
                send(answer(x))
    err = s.err
    lib.link_close(c)
    tick()
    need(s.state == FREE and not received(), "what comes after a connection that never was")
    return err, syns


def t_ends():
    send(arp(1, GUEST, HOST)), received()
    err, syns = ask(514, lambda x: tcp(514, x.sport, 0, x.seq + 1, RST | ACK, 0))
    need(err == REFUSED and len(syns) == 1, "refused: %d, %d SYNs", err, len(syns))
    # the guest has said a LAN's address, and answers from none of them
    send(arp(1, LAN, bytes([10, 1, 2, 1])))
    err, syns = ask(514)
    need(err == SILENT and [x[1] for x in syns] == [GUEST, LAN, GUEST] * 2 + [GUEST], "unanswered: %d, %s", err, [x[1].hex() for x in syns])
    need([x[0] for x in syns] == [1 + 1000 * k for k in range(7)] and len({x[2].seq for x in syns}) == 1, "SYNs at %s", [x[0] for x in syns])
    # it answers at its LAN address, once asked there
    g = Guest(514, blob(3000), b"hello", addr=LAN)
    c = lib.link_open(514)
    s, n = conn(c), 0
    while s.state != OPEN:
        tick()
        for b in received():
            if b[30:34] == LAN:
                g.take(Seg(b, LAN), clock.value)
                for q in g.q:
                    send(q)
                g.q = []
        n += 1
        need(n < 3000, "doesn't find the guest's other address")
    lib.link_close(c)
    tick()
    need([Seg(b, LAN).flags for b in received()] == [RST | ACK], "given up: a reset")
    # broken off in the middle; a reset from nowhere near isn't one
    send(arp(1, GUEST, HOST)), received()
    g, c = Guest(514, blob(100)), lib.link_open(514)
    s = conn(c)
    for _ in range(50):
        tick()
        for b in received():
            g.take(Seg(b), clock.value)
        g.step(clock.value)
        for q in g.q:
            send(q)
        g.q = []
    need(s.state == OPEN and s.got == 100, "open: %d, %d bytes", s.state, s.got)
    send(tcp(514, g.peer, g.isn + 101 - 5, 0, RST, 0)), send(tcp(514, g.peer, g.isn + 101 + 70000, 0, RST, 0))
    need(s.state == OPEN, "a reset from nowhere")
    send(tcp(514, g.peer, g.isn + 101, 0, RST, 0))
    need(s.state == DEAD and s.err == RESET, "a reset")
    lib.link_close(c)
    tick()
    need(not received(), "an answer to a reset")
    # strays get a reset, resets get nothing
    send(tcp(514, 700, 1000, 2000, ACK, 100))
    r = Seg(received()[0])
    need((r.flags, r.seq, r.ack, r.sport, r.dport) == (RST, 2000, 0, 700, 514), "a stray's answer: %r", vars(r))
    send(tcp(514, 700, 1000, 0, SYN | FIN, 100, b"abc"))
    r = Seg(received()[0])
    need((r.flags, r.seq, r.ack) == (RST | ACK, 0, 1005), "a SYN's answer: %r", vars(r))
    send(tcp(514, 700, 1000, 2000, RST, 100))
    need(not received(), "an answer to a stray reset")


def t_ports():
    cs = [lib.link_open(514) for _ in range(9)]
    need(all(cs[:8]) and not cs[8], "eight connections at once, and no ninth")
    ports = [conn(c).lport for c in cs[:8]]
    need(ports == [(ports[0] - 512 - k) % 512 + 512 for k in range(8)], "ports %s", ports)
    for c in cs[:8]:
        lib.link_close(c)
    tick()
    need(not received(), "words about connections nobody asked for yet")
    seen = set()
    for _ in range(512):
        c = lib.link_open(514)
        seen.add(conn(c).lport)
        lib.link_close(c)
        tick()
    need(seen == set(range(512, 1024)), "%d ports, %d to %d", len(seen), min(seen), max(seen))
    received()


def t_streams():
    cases = 0
    for n in (0, 1, 2, 3, 1459, 1460, 1461, 2919, 2920, 2921, 10000, 61440, 65535, 65536, 262143, 262144, 262145, 1048577):
        for back in (0, 1, 1460, 70001):
            a = blob(n)
            _, again, ms = talk(Guest(514, blob(back), a), a)
            need(not again, "%d bytes: something sent again for nothing", n)
            cases += 1
    for kw in (dict(mss=None), dict(mss=64), dict(mss=536), dict(mss=9000), dict(window=1), dict(window=100), dict(window=1460), dict(window=2000, reads=300),
               dict(window=4096, reads=50), dict(reads=700), dict(half=True), dict(isn=MASK - 500), dict(isn=MASK), dict(delack=200)):
        n = 3000 if kw.get("window", 9999) < 2000 else 100000
        a = blob(n)
        talk(Guest(514, blob(150000), a, **kw), a)
        talk(Guest(514, blob(50000), a, **kw), a, chunk=3000, reads=2000)
        cases += 2
    for iss in (MASK, MASK - 1, MASK - 70000, 0, 0x7fffffff, 0x7fffff00):
        a = blob(200000)
        talk(Guest(514, blob(200000), a, isn=iss ^ MASK), a, iss=iss)
        cases += 1
    return "%d streams" % cases


def t_prompt():
    """a little that is given while something is on its way waits, or with .prompt goes at once"""
    for prompt in (0, 1):
        g, c = Guest(514, delack=1 << 40), lib.link_open(514)
        s = conn(c)
        s.prompt = prompt
        while s.state != OPEN:
            tick()
            for b in received():
                g.take(Seg(b), clock.value)
            for q in g.q:
                send(q)
            g.q = []
        received()
        came = []
        for k in range(3):
            lib.link_put(c, blob(8), 8)
            for _ in range(3):
                tick()
                came += [(clock.value, len(Seg(b).data)) for b in received() if Seg(b).data]
        need([n for _, n in came] == [8] * (3 if prompt else 1), "%s: pieces of %s", "prompt" if prompt else "as a rule", [n for _, n in came])
        send(tcp(514, s.lport, g.isn + 1, s.iss + 1 + 8 * len(came), ACK, 60000))
        tick()
        need([len(Seg(b).data) for b in received()] == ([] if prompt else [16]), "what waited")
        lib.link_close(c)
        tick()
        received()


def t_bad_wire():
    again = 0
    for k in range(60):
        p = dict(lose=random.choice((0, .01, .05, .2)), twice=random.choice((0, .05, .3)), late=random.choice((0, .1, .5)), delay=random.choice((0, 0, 2, 20)))
        a = blob(random.randrange(0, 120000))
        g = Guest(514, blob(random.randrange(0, 120000)), a, window=random.choice((3000, 20000, 61440)), reads=random.choice((500, 1 << 30)), half=random.random() < .3,
                  isn=random.choice((None, MASK - 1000)))
        again += talk(g, a, Wire(**p), Wire(**p), iss=random.choice((None, MASK - 1000)), limit=3000000, chunk=random.choice((None, 5000)), reads=random.choice((None, 5000)))[1]
    need(again > 50, "only %d times something sent again", again)
    return "%d times something was sent again" % again


def t_spoilt():
    """frames of another connection's, spoilt, while one goes on that must not notice"""
    n = 0

    def fix(b):
        ihl = (b[14] & 15) * 4
        if len(b) < 14 + ihl or ihl < 20:
            return b
        b = bytearray(b)
        b[24:26] = b"\0\0"
        b[24:26] = struct.pack(">H", csum(bytes(b[14:14 + ihl])))
        end = 14 + struct.unpack(">H", b[16:18])[0]
        at = 14 + ihl
        if at + 20 <= end <= len(b) and b[23] == 6:
            b[at + 16:at + 18] = b"\0\0"
            t = bytes(b[at:end])
            b[at + 16:at + 18] = struct.pack(">H", csum(bytes(b[26:34]) + struct.pack(">HH", 6, len(t)) + t))
        return bytes(b)

    other = lib.link_open(514)
    o = conn(other)

    def spoil(b):
        nonlocal n
        if random.random() < .5:
            return
        b = bytearray(b)
        b[36:38] = struct.pack(">H", o.lport)                     # for the other connection
        if random.random() < .5:
            b[38:42] = struct.pack(">I", (o.irs + o.got + random.choice((0, 1, 1, 1, 2, -5, 70000))) & MASK)
            b[42:46] = struct.pack(">I", (o.iss + 1 + o.una + random.choice((0, 0, 1, 5))) & MASK)
        for _ in range(random.randrange(0, 4)):
            b[random.choice((random.randrange(12, len(b)), random.randrange(14, 56)))] = random.randrange(256)
        if random.random() < .2:
            b = b[:random.randrange(len(b))]
        if random.random() < .9 and len(b) >= 34:
            b = fix(b)
        b = bytes(b)
        if len(b) >= 38 and b[36:38] == struct.pack(">H", spoil.port) and b[23] == 6:
            return                                                # (it would be for the one that goes on)
        send(b)
        n += 1

    for k in range(40):
        a = blob(60000)
        c0 = lib.link_open(514)                                   # (to know the next one's port)
        spoil.port = (conn(c0).lport - 1 - 512) % 512 + 512
        lib.link_close(c0)
        tick()
        talk(Guest(514, blob(60000), a), a, spoil=spoil)
        if o.state == DEAD:
            lib.link_close(other)
            tick(), received()
            other = lib.link_open(514)
            o = conn(other)
    lib.link_close(other)
    tick(), received()
    return "%d spoilt frames" % n


def t_wait():
    c = lib.link_open(514)
    s = conn(c)
    t = time.perf_counter()
    lib.link_wait(c, s.news, 30)
    t1 = time.perf_counter() - t
    lib.link_wait(c, s.news - 1 & MASK, 5000)
    t2 = time.perf_counter() - t - t1
    need(.015 < t1 < 1 and t2 < .5, "waits of %.3f and %.3f s", t1, t2)
    lib.link_close(c)
    tick(), received()


def datagram(sport, dport, data, src=GUEST, good=True, length=None):
    """UDP's header and the data.  good: with its checksum; None: without one"""
    n = 8 + len(data) if length is None else length
    b = struct.pack(">HHHH", sport, dport, n, 0) + data
    s = csum(src + HOST + struct.pack(">HH", 17, n) + b[:n]) or 0xffff
    return b[:6] + struct.pack(">H", 0 if good is None else s if good else s ^ 0x100) + b[8:]


def pieces(b, ident, size=1480, src=GUEST):
    """the frames of one datagram"""
    return [pad(ip(17, b[k:k + size], src, frag=(0x2000 if k + size < len(b) else 0) | k >> 3, ident=ident)) for k in range(0, len(b), size)]


def question():
    """what the server gets now: (its ud_t, the port, what it says) or None"""
    u = lib.link_udp(0)
    if not u:
        return None
    q = Ud.from_address(u)
    need(q.len <= UD_ROOM - 8, "a question of %d bytes", q.len)
    return q, struct.unpack("<H", struct.pack(">H", q.to))[0], ctypes.string_at(u + UD_DATA, q.len)


def answer(q, data):
    ctypes.memmove(ctypes.addressof(q) + UD_ADATA, data, len(data))
    q.alen = len(data)
    lib.link_answer()


def answered(frames, guest=GUEST):
    """the datagrams in frames, put together: [(from port, to port, data)]; and every piece is right"""
    out, parts, ids = [], {}, []
    for b in frames:
        h = b[14:34]
        need(h[0] == 0x45 and csum(h) == 0 and h[8:10] == b"\x40\x11" and h[12:16] == HOST and h[16:20] == guest, "a datagram's header: %s", h.hex())
        n, ident, frag = struct.unpack(">HHH", h[2:8])
        need(len(b) == max(60, 14 + n) and not any(b[14 + n:]) and not frag & 0xc000, "IP's length %d in a frame of %d, %04x", n, len(b), frag)
        d, at = b[34:14 + n], (frag & 0x1fff) << 3
        need(not frag & 0x2000 or len(d) == 1480, "a piece of %d bytes that isn't the last", len(d))
        if not at:
            need(ident not in ids, "the number %d again", ident)
            ids.append(ident)
            parts[ident] = b""
        need(len(parts[ident]) == at, "a piece for %d after %d bytes", at, len(parts[ident]))
        parts[ident] += d
        if not frag & 0x2000:
            whole = parts[ident]
            sp, dp, n, c = struct.unpack(">HHHH", whole[:8])
            need(n == len(whole) and c == 0, "UDP's header: %s", whole[:8].hex())
            out.append((sp, dp, whole[8:]))
    return out


def t_udp():
    send(arp(1, GUEST, HOST)), received()
    ident = 1000
    need(question() is None and not lib.link_pending(), "a question before there is one")
    sizes = list(range(0, 60)) + [1471, 1472, 1473, 1479, 1480, 1481, 2952, 2953, 8192, 8400, 9207, 9208]
    for n in sizes:
        for size in {1480, random.randrange(1, 180) * 8}:
            data, port = blob(n), random.choice((111, 2049))
            ps = pieces(datagram(999, port, data, good=random.choice((True, True, None))), ident, size)
            way = random.randrange(4)
            if way == 1:
                ps.reverse()
            elif way == 2:
                random.shuffle(ps)
            elif way == 3:
                ps = ps + random.sample(ps[:-1], len(ps) // 3)
                random.shuffle(ps)
                ps = ps + [ps[0]] if len(set(ps)) == 1 and len(ps) > 1 else ps
            ident += 1
            for b in ps:
                need(send(b) == 1, "a datagram for B2R was let out")
            q = question()
            need(q is not None, "%d bytes in pieces of %d, way %d: nothing comes", n, size, way)
            need(q[1] == port and q[2] == data, "%d bytes in pieces of %d, way %d: %d others for port %d", n, size, way, len(q[2]), q[1])
            need(lib.link_pending() == 1 and ctypes.addressof(question()[0]) == ctypes.addressof(q[0]), "it isn't pending")
            tick()
            need(not received(), "an answer before there is one")
            back = blob(random.choice((1, 24, 1471, 1472, 1473, 8292, 9208)))
            answer(q[0], back)
            tick()
            need(answered(received()) == [(port, 999, back)], "the answer of %d bytes", len(back))
            need(question() is None and not lib.link_pending(), "something is left")
            # repeats of its pieces after that make no second one (but a whole one is asked again)
    # not answered: nothing goes out, and the next one's turn comes
    for k in range(3):
        send(pieces(datagram(999, 2049, b"no answer %d" % k), ident + k)[0])
    ident += 3
    for k in range(3):
        q = question()
        need(q and q[2] == b"no answer %d" % k, "their order")
        q[0].alen = 0
        lib.link_answer()
    tick()
    need(not received() and question() is None, "an answer where there is none")
    # young for 2 ms
    send(pieces(datagram(999, 2049, b"slow"), ident)[0])
    for k in range(5):
        tick(1)
        need(lib.link_pending() == (1 if k < 2 else 0), "pending after %d ms", k + 1)
    answer(question()[0], b"late")
    tick()
    need(answered(received()) == [(2049, 999, b"late")], "a late answer")
    # what isn't right
    good = blob(3000)
    for what, ps in (("a wrong checksum", pieces(datagram(999, 2049, good, good=False), 1)), ("a length too long", pieces(datagram(999, 2049, good, length=3009), 2)),
                     ("a length too short", pieces(datagram(999, 2049, good, length=7), 3)), ("no header", pieces(b"1234567", 4)), ("too many bytes", pieces(datagram(999, 2049, blob(9209)), 5)),
                     ("an odd piece", [ip(17, datagram(999, 2049, good)[:1481], frag=0x2000, ident=6), ip(17, datagram(999, 2049, good)[1480:], frag=185, ident=6)]),
                     ("a hole", [p for k, p in enumerate(pieces(datagram(999, 2049, good), 7)) if k != 1]), ("no end", pieces(datagram(999, 2049, good), 8)[:2]),
                     ("two ends", pieces(datagram(999, 2049, good), 9)[1:] + [ip(17, good[:100], frag=100, ident=9)] + pieces(datagram(999, 2049, good), 9)[:1]),
                     ("bytes after the end", [ip(17, good[:80], frag=0x2000 | 400, ident=10)] + pieces(datagram(999, 2049, good), 10)),
                     ("pieces of two", pieces(datagram(999, 2049, good), 11)[:1] + pieces(datagram(999, 2049, good), 12)[1:]),
                     ("pieces of two machines", pieces(datagram(999, 2049, good), 13)[:1] + pieces(datagram(999, 2049, good), 13, src=LAN)[1:])):
        for b in ps:
            need(send(b) == 1, "%s was let out", what)
        need(question() is None, "%s: it comes through", what)
        need(not received(), "%s: answered", what)
        tick(1100)
    # a length shorter than what came: the rest isn't his
    send(pieces(datagram(999, 2049, b"short" + b"x" * 7, length=13), 20)[0])
    q = question()
    need(q[2] == b"short", "more than UDP's length: %r", q[2])
    answer(q[0], b"ok"), tick(), received()
    # too old to go with the new ones of the same number
    a, b = datagram(999, 2049, blob(3000)), datagram(999, 2049, blob(3000), good=None)
    send(pieces(a, 21)[0]), tick(1500)
    for x in pieces(b, 21)[1:]:
        send(x)
    need(question() is None, "an old piece in a new datagram")
    tick(1500)
    for x in pieces(b, 21):
        send(x)
    q = question()
    need(q[2] == b[8:], "a number again")
    answer(q[0], b"ok"), tick(), received()
    # several at once, their pieces mixed
    many = [datagram(900 + k, 2049, struct.pack(">I", k) + blob(random.randrange(20, 8200))) for k in range(20)]
    mixed = [p for k, d in enumerate(many) for p in pieces(d, 100 + k)]
    random.shuffle(mixed)
    for x in mixed:
        send(x)
    got = []
    while (q := question()) is not None:
        got.append(q[2])
        answer(q[0], q[2][:4] + blob(8200))
    need(sorted(got) == sorted(d[8:] for d in many), "%d of 20 at once", len(got))
    frames = []                                                   # (their answers are more than the queue takes)
    for _ in range(10):
        tick()
        frames += received()
    need([x[2][:4] for x in answered(frames)] == [g[:4] for g in got], "20 answers")


def call(xid, proc=6, more=b""):
    return struct.pack(">6I", xid, 0, 2, 100003, 2, proc) + more


def t_again():
    """a question asked again: RPC's number says so"""
    a = call(77, more=blob(100))
    send(pieces(datagram(1023, 2049, a), 1)[0])
    q = question()
    for k in range(3):
        send(pieces(datagram(1023, 2049, a), 2 + k)[0])
    back = blob(3000)
    answer(q[0], back)
    need(question() is None, "a question twice")
    tick()
    need(answered(received()) == [(2049, 1023, back)], "one answer")
    for k in range(3):                                            # the answer was lost
        tick(1000)
        send(pieces(datagram(1023, 2049, a), 10 + k)[0])
        send(pieces(datagram(1023, 2049, a), 20 + k)[0])          # (twice at once: one answer)
        need(question() is None, "it was answered")
        tick()
        need(answered(received()) == [(2049, 1023, back)], "the same answer again")
    for what, b, port in (("another number", call(78, more=a[24:]), 1023), ("another procedure", call(77, 8, a[24:]), 1023), ("another port", a, 1022)):
        send(pieces(datagram(port, 2049, b), 30)[0])
        q = question()
        need(q is not None and q[2] == b, "%s: not a new question", what)
        answer(q[0], b"new"), tick(), received()
    tick(60001)
    send(pieces(datagram(1023, 2049, a), 31)[0])
    need(question() is not None, "after a minute")
    answer(question()[0], b"then"), tick(), received()
    for k in range(100):                                          # its place goes to others in the end
        send(pieces(datagram(1023, 2049, call(1000 + k)), 40 + k)[0])
        answer(question()[0], b"%d" % k), tick()
        need(answered(received()) == [(2049, 1023, b"%d" % k)], "number %d", k)
    for k in (99, 69, 68):
        send(pieces(datagram(1023, 2049, call(1000 + k)), 200 + k)[0])
        tick()
        have = answered(received())
        need(have == ([(2049, 1023, b"%d" % k)] if k >= 69 else []), "of 100, number %d again: %r", k, have)
    q = question()
    need(q[2] == call(1068), "what was forgotten is new")
    answer(q[0], b"new"), tick(), received()


def t_nobody():
    """a port where nobody is"""
    for port, n in ((7, 0), (53, 30), (2048, 1000), (112, 1472)):
        b = pieces(datagram(1500, port, blob(n)), 5)[0]
        need(send(pad(b)) == 1, "let out")
        r = received()
        need(len(r) == 1 and csum(r[0][14:34]) == 0 and r[0][23] == 1, "no word about port %d", port)
        m = r[0][34:34 + 8 + 28]
        need(m[:2] == b"\3\3" and csum(m) == 0 and m[4:8] == bytes(4) and m[8:] == b[14:42], "what is said about port %d: %s", port, m.hex())
        need(struct.unpack(">H", r[0][16:18])[0] == 20 + 36, "its length")
        need(question() is None, "a question for port %d", port)
    for b in pieces(datagram(1500, 7, blob(3000)), 6):
        send(b)
    need(not received() and question() is None, "about a port, in pieces")


def t_udp_spoilt():
    """pieces with bytes changed: nothing is read past a frame, and what is right comes through"""
    n = through = 0
    for k in range(6000):
        good = datagram(1000, 2049, call(5000 + k, more=blob(random.randrange(0, 5000))))
        ps, bad = pieces(good, 2 * k & 0xffff), pieces(datagram(1001, 2049, call(5000 + k, more=blob(random.randrange(0, 9000)))), 2 * k + 1 & 0xffff)
        for j, b in enumerate(bad):
            b = bytearray(b)
            for _ in range(random.randrange(0, 4)):
                b[random.choice((random.randrange(14, len(b)), random.randrange(14, 42)))] = random.randrange(256)
            b[18:20] = struct.pack(">H", 2 * k + 1 & 0xffff)      # (not the good one's number)
            if random.random() < .1:
                b = b[:random.randrange(len(b))]
            if len(b) >= 34 and random.random() < .9 and b[14] & 15 >= 5 and len(b) >= 14 + (b[14] & 15) * 4:
                b[24:26] = b"\0\0"
                b[24:26] = struct.pack(">H", csum(bytes(b[14:14 + (b[14] & 15) * 4])))
            bad[j] = bytes(b)
            n += 1
        mix = ps + bad
        random.shuffle(mix)
        for b in mix:
            if len(b) < 34 or b[26:30] != GUEST or b[30:34] != HOST or b[23] != 17:
                continue                                          # (what isn't for here has its own tests)
            send(b)
        seen = False
        while (q := question()) is not None:
            if q[2] == good[8:]:
                seen = True
            else:
                through += 1
            answer(q[0], b"ok")
        need(seen, "a datagram that was right didn't come")
        tick(300), received()
    return "%d pieces spoilt, %d datagrams of them looked right" % (n, through)


def t_server_waits():
    """the server's thread sleeps until a question comes, or somebody wakes it"""
    import threading
    got = []
    t = time.perf_counter()
    need(lib.link_udp(30) is None and .01 < time.perf_counter() - t < 1, "waits for nothing")

    def server():
        u = lib.link_udp(5000)
        got.append((time.perf_counter(), u))
    for wake in (False, True):
        th = threading.Thread(target=server)
        th.start()
        time.sleep(.05)
        t = time.perf_counter()
        if wake:
            lib.link_wake()
        else:
            send(pieces(datagram(1000, 2049, call(1)), 1)[0])
        th.join()
        at, u = got.pop()
        need(at - t < .5 and (u is None) == wake, "woken after %.3f s: %s", at - t, u)
        if u:
            answer(Ud.from_address(u), b"good morning"), tick(), received()


def speed():
    """the protocol's own speed: full segments for a guest that only says it has them"""
    total, buf = 32 << 20, ctypes.create_string_buffer(1 << 20)
    c = lib.link_open(514)
    s = conn(c)
    tick()
    syn = Seg(received()[0])
    send(tcp(514, syn.sport, 5000, syn.seq + 1, SYN | ACK, 61440, b"", struct.pack(">BBH", 2, 4, 1460)))
    sent = have = 0
    t = took = 0.0
    while have < total:
        t = time.perf_counter()
        if sent < total:
            sent += lib.link_put(c, buf, min(len(buf), total - sent))
        tick()
        took += time.perf_counter() - t
        while True:
            e = lib.link_rx_peek()
            if not e:
                break
            have += U.from_address(e).value - 58
            lib.link_rx_pop()
        send(tcp(514, syn.sport, 5001, syn.seq + 1 + have, ACK, 61440))
    lib.link_close(c)
    tick(), received()
    return "%d MB/s (its checksums and an FCS made a bit at a time)" % (total / took / 1e6)


def main():
    random.seed(SEED)
    bad = 0
    for t in (t_arp, t_ping, t_lan, t_udp, t_again, t_nobody, t_udp_spoilt, t_server_waits, t_ends, t_ports, t_prompt, t_streams, t_bad_wire, t_spoilt, t_wait, speed):
        t0 = time.time()
        try:
            r = t()
            print("%-12s ok%s  (%.1f s)" % (t.__name__[2:] if t.__name__[:2] == "t_" else t.__name__, ": " + r if r else "", time.time() - t0), flush=True)
        except Bad as e:
            bad += 1
            print("%-12s FAILED: %s" % (t.__name__[2:] if t.__name__[:2] == "t_" else t.__name__, e), flush=True)
            received()
    return bad


if __name__ == "__main__":
    sys.exit(main())
