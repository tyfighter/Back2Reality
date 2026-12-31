"""The Crimson's drawing words through its CPU's queue and one at a time (sys/ip17.asm "Posted stores",
sys/mpg.asm mpg_p3way_n), and what its GEs store for the kernel (sys/mpg.asm oq_put), tested without the
emulator.

    python -I -X utf8 test/crimsontest.py [build\\crimsontest.dll] [SEED [COUNT]]      (build.ps1 -Test)

A program on the Crimson draws with stores to the IP17's pseudo-3way page and into the pipe's FIFO.  With
the queue a block puts them there itself, and the board gives them to the pipe together; without it each
store goes the whole way alone.  The modules are loaded as a DLL (test/crimsontest.asm), and this program
makes up what a CPU does and has it played both ways, on a board each: the pipe must get the same words in
the same order, each word that the CPU reads must be the same and come at the same place among them, and
the boards must be left alike: the latches, what is left of a block, the counters.

  - the senders of IRIX 6.2: OpenGL's vertices (a doubleword set, one word's go), IRIS GL's of 3 words (two
    doublewords), longer blocks with their continuations, whole or cut short, plain words into the FIFO;
  - half sends, lone words, sets of two words' stores, parts of words, goes into A and B, sets of C
    and D, the page's other addresses, command bytes never seen, both pipes by the page and by the count
    byte's bit;
  - the kernel between them: the latches and the count read, kept and put back for another program;
    an IDMA's two words; exceptions; runs that end anywhere; stores by the interpreter;
  - queues of 1 to 512 words, so that every one of those is cut at every place.

The other way, the GEs' output DMA (every board's: docs/re-mpg.md "The message protocol"): messages for the
kernel in one place of its memory, and up to 300,000 words of data between two of them, more than the queue
holds at first.  The kernel must read each message whole, once and in order, and the data must be where they
belong, however late it takes an interrupt, with the GEs on the CPU's thread or on their own, which finds
the queue full and lets the CPU side have its turn anywhere: as when it takes each interrupt at once.

And IRIX 6.2's own faults, fixed in its kernel's code as its driver finds a pipe (sys/irixfix.asm): the fixed
words go where SGI's are, once, near that instruction, and nowhere else.
"""
import ctypes
import os
import random
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "test", "r4k"))
import texlists

DLL = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build", "crimsontest.dll")
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
COUNT = int(sys.argv[3]) if len(sys.argv) > 3 else 400
dll = ctypes.CDLL(DLL)
dll.play.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint64]
dll.ip17_posts.argtypes = [ctypes.c_void_p]
dll.engines.argtypes = [ctypes.c_char_p, ctypes.c_uint64]
dll.os_vfree.argtypes = [ctypes.c_void_p]
dll.ip17_irixfix_board.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
CPU, BUS_CTX, POST_N, POST_MAX, POST_FN, POST_PA, NODE, NODE_CPU, PIPE, ACT, ROOM_END, THREADED, PC = (ctypes.c_uint32 * 13).in_dll(dll, "crimson_at")
PRESENT, TRACE_H, TW_LEFT, TW_CMD, IDMA, TW_SEEN, OQ_MASK, OQ_PTR, OQ_BIG, GEF_EN_AT, OQ_SIZE, OQ_SIZE_MAX, GEF_EN = (
    ctypes.c_uint32 * 13).in_dll(dll, "mpg_places")
