"""The Onyx's boards, tested without the emulator.

    python -I -X utf8 test/onyxtest.py [build\\onyxtest.dll] [SEED [TEST... | K/N]]      (build.ps1 -Test)

K/N: every Nth test, from the Kth on: N of them at once are the whole suite (1/4, 2/4, 3/4, 4/4).


The modules of the CPU board and the Ebus (sys/ip19.asm), of the IO4 (sys/io4.asm, s1scsi.asm,
epcnet.asm), of the graphics adapter (sys/fcg.asm), of the system controller (sys/sysctlr.asm) and of
the clock (sys/ds1216.asm) are loaded as a DLL (test/onyxtest.asm), and this program is all that is
around them: the CPUs, as the core calls the bus, the disks, the wire, the graphics pipe.  The rules it
checks against are written down again here, from docs/ip19.md.

  - the Ebus: interrupts to a CPU, a group and all, the levels and the pins; which board is where;
    addresses nobody has; a doubleword's store is one, and a word's to a register's first half counts;
  - the bus clock and its comparator, on the CPUs' cycles and on the host's time;
  - a CPU that goes round an idle loop, with made-up programs: what is left out of its turns may
    change nothing;
  - the IO4: its windows, a missing adapter, DMA where there is no memory, its map RAM;
  - the EPC: each source's interrupt once, the clock chip against Python's calendar, the NVRAM, the
    flash, the serial ports, the parallel port, the Ethernet with its own loopback and with a wire;
  - the S1 and its WD33C95As with a program written here: data both ways through page lists, a short
    data phase, a target that isn't there;
  - the graphics adapter: the stream against a model of it, input and output DMA, a context switch,
    the interrupts, the packer against a model of it;
  - IRIX 6.5's graphics driver: its search of the textures (sys/irixfix.asm) changed where it is found, as
    the driver sets the adapter up, and nothing else (what the new words do: test/r4k/texlists.py); and that
    driver's wake-ups, at the same moment (test/r4k/wakes.py);
  - IRIX 6.5's file monitor: the kernel's opening of it changed likewise, and what the new words do;
  - the system controller: the arbitration, questions, commands.
"""
import calendar
import ctypes
import datetime
import os
import random
import re
import struct
import sys
import threading
import traceback

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "test", "r4k"))
import texlists
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build", "onyxtest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
rnd = random.Random(SEED)
dll = ctypes.CDLL(DLL)
dll.cpu_init(0)                                                 # (sys/hostcpu.asm; B2R_CPU=v3: without AVX-512)
k32 = ctypes.WinDLL("kernel32", use_last_error=True)
P, U32, U64, I32 = ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint64, ctypes.c_int32
k32.VirtualAlloc.argtypes, k32.VirtualAlloc.restype = [P, ctypes.c_size_t, U32, U32], P
k32.VirtualFree.argtypes = [P, ctypes.c_size_t, U32]
CB = ctypes.CFUNCTYPE(U64, U64, U64, U64, U64)
M32, M64 = (1 << 32) - 1, (1 << 64) - 1

for name, res, args in (
        ("ip19_setup", None, []), ("node_init", None, [P, U32, P]), ("node_tick", None, [P]),
        ("node_bus_read", I32, [P, U64, U32, P]), ("node_bus_write", I32, [P, U64, U32, U32, U64]),
        ("mt19_bus_read", I32, [P, U64, U32, P]), ("mt19_bus_write", I32, [P, U64, U32, U32, U64]), ("wg_hand", None, [P]),
        ("wg_flush", I32, [P]),
        ("mt_pins", None, [P]), ("posts_cpu", U64, [P, U64, P]), ("posts_int", None, [U32, U64, P]),
        ("mt19_woke", None, []), ("mt19_find", I32, [U32]), ("cues_none", None, []), ("park_cue", None, [U32]),
        ("ip19_int", None, [U32]), ("ip19_rtc", U64, [P]), ("ip19_due", U64, []),
        ("ip19_dma_in", None, [U64, P, U32, U32]), ("ip19_dma_out", U32, [U64, P, U32, U32]),
        ("io4_reset", None, []), ("io4_tick_all", None, []), ("io4_due", U64, []), ("epc_line", None, [U32, U32]),
        ("io4_flash_load", None, [P, U32]), ("io4_duart_rx", U32, [P, U32, U32, U32]), ("io4_map", U64, [U64, U32]),
        ("ip19_run", U32, [U32, U32]), ("ip19_irixfix_kernel", None, []), ("fcg_reset", None, [U32, U32]), ("fcg_gef_int", None, [U32]), ("rtc_init", None, [U32, U32, U32, U32, U32])):
    f = getattr(dll, name)
    f.restype, f.argtypes = res, args
# those that work on a pipe have it in rbp: called through a few bytes of code (in_pipe)
(R4K_SIZE, R4K_NOW, R4K_CP0, R4K_COUNT_BASE, NODE_SIZE, NODE_CPU, NODE_PINS, PIPE_SIZE, PIPE_PART, PIPE_PART_END,
 PIPE_EEPROM, PK_SO, PK_DIR, PK_END, PK_DS, R4K_PC, R4K_REGS, R4K_FPR, R4K_MODE, R4K_INT_REQ, R4K_EXC, R4K_WROTE, R4K_TRACE_LEFT,
 R4K_TRACE_FN, R4K_TIMER_AT, CTX_CPU, R4K_RAM, R4K_RAM_SIZE, R4K_XMODE, R4K_WIN_VA, R4K_WIN_REC, PG_REC, R4K_DPROBE, R4K_DTLB,
 DTLB_N, R4K_INT_PINS, R4K_TIMER_ON, R4K_COUNT_SRC, R4K_COUNT_SEEN, CTX_NDECODE,
 R4K_STAT_EXC, R4K_RAM_KSEG, PIPE_NO, PIPES_MAX, NODE_TID, NODE_DIRTY, R4K_POST_N) = (U32 * 47).in_dll(dll, "g_places")
#                                     (PIPE_PART: the MPG's and the FCG's; PIPE_NO: gfx/pipes.asm's g_pipe_no)

IP, CEL, CIPL0, IGRMASK, ILE, CIPL124 = (0x18000000 + r for r in (0x800, 0x828, 0x830, 0x838, 0x840, 0x850))
SPNUM, SENDINT, SYSCONFIG, HPIL, CERTOIP, ERTOIP = (0x18000000 + r for r in (0x008, 0x100, 0x200, 0x820, 0x908, 0x900))
WGDST, UCMD, UDATA, RTC, GATHER = 0x18000300, 0x18000400, 0x18000408, 0x18020000, 0x18300000
BOARDS = (2, 4, 6, 8, 9, 10)                                    # the CPU boards' slots, for four CPUs each
MAX_CPUS = 4 * len(BOARDS)
IO_EXTRA = 12                                                   # (what a device's read takes: BOARD_IO_EXTRA)
ALL = 0x7f
EPC, S1 = 0x10090000, 0x100c0000                                # the small windows with the window number 1
GFX = 0x100a0000
LARGE = 0x440000000                                             # the IO4's large windows with the number 1
GFX2, LARGE2 = 0x10120000, 0x480000000                          # (with three pipes: the second IO4's, number 2)
LEVEL = {"duart0": 0x41, "duart12": 0x42, "net": 0x43, "prof": 0x44, "pport": 0x45, "scsi0": 0x50, "scsi1": 0x51,
         "error": 0x60, "retrace": 0x71, "overrun": 0x72}
SOURCES = {"duart0": 0, "duart12": 1, "net": 2, "prof": 3, "pport": 5}


class Bad(Exception):
    pass


def need(ok, what, *args):
    if not ok:
        raise Bad(what % args if args else what)


def same(got, want, what, *args):
    if got != want:
        show = (lambda v: "%#x" % v if isinstance(v, int) and v > 9 else repr(v))
        raise Bad("%s: %s, not %s" % (what % args if args else what, show(got)[:300], show(want)[:300]))


def var(name, kind=U32):
    return kind.in_dll(dll, name)


class Memory:
    """pages with nothing around them"""

    def __init__(self, size, *used):
        self.size = size + 0x2000
        self.base = k32.VirtualAlloc(None, self.size, 0x2000, 1)
        self.at = self.base + 0x1000
        for a, b in used or ((0, size),):                       # (the parts used: the rest isn't there)
            need(k32.VirtualAlloc(self.at + a, b - a, 0x1000, 4), "no memory")

    def free(self):
        k32.VirtualFree(self.base, 0, 0x8000)


