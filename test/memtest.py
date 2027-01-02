"""The emulator's memory (sys/mem.asm, sys/mem.inc), tested without the emulator.

    python -I -X utf8 test/memtest.py [build\\memtest.dll] [SEED]      (build.ps1 -Test)

The module is loaded as a DLL (test/memtest.asm), several copies of it, each with a range of its own:
one an emulator's, which holds it as a placeholder, the next a test program's, a plain reservation; and
in another process the other way round, since only the first copy finds the place free that the range
should have.  In each:

  - the range's parts are where they belong, and the modules' arrays are there, on their alignment,
    zeros, in the order they were made, none over another; a second group's when it is asked for;
  - regions: their places and sizes, what may be done in them, nothing behind them, the table;
  - blocks, taken, given more memory and given back at random: each where a model here says (the first
    place that is large enough), zeros where it has memory and nowhere else any, nothing next to it,
    nothing left of it once it is given back; the table; what is refused; no memory to be had;
  - blocks taken and given back by eight threads at once.

And a run ends, saying why, without the addresses for the range, the room for a region or for one more.

Then the emulator itself, by its sources and its file: only sys/mem.asm asks Windows for memory, but for
what the clipboard and a drag take over; no variable of the program's own is larger than a page, but for
the log's buffers, which have to work when memory doesn't; and it is linked right in front of the range,
but Windows may put it elsewhere, and finds no address in it to be changed for that.
"""

import bisect
import ctypes
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import threading

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARGS = sys.argv[1:]
DLL = os.path.abspath(ARGS[0]) if ARGS else os.path.join(ROOT, "build", "memtest.dll")
SEED = int(ARGS[1]) if len(ARGS) > 1 else 1
P, U, Q = ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint64
K, M, G = 1 << 10, 1 << 20, 1 << 30

BASE, SPAN, REGIONS, BLOCKS = 1 << 44, 64 * G, 16 * G + 2 * M, 32 * G
UNIT, TABLE, REGIONS_MAX = 64 * K, 1 * M, 120
FRONT = 16 * M                                    # what the program has in front of the range (build.ps1)
CODE, RAM, LARGE = 1, 2, 4
COMMIT, RESERVE, FREE = 0x1000, 0x2000, 0x10000


class Bad(Exception):
    pass


def need(ok, what, *args):
    if not ok:
        raise Bad(what % args if args else what)


class Info(ctypes.Structure):                     # MEMORY_BASIC_INFORMATION
    _fields_ = [("base", Q), ("alloc", Q), ("alloc_prot", U), ("part", U), ("size", Q), ("state", U), ("prot", U),
                ("type", U), ("pad", U)]


k32 = ctypes.WinDLL("kernel32")
k32.VirtualQuery.argtypes = [P, P, ctypes.c_size_t]


def at(a):
    i = Info()
    need(k32.VirtualQuery(a, ctypes.byref(i), ctypes.sizeof(i)), "VirtualQuery %x", a)
    return i


# ── a copy of the module ────────────────────────────────────────────────────────────────────────

class Memory:
    def __init__(self, path):
        lib = self.lib = ctypes.WinDLL(path)
        for name, res, args in (("mem_start", None, [U]), ("mem_get", Q, [Q, U, ctypes.c_char_p]), ("mem_take", Q, [Q, Q, Q]),
                                ("mem_commit", Q, [Q, Q]), ("mem_give", U, [Q]), ("more_arrays", None, []), ("no_arrays", None, [])):
            f = getattr(lib, name)
            f.restype, f.argtypes = res, args
            setattr(self, name, f)
        (P * 2).in_dll(lib, "g_real")[:] = [ctypes.cast(k32.VirtualAlloc, P), ctypes.cast(k32.VirtualFree, P)]
        self.fail = ctypes.c_int32.in_dll(lib, "g_fail")
        self.names = []                           # (the strings that the table points to)

    def u64(self, name):
        return Q.in_dll(self.lib, name).value

    def u32(self, name):
        return U.in_dll(self.lib, name).value

    def regions(self):
        n = self.u32("g_mem_n")
        t = (Q * (4 * n)).in_dll(self.lib, "g_mem_tab") if n else []
        return [(t[i], t[i + 1], ctypes.string_at(t[i + 2]).decode(), t[i + 3] & 0xffffffff) for i in range(0, 4 * n, 4)]

    def blocks(self):
        n = self.u32("g_blk_n")
        t = (Q * (3 * n)).from_address(self.u64("g_blk_tab")) if n else []
        return [tuple(t[i:i + 3]) for i in range(0, 3 * n, 3)]

    def get(self, n, flags, name):
        self.names.append(ctypes.create_string_buffer(name.encode()))
        return self.mem_get(n, flags, self.names[-1])