LOG_N, BAD = ctypes.c_uint32.in_dll(dll, "g_log_n"), ctypes.c_uint32.in_dll(dll, "g_bad")
LOG = ctypes.addressof(ctypes.c_uint64.in_dll(dll, "g_log"))
PIPES = (ctypes.c_uint64 * 4).in_dll(dll, "g_pipes")
P3WAY, SEL = (ctypes.c_uint32 * 24).in_dll(dll, "p3way"), ctypes.c_uint32.in_dll(dll, "p3way_sel")
STAT = (ctypes.c_uint64 * 64).in_dll(dll, "g_ps")
STORE, WORD, DOUBLE, READ, EXC, END = range(6)
PAGE, FIFO, OTHER = 0x18000000, 0x17002000, 0x400000      # the first pipe's 3-way page and FIFO; the second's
COUNT_REG = 0x17000600                                    # what is left of a 3-way block (pipe 0's)
LATCHES = (0x1a000000, 0x1a000004, 0x19000000, 0x19000004, 0x1b000004)
SETS = [c for c in range(256) if c not in (0x80, 0xff)]   # commands
G_STORE, G_TAKE, G_LOOK = range(3)
G_INTR, G_DATA, G_OFFSET, G_LIST, G_COUNT, G_SWAP = 0x50, 0x60, 0x61, 0x62, 0x63, 0x66     # the MPG's registers for the GEs
RAM, KCOMM, KCOMM_LIST, DATA_LIST, DATA, DATA_PAGES = 0x600000, 0x2000, 0x1000, 0x4000, 0x100000, 1024


class Block:
    """zeroed memory on a cache line"""

    def __init__(self, n):
        self.buf = ctypes.create_string_buffer(n + 64)
        self.at = (ctypes.addressof(self.buf) + 63) & ~63

    def put(self, at, v, n=4):
        ctypes.memmove(self.at + at, v.to_bytes(n, "little"), n)

    def get(self, at, n=4):
        return int.from_bytes(ctypes.string_at(self.at + at, n), "little")


class Machine:
    """a Crimson's CPU board with two pipes"""

    def __init__(self):
        self.cpu, self.node, self.pipes = Block(CPU), Block(NODE), [Block(PIPE), Block(PIPE)]
        self.node.put(NODE_CPU, self.cpu.at, 8)
        self.cpu.put(BUS_CTX, self.node.at, 8)
        for p in self.pipes:
            p.put(PRESENT, 1)
            p.put(TRACE_H, (1 << 64) - 1, 8)

    def play(self, acts, queue):
        """the CPU does acts, with a queue of so many words or without (0): what the pipe got, and the board"""
        for i, p in enumerate(self.pipes):
            PIPES[i] = p.at
        for i in range(24):
            P3WAY[i] = 0
        SEL.value = LOG_N.value = BAD.value = 0
        for i in range(64):
            STAT[i] = 0
        if queue:
            dll.ip17_posts(self.cpu.at)
            assert self.cpu.get(POST_FN, 8), "no queue"
            self.cpu.put(POST_MAX, queue)
        dll.play(self.node.at, b"".join(struct.pack("<IIQQ", *a) for a in acts), len(acts))
        assert not BAD.value, "the pipe's side: %d" % BAD.value
        assert not self.cpu.get(POST_N), "words left in the queue"
        assert not any(ctypes.string_at(self.cpu.at + ROOM_END, CPU - ROOM_END)), "words past the queue's end"
        return ctypes.string_at(LOG, 8 * LOG_N.value), (
            list(P3WAY), SEL.value, [[p.get(at) for at in (TW_LEFT, TW_CMD, IDMA)] + [p.get(TW_SEEN + 4 * i) for i in range(8)] for p in self.pipes],
            [STAT[i] for i in range(64)])


