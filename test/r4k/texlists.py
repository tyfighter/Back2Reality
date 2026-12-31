"""texlists.py - IRIX's search of a graphics board's textures, as shipped and as fixed, on random lists

    python -I -X utf8 test/r4k/texlists.py [COUNT [SEED]]      (build\\r4ktest.exe from build.ps1)

The driver's update_subtex_lists gives each of the board's places the list of partial loads of the
context's texture that is in it; sys/irixfix.asm puts a faster one in its place, in IRIX 6.5 on the Onyx
and in 6.2 on the Crimson (docs/irix-fixes.md).  All four are taken from there, and run on the
R4000 core as IRIX's driver calls them, over lists made up here: textures of several contexts and owners,
free and evicted places with their last texture's name, a texture in two places, orders that differ.

What each must leave in memory is worked out here from what it is for: every word of every node is
compared, and the registers that the shipped one leaves alone.  And the two are compared with each
other: a live place gets the same list from both, unless another place before it has the same name (a
free or evicted one, or a second): then the shipped one gives the list to the first of them, and the
fixed one to every live one.

Each case runs in the interpreter and in the page JIT's blocks, from the first fetch on and from the
third.  COUNT is for each IRIX.  Exit code 1 if anything differs.
"""
import os
import random
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import asm4
import refmodel4 as rm

CODE, STUB, STACK, BOARD, CONTEXT, STATE, ANOTHER, OWNER = 0x2FAF24, 0x2F0000, 0x260000, 0x210000, 0x220000, 0x230000, 0x240000, 0x250000
FREE, EVICTED, INACTIVE, LIVE, RESERVED = range(5)              # a place's state


class Irix:
    """where an IRIX's driver has its fields: the board's banks and the heads of its lists, the context's state
    and the heads of its lists there, a node's owner, context, next, previous, parts"""

    def __init__(self, name, table, n, bits, banks, board, state, lists, owner, context, next_, previous, loads):
        self.name, self.table, self.words, self.bits, self.banks, self.board = name, table, n, bits, banks, board
        self.state, self.lists, self.owner, self.context, self.next, self.previous, self.loads = state, lists, owner, context, next_, previous, loads
        self.size = bits // 8                                   # a pointer's bytes
        self.base = 0xA8 << 56 if bits == 64 else 0x80000000    # cached xkphys, kseg0


IRIXES = (Irix("6.5.22", "texlists65", 51, 64, 0x944, 0xb50, 0x70, 0x38, 8, 0x10, 0x18, 0x20, 0x38),
          Irix("6.2", "texlists62", 59, 32, 0x720, 0x920, 0x48, 0x20, 0xc, 0x14, 0x1c, 0x24, 0x3c))
KEPT = (3, 4, 5, 16, 17, 18, 19, 20, 21, 22, 23, 26, 28, 29, 30)     # registers none of them writes


def words(name):
    """a routine of sys/irixfix.asm's: the words of its dd lines"""
    with open(os.path.join(ROOT, "sys", "irixfix.asm"), encoding="utf-8") as f:
        lines = f.read().split("\n")
    out = []
    for line in lines[lines.index(name + ":") + 1:]:
        m = re.match(r"  (?:times (\d+) )?dd ((?:-1|0x[0-9a-f]+|0)(?:, (?:-1|0x[0-9a-f]+|0))*)", line)
        if not m:
            break
        out += [int(w, 0) & 0xffffffff for w in m[2].split(", ")] * int(m[1] or 1)
    return out


class Node:
    """a place of the board's, or a context's copy of one"""

    def __init__(self, pa, context, owner, name, state, loads):
        self.pa, self.context, self.owner, self.name, self.state, self.loads = pa, context, owner, name, state, loads

    def key(self):
        return self.context, self.owner, self.name


def shipped(banks):
    """for each of the context's: the board's first place of that name"""
    out = {}
    for mine, board in banks:
        for a in mine:
            for b in board:
                if b.key() == a.key():
                    out[b.pa] = a.loads
                    break
    return out


def fixed(banks, context):
    """for each live place of the context's on the board: the next of that name in the context's list, round
    from behind the last one found"""
    out = {}
    for mine, board in banks:
        at = 0
        for b in board if mine else ():
            if b.context != context or b.state == FREE:
                continue
            for k in range(len(mine)):
                a = mine[(at + k) % len(mine)]
                if (a.owner, a.name) == (b.owner, b.name):
                    out[b.pa] = a.loads
                    at = (at + k + 1) % len(mine)
                    break
    return out


