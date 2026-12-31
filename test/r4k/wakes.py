"""wakes.py - the RealityEngine driver's wake-ups, as shipped and as fixed, with a program that is back at once

    python -I -X utf8 test/r4k/wakes.py      (build\\r4ktest.exe from build.ps1)

A program waits for the pipe with a watchdog armed whose id is noted beside the semaphore.  SGI's handlers wake
it and only then cancel the watchdog whose id is noted; sys/irixfix.asm has them take the id first
(docs/irix-fixes.md).  The words of each of them, SGI's and ours, of IRIX 5.3's driver and of 6.5.22's two,
are taken from there and run on the R4000 core, with vsema and untimeout made up: each writes down what it was
called with and the id it finds noted.  In half of the cases vsema notes a new id, as a program does that is woken
on another CPU and waits again before the handler goes on.

Compared: the calls, in order; the id noted in the end; and the registers that the rest of the handler goes on
with.  SGI's words must show their fault: the new watchdog cancelled, its id gone.  Each case runs in the
interpreter and in the page JIT's blocks.  And no word of IRIX 5.3's uses a register in the slot behind its load,
which an R3000 doesn't have by then.  Exit code 1 if anything differs.
"""
import os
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
CODE, END, STUBS, JOURNAL, STACK, RECORD, MAILBOX = 0x196000, 0x197800, 0x198000, 0x210000, 0x220000, 0x230000, 0x240000
VSEMA, UNTIMEOUT = STUBS, STUBS + 0x200
ID, NEW, COOKIE, RA, ACK = 0x1234, 0x5678, 0x2000FF01, 0x0BADF00D, 0xBABEFEED
V0, V1, A0, A1, T5, S0, S1, S2, RA_ = 2, 3, 4, 5, 13, 16, 17, 18, 31
KEPT = (16, 17, 18, 19, 20, 21, 22, 23, 28, 29, 30)     # what the handler's end counts on, unless SGI's words write it


class Wake:
    """a handler: its list in irixfix.asm, the driver, where the record is (a register, a place of the frame),
    the id's and the semaphore's place in it, whether SGI's asks for an id before it cancels (or wakes, for
    PICKFEED), the registers it leaves other than it found them (None: any)"""

    def __init__(self, name, irix, regs, frame, id_, sema, asks, after=()):
        self.name, self.irix, self.regs, self.frame, self.id, self.sema, self.asks, self.after = name, irix, regs, frame, id_, sema, asks, dict(after)


WAKES = (Wake("pickfeed53", 53, (V1,), (), 0x24, 0x14, "wakes"),
         Wake("idma53", 53, (S0,), (), 0x42C, 0x41C, "cancels"),
         Wake("heavy53", 53, (V1,), (0x60,), 0x148, 0x138, None),
         Wake("page53", 53, (V1,), (), 0x1E4, 0x1D4, None, {S0: None}),
         Wake("vcstage53", 53, (A1,), (), 0x15C, 0x14C, "cancels"),
         Wake("venice", 53, (), (0x70,), 0x174, 0x164, "cancels"),
         Wake("pickfeed25", 65, (S2,), (), 0x30, 0x20, "wakes", {S0: COOKIE}),
         Wake("idma25", 65, (S0,), (), 0x4A0, 0x490, "cancels"),
         Wake("deact25", 65, (S1,), (), 0x1C0, 0x1B0, "cancels"),
         Wake("heavy25", 65, (S1,), (), 0x188, 0x178, None),
         Wake("page25", 65, (), (0x40,), 0x260, 0x250, None, {S0: None}),
         Wake("vcstage25", 65, (A0,), (0x38,), 0x1A0, 0x190, "cancels", {S0: None, S1: COOKIE}),
         Wake("pickfeed19", 65, (S2,), (), 0x30, 0x20, "wakes", {S0: COOKIE}),
         Wake("idma19", 65, (S0,), (), 0x4A0, 0x490, "cancels"),
         Wake("deact19", 65, (S1,), (), 0x1C0, 0x1B0, "cancels"),
         Wake("heavy19", 65, (S1,), (), 0x188, 0x178, None),
         Wake("page19", 65, (), (0x40,), 0x260, 0x250, None, {S0: None}),
         Wake("vcstage19", 65, (A0,), (), 0x1A0, 0x190, "cancels", {S0: None, S1: COOKIE}))


