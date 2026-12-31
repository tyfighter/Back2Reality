"""gemem.py - IRIX 6.2's end of a program with pages in the GEs' memory, as shipped and as fixed, on random lists

    python -I -X utf8 test/r4k/gemem.py [COUNT [SEED]]      (build\\r4ktest.exe from build.ps1)

The RealityEngine driver's venice_gemem_destroy frees the lists of a program that ends; sys/irixfix.asm has it
wait first for the pages that are still on their way to the host (gemem-exit, docs/irix-fixes.md).  The
20 words of the routine, SGI's and ours, and the routine that ours call, are taken from there, and run on the
R4000 core inside a made-up rest of the routine, with psema, kern_free and the others made up too: each
writes down what it was called with.  Compared: that journal, in order, with what it must be, worked out
here; and the registers and the stack that the rest of the routine and its caller go on with.

Each case runs in the interpreter and in the page JIT's blocks, from the first fetch on and from the third.
Exit code 1 if anything differs.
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
import texlists

BASE = 0x80000000
CODE = 0x196000                                 # the 20 words
UNLOCK = CODE - 0x880                           # venice_gemem_unlock
HARNESS, STUBS, JOURNAL, STACK, BOARD, PROGRAM, PRIVATE = 0x197000, 0x198000, 0x210000, 0x220000, 0x230000, 0x240000, 0x250000
PSEMA, KERN_FREE, FREE_LIST, WALK = (STUBS + 0x100 * i for i in range(4))
FRAME = 0x40                                    # the routine's
KEPT = (16, 17, 18, 19, 20, 21, 22, 23, 28, 29, 30)     # what a routine leaves alone


def link(words, targets):
    """a jal's target is the link's"""
    todo, out = list(targets), []
    for w in words:
        out.append(w | (BASE | todo.pop(0)) >> 2 & 0x3ffffff if w == 0x0c000000 else w)
    assert not todo
    return out


def harness():
    """the routine's beginning and end, as far as the 20 words need them; what it calls: each writes a mark and
    its two arguments into the journal ($k0 = its end)"""
    up = lambda pa: 0xffffffff << 32 | BASE | pa
    text = [".name gemem", ".pc 0x%x" % up(HARNESS), ".org 0x%x, 0x%x" % (up(HARNESS), HARNESS),
            "  jal 0x%x" % up(HARNESS + 0x40), "  nop", "  lui $27, 0xbf00", "  sw $zero, 0($27)", "  nop",
            ".org 0x%x, 0x%x" % (up(HARNESS + 0x40), HARNESS + 0x40),
            "  addiu $sp, $sp, -0x40", "  sw $a1, 0x44($sp)", "  lw $14, 0x44($sp)", "  sw $ra, 0x1c($sp)", "  sw $a0, 0x40($sp)",
            "  sw $s0, 0x18($sp)", "  lw $15, 0x48($14)", "  sw $15, 0x3c($sp)", "  j 0x%x" % up(CODE), "  nop",
            ".org 0x%x, 0x%x" % (up(HARNESS + 0x100), HARNESS + 0x100),
            "  lw $ra, 0x1c($sp)", "  lw $s0, 0x18($sp)", "  addiu $sp, $sp, 0x40", "  jr $ra", "  nop"]
    for pa, mark in ((PSEMA, 1), (KERN_FREE, 2), (FREE_LIST, 3), (WALK, 4)):
        text += [".org 0x%x, 0x%x" % (up(pa), pa), "  li $2, %d" % mark, "  sw $2, 0($26)", "  sw $a0, 4($26)", "  sw $a1, 8($26)",
                 "  addiu $26, $26, 12"]
        if mark == 2:                           # (freed: its words are anybody's)
            text += ["  li $2, -1", "  sw $2, 0($a0)", "  sw $2, 0xc($a0)"]
        for r in (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25):
            text.append("  li $%d, 0x5a5a%02x5a" % (r, r))      # (what a call may change, changed)
        text += ["  jr $ra", "  nop"]
    return [(pa, rm.host_words_to_guest(d)) for pa, d in rm.load_image(asm4.Assembler("\n".join(text) + "\n", "harness").assemble().image()).segments()]


def case(r):
    """-> pages, hardware context, the stores' records, the other list's"""
    places = list(range(0x100000, 0x180000, 0x40))
    r.shuffle(places)
    n = lambda *c: [BASE | places.pop() for _ in range(r.choice(c))]
    return r.choice((0, 17, 17, 17)), r.choice((-1, 0, 3, 15)), n(0, 1, 1, 2, 5), n(0, 0, 1, 3)


def image(c, code, fixed, r, frame):
    pages, context, stores, others = c
    mem = {}

    def put(pa, x, size=4):
        for i, b in enumerate((x & (1 << 8 * size) - 1).to_bytes(size, "big")):
            mem[(pa & 0x1fffffff) + i] = b

    put(PROGRAM + 0x34, context, 2)
    put(PROGRAM + 0x48, BASE | PRIVATE)
    put(PRIVATE + 0x1b8, pages)
    put(PRIVATE + 0x1ac, stores[0] if stores else 0)
    put(PRIVATE + 0x1d0, others[0] if others else 0)
    for nodes, next_ in (stores, 0x10), (others, 0xc):
        for i, x in enumerate(nodes):
            put(x, 0x1000 + i)
            put(x + 8, BASE | 0x3000 + 0x40 * i)
            put(x + next_, nodes[i + 1] if i + 1 < len(nodes) else 0)
    journal = []
    if pages:
        if fixed and context >= 0:
            for i, x in enumerate(stores):
                journal += [1, BASE | PRIVATE + 0x1c4, 0x19, 4, BASE | 0x3000 + 0x40 * i, None]
        for x in others:
            journal += [2, x, None]
        journal += [3, BASE | BOARD, stores[0] if stores else 0]
    # what a call finds in a1 where its caller gave none: whatever was in it; not compared
    want = [(JOURNAL + 4 * i, x.to_bytes(4, "big")) for i, x in enumerate(journal) if x is not None]
    want.append((JOURNAL + 4 * len(journal), bytes(4)))
    segs = {p: bytes(mem.get(p + i, 0) for i in range(256)) for p in sorted({p & ~255 for p in mem})}
    regs = [0] + [r.getrandbits(31) for _ in range(31)]
    sx = lambda a: 0xffffffff << 32 | BASE | a
    regs[4], regs[5], regs[26], regs[29] = sx(BOARD), sx(PROGRAM), sx(JOURNAL), sx(STACK)
    code = code + [0x08000000 | (BASE | HARNESS + 0x100) >> 2 & 0x3ffffff, 0]                   # on to the routine's end
    code[1] = 0x11200000 | (len(code) - 2) - 2                                                  # (no pages: there too)
    return asm4.write_image(
        name="gemem", ram_size=0x400000, max_cycles=1000000, init_pc=sx(HARNESS), init_status=0x20000000,
        segments=list(segs.items()) + [(CODE, b"".join(w.to_bytes(4, "big") for w in code)), (UNLOCK, b"".join(w.to_bytes(4, "big") for w in frame))]
        + SEGS, init_regs=regs, exp_reg_mask=sum(1 << i for i in KEPT), exp_regs=regs, memchecks=want)


SEGS = harness()


def main():
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 300
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    r = random.Random(seed)
    out = os.path.join(ROOT, "build", "run", "gemem")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    old, new, unlock = (texlists.words("gemem_" + n) for n in ("old", "new", "unlock"))
    assert (len(old), len(new), len(unlock)) == (20, 20, 25), (len(old), len(new), len(unlock))
    for i in range(count):
        c = case(r)
        for tag, words in ("shipped", old), ("fixed", new):
            with open(os.path.join(out, "%05d%s.r4kt" % (i, tag)), "wb") as f:
                f.write(image(c, link(words, (KERN_FREE, FREE_LIST)), tag == "fixed", r, link(unlock, (PSEMA, WALK))))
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