def stream(r, n):
    """what a CPU does: about n things"""
    acts = []
    page, fifo = PAGE, FIFO
    commands = [r.choice(SETS) for _ in range(r.randint(1, 12))]
    kinds = ["vertex", "three", "block", "cut", "fifo", "fifo2"]
    odd = ["half", "lone", "words", "go", "part", "ab", "cd", "alias", "pipe", "bit", "any"]
    rest = ["latches", "switch", "count", "idma", "exc", "end", "read", "by hand"]
    weights = r.choice(((90, 5, 5), (60, 30, 10), (98, 1, 1), (40, 30, 30)))
    usual = r.sample(kinds, r.randint(1, len(kinds)))
    w = lambda: r.getrandbits(32)
    d = lambda: r.getrandbits(64)

    def do(kind, pa, data=0, be=15):
        acts.append((kind, be, pa, data))

    def block(words, cut=0):
        """a block of so many words, four at a time, as rec.so's venSeqData32_ip17; cut: that many sends fewer, or (< 0) more"""
        c = r.choice(commands)
        more = False
        sends = (words + 3) // 4 - cut
        for _ in range(max(sends, 1)):
            do(DOUBLE, page + 8 * c, d())
            do(DOUBLE, page + 0x1800 + 8 * (0x80 if more else words - 1), d())
            more = True
            if r.random() < 0.3:
                c = 0x80                                 # (a later set's command says nothing)

    while len(acts) < n:
        what = r.choice(r.choices((usual, odd, rest), weights)[0])
        c = r.choice(commands)
        if what == "vertex":                             # __glvenDrawArraysV3f...: one word's go
            for _ in range(r.randint(1, 20)):
                do(DOUBLE, page + 8 * r.choice(commands), d())
                do(WORD, page + 0x1800 + 8 * r.choice((2, 2, 2, 1, 0)), w())
        elif what == "three":                            # venSeqData3: 3 words, the fourth stale
            for _ in range(r.randint(1, 8)):
                do(DOUBLE, page + 8 * c, d())
                do(DOUBLE, page + 0x1800 + 8 * r.choice((2, 2, 1, 0)), d())
        elif what == "block":
            block(r.choice((4, 4, 5, 7, 8, 16, 32, 33, 63, 64)))
        elif what == "cut":
            block(r.randint(1, 64), r.randint(-2, 3))
        elif what == "fifo":
            for _ in range(r.randint(1, 10) if r.random() < 0.97 else 600):
                do(WORD, fifo + 8 * r.choice((0, 0, c, r.randrange(0x3fd))), w())
        elif what == "fifo2":
            for _ in range(r.randint(1, 6)):
                do(DOUBLE, fifo + 8 * r.choice((0, c, r.randrange(0x3fd))), d())
        elif what == "half":
            do(DOUBLE, page + r.choice((0, 0x1800)) + 8 * r.choice((c, 2, 3, 0x1f)), d())
        elif what == "lone":
            do(WORD, page + r.choice((0, 0x1800)) + 8 * r.choice((c, 2, 3)) + r.choice((0, 4)), w())
        elif what == "words":                            # a set of two words' stores, whichever they are, and a go
            for _ in range(2):
                do(WORD, page + r.choice((0, 0, 0x800)) + 8 * r.choice((c, c, 2)) + r.choice((0, 4)), w())
            do(r.choice((WORD, DOUBLE)), page + 0x1800 + 8 * r.choice((2, 3, 0x80)), d())
        elif what == "go":                               # a go's first word alone, of a block that wants more
            do(DOUBLE, page + 8 * c, d())
            do(WORD, page + 0x1800 + 8 * r.choice((3, 3, 4, 0x1f, 0x80, 0x82)), w())
        elif what == "part":                             # (partial stores go by the core's bus call)
            do(STORE, r.choice((page, page + 0x1800, fifo)) + 8 * r.choice((c, 2)) + r.choice((0, 4)), w(), r.randrange(1, 15))
        elif what == "ab":
            do(DOUBLE, page + 0x1000 + 8 * r.choice((2, 3, 0x83)), d())
        elif what == "cd":
            do(DOUBLE, page + 0x800 + 8 * c, d())
        elif what == "alias":
            a = page + 0x2000 * r.randrange(1, 8)
            do(DOUBLE, a + 8 * c, d())
            do(WORD, a + 0x1810, w())
        elif what == "pipe":                             # the second pipe's page, or its FIFO
            if r.random() < 0.5:
                do(DOUBLE, page + OTHER + 8 * c, d())
                do(DOUBLE, page + OTHER + 0x1800 + 8 * r.choice((2, 3)), d())
            else:
                do(WORD, fifo + OTHER + 8 * c, w())
        elif what == "bit":                              # the second pipe by the count byte (X's)
            do(DOUBLE, page + 8 * c, d())
            do(DOUBLE, page + 0x1800 + 8 * (0x40 | r.choice((2, 3, 9))), d())
        elif what == "any":
            do(r.choice((WORD, DOUBLE)), page + 8 * r.randrange(0x2000), d())
        elif what == "latches":
            do(READ, r.choice(LATCHES))
        elif what == "count":
            do(READ, COUNT_REG + r.choice((0, OTHER)))
        elif what == "switch":                           # the kernel gives the pipe to another program
            p = r.choice((0, 0, OTHER))
            do(EXC, 0)
            do(READ, COUNT_REG + p)
            for a in LATCHES:
                do(READ, a)
            if r.random() < 0.8:
                for a in LATCHES:
                    do(STORE, a, w() if a != LATCHES[4] else r.choice(SETS) << 8 | r.choice((2, 3, 0x80, 0x1f)))
                do(STORE, COUNT_REG + p, r.randrange(0x40))
        elif what == "idma":                             # its list's address, and a config of no entries
            do(WORD, fifo + 8 * 0x3ff, w() & 0xffff8)
            if r.random() < 0.3:
                do(WORD, fifo + 8 * c, w())
            do(WORD, fifo + 8 * r.choice((0, 0x3fe, 0x3fd)), r.getrandbits(15) << 16)
        elif what == "exc":
            do(EXC, 0)
        elif what == "end":
            do(END, 0)
        elif what == "read":
            do(READ, 0x17000000 + r.choice((0x200, 0x204, 0x600)))
        elif what == "by hand":                          # a send by the interpreter
            for a in (8 * c, 8 * c + 4, 0x1810) + ((0x1814,) if r.random() < 0.5 else ()):
                do(STORE, page + a, w())
        if r.random() < 0.002:
            commands[r.randrange(len(commands))] = r.choice(SETS)
    do(END, 0)
    return acts