def case(r, v):
    """-> [(the context's nodes, the board's)], a pair a bank, for IRIX v"""
    places = list(range(0x10000, 0x200000, 0x100))
    r.shuffle(places)
    me, another, owner = v.base | CONTEXT, v.base | ANOTHER, v.base | OWNER

    def node(context, whose, name, state):
        loads = r.choice((0, v.base | r.randrange(0, 0x200000, 8), r.getrandbits(v.bits)))
        return Node(places.pop(), context, whose, name, state, loads)

    def somewhere(nodes, n):
        nodes.insert(r.randrange(len(nodes) + 1), n)

    twice = r.random() < 0.3
    left = r.choice((0, 0.1, 0.5))                              # free places with the name of one that is live
    mess = r.choice((0, 0, 0.05, 0.3, 1))                       # how far the two orders differ
    banks = []
    for _ in range(r.choice((0, 1, 2, 2, 2, 2))):
        n = r.choice((0, 1, 2, 3, r.randrange(4, 12), r.randrange(12, 60)))
        names = r.sample([(a, b) for a in (*range(1, 38), 0x80000001, 0x80000002, 0xffffffff) for b in (0, 1, 0xffffffff)], n)
        board = [node(me, owner, name, r.choice((EVICTED, INACTIVE, LIVE, LIVE, LIVE, LIVE, RESERVED))) for name in names]
        if twice and names:
            for _ in range(r.randrange(1, 4)):
                somewhere(board, node(me, owner, r.choice(names), r.choice((EVICTED, LIVE, RESERVED))))
        for _ in range(r.randrange(0, 1 + int(n * 0.6))):
            w = r.random()
            if w < 0.3:
                somewhere(board, node(another, owner, (r.randrange(1, 41), 0), r.randrange(5)))
            elif w < 0.5:
                somewhere(board, node(0, 0, (0, 0), FREE))
            elif w < 0.7:
                somewhere(board, node(me, owner + 0x100, (r.randrange(1, 41), 0), r.randrange(5)))
            elif names and r.random() < left * 2:
                somewhere(board, node(me, owner, r.choice(names), FREE))
        mine = [node(me, b.owner, b.name, b.state) for b in board
                if b.context == me and (b.owner == owner and b.state not in (FREE, RESERVED) or r.random() < 0.02)]
        for _ in range(r.choice((0, 0, 1, 3))):                 # (gone from the board since)
            somewhere(mine, node(me, owner, (r.randrange(50, 60), 0), EVICTED))
        for _ in range(int(len(mine) * mess)):
            i, j = r.randrange(len(mine)), r.randrange(len(mine))
            mine[i], mine[j] = mine[j], mine[i]
        banks.append(([] if r.random() < 0.05 else mine, board))
    return banks


def stub(v):
    """the caller: the routine, then the test machine's halt"""
    up = 0 if v.bits == 64 else 0xffffffff << 32
    src = ".name lists\n.pc 0x%x\n.org 0x%x, 0x%x\n  jal 0x%x\n  nop\n  lui $27, 0xbf00\n  sw $zero, 0($27)\n  nop\n" % (
        (up | v.base | STUB,) * 2 + (STUB, up | v.base | CODE))
    return [(pa, rm.host_words_to_guest(d)) for pa, d in rm.load_image(asm4.Assembler(src, "stub").assemble().image()).segments()]