class Machine:
    """the Onyx: now is every CPU's cycle (its MasterClock)"""
    live = None

    def __init__(self, cpus=1, ram=1 << 22, pipes=0, hz=50_000_000, now=12345, host=False, mem=None, aso=-1, family=19):
        if Machine.live:
            Machine.live.free()
        Machine.live = self
        self.cpus, self.hz, self.now, self.calls, self.crash, self.family = cpus, hz, now, [], None, family
        self.threads(False)
        self.ram = Memory(ram)
        self.ram_size = ram
        self.prom = rnd.randbytes(1 << 16)
        self.promram = ctypes.create_string_buffer(self.prom, 1 << 16)
        self.cpu = [ctypes.create_string_buffer(R4K_SIZE + 64) for _ in range(cpus)]
        self.node = [ctypes.create_string_buffer(NODE_SIZE + 64) for _ in range(cpus)]
        self.cpuat = [ctypes.addressof(b) + (-ctypes.addressof(b) & 63) for b in self.cpu]
        self.nodeat = [ctypes.addressof(b) + (-ctypes.addressof(b) & 63) for b in self.node]
        self.pipe = [Memory(PIPE_SIZE, (PIPE_PART, PIPE_PART_END), (PIPE_NO, PIPE_NO + 4)) for _ in range(pipes)]
        for i, p in enumerate(self.pipe):
            U32.from_address(p.at + PIPE_NO).value = i
        self.arrays = []
        for p in self.pipe:                                     # (gfx/pipe.inc: an array's {u16 its pointer's place,
            for a in range(ctypes.addressof(var("g_arrays")), ctypes.addressof(var("g_arrays_end")), 8):    # u16, u32 its bytes})
                self.arrays.append(Memory(U32.from_address(a + 4).value))
                P.from_address(p.at + (U32.from_address(a).value & 0xffff)).value = self.arrays[-1].at
        nodes, gpipes = var("g_node", P * MAX_CPUS), var("g_pipes", P * PIPES_MAX)
        for i in range(MAX_CPUS):
            nodes[i] = None
        for i in range(PIPES_MAX):
            gpipes[i] = self.pipe[i].at if i < pipes else None
        var("g_ram_size", U64).value = mem or ram               # (mem: the size the boards are told of, more
                                                                # than the test's RAM: t_memory)
        for name, v in (("g_ncpus", cpus), ("g_prom_mask", (1 << 16) - 1), ("g_cpu_hz", hz), ("g_family", family),
                        ("g_dev_host", host), ("g_fcg", pipes > 0), ("g_npipes", pipes), ("g_net_on", 0), ("g_trace", 0), ("g_quit", 0),
                        ("g_aso", aso & M32), ("g_snd_trim", 0)):
            var(name).value = v
        var("g_ram", P).value, var("g_prom", P).value = self.ram.at, ctypes.addressof(self.promram)
        var("g_r4k_ctx", P).value = 0x77770000
        var("g_dev_now", U64).value = 0
        self.mac = bytes([2]) + rnd.randbytes(5)
        (ctypes.c_char * 32).in_dll(dll, "lance_idprom").raw = self.mac[::-1].ljust(32, b"\0")
        self.written, self.fifo, self.stale, self.out, self.tags = [], [[], []], [], bytearray(), 0
        self.plug = {}
        self.funcs = []
        names = ctypes.string_at(ctypes.addressof(ctypes.c_char.in_dll(dll, "g_names")), 4096).split(b"\0\0")[0].split(b"\0")
        table = (P * 64).in_dll(dll, "g_calls")
        for i, n in enumerate(names):
            self.funcs.append(CB(self.catch(n.decode())))
            table[i] = ctypes.cast(self.funcs[-1], P).value
        self.put_now()
        dll.ip19_setup()
        for i in range(cpus):
            nodes[i] = self.nodeat[i]
        for i in range(cpus):
            dll.node_init(self.nodeat[i], i, self.cpuat[i])
        dll.io4_reset()
        self.rtc0 = 0                                           # (the bus clock starts with the CPUs)
        self.setup_io4()

    def threads(self, on):
        """the bus callbacks a CPU has on a thread of its own (-M), or the one thread's"""
        var("g_mt").value = on
        self.bus_read, self.bus_write = (dll.mt19_bus_read, dll.mt19_bus_write) if on else (dll.node_bus_read, dll.node_bus_write)
        self.mt = on

    def own(self, cpu=None):
        """on threads: what comes next is on this CPU's own (None: the system's)"""
        if self.mt:
            for i, a in enumerate(self.nodeat):
                U32.from_address(a + NODE_TID).value = k32.GetCurrentThreadId() if i == cpu else 1

    def number(self, i):
        """CPU i's number on the Ebus: its board's slot, and which one it is there"""
        return BOARDS[i >> 2] << 2 | i & 3

    def regs(self, i):
        """CPU i's own configuration registers (EV_CONFIGREG)"""
        return 0x18008000 + BOARDS[i >> 2] * 0x800 + (i & 3) * 0x200

    def free(self):
        Machine.live = None
        for m in [self.ram] + self.pipe + self.arrays:
            m.free()

    # what the modules call
    def catch(self, name):
        def call(a, b, c, d):
            try:
                r = getattr(self, "on_" + name)(a, b, c, d) if hasattr(self, "on_" + name) else self.plug.get(name, lambda *_: 0)(a, b, c, d)
                return (r or 0) & M64
            except Exception as e:                              # (it goes on to the test that is running)
                self.crash = self.crash or e
                return 0
        return call

    def on_r4k_written(self, ctx, pa, n, _):
        same(ctx, 0x77770000, "the core's context")
        self.stale.append((pa, n & M32))

    def on_con_putc(self, c, *_):
        self.out.append(c & 255)

    def ok(self):
        if self.crash:
            e, self.crash = self.crash, None
            raise e

    # the CPUs' side
    def put_now(self):
        for a in self.cpuat:
            U64.from_address(a + R4K_NOW).value = self.now

    def adv(self, cycles, tick=True):
        self.now += cycles
        self.put_now()
        if tick:
            self.tick()

    def tick(self):
        self.own()
        for a in self.nodeat:
            dll.node_tick(a)
        dll.io4_tick_all()
        self.ok()

    def read(self, pa, words=2, cpu=0):
        """ld, or lw / a byte's word"""
        dst = (U32 * 4)(0x11111111, 0x22222222, 0x33333333, 0x44444444)
        self.own(cpu)
        self.lat = self.bus_read(self.nodeat[cpu], pa, words, dst)
        self.ok()
        if self.lat < 0:
            return None
        same(list(dst)[words:], [0x11111111, 0x22222222, 0x33333333, 0x44444444][words:], "words not asked for")
        return dst[0] << 32 | dst[1] if words == 2 else dst[0]

    def write(self, pa, v, cpu=0):
        """sd: two words, as the core gives them"""
        self.own(cpu)
        self.bus_write(self.nodeat[cpu], pa, v >> 32 & M32, 15, self.now)
        self.bus_write(self.nodeat[cpu], pa + 4, v & M32, 15, self.now)
        self.ok()

    def sw(self, pa, v, cpu=0, be=15):
        self.own(cpu)
        self.bus_write(self.nodeat[cpu], pa, v & M32, be, self.now)
        self.ok()

    def pins(self, cpu=0):
        if self.mt:                                             # (as its thread does before it runs on)
            self.own(cpu)
            dll.mt_pins(self.nodeat[cpu])
        return U32.from_address(self.nodeat[cpu] + NODE_PINS).value

    def ip(self, cpu=0):
        return self.read(IP + 8, cpu=cpu) << 64 | self.read(IP, cpu=cpu)

    def took(self, level, cpu=0):
        """whether the level came since the last time, and it is taken"""
        on = self.ip(cpu) >> level & 1
        if on:
            self.write(CIPL0, level, cpu)
        return on

    def setup_io4(self):
        """as the IO4 PROM and IRIX set it up: window number 1, every source with its level, to CPU 0; with three
        pipes the master in slot 11, and the second IO4, in slot 3, window number 2"""
        self.cfg = 0x18008000 + (11 if len(self.pipe) > 2 else 3) * 0x800
        self.cfg2 = 0x18008000 + 3 * 0x800 if len(self.pipe) > 2 else None
        me = self.read(SPNUM)
        for cfg, n in ((self.cfg, 1), (self.cfg2, 2)):
            if cfg:
                self.write(cfg + 8 * 0, n)
                self.write(cfg + 8 * 1, n)
                self.write(cfg + 8 * 3, LEVEL["error"] << 8 | me)
                self.write(cfg + 8 * 0x11, 2)
        for name, n in SOURCES.items():
            self.write(EPC + 0xa118 + 8 * n, LEVEL[name] << 8 | me)
        for ch in range(2):
            self.write(S1 + 0x7000 + 8 * ch, LEVEL["scsi%d" % ch] << 8 | me)
        self.write(ILE, 1)

    def imset(self, *names):
        self.write(EPC + 0xa108, sum(1 << SOURCES[n] for n in names))

    # memory: the guest's byte a is the host's a ^ 3
    def get(self, pa, n):
        a, e = pa & ~3, pa + n + 3 & ~3
        w = ctypes.string_at(self.ram.at + a, e - a)
        return struct.pack(">%dI" % (len(w) // 4), *struct.unpack("<%dI" % (len(w) // 4), w))[pa - a:pa - a + n]

    def put(self, pa, data):
        a, e = pa & ~3, pa + len(data) + 3 & ~3
        b = bytearray(self.get(a, e - a))
        b[pa - a:pa - a + len(data)] = data
        ctypes.memmove(self.ram.at + a, struct.pack("<%dI" % (len(b) // 4), *struct.unpack(">%dI" % (len(b) // 4), b)), len(b))

    def word(self, pa):
        return U32.from_address(self.ram.at + pa).value

    def put_word(self, pa, v):
        U32.from_address(self.ram.at + pa).value = v & M32

    def rtc(self):
        """the bus clock as it must be"""
        return (self.now - self.rtc0) * ((10 ** 12 // 21000 << 32) // self.hz) >> 32

    def us(self, us):
        self.adv(int(us * self.hz / 1e6))


# ── the Ebus ────────────────────────────────────────────────────────────────────────────────────
def t_interrupts(threads=False):
    for cpus, steps in ((1, 1500), (2, 1500), (4, 1500), (6, 700), (8, 1500), (MAX_CPUS, 700)):
        m = Machine(cpus)
        m.threads(threads)
        num = [m.number(i) for i in range(cpus)]
        want = [{"ip": 0, "cel": 0, "ile": 1 if i == 0 else 0, "igr": 0} for i in range(cpus)]
        for i in range(cpus):
            same(m.read(SPNUM, cpu=i), num[i], "CPU %d's number", i)
        for step in range(steps):
            c = rnd.randrange(cpus)
            w = want[c]
            what = rnd.choice(("int", "int", "int", "dev", "cel", "ile", "igr", "clear", "clear", "ip"))
            if what in ("int", "dev"):
                level, dest = rnd.randrange(128), rnd.choice([ALL, rnd.randrange(64), 0x40 | rnd.randrange(16), 0x40 | rnd.randrange(64)] + num)
                if what == "int":
                    m.write(SENDINT, level << 8 | dest, c)
                else:
                    m.own()
                    dll.ip19_int(level << 8 | dest | rnd.getrandbits(16) << 16)
                for i in range(cpus):
                    if dest == ALL or (want[i]["igr"] >> (dest & 15) & 1 if dest & 0x40 else dest == num[i]):
                        want[i]["ip"] |= 1 << level
            elif what == "clear":
                v = rnd.choice([rnd.randrange(128)] + [l for l in range(128) if w["ip"] >> l & 1])
                m.write(CIPL0, v | rnd.getrandbits(20) << 7, c)
                w["ip"] &= ~(1 << v)
            elif what == "ip":
                half, v = rnd.randrange(2), rnd.getrandbits(64) & rnd.getrandbits(64) & rnd.getrandbits(64)
                m.write(IP + 8 * half, v, c)
                w["ip"] = w["ip"] & ~(M64 << 64 * half) | v << 64 * half
            else:
                v = rnd.getrandbits(64)
                m.write({"cel": CEL, "ile": ILE, "igr": IGRMASK}[what], v, c)
                w[what] = v & {"cel": 127, "ile": 31, "igr": 0xffff}[what]
            for i, w in enumerate(want):
                top = w["ip"].bit_length() - 1
                same(m.pins(i), int(w["ile"] & 1 and top >= w["cel"]), "step %d, %s: CPU %d's pins", step, what, i)
                same((m.ip(i), m.read(HPIL, cpu=i), m.read(CEL, cpu=i), m.read(ILE, cpu=i), m.read(IGRMASK, cpu=i)),
                     (w["ip"], max(top, 0), w["cel"], w["ile"], w["igr"]), "step %d, %s: CPU %d", step, what, i)


def t_boards():
    for cpus in (1, 4, 6, 8, 12, 18, MAX_CPUS):
        m = Machine(cpus, pipes=min(cpus // 4, 2))
        there = {1: 2, 3: 3}                                    # (a slot's board type)
        there.update((s, 1) for s in BOARDS[:(cpus + 3) // 4])
        kind = {1: 16, 2: 32, 3: 48}
        same(m.read(SYSCONFIG), sum((1 << s) | ((1 << s << kind[t]) if t < 3 else 0) for s, t in there.items()), "EV_SYSCONFIG")
        for s in range(16):
            at = 0x18008000 + s * 0x800
            v = m.read(at + 8)
            if s in there:
                same(v & 15, there[s], "slot %d's type", s)
                if there[s] == 1:
                    same(m.read(at), (1 << min(cpus - 4 * BOARDS.index(s), 4)) - 1, "the CPUs on the board in slot %d", s)
            else:
                same(v, None, "slot %d, empty", s)
                same(m.read(ERTOIP), 0x100, "ERTOIP")
                need(m.read(0x18008000 + 2 * 0x800 + 8 * 6) >> 12 & 1, "the A chip's error")
                m.write(CERTOIP, 0x100)
                same(m.read(ERTOIP), 0, "ERTOIP, cleared")
                m.read(0x18008000 + 2 * 0x800 + 8 * 7)
                same(m.read(0x18008000 + 2 * 0x800 + 8 * 6), 0, "the A chip's error, cleared")
        for pa in (m.ram_size, 0x20000000, 0x80000000, 0x200000000, 0x600000000, 0xfffffff00):
            same(m.read(pa), None, "%#x" % pa)
            m.write(CERTOIP, M32)
            m.write(pa, 5)
            same(m.read(ERTOIP), 0x100, "a store to %#x: ERTOIP", pa)
            m.write(ILE, 9)
            same(m.pins() & 8, 8, "its pin")
            m.write(CERTOIP, M32)
            same(m.pins() & 8, 0, "its pin, cleared")
        for _ in range(50):
            pa = rnd.randrange(0x1c000000, 0x20000000, 8)
            o = pa & 0xffff
            same(m.read(pa), struct.unpack("<I", m.prom[o:o + 4])[0] << 32 | struct.unpack("<I", m.prom[o + 4:o + 8])[0], "the PROM")
        for r, v in ((0x10, 0x12), (0x1b, 0x5a5a)):             # a CPU's own configuration registers
            for i in range(cpus):
                m.write(m.regs(i) + 8 * r, v + i, rnd.randrange(cpus))
            for i in range(cpus):
                same(m.read(m.regs(i) + 8 * r, cpu=rnd.randrange(cpus)), v + i, "CPU %d's register %#x", i, r)
        for i in range(cpus):                                   # its duplicate tags, 32,768 of its own
            for n in (0, 4711, 32767):
                m.write(0x181c0000 + 8 * n, i << 16 | n, i)
        for i in range(cpus):
            same([m.read(0x181c0000 + 8 * n, cpu=i) for n in (0, 4711, 32767)], [i << 16 | n for n in (0, 4711, 32767)],
                 "CPU %d's duplicate tags", i)


def t_memory():
    """the MC3s for a size of --mem: as many as it takes, in their slots, in EV_SYSCONFIG, their banks' sizes; a board's
    registers its own"""
    slots_all = [1, 5, 7, 11, 12, 13, 14, 15]
    for mib in (64, 192, 512, 768, 2048, 2304, 6144, 16384):
        m = Machine(4, mem=mib << 20)
        code, size = (1, 64) if mib <= 512 else (3, 256)        # (64 MiB banks, 16 MB SIMMs; 256 MiB, 64 MB SIMMs)
        banks, slots = mib // size, slots_all[:max(1, -(-mib // 2048))]
        cfg = m.read(SYSCONFIG)
        same([s for s in range(16) if cfg >> 32 >> s & 1], slots, "%d MiB: the memory boards in EV_SYSCONFIG", mib)
        for b, s in enumerate(slots):
            at = 0x18008000 + s * 0x800
            same(m.read(at + 8) & 15, 2, "%d MiB: slot %d's type", mib, s)
            for n in range(8):                                  # (the n-th bank: bank n / 2 of leaf n % 2)
                same(m.read(at + 8 * ((n & 1) * 0x40 + (n >> 1) * 4 + 0x10)), code if b * 8 + n < banks else 7,
                     "%d MiB: the bank size of MC3 %d's bank %d", mib, b, n)
        for s in set(range(1, 16)) - set(slots) - {3} - set(BOARDS[:1]):
            same(m.read(0x18008000 + s * 0x800 + 8), None, "%d MiB: slot %d, empty", mib, s)
        if len(slots) > 1:                                      # a BANK_BASE written on one board, not on another
            m.write(0x18008000 + slots[-1] * 0x800 + 8 * 0x11, 0x1234)
            same(m.read(0x18008000 + slots[-1] * 0x800 + 8 * 0x11), 0x1234, "%d MiB: the last MC3's register", mib)
            same(m.read(0x18008000 + slots[0] * 0x800 + 8 * 0x11), 0, "%d MiB: the first MC3's register", mib)


def t_words():
    m = Machine(2, pipes=1)
    for c in range(2):                                          # a sw to a register's own address: the IP19 PROM's
        m.sw(CEL, 33, c)
        same(m.read(CEL, cpu=c), 33, "a word into CEL's first half")
        m.sw(CEL + 4, 34, c)
        same(m.read(CEL, cpu=c), 34, "a word into CEL's second half")
        m.sw(CEL, 35, c)
        m.sw(IGRMASK, 0x1234, c)
        m.tick()
        same((m.read(CEL, cpu=c), m.read(IGRMASK, cpu=c)), (35, 0x1234), "two such words")
        m.sw(CEL, 36, c)
        m.sw(IGRMASK + 4, 0x4321, c)                            # (not the other half of one doubleword)
        same((m.read(CEL, cpu=c), m.read(IGRMASK, cpu=c)), (36, 0x4321), "two words of two registers")
    m.write(EPC + 0xa110, 0xff)
    m.write(EPC + 0xa108, 0xffffffff00000020)                   # one store: its first half is none of its own
    same(m.read(EPC + 0xa100), 0x20, "the EPC's enables after a sd")
    m.write(EPC + 0xa110, 0xffffffff00000020)
    same(m.read(EPC + 0xa100), 0, "the EPC's enables after a sd that clears")
    m.sw(EPC + 0xa108, 0x08)
    m.sw(GFX + 0x9804, 0x15)                                    # (a word of the graphics adapter's between)
    same((m.read(EPC + 0xa100), m.read(GFX + 0x9800)), (0x08, 0x15), "a word before a graphics register's")
    m.write(GFX + 0x9800, 0x3f00000007)
    same(m.read(GFX + 0x9800), 7, "a graphics register after a sd")


def t_clock():
    for hz in (50_000_000, 75_000_000, 100_000_000, 125_000_000):
        m = Machine(1, hz=hz)
        last = -1
        for _ in range(2000):
            m.adv(rnd.choice((0, 0, 1, 5, 90, 4000, 100000)), rnd.random() < 0.3)
            v = m.read(RTC)
            same(v, max(m.rtc(), last + 1), "the bus clock at %d Hz", hz)
            last = v
        same(round(m.hz * 1e-9 * last * 21 / (m.now - m.rtc0), 3), 1, "21 ns a tick")
        # the comparator: from the first look at or after its time on, also by a read of the clock
        m.write(ILE, 2)
        for _ in range(300):
            now = m.read(RTC)
            at = now + rnd.choice((1, 2, 50, 4000, 60000))
            for i in range(4):
                m.write(0x18008000 + 2 * 0x800 + 8 * (0x10 + i), at >> 8 * i & 255)
            m.write(CIPL124, 0x1f)
            same(m.read(0x18000a00), at & M32, "the comparator")
            same(m.pins(), 0, "the comparator's pin before its time")
            for _ in range(40):
                m.adv(rnd.choice((0, 3, 40, 700, 20000)), False)
                if rnd.random() < 0.5:
                    seen = m.read(RTC)
                else:
                    m.tick()
                    seen = max(m.rtc(), now)
                now = max(now, seen)
                same(m.pins(), 2 if now >= at else 0, "its pin, %d ticks after", now - at)
        m.write(CIPL124, 2)
        same(m.pins(), 0, "its pin, acknowledged")


def t_hosttime():
    m = Machine(2, host=True)
    dev = var("g_dev_now", U64)
    dev.value = 777
    given = []
    m.plug["r4k_count_src"] = lambda cpu, at, *_: given.append((cpu, at))
    m.adv(50_000)
    last = m.read(RTC)
    same(last, m.rtc(), "the clock before IRIX's")
    U64.from_address(m.cpuat[0] + R4K_CP0 + 8 * 12).value = 0x8001      # Status: IM7, IE
    m.tick()
    same(given, [(a, ctypes.addressof(dev)) for a in m.cpuat], "Count's clock, for each CPU")
    start, mul = m.rtc(), (10 ** 12 // 21000 << 32) // m.hz
    for _ in range(500):
        m.adv(rnd.randrange(10000), False)
        dev.value += rnd.choice((0, 10, 5000, 10 ** 6))
        v = m.read(RTC, cpu=rnd.randrange(2))
        same(v, max(start + ((dev.value - 777) * mul >> 32), last + 1), "the clock on the host's time")
        last = v
    for c in range(2):
        m.write(ILE, 2, c)
        U64.from_address(m.cpuat[c] + R4K_CP0 + 8 * 11).value = dev.value - 1 & M32     # (Compare: long ago)
    for _ in range(400):                                        # when the next thing is due
        ticks = rnd.choice((1, 10, 1000, 100000, 10 ** 7))
        c = rnd.randrange(2)
        dev.value += 1000
        m.tick()
        at = start + ((dev.value - 777) * mul >> 32) + ticks
        for i in range(4):
            m.write(0x18008000 + 2 * 0x800 + c * 0x200 + 8 * (0x10 + i), at >> 8 * i & 255)
        for i in range(2):
            m.write(CIPL124, 0x1f, i)
        due = dll.ip19_due()
        if rnd.random() < 0.3:                                  # Count's own
            early = dev.value + rnd.randrange(1, due - dev.value + 2)
            U64.from_address(m.cpuat[c] + R4K_CP0 + 8 * 11).value = early & M32
            same(dll.ip19_due(), min(due, early), "Count = Compare is due")
            U64.from_address(m.cpuat[c] + R4K_CP0 + 8 * 11).value = dev.value - 1 & M32
        need(dev.value <= due <= dev.value + ticks * m.hz // 47619047 + 3, "due %d after now for %d ticks", due - dev.value, ticks)
        if due - 2 > dev.value:
            dev.value = due - 2
            m.tick()
            same(m.pins(c), 0, "the comparator before it is due")
        dev.value = due + 2
        m.tick()
        same(m.pins(c), 2, "the comparator when it is due")


# ── the IO4 ─────────────────────────────────────────────────────────────────────────────────────
class Core:
    """an R4000 with a made-up program in the guest's memory, run as r4k_run runs one: whole blocks while the run's
    cycles last, or single instructions, each shown to the trace hook first; a cycle each (the hook's clock counts
    the instruction already, as the core's does).  The words are MIPS for what each one does (no delay slots).
    All of a machine's CPUs run one program, unless one has a page of code for itself (code)"""
    CODE, DATA = 0x150000, 0x200000                             # (physical; a page of data for each CPU)
    BASE, DEV, CLOCK = 0xa800000000000000 | CODE, 0xffffffffb8000000 | SPNUM & 0xffffff, 0xffffffffb8020000
    WHERE = {"xkphys": 0xa800000000000000 | DATA, "kseg0": 0xffffffff80000000 | DATA, "mapped": 0xffffffffffe00000,
             "32 bits": 0xffffffffffe00000}
    HOOK = ctypes.CFUNCTYPE(None, U64, U64, U32, U64)

    def __init__(self, m, cpu, prog, heads, mem, where="xkphys", code=CODE):
        self.m, self.at, self.heads, self.ran, self.traced, self.stopped = m, m.cpuat[cpu], set(heads), 0, 0, 0
        self.CODE, self.BASE = code, self.BASE ^ self.CODE ^ code
        self.wait = 0
        self.crowded = 0                                        # 1: other pages take its page's place in the core's
                                                                # translation cache, always
        self.handler = None                                     # where Count's match on cycle time takes it
        self.regs = (U64 * 32).from_address(self.at + R4K_REGS)
        self.words = (U32 * (len(prog) + 1)).from_address(m.ram.at + self.CODE)
        self.prog = [None] * len(prog)
        for i, what in enumerate(prog):
            self.change(i, what)
        pa = self.DATA + 0x1000 * cpu
        self.data, self.mem = self.WHERE[where] + 0x1000 * cpu & M64, (U64 * len(mem)).from_address(m.ram.at + pa)
        self.mem[:] = mem
        self.regs[30], self.regs[29], self.regs[28], self.regs[27] = self.data, self.DEV, 0x3400ff01, self.CLOCK
        self.page = (U64 * (PG_REC // 8 + 1))(self.CODE)        # (a decoded page begins with its address)
        for ofs, v in ((R4K_PC, self.BASE), (R4K_TIMER_AT, M64), (R4K_CP0 + 8 * 12, 0x3400ff01), (R4K_RAM, m.ram.at),
                       (R4K_RAM_SIZE, m.ram_size), (R4K_WIN_VA, self.BASE), (R4K_WIN_REC, ctypes.addressof(self.page) + PG_REC),
                       (R4K_DPROBE, 8), (R4K_RAM_KSEG, min(m.ram_size, 0x10000000))):
            self.field(ofs).value = v                           # (Status: every interrupt on; ram_kseg as r4k_reset
                                                                # makes it on the Onyx: its devices at 256 MiB)
        self.field(R4K_XMODE, ctypes.c_uint8).value = where != "32 bits"
        if where == "32 bits":                                  # (an address is the sum's low half, sign-extended)
            self.regs[30] &= M32
        self.host = m.ram.at + pa - self.data & M64
        self.flush()

    def field(self, ofs, kind=U64):
        return kind.from_address(self.at + ofs)

    def flush(self):
        """the core's translation cache empty"""
        for i in range(DTLB_N):
            self.field(R4K_DTLB + 32 * i).value = 1

    def change(self, i, what):
        """instruction i is this one from now on"""
        op, a, b, c = self.prog[i] = tuple(list(what) + [0] * (4 - len(what)))
        data = lambda o, reg, k: o << 26 | 30 << 21 | reg << 16 | 8 * k
        self.words[i] = {"li": lambda: 9 << 26 | a << 16 | b, "lw": lambda: data(0x37, a, b), "sw": lambda: data(0x3f, b, a),
                         "add": lambda: b << 21 | c << 16 | a << 11 | 0x2d, "bnez": lambda: 5 << 26 | a << 21 | b - i - 1 & 0xffff,
                         "j": lambda: 2 << 26 | (self.CODE >> 2) + a, "dev": lambda: 0x23 << 26 | 29 << 21 | a << 16,
                         "clock": lambda: 0x23 << 26 | 27 << 21 | a << 16,
                         "ll": lambda: data(0x34, a, b), "sc": lambda: data(0x3c, b, a), "cache": lambda: data(0x2f, 0x15, a),
                         "mfc0": lambda: 0x10 << 26 | a << 16 | b << 11, "mtc0": lambda: 0x10 << 26 | 4 << 21 | 28 << 16 | a << 11,
                         "tlbp": lambda: 0x10 << 26 | 1 << 25 | 8,
                         "ldx": lambda: 0x13 << 26 | 30 << 21 | b << 16 | 1}[op]()

    def step(self, i, regs, mem):
        """instruction i -> the next one's number"""
        op, a, b, c = self.prog[i]
        if op == "li":
            regs[a] = b
        elif op in ("lw", "ll"):
            regs[a] = mem[b]
        elif op in ("sw", "sc"):
            mem[a] = regs[b]
        elif op == "add":
            regs[a] = regs[b] + regs[c] & M64
        elif op == "ldx":                                       # (LDXC1 by register b; the word goes to a register
            regs[a] = mem[regs[b] // 8]                         # that the branches look at)
        elif op == "bnez":
            if regs[a]:
                return b
        elif op == "j":
            return a
        elif op == "dev":
            regs[a] = self.m.read(SPNUM)
        elif op == "clock":
            regs[a] = self.m.read(RTC, cpu=self.m.cpuat.index(self.at))
            self.wait = self.m.lat - IO_EXTRA                   # (more than any device's read takes)
            self.m.times.append(regs[a])
        return i + 1

    def run(self, cycles):
        now, left, pc = self.field(R4K_NOW), self.field(R4K_TRACE_LEFT), self.field(R4K_PC)
        end, i = now.value + cycles, pc.value - self.BASE >> 2
        regs = list(self.regs)
        if self.stopped:                                        # (the others have come up to where it stopped?)
            behind = [k for k, c in self.m.cores.items() if c.field(R4K_NOW).value < self.stopped]
            need(not behind, "a CPU goes on at %d, and %d others haven't got there", self.stopped, len(behind))
        self.stopped = 0
        while now.value < end and not self.stopped:
            timer = self.field(R4K_TIMER_AT)
            if self.handler is not None and now.value >= timer.value:
                timer.value, i = M64, self.handler
                self.field(R4K_STAT_EXC).value += 1
            hook = left.value
            if hook:
                self.regs[:] = regs
                self.HOOK(self.field(R4K_TRACE_FN).value)(self.at, self.BASE + 4 * i, self.words[i], now.value + 1)
                left.value -= 1
                self.traced += 1
            while True:
                op = self.prog[i][0]
                if op in ("sw", "sc"):
                    self.field(R4K_WROTE, ctypes.c_uint8).value = 1
                if op in ("lw", "sw", "ll", "sc", "ldx") and self.data >> 29 != 0x7fffffffc and not self.crowded:
                    slot = self.at + R4K_DTLB + 32 * (self.data >> 12 & DTLB_N - 1)      # (kseg0's aren't there)
                    U64.from_address(slot).value, U64.from_address(slot + 16).value = self.data | 8, self.host
                i = self.step(i, regs, self.mem)
                now.value += 1 + self.wait
                self.wait = 0
                self.ran += 1
                if hook or i in self.heads:
                    break
        self.regs[:] = regs
        pc.value = self.BASE + 4 * i


def idle_machine(cpus=1, **kw):
    m = Machine(cpus=cpus, now=0, **kw)
    m.ctx = ctypes.create_string_buffer(1 << 20)
    var("g_r4k_ctx", P).value = ctypes.addressof(m.ctx)
    m.cores, m.times = {}, []                                   # (the CPUs; every read of the bus clock, in order)

    def run(at, cycles, *_):
        m.cores[at].run(cycles & M32)
        return 0

    def attach(at, ctx, *_):
        U64.from_address(ctx + CTX_CPU).value = at

    def stop(at, *_):
        m.cores[at].stopped = m.cores[at].field(R4K_NOW).value
    m.plug.update(r4k_run=run, r4k_attach=attach, r4k_stop=stop)
    return m


def t_idle():
    TURN = 1500
    U8 = ctypes.c_uint8

    def turn(m, core, cpu=0):
        """a turn -> the instructions it ran, whether the CPU counts as busy"""
        var("g_idle_active").value, before = 0, core.ran
        dll.ip19_run(cpu, TURN)
        m.ok()
        return core.ran - before, var("g_idle_active").value

    def whole(n):
        return TURN - 8 <= n <= TURN + 8

    # IRIX 6.5's way: a word looked at again and again, a register saved on the stack each time (word 6 is in a
    # piece that the loop only stores to)
    loop = [("sw", 0, 31), ("lw", 8, 1), ("bnez", 8, 8), ("li", 9, 5), ("lw", 31, 0), ("sw", 6, 9), ("j", 0), ("li", 0, 0),
            ("add", 16, 16, 9), ("sw", 3, 16), ("j", 8)]

    def waits(m, c):
        """the CPU stands still from some turn on (the registers have to settle first; and after lists that didn't
        last, it goes round once a turn for a while)"""
        for k in range(70):
            at, (n, busy) = c.field(R4K_NOW).value, turn(m, c)
            if k > 3:
                same(c.field(R4K_NOW).value, at + TURN, "an idle CPU's clock")
                need(n <= 30 and not busy, "an idle CPU's turn: %d instructions, busy %d", n, busy)
                if not n:
                    return
        raise Bad("an idle CPU goes round once each turn")

    def wakes(m, c, what, n=None):
        ran, busy = turn(m, c)
        need(whole(ran) if n is None else 0 < ran <= n, "%s: %d instructions ran", what, ran)
        return busy

    for mode, where in (0, "xkphys"), (0, "kseg0"), (0, "mapped"), (2, "mapped"), (2, "32 bits"):
        m = idle_machine()
        c = m.cores[m.cpuat[0]] = Core(m, 0, loop, [0, 3, 8], [0] * 8, where)
        c.field(R4K_MODE, U8).value = mode
        waits(m, c)
        # something to do: the rest of the turn, all of the next
        c.mem[1] = 1
        need(wakes(m, c, "a woken CPU's turn"), "a woken CPU doesn't count as busy")
        wakes(m, c, "a working CPU's turn")
        # the same loop once more: known at once
        c.mem[1], c.regs[16], c.field(R4K_PC).value = 0, 0, Core.BASE
        need(not wakes(m, c, "the loop again", 30), "the loop again: busy")
        waits(m, c)
        # another CPU's store where this one only stores: written over again, as by a CPU that goes round
        c.mem[6] = 99
        wakes(m, c, "a store of another's", 30)
        same(c.mem[6], 5, "what the loop stores")
        waits(m, c)
        # an instruction changed
        c.change(3, ("li", 9, 6))
        wakes(m, c, "a changed instruction", 30)
        same((c.mem[6], c.regs[9]), (6, 6), "what the changed instruction does")
        waits(m, c)
        # an interrupt on its way, or none allowed; the pipe's work to wait for; -I
        for what, at, kind, v, comes in (("an interrupt", c.at + R4K_INT_REQ, U8, 1, 1),
                                         ("the pipe's work to wait for", ctypes.addressof(var("g_skip_hold")), U32, 1, 1),
                                         ("Status.IE off", c.at + R4K_CP0 + 96, U64, 0x3400ff00, 0),
                                         ("Status.EXL on", c.at + R4K_CP0 + 96, U64, 0x3400ff03, 0),
                                         ("Status.BEV on", c.at + R4K_CP0 + 96, U64, 0x3440ff01, 0),
                                         ("-I", ctypes.addressof(var("g_idle_off")), U32, 1, 0)):
            if not comes:                                       # (not while a CPU stands: something else wakes it)
                c.field(R4K_INT_PINS, U32).value ^= 1
            f = kind.from_address(at)
            f.value, old = v, f.value
            wakes(m, c, what)
            f.value = old
            waits(m, c)
        # its interrupt pins changed, masked: round once more
        c.field(R4K_INT_PINS, U32).value ^= 4
        wakes(m, c, "a masked interrupt", 30)
        waits(m, c)
        # the core's translations forgotten (another CPU decoded a page): they aren't needed while it stands
        c.flush()
        same(turn(m, c)[0], 0, "an idle CPU's turn after the translations went")
        c.mem[3] = 7
        wakes(m, c, "a change after the translations went", 30)
        waits(m, c)
        # IRIX's data for each CPU, 1 MiB apart on the IP25, whose pages take one place in the translation cache from
        # each other: those addresses are RAM's for good, and the list doesn't need the cache
        if where == "xkphys":
            c.crowded = 1
            for again in range(3):
                c.flush()
                c.mem[3] = again
                wakes(m, c, "a change, its page not in the translation cache", 30)
                waits(m, c)
            c.mem[1] = 1
            wakes(m, c, "a woken CPU's turn, its page not in the translation cache")
            c.mem[1], c.regs[16], c.field(R4K_PC).value, c.crowded = 0, 0, Core.BASE, 0
            waits(m, c)
        # Count's match on the way, on cycle time: from there on
        at = c.field(R4K_NOW).value + 1000
        c.field(R4K_TIMER_AT).value = at
        n = turn(m, c)[0]
        need(TURN - 1000 <= n <= TURN - 1000 + 14, "to Count's match, then %d instructions", n)
        c.field(R4K_TIMER_AT).value = M64
        waits(m, c)
        # ... on the host's time: once Count has got there since the CPU last ran
        clock = U64(5000)
        c.field(R4K_COUNT_SRC).value, c.field(R4K_COUNT_BASE).value = ctypes.addressof(clock), 1000
        c.field(R4K_COUNT_SEEN).value, c.field(R4K_CP0 + 8 * 11).value = 4000, 4100
        for on, count, sleeps in (1, 4000, 1), (1, 4099, 1), (0, 4100, 1), (1, 4100, 0), (1, 9000, 0):
            c.field(R4K_TIMER_ON, U32).value, clock.value = on, 1000 + count
            same(turn(m, c)[0] == 0, bool(sleeps), "Count %d, Compare 4100, the timer %s: it goes on waiting" % (count, "on" if on else "off"))
            if not sleeps:
                c.field(R4K_TIMER_ON, U32).value = 0
                waits(m, c)
        c.field(R4K_COUNT_SRC).value = 0
        waits(m, c)
        # a word in its memory that changes all the time, and means nothing: once round a turn, few lists made
        ran, traced = 0, c.traced
        for k in range(200):
            c.mem[3] = k
            ran += turn(m, c)[0]
        need(ran <= 200 * 30 and c.traced - traced <= 60 * 7, "a word that always changes: %d instructions, %d of them in lists",
             ran, c.traced - traced)
        waits(m, c)

    # what isn't waiting: code that computes or searches without a store, the kernel's too, unless that looks at the bus
    # clock (its delay loop); a program that waits for a device (no nap then, nothing left out)
    for prog, quiet in ([("add", 4, 4, 5), ("j", 0)], 9), ([("clock", 4), ("add", 6, 6, 4), ("j", 0)], 0):
        m = idle_machine()
        c = m.cores[m.cpuat[0]] = Core(m, 0, prog, [0], [0])
        c.regs[5] = 3
        for mode in (2, 0, 1, 2, 0):
            c.field(R4K_MODE, U8).value = mode
            for k in range(6):
                n, b = turn(m, c)
                need(n >= TURN - 3 and b == (mode == 2 or quiet != 0), "%s in mode %d: %d instructions, busy %d", prog[0][0], mode, n, b)
    m = idle_machine()
    c = m.cores[m.cpuat[0]] = Core(m, 0, [("dev", 4), ("sw", 0, 4), ("j", 0)], [0], [0])
    for k in range(80):
        n, busy = turn(m, c)
        need(n >= TURN - 3 and not (busy and k > 3), "a loop that asks a device: %d instructions, busy %d", n, busy)
    need(c.traced < 20 * 3 + 2 * 2048, "a loop that asks a device: %d instructions in lists", c.traced)
    # Count's match in the turn that the list is made in, and its interrupt's handler has work for longer than that: the
    # list was for where the CPU stood.  Few looks at what it does there; the trace hook is whose it was
    m = idle_machine()
    c = m.cores[m.cpuat[0]] = Core(m, 0, loop + [("add", 4, 4, 5), ("j", 11)], [0, 3, 8, 11], [0] * 8)
    c.handler, c.regs[5], c.field(R4K_TRACE_FN).value = 11, 3, 0x123456
    c.field(R4K_TIMER_AT).value = 3 * TURN + 1000
    ran = [turn(m, c)[0] for k in range(300)]
    need(ran[2] < 200 and 500 <= ran[3] <= 530 and all(map(whole, ran[4:])), "Count's match, then work: %s", ran[:8])
    c.field(R4K_PC).value, c.traced = Core.BASE, 0
    waits(m, c)
    c.flush()                                                   # (made anew in the turn that the match is in)
    c.field(R4K_INT_PINS, U32).value ^= 4
    c.field(R4K_TIMER_AT).value = c.field(R4K_NOW).value + 1000
    ran = [turn(m, c)[0] for k in range(200)]
    need(500 <= ran[0] <= 560 and all(map(whole, ran[1:])), "a new list, Count's match, then work: %s", ran[:8])
    need(c.traced < 3000, "a CPU that works was looked at for %d instructions", c.traced)
    same(c.field(R4K_TRACE_FN).value, 0x123456, "the trace hook")
    # a loop with something in it that may be different next time, or that others wait for, is never left out
    for what, skips in ((("ll", 4, 1), 1), (("mtc0", 12), 1), (("mfc0", 4, 12), 1), (("mfc0", 4, 14), 1), (("sc", 1, 4), 0), (("cache", 1), 0),
                        (("mfc0", 4, 9), 0), (("mfc0", 4, 1), 0), (("mfc0", 4, 13), 0), (("mtc0", 11), 0), (("tlbp",), 0)):
        m = idle_machine()
        c = m.cores[m.cpuat[0]] = Core(m, 0, [("lw", 8, 0), what, ("li", 4, 0), ("j", 0)], [0], [0] * 4)
        ran = [turn(m, c)[0] for k in range(12)]
        need(sum(ran[4:]) == 0 if skips else min(ran) >= TURN - 8, "a loop with %s: its turns ran %s", what, ran)
    # more memory than a list has room for; and (140) a page that the core's translation cache never has
    for pieces, skips in (100, 1), (120, 0), (140, 0):
        m = idle_machine()
        c = m.cores[m.cpuat[0]] = Core(m, 0, [("lw", 8, 4 * k) for k in range(pieces)] + [("j", 0)], [0], [0] * 4 * pieces)
        ran = [turn(m, c)[0] for k in range(12)]
        need(sum(ran[4:]) == 0 if skips else sum(ran) >= 12 * TURN - 150, "a loop that looks at %d pieces: its turns ran %s", pieces, ran)

    # made-up loops of made-up instructions, a word of memory changing now and then: after each turn
    # the CPU is where one is that ran all of it, or that one comes there within one time round
    left_out = 0
    for k in range(60):
        size, slots = rnd.choice((12, 40, 120, 300)), 6
        code, heads = [], [0]
        while len(code) < size:
            r = [rnd.randrange(1, 12) for _ in range(3)]
            what = rnd.choices(("li", "lw", "sw", "copy", "add", "count", "next"), (3, 5, 2, 3, k % 4 == 1, (k % 4 == 2) * .3, 2))[0]
            if what == "li":
                code.append(("li", r[0], rnd.randrange(9), 0))
            elif what == "lw":
                code.append(("lw", r[0], rnd.randrange(slots), 0))
            elif what == "sw":
                code.append(("sw", rnd.randrange(slots, 2 * slots), r[0], 0))
            elif what == "copy":                                # (from what this time round gave it)
                code += [("li", 13, rnd.randrange(99), 0), ("lw", 14, rnd.randrange(slots), 0), ("add", r[0], 13, 14)]
            elif what == "add":
                code.append(("add", *r))
            elif what == "count":                               # a word counted up where one instruction sees it
                code += [("li", 13, 1, 0), ("lw", 12, 2 * slots, 0), ("add", 12, 12, 13), ("sw", 2 * slots, 12, 0), ("li", 12, 0, 0)]
            else:
                heads.append(len(code))
        code.append(("j", 0, 0, 0))
        m = idle_machine()
        mem = [rnd.randrange(4) for _ in range(2 * slots + 1)]
        c = m.cores[m.cpuat[0]] = Core(m, 0, code, heads, list(mem), rnd.choice(list(Core.WHERE)))
        regs, i = list(c.regs), 0
        for t in range(12):
            if rnd.random() < .2:
                s = rnd.randrange(slots)
                mem[s] = c.mem[s] = rnd.randrange(4)
            if rnd.random() < .1:
                c.flush()
            at = c.field(R4K_NOW).value
            n = turn(m, c)[0]
            cycles = c.field(R4K_NOW).value - at
            left_out += cycles - n
            for _ in range(cycles):
                i = c.step(i, regs, mem)
            for _ in range(len(code) + 1):
                if c.field(R4K_PC).value == Core.BASE + 4 * i and list(c.regs) == regs:
                    break
                i = c.step(i, regs, mem)
            else:
                raise Bad("program %d, turn %d: %d of %d instructions ran, and the CPU isn't where it would be" % (k, t, n, cycles))
            same(list(c.mem), mem, "program %d, turn %d: memory" % (k, t))
    need(left_out > 150 * TURN, "only %d cycles left out of the made-up programs' turns", left_out)

    # several CPUs: one works, the others stand; then one of them has something to do, from the one that works
    for cpus, works in (4, 2), (MAX_CPUS, MAX_CPUS - 1):
        m = idle_machine(cpus=cpus)
        for i in range(cpus):
            c = m.cores[m.cpuat[i]] = Core(m, i, loop, [0, 3, 8], [0, i == works] + [0] * 6, rnd.choice(list(Core.WHERE)))
            c.regs[9] = 5
        for k in range(8):
            ran = [turn(m, m.cores[m.cpuat[i]], i)[0] for i in range(cpus)]
        need(whole(ran[works]) and not any(n for i, n in enumerate(ran) if i != works), "%d CPUs' turns, number %d busy: %s", cpus, works, ran)
        wakes_up = (works + 1) % cpus
        m.cores[m.cpuat[wakes_up]].mem[1] = 1
        ran = [turn(m, m.cores[m.cpuat[i]], i)[0] for i in range(cpus)]
        need(all(whole(n) if i in (works, wakes_up) else n == 0 for i, n in enumerate(ran)), "number %d woken: %s", wakes_up, ran)

    # a CPU that waits for the bus clock stops for the others to come up to it, also while the module looks for its loop
    # (Core.run looks whether they have); one of them computes, one stands
    m = idle_machine(cpus=3)
    m.cores[m.cpuat[0]] = c = Core(m, 0, [("clock", 4), ("li", 4, 0), ("j", 0)], [0], [0], code=0x160000)
    m.cores[m.cpuat[1]] = Core(m, 1, loop, [0, 3, 8], [0, 1] + [0] * 6)
    m.cores[m.cpuat[2]] = Core(m, 2, loop, [0, 3, 8], [0] * 8)
    m.cores[m.cpuat[1]].regs[9] = 5
    for k in range(40):
        ran = [turn(m, m.cores[m.cpuat[i]], i)[0] for i in range(3)]
        need(TURN - 8 <= ran[0] <= TURN + 8, "a CPU that waits for the clock ran %d", ran[0])
    ran = [d.ran for d in m.cores.values()]
    need(all(40 * TURN - 8 <= n <= 40 * TURN + 8 for n in ran[:2]) and ran[2] < 2 * TURN, "the three ran %s instructions", ran)
    same([d.field(R4K_NOW).value // 10 for d in m.cores.values()], [40 * TURN // 10] * 3, "where the three have got to")


def t_clocks():
    """the bus clock on the CPUs' cycles, when many of them look at it: as fast as the cycles say, and never back"""
    TURN = 4000
    for cpus, hz in (2, 125_000_000), (5, 100_000_000), (MAX_CPUS, 125_000_000), (MAX_CPUS, 50_000_000):
        rate = 10 ** 12 / 21000 / hz
        # all of them wait by it (IRIX starting its CPUs: each measures itself for a second)
        m = idle_machine(cpus=cpus, hz=hz)
        for i in range(cpus):
            m.cores[m.cpuat[i]] = Core(m, i, [("clock", 4), ("j", 0)], [0], [0])
        each = list(m.cores.values())
        for k in range(1, 61):
            before = [c.ran for c in each]
            for i in range(cpus):
                dll.ip19_run(i, TURN)
                m.ok()
            need(all(c.ran - b >= 4 for c, b in zip(each, before)), "round %d: a CPU has hardly run", k)
            ahead = m.times[-1] - k * TURN * rate
            need(-20 < ahead < 17 * cpus + 1, "%d CPUs at %d Hz, round %d: the clock is %d ticks ahead", cpus, hz, k, ahead)
        need(all(a < b for a, b in zip(m.times, m.times[1:])), "the bus clock went back, or stood")
        same([c.field(R4K_NOW).value // 40 for c in each], [60 * TURN // 40] * cpus, "where the CPUs have got to")
        # all of them work, and look at it now and then (13 times a turn): nobody waits
        m = idle_machine(cpus=cpus, hz=hz)
        for i in range(cpus):
            m.cores[m.cpuat[i]] = Core(m, i, [("clock", 4)] + [("add", 5, 5, 4)] * 300 + [("j", 0)], [0], [0])
        for k in range(12):
            for i in range(cpus):
                dll.ip19_run(i, TURN)
                m.ok()
        need(all(abs(c.ran - 12 * TURN) < 310 for c in m.cores.values()), "busy CPUs wait for the clock: %s", [c.ran for c in m.cores.values()])
        need(all(a < b for a, b in zip(m.times, m.times[1:])), "the bus clock went back, or stood, while they work")


def t_windows():
    for pipes in (0, 1, 2, 3):
        m = Machine(1, pipes=pipes)
        want = {1: 0x0e, 4: 0x0d}
        want.update({2 + i: 0x0f for i in range(min(pipes, 2))})  # (a third pipe: the second IO4's, t_three)
        ids = m.read(m.cfg + 8 * 5) | m.read(m.cfg + 8 * 6) << 32
        same({a: ids >> 8 * a & 255 for a in range(8) if ids >> 8 * a & 255}, want, "the adapters")
        same(m.read(m.cfg + 8), 1 << 8 | 0x33, "the board's type")
        for big in (0, 1):
            for a in range(8):
                pa = LARGE + (a << 27) if big else 0x10080000 + (a << 16)
                if a in want and (a != 4 or not big) or a == 0 and big:
                    need(m.read(pa) is not None, "adapter %d, window %d", a, big)
                    continue
                for twice in range(2):                          # the PROM wants just this: 8, then 9, a vector each
                    same(m.read(pa), None, "adapter %d isn't there", a)
                    same(m.read(m.cfg + 8 * 9), 8 | twice, "EBUSERROR")
                    same(m.read(ERTOIP), 0x40, "ERTOIP")
                    need(m.took(LEVEL["error"]), "the error's interrupt")
                same(m.read(m.cfg + 8 * 10), 9, "EBUSERROR as it is cleared")
                same(m.read(m.cfg + 8 * 9), 0, "EBUSERROR, cleared")
                m.write(CERTOIP, M32)
                m.write(m.cfg + 8 * 0x11, 0)                    # masked
                m.write(pa, 1)
                same(m.read(m.cfg + 8 * 9), 8, "EBUSERROR of a store")
                need(not m.took(LEVEL["error"]), "a masked error's interrupt")
                m.read(m.cfg + 8 * 10)
                m.write(m.cfg + 8 * 0x11, 2)
                m.write(CERTOIP, M32)
        for n in (2, 7, 0xff):                                  # another window number
            m.write(m.cfg + 8, n)
            same(m.read(EPC + 0xa100) is not None, n & 15 == 1, "the window while its number is %d", n)
            need(m.read(0x10000000 + ((n & 15) << 19) + 0x1a100) is not None, "window %d", n & 15)
            m.write(CERTOIP, M32)
        m.write(m.cfg + 8, 1)
        same(m.read(0x400090000 + 0xa108), 0, "the small window once more, where the IP21 has it")
        # the flash, the map RAM, the registers' masks
        for r, mask in ((0, 0x3ff), (2, M32), (3, 0xffff), (14, 1), (15, 0xfffff), (16, 0xfffff), (17, 3)):
            v = rnd.getrandbits(64)
            m.write(m.cfg + 8 * r, v)
            same(m.read(m.cfg + 8 * r), v & mask, "the IA's register %d", r)
        m.write(m.cfg, 1)


def t_three():
    """--pipes 3 (sys/io4.asm, sys/ip19.asm): the master IO4 in slot 11 with the EPC, S1 and pipes 0 and 1; a second
    in slot 3 with pipe 2 at its adapter 2 and nothing else, window number 2; its own map RAM, errors and reset; the
    boards with 24 CPUs and 16 GiB, the memory on two boards of 8 GiB, banks of 1 GiB"""
    m = Machine(MAX_CPUS, pipes=3, mem=16 << 30)
    there = {11: 3, 3: 3, 1: 2, 5: 2}
    there.update((s, 1) for s in BOARDS)
    kind = {1: 16, 2: 32, 3: 48}
    same(m.read(SYSCONFIG), sum((1 << s) | ((1 << s << kind[t]) if t < 3 else 0) for s, t in there.items()), "EV_SYSCONFIG")
    for s in range(16):
        v = m.read(0x18008000 + s * 0x800 + 8)
        same(None if v is None else v & 15, there.get(s), "slot %d's type", s)
        m.write(CERTOIP, M32)
    for b, s in enumerate((1, 5)):
        at = 0x18008000 + s * 0x800
        same([m.read(at + 8 * ((n & 1) * 0x40 + (n >> 1) * 4 + 0x10)) for n in range(8)], [5] * 8, "MC3 %d's banks", b)
    for mib, banks in ((14 << 10, None), (15 << 10, [5] * 8 + [5] * 7 + [7]), ((14 << 10) + 512, [5] * 8 + [5] * 6 + [3] * 2)):
        n = Machine(MAX_CPUS, pipes=3, mem=mib << 20)          # (14 GiB: seven boards of 2 GiB; past it two of 8 GiB)
        slots = [1, 5, 7, 12, 13, 14, 15] if banks is None else [1, 5]
        cfg = n.read(SYSCONFIG)
        same([s for s in range(16) if cfg >> 32 >> s & 1], slots, "%d MiB: the memory boards", mib)
        if banks:
            same([n.read(0x18008000 + s * 0x800 + 8 * ((k & 1) * 0x40 + (k >> 1) * 4 + 0x10)) for s in slots for k in range(8)],
                 banks, "%d MiB: the banks", mib)
    m = Machine(MAX_CPUS, pipes=3, mem=16 << 30)
    master, second = m.cfg, m.cfg2
    for cfg, win, want in ((master, 1, {1: 0x0e, 2: 0x0f, 3: 0x0f, 4: 0x0d}), (second, 2, {2: 0x0f})):
        ids = m.read(cfg + 8 * 5) | m.read(cfg + 8 * 6) << 32
        same({a: ids >> 8 * a & 255 for a in range(8) if ids >> 8 * a & 255}, want, "window %d's adapters", win)
        same(m.read(cfg + 8), win << 8 | 0x33, "window %d's IO4", win)
    small, large = [GFX, GFX + 0x10000, GFX2], [LARGE + (2 << 27), LARGE + (3 << 27), LARGE2 + (2 << 27)]
    for i in range(3):                                          # each pipe at its own window and adapter
        for base in (small[i], large[i]):
            same((m.read(base), m.read(base + 8)), (2, 0x20), "pipe %d's F chip", i)
            same(m.read(base + 0x8000), 0xee180000, "pipe %d's FCG", i)
        m.write(small[i] + 0x98a0, 0x11 * (i + 1))
        e = rnd.randbytes(16)
        ctypes.memmove(P.from_address(m.pipe[i].at + PIPE_EEPROM).value + 0x500, e, 16)
        same([m.read(large[i] + 0xc00000 + 8 * (0x500 + k)) & 255 for k in range(16)], list(e), "pipe %d's EEPROM", i)
    same([m.read(large[i] + 0x98a0) for i in range(3)], [0x11, 0x22, 0x33], "each pipe's register")
    for big in (0, 1):                                          # nothing else on the second: its own errors
        for a in (1, 3, 4, 5):
            pa = LARGE2 + (a << 27) if big else 0x10100000 + (a << 16)
            same(m.read(pa), None, "window 2's adapter %d (large: %d)", a, big)
            same((m.read(second + 8 * 9), m.read(master + 8 * 9)), (8, 0), "EBUSERROR: the second's, the master's")
            same(m.read(ERTOIP), 0x40, "ERTOIP")
            need(m.took(LEVEL["error"]), "the error's interrupt")
            m.read(second + 8 * 10)
            m.write(CERTOIP, M32)
    for e in (0, 77, 8191):                                     # its own map RAM: pipe 2's DMA by it
        m.write(LARGE + 8 * e, 0x100 + e)
        m.write(LARGE2 + 8 * e, 0x200 + e)
    for e in (0, 77, 8191):
        a = e << 21 | 0x1234
        same([dll.io4_map(a, p) for p in range(3)], [(0x100 + e) << 11 | 0x1234] * 2 + [(0x200 + e) << 11 | 0x1234],
             "each pipe's IO4's map RAM, entry %d", e)
        same((m.read(LARGE + 8 * e), m.read(LARGE2 + 8 * e)), (0x100 + e, 0x200 + e), "the map RAMs, entry %d", e)
    m.write(second + 8 * 13, 1)                                 # the second's reset: its windows, pipe 2's F chip
    same(m.read(GFX2 + 0x98a0), None, "the second's window after its reset")
    m.write(CERTOIP, M32)
    m.read(master + 8 * 10)
    m.write(second + 8 * 0, 2)
    m.write(second + 8 * 1, 2)
    same([m.read(large[i] + 0x98a0) for i in range(3)], [0x11, 0x22, 0], "each pipe's register after the second's reset")
    same(m.read(EPC + 0xa108) is not None, True, "the master's EPC after the second's reset")


def t_map():
    m = Machine(1, ram=1 << 22)
    table = {}
    for _ in range(60):
        e, tab = rnd.randrange(8192), rnd.randrange(0, 1 << 22, 0x800)
        v = rnd.choice((0, rnd.randrange(1 << 22), 0x80000000 | tab >> 11, 0xc0000000 | tab >> 11, 0x80000000 | 1 << 22 >> 11))
        table[e] = v
        m.write(LARGE + 8 * e, v)
        if v >> 31 and v & 0x3fffffff != 1 << 11:
            for i in range(512):
                m.put_word(tab + 4 * i, rnd.choice((0, rnd.getrandbits(32), rnd.randrange(1 << 22))))
    for e, v in table.items():
        same(m.read(LARGE + 8 * e), v, "the map RAM")
        for _ in range(30):
            a = e << 21 | rnd.getrandbits(21)
            if not v:
                want = M64
            elif v >> 31:
                pte = ((v & 0x3fffffff) << 11) + (a >> 12 & 511) * 4
                w = m.word(pte) if pte < m.ram_size else 0
                want = (w << 12) + (a & 0xfff) if w else M64
            else:
                want = v << 11 | a & 0x1fffff                   # (2 MiB at once)
            same(dll.io4_map(a, 0), want, "address %#x of the IO4's", a)


def t_dma():
    m = Machine(1)
    for _ in range(400):
        n = rnd.choice((0, 1, 3, 4, 16, 17, 60, 1514, 4096))
        pa = rnd.randrange(64, 1 << 16)
        data, before = rnd.randbytes(n), m.get(pa - 40, n + 80)
        m.stale = []
        dll.ip19_dma_in(pa, data, n, 4)
        same(m.get(pa - 40, n + 80), before[:40] + data + before[40 + n:], "%d bytes to %#x", n, pa)
        same(m.stale, [(pa, n)], "what the CPUs decoded there")
        back = ctypes.create_string_buffer(b"\xa5" * (n + 16), n + 16)
        same(dll.ip19_dma_out(pa, ctypes.addressof(back) + 8, n, 4), 1, "out of memory")
        same(back.raw, b"\xa5" * 8 + data + b"\xa5" * 8, "%d bytes from %#x", n, pa)
        m.ok()
    buf = ctypes.create_string_buffer(8192)
    for pa, n in ((m.ram_size, 4), (m.ram_size - 4, 8), (0x123456780, 128), (0x2000000, 4096)):
        for into in (1, 0):                                     # no memory there
            m.read(m.cfg + 8 * 10)
            if into:
                dll.ip19_dma_in(pa, buf, n, 4)
            else:
                same(dll.ip19_dma_out(pa, buf, n, 4), 0, "out of no memory")
            more = n > 128
            same(m.read(m.cfg + 8 * 9), 0x24 | more, "EBUSERROR")
            same((m.read(m.cfg + 8 * 11), m.read(m.cfg + 8 * 12)), (pa & M32, pa >> 32 | 4 << 16 | (1 << 20 if into else 1 << 22)), "its address")
            need(m.took(LEVEL["error"]), "its interrupt")


# ── the EPC ─────────────────────────────────────────────────────────────────────────────────────
def t_epc():
    m = Machine(1)
    for n, level in ((SOURCES[k], LEVEL[k]) for k in SOURCES):  # a source sends once, then its enable is off
        m.write(EPC + 0xa110, 0xff)
        dll.epc_line(n, 1)
        need(not m.took(level), "source %d, not enabled", n)
        m.write(EPC + 0xa108, 1 << n)
        need(m.took(level), "source %d, enabled with its line on", n)
        same(m.read(EPC + 0xa100), 0, "its enable after it")
        dll.epc_line(n, 1)
        need(not m.took(level), "source %d once more", n)
        dll.epc_line(n, 0)
        m.write(EPC + 0xa108, 1 << n)
        need(not m.took(level), "source %d, its line off", n)
        dll.epc_line(n, 1)
        need(m.took(level), "source %d, its line on again", n)
        dll.epc_line(n, 0)
    for i in range(6):                                          # the address PROM, the last byte first
        same(m.read(EPC + 0x2007 + 16 * i & ~7), m.mac[5 - i], "the station address")
    nv = {}
    for _ in range(3000):                                       # the NVRAM: pages of 32 bytes
        page, at = rnd.randrange(128), rnd.randrange(32)
        m.write(EPC + 0x3100, page)
        if rnd.random() < 0.5:
            nv[page, at] = rnd.randrange(256)
            m.write(EPC + 0x3000 + 8 * at, nv[page, at] | 0xabcdef00)
        elif (page, at) in nv:
            same(m.read(EPC + 0x3000 + 8 * at), nv[page, at], "NVRAM page %d, byte %d", page, at)
    whole = (ctypes.c_char * 4096).in_dll(dll, "g_io4_nvram").raw
    for (page, at), v in nv.items():
        same(whole[page * 32 + at], v, "NVRAM byte %d", page * 32 + at)


class Chip:
    """the clock chip's registers"""

    def __init__(self, m):
        self.m = m

    def r(self, n):
        self.m.write(EPC + 0x3200, n)
        return self.m.read(EPC + 0x3200 + 8)

    def w(self, n, v):
        self.m.write(EPC + 0x3200, n)
        self.m.write(EPC + 0x3200 + 8, v)


def t_calendar():
    m = Machine(1)
    chip = Chip(m)
    for y, mo, d in ((2026, 12, 17), (2000, 2, 29), (1995, 1, 1)):      # the host's date as it is, not 1999's
        m.adv(m.hz // 3)
        dll.rtc_init(y, mo, d, 1 << 16 | 2 << 8 | 3, 50)
        since = 3723.5 + m.now / m.hz
        same([chip.r(n) for n in (0, 2, 4, 6, 7, 8, 9)],                # (nobody has set the weekday yet)
             [int(since) % 60, int(since) // 60 % 60, 1, (datetime.date(y, mo, d).weekday() + 1) % 7 + 1, d, mo, (y - 1970) % 100], "a new clock's date")
    zero = datetime.datetime(1970, 1, 1)
    bcd = (lambda v: v // 10 << 4 | v % 10)
    for _ in range(250):
        t = zero + datetime.timedelta(seconds=rnd.randrange(30 * 365 * 86400, 68 * 365 * 86400))
        if rnd.random() < 0.3:
            t = t.replace(hour=23, minute=59, second=59)
        if rnd.random() < 0.2:
            t = t.replace(month=2, day=calendar.monthrange(t.year, 2)[1])
        dm, h24, odd = rnd.choice((0, 4)), rnd.choice((0, 2)), rnd.randrange(7)
        enc = (lambda v: v) if dm else bcd
        hour = (lambda h: enc(h) if h24 else enc((h - 1) % 12 + 1) | (h > 11) << 7)
        day = (lambda t: ((t.weekday() + 1) % 7 + odd) % 7 + 1)                         # the chip's own counter
        regs = (lambda t: [enc(t.second), enc(t.minute), hour(t.hour), enc(day(t)), enc(t.day), enc(t.month), enc((t.year - 1970) % 100)])
        chip.w(11, 0x80 | dm | h24)
        for n, v in zip((0, 2, 4, 6, 7, 8, 9), regs(t)):
            chip.w(n, v)
        same([chip.r(n) for n in (0, 2, 4, 6, 7, 8, 9)], regs(t), "the registers while SET is on")
        m.us(rnd.choice((0, 3_000_000)))                        # (held: the time written is the time)
        same([chip.r(n) for n in (0, 2, 4, 6, 7, 8, 9)], regs(t), "the registers held")
        chip.w(11, dm | h24)
        same([chip.r(n) for n in (0, 2, 4, 6, 7, 8, 9)], regs(t), "%s", t)
        for _ in range(4):
            s = rnd.choice((1, 1, 60, 3600, 86400, 86400 * 31))
            m.us(s * 1e6)
            t += datetime.timedelta(seconds=s)
            same([chip.r(n) for n in (0, 2, 4, 6, 7, 8, 9)], regs(t), "%s", t)
    for n in range(14, 64):
        chip.w(n, n ^ 0x5a)
    same([chip.r(n) for n in range(14, 64)], [n ^ 0x5a for n in range(14, 64)], "the chip's RAM")
    same(chip.r(13), 0x80, "the battery")


def t_chipstep():
    """on the host's time, before the guest's clock runs: two reads of the time a while of the bus clock apart
    (IRIX's kernel looks whether the chip advances)"""
    m = Machine(now=0, host=True)
    dll.rtc_init(1996, 5, 20, 10 << 16 | 20 << 8 | 30, 0)

    chip = Chip(m)

    def seconds():
        return chip.r(0)
    m.now = 100 * m.hz                                          # (long after the last look)
    m.put_now()
    var("g_dev_now", U64).value = 2 * m.hz
    chip.w(11, 6)                                               # (binary: an earlier test's may be BCD)
    first = seconds()                                           # (an earlier test has set it)
    for k in range(1, 4):
        m.now += 2 * m.hz
        m.put_now()
        var("g_dev_now", U64).value += m.hz // 100
        same(seconds(), (first + 2 * k) % 60, "2 s of the bus clock later")
    m.now += 6 * m.hz
    m.put_now()
    same(seconds(), first, "a long time of the bus clock later")
    var("g_dev_now", U64).value += 3 * m.hz
    same(seconds(), (first + 3) % 60, "3 s of the host's later")

    # the field ide's way: the chip is held still for each read, and an interrupt waited for 1.5 s
    def later(bus, host):
        m.now += int(bus * m.hz)
        m.put_now()
        var("g_dev_now", U64).value += int(host * m.hz)

    def held():
        chip.w(11, 0x86)
        s = chip.r(0)
        chip.w(11, 6)
        return s
    first = held()
    for k in range(1, 9):
        later(0.5, 0.001)
        same(held(), (first + k // 2) % 60, "held, %d half seconds of the bus clock later", k)
    level, came = LEVEL["prof"], 0
    chip.w(11, 0x16)
    chip.r(12)
    m.took(level)
    m.imset("prof")
    for _ in range(150):
        later(0.01, 0.0001)
        m.tick()
        if m.took(level):
            came += 1
            same(chip.r(12), 0x90, "register C in an update's interrupt")
            m.imset("prof")
    need(came in (1, 2), "%d updates in 1.5 s of the bus clock", came)
    chip.w(11, 6)
    # once the guest's clock runs the chip is on the host's time, and a time that is set stays
    for held_still in (True, False):
        m = Machine(now=0, host=True)
        chip = Chip(m)
        chip.w(11, 6)
        seconds()
        later(2, 0.01)
        seconds()                                               # (the chip is 2 s ahead of the host now)
        U64.from_address(m.cpuat[0] + R4K_CP0 + 8 * 12).value = 0x8001  # Status: IM7, IE
        m.tick()
        if held_still:
            chip.w(11, 0x86)
        chip.w(0, 10)
        chip.w(11, 6)
        var("g_dev_now", U64).value += 3 * m.hz
        same(seconds(), 13, "3 s after the time was set")


def t_chipints():
    m = Machine(1)
    chip = Chip(m)
    level = LEVEL["prof"]

    def setto(h, mi, s, b):
        chip.w(11, 0x86)
        for n, v in ((0, s), (2, mi), (4, h), (7, 5), (8, 6), (9, 30), (6, 1)):
            chip.w(n, v)
        chip.w(11, b)
        chip.r(12)
        m.took(level)

    for rate, hz in ((6, 1024), (9, 128), (12, 16), (15, 2)):   # the periodic one
        setto(1, 2, 3, 6)
        chip.w(10, 0x20 | rate)
        chip.w(11, 0x46)
        came = 0
        m.imset("prof")
        for _ in range(2000):
            m.us(1e6 / hz / 10)
            if m.took(level):
                came += 1
                need(chip.r(12) & 0xc0 == 0xc0, "register C in a periodic interrupt")
                same(chip.r(12), 0, "register C, read again")
                m.imset("prof")
        need(abs(came - 200) <= 2, "%d periodic interrupts of 200 at %d Hz", came, hz)
        chip.w(11, 6)
        chip.r(12)
        m.us(3e6 / hz)                                          # its flag without its interrupt
        need(not m.took(level), "a periodic interrupt turned off")
        need(chip.r(12) & 0xc0 == 0x40, "the periodic flag without the interrupt")
    chip.w(10, 0x20)
    setto(1, 2, 3, 0x16)                                        # the update's, once a second
    m.imset("prof")
    came = 0
    for _ in range(105):
        m.us(1e5)
        if m.took(level):
            came += 1
            same(chip.r(12), 0x90, "register C in an update's interrupt")
            m.imset("prof")
    need(came in (10, 11), "%d updates in 10.5 s", came)
    chip.w(11, 0x96)
    same(chip.r(11) & 0x10, 0, "UIE after SET")
    for _ in range(40):                                         # the alarm: some of its parts any
        h, mi, s = rnd.randrange(24), rnd.randrange(60), rnd.randrange(60)
        any3 = [rnd.random() < 0.3 for _ in range(3)]
        chip.w(11, 6)
        for n, v, a in ((5, h, any3[0]), (3, mi, any3[1]), (1, s, any3[2])):
            chip.w(n, rnd.randrange(0xc0, 0x100) if a else v)
        near = rnd.randrange(1, 8)
        t = datetime.datetime(2000, 6, 5, h, mi, s) - datetime.timedelta(seconds=near)
        setto(t.hour, t.minute, t.second, 0x26)
        m.imset("prof")
        for i in range(1, 12):
            m.us(1e6)
            t += datetime.timedelta(seconds=1)
            hit = all(a or v == w for a, v, w in zip(any3, (h, mi, s), (t.hour, t.minute, t.second)))
            same(m.took(level), int(hit), "the alarm %02d:%02d:%02d %r at %s", h, mi, s, any3, t)
            if hit:
                same(chip.r(12) & 0xa0, 0xa0, "register C in an alarm")
                m.imset("prof")
            else:
                same(chip.r(12) & 0xa0, 0, "register C without one")
    # when the next one is due, on the host's time
    chip.w(1, 0xff), chip.w(3, 0xff), chip.w(5, 0xff)
    setto(5, 5, 5, 0x26)
    while chip.r(0) == 5:
        m.us(1000)
    m.us(300_000)                                               # (to the clock's 10 ms)
    need(0.69 <= dll.io4_due() / m.hz <= 0.711, "the alarm is due in %.3f s, not 0.7", dll.io4_due() / m.hz)
    chip.w(11, 6)
    same(dll.io4_due(), M64, "nothing is due")


def t_flash():
    m = Machine(1)
    image = bytearray(rnd.randbytes(0x9320))
    dll.io4_flash_load(bytes(image), len(image))
    flash = LARGE + (1 << 27)
    rd = (lambda o: struct.pack(">Q", m.read(flash + o)))
    same(rd(0)[:4], b"JFK4", "the flash's magic number")
    same(rd(8), bytes(image[8:16]), "its header")
    same(rd(0x100), bytes(image[0x18:0x20]), "its segment table")
    for o in (0x1000, 0x1008, 0x8ff8):
        same(rd(o), bytes(image[o - 0xce0:o - 0xcd8]), "its segments")
    same(rd(0x20000), b"\xff" * 8, "what is empty")
    half = (lambda o, v: m.sw(flash + (o & ~3), v << 16 if not o & 2 else v, be=12 if not o & 2 else 3))
    for bank in (0, 0x100000):
        half(bank, 0x9090)
        same(m.read(flash + bank), 0x01012a2a01012a2a, "the chips' names")
        half(bank, 0)
        half(bank, 0x2020)
        half(bank, 0x2020)
        same((rd(bank), rd(bank + 0x7fff8)), (b"\xff" * 8,) * 2, "bank %#x erased", bank)
        data = {rnd.randrange(0, 0x80000, 2): rnd.randrange(65536) for _ in range(200)}
        for o, v in data.items():
            half(bank + o, 0x4040)
            half(bank + o, v)
        for o, v in data.items():
            same(struct.unpack(">4H", rd(bank + (o & ~7)))[o >> 1 & 3], v, "a halfword programmed")
        o, v = data.popitem()
        half(bank + o, 0x4040)
        half(bank + o, 0x0ff0)
        same(struct.unpack(">4H", rd(bank + (o & ~7)))[o >> 1 & 3], v & 0x0ff0, "programmed twice: bits only go to 0")


def t_serial():
    m = Machine(1)
    port = {(u, ch): EPC + 0x4000 + u * 0x1000 + (0 if ch else 8) for u in range(3) for ch in range(2)}     # control; data at +16
    keys = []
    m.plug["kbd_tx"] = lambda c, *_: keys.append(c & 255)

    def wr(u, ch, r, v):
        m.write(port[u, ch], r)
        m.write(port[u, ch], v)

    for (u, ch), at in port.items():
        name = "duart0" if u == 0 else "duart12"
        wr(u, ch, 9, 8)
        wr(u, ch, 3, 1)
        wr(u, ch, 1, 0x10)
        m.imset(name)
        m.took(LEVEL[name])
        same(m.read(at) & 1, 0, "port %d%s: nothing received", u, "AB"[ch])
        m.out, text = bytearray(), rnd.randbytes(20)
        del keys[:]
        for c in text:
            same(m.read(at) & 4, 4, "ready to send")
            m.write(at + 16, c)
        same((bytes(m.out), bytes(keys)), (text if (u, ch) == (2, 0) else b"", text if (u, ch) == (0, 0) else b""), "sent on port %d%s", u, "AB"[ch])
        need(not m.took(LEVEL[name]), "an interrupt of the transmitter, which has none on")
        wr(u, ch, 14, 0x10)                                     # its own loopback
        for round in range(5):
            text = rnd.randbytes(rnd.randrange(1, 9))
            for c in text:
                m.write(at + 16, c)
            need(m.took(LEVEL[name]), "the receiver's interrupt, round %d", round)
            got = bytearray()
            while m.read(at) & 1:
                got.append(m.read(at + 16))
            same(bytes(got), text, "received on port %d%s", u, "AB"[ch])
            m.imset(name)
            need(not m.took(LEVEL[name]), "an interrupt with nothing received")
        wr(u, ch, 14, 0)
        wr(u, ch, 1, 0x12)                                      # the transmitter's: it is empty
        need(m.took(LEVEL[name]), "the transmitter's interrupt")
        m.write(at, 5 << 3)
        m.imset(name)
        need(not m.took(LEVEL[name]), "the transmitter's interrupt, reset")
        m.write(at + 16, 65)
        need(m.took(LEVEL[name]), "the transmitter's interrupt after a character")
        wr(u, ch, 1, 0)
        wr(u, ch, 3, 0)
    for index, ch, at in ((0, 0, port[0, 0]), (0, 1, port[0, 1]), (1, 0, port[2, 0])):          # the host's characters
        same(dll.io4_duart_rx(m.nodeat[0], index, ch, 66), 0, "a character for a receiver that is off")
        m.write(at, 3)
        m.write(at, 1)
        text = rnd.randbytes(8)
        for c in text:
            same(dll.io4_duart_rx(m.nodeat[0], index, ch, c), 1, "a character of the host's")
        same(dll.io4_duart_rx(m.nodeat[0], index, ch, 66), 0, "one more than it holds")
        same(bytes(m.read(at + 16) for _ in text), text, "the host's characters")


def t_serial_cpus():
    """the transmitter's interrupt when another CPU takes it than the one that writes: not before the CPU that wrote
    has gone on"""
    m = Machine(8)
    gone = 4000                                                 # cycles
    port = {(u, ch): EPC + 0x4000 + u * 0x1000 + (0 if ch else 8) for u in range(3) for ch in range(2)}
    for round in range(120):
        (u, ch), at = rnd.choice(sorted(port.items()))
        name = "duart0" if u == 0 else "duart12"
        x, y = rnd.sample(range(8), 2)                          # the interrupt's CPU, and the one that writes
        level = LEVEL[name]
        m.write(EPC + 0xa118 + 8 * SOURCES[name], level << 8 | m.number(x))
        took = lambda: m.took(level, x)

        def wr(r, v, cpu):
            m.write(at, r, cpu)
            m.write(at, v, cpu)

        def far(cycles, held=None):                             # on by that much, all but one CPU, whose thread waits
            m.now += cycles
            for i, a in enumerate(m.cpuat):
                if i != held:
                    U64.from_address(a + R4K_NOW).value = m.now
            m.tick()

        def sets_off():
            if rnd.randrange(2):                                # a character, or the interrupt turned on
                m.write(at + 16, 65, y)
            else:
                wr(1, 0, y)
                wr(1, 2, y)
        wr(9, 8, x)
        wr(1, 2, x)                                             # its own: at once
        m.imset(name)
        need(took(), "the interrupt of the CPU's own")
        m.write(at, 5 << 3, x)
        m.imset(name)
        m.write(at + 16, 65, x)
        need(took(), "the interrupt of its own character")
        m.write(at, 5 << 3, x)
        m.imset(name)
        need(not took(), "none, before the other CPU writes")
        sets_off()
        need(not took(), "the interrupt before the other CPU has gone on")
        need(0 < dll.io4_due() <= U64.in_dll(dll, "g_dev_now").value + m.hz * 105 // 10 ** 6, "when it is looked at again")
        t = rnd.randrange(1, gone)
        far(t)
        need(not took(), "the interrupt after %d cycles", t)
        far(gone - t)
        need(took(), "the interrupt after %d", gone)
        m.write(at, 5 << 3, x)
        m.imset(name)
        need(not took(), "one interrupt")
        how = rnd.randrange(0 if y else 2, 4)                   # (0 and 1: the bus clock is CPU 0's, which can't stand)
        sets_off()
        if how == 0:                                            # the CPU that wrote stands still: until it goes on
            for _ in range(rnd.randrange(1, 9)):
                far(m.hz // 1000, y)
                need(not took(), "the interrupt while the CPU that wrote stands")
            U64.from_address(m.cpuat[y] + R4K_NOW).value += gone - 1
            m.tick()
            need(not took(), "the interrupt before that CPU is through")
            U64.from_address(m.cpuat[y] + R4K_NOW).value += 1
            m.tick()
            need(took(), "the interrupt once it has gone on")
        elif how == 1:                                          # it stands for good: 10 ms
            far(m.hz // 1000 * 99 // 10, y)
            need(not took(), "the interrupt after 9.9 ms")
            far(m.hz // 1000 * 3 // 10, y)
            need(took(), "the interrupt after 10.2 ms")
        elif how == 2:                                          # turned off, or the port reset
            if rnd.randrange(2):
                wr(1, 0, y)
            else:
                wr(9, 0x48 if ch else 0x88, y)
            far(gone)
            need(not took(), "the interrupt of a transmitter that is off")
        else:                                                   # another character: from that one on
            far(gone - 1)
            m.write(at + 16, 66, y)
            far(gone - 1)
            need(not took(), "the interrupt too early for the last character")
            far(1)
            need(took(), "the interrupt after the last character")
        m.put_now()
        wr(1, 0, x)
        m.imset(name)
        m.took(level, x)


def t_parallel():
    m = Machine(1)
    for _ in range(60):
        n, setup, width, hold = rnd.randrange(1, 4096), rnd.randrange(1, 8), rnd.randrange(1, 20), rnd.randrange(1, 8)
        ctl = setup << 24 | hold << 16 | width << 7 | 8
        took = n * (setup + width + hold)                       # us
        m.write(EPC + 0xa310, n)
        m.imset("pport")
        m.write(EPC + 0xa320, 0xffffffff00000000 | ctl)
        need(not m.took(LEVEL["pport"]), "before the start")
        m.write(EPC + 0xa320, 0xffffffff00000000 | ctl | 0x20)  # (one store: not with all bits first)
        m.us(took - 2)
        need(not m.took(LEVEL["pport"]), "%d bytes after %d us of %d", n, took - 2, took)
        same(m.read(EPC + 0xa318), 0, "the count before the end")
        m.us(3)
        need(m.took(LEVEL["pport"]), "%d bytes after %d us", n, took)
        same(m.read(EPC + 0xa318), n, "the count")
        m.write(EPC + 0xa320, ctl)
        m.imset("pport")
        need(not m.took(LEVEL["pport"]), "after the stop")
    m.write(EPC + 0xa320, 0x01010028)                           # nobody acknowledges: it waits
    m.write(EPC + 0xa320, 0)
    m.write(EPC + 0xa320, 0x01010020)
    m.us(10 ** 6)
    need(not m.took(LEVEL["pport"]), "a transfer without an acknowledge")


# ── the Ethernet ────────────────────────────────────────────────────────────────────────────────
class Net:
    """the Ethernet's registers and rings, as a driver has them"""
    TCMD, RCMD, TLIMIT, TINDEX, TTOP, TBPTR, TSTAT = (EPC + 0xa200 + r for r in (0x30, 0x38, 0x60, 0x68, 0x70, 0x78, 0x80))
    RLIMIT, RINDEX, RTOP, RBPTR, RSTAT = (EPC + 0xa200 + r for r in (0xb0, 0xb8, 0xc0, 0xc8, 0xd0))
    PRSTSET, PRSTCLR = EPC + 0xa408, EPC + 0xa410
    T, R = 0x40000, 0x80000

    def __init__(self, m, take, tlog=3, rlog=3):
        self.m = m
        m.write(self.PRSTSET, 0x200)
        m.write(self.PRSTCLR, 0x200)
        m.write(self.TCMD, 0)
        for i, b in enumerate(m.mac):
            m.write(EPC + 0xa200 + 8 * i, b)
        for base, at in ((0x50, self.T), (0xa0, self.R)):
            m.write(EPC + 0xa200 + base, at)
            m.write(EPC + 0xa208 + base, 0)
        m.write(self.TLIMIT, tlog)
        m.write(self.RLIMIT, rlog)
        self.tn, self.rn = 2 << tlog, 2 << rlog
        self.tx, self.rx = m.read(self.TINDEX), m.read(self.RINDEX)
        m.write(self.RTOP, self.rx - 1 & self.rn - 1)
        m.write(self.TCMD, 0x08)
        m.write(self.RCMD, take << 6 | 0x30 | 0x08)
        self.arm(3)

    def arm(self, hold=3):
        self.m.write(self.PRSTCLR, 0x190)
        self.m.write(self.PRSTSET, hold << 7 | 0x10)
        self.m.imset("net")

    def send(self, *frames):
        for f in frames:
            at = self.T + self.tx * 2048
            self.m.put(at, struct.pack("<H", len(f)) + f)
            self.m.put(at + 2044, b"\0" * 4)
            self.tx = self.tx + 1 & self.tn - 1
        works = ctypes.c_uint32.in_dll(dll, "mt_works")
        before = works.value
        self.m.write(self.TTOP, self.tx)
        need(works.value == before + 1, "the EPC's frames: the system thread wasn't called")

    def recv(self):
        """the frames received, with their status words"""
        out = []
        while self.rx != self.m.read(self.RINDEX):
            at = self.R + self.rx * 2048
            w = struct.unpack(">I", self.m.get(at + 2044, 4))[0]
            out.append((self.m.get(at + 2, w & 0x7ff), w >> 16))
            self.rx = self.rx + 1 & self.rn - 1
        self.m.write(self.RTOP, self.rx - 1 & self.rn - 1)
        return out


def frame(m, to, n=None):
    n = n or rnd.randrange(60, 1515)
    dst = {"me": m.mac, "all": b"\xff" * 6, "group": bytes([1]) + rnd.randbytes(5), "other": bytes([4]) + rnd.randbytes(5)}[to]
    return (dst + rnd.randbytes(n))[:n]


def t_loopback():
    for take in range(4):
        m = Machine(1)
        net = Net(m, take, rnd.randrange(1, 7), 6)
        m.write(EPC + 0x8010, 1)
        m.write(EPC + 0x8018, 1)
        for _ in range(60):
            kinds = [rnd.choice(("me", "all", "group", "other")) for _ in range(rnd.randrange(1, net.tn))]
            frames = [frame(m, k, rnd.choice((None, None, 60, 1514, 14, 59))) for k in kinds]
            net.arm()
            m.took(LEVEL["net"])
            first = net.tx
            net.send(*frames)
            want = [(f, 0x30 if len(f) >= 60 else 0x18) for f, k in zip(frames, kinds)
                    if take == 1 or take > 1 and (k in ("me", "all") or take == 3 and k == "group")]
            m.tick()
            got = net.recv()
            same([(len(f), s) for f, s in got], [(len(f), s) for f, s in want], "what is heard of %r, taking %d", kinds, take)
            same(got, want, "the frames heard")
            same(m.read(net.TINDEX), net.tx, "TINDEX")
            for i, f in enumerate(frames):
                same(m.get(net.T + (first + i) % net.tn * 2048 + 2044, 4), struct.pack(">I", 0x00081000 | len(f)), "a sent frame's status")
            same((m.read(net.TSTAT), m.read(net.TBPTR)), (0x81000 | len(frames[-1]), len(frames[-1]) + 2), "TSTAT, TBPTR")
            if want:
                same((m.read(net.RSTAT), m.read(net.RBPTR)), (want[-1][1] << 16 | len(want[-1][0]), len(want[-1][0]) + 2), "RSTAT, RBPTR")
            need(m.took(LEVEL["net"]), "the interrupt")
    # TTOP outside the ring: it goes on and on, a frame a tick (SGI's field ide: enet_xmit)
    m = Machine(1)
    net = Net(m, 1, 0, 6)
    m.write(EPC + 0x8010, 1)
    m.write(EPC + 0x8018, 1)
    m.put(net.T, struct.pack("<H", 100) + bytes(100))
    m.put(net.T + 2048, struct.pack("<H", 200) + bytes(200))
    m.write(net.TTOP, 0x61)
    heard = [len(f) for f, _ in net.recv()]
    for _ in range(5):
        m.tick()
        heard += [len(f) for f, _ in net.recv()]
    need(len(heard) in (6, 7) and set(heard) == {100, 200}, "a ring without an end: %r", heard)


def t_holdoff():
    m = Machine(1)
    for hold, ms in ((0, 2.5), (1, 1.5), (2, 0.8), (3, 0)):
        net = Net(m, 2)
        m.took(LEVEL["net"])
        net.arm(hold)
        net.send(frame(m, "other"))
        if ms:
            m.us(ms * 1000 - 20)
            need(not m.took(LEVEL["net"]), "the interrupt before its %.1f ms", ms)
        m.us(40)
        need(m.took(LEVEL["net"]), "the interrupt after its %.1f ms", ms)
        net.arm(hold)                                           # armed again: the event is gone
        m.us(5000)
        need(not m.took(LEVEL["net"]), "a second interrupt for one frame")
    inbox = inboxes(m)                                          # a frame of B2R's own machine's doesn't wait
    var("g_net_on").value = 1
    for enable in (0, 0x30):
        for sides in (("net",), ("link",), ("net", "link"), ("net", "net"), ("link", "link")):
            net = Net(m, 2)
            m.write(net.RCMD, 0x80 | enable)
            m.took(LEVEL["net"])
            net.arm(0)
            for side in sides:
                inbox[side].append(frame(m, "me"))
                m.us(30)
            same(m.took(LEVEL["net"]), int(enable and "link" in sides), "the interrupt at once, for %r", sides)
            m.us(2600)
            same(m.took(LEVEL["net"]), int(enable and "link" not in sides), "the interrupt later, for %r", sides)
            same(len(net.recv()), len(sides), "received")
    var("g_net_on").value = 0


def inboxes(m):
    """what is on its way to the Ethernet: from B2R's own machine, and from the wire"""
    inbox, bufs = {"link": [], "net": []}, []

    def peek(side):
        def f(*_):
            if not inbox[side]:
                return 0
            fr = inbox[side][0]
            bufs[:] = [ctypes.create_string_buffer(struct.pack("<II", len(fr) + 4, 0) + fr + b"FCS!", len(fr) + 12)]
            return ctypes.addressof(bufs[0])
        return f
    m.plug.update({
        "link_rx_peek": peek("link"), "net_rx_peek": peek("net"),
        "link_rx_pop": lambda *_: inbox["link"].pop(0) and 0, "net_rx_pop": lambda *_: inbox["net"].pop(0) and 0,
        "link_rx_drop": lambda *_: inbox["link"].clear()})
    return inbox


def t_wire():
    m = Machine(1)
    inbox, sent, taken, room = inboxes(m), {"link": [], "net": []}, [], [1]
    ours = bytes([2, 9, 9, 9, 9, 9])                            # B2R's own machine's address
    m.plug.update({
        "link_tx": lambda f, n, *_: sent["link"].append(ctypes.string_at(f, n)) or (sent["link"][-1][:6] == ours and 1),
        "net_tx": lambda f, n, *_: sent["net"].append(ctypes.string_at(f, n)),
        "net_tx_room": lambda *_: room[0], "net_tx_kick": lambda *_: taken.append("kick"),
        "link_alien": lambda f, n, *_: ctypes.string_at(f + 6, 6) == ours,
        "net_filter": lambda a, every, *_: taken.append((ctypes.string_at(a, 6), every & M32))})
    for on in (0, 1):
        var("g_net_on").value = on
        net = Net(m, 2, 3, 2)
        if on:
            same(taken, [(m.mac, 0)], "the wire's filter")
        del taken[:]
        for _ in range(80):
            frames = [frame(m, rnd.choice(("other", "all"))) if rnd.random() < 0.6 else ours + rnd.randbytes(80) for _ in range(rnd.randrange(1, 6))]
            sent["link"], sent["net"] = [], []
            room[0] = rnd.random() < 0.7
            net.send(*frames)
            if on and not room[0]:                              # the wire's ring is full: at a later tick
                same(sent, {"link": [], "net": []}, "sent without room")
                m.tick()
                same(sent["net"], [], "sent without room, a tick later")
                room[0] = 1
                m.tick()
            same(sent["link"], frames, "to B2R's own machine")
            same(sent["net"], [f for f in frames if f[:6] != ours] if on else [], "to the wire")
            same(m.read(net.TINDEX), net.tx, "TINDEX")
        counts = [var(n).value for n in ("g_net_taken", "g_net_unwanted")]
        n_mine = n_not = 0
        for _ in range(60):
            mine, other = [], []
            for side in ("link", "net"):
                for _ in range(rnd.choice((0, 1, 3, 12))):
                    k = rnd.choice(("me", "all", "group", "other"))
                    f = frame(m, k)
                    if rnd.random() < 0.2:
                        f = f[:6] + ours + f[12:]               # B2R's own, come back by the wire
                    inbox[side].append(f)
                    good = k in ("me", "all") and (side == "link" or on and f[6:12] != ours)
                    if good:
                        mine.append(f)
                    if side == "net" and on:
                        n_mine, n_not = n_mine + good, n_not + (not good)
            m.tick()
            got = net.recv()
            while True:                                         # (more than the ring holds: the rest waits)
                m.tick()
                more = net.recv()
                if not more:
                    break
                got += more
            same([f for f, _ in got], mine, "received")
            need(all(s == 0x30 for _, s in got), "their status")
            same((inbox["link"], inbox["net"] if on else []), ([], []), "left on the wire")
            inbox["net"].clear()
        same([var(n).value - c for n, c in zip(("g_net_taken", "g_net_unwanted"), counts)], [n_mine, n_not], "the wire's counts")
    m.write(net.RCMD, 0)                                        # the receiver off: nothing waits for it
    inbox["net"], inbox["link"] = [frame(m, "me")] * 3, [frame(m, "me")] * 3
    m.tick()
    same((inbox, net.recv()), ({"link": [], "net": []}, []), "frames for a receiver that is off")


# ── SCSI ────────────────────────────────────────────────────────────────────────────────────────
NEXT, GO = 0x16 << 14 | 1 << 27, 0x16 << 14                     # "never" (the next word), "always" (the jump)


def op(phase, cond=NEXT, jump=0, reg=0, count=0, fifo=False, stop=0, int_=0):
    """a word of a WD33C95A's program"""
    return (not fifo) | reg << 1 | count << 6 | phase << 10 | cond | jump << 19 | stop << 28 | int_ << 29


SELA, MSGO, CMD, DATAI, DATAO, STAT, MSGI, DATN, NACK = 10, 6, 2, 1, 0, 3, 7, 14, 15
PHASE, TCLAST = 0x10 << 14, 0x14 << 14
PROGRAM = [
    op(SELA),                                                   # 0  select the target, ATN on
    op(DATN),                                                   # 1  the identify message is the last byte
    op(MSGO, reg=0, count=1),                                   # 2
    op(CMD, reg=1, count=15),                                   # 3  the CDB, as long as its group is
    op(DATAI, PHASE, 8),                                        # 4  what does the target want?
    op(DATAO, PHASE, 9),                                        # 5
    op(STAT, PHASE, 10),                                        # 6
    op(STAT, GO, stop=1, int_=1),                               # 7  (something else: stop here)
    op(DATAI, TCLAST, 10, fifo=True),                           # 8
    op(DATAO, TCLAST, 10, fifo=True),                           # 9
    op(STAT, reg=20, count=1),                                  # 10
    op(MSGI, reg=21, count=1),                                  # 11
    op(NACK),                                                   # 12
    op(STAT, PHASE, 7),                                         # 13 the bus is free: UDISC, the normal end
]


class Wd:
    """a controller, as a driver has it"""

    def __init__(self, m, ch):
        self.m, self.ch, self.at, self.dma = m, ch, S1 + ch * 0x800, S1 + 0x2000 + ch * 0x800
        m.write(S1 + 0x6000, 1 | 0xe)                           # out of reset
        self.w(0, 1)                                            # the set-up page: the program
        self.w(17, 0)
        for word in PROGRAM:
            for i in range(4):
                self.w(18 + i, word >> 8 * i & 255)
        self.w(17, 0)
        got = [sum(self.r(18 + i) << 8 * i for i in range(4)) for _ in PROGRAM]
        same(got, PROGRAM, "the program read back")
        self.w(0, 0)
        self.w(5, 0x4f)                                         # ISRM (not the counter's), STOPUM, UEIM
        self.w(6, 0xff)
        self.w(7, 0xff)

    def r(self, n):
        return self.m.read(self.at + 16 * n)

    def w(self, n, v):
        self.m.write(self.at + 16 * n, v)

    def start(self, target, cdb, count, into, pages, off):
        m = self.m
        for i, b in enumerate(b"\xc0" + cdb):
            self.w(32 + i, b)
        self.w(13, target)
        m.put(0x3000 + self.ch * 0x400, struct.pack(">%dI" % len(pages), *(p >> 8 for p in pages)))
        m.write(self.dma + 0x10, 0x3000 + self.ch * 0x400)
        m.write(self.dma + 0x18, 0)
        m.write(self.dma + (0 if into else 8), off)
        if count:
            for i in range(3):
                self.w(16 + i, count >> 8 * i & 255)
            self.w(0, 0x10)                                     # LDTCL: the last part
        self.w(10, 0)                                           # SQADR: go


def t_scsi():
    m = Machine(1)
    sx = (ctypes.c_char * 32).in_dll(dll, "g_sx")
    disk = {}
    works = ctypes.c_uint32.in_dll(dll, "mt_works")
    m.plug["sdev_type"] = lambda ctl, t, *_: (ctl & M32, t & M32) in ((0, 1), (0, 5), (1, 3))

    def execute(ctl, t, lun, cdb):
        disk["cdb"] = (ctl & M32, t & M32, ctypes.string_at(cdb, 16))
        disk["buf"] = ctypes.create_string_buffer(bytes(disk["data"]), max(len(disk["data"]), 1))
        sx.raw = struct.pack("<IIIIQQ", disk["status"], disk["dir"], len(disk["data"]), 0, ctypes.addressof(disk["buf"]), 0)
    m.plug["sdev_exec"] = execute
    m.plug["sdev_out_done"] = lambda ctl, t, n, _: disk.__setitem__("done", n & M32)
    wds = [Wd(m, 0), Wd(m, 1)]
    for step in range(150):
        ch = rnd.randrange(2)
        wd, target = wds[ch], (rnd.choice((1, 5)), 3)[ch]
        kind = rnd.choice(("in", "in", "out", "none", "short"))
        n = 0 if kind == "none" else rnd.choice((1, 18, 36, 512, 4096, 65536 - 512))
        group = rnd.choice((0, 1, 2, 5))
        cdb = bytes([group << 5 | rnd.randrange(32)]) + rnd.randbytes({0: 5, 1: 9, 2: 9, 5: 11}[group])
        off = rnd.randrange(0, 4096, 4)
        pages = [0x100000 + 0x1000 * p for p in rnd.sample(range(256), 18)]
        want = n + (512 if kind == "short" else 0)
        here = rnd.randbytes(n)
        before = {p: m.get(p, 4096) for p in pages}
        if kind == "out":
            flat = bytearray(b"".join(before.values()))
            flat[off:off + n] = here
            for i, p in enumerate(pages):
                m.put(p, flat[i * 4096:i * 4096 + 4096])
                before[p] = bytes(flat[i * 4096:i * 4096 + 4096])
        disk.update(data=bytes(n) if kind == "out" else here, dir={"none": 0, "out": 2}.get(kind, 1), status=rnd.choice((0, 2)), done=None)
        works.value = 0
        wd.start(target, cdb, want, kind != "out", pages, off)
        same(works.value, 1, "the system thread, called at the start")
        for _ in range(400):
            if m.read(S1 + 0x6000) >> (20 + ch) & 1:
                break
            m.adv(4000)
        need(m.took(LEVEL["scsi%d" % ch]), "%s: the interrupt", kind)
        same(disk["cdb"][:2], (ch, target), "the target")
        same(disk["cdb"][2][:len(cdb)], cdb, "the CDB")
        isr = wd.r(2)
        need(isr & 0x80, "ISR")
        if kind == "short":                                     # the target went to its status before the count's end
            same((wd.r(4), wd.r(10)), (0x40, 8), "%s: UEI, where it stopped", kind)
            same(wd.r(16) | wd.r(17) << 8 | wd.r(18) << 16, 512, "the bytes left")
            wd.w(0, 0x18)                                       # (the counter emptied), and on from the status
            wd.w(4, 0x40)
            wd.w(2, 0x7f)
            wd.w(10, 10)
            m.adv(4000)
            need(m.took(LEVEL["scsi%d" % ch]), "the interrupt of the rest")
        same((wd.r(4), wd.r(10)), (4, 13), "%s: UEI, where it ended", kind)
        same((wd.r(32 + 20), wd.r(32 + 21)), (disk["status"], 0), "the status, the message")
        flat = b"".join(m.get(p, 4096) for p in pages)
        if kind in ("in", "short"):
            old = b"".join(before.values())
            same(flat == old[:off] + here + old[off + n:], True, "%d bytes into memory at %#x", n, off)
        else:
            same(flat == b"".join(before.values()), True, "memory left alone")
        if kind == "out":
            same((disk["buf"].raw == here, disk["done"]), (True, n), "%d bytes out of memory", n)
        wd.w(10, 0)                                             # a start with an interrupt pending: rejected
        need(wd.r(2) & 0x40, "SREJ")
        wd.w(4, 0xff)
        wd.w(2, 0x7f)
        same((m.read(S1 + 0x6000) >> 20, m.took(LEVEL["scsi%d" % ch]) and 0), (0, 0), "the interrupt, cleared")
    wd = wds[0]                                                 # nobody at that number
    wd.start(2, bytes(6), 0, True, [0x100000], 0)
    m.adv(4001)
    same(m.read(S1 + 0x6000) >> 20, 0, "a selection that nobody has answered yet")
    m.adv(26000)
    need(m.took(LEVEL["scsi0"]), "the interrupt of the selection's time-out")
    same(wd.r(3), 2, "STOPU")
    wd.w(3, 2)
    same(m.read(S1 + 0x6000) >> 20, 0, "the time-out, cleared")
    resets = []
    m.plug["sdev_reset"] = lambda ctl, *_: resets.append(ctl & M32)
    wd.w(0, 0x20)                                               # the bus's reset line
    same((resets, wd.r(4)), ([0], 0x80), "a bus reset")
    for r, mask in ((0x4000, 0x7f), (0x4078, 0x7f), (0x4100, 15), (0x4218, 0x7f), (0x4310, 15)):
        m.write(S1 + r, 0xffff)
        same(m.read(S1 + r), mask, "the bus timing program's register %#x", r)


# ── the graphics adapter ────────────────────────────────────────────────────────────────────────
class Pipe:
    """what the command processor of one pipe must get, for what is stored"""

    def __init__(self):
        self.map = [0] * 64
        self.want, self.left, self.cmd, self.state, self.off = [], 0, 0, "command", False
        self.dm = {}

    def word(self, w):
        if self.off:
            self.want += [(0, w), (0, 1)]
        elif self.state == "command":
            self.cmd, self.state = w, "first"
        elif self.state == "first":
            tag = self.cmd & 0x3ff
            if self.cmd & 0x400:
                self.left, self.state = w, "counted" if w else "counted0"
                return
            self.left = self.map[tag & 63]
            self.state = "data" if self.left else "command"
            if tag & 63 or tag == 0x180:
                self.want.append((tag, w))
            elif tag == 0x1c0:
                self.left, self.state = w, "data" if w else "command"
            else:
                self.dm[tag] = w
                if tag == 0x040:
                    self.left, self.state = w, "data" if w else "command"
                    self.start = True
        else:
            self.want.append((self.cmd & 0x3ff if self.state == "counted" else 0, w))
            self.left -= 1
            self.state = "data" if self.left else "command"


def gfx(pipes=1, cpus=1, ram=1 << 22, family=19):
    m = Machine(cpus, ram, pipes, family=family)
    m.got = {p.at: [] for p in m.pipe}

    def fifo(off, w, *_):
        same(off & 7, 0, "a tag's offset")
        m.got["now"].append(((off & M32) >> 3, w & M32))
    m.got["now"] = []
    m.plug["pipe_fifo"] = fifo
    place, room = (U32 * 2048)(), [0]

    def take(n, *_):
        n &= M32
        need(0 < n <= 1024, "room for %d stores", n)
        room[0] = n
        ctypes.memset(place, 0xee, ctypes.sizeof(place))
        return ctypes.addressof(place)

    def give(n, *_):
        n &= M32
        need(n <= room[0], "%d stores, with room for %d", n, room[0])
        need(all(w == 0xeeeeeeee for w in place[2 * (room[0] + 7 & ~7):]), "what is past the room for %d is left alone", room[0])
        for i in range(n):
            fifo(place[2 * i], place[2 * i + 1])
        m.runs.append(n)
        room[0] = 0
    m.runs = []
    m.plug["pipe_take"], m.plug["pipe_give"] = take, give
    return m


def mapper(m, p, gfx=GFX):
    """random numbers of data words"""
    for i in range(64):
        p.map[i] = rnd.choice((0, 0, 1, 2, 3, 7, 15, 31))
        m.write(gfx + 0x8800 + 8 * i, p.map[i] << 4 | rnd.choice((0, 0x3000)))
        same(m.read(gfx + 0x8800 + 8 * i), p.map[i] << 4, "CMD_MAPPER %d", i)


def store(m, p, words, dst, cpu=0):
    """words of the stream, in stores of any kind: [(command or None, word)...]; an IP25's: each a word of its own,
    the commands too, all at one address"""
    m.write(WGDST, dst, cpu)
    i = 0
    if m.family == 25:
        for cmd, w in words:
            for v in (w,) if cmd is None else (cmd, w):
                m.sw(GATHER, v, cpu)
        return
    while i < len(words):
        cmd, w = words[i]
        if cmd is None and i + 1 < len(words) and words[i + 1][0] is None and rnd.random() < 0.5:
            m.write(GATHER, w << 32 | words[i + 1][1], cpu)     # a doubleword, data alone
            i += 2
            continue
        if cmd is not None and cmd >> 5 & 7 == 0 and cmd & 0x1f == 0 and not cmd & 0xff:
            cmd = None                                          # (a command that a store can't carry: in the stream)
            m.sw(GATHER + 12, words[i][0], cpu)
        off = GATHER | (cmd or 0) << 5
        if i + 1 < len(words) and words[i + 1][0] is None and rnd.random() < 0.5:
            m.write(off, w << 32 | words[i + 1][1], cpu)
            i += 2
        else:
            m.sw(off + 12, w, cpu)
            i += 1
    return


def commands(p, n, dma=False):
    """a stream of n commands: [(command, its first word), (None, data)...]; dma: without the DMA's own"""
    out = []
    for _ in range(n):
        own = () if dma else (0x080, 0x0c0, 0x100, 0x140, 0x300, 0x340)
        cmd = rnd.choice((rnd.randrange(1, 0x400), rnd.randrange(1, 0x400) | 0x400, 0x180, 0x1c0) + own)
        if cmd & 0xff == 0xff or cmd & 0x43f == 0 and cmd not in (0x180, 0x1c0) + own:
            continue
        tag = cmd & 0x3ff
        if cmd & 0x400:
            k = rnd.choice((1, 2, 5, 40))
            data = [k] + [rnd.getrandbits(32) for _ in range(k)]
        elif tag == 0x1c0:
            k = rnd.choice((0, 1, 9))
            data = [k] + [rnd.getrandbits(32) for _ in range(k)]
        else:
            data = [rnd.getrandbits(32) for _ in range(p.map[tag & 63] + 1)]
        out += [(cmd, data[0])] + [(None, w) for w in data[1:]]
    return out


def feed(p, words):
    for cmd, w in words:
        if cmd is not None:
            p.word(cmd)
        p.word(w)


def t_stream():
    for pipes, family in ((1, 19), (2, 19), (3, 19), (1, 25), (2, 25)):
        m = gfx(pipes, 2, family=family)
        model = [Pipe() for _ in range(pipes)]
        at = [GFX, GFX + 0x10000, GFX2][:pipes]                 # (the third: the second IO4's, window 2)
        for i in range(pipes):
            mapper(m, model[i], at[i])
        dst = [1 << 30 | 2 << 27, 1 << 30 | 3 << 27, 2 << 30 | 2 << 27][:pipes]
        for _ in range(250):
            i = rnd.randrange(pipes)
            m.got["now"], model[i].want = [], []
            words = commands(model[i], rnd.randrange(1, 8))
            feed(model[i], words)
            store(m, model[i], words, dst[i], rnd.randrange(2))
            for _ in range(rnd.randrange(3) if family == 19 else 0):     # "send what you have": nothing
                m.sw(GATHER | rnd.choice((0xff, 0x1ff, 0x2ff, 0x3ff)) << 5 | 12, 0)
            same(m.got["now"], model[i].want, "pipe %d gets", i)
            need(var("g_idle_active").value, "the guest is busy")
    m.got["now"] = []                                           # a destination that isn't there
    m.write(WGDST, 1 << 30 | 5 << 27)
    m.sw(GATHER | 0x21 << 5 | 12, 5)
    same(m.got["now"], [], "a store for nobody")


def t_runs():
    """the CPUs on threads: stores of any kind, whatever the stream is at: as one at a time (fcg_store_n's runs)"""
    def number(kinds):
        while True:
            n = rnd.choice((rnd.randrange(0x800), 1, 0x21, 0x1c0, 0x180, 0x3f, 0x7f, 0x401, 0)[:kinds])
            if n & 0x3ff != 0x040 and (n & 0xff or not n):      # (not the DMA's start, t_dma's, nor one that says data)
                return n
    for kinds, wrong in ((1, 0.5), (9, 0.5), (3, 0.02), (3, 0.0)):
        for counts in ((0,), (0, 1, 2, 3), (2,), (7, 30, 31), (0, 1, 2, 31)):
            m = gfx(1, 1)
            p = Pipe()
            for i in range(64):
                p.map[i] = rnd.choice(counts)
                m.write(GFX + 0x8800 + 8 * i, p.map[i] << 4)
            m.threads(True)
            m.write(WGDST, 1 << 30 | 2 << 27)
            for _ in range(60):
                m.got["now"], p.want = [], []
                for _ in range(rnd.choice((1, 2, 7, 8, 9, 63, 64, 65, 127, 200))):
                    due = p.state == "command"
                    if rnd.random() < wrong:
                        due = not due
                    at, w = (number(kinds) if due else 0), rnd.getrandbits(22) << 10 | number(kinds) & 0x3ff
                    if at & 0xff == 0xff:
                        continue
                    if at & 0x400 and p.state == "command" or p.state == "first" and p.cmd & 0x400:
                        w = rnd.choice((1, 2, 9, 70))           # (a count)
                    elif at == 0x1c0 or p.state == "first" and p.cmd & 0x3ff == 0x1c0:
                        w = rnd.choice((0, 1, 9, 70))
                    which = rnd.choice((0, 8, 12)) if at else rnd.choice((0, 4, 8, 12))
                    if not at and which == 4:
                        at = rnd.choice((0, 0x21, 0x440, 0x4ff))  # (the second word of a doubleword: data)
                        m.sw(GATHER | at << 5 | 4, w)
                        if at == 0x4ff:                         # (it looks at the address alone: a flush)
                            same(m.got["now"], p.want + m.got["now"][len(p.want):], "a flush's second word")
                    else:
                        m.sw(GATHER | at << 5 | which, w)
                        if at:
                            p.word(at)
                    p.word(w)
                dll.wg_hand(m.nodeat[0])
                m.ok()
                at = next((i for i, (a, b) in enumerate(zip(m.got["now"], p.want)) if a != b), min(len(m.got["now"]), len(p.want)))
                same(m.got["now"][at:at + 4], p.want[at:at + 4], "entry %d of %d (%d kinds, %g wrong, counts %r)", at, len(p.want), kinds, wrong, counts)


def t_runs25():
    """the same on an IP25, where a command's number is a word of the stream: in pieces of any length, a context
    switch and the FCG's own commands among them"""
    for own in (0.3, 0.02, 0.0):
        for counts in ((0,), (0, 1, 2, 3), (2,), (7, 30, 31), (0, 1, 2, 31), (8, 9, 15, 16, 17)):
            m = gfx(1, 1, family=25)
            p = Pipe()
            for i in range(64):
                p.map[i] = rnd.choice(counts)
                m.write(GFX + 0x8800 + 8 * i, p.map[i] << 4)
            m.threads(True)
            m.write(WGDST, 1 << 30 | 2 << 27)
            for _ in range(80):
                m.got["now"], p.want = [], []
                for _ in range(rnd.choice((1, 2, 3, 7, 8, 9, 63, 64, 65, 127, 200, 511, 512, 700))):
                    w = rnd.getrandbits(32)
                    if p.state == "command":
                        w = rnd.randrange(1, 64) | rnd.getrandbits(4) << 6 | rnd.getrandbits(21) << 11
                        if rnd.random() < own:                  # (not the DMA's start, 0x040: t_dma's)
                            w = rnd.choice((0x1c0, 0x180, 0x080, 0x300, w | 0x400))
                    elif p.state == "first" and p.cmd & 0x400:
                        w = rnd.choice((1, 2, 9, 70))           # (a count)
                    elif p.state == "first" and p.cmd & 0x3ff == 0x1c0:
                        w = rnd.choice((0, 1, 9, 70))
                    m.sw(GATHER, w)
                    p.word(w)
                dll.wg_hand(m.nodeat[0])
                m.ok()
                at = next((i for i, (a, b) in enumerate(zip(m.got["now"], p.want)) if a != b), min(len(m.got["now"]), len(p.want)))
                same(m.got["now"][at:at + 4], p.want[at:at + 4], "entry %d of %d (%g own, counts %r)", at, len(p.want), own, counts)


def t_gatherers():
    """the CPUs on threads: each gathers its stores, and gives them to the FIFO together: at a flush command (a
    program's: once half of WG_MAX are there, or when the CPU goes to the kernel), at WG_MAX, before any other access
    of its own, or when its thread comes out of the core.  (An IP25's programs have no such command: they read the
    FCG's page and the bus clock)"""
    for pipes, family in ((1, 19), (2, 19), (3, 19), (1, 25), (2, 25)):
        m = gfx(pipes, 4, family=family)
        shown = []                                              # (what has been published)
        m.plug["pipe_publish"] = lambda *_: shown.append(len(m.got["now"])) or 0
        model = [Pipe() for _ in range(pipes)]
        at = [GFX, GFX + 0x10000, GFX2][:pipes]
        for i in range(pipes):
            mapper(m, model[i], at[i])
        dst = [1 << 30 | 2 << 27, 1 << 30 | 3 << 27, 2 << 30 | 2 << 27][:pipes]
        m.threads(True)
        for step in range(400):
            i, c, other = rnd.randrange(pipes), rnd.randrange(4), rnd.randrange(4)
            m.got["now"], model[i].want = [], []
            shown.clear()
            words = commands(model[i], rnd.choice((1, 3, 8, 8, 150)))
            feed(model[i], words)
            store(m, model[i], words, dst[i], c)
            got = list(m.got["now"])
            same(got, model[i].want[:len(got)], "pipe %d gets first", i)
            made = len(words) + sum(cmd is not None for cmd, _ in words)    # (at most: a command may go by itself)
            need(made > 512 or not got, "they are kept")
            if other != c:                                      # (another CPU's accesses leave them there)
                m.read(WGDST, cpu=other)
                if family == 19:
                    m.sw(GATHER | 0xff << 5 | 12, 0, other)
                same(len(m.got["now"]), len(got), "after another CPU's flush")
            how = rnd.randrange(5) if family == 19 else rnd.randrange(1, 5)
            waiting = U32.from_address(m.cpuat[c] + R4K_POST_N)
            if how == 0:
                status = U64.from_address(m.cpuat[c] + R4K_CP0 + 8 * 12)
                status.value = 0xff00 | rnd.choice((0x10, 0x11, 0x11, 0x13, 0x15, 1))   # (a program's, or the kernel's)
                n = waiting.value + 1
                m.sw(GATHER | rnd.choice((0xff, 0x1ff, 0x2ff, 0x3ff)) << 5 | 12, 0, c)
                if status.value & 0x1e == 0x10 and n < 256:
                    same((waiting.value, len(m.got["now"])), (n, len(got)), "a program's flush: the words that wait, and those gone")
                    status.value |= 2                           # (the core, when it has taken an exception)
                    dll.wg_flush(m.nodeat[c])
                same(waiting.value, 0, "the words that wait")
            elif how == 1:
                same(m.read(GATHER, cpu=c), 0, "EV_WGCOUNT")
            elif how == 2:
                m.write(WGDST, dst[rnd.randrange(pipes)], c)
            elif how == 3:
                for pa in (SPNUM, HPIL, CEL):                   # (its CC's own registers don't: they go past it)
                    m.read(pa, cpu=c)
                m.write(CEL, 0, c)
                same(len(m.got["now"]), len(got), "after its CC's own registers")
                same(m.read(ILE, 1, cpu=c), 0, "a register's high word")
            else:
                dll.wg_hand(m.nodeat[c])
            m.ok()
            same(m.got["now"], model[i].want, "pipe %d gets", i)
            need(not words or shown and shown[-1] == len(m.got["now"]), "all is published")
        # more than it holds, without a flush
        p, cpu = model[0], 1
        m.write(WGDST, dst[0], cpu)
        m.got["now"], p.want = [], []
        for n in range(1, 2000):
            m.sw(GATHER + 12, n, cpu)
            p.word(n)
            if n % 512 == 0:
                same(m.got["now"], p.want, "a full gatherer's")
            else:
                need(len(m.got["now"]) <= len(p.want), "no more than was stored")
        dll.wg_hand(m.nodeat[cpu])
        same(m.got["now"], p.want, "the rest")
        need(sum(m.runs) > 10000, "most go in runs: %d", sum(m.runs))
        m.got["now"] = []
        dll.wg_hand(m.nodeat[cpu])
        same(m.got["now"], [], "an empty gatherer's")


def t_halves():
    """the CPUs on threads: a doubleword's two halves to a register with the system thread's look between them, and
    a high word that stays alone"""
    m = Machine(2)
    m.threads(True)
    for _ in range(200):
        c, v = rnd.randrange(2), rnd.getrandbits(64)
        reg = rnd.choice((IP, IP + 8, WGDST))
        dll.mt19_bus_write(m.nodeat[c], reg, v >> 32, 15, m.now)
        before = m.read(reg, cpu=1 - c)
        for a in m.nodeat:
            dll.node_tick(a)
        dll.mt19_bus_write(m.nodeat[c], reg + 4, v & M32, 15, m.now)
        same(m.read(reg, cpu=c), v, "a doubleword with a look between its halves")
        same(m.read(reg, cpu=1 - c), before, "the other CPU's")
        w = rnd.getrandbits(32)                                 # (a lone high word writes the register, sd_flush)
        dll.mt19_bus_write(m.nodeat[c], reg, w, 15, m.now)
        if rnd.random() < 0.5:
            dll.wg_hand(m.nodeat[c])
        same(m.read(reg, cpu=c), w, "a lone high word")


def t_switch_threads():
    t_switch(True)


def t_interrupts_threads():
    t_interrupts(True)


def t_posts():
    """an interrupt that comes while the CPU moves its own EV_CEL, without the device lock: none may be lost"""
    m = Machine(2)
    m.threads(True)
    for level in (1, 63, 64, 100):
        m.write(CEL, 0, 1)
        m.write(ILE, 1, 1)
        rounds, place = 60000, (U64 * 2)()
        other = threading.Thread(target=dll.posts_int, args=(level << 8 | m.number(1), rounds, place))
        other.start()
        bad = dll.posts_cpu(m.nodeat[1], rounds, place)
        other.join()
        same(bad, 0, "level %d: the round whose interrupt is lost", level)


def t_cues():
    """what wakes the idle CPUs, on threads, against a model of it: memory that has woken one is looked at by the CPUs'
    threads from then on (mt19_woke), nothing else is, and a wait is ended only for a CPU whose list has changed; the
    system thread (mt19_find) finds every change, a posted pin and a CPU's own memory first; a piece that keeps changing
    and wakes nobody is forgotten"""
    loops, park, kicked, whole, size, n_, at_, va_, was_, most, PIECE, CUES, VAIN = (U64 * 13).in_dll(dll, "g_parked")
    loops = U64.from_address(loops).value
    CPUS, OWN, SHARED = 6, 4, 100                               # (the pieces, by number: four of each CPU's, then the shared)
    RUN, IDLE, WATCHED = 0, 1, 5
    m = Machine(CPUS, host=True)
    m.threads(True)
    where = lambda p: m.ram.at + 0x1000 + p * PIECE
    mem = lambda p: ctypes.string_at(where(p), PIECE) if p is not None else bytes(PIECE)
    word = lambda c: U32.from_address(park + 4 * c)
    dirty = lambda c: U32.from_address(m.nodeat[c] + NODE_DIRTY)
    mine = lambda p: p < CPUS * OWN
    lists = [None] * CPUS                                       # a parked CPU's: [piece, its contents then], in order
    own, shared, seen, vain = [None] * CPUS, [], [], []         # the cues
    dll.cues_none()
    for c in range(CPUS):
        word(c).value, dirty(c).value = RUN, 0

    def change(p):
        at = where(p) + rnd.randrange(PIECE)
        U8 = ctypes.c_uint8.from_address(at)
        U8.value ^= rnd.randrange(1, 256)

    def parks(c):
        ps = [c * OWN + i for i in range(OWN)] + [CPUS * OWN + p for p in rnd.sample(range(SHARED), rnd.choice((0, 2, 20, 60)))]
        rnd.shuffle(ps)
        a = loops + c * size
        U32.from_address(a + n_).value = len(ps)
        for i, p in enumerate(ps):
            U64.from_address(a + at_ + 8 * i).value = where(p)
            U64.from_address(a + va_ + 8 * i).value = (0xffffffffffffc000 + p * PIECE if mine(p) else
                                                       rnd.choice((0, 0xa800000000000000 + p * PIECE)))
            ctypes.memmove(a + was_ + PIECE * i, where(p), PIECE)
        lists[c] = [(p, mem(p)) for p in ps]
        if rnd.random() < .1:
            change(rnd.choice(ps))                              # (before it has parked)
        dll.park_cue(c)
        word(c).value = IDLE

    def changed(c):
        return [p for p, w in lists[c] if mem(p) != w] if lists[c] else []

    def woke(ended=.05):                                        # (how often its wait has ended already: no look then)
        k, n = U32.from_address(kicked), U64.from_address(whole).value
        k.value = rnd.random() < ended
        was = k.value
        dll.mt19_woke()
        moved = [i for i, p in enumerate(shared) if mem(p) != seen[i]]
        look = not was and bool(moved or any(own[c] in changed(c) for c in range(CPUS)))
        wakes = look and any(changed(c) for c in range(CPUS))
        same(k.value, int(was or wakes), "whether the system thread's wait ends")
        same(U64.from_address(whole).value - n, int(look), "whether the lists are looked at whole")
        if look:
            for i in moved:
                seen[i] = mem(shared[i])
            if moved:
                i = moved[0]
                vain[i] = 0 if wakes else vain[i] + 1
                if vain[i] >= VAIN:
                    shared[i] = None

    def find():
        want, cue = -1, None
        for c in range(CPUS):
            ps = changed(c)
            if lists[c] and dirty(c).value:
                want, cue = c, None
                break
            if any(mine(p) for p in ps):
                want, cue = c, [p for p in ps if mine(p)][-1]
                break
            if ps and want < 0:
                want, cue = c, ps[0]
        same(dll.mt19_find(0), want, "the CPU with something to do")
        if want < 0:
            return
        same(word(want).value, WATCHED, "its park word")
        if cue is None:
            pass
        elif mine(cue):
            own[want] = cue
        elif cue not in shared:
            if len(shared) == CUES:
                del shared[:], seen[:], vain[:]
            shared.append(cue), seen.append(mem(cue)), vain.append(0)
        dirty(want).value, word(want).value, lists[want] = 0, RUN, None

    for n in range(30000):
        what, c = rnd.randrange(12), rnd.randrange(CPUS)
        if what < 3 and not lists[c]:
            parks(c)
        elif what < 7:
            p = rnd.choice((c * OWN, c * OWN + rnd.randrange(OWN), CPUS * OWN + rnd.randrange(8), CPUS * OWN + rnd.randrange(SHARED + 8)))
            change(p)
            woke()
        elif what < 9:
            woke()
        elif what == 9 and rnd.random() < .2:
            dirty(c).value = bool(lists[c])
        elif what == 10 and rnd.random() < .01 and shared:      # one keeps changing, and everybody runs
            for c in range(CPUS):
                dirty(c).value, word(c).value, lists[c] = 0, RUN, None
            p = rnd.choice([p for p in shared if p is not None] or [CPUS * OWN])
            for _ in range(VAIN + 8):
                change(p)
                woke(0)
            need(p not in shared, "a piece that wakes nobody is forgotten")
        else:
            find()
        m.ok()


def t_clock_threads():
    """the CPUs on threads: the bus clock without the device lock: the host's time, never more, and never the same
    twice for one CPU; the comparator's match comes with the first time past it; a device clock far behind goes on by
    its own steps"""
    m = Machine(3, host=True)
    dev = var("g_dev_now", U64)
    m.adv(50_000)
    U64.from_address(m.cpuat[0] + R4K_CP0 + 8 * 12).value = 0x8001      # Status: IM7, IE: IRIX's clock runs
    m.tick()
    start, zero, mul = m.rtc(), dev.value, (10 ** 12 // 21000 << 32) // m.hz
    at = lambda t: start + ((t - zero) * mul >> 32)
    m.threads(True)
    time, seen, moved = [zero], [0] * 3, [0]
    tick = 25                                                   # (the host's clock: 10 MHz)

    def host(*_):
        time[0] += rnd.choice((0, 0, 1, 7, 30))
        return time[0] // tick * tick if time[0] - dev.value <= m.hz // 500 else M64

    def step(*_):
        moved[0] += 1
        time[0] += 3
        dev.value = max(dev.value, min(time[0] // tick * tick, dev.value + m.hz // 500))
    m.plug["dev_now"], m.plug["dev_update"] = host, step
    for c in range(3):
        m.write(ILE, 2, c)
    for n in range(4000):
        c, what = rnd.randrange(3), rnd.randrange(40)
        if what == 0:
            time[0] += rnd.randrange(m.hz // 100)               # (the system thread is late)
        elif what == 1:
            dev.value = max(dev.value, time[0] // tick * tick)  # (its pass)
        before, locked = time[0], moved[0]
        v = m.read(RTC, cpu=c) if what != 2 else m.read(RTC + 4, 1, c) | (seen[c] & ~M32)
        need(v > seen[c], "the clock goes on")
        need(at(time[0] // tick * tick) >= v, "and never past the host's time")
        if moved[0] == locked:
            need(v >= at(max(before // tick * tick, dev.value)) or what == 2, "the time that it is")
        else:
            same(v, at(dev.value), "the device clock's own step")
        seen[c] = v
    for n in range(300):                                        # the comparator
        c = rnd.randrange(3)
        dev.value = max(dev.value, time[0] // tick * tick)
        now, ticks = m.read(RTC, cpu=c), rnd.choice((2, 10, 100, 5000))
        for i in range(4):
            m.write(0x18008000 + 2 * 0x800 + c * 0x200 + 8 * (0x10 + i), now + ticks >> 8 * i & 255, c)
        m.write(CIPL124, 0x1f, c)
        while True:
            v = m.read(RTC, cpu=c)
            same(m.pins(c), 2 if v >= now + ticks else 0, "the comparator's pin %d ticks on of %d", v - now, ticks)
            if v >= now + ticks:
                break
            time[0] += rnd.choice((1, ticks, 2 * ticks))


def t_inputdma():
    m = gfx()
    p = Pipe()
    mapper(m, p)
    m.write(GFX + 0x8800, 0)                                    # (the own commands' counts are 1 word)
    p.map[0] = 0
    frames = rnd.sample(range(0x100, 0x400), 64)                # the pages of 256 KiB at the I/O address 0x40000000
    pte = 0x8000
    for i, f in enumerate(frames):
        m.put_word(pte + 4 * i, f)
    m.write(LARGE + 8 * (0x40000000 >> 21), 0x80000000 | pte >> 11)

    def poke(a, w):
        m.put_word(frames[a >> 12] << 12 | a & 0xfff, w)
    for _ in range(120):
        own = []
        stream = commands(p, rnd.randrange(1, 12), True)
        flat = [w for pair in stream for w in (pair if pair[0] is not None else pair[1:])]
        flat += [rnd.choice((0x21, 0x121))] + [rnd.getrandbits(32) for _ in range(p.map[0x21] + 1)]
        # the stream lies in memory in pieces
        pieces, used = [], rnd.randrange(0, 256, 4)
        rest = list(flat)
        while rest:
            n = min(len(rest), rnd.choice((1, 3, 50, 1500)))
            pieces.append((used, n))
            for w in rest[:n]:
                poke(used, w)
                used += 4
            rest = rest[n:]
            used += rnd.choice((0, 4, 0x1000))
        base = 0x40000000 - (gap := rnd.randrange(0, 1 << 20, 8))
        first = rnd.random() < 0.5 and pieces.pop(0) or None    # the first piece by its own registers
        m.got["now"], p.want = [], []
        own += [(0x300, base), (0x340, M32)]
        if first:
            own += [(0x100, first[0] + gap), (0x140, first[1])]
        if pieces:
            table = 0x3f000
            for i, (a, n) in enumerate(pieces):
                poke(table + 8 * i, a + gap)
                poke(table + 8 * i + 4, n)
            own += [(0x080, table + gap), (0x0c0, 2 * len(pieces))]
        for tag, w in own:
            m.write(WGDST, 1 << 30 | 2 << 27)
            m.sw(GATHER | 0x21 << 5 | 12, 0)                    # (any command first: the stream has an end there)
            p.word(0x21)
            p.word(0)
            for _ in range(p.map[0x21]):
                m.sw(GATHER + 12, 7)
                p.word(7)
            m.write(GATHER, tag << 32 | w)
            p.word(tag)
            p.word(w)
        m.write(GATHER, 0x040 << 32 | 0)
        p.state = "command"
        for w in flat:
            p.word(w)
        same(len(m.got["now"]), len(p.want), "%d words by input DMA", len(flat))
        same(m.got["now"], p.want, "input DMA")
        need(p.state == "command" and not p.left, "the model's end")


def t_switch(threads=False):
    m = gfx()
    p = Pipe()
    mapper(m, p)
    m.threads(threads)

    def flush():                                                # (on one thread a store goes out as it is made)
        m.read(ILE)
    dst = 1 << 30 | 2 << 27
    for _ in range(150):
        p.want, m.got["now"] = [], []
        words = commands(p, rnd.randrange(1, 5))
        cut = rnd.randrange(len(words) + 1)
        feed(p, words[:cut])
        store(m, p, words[:cut], dst)
        if rnd.random() < 0.3 and p.state == "command":         # a command word without its data
            m.sw(GATHER + 12, 0x123)
            p.word(0x123)
        pend, var_, left = p.state == "first", p.cmd >> 10 & 1, p.left if p.state != "first" else 0
        flush()
        same(m.got["now"], p.want, "before the switch")
        m.got["now"] = []
        m.write(GFX + 0x8a00, 0xc00 | 0x3ee)
        head = m.got["now"]
        same([t for t, _ in head], [0x3ee] + [0] * 6, "the tags of the switch's header")
        if p.state != "command" or pend:
            same(head[0][1], p.cmd & 0x3ff | var_ << 10 | 1 << 11 | pend << 13, "the command it stands in")
        same([w for _, w in head[1:]], [left] + [0] * 5, "what it misses")
        rest = [rnd.getrandbits(32) for _ in range(rnd.randrange(0, 20))]
        m.got["now"] = []
        for w in rest:
            m.sw(GATHER + 12, w)
        m.write(WGDST, dst | 1 << 16 | 1 << 15)
        m.sw(GATHER + 12, 0x399)
        flush()
        same(m.got["now"], [x for w in rest + [0x399] for x in ((0, w), (0, 1))], "the pairs")
        m.write(WGDST, dst)
        p.state, p.left = "command", 0
        p.want, m.got["now"] = [], []
        words = commands(p, 3)
        feed(p, words)
        store(m, p, words, dst)
        flush()
        same(m.got["now"], p.want, "after the switch")


def in_pipe(m, name, *args, pipe=0):
    """a call of the module's with the pipe in rbp, as the pipe's side makes it"""
    if not hasattr(in_pipe, "at"):
        in_pipe.at = k32.VirtualAlloc(None, 4096, 0x3000, 0x40)
        # push rbp; sub rsp, 32; mov rbp, r9; mov rax, [rsp + 80]; call rax; add rsp, 32; pop rbp; ret
        ctypes.memmove(in_pipe.at, bytes.fromhex("554883ec204c89cd488b442450ffd04883c4205dc3"), 21)
        in_pipe.call = ctypes.WINFUNCTYPE(U64, U64, U64, U64, P, P)(in_pipe.at)
    a = list(args) + [0] * (3 - len(args))
    in_pipe.call(*a, m.pipe[pipe].at, ctypes.cast(getattr(dll, name), P).value)
    m.ok()


def t_adapter():
    m = gfx(2, 4)
    calls = []
    for n in ("pipe_reset", "mpg_regs_reset", "mpg_odma_reset", "irixcur_reset", "mpg_gef_clear"):
        m.plug[n] = lambda *_, n=n: calls.append(n)
    vc = {}
    m.plug["mpg_vc_write"] = lambda a, v, *_: vc.__setitem__(a & M32, v & M32)
    m.plug["mpg_vc_read"] = lambda a, *_: vc.get(a & M32, 0)
    ee = []
    m.plug["mpg_ee_write"] = lambda a, v, *_: ee.append((a & M32, v & M32))
    m.plug["mpg_count"] = lambda *_: 0x1234
    jt = []
    m.plug["mpg_jt_tms"], m.plug["mpg_jt_data"] = (lambda v, *_: jt.append(("tms", v & M32))), (lambda v, *_: jt.append(("data", v & M32)))
    for i in range(2):
        at, big = GFX + 0x10000 * i, LARGE + (2 + i << 27)
        for base in (at, big):                                  # the large window begins with the small one
            same((m.read(base), m.read(base + 8)), (2, 0x20), "the F chip")
            same((m.read(base + 0x8000), m.read(base + 0x8000, 1), m.read(base + 0x8004, 1)), (0xee180000,) * 3, "the FCG's name")
            same(m.read(base + 0x9000), 0x1234, "the output DMA's count")
            same((m.read(base + 0x1000), m.read(base + 0x4000), m.read(base + 0xb000)), (0, 0, 0), "where nothing is")
        for r, mask in ((0x9880, 0xff), (0x98a0, 0xff), (0x98b0, 0xff), (0x9800, 0x3f), (0x8040, 0xff), (0xa008, 0xff0)):
            v = rnd.getrandbits(64)
            m.write(at + r, v)
            same((m.read(at + r), m.read(at + r, 1), m.read(big + r)), (v & mask,) * 3, "the register %#x", r)
            m.sw(at + r, v >> 32)                               # a word of either half
            same(m.read(at + r), v >> 32 & mask, "the register %#x by its first half", r)
        e = rnd.getrandbits(32)                                 # the F chip's errors: a read at 0x78 takes them
        m.write(at + 0x70, e)
        same([m.read(at + r) for r in (0x70, 0x78, 0x70, 0x78)], [e, e, 0, 0], "the F chip's errors")
        for _ in range(40):                                     # its address table: flushed by a page and a mask
            base, mask = rnd.getrandbits(21), rnd.getrandbits(21) & rnd.choice((0, 0x1fffff, rnd.getrandbits(21)))
            page = [base ^ rnd.getrandbits(21) & mask ^ rnd.choice((0, 1 << rnd.randrange(22))) | rnd.choice((0, 1 << 21)) for _ in range(8)]
            for k in range(8):
                m.write(at + 0x200 + 8 * k, page[k])
            m.write(at + 0x68, base << 32 | mask)
            same([m.read(at + 0x200 + 8 * k) for k in range(8)],
                 [p & 0x1fffff if (p ^ base) & ~mask & 0x1fffff == 0 else p for p in page], "the F chip's table, flushed")
        rnd_ee = rnd.randbytes(64)
        ctypes.memmove(P.from_address(m.pipe[i].at + PIPE_EEPROM).value + 0x500, rnd_ee, 64)
        for k in range(64):
            same(m.read(big + 0xc00000 + 8 * (0x500 + k)), rnd_ee[k] << 32 | rnd_ee[k], "the EEPROM")
        m.sw(big + 0xc00000 + 8 * 0x777 + 4, 0x5a)
        same(ee.pop(), (0x777, 0x5a), "an EEPROM's write")
        for _ in range(50):
            a, v = rnd.randrange(0x2000), rnd.getrandbits(32)
            m.sw(big + rnd.choice((0x800000, 0x900000, 0xa00000)) + 8 * a + 4, v)
            same(m.read(big + 0x800000 + 8 * a, 1), v, "the VC bus")
        m.sw(at + 0xa814, 0x1ff), m.sw(at + 0xa808, 0x155)
        same((jt, m.read(at + 0xa808)), ([("tms", 0xff), ("data", 0x55)], 0x55), "JTAG")
        for ges, code in ((1, 1), (2, 2), (4, 3), (6, 4), (8, 5), (10, 6), (12, 7)):    # SGI's venice_fcg.h
            var("g_pipe_nge").value = ges
            same((m.read(at + 0xa818), m.read(big + 0xa818, 1)), (code << 4 | 1,) * 2, "a board of %d GEs", ges)
        del jt[:]
        del calls[:]
        m.sw(at + 0x9900, 1)
        same(calls, ["mpg_gef_clear"], "the GEs' message taken")
        m.write(at + 0x58, 1)                                   # the reset of what is behind the F chip
        need("pipe_reset" in calls and "irixcur_reset" in calls, "its reset: %r", calls)
        same((m.read(at + 0x98a0), m.read(at + 8)), (0, 0x20), "after its reset")
    num = [m.read(SPNUM, cpu=i) for i in range(4)]
    for c in range(4):                                          # the interrupts
        m.write(GFX + 0x9800, num[c])
        for r, name, what in ((0x98a0, "fcg_retrace", "retrace"), (0x98b0, "fcg_overrun", "overrun")):
            m.write(GFX + r, LEVEL[what])
            in_pipe(m, name)
            need(not any(m.took(LEVEL[what], i) for i in range(4)), "%s, turned off", what)
            m.write(GFX + r, LEVEL[what] | 0x80)
            in_pipe(m, name)
            same([m.took(LEVEL[what], i) for i in range(4)], [int(i == c) for i in range(4)], "%s", what)
        level = rnd.randrange(128)
        dll.fcg_gef_int(level | num[c] << 7 | 0x4000)
        same([m.took(level, i) for i in range(4)], [int(i == c) for i in range(4)], "the GEs' own")
    var("g_fcg").value = 0                                      # a machine without graphics
    same(m.read(GFX + 0x8000), None, "no adapter")


def t_texlists():
    """the driver sets the adapter's interrupt destination (a word at 0x9800), and its search of the textures,
    within 256 KiB of the store, is the fixed one from then on (sys/irixfix.asm)"""
    old, new = texlists.words("texlists65_old"), texlists.words("texlists65_new")
    at, span, kernel = GFX + 0x9800, 0x40000, 0xa8 << 56
    for threads in (False, True):
        m = gfx()
        m.threads(threads)
        top = m.ram_size
        noise = [rnd.choice(old + new + [0]) for _ in range(top // 4)]

        def fill(*copies):
            """RAM with words of both at random, then these: (its place, the words)"""
            ram = list(noise)
            for pa, w in copies:
                ram[pa >> 2:(pa >> 2) + len(w)] = w
            ctypes.memmove(m.ram.at, struct.pack("<%dI" % len(ram), *ram), top)
            return ram

        def store(pc, ram, where, what):
            """the CPU at pc stores: the words at where are the new ones, and the rest is what it was"""
            U64.from_address(m.cpuat[0] + R4K_PC).value = pc & M64
            del m.stale[:]
            v = rnd.getrandbits(32)
            m.sw(at, v)
            want = list(ram)
            if where is not None:
                want[where >> 2:(where >> 2) + 51] = new
            need(ctypes.string_at(m.ram.at, top) == struct.pack("<%dI" % len(want), *want), "%s: memory", what)
            same(m.stale, [(where, 204)] if where is not None else [], "%s: what the CPUs have of it is stale", what)
            same(m.read(at), v & 0x3f, "%s: the register itself", what)
            return want

        for _ in range(8):
            pc = rnd.randrange(span, top - span, 4)
            pa = rnd.choice((pc - span, pc + span - 204, rnd.randrange(pc - span, pc + span - 203, 4)))
            pa2 = rnd.choice([x for x in (pa - 204, pa + 204, pc - span, pc + span - 204) if abs(x - pa) >= 204 and pc - span <= x <= pc + span - 204])
            ram = fill((pa, old))
            store(0xffffffff80000000 | pc, ram, None, "a 32-bit kernel")
            store(0x90 << 56 | pc, ram, None, "uncached code (the PROM's)")
            store(pc, ram, None, "a user's address")
            store(kernel | top + pc, ram, None, "no memory there")
            var("g_kfix_off").value = 1
            store(kernel | pc, ram, None, "-x")
            var("g_kfix_off").value = 0
            m.sw(GFX + rnd.choice((0x9804, 0x98a0, 0xa008)), 1)
            same(m.stale, [], "another register")
            ram = store(kernel | pc, ram, pa, "the driver")
            store(kernel | pc, ram, None, "the driver again")
            ram = fill((pa, old))
            store(kernel | rnd.choice((max(pa - span - 4, 0), pa + span + 4) if pa > span + 4 else (pa + span + 4,)), ram, None, "too far away")
            k = rnd.randrange(51)
            store(kernel | pc, fill((pa, old[:k] + [old[k] ^ 1 << rnd.randrange(32)] + old[k + 1:])), None, "a word that isn't IRIX's")
            store(kernel | pc, fill((pa, old), (pa2, old)), None, "two of them")
            store(kernel | pc, fill((pa, old), (pa2, new)), pa, "one that has been changed beside it")
        for pa, pc in (0, 0), (0, span - 4), (top - 204, top - 4), (top - 204, top - span + 4):      # memory's two ends
            store(kernel | pc, fill((pa, old)), pa, "at an end of memory")


def t_wakes():
    """the driver's wake-ups (sys/irixfix.asm), the IP25's and the IP19's: after the same store each handler that is
    SGI's, with whatever calls the link has put in, is the fixed one, its calls in their new places"""
    at, span, kernel = GFX + 0x9800, 0x40000, 0xa8 << 56
    names = [k + n for n in ("25", "19") for k in ("pickfeed", "idma", "deact", "heavy", "page", "vcstage")]      # (the table's order)
    lists = [(texlists.words(k + "_old"), texlists.words(k + "_new")) for k in names]
    m = gfx()
    noise = [rnd.choice([w for old, new in lists for w in old + new]) for _ in range(m.ram_size // 4)]
    for turn in range(24):
        pc = rnd.randrange(span, m.ram_size - span, 4)
        places = rnd.sample(range((pc - span) // 64 + 1, (pc + span) // 64 - 1), len(lists))
        ram, want, stale = list(noise), {}, []
        for place, (old, new) in zip(places, lists):
            old = [0x0c000000 | rnd.getrandbits(26) if w >> 26 == 3 else w for w in old]
            where = place * 64 >> 2
            if rnd.random() < 0.25:                             # one word another: not this driver
                k = rnd.choice([i for i, w in enumerate(old) if w >> 26 != 3])
                old[k] ^= 1 << rnd.randrange(26)
            else:
                want[where] = [old[(w & 0x3ffffff) - 1] if w >> 26 == 3 else w for w in new]
                stale.append((where * 4, 4 * len(new)))
            ram[where:where + len(old)] = old
        ctypes.memmove(m.ram.at, struct.pack("<%dI" % len(ram), *ram), m.ram_size)
        U64.from_address(m.cpuat[0] + R4K_PC).value = kernel | pc
        del m.stale[:]
        var("g_kfix_off").value = turn == 0
        m.sw(at, turn)
        var("g_kfix_off").value = 0
        if turn == 0:                                           # -x
            want, stale = {}, []
        for where, words in want.items():
            ram[where:where + len(words)] = words
        need(ctypes.string_at(m.ram.at, m.ram_size) == struct.pack("<%dI" % len(ram), *ram), "turn %d: memory", turn)
        same(m.stale, stale, "turn %d: what the CPUs have of it is stale", turn)


def straight(words, regs):
    """MIPS words one after the other up to a call and its delay slot: the stores in their order, the registers after
    them, where the call goes"""
    regs, stores, to = [0] + regs[1:], [], None
    for i, w in enumerate(words):
        op, s, t, d, n = w >> 26, w >> 21 & 31, w >> 16 & 31, w >> 11 & 31, (w & 0xffff) - ((w & 0x8000) << 1)
        need((to is None) == (i < len(words) - 1), "the call isn't the last but one")
        if op in (0x2b, 0x3f):                                  # sw, sd
            stores.append((regs[s] + n & M64, op, regs[t] & (M32 if op == 0x2b else M64)))
        elif op == 0x0f:                                        # lui
            regs[t] = n << 16 & M64
        elif op == 0x19:                                        # daddiu
            regs[t] = regs[s] + n & M64
        elif w >> 16 == 0x2400 | t:                             # li
            regs[t] = n & M64
        elif op == 0 and w & 0x7ff == 0x3c:                     # dsll32 rd, rt, 0
            regs[d] = regs[t] << 32 & M64
        elif op == 0 and w & 0x7ff in (0x2c, 0x2d):             # dadd, daddu
            regs[d] = regs[s] + regs[t] & M64
        elif op == 0 and w & 0x1f07ff == 0x9:                   # jalr
            to = regs[s]
        else:
            raise Bad("the word %#x" % w)
        need(regs[0] == 0, "$zero")
    return stores, regs, to


def t_imonopen():
    """IRIX 6.5.22's file monitor (sys/irixfix.asm, both kernels' form): the fixed words store what SGI's do, in the
    same order but for the flag, which comes last, call the same routine with the same argument and leave the same
    registers, but for the one the flag's value is in; and the kernel gets them where it has SGI's, and only there"""
    forms = []
    for name, spare in ("imon25", [24]), ("imon19", []):
        old, new, mask = (texlists.words("%s_%s" % (name, w)) for w in ("old", "new", "mask"))
        need(len(old) == len(new) == len(mask), "%s: %d, %d and %d words", name, len(old), len(new), len(mask))
        forms.append((old, new, mask))
        for _ in range(200):
            link = [rnd.getrandbits(32) & ~k for k in mask]     # (the pieces of addresses the link put in)
            regs = [rnd.getrandbits(64) for _ in range(32)]
            s0, r0, to0 = straight([w | x for w, x in zip(old, link)], regs)
            s1, r1, to1 = straight([w | x for w, x in zip(new, link)], regs)
            same(s0[0][1:], (0x2b, 1 if spare else regs[6] & M32), "%s: SGI's first store is the flag's", name)
            same(s1, s0[1:] + s0[:1], "%s: the stores", name)
            same(to1, to0, "%s: the call", name)
            same([r for r in range(32) if r0[r] != r1[r]], spare, "%s: the registers that differ", name)
    every = [w for f in forms for w in f[0] + f[1]] + [0]
    for size in (1 << 22, 1 << 24):
        m = gfx(ram=size)
        top = min(size, 0x800000)                               # (what irixfix_kernel looks at)
        noise = struct.pack("<65536I", *(rnd.choice(every) for _ in range(65536))) * (size >> 18)

        def fill(*copies):
            ram = bytearray(noise)
            for pa, w in copies:
                ram[pa:pa + 4 * len(w)] = struct.pack("<%dI" % len(w), *w)
            ctypes.memmove(m.ram.at, bytes(ram), size)
            return ram

        def look(ram, what, *wants):
            del m.stale[:]
            dll.ip19_irixfix_kernel()
            for pa, w in wants:
                ram[pa:pa + 4 * len(w)] = struct.pack("<%dI" % len(w), *w)
            need(ctypes.string_at(m.ram.at, size) == bytes(ram), "%s: memory", what)
            same(m.stale, [(pa, 4 * len(w)) for pa, w in wants], "%s: what the CPUs have of it is stale", what)
            return ram

        for old, new, mask in forms:
            n = 4 * len(old)
            for pa in [0, top - n] + [rnd.randrange(0x4000, top - 0x4000, 4) for _ in range(4)]:
                link = [rnd.getrandbits(32) & ~k for k in mask]
                ours, sgi = [w | x for w, x in zip(new, link)], [w | x for w, x in zip(old, link)]
                ram = fill((pa, sgi))
                var("g_kfix_off").value = 1
                look(ram, "-x")
                var("g_kfix_off").value = 0
                look(ram, "the kernel", (pa, ours))
                look(ram, "again")
                k = rnd.randrange(len(old))
                bit = rnd.randrange(16 if mask[k] != M32 else 0, 32)
                look(fill((pa, sgi[:k] + [sgi[k] ^ 1 << bit] + sgi[k + 1:])), "a word that isn't IRIX's")
                other = (pa + n + 4 * rnd.randrange(500)) if pa < top - 0x3000 else pa - n - 4 * rnd.randrange(500)
                look(fill((pa, sgi), (other, sgi)), "two of them")
                look(fill((pa, sgi), (other, ours)), "one that has been changed beside it", (pa, ours))
            if size > top:
                look(fill((top - n + 4, sgi)), "past what is looked at")


def t_outputdma():
    m = gfx()
    at = 0x40000000
    m.write(LARGE + 8 * (at >> 21), 0x80000000 | 0x8000 >> 11)
    frames = rnd.sample(range(0x100, 0x400), 512)
    for i, f in enumerate(frames):
        m.put_word(0x8000 + 4 * i, f if i != 77 else 0)
    want, stale = {}, set()
    for _ in range(300):
        for name in ("od_page", "od_line"):                     # (sys/mpg.asm odma_run's part)
            in_pipe(m, "fcg_pk_config", 0, 0)
        a, little = at + rnd.randrange(0, 512 << 12, 4), rnd.randrange(2)
        for k in range(rnd.randrange(1, 40)):
            w = rnd.getrandbits(32)
            in_pipe(m, "fcg_odma", w, a, little)
            page = a - at >> 12
            if page < 512 and page != 77:
                pa = frames[page] << 12 | (a ^ (4 if little else 0)) & 0xffc
                want[pa] = w
                stale.add(pa & ~15)
            a += 4
    for pa, w in want.items():
        same(m.word(pa), w, "output DMA at %#x", pa)
    same({pa for pa, _ in m.stale}, stale, "the lines that the CPUs may have decoded")


class Packer:
    """the FCG's packer, its first half: a pixel's 48 bits into fields, as docs/ip19.md has it"""

    def __init__(self):
        self.nib, self.size, self.used, self.last, self.cyc = [0] * 4, [0] * 4, 0, 0, 0

    def pixel(self, d):
        nibbles = [d >> 4 * i & 15 for i in range(12)] + [0, 15, 0, 0]
        out = []
        while True:
            c, size = self.cyc, self.size[self.cyc]
            field = 0
            for i in range(8):
                field |= nibbles[self.nib[c] >> 4 * i & 15] << 4 * i
            if 1 <= size <= 4:
                out.append((field >> size - 1 & 1, 1))
            elif size > 4:
                n = min(4 * (size - 4), 32)
                out.append((field & (1 << n) - 1, n))
            self.cyc = 0 if c == self.last else c + 1
            if c == self.last or self.used >> c & 1:
                return out


def t_packer():
    m = gfx()
    fields = []
    m.plug["pk_insert_n"] = lambda v, n, *_: fields.append((v & (1 << (n & 63)) - 1, n & M32))
    p = Packer()
    reg = (lambda r, v: in_pipe(m, "fcg_pk_config", r, v))
    place = (lambda o: U32.from_address(m.pipe[0].at + o).value)
    for r in (0x2e, 0x2f, 0x30, 0x31, 0x32, 0x33):
        reg(r, 0)
    for _ in range(600):
        if p.cyc == 0:
            for i in range(4):
                v = sum(rnd.choice((rnd.randrange(12), 12, 13)) << 4 * k for k in range(8))
                p.nib[i] = v
                reg(0x2a + i, v)
            sizes, used, last = [rnd.randrange(13) for _ in range(4)], rnd.getrandbits(4), rnd.randrange(4)
            p.size, p.used, p.last = sizes, used, last
            direction = rnd.randrange(2)
            if rnd.random() < 0.5:                              # all in one word, or one by one
                reg(0x35, sum(s << 4 * i for i, s in enumerate(sizes)) | direction << 16 | used << 20 | last << 24)
            else:
                for i, s in enumerate(sizes):
                    reg(0x30 + i, s)
                reg(0x34, direction), reg(0x2f, used), reg(0x2e, last)
            same(place(PK_DIR), direction, "DIR")
            so, end, ds = rnd.randrange(32), rnd.randrange(4), rnd.randrange(4)
            reg(0x36, so), reg(0x37, end), reg(0x38, ds)
            same((place(PK_SO), place(PK_END), place(PK_DS)), (so, (3, 2, 0, 1)[end], ds), "START_OFFSET, ENDIAN, DATASTREAM")
        for _ in range(rnd.randrange(1, 8)):
            d, fields[:] = rnd.getrandbits(48), []
            in_pipe(m, "fcg_pk_pixel", d | rnd.getrandbits(16) << 48)
            same(fields, p.pixel(d), "a pixel's fields")


# ── the system controller ───────────────────────────────────────────────────────────────────────
def t_sysctlr():
    m = Machine(4)
    reset = (lambda: dll.sc_reset())
    reset()

    def ready(c):
        return m.read(UCMD, cpu=c) & 2

    def hear(c, us=400):
        for _ in range(400):
            if ready(c):
                return m.read(UDATA, cpu=c)
            m.us(us)
        return None

    def say(c, text):
        for b in text:
            m.write(UDATA, b, c)
            m.us(150)
    for c in range(4):
        m.write(UCMD, 0x4e, c)                                  # the mode, then the transmitter and the receiver on
        m.write(UCMD, 0x05, c)
    same([hear(c) for c in range(4)], [0x40 | c for c in range(4)], "each CPU is asked")
    say(2, b"K")                                                # CPU 2 is the first to answer
    for c in range(4):
        while ready(c):
            m.read(UDATA, cpu=c)
            m.us(150)
    m.us(50_000)
    same([bool(ready(c)) for c in range(4)], [False] * 4, "nobody is asked any more")
    say(1, b"\x18GxS\n")
    m.us(50_000)
    same([bool(ready(c)) for c in range(4)], [False] * 4, "a question of another CPU's")

    def ask(text):
        say(2, b"\x18" + text + b"\n")
        out = bytearray()
        while True:
            b = hear(2)
            need(b is not None, "no answer to %r, so far %r", text, bytes(out))
            if not b:
                return bytes(out)
            out.append(b)
    same(ask(b"GaP"), b"RaPE", "which panel")
    same(ask(b"GbC"), b"RbCN", "the length check")
    need(ask(b"GcE").startswith(b"RcE4"), "the voltages")
    say(2, b"\x18SD12AB\n")
    same(ask(b"GdD"), b"RdD12AB", "the switches")
    say(2, b"\x18SSX1234\n")
    same(ask(b"GeS"), b"ReSX1234", "the serial number")
    say(2, b"\x18GfS\x1a")                                      # forgotten halfway
    say(2, b"\x18SC\n")
    same(ask(b"GgP"), b"RgP06E", "an answer with its length")
    # an interrupt for each byte that comes and each that has gone
    m.write(ILE, 4, 2)
    m.write(CIPL124, 0x1f, 2)
    same(m.pins(2), 0, "the UART's pin")
    say(2, b"\x18GhP\n")
    same(m.pins(2), 4, "the UART's pin after a byte")
    say(2, b"\x18SO05\n")
    need(var("g_quit").value, "the power is off")


# ── the Audio/Serial Option (sys/aso.asm, asoser.asm) ───────────────────────────────────────────
ASO, ASO_LARGE = 0x100d0000, 0x468000000                        # adapter 5's windows with the number 1
HPC3, SRAM = ASO_LARGE + 0x3b80000, ASO_LARGE + 0x3c00000       # (the GIO bus' 0x1fb80000, 0x1fc00000)
GIO_LEVEL, DANG_LEVEL = 0x64, 0x79


class Aso:
    """the board as IRIX's two drivers use it"""

    def __init__(self, **kw):
        self.m = Machine(1, aso=5, **kw)
        me = self.m.read(SPNUM)
        self.d(0x1810, DANG_LEVEL << 8 | me)
        self.d(0x1818, GIO_LEVEL << 8 | me)

    def d(self, reg, v=None):
        """a register of the DANG's"""
        return self.m.read(ASO + reg) if v is None else self.m.write(ASO + reg, v)

    def h(self, reg, v=None):
        """one of the HPC3's or of its PBus'"""
        return self.m.read(HPC3 + reg, 1) if v is None else self.m.sw(HPC3 + reg, v)

    def hal2(self, at, *v):
        """one of HAL2's own registers, through its index and its data registers"""
        for i, x in enumerate(v):
            self.h(0x58040 + 0x10 * i, x)
        self.h(0x58030, at)

    def hal2_read(self, at, n):
        self.h(0x58030, at | 0x80)
        return [self.h(0x58040 + 0x10 * i) for i in range(n)]

    def descriptor(self, at, buf, count, next_, flags=0):
        for i, v in enumerate((buf, count | flags, next_, 0)):
            self.m.put_word(at + 4 * i, v)


def t_aso_dang(threads=False):
    """its bus chip"""
    m = Machine(1)
    same(m.read(m.cfg + 8 * 6), 0x0d, "IODEV1 without the board")
    need(m.read(ASO) is None and m.read(HPC3 + 0x30004, 1) is None, "an answer without the board")
    a = Aso()
    m = a.m
    m.threads(threads)
    same(m.read(m.cfg + 8 * 6), 0x2b0d, "IODEV1")
    same(a.d(0) >> 8 & 15, 3, "the DANG's revision")
    for reg, v in ((0x18, 7), (0x20, 0), (0x28, 1), (0x30, 1), (0x38, 1), (0x48, 0), (0x50, 0xe), (0x58, 0), (0x1808, 0)):
        same(a.d(reg), v, "register %#x as the reset leaves it", reg)
    for reg, mask in ((0x18, 0x3f), (0x20, 0x7ff), (0x28, 1), (0x30, 1), (0x38, 1), (0x40, 1), (0x48, 1), (0x58, 1), (0x50, 0xf), (0x818, 7), (0x820, 7),
                      (0x1018, 3), (0x1020, 3), (0x1810, 0x7f7f), (0x1818, 0x7f7f), (0x1820, 0x7f7f), (0x1828, 0x7f7f), (0x1830, 0x7f7f), (0x1838, 0x7f7f),
                      (0x1858, 7), (0x1860, 7), (0x2008, 0x7ff), (0x2010, 0x7ff), (0x2018, 0x7ff), (0x2028, 0x1f), (0x2030, 0x1f),
                      (0x2038, 0x7ff), (0x2040, 0x7ff), (0x2060, 1), (0x2068, 1)):      # (as SGI's field diagnostics try them: docs/aso.md)
        old = a.d(reg)
        for v in (mask, 0x5555 & mask, 0xaaaa & mask, 0) + tuple(rnd.getrandbits(16) & mask for _ in range(4)) + (old,):
            a.d(reg, v)
            same(a.d(reg) & mask, v, "register %#x", reg)
    on = 0
    for _ in range(100):                                        # the interrupts' enables: bit 0 says set or clear
        v = rnd.getrandbits(13) << 1 & ~0x2000
        if rnd.randrange(2):
            on |= v
            a.d(0x1808, v | 1)
        else:
            on &= ~v
            a.d(0x1808, v)
        same(a.d(0x1808), on, "the enables")
    a.d(0x1808, on)
    # the GIO bus: the small window's upper half shows 32 KiB of it, where UPPER and MIDDLE say; the large one 64 MiB
    for _ in range(60):
        gio = 0x1fc00000 + rnd.randrange(0, 0x20000, 4)
        a.d(0x18, gio >> 26)
        a.d(0x20, gio >> 15 & 0x7ff)
        small, large, v = ASO + 0x8000 + (gio & 0x7fff), ASO_LARGE + (gio & 0x3ffffff), rnd.getrandbits(32)
        one, other = (small, large) if rnd.randrange(2) else (large, small)
        m.sw(one, v)
        same((m.read(other, 1), m.read(one, 1)), (v, v), "the serial half's memory at GIO %#x", gio)
        be, new = rnd.choice(((12, 0xffff0000), (3, 0xffff)))
        w = rnd.getrandbits(32)
        m.sw(other, w, be=be)
        v = v & ~new | w & new
        same(m.read(one, 1), v, "a halfword there")
        p = one & ~7
        same(m.read(p), m.read(p, 1) << 32 | m.read(p + 4, 1), "a doubleword there")
    a.d(0x20, 0)
    # an address that nobody answers: no bus error, a status bit until the driver takes it back
    for enable in (0, 1):
        if enable:
            a.d(0x1808, 0x2001)
        for at in (ASO_LARGE + 0x3000000, ASO + 0x8000, ASO_LARGE + 0x3b7fffc, ASO_LARGE + 0x3c80000):
            same(a.d(0x1800), 0, "the status before")
            if rnd.randrange(2):
                m.sw(at, 5)
            else:
                same(m.read(at, 1), 0, "a read that nobody answers")
            same(m.read(m.cfg + 8 * 9), 0, "EBUSERROR")
            same(a.d(0x1800), 0x2000, "the status after")
            same(m.took(DANG_LEVEL), enable, "its interrupt")
            m.read(at, 1)
            same(m.took(DANG_LEVEL), 0, "its interrupt, once")
            a.d(0x70, 1)
    # what the drivers know the HPC3 by; the timing registers; the GIO bus' reset
    a.h(0x30004, 0xdeadbeef)
    same(a.h(0x30004), 3, "misc")
    for v, want in ((-2, 2), (-3, 1)):
        a.h(0x30004, v)
        same(a.h(0x30004), want, "misc")
    kept = {r: rnd.getrandbits(28) for r in [0x5c000 + 0x200 * n for n in range(8)] + [0x5d000 + 0x100 * n for n in range(10)]}
    for r, v in kept.items():
        a.h(r, v)
    same({r: a.h(r) for r in kept}, kept, "the bus timing")
    a.h(0x59800, 0xdea3)
    same((a.h(0x59000), a.h(0x59800), a.h(0x59000)), (0, 0xdea3, 0xdea3), "the holding register")
    a.d(0x40, 0)
    a.d(0x40, 1)
    same((a.h(0x59800) & 7, a.h(0x5d000), a.h(0x30004)), (7, 0, 0), "after the GIO bus' reset")
    m.free()
    if not threads:
        t_aso_dang(True)


def t_aso_sound():
    """its sound channels: the pointer follows the time, and the samples come out as they lie in memory"""
    a = Aso(hz=100_000_000, ram=1 << 20)
    m = a.m
    heard, told, running = [], [], []
    m.plug["snd_words"] = lambda at, n, *_: heard.extend((U32 * (n & M32)).from_address(at))
    m.plug["snd_format"] = lambda hz, n, *_: told.append((hz & M32, n & M32))
    m.plug["snd_running"] = lambda on, *_: running.append(on & M32)
    ring, buf, end = 0x1000, 0x20000, 0x1040
    TICK = 47_619_047.6                                         # the bus clock's Hz

    def dac(master, inc, mod, spf, ch=0, gen=2):
        a.h(0x58010, 0x18)
        a.hal2(0x2004 + 0x100 * gen, master)
        a.hal2(0x2008 + 0x100 * gen, inc, inc - mod - 1 & 0xffff)
        a.hal2(0x1404, spf_code[spf] << 8 | gen << 3 | ch)
        a.hal2(0x9104, 8)                                       # (the converter alone: the others are set to channel 0)

    def hold(hz):                                               # how far it goes past a look (sys/aso.asm HOLD)
        return round(hz) * (1500 * 2 ** 32 // 10 ** 6) >> 32

    spf_code = {1: 1, 2: 2, 4: 3}
    same(a.hal2_read(0x1404, 1), [0], "a register of HAL2's")
    for case in range(12):
        master, inc, mod = ((0, 1, 1), (1, 1, 1), (0, 1, 6), (1, 1, 2), (0, 2, 3), (1, 441, 480))[case % 6]
        spf, ch, gen = rnd.choice((1, 2, 4)), rnd.randrange(8), rnd.randrange(1, 4)
        hz = (48000, 44100)[master] * inc / mod
        frames = rnd.randrange(50, 1000)
        size = frames * spf * 4
        words = [rnd.getrandbits(32) for _ in range(frames * spf)]
        for i, w in enumerate(words):
            m.put_word(buf + 4 * i, w)
        del told[:], heard[:], running[:]
        dac(master, inc, mod, spf, ch, gen)
        what = "%.0f Hz, %d samples a frame, %d frames, channel %d" % (hz, spf, frames, ch)
        same(a.hal2_read(0x1404, 1)[0], spf_code[spf] << 8 | gen << 3 | ch, "%s: read back" % what)
        same(told[-1:], [(round(hz), spf)], "%s: what the host was told" % what)
        a.descriptor(ring, buf, size, ring)
        c = ch * 0x2000
        a.h(c + 4, ring)
        same((a.h(c + 0x1000), running), (0, []), "%s: before it starts", what)
        a.h(c + 0x1000, 0x10040010)                             # (without the load bit the start counts for nothing)
        same(a.h(c + 0x1000), 0, "%s: a start without the load bit", what)
        a.h(c + 0x1000, 0x10040070)
        same((a.h(c + 0x1000), running, a.h(c)), (2, [1], buf), "%s: it runs", what)
        t0, last, at = m.rtc(), 0, 0
        for i in range(120):
            m.us(rnd.choice((rnd.uniform(0, 30), rnd.uniform(0, 1500), 1000)))
            if i % 4 == 0 or rnd.randrange(4):
                p = a.h(c) - buf                                # (a read has it up to now, but not more than 1.5 ms
                n = len(heard) // spf                           # after the one before, and what is owed no faster
                t = (m.rtc() - t0) * hz / TICK                  # than half as fast again)
                same(p, n * spf * 4 % size, "%s: the pointer and what was heard", what)
                want = min(t, last + min((t - at) * 1.5, hold(hz)))
                need(abs(n - want) <= 2.1 and last <= n <= t + 1.01, "%s: %d frames after %.1f, %d and %.1f before", what, n, t, last, at)
                same(a.h(c) - buf, p, "%s: read again", what)
                last, at = n, t
        same(heard, [words[i % len(words)] for i in range(len(heard))], "%s: what was heard" % what)
        for _ in range(40):
            m.us(1000)                                          # (what it was held up for)
            a.h(c)
        # the output's clock leads: the generators go a little faster or slower
        for trim in (rnd.uniform(-0.04, 0.04), 0):
            var("g_snd_trim", I32).value = round(trim * 2 ** 32)
            m.us(1)
            n, t = len(heard) // spf, m.rtc()
            for _ in range(100):
                m.us(1000)
                a.h(c)
            got, want = len(heard) // spf - n, (m.rtc() - t) * hz / TICK * (1 + trim)
            need(abs(got - want) <= 1.5, "%s: %d frames with %+.3f of the clocks, not %.1f", what, got, trim, want)
        # IRIX ends a ring so: its descriptor gets another next one, a short last one.  The lap goes to its end, then
        # comes the one with the new next, then the last one
        a.descriptor(end, buf + 0x10000, 16, end, 0x80000000)
        more = [rnd.getrandbits(32) for _ in range(4)]
        for i, w in enumerate(more):
            m.put_word(buf + 0x10000 + 4 * i, w)
        a.h(c)                                                  # (looked at a last time: it doesn't wait any more)
        m.put_word(ring + 8, end)
        n = len(heard)
        m.us(3 * frames / hz * 1e6 + 2000)
        for _ in range(3):
            m.us(1000)
        same((a.h(c + 0x1000), running), (0, [1, 0]), "%s: it has ended", what)
        same(a.h(c), buf + 0x10010, "%s: the last pointer", what)
        same(heard[n:], words[n % len(words):] + words + more, "%s: its end" % what)
        # an interrupt at a descriptor's end, taken by the control register's read
        a.descriptor(ring, buf, 4 * spf * 10, ring, 0xa0000000)
        a.d(0x1808, 0x81)
        m.took(GIO_LEVEL)
        a.h(c + 4, ring)
        a.h(c + 0x1000, 0x10040070)
        same(m.took(GIO_LEVEL), 0, "%s: an interrupt before the end", what)
        m.us(20 / hz * 1e6)
        same((m.took(GIO_LEVEL), a.d(0x1800), a.h(0x30000)), (1, 0x80, 1 << ch), "%s: the end's interrupt", what)
        same((a.h(c + 0x1000), a.h(c + 0x1000), a.d(0x1800)), (1, 0, 0), "%s: taken", what)
        a.d(0x1808, 0x80)
    # IRIX 6.5's driver goes from 48 to 44.1 kHz so: the ratio to 0 and 0, the other clock, and no new ratio when it
    # is the old one.  Then it has one frame played and waits until the channel is done
    for inc, mod, hz in ((1, 1, 44100), (0, 0, 44100), (0, 6, 0)):
        dac(0, 1, 1, 2)
        a.hal2(0x2208, inc, inc - mod - 1 & 0xffff)
        a.hal2(0x2204, 1)
        same(told[-1:], [(hz, 2)], "%d / %d of 44.1 kHz" % (inc, mod))
        a.descriptor(end, buf, 8, 0, 0x80000000)
        del heard[:]
        a.h(4, end)
        a.h(0x1000, 0x10040070)
        same(a.h(0x1000), 2, "%d / %d: one frame has begun", inc, mod)
        m.us(100)
        same((a.h(0x1000), len(heard)), (0, 2) if hz else (2, 0), "%d / %d: one frame", inc, mod)
        a.h(0x1000, 0x10040020)
    # IRIX 6.5's driver looks at the pointer with every interrupt of its clock and keeps 1/512 s ahead of it, in a
    # ring of 202 frames.  The interrupt may come late: the channel waits, and no lap is heard twice
    for master, inc, mod in ((0, 1, 1), (1, 1, 1), (0, 1, 6), (1, 1, 4), (0, 1, 3)):
        dac(master, inc, mod, 2)
        hz, lap, due, clock = (48000, 44100)[master] * inc / mod, 202, 0, 0
        source = [rnd.getrandbits(32) | 1 for _ in range(2 * lap * 40)]
        for i in range(lap * 2):
            m.put_word(buf + 4 * i, 0)
        a.descriptor(ring, buf, lap * 8, ring)
        a.h(4, ring)
        del heard[:]
        a.h(0x1000, 0x70)
        put = old = used = 0
        while put < len(source) // 2 - lap:
            due = max(due + 976.6, clock)
            step = max(due + rnd.uniform(0, rnd.choice((500, 500, 500, 1500, 5000, 150000))) - clock, 5)
            clock += step
            m.us(step)
            now = (a.h(0) - buf) // 8
            used += (now - old) % lap
            old = now
            step = rnd.uniform(0, 100)                          # (its way from there to the samples)
            m.us(step)
            clock += step
            for put in range(put, max(put, used + (int(hz) // 512 & ~1))):
                for k in (0, 1):
                    m.put_word(buf + 8 * (put % lap) + 4 * k, source[2 * put + k])
                put += 1
        a.h(0x1000, 0x20)
        first = next(i for i, w in enumerate(heard) if w)
        k = source.index(heard[first])
        need(heard[first:] == source[k:k + len(heard) - first], "%.0f Hz: a late driver's samples weren't heard once each", hz)
        # and nobody has to look: it goes on after a while, with all of it, and until the first look it just goes
        for looks in (0, 1):
            a.h(4, ring)
            del heard[:]
            a.h(0x1000, 0x70)
            t0 = m.rtc()
            if looks:
                a.h(0)
            m.us(10000)
            a.h(4)
            need(abs(len(heard) / 2 - (hold(hz) if looks else 0.01 * hz)) <= 1.01, "%.0f Hz: %d frames in 10 ms, %d looks", hz, len(heard) / 2, looks)
            m.us(200000)
            a.h(4)
            need(abs(len(heard) / 2 - (m.rtc() - t0) * hz / TICK) <= 1.01, "%.0f Hz: %d frames in 210 ms, %d looks", hz, len(heard) / 2, looks)
            a.h(0x1000, 0x20)
    # an input's samples are silence, at its rate; one started with the output stays with it
    dac(0, 1, 1, 2)
    a.hal2(0x1504, 1 << 3 | 1)                                  # (channel 1, generator 1)
    a.hal2(0x9104, 0x18)
    a.hal2(0x2104, 0)
    a.hal2(0x2108, 1, 0xffff)
    for i in range(1000):
        m.put_word(buf + 4 * i, rnd.getrandbits(32) | 1)
    a.descriptor(ring, buf, 4000, ring)
    a.descriptor(ring + 32, buf + 0x4000, 4000, ring + 32)
    a.h(4, ring + 32)
    a.h(0x2004, ring)
    a.h(0x1000, 0x70)
    a.h(0x3000, 0x74)
    same((a.h(0x1000), a.h(0x3000)), (2, 2), "both run")
    for _ in range(50):
        m.us(rnd.uniform(0, 100))
        i, o = a.h(0x2000) - buf, a.h(0) - buf - 0x4000
        need(abs(i - o) <= 16, "the input at %d, the output at %d", i, o)
        same([m.word(buf + k) for k in range(0, i, 4)], [0] * (i // 4), "silence")
        need(m.word(buf + i) != 0, "the word after it")
    # the volumes, the mute, the attenuation
    for left, right, mute, al, ar in ((255, 255, 0, 0, 0), (0, 128, 0, 0, 0), (200, 10, 1, 0, 0), (255, 255, 0, 4, 31), (100, 50, 0, 1, 0)):
        a.h(0x58804, left)
        a.h(0x58800, right)
        a.hal2(0x1408, mute << 10, al << 7 | ar << 2)
        got = (ctypes.c_float * 2).in_dll(dll, "g_gain")
        for g, v, att in ((got[0], left, al), (got[1], right, ar)):
            want = 0 if mute else v / 255 * 10 ** (-1.5 * att / 20)
            need(abs(g - want) < 1e-6 + want * 1e-5, "the volume %d, %d steps down, muted %d: %g, not %g", v, att, mute, g, want)
    # a machine that starts again has its bus clock from 0: the board goes along
    a = Aso(hz=100_000_000, ram=1 << 20)
    m = a.m
    dac(0, 1, 1, 2)
    a.descriptor(ring, buf, 8000, ring)
    a.h(4, ring)
    a.h(0x1000, 0x70)
    m.us(10000)
    need(478 <= (a.h(0) - buf) / 8 <= 481, "%d frames in 10 ms after a start", (a.h(0) - buf) / 8)
    m.free()


def t_aso_serial():
    """its serial half: the blocks that the board's program and IRIX's driver pass each other"""
    RTS, CTS, BRK, ERR, EOF, DTR, CD = 0x80, 0x40, 0x20, 0x10, 8, 4, 1
    CS8, CLOCAL, HUPCL = 0x30, 0x800, 0x400
    plug = (U32 * 6).in_dll(dll, "asoser_plug")
    plug[:] = (1, 1, 1, 2, 2, 0)                                # three with a loop, two of the host's, one with nothing
    a = Aso(hz=100_000_000, ram=1 << 20)
    m = a.m
    sent, came, lines, forms, outside, room = [bytearray() for _ in range(6)], [[] for _ in range(6)], [], [], [0] * 6, [999] * 6

    def ser_read(port, at, n, *_):
        k = min(n & M32, len(came[port]))
        for i in range(k):
            ctypes.c_uint16.from_address(at + 2 * i).value = came[port].pop(0)
        return k

    def ser_put(port, c, *_):
        need(room[port] > 0, "a character that the host has no room for")
        room[port] -= 1
        sent[port].append(c & 255)
    m.plug.update(ser_read=ser_read, ser_put=ser_put, ser_room=lambda p, *_: room[p], ser_lines=lambda p, l, *_: lines.append((p, l & M32)),
                  ser_set=lambda p, baud, cflag, *_: forms.append((p, baud & M32, cflag & M32)), ser_state=lambda p, *_: outside[p])
    RX, TX, RXB, TXB, END = 0x2000, 0x2100, 0x4000, 0x6000, 0x21f0
    queue, texts, states, data, answers = [], [], {}, [bytearray() for _ in range(6)], [0] * 6
    breaks, ints = [0] * 6, [0]

    def rx():                                                   # the driver gives as many blocks as it wants before an interrupt
        a.descriptor(RX, RXB, 128 * per, END)
        a.descriptor(END, 0, 0, 0, 0xa0000000)
        a.h(0x10004, RX)
        a.h(0x11004, 0x10)

    def driver():
        """the driver's interrupt"""
        if not m.took(GIO_LEVEL):
            return
        ints[0] += 1
        same(a.h(0x11004) & 0x11, 1, "the channel's control")
        for i in range(8 * per):
            b = m.get(RXB + 16 * i, 16)
            port, n = b[1] & 15, b[1] >> 4
            need(port < 6 and n <= 12, "a block for port %d with %d bytes", port, n)
            if b[3] == 0x80:
                texts.append(b[4:4 + n])
            elif b[3] == 0x81:
                same(n, 2, "a state's length")
                states[port] = b[2], b[4]
                answers[port] += b[5]
            elif b[3] == 1:
                if b[2] & BRK:
                    same(n, 0, "a break's length")
                    breaks[port] += 1
                data[port] += b[4:4 + n]
                flags[port] |= b[2]
            else:
                same(b, bytes(16), "an empty block")
        rx()
        if queue and not a.h(0x13004) & 0x10:
            some = queue[:16]
            del queue[:16]
            some += [bytes(16)] * (-len(some) % 8)
            for i, b in enumerate(some):
                m.put(TXB + 16 * i, b)
            a.descriptor(TX, TXB, 16 * len(some), 0, 0x80000000)
            a.h(0x12004, TX)
            a.h(0x13004, 0x14)

    def block(port, cmd, body=b"", flag=0, n=0):
        queue.append(bytes((0, n << 4 | port, flag, cmd)) + body.ljust(12, b"\0"))

    def write(port, text):
        for i in range(0, len(text), 12):
            block(port, 1, text[i:i + 12], n=len(text[i:i + 12]))

    def termio(port, iflag=0, cflag=CS8 | CLOCAL, line=1, stop=19, start=17, lnext=22):
        block(port, 2, struct.pack(">IIBBBB", iflag, cflag, line, stop, start, lnext))

    def rate(port, baud, eofto=0, how=0, eofs=b""):
        block(port, 9, struct.pack(">IHBBB", baud, eofto, 0x64, how, len(eofs)) + eofs)

    def ms(n=1):
        for _ in range(n):
            m.us(1000)
            driver()

    flags = [0] * 6
    # the start: the memory loaded while the 68302s are held, the mark, and what the program says
    a.h(0x59800, 7)
    image = rnd.randbytes(4096)
    for i in range(0, 4096, 4):
        m.sw(SRAM + i, int.from_bytes(image[i:i + 4], "big"))
    same(b"".join(m.read(SRAM + i, 1).to_bytes(4, "big") for i in range(0, 4096, 4)), image, "the memory read back")
    m.sw(SRAM + 0x100, 0)
    a.h(0x59800, 0)
    a.h(0x59800, 8)
    same(m.read(SRAM + 0x140, 1), 0x800000c8, "a start without the mark")
    a.h(0x59800, 7)
    m.sw(SRAM + 0x100, 0xdeadf00d)
    a.h(0x59800, 0)
    a.h(0x59800, 8)
    same(m.read(SRAM + 0x140, 1), 0x1030, "a start with it")
    per = 2                                                     # (IRIX's 500 interrupts a second)
    a.d(0x1808, 0x81)
    a.h(0x11004, 0x40)
    a.h(0x13004, 0x40)
    rx()
    ms(6)
    same(texts, [b"running"], "what the program says")
    n = ints[0]
    ms(100)
    same(ints[0] - n, 50, "interrupts in 100 ms")
    need(dll.io4_due() <= m.now + 100_000, "the next millisecond is due")
    # ports with a loop: text at every rate, whole and in time; the lines come back
    for port in range(3):
        block(port, 7, flag=0x80)
        for baud, bits in ((9600, 10), (38400, 10), (115200, 10), (300, 10), (1200, 11)):
            termio(port, cflag=CS8 | CLOCAL | (0x100 if bits == 11 else 0))
            rate(port, baud)
            text = rnd.randbytes(max(8, min(3000, baud // bits // 10)))
            data[port].clear()
            write(port, text)
            t = 0
            while len(data[port]) < len(text) and t < 4000:
                ms()
                t += 1
            ms(5)
            same(bytes(data[port]), text, "port %d, %d baud", port, baud)
            want = len(text) * bits * 1000 / baud
            need(want - 1 <= t <= want + 14, "port %d: %d characters at %d baud took %d ms, not %.0f", port, len(text), baud, t, want)
        same((answers[port], states[port]), (1, (RTS | CTS | DTR | CD, 0)), "port %d: its answer, its state", port)
    # one stopped by the other side goes on where it was; the driver's flush; the answer when all has gone
    termio(0, iflag=0x400)
    rate(0, 9600)
    ms(4)
    text = bytes(rnd.choice(range(32, 127)) for _ in range(100))
    data[0].clear()
    write(0, text[:50] + b"\x13" + text[50:])
    ms(150)
    same(bytes(data[0]), text[:50], "up to a VSTOP that came back")
    block(0, 5, b"\0\1")                                        # TCXONC: go on
    ms(100)
    same(bytes(data[0]), text, "and the rest")
    block(0, 5, b"\0\0")
    write(0, text)
    ms(20)
    answers[0] = 0
    block(0, 4, b"\0\1", flag=0x80)                             # TCSBRK 1: an answer when it has gone
    ms(200)
    same((bytes(data[0]), answers[0]), (text, 0), "stopped")
    block(0, 6, b"\0\2")                                        # flushed, but for the chip's eight blocks
    ms(10)
    same((bytes(data[0]), answers[0]), (text, 0), "flushed, still stopped")
    block(0, 5, b"\0\1")
    ms(150)
    same((bytes(data[0]), answers[0]), (text + text[:96], 1), "flushed, and going on")
    # more than the board holds: it says stop, and go when there is room
    data[1].clear()
    text = rnd.randbytes(1500)
    rate(1, 38400)
    write(1, text)
    most = 0
    for _ in range(600):
        ms()
        most = max(most, states[1][1])
    same((most, states[1][1], bytes(data[1])), (1, 0, text), "a port that is given a lot")
    # a break and what is around it, in order
    data[2].clear()
    rate(2, 9600)
    write(2, b"before")
    block(2, 4, b"\0\0", flag=0x80)
    write(2, b"after")
    answers[2] = 0
    ms(100)
    same((bytes(data[2]), breaks[2], answers[2]), (b"before", 1, 0), "a break")
    ms(200)
    same((bytes(data[2]), breaks[2], answers[2]), (b"beforeafter", 1, 1), "after the break")
    # a message's end by a pause and by a character
    flags[2] = 0
    rate(2, 9600, eofto=100, how=4)
    write(2, b"12345678901234567")
    ms(25)
    same(flags[2] & EOF, 0, "no end yet")
    ms(15)
    same((bytes(data[2][-17:]), flags[2] & EOF), (b"12345678901234567", EOF), "the end after a pause")
    flags[2] = 0
    rate(2, 9600, how=2, eofs=b"\r\n")
    write(2, b"ab\rc\r")
    ms(20)
    same(flags[2] & EOF, 0, "half an end")
    write(2, b"\n")
    ms(12)
    same(flags[2] & EOF, EOF, "the end")
    # the host's ports: its lines, its form, its characters with their flags, no more of them than the rate has
    del lines[:], forms[:]
    outside[3] = CTS
    termio(3, cflag=CS8 | HUPCL | 0x200000)
    rate(3, 19200)
    block(3, 7)
    ms(5)
    same((forms[-1], lines), ((3, 19200, CS8 | HUPCL | 0x200000), [(3, RTS | DTR)]), "the host's port, open")
    same(states[3], (RTS | DTR | CTS, 0), "its state")
    outside[3] = CTS | CD
    ms(5)
    same(states[3], (RTS | DTR | CTS | CD, 0), "a carrier")
    text = rnd.randbytes(400)
    came[3].extend(text)
    data[3].clear()
    ms(100)
    need(180 <= len(data[3]) <= 200, "%d characters in 100 ms at 19200 baud", len(data[3]))
    ms(120)
    same(bytes(data[3]), text, "the host's characters")
    came[3].extend((65, BRK << 8, 66, 67 | ERR << 8, 68))
    flags[3] = 0
    ms(12)
    same((bytes(data[3][-4:]), breaks[3], flags[3] & (BRK | ERR)), (b"ABCD", 1, BRK | ERR), "a break and a bad character")
    text = rnd.randbytes(300)
    room[3] = 100                                               # the host takes no more; then CTS goes off
    write(3, text)
    ms(100)
    same(bytes(sent[3]), text[:100], "what the host had room for")
    room[3] = 999
    ms(20)
    outside[3] = CD
    ms(5)
    n = len(sent[3])
    ms(50)
    same(len(sent[3]), n, "without CTS")
    need(120 < n < 170, "%d characters by then", n)
    outside[3] = CD | CTS
    ms(100)
    same(bytes(sent[3]), text, "with it again")
    block(3, 0x21, b"\0\1")                                     # the driver is full: RTS goes off
    ms(4)
    same(lines[-1], (3, DTR), "RTS while the driver is full")
    block(3, 0x21, b"\0\0")
    ms(4)
    same(lines[-1], (3, DTR | RTS), "RTS after that")
    rate(3, 0)
    ms(4)
    same(lines[-1], (3, RTS), "0 baud hangs up")
    rate(3, 9600)
    sent[3].clear()
    write(3, bytes(range(200)))
    block(3, 8, flag=0x80)
    answers[3] = 0
    ms(6)
    same((lines[-1], answers[3]), ((3, 0), 1), "closed")
    ms(150)
    same(bytes(sent[3]), bytes(range(96)), "what the chip had goes out after a close, the rest is gone")
    # a port with nothing takes everything
    termio(5)
    rate(5, 9600)
    block(5, 7)
    write(5, b"x" * 50)
    answers[5] = 0
    block(5, 4, b"\0\1", flag=0x80)
    ms(70)
    same((answers[5], states[5]), (1, (RTS | DTR, 0)), "a port with nothing")
    # everything at once, in any order
    for port in range(3):
        block(port, 6, b"\0\3")
        termio(port)
        rate(port, 57600)
        block(port, 5, b"\0\1")
    ms(20)
    want = [bytearray() for _ in range(3)]
    for port in range(3):
        data[port].clear()
    for _ in range(300):
        if len(queue) < 20:
            for _ in range(rnd.randrange(12)):
                port = rnd.randrange(3)
                if not states[port][1]:
                    t = rnd.randbytes(rnd.randrange(1, 13))
                    want[port] += t
                    write(port, t)
        ms(rnd.randrange(1, 4))
    ms(400)
    same([bytes(d) for d in data[:3]], [bytes(w) for w in want], "three ports at once")
    # held in reset: nothing comes any more
    a.h(0x59800, 7)
    ms(3)
    n = ints[0]
    ms(20)
    same((ints[0], dll.io4_due() >> 63), (n, 1), "stopped")
    plug[:] = (0,) * 6
    m.free()


# ── the IP25, the R10000s' board ────────────────────────────────────────────────────────────────
def t_ip25():
    """its registers that the IP19 hasn't, or has otherwise (sys/ip25.asm's list), beside the IP19's answers"""
    KEPT = [0x18000500] + list(range(0x18000918, 0x18000950, 8))
    for family in (25, 19):
        m = Machine(6, family=family)
        new = family == 25
        for i in range(6):
            same(m.read(m.regs(i) + 8 * 0x20), 4 << 28 if new else 0, "CPU %d's SCC revision", i)
        # SCRATCH, the errors' and the test registers: what is written, each CPU's own; shown to the others by the
        # configuration registers 0x26 to 0x2f
        want = {(r, i): rnd.getrandbits(64) for r in KEPT for i in range(6)}
        for (r, i), v in want.items():
            m.write(r, v, i)
        for (r, i), v in want.items():
            same(m.read(r, cpu=i), v if new else 0, "CPU %d's register %#x", i, r)
            if new:
                same((m.read(r, 1, i), m.read(r + 4, 1, i)), (v >> 32, v & M32), "its halves")
        if new:
            for i in range(6):
                v = [want[r, i] for r in KEPT]
                for r, w in ((0x26, v[0] >> 32), (0x27, v[0] & M32), (0x2a, v[1] >> 32), (0x2b, v[1] & M32), (0x2c, v[2] & M32)):
                    same(m.read(m.regs(i) + 8 * r, cpu=rnd.randrange(6)), w, "CPU %d's configuration register %#x", i, r)
        # ERTOIP: the bits there are, cleared by the CPU itself and by any other (configuration register 0x29)
        for i in range(6):
            m.write(ILE, 9, i)
            m.write(ERTOIP, M64, i)
            same(m.read(ERTOIP, cpu=i), 0x1fffff if new else 0x7ff, "ERTOIP's bits")
            same(m.pins(i) & 8, 8, "its pin")
        for i in range(6):
            m.write(m.regs(i) + 8 * 0x29, 0x1ffeff, rnd.randrange(6))
            same(m.read(ERTOIP, cpu=i), 0x100 if new else 0x7ff, "ERTOIP, cleared but for one bit")
            if new:
                same(m.read(m.regs(i) + 8 * 0x28, cpu=rnd.randrange(6)), 0x100, "ERTOIP as the others see it")
            same(m.pins(i) & 8, 8, "its pin")
            m.write(m.regs(i) + 8 * 0x29, 0x100, rnd.randrange(6))
            same(m.pins(i) & 8, 0 if new else 8, "its pin, cleared")
        # no boot-mode PROM; what the NMI handler stores behind the LEDs is dropped
        m.write(CERTOIP, M64)
        for n in (0, 7, 2047):
            m.write(0x19000000 + 8 * n, 0x5a + n)
            same(m.read(0x19000000 + 8 * n), 0 if new else 0x5a + n & 255, "the boot-mode PROM's byte %d", n)
        m.write(CERTOIP, M64)
        for r in range(0x19004000, 0x19004200, 8):
            m.write(r, rnd.getrandbits(64))
        same(m.read(ERTOIP), 0, "ERTOIP after the stores behind the LEDs")


def t_ip25_run():
    """the turns with R10000s: XContext has a base of its own; a loop that waits for a word by LDXC1"""
    for family in (25, 19):
        m = idle_machine(family=family)
        c = m.cores[m.cpuat[0]] = Core(m, 0, [("add", 16, 16, 28), ("j", 0)], [0], [0] * 8)
        for _ in range(20):
            base, x = rnd.getrandbits(31) << 33, rnd.getrandbits(27) << 37
            c.field(R4K_CP0 + 8 * 4).value, c.field(R4K_CP0 + 8 * 20).value = base | rnd.getrandbits(19) << 4, x | 0x1230
            dll.ip19_run(0, 1500)
            m.ok()
            same(c.field(R4K_CP0 + 8 * 20).value, (x if family == 25 else base) | 0x1230, "XContext")
    m = idle_machine(family=25)
    c = m.cores[m.cpuat[0]] = Core(m, 0, [("li", 26, 40), ("ldx", 8, 26), ("bnez", 8, 5), ("li", 9, 5), ("j", 1), ("add", 16, 16, 9), ("j", 5)],
                                   [1, 5], [0] * 8)

    def turn():
        before = c.ran
        dll.ip19_run(0, 1500)
        m.ok()
        return c.ran - before
    for _ in range(3):
        for _ in range(70):
            n = turn()
        need(not n, "a CPU that waits for a word by LDXC1 stands still, not %d instructions", n)
        for i in (0, 1, 2, 3):                                  # (another piece of 32 bytes: it waits on)
            c.mem[i] = rnd.getrandbits(64)
            need(turn() <= 30, "it waits on")
        c.mem[5] = 1
        need(turn() > 1400, "it goes on")
        c.mem[5], c.field(R4K_PC).value = 0, c.BASE


TESTS = [("interrupts", t_interrupts), ("boards and addresses", t_boards), ("memory boards", t_memory),
         ("words and doublewords", t_words),
         ("the bus clock", t_clock), ("the bus clock on the host's time", t_hosttime), ("idle CPUs", t_idle),
         ("the IO4's windows", t_windows),
         ("three pipes: two IO4s", t_three), ("the IO4's map", t_map), ("DMA", t_dma), ("the EPC's interrupts, the NVRAM", t_epc), ("the clock chip's time", t_calendar),
         ("the clock chip and the bus clock", t_chipstep),
         ("the clock chip's interrupts", t_chipints), ("the flash", t_flash), ("the serial ports", t_serial),
         ("the serial ports' interrupts between CPUs", t_serial_cpus),
         ("the parallel port", t_parallel), ("the Ethernet's loopback", t_loopback), ("the Ethernet's interrupt", t_holdoff),
         ("the Ethernet with a wire", t_wire), ("SCSI", t_scsi), ("the Audio/Serial Option's DANG", t_aso_dang),
         ("the Audio/Serial Option's sound", t_aso_sound), ("the Audio/Serial Option's ports", t_aso_serial), ("the graphics adapter", t_adapter), ("IRIX's search of the textures", t_texlists), ("the graphics driver's wake-ups", t_wakes), ("IRIX's file monitor", t_imonopen), ("the graphics stream", t_stream),
         ("graphics input DMA", t_inputdma), ("a graphics context switch", t_switch), ("graphics output DMA", t_outputdma),
         ("registers' halves on threads", t_halves), ("the write gatherers on threads", t_gatherers), ("stores of any kind on threads", t_runs), ("an IP25's stores on threads", t_runs25), ("a context switch on threads", t_switch_threads),
         ("interrupts on threads", t_interrupts_threads), ("interrupts and CEL at once", t_posts), ("what wakes idle CPUs on threads", t_cues),
         ("the bus clock without the lock", t_clock_threads), ("the bus clock read by all CPUs", t_clocks),
         ("the packer", t_packer), ("the system controller", t_sysctlr),
         ("the IP25's registers", t_ip25), ("the IP25's turns", t_ip25_run)]


LONG = ("IRIX's search of the textures", "the write gatherers on threads", "the bus clock read by all CPUs",
        "stores of any kind on threads", "idle CPUs", "interrupts on threads")          # (shared out first: K/N)


def main():
    good, crooked = 0, var("g_crooked")
    share = [w for w in sys.argv[3:] if re.fullmatch(r"\d+/\d+", w)]
    if share:
        k, n = map(int, share[0].split("/"))
        tests = [t for i, t in enumerate(sorted(TESTS, key=lambda t: LONG.index(t[0]) if t[0] in LONG else 9)) if i % n == k % n]
    else:
        tests = [t for t in TESTS if not sys.argv[3:] or any(w in t[0] for w in sys.argv[3:])]
    for name, test in tests:
        rnd.seed("%d %s" % (SEED, name))
        crooked.value = 0
        try:
            test()
            need(not crooked.value, "%d calls with a crooked stack", crooked.value)
            print("ok   %s" % name)
            good += 1
        except Bad as e:
            line = [f.lineno for f in traceback.extract_tb(e.__traceback__) if f.name.startswith("t_")]
            print("BAD  %s: %s (line %s)" % (name, e, line[0] if line else "?"))
    if Machine.live:
        Machine.live.free()
    print("onyxtest: %s" % ("good" if good == len(tests) else "%d of %d" % (good, len(tests))))
    return good != len(tests)


sys.exit(main())