def stores(r):
    """what the GEs store for the kernel, and when it looks: some messages, and data"""
    acts = []

    def put(reg, val=0, n=1):
        acts.append((G_STORE, reg, val, n))

    messages = r.randint(2, 30)
    busy = r.choice((0.0, 0.1, 0.5))                         # how often it looks
    for i in range(messages):
        for _ in range(r.choice((0, 0, 1, 1, 2))):           # data: pages of the kernel's, in any order
            n = r.choice((r.randint(1, 40), r.randint(1000, 9000), r.randint(50000, 80000), r.randint(80000, 300000)))
            put(G_LIST, DATA_LIST)
            put(G_OFFSET, 4 * r.randrange(DATA_PAGES * 1024 - n))
            put(G_COUNT, n)
            put(G_DATA, r.getrandbits(32), n)
            if r.random() < busy:
                acts.append((r.choice((G_TAKE, G_LOOK)), 0, 0, 1))
        words = r.randint(1, 5)
        put(G_SWAP)                                          # a message, in the other set of registers
        put(G_INTR)
        put(G_LIST, KCOMM_LIST)
        put(G_OFFSET)
        put(G_COUNT, 2 + words)
        put(G_DATA, r.randrange(11))
        put(G_DATA, i)
        put(G_DATA, r.getrandbits(32), words)
        put(G_INTR, GEF_EN | r.getrandbits(12))
        put(G_SWAP)
        if r.random() < busy:
            acts.append((r.choice((G_TAKE, G_LOOK)), 0, 0, 1))
    return acts + [(k, 0, 0, 1) for k in (G_TAKE, G_LOOK)] * (messages + 2), messages


