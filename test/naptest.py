"""Whether an IP17's guest works or only waits (sys/ip17.asm ip17_after), tested without the emulator.

    python -I -X utf8 test/naptest.py [build\\naptest.dll] [SEED]      (build.ps1 -Test)

B2R naps when no run of the guest for a while has been work (host/b2r.asm dev_wait), so code
that computes or searches without storing anything must count as working, and code that only polls
must not.  The module is loaded as a DLL (test/naptest.asm), and this program plays the R4000: it
writes the CPU's state as a run leaves it, calls ip17_after, and looks at the flag.

  - a store or an exception is work, in the kernel and in a program;
  - the kernel waits at a branch to itself with a delay slot that only computes (its delay loop,
    us_delay), whatever its registers are; not at another branch, with a load in the slot, outside
    KSEG0 or past the memory's end; and a program never does for that alone;
  - a CPU whose state never comes back works in every run, whichever single part of the state it
    is that changes: each register of both units, HI, LO, FCR31, the pc; one bit of it is enough;
  - a loop that ends its runs in 1 to 8 states is known from the first that comes back, stays known,
    whatever it did before, and is let go within 8 runs once it goes on to something else; a loop of
    9 states or more works; what isn't part of the state (the clock, the sink of r0's writes) may
    change;
  - all of that in the kernel and in a program;
  - runs drawn at random, from few states so that some come back, against the rule written down again
    here;
  - nothing of the CPU's state is written but the store's mark.
"""
import ctypes
import os
import random
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build", "naptest.dll")
rnd = random.Random(int(sys.argv[2]) if len(sys.argv) > 2 else 1)
dll = ctypes.CDLL(DLL)
dll.ip17_after.argtypes = [ctypes.c_void_p]
FLAG = ctypes.c_uint32.in_dll(dll, "g_idle_active")
SIZE, WROTE, EXC, MODE, KERNEL, PC, REGS, HI, LO, FPR, FCR, NOW, POSTED = (ctypes.c_uint32 * 13).in_dll(dll, "nap_at")
RAM = ctypes.create_string_buffer(64 * 1024)    # the guest's memory, for the kernel's code
ctypes.c_uint64.in_dll(dll, "g_ram").value = ctypes.addressof(RAM)
ctypes.c_uint32.in_dll(dll, "g_ram_size").value = len(RAM) - 8  # (the last words aren't the guest's)
RUNS = 8                                        # CIRC_RUNS: runs between two sightings, at most
PARTS = ([("pc", PC, 8), ("hi", HI, 8), ("lo", LO, 8), ("fcr31", FCR, 4)] + [("r%d" % i, REGS + 8 * i, 8) for i in range(1, 32)] +
         [("f%d" % i, FPR + 8 * i, 8) for i in range(32)])


class Bad(Exception):
    pass


def need(ok, what, *args):
    if not ok:
        raise Bad(what % args if args else what)


class Cpu:
    """the R4000 between runs"""

    def __init__(self):
        self.buf = ctypes.create_string_buffer(rnd.randbytes(SIZE + 64), SIZE + 64)
        self.at = -ctypes.addressof(self.buf) & 63
        self.put(EXC, 8, 0)
        self.put(WROTE, 1, 0)
        self.put(POSTED, 4, 0)                  # (no words for the pipe wait)
        self.run("store")                       # (whatever a test before this one left)

    def put(self, at, n, v):
        self.buf[self.at + at:self.at + at + n] = (v & ((1 << 8 * n) - 1)).to_bytes(n, "little")

    def get(self, at, n):
        return int.from_bytes(self.buf[self.at + at:self.at + at + n], "little")

    def state(self, seed):
        """one of a program's states: every part of it from the seed"""
        r = random.Random(seed)
        for _, at, n in PARTS:
            self.put(at, n, r.getrandbits(8 * n))

    def run(self, what="program"):
        """a run has ended: whether it was work"""
        self.put(MODE, 1, 0 if what == "kernel" else 2)
        self.put(KERNEL, 1, what == "kernel")
        self.put(NOW, 8, self.get(NOW, 8) + 4000 + rnd.randrange(90))
        self.put(REGS + 8 * 32, 8, rnd.getrandbits(64))
        if what == "store":
            self.put(WROTE, 1, 1)
        if what == "exception":
            self.put(EXC, 8, self.get(EXC, 8) + rnd.choice((1, 1, 3)))
        before = self.buf.raw
        FLAG.value = 0
        dll.ip17_after(ctypes.addressof(self.buf) + self.at)
        need(self.get(WROTE, 1) == 0, "the store's mark stayed")
        self.put(WROTE, 1, before[self.at + WROTE])
        need(self.buf.raw == before, "the CPU's state was written")
        self.put(WROTE, 1, 0)
        need(FLAG.value in (0, 1), "the flag: %d", FLAG.value)
        return FLAG.value