def up(pa):
    return 0xffffffff << 32 | BASE | pa


def jal(pa):
    return 0x0c000000 | (BASE | pa) >> 2 & 0x3ffffff


def link(old, new):
    """the words with their calls: SGI's call vsema and then untimeout; ours name SGI's by its place, or leave it"""
    at = [i for i, w in enumerate(old) if w >> 26 == 3]
    assert len(at) == 2
    shipped = list(old)
    shipped[at[0]], shipped[at[1]] = jal(VSEMA), jal(UNTIMEOUT)
    fixed = [w if w >> 26 != 3 else shipped[(w & 0x3ffffff) - 1 if w & 0x3ffffff else i] for i, w in enumerate(new)]
    assert sorted(w for w in fixed if w >> 26 == 3) == sorted((jal(VSEMA), jal(UNTIMEOUT)))
    return shipped, fixed


def load_delay(words):
    """an R3000's load: whether the next word reads the register"""
    for a, b in zip(words, words[1:]):
        if a >> 26 == 0x23:                                     # lw
            op, rs, rt, loaded = b >> 26, b >> 21 & 31, b >> 16 & 31, a >> 16 & 31
            if rs == loaded and op not in (2, 3) or rt == loaded and op in (0, 4, 5, 0x2B):
                return "%08x %08x" % (a, b)


def stubs(race, field):
    """vsema and untimeout: a mark, the argument and the id that is noted go into the journal ($k0 = its end)"""
    text = [".name wakes", ".pc 0x%x" % up(CODE), ".org 0x%x, 0x%x" % (up(END), END), "  lui $27, 0xbf00", "  sw $zero, 0($27)", "  nop"]
    for pa, mark in (VSEMA, 1), (UNTIMEOUT, 2):
        text += [".org 0x%x, 0x%x" % (up(pa), pa), "  li $2, %d" % mark, "  sw $2, 0($26)", "  sw $a0, 4($26)",
                 "  lui $2, 0x%x" % (BASE + RECORD >> 16), "  lw $3, 0x%x($2)" % field, "  sw $3, 8($26)",
                 "  lui $3, 0x%x" % (BASE + MAILBOX >> 16), "  lw $3, 0($3)", "  sw $3, 12($26)", "  addiu $26, $26, 16"]
        if mark == 1 and race:
            text += ["  li $3, 0x%x" % NEW, "  sw $3, 0x%x($2)" % field]
        for r in (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25):
            text.append("  li $%d, 0x5a5a%02x5a" % (r, r))      # (what a call may change, changed)
        text += ["  jr $ra", "  nop"]
    return [(pa, rm.host_words_to_guest(d)) for pa, d in rm.load_image(asm4.Assembler("\n".join(text) + "\n", "wakes").assemble().image()).segments()]