def engines(acts, pages, quick, threaded, rand=1, takes=0, looks=0):
    """the acts played: the messages the kernel read, its memory, and how large the queue became"""
    pipe, queue, ram = Block(PIPE), Block(8 * OQ_SIZE), Block(RAM)
    pipe.put(PRESENT, 1)
    pipe.put(TRACE_H, (1 << 64) - 1, 8)
    pipe.put(THREADED, threaded)
    pipe.put(OQ_MASK, OQ_SIZE - 1)
    pipe.put(OQ_PTR, queue.at, 8)
    pipe.put(GEF_EN_AT, GEF_EN)
    PIPES[0] = pipe.at
    ctypes.c_uint64.in_dll(dll, "g_ram").value = ram.at
    ctypes.c_uint32.in_dll(dll, "g_ram_size").value = RAM
    ram.put(KCOMM_LIST, KCOMM)
    for i, p in enumerate(pages):
        ram.put(DATA_LIST + 4 * i, DATA + 4096 * p)
    kernel = (ctypes.c_uint32 * 4).in_dll(dll, "g_kernel")
    kernel[0], kernel[1], kernel[2], kernel[3] = quick, rand, takes, looks
    LOG_N.value = BAD.value = 0
    dll.engines(b"".join(struct.pack("<IIII", *a) for a in acts), len(acts))
    size = pipe.get(OQ_MASK) + 1
    if pipe.get(OQ_BIG, 8):
        dll.os_vfree(pipe.get(OQ_BIG, 8))
    ctypes.c_uint64.in_dll(dll, "g_ram").value = 0
    ctypes.c_uint32.in_dll(dll, "g_ram_size").value = 0
    return ctypes.string_at(LOG, 8 * LOG_N.value), ctypes.string_at(ram.at, RAM), size, BAD.value


def engines_test(r, count):
    """the GEs' stores, count streams of them: what went wrong, or None"""
    total = said = longest = 0
    pages = list(range(DATA_PAGES))
    for i in range(count):
        acts, messages = stores(r)
        r.shuffle(pages)
        want = engines(acts, pages, 1, 0)
        assert not want[3] and len(want[0]) == 32 * messages and want[2] == OQ_SIZE, "the quick kernel: %d" % want[3]
        for threaded, takes, looks in ((0, 0, 0), (1, 0, 256), (1, 256, 256), (1, r.randint(0, 256), r.randint(10, 256))):
            got = engines(acts, pages, 0, threaded, r.getrandbits(32) | 1, takes, looks)
            longest = max(longest, got[2])
            if got[:2] != want[:2] or got[3]:
                k = next((k for k in range(messages) if got[0][32 * k:32 * k + 32] != want[0][32 * k:32 * k + 32]), -1)
                return "stores %d of seed %d, %s, %d / %d: %s%s" % (
                    i, SEED, "a thread of their own" if threaded else "one thread", takes, looks,
                    "message %d of %d: %s, not %s" % (k, messages, got[0][32 * k:32 * k + 32].hex(), want[0][32 * k:32 * k + 32].hex())
                    if k >= 0 else "the data", ", a message lost its hold" if got[3] & 8 else ", %d" % got[3] if got[3] else "")
        total += sum(a[3] for a in acts if a[0] == G_STORE)
        said += messages
    # a kernel that never takes the interrupt: the queue ends growing, and the GEs go on
    acts = [(G_STORE, G_LIST, KCOMM_LIST, 1), (G_STORE, G_OFFSET, 0, 1), (G_STORE, G_COUNT, 1, 1), (G_STORE, G_DATA, 9, 1),
            (G_STORE, G_INTR, GEF_EN, 1), (G_STORE, G_LIST, DATA_LIST, 1)]
    for k in range(5):
        acts += [(G_STORE, G_OFFSET, 0, 1), (G_STORE, G_COUNT, 1000000, 1), (G_STORE, G_DATA, k << 24, 1000000)]
    want = engines(acts, pages, 1, 0)
    for threaded in (0, 1):
        got = engines(acts + [(G_TAKE, 0, 0, 1), (G_LOOK, 0, 0, 1)], pages, 0, threaded, 1, 0, 256)
        if got[1][DATA:] != want[1][DATA:] or got[2] != OQ_SIZE_MAX:
            return "a kernel that never looks: a queue of %d" % got[2]
    print("crimsontest: %d streams of the GEs' stores, %d stores, %d messages, a queue of up to %d: good" % (count, total, said, longest))
    return None