def t_work():
    for quiet in ("kernel", "program"):
        c = Cpu()
        c.state(1)
        for what, want in (("store", 1), ("exception", 1), (quiet, 1), (quiet, 0), ("store", 1), (quiet, 1), (quiet, 0), ("exception", 1)) * 3:
            need(c.run(what) == want, "%s: %d", what, 1 - want)
        for i in range(40):                     # (it computes, or goes through a list)
            c.state(100 + i)
            need(c.run(quiet), "a %s without a store", quiet)


def t_delay():
    """the kernel's delay loop, and what is nearly one"""
    branches = {"bltz": 0x0460ffff, "bgez": 0x0461ffff, "bltzl": 0x0462ffff, "bgezl": 0x0463ffff, "beq": 0x1060ffff, "bne": 0x1460ffff,
                "blez": 0x1860ffff, "bgtz": 0x1c60ffff, "beql": 0x5060ffff, "bnel": 0x5460ffff, "blezl": 0x5860ffff, "bgtzl": 0x5c60ffff}
    slots = {"subu": 0x00621823, "addiu": 0x2463ffff, "nop": 0, "daddiu": 0x6463ffff, "dsubu": 0x0062182f, "mfc0": 0x40034800}
    near = {"teqi": 0x046cffff, "bgezal": 0x0471ffff, "bc1t": 0x4501ffff, "addiu": 0x2463ffff, "j": 0x0800ffff, "bne back 2": 0x1460fffe,
            "bne on": 0x14600001, "lw": 0x8c63ffff, "sltiu": 0x2c63ffff, "xori": 0x3863ffff, "ldl": 0x6863ffff, "special": 0x0060ffff}
    loads = {"lw": 0x8c630000, "ld": 0xdc630000, "ldl": 0x68630000, "ldr": 0x6c630000, "lbu": 0x90630000, "ll": 0xc0630000, "lwc1": 0xc4630000}
    KSEG0 = 0xffffffff80000000

    def works(words, at=0x929c, space=KSEG0, what="kernel"):
        for i, w in enumerate(words):
            if at + 4 * i + 4 <= len(RAM):
                RAM[at + 4 * i:at + 4 * i + 4] = w.to_bytes(4, "little")
        c, got = Cpu(), []
        for i in range(20):
            c.state(rnd.getrandbits(32))        # (a register counts, and nothing comes back)
            c.put(PC, 8, space + at)
            got.append(c.run(what))
        need(len(set(got)) == 1, "%r", got)
        return got[0]
    for b, bw in branches.items():
        for s, sw in slots.items():
            need(not works((bw, sw)), "%s with %s: work", b, s)
        for s, sw in loads.items():
            need(works((bw, sw)), "%s with %s in its slot: not work", b, s)
        need(works((bw, 0), what="program"), "a program's %s", b)
    for b, bw in near.items():
        need(works((bw, slots["subu"])), "%s: not work", b)
    ok = (branches["bgezl"], slots["subu"])
    need(not works(ok, at=0) and not works(ok, at=len(RAM) - 16), "a delay loop at the memory's ends: work")
    need(works(ok, at=len(RAM) - 12), "a delay loop past the memory's end")
    for space in (0xffffffffa0000000, 0xffffffffc0000000, 0xffffffffe0000000, 0, 0x40000000):
        need(works(ok, space=space), "a delay loop at %x: not work", space)