def image(banks, code, want, r, v):
    mem, n = {}, v.size

    def put(pa, x, size=n):
        for i, c in enumerate(x.to_bytes(size, "big")):
            mem[pa + i] = c

    def to(nodes, i):
        """a pointer to the i-th, or none"""
        return v.base | nodes[i].pa if 0 <= i < len(nodes) else 0

    put(BOARD + v.banks, len(banks), 4)
    put(CONTEXT + v.state, v.base | STATE)
    beyond = [[Node(0x300000 + 0x100 * (j + 4 * k), v.base | CONTEXT, v.base | OWNER, (j + 1, 0), LIVE, 0x1000 * (1 + j + 4 * k)) for j in range(3)]
              for k in range(2)]                                # a bank behind the last, which nobody may touch
    banks = banks + [beyond]
    for i in range(len(banks)):
        for nodes, head in zip(banks[i], (STATE + v.lists, BOARD + v.board)):
            put(head + n * i, to(nodes, 0))
            for j, x in enumerate(nodes):
                put(x.pa + v.owner, x.owner)
                put(x.pa + v.context, x.context)
                put(x.pa + v.next, to(nodes, j + 1))
                put(x.pa + v.previous, to(nodes, j - 1))
                put(x.pa + v.loads, x.loads)
                put(x.pa + 0x54, x.state, 4)
                put(x.pa + 0x64, x.name[0], 4)
                put(x.pa + 0x68, x.name[1], 4)
    pages = {p: bytes(mem.get(p + i, 0) for i in range(256)) for p in sorted({p & ~255 for p in mem})}
    after = []
    for x in (x for lists in banks for nodes in lists for x in nodes):
        g = bytearray(pages[x.pa])
        if x.pa in want:
            g[v.loads:v.loads + n] = want[x.pa].to_bytes(n, "big")
        after.append((x.pa, bytes(g)))
    wide = (lambda a: v.base | a) if v.bits == 64 else (lambda a: 0xffffffff << 32 | v.base | a)
    regs = [0] + [r.getrandbits(64) if v.bits == 64 else r.getrandbits(31) for _ in range(31)]
    regs[4], regs[6], regs[29] = wide(BOARD), wide(CONTEXT), wide(STACK)
    return asm4.write_image(
        name="lists", ram_size=0x400000, max_cycles=3000000, init_pc=wide(STUB), init_status=0x20000080 if v.bits == 64 else 0x20000000,
        segments=list(pages.items()) + [(CODE, b"".join(w.to_bytes(4, "big") for w in code))] + stub(v),
        init_regs=regs, exp_reg_mask=sum(1 << i for i in KEPT), exp_regs=regs, memchecks=after)


def same_or_better(banks, a, b, context):
    """what is wrong between the two's results, or None; and whether a live place differs"""
    differs = False
    for mine, board in banks:
        loads = {}
        for x in mine:
            loads.setdefault(x.key(), []).append(x.loads)
        seen = set()
        for x in board:
            if x.state != FREE:
                if x.context == context and x.key() in loads:
                    if b.get(x.pa) not in loads[x.key()]:
                        return "a live place without its texture's list", differs
                elif x.pa in b:
                    return "a list for a place that isn't the context's", differs
                if a.get(x.pa) != b.get(x.pa):
                    differs = True
                    if x.key() not in seen and len(loads.get(x.key(), ())) < 2:
                        return "a live place with another list, and no place of its name before it", differs
            seen.add(x.key())
    return None, differs


def main():
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 300
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    r = random.Random(seed)
    out = os.path.join(ROOT, "build", "run", "texlists")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    for v in IRIXES:
        old, new = words(v.table + "_old"), words(v.table + "_new")
        assert len(old) == len(new) == v.words, (v.name, len(old), len(new))
        other = 0
        for i in range(count):
            banks = case(r, v)
            a, b = shipped(banks), fixed(banks, v.base | CONTEXT)
            bad, differs = same_or_better(banks, a, b, v.base | CONTEXT)
            if bad:
                sys.exit("IRIX %s, case %d of seed %d: %s" % (v.name, i, seed, bad))
            other += differs
            for tag, code, want in (("shipped", old, a), ("fixed", new, b)):
                with open(os.path.join(out, "%s_%05d%s.r4kt" % (v.name, i, tag)), "wb") as f:
                    f.write(image(banks, code, want, r, v))
        print("IRIX %s: %d cases; a live place's list differs in %d, behind another place of the same name" % (v.name, count, other))
    failed = 0
    for mode in ("the interpreter",), ("blocks", "-J"), ("blocks after two rounds", "-J3"):
        q = subprocess.run([os.path.join(ROOT, "build", "r4ktest.exe"), "-q", *mode[1:], out], capture_output=True, text=True)
        lines = (q.stdout + q.stderr).strip().split("\n")
        print("%s: %s" % (mode[0], next((x for x in lines if "passed" in x), lines[-1])))
        if q.returncode:
            print("\n".join(lines[:10]))
        failed += q.returncode != 0
    if not failed:
        shutil.rmtree(out)
    return failed != 0


if __name__ == "__main__":
    sys.exit(main())