FIXES = (("texlists62", 0, 0, ()), ("pipe1", 1, 0, ()), ("gemem", 0, 0x880, "gemem_unlock"))    # whose words, the pipe they go with,
                                                          # how far before them the routine is that they call, its words


def fixes_test(r, count):
    """a kernel's instruction reads a pipe's BOARD_ID, with SGI's words of a fix somewhere near it: what went wrong, or None"""
    top, span = 0x180000, 0x40000
    fixes = []
    for name, pipe, before, called in FIXES:
        old, new, mask = (texlists.words(name + "_" + w) for w in ("old", "new", "mask"))
        assert len(old) == len(new) == len(mask) and all(a == b for a, b, m in zip(old, new, mask) if m != 0xffffffff), name
        called = texlists.words(called) if called else []
        fixes.append((name, pipe, before, old, new, mask, called, [0xfc000000 if w >> 26 == 3 else 0xffffffff for w in called]))
    some = [w for f in fixes for w in f[3] + f[4] + f[6]] + [0]
    noise = struct.pack("<%dI" % (top // 4), *r.choices(some, k=top // 4))
    cpu, node, ram = Block(CPU), Block(NODE), Block(top)
    node.put(NODE_CPU, cpu.at, 8)
    ctypes.c_uint64.in_dll(dll, "g_ram").value = ram.at
    ctypes.c_uint64.in_dll(dll, "g_ram_size").value = top
    off, written = ctypes.c_uint32.in_dll(dll, "g_kfix_off"), (ctypes.c_uint32 * 3).in_dll(dll, "g_written")
    looks = 0

    def link(words, mask):
        """as a link leaves them: what isn't compared is anything"""
        return [w & m | r.getrandbits(32) & ~m for w, m in zip(words, mask)]

    def memory(*parts):
        """the noise, and these words in it"""
        b = bytearray(noise)
        for pa, words in parts:
            if 0 <= pa and pa + 4 * len(words) <= top:
                b[pa:pa + 4 * len(words)] = struct.pack("<%dI" % len(words), *words)
        ctypes.memmove(ram.at, bytes(b), top)
        return b

    def look(pc, pipe, before, where=None, new=()):
        """the board is found there: new is at where, and the rest is what it was; else the reason"""
        nonlocal looks
        looks += 1
        cpu.put(PC, pc & 0xffffffffffffffff, 8)
        written[0] = 0
        dll.ip17_irixfix_board(node.at, pipe)
        if where is not None:
            before[where:where + 4 * len(new)] = struct.pack("<%dI" % len(new), *new)
        assert ctypes.string_at(ram.at, top) == bytes(before), "memory"
        assert tuple(written) == (1, where, 4 * len(new)) if where is not None else not written[0], "what the CPUs have of it"

    def case(f, k):
        name, pipe, before, old, new, mask, called, cmask = f
        n, s = 4 * len(old), 0xffffffff80000000
        pc = r.randrange(span, top - span, 4)
        low = pc - span
        pa = r.choice((low, pc + span - n, r.randrange(low, pc + span - n + 1, 4)))
        if k == 0:                                           # memory's two ends
            pc, pa = r.choice(((r.randrange(before, span, 4), before), (top - 4, top - n)))
            low = max(pc - span, 0)
        got, routine = link(old, mask), link(called, cmask)
        fixed = [b if m == 0xffffffff else a for a, b, m in zip(got, new, mask)]
        site = (pa, got), (pa - before, routine)
        b = memory(*site)
        look(s | pc, 1 - pipe, b)                            # the other pipe's
        look(0xffffffffa0000000 | pc, pipe, b)               # uncached: the PROM's
        look(pc, pipe, b)                                    # a program's
        look(s | top + pc, pipe, b)                          # no memory there
        off.value = 1
        look(s | pc, pipe, b)                                # -x
        off.value = 0
        if k:
            for far in (pa - span - 4, pa + n + span):       # too far from there, either way
                if 0 <= far < top and not low <= far - 4 < low + 4:
                    look(s | far, pipe, b)
        look(s | pc, pipe, b, pa, fixed)
        look(s | pc, pipe, b)                                # again
        i, bit = r.randrange(len(old)), 1 << r.randrange(32)
        look(s | pc, pipe, memory((pa, got[:i] + [got[i] ^ bit] + got[i + 1:]), site[1]),
             *(() if mask[i] & bit else (pa, [w ^ bit if j == i else w for j, w in enumerate(fixed)])))     # one bit of a word
        other = r.choice([x for x in range(low, min(pc + span, top) - n + 1, 4) if abs(x - pa) >= n and not -n < x - (pa - before) < 4 * len(called)])
        look(s | pc, pipe, memory(*site, (other, link(old, mask))))      # two of them
        if called:
            i, bit = r.randrange(len(called)), 1 << r.randrange(32)
            look(s | pc, pipe, memory(site[0], (pa - before, routine[:i] + [routine[i] ^ bit] + routine[i + 1:])),
                 *(() if cmask[i] & bit else (pa, fixed)))   # one bit of the routine they call
            look(s | pc, pipe, memory(site[0], (pa - before + r.choice((-4, 4)), routine)))      # it is elsewhere
            look(s | r.randrange(0, span, 4), pipe, memory((before - 4, got)))                   # and would be below memory

    try:
        for k in range(count):
            for f in fixes:
                case(f, k)
    except AssertionError as e:
        return "the fix %s, round %d of seed %d: %s" % (f[0], k, SEED, e)
    finally:
        ctypes.c_uint64.in_dll(dll, "g_ram").value = ctypes.c_uint64.in_dll(dll, "g_ram_size").value = 0
    print("crimsontest: %d fixes of IRIX 6.2's kernel, %d looks at it: good" % (len(fixes), looks))
    return None


def main():
    r = random.Random(SEED)
    wrong = fixes_test(random.Random(SEED), max(COUNT // 40, 1)) or engines_test(random.Random(SEED), max(COUNT // 10, 1))
    if wrong:
        print("crimsontest: " + wrong)
        return 1
    words = acts_ = runs = 0
    for i in range(COUNT):
        acts = stream(r, r.choice((5, 40, 300, 2000)))
        want = Machine().play(acts, 0)
        for queue in (512, r.randint(1, 40), r.randint(1, 512)):
            got = Machine().play(acts, queue)
            runs += 1
            if got != want:
                a, b = want[0], got[0]
                k = next((k for k in range(0, max(len(a), len(b)), 8) if a[k:k + 8] != b[k:k + 8]), -1)
                print("crimsontest: stream %d of seed %d, a queue of %d: %s" % (i, SEED, queue, (
                    "word %d of %d / %d: %s, one at a time %s" % (k // 8, len(b) // 8, len(a) // 8, b[k:k + 8].hex(), a[k:k + 8].hex())
                    if k >= 0 else "the board: %s\n one at a time %s" % (got[1], want[1]))))
                return 1
        words += len(want[0]) // 8
        acts_ += len(acts)
    print("crimsontest: %d streams of a CPU's stores, %d acts, %d words for the pipe, %d queues: good" % (COUNT, acts_, words, runs))
    return 0


if __name__ == "__main__":
    sys.exit(main())