def t_parts():
    for what in ("program", "kernel"):
        parts(what)


def parts(what):
    c = Cpu()
    for name, at, n in PARTS:
        for bit in [0, 8 * n - 1] + rnd.sample(range(8 * n), 6):
            c.run("store")
            c.state(bit)
            x = c.get(at, n)
            got = []
            for v in (x, x ^ 1 << bit, x):      # kept, not that, that again
                c.put(at, n, v)
                got.append(c.run(what))
            need(got == [1, 1, 0], "bit %d of %s: %r", bit, name, got)
        c.run("store")
        for i in range(30):                     # it counts
            c.put(at, n, c.get(at, n) + 5)
            need(c.run(what), "%s counts: no work in run %d", name, i)
    for i in range(100):
        c.state(1000 + i)
        need(c.run(what), "every part changes: no work in run %d", i)


def t_loops():
    for what in ("program", "kernel"):
        loops(what)


def loops(what):
    for n in range(1, 2 * RUNS + 2):
        for before in (0, 1, 5, 13):            # (runs of something else first)
            c = Cpu()
            for i in range(before):
                c.state(5000 + i)
                need(c.run(what), "before a loop")
            got = []
            for i in range(12 * n + 40):
                c.state(i % n)
                got.append(c.run(what))
            if n <= RUNS:
                known = got.index(0)
                need(not any(got[known:]), "a loop of %d after %d: work again", n, before)
                need(known == n if not before else known <= RUNS + n, "a loop of %d after %d: known at run %d", n, before, known)
            else:
                need(all(got), "a loop of %d states: not work", n)
                continue
            rest = []
            for i in range(40):                 # it has ended
                c.state(9000 + i)
                rest.append(c.run(what))
            need(all(rest[RUNS:]), "after a loop of %d: %r", n, rest)
    c = Cpu()                                   # a loop that stores now and then
    got = []
    for i in range(60):
        c.state(3)
        got.append(c.run("store" if i % 6 == 0 else what))
    need(got == [1, 1, 0, 0, 0, 0] * 10, "a loop with a store every 6th run: %r", got)


def t_random():
    for _ in range(100):
        c, kept, since, polls, states = Cpu(), None, 0, False, rnd.choice((1, 2, 3, 5, 12))
        works = rnd.choice((0, 0.02, 0.3))
        for i in range(200):
            what = rnd.choice(("store", "exception")) if rnd.random() < works else rnd.choice(("program", "kernel"))
            s = rnd.randrange(states)
            c.state(s)
            got = c.run(what)
            if what in ("store", "exception"):
                want, kept = 1, None
            elif kept is None or since == RUNS:
                want, kept, since, polls = 1, s, 0, False
            else:
                since += 1
                if s == kept:
                    since, polls = 0, True
                want = not polls
            need(got == want, "run %d (%s, state %d of %d): %d", i, what, s, states, got)


def main():
    good = 0
    tests = (("stores and exceptions", t_work), ("the kernel's delay loop", t_delay), ("each part of a CPU's state", t_parts),
             ("loops", t_loops), ("random runs", t_random))
    for name, test in tests:
        try:
            test()
            print("ok   %s" % name)
            good += 1
        except Bad as e:
            print("BAD  %s: %s" % (name, e))
    print("naptest: %s" % ("good" if good == len(tests) else "%d of %d" % (good, len(tests))))
    return good != len(tests)


sys.exit(main())