def image(w, words, fixed, armed, race):
    n, mem = 4 if w.irix == 53 else 8, {}

    def put(pa, x, size=4):
        for i, b in enumerate((x & (1 << 8 * size) - 1).to_bytes(size, "big")):
            mem[pa + i] = b

    first = ID if armed else 0
    put(RECORD + w.id, first)
    put(MAILBOX, ACK)
    if w.name.startswith("idma"):
        put(RECORD + 0xcd8, up(MAILBOX), 8)
    for x in w.frame:
        put(STACK + x, up(RECORD), n)
    put(STACK + (0x1c if n == 4 else 0x60), RA, n)
    if w.name.startswith("vcstage") and n == 8:
        put(STACK + 0x30, COOKIE, 8)
    for i, x in enumerate(words):
        put(CODE + 4 * i, x)
    # where the words go on: the end behind them; and "out", the handler's: its return address, then the end
    end = (0x08000000 | (BASE | END) >> 2 & 0x3ffffff, 0)
    outs = set()
    for i, x in enumerate(words):
        if x >> 26 in (4, 5):
            to = i + 1 + ((x & 0xffff ^ 0x8000) - 0x8000)
            if not 0 <= to <= len(words):
                outs.add(CODE + 4 * to)
    out = min(outs) if outs else None
    if out and len(outs) == 1 and any(x >> 26 == 4 and x >> 16 & 0x3ff and CODE + 4 * (i + 1 + ((x & 0xffff ^ 0x8000) - 0x8000)) == out for i, x in enumerate(words)):
        out -= 4                                                # (only the branch past the return address)
    assert outs <= {out, (out or 0) + 4}, (w.name, [hex(x) for x in outs])
    if out:
        put(out, 0x8fbf001c if n == 4 else 0xdfbf0060)
        put(out + 4, end[0])
        put(out + 8, end[1])
    put(CODE + 4 * len(words), end[0])
    put(CODE + 4 * len(words) + 4, end[1])
    # the journal: (mark, argument, the id noted, the mailbox)
    sema, box, calls, noted = BASE | RECORD + w.sema, 0 if w.name in ("idma25", "idma19") else ACK, [], first
    if fixed:
        if first or w.asks is None:
            calls.append((2, first, 0, box))
        if first or w.asks != "wakes":
            calls.append((1, sema, 0, box))
        noted = NEW if race and calls and calls[-1][0] == 1 else 0
    elif first or w.asks != "wakes":
        calls.append((1, sema, first, box))
        now = NEW if race else first
        if now or w.asks is None:
            calls.append((2, now, now, box))
        noted = 0
    want = [(JOURNAL + 4 * i, x.to_bytes(4, "big")) for i, x in enumerate(x for c in calls for x in c)]
    want += [(JOURNAL + 16 * len(calls), bytes(4)), (RECORD + w.id, noted.to_bytes(4, "big")), (MAILBOX, box.to_bytes(4, "big"))]
    regs = [0] + [0x100000 + 0x1111 * r for r in range(1, 32)]
    regs[V0], regs[T5], regs[26], regs[29] = COOKIE, up(MAILBOX), up(JOURNAL), up(STACK)
    for r in w.regs:
        regs[r] = up(RECORD)
    after = list(regs)
    for r, x in w.after.items():
        after[r] = x
    mask = sum(1 << r for r in KEPT if after[r] is not None)
    if out or w.name == "idma53":
        after[RA_] = RA
        mask |= 1 << RA_
    segs = {p: bytes(mem.get(p + i, 0) for i in range(256)) for p in sorted({p & ~255 for p in mem})}
    return asm4.write_image(name="wakes", ram_size=0x400000, max_cycles=100000, init_pc=up(CODE), init_status=0x20000000,
                            segments=list(segs.items()) + stubs(race, w.id), init_regs=regs, exp_reg_mask=mask, exp_regs=[x or 0 for x in after], memchecks=want)


def main():
    out = os.path.join(ROOT, "build", "run", "wakes")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    failed = 0
    for w in WAKES:
        shipped, fixed = link(texlists.words(w.name + "_old"), texlists.words(w.name + "_new"))
        if w.irix == 53 and load_delay(fixed):
            print("%s: a register read in the slot behind its load: %s" % (w.name, load_delay(fixed)))
            failed = 1
        for tag, words in ("shipped", shipped), ("fixed", fixed):
            for armed in 1, 0:
                for race in 1, 0:
                    with open(os.path.join(out, "%s_%s_%s%s.r4kt" % (w.name, tag, "armed" if armed else "none", "_back" if race else "")), "wb") as f:
                        f.write(image(w, words, tag == "fixed", armed, race))
    for mode in ("the interpreter",), ("blocks", "-J"), ("blocks after two rounds", "-J3"):
        q = subprocess.run([os.path.join(ROOT, "build", "r4ktest.exe"), "-q", *mode[1:], out], capture_output=True, text=True)
        lines = (q.stdout + q.stderr).strip().split("\n")
        print("%s: %s" % (mode[0], next((x for x in lines if "passed" in x), lines[-1])))
        if q.returncode:
            print("\n".join(lines[:12]))
        failed += q.returncode != 0
    if not failed:
        shutil.rmtree(out)
    return failed != 0


if __name__ == "__main__":
    sys.exit(main())