def zeros(a, n):
    return ctypes.string_at(a, n).count(0) == n


# ── the parts ───────────────────────────────────────────────────────────────────────────────────

def arrays(mem, group):
    """the group's arrays: each on its alignment, one behind another in the last region, zeros"""
    n = U.in_dll(mem.lib, "g_arrays_n").value
    t = (Q * (4 * n)).in_dll(mem.lib, "g_arrays")
    start, size, name, _ = mem.regions()[-1]
    need(name == ("modules' arrays", "more arrays")[group], "the region is called %s", name)
    end = start
    for ptr, size_a, align, g in [t[i:i + 4] for i in range(0, 4 * n, 4)]:
        a = Q.from_address(ptr).value
        if g > group:
            need(a == 0, "an array of a group that isn't there yet")
        if g != group:
            continue
        need(a % align == 0 and end <= a < end + align, "an array of %d is at %x, the last one ends at %x", size_a, a, end)
        need(zeros(a, size_a), "an array isn't zeros")
        ctypes.memset(a, 0xa5, size_a)
        end = a + size_a
    need(end + 64 <= start + size, "the last array has too little behind it")


def regions(mem, emulator, rnd):
    base = mem.u64("g_mem_base")
    old = mem.regions()
    if emulator:                                  # (a test program has none of the guest's)
        ram = mem.get(3 * M + 5, RAM | LARGE, "RAM")
        need(ram == base and mem.regions()[-1][2] == "RAM", "the guest's RAM is at %x", ram)
        need(zeros(ram, 3 * M + 5), "the guest's RAM isn't zeros")
        old = mem.regions()
    end = old[-1][0] + old[-1][1] if old[-1][2] != "RAM" else old[-2][0] + old[-2][1]
    for i in range(12):
        n = rnd.choice((1, 65535, 65536, 65537, 2 * M, 2 * M + 1, rnd.randrange(1, 9 * M)))
        flags = rnd.choice((0, 0, CODE, LARGE, CODE | LARGE))
        a = mem.get(n, flags, "region %d" % i)
        want = -(-(end + UNIT) // (2 * M)) * 2 * M
        need(a == want, "a region is at %x, not at %x", a, want)
        r = mem.regions()[-1]
        unit = 2 * M if r[3] & LARGE else UNIT
        need(r[:3] == (a, -(-n // unit) * unit, "region %d" % i), "the table has %r", r)
        need(r[3] & ~LARGE == flags & ~LARGE and not r[3] & ~flags, "its flags are %x, not %x", r[3], flags)
        for p in (a, a + r[1] - 1):
            need((at(p).state, at(p).prot & 0xff) == (COMMIT, 0x40 if flags & CODE else 4), "what may be done at %x", p)
        end = a + r[1]
        need(at(end).state != COMMIT and at(a - 1).state != COMMIT, "there is something next to a region")
        need(zeros(a, n), "a region isn't zeros")
        ctypes.memset(a, 0x5a, n)
    need(len(mem.regions()) == len(old) + 12, "the table's length")


class Model:
    """where the blocks have to be"""

    def __init__(self, mem):
        self.mem, self.first, self.end = mem, mem.u64("g_blk_tab") + TABLE + UNIT, mem.u64("g_mem_end")
        self.at, self.size, self.who = [], {}, {}

    def place(self, n):
        pos = self.first
        for a in self.at:
            if a - pos >= n + UNIT:
                return pos
            pos = a + self.size[a] + UNIT
        return pos if pos + n <= self.end else 0

    def take(self, n, have, who):
        size = -(-n // UNIT) * UNIT
        want = self.place(size) if n else 0
        a = self.mem.mem_take(n, have, who)
        need(a == want, "a block of %d is at %x, not at %x", n, a, want)
        if a:
            bisect.insort(self.at, a)
            self.size[a], self.who[a] = size, who
        return a

    def give(self, a):
        need(self.mem.mem_give(a) == 1, "a block can't be given back")
        self.at.remove(a)
        del self.size[a], self.who[a]

    def table(self):
        need(self.mem.blocks() == [(a, self.size[a], self.who[a]) for a in self.at], "the table of blocks")


def page(n):
    return -(-n // 4096) * 4096


def blocks(mem, rnd):
    m, have = Model(mem), {}
    m.table()
    most = 0
    for step in range(2500):
        x = rnd.random()
        if x < 0.45 or not have:
            n = rnd.choice((1, 4096, 4097, UNIT, UNIT + 1, rnd.randrange(1, 3 * UNIT), rnd.randrange(1, 2 * M), 300 * M))
            h = 0 if n > 2 * M else rnd.choice((0, n, n, n, rnd.randrange(1, n + 1)))
            a = m.take(n, h, rnd.randrange(1 << 47))
            need(zeros(a, h), "a block isn't zeros")
            if h:
                ctypes.memset(a, 1 + step % 255, h)
            have[a] = [n, h, 1 + step % 255]
            need(at(a - 1).state != COMMIT and at(a + m.size[a]).state != COMMIT, "there is something next to a block")
        elif x < 0.6:                             # more memory for one that has some
            a = rnd.choice(list(have))
            n, h, c = have[a]
            top = min(m.size[a], h + 2 * M)
            if page(h) < top:
                new = rnd.randrange(page(h) + 1, top + 1)
                need(mem.mem_commit(a + page(h), new - page(h)), "no more memory")
                need(ctypes.string_at(a, h).count(c) == h and zeros(a + page(h), new - page(h)), "what is in a block")
                ctypes.memset(a, c, new)
                have[a][1] = new
        else:
            a = rnd.choice(list(have))
            n, h, c = have.pop(a)
            need(ctypes.string_at(a, h).count(c) == h, "a block has something else in it")
            if h:
                need(at(a).state == COMMIT and at(a + h - 1).state == COMMIT, "a block's memory")
            if page(h) < m.size[a]:
                need(at(a + page(h)).state == RESERVE, "a block has more memory than it was given")
            size = m.size[a]
            m.give(a)
            i = at(a)
            need(i.state == RESERVE and i.size >= size, "something is left of a block")
        most = max(most, len(have))
        if step % 50 == 0:
            m.table()
    # what is refused
    need(mem.mem_take(0, 0, 1) == 0 and mem.mem_take(33 * G, 0, 1) == 0 and mem.mem_take((1 << 64) - 1, 0, 1) == 0, "a block of no size, or of too much")
    for a in (0, m.first + 1, BASE - 1, m.end):
        need(mem.mem_give(a) == 0, "something else is given back")
    for h in (1, 5000, UNIT):                     # no memory: nothing is left of it
        mem.fail.value = 1
        need(mem.mem_take(UNIT, h, 1) == 0 and mem.fail.value == 0, "a block without its memory")
    m.table()
    big = m.take(20 * G, 0, 7)
    need(big and m.take(20 * G, 0, 7) == 0, "two of 20 GiB")
    m.table()
    for a in list(m.at):
        m.give(a)
    m.table()
    return most


def threads(mem, seed):
    bad = []

    def one(k):
        rnd, have = random.Random(seed * 100 + k), {}
        try:
            for step in range(400):
                if rnd.random() < 0.55 or not have:
                    n = rnd.randrange(1, 4 * UNIT)
                    a = mem.mem_take(n, n, k)
                    need(a and a not in have and zeros(a, n), "a block isn't there, or isn't zeros")
                    ctypes.memset(a, k + 1, n)
                    have[a] = n
                else:
                    a, n = have.popitem()
                    need(ctypes.string_at(a, n).count(k + 1) == n, "another thread's in it")
                    need(mem.mem_give(a) == 1, "it can't be given back")
            for a in have:
                need(mem.mem_give(a) == 1, "it can't be given back")
        except Exception as e:
            bad.append(e)

    ts = [threading.Thread(target=one, args=(k,)) for k in range(8)]
    [t.start() for t in ts]
    [t.join() for t in ts]
    need(not bad, "threads: %s", bad)
    need(mem.u32("g_blk_n") == 0, "blocks are left")


# ── a process ───────────────────────────────────────────────────────────────────────────────────

def copies(kinds, seed, folder):
    for i, emulator in enumerate(kinds):
        path = os.path.join(folder, "mem%d_%d.dll" % (os.getpid(), i))
        shutil.copyfile(DLL, path)
        mem, rnd = Memory(path), random.Random(seed * 10 + i)
        mem.mem_start(emulator)
        base, end = mem.u64("g_mem_base"), mem.u64("g_mem_end")
        need(base % (2 * M) == 0 and end - SPAN <= base < end - SPAN + 2 * M, "the range is %x to %x", base, end)
        need((base == BASE) == (i == 0), "copy %d has the range at %x", i, base)
        need(mem.u64("g_blk_tab") == base + BLOCKS, "the blocks' part is at %x", mem.u64("g_blk_tab"))
        need([r[0] for r in mem.regions()] == [base + REGIONS], "the first region")
        arrays(mem, 0)
        regions(mem, emulator, rnd)
        mem.more_arrays()
        arrays(mem, 1)
        n = mem.u32("g_mem_n")
        mem.no_arrays()
        need(mem.u32("g_mem_n") == n, "a region for no arrays")
        most = blocks(mem, rnd)
        threads(mem, seed)
        print("  %s, %s: %d regions, up to %d blocks at a time" % (("a test program's", "an emulator's")[emulator],
              "at its place" if i == 0 else "anywhere", n, most))


def die(what):
    """in a process of its own: it ends in the module"""
    mem = Memory(DLL)
    if what == "addresses":
        mem.fail.value = -1
        mem.mem_start(0)
    if what == "large":                           # (where Windows would have the addresses)
        mem.mem_start(0)
        mem.get(17 * G, 0, "a large thing")
    mem.mem_start(1)
    if what == "ram":
        mem.get(17 * G, RAM, "too much RAM")
    for i in range(REGIONS_MAX + 1):
        mem.get(1, 0, "region %d" % i)


ASKS = re.compile(r"\b(VirtualAlloc(?:2|Ex\w*)?|VirtualFree(?:Ex)?|MapViewOfFile3|NtAllocateVirtualMemory|GetProcessHeap|"
                  r"Heap(?:Create|Alloc|ReAlloc)|Rtl(?:Re)?AllocateHeap|LocalAlloc|Global(?:Re)?Alloc|CoTaskMemAlloc|SysAllocString\w*)\b")
GIVEN = {"host/dragout.asm": "a drag", "ui/edit.asm": "the clipboard", "ui/picture.asm": "the clipboard", "ui/win.inc": ""}
LOGS = {"log_buf", "con_buf", "tlog_buf"}


def program(root, build):
    """the emulator: who asks for memory, how large its variables are, where it lies"""
    for part in ("host", "sys", "gfx", "ui", "r3k", "r4k", "r10k"):
        for name in sorted(os.listdir(os.path.join(root, part))):
            if name.endswith((".asm", ".inc")):
                for i, line in enumerate(open(os.path.join(root, part, name), encoding="utf-8")):
                    for f in ASKS.findall(line.partition(";")[0]):
                        f = "%s/%s:%d: %s" % (part, name, i + 1, f)
                        need(name == "mem.asm" or f.endswith(" GlobalAlloc") and f.partition(":")[0] in GIVEN, "%s (sys/mem.inc)", f)
    if not os.path.exists(os.path.join(build, "b2r.exe")):
        return "no b2r.exe here"
    head = open(os.path.join(build, "b2r.exe"), "rb").read(4096)
    pe = int.from_bytes(head[0x3c:0x40], "little") + 4
    base, size = (int.from_bytes(head[pe + 20 + o:pe + 20 + o + n], "little") for o, n in ((24, 8), (56, 4)))
    need(base == BASE - FRONT and size <= FRONT, "the program is at %#x, %#x bytes", base, size)
    moves, stripped = int.from_bytes(head[pe + 20 + 156:pe + 20 + 160], "little"), head[pe + 18] & 1
    need(moves <= 8 and not stripped, "%d bytes of relocations: an address in full (sys/ptrs.inc), or Windows can't move the program", moves)
    ends, names = {}, {}                          # the map's writable parts: a section's end, its variables
    for line in open(os.path.join(build, "b2r.map"), encoding="latin-1"):
        if m := re.match(r" (\w{4}):(\w{8}) (\w{8})H \.(?:data|bss)\S* +DATA", line):
            ends[m[1]] = max(ends.get(m[1], 0), int(m[2], 16) + int(m[3], 16))
        elif (m := re.match(r" (\w{4}):(\w{8}) +(\S+) +\w{16} ", line)) and m[1] in ends:
            names.setdefault(m[1], {}).setdefault(int(m[2], 16), m[3])
    need(len(ends) == 1 and len(names) == 1, "the map's sections: %r", ends)
    (end,), (names,) = ends.values(), names.values()
    places = sorted(names) + [end]
    for a, b in zip(places, places[1:]):
        need(b - a <= 4096 + 64 or names[a] in LOGS, "%s has %d bytes of the program's own data: an array (sys/mem.inc)", names[a], b - a)
    return "%d variables, %d KB" % (len(names), end // K)


def main():
    if len(ARGS) > 2:                             # (this program's own, below)
        if ARGS[2] == "die":
            die(ARGS[3])
        copies([int(k) for k in ARGS[2]], SEED, ARGS[3])
        return
    me = [sys.executable, "-I", "-X", "utf8", os.path.abspath(__file__), DLL, str(SEED)]
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
        runs = [subprocess.Popen(me + [kinds, folder], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for kinds in ("110", "001")]
        more = "\nmem: Windows has no more: end other programs, or give the machine less memory or fewer processors"
        ends = {"addresses": "mem: no addresses for the emulator's memory", "large": "mem: no memory for a large thing (MiB: 17408)" + more,
                "ram": "mem: no memory for too much RAM (MiB: 17408)" + more, "many": "mem: no memory for region %d (MiB: 1)" % (REGIONS_MAX - 1) + more}
        dead = {k: subprocess.Popen(me + ["die", k], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for k in ends}
        bad = 0
        for r in runs:
            out = r.communicate()[0]
            print(out, end="")
            bad += r.returncode != 0
        for k, r in dead.items():
            out = r.communicate()[0]
            if r.returncode != 1 or out.strip() != ends[k]:
                bad += 1
                print("%s: exit %s, %r" % (k, r.returncode, out))
    try:
        print("  the program itself: %s" % program(ROOT, os.path.dirname(DLL)))
    except Bad as e:
        bad += 1
        print("  the program itself: %s" % e)
    if bad:
        sys.exit("memtest: FAILED")
    print("memtest: good (seed %d)" % SEED)


if __name__ == "__main__":
    main()
