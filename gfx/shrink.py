# gfx/shrink.py - compiles a shader for b2r.exe, small (2026-12-28).  `glslc -O` puts every function
# into each place that calls it: raster.comp became 268 KB that way, and the shaders were a third of
# the program.  A graphics driver's compiler puts the functions in their places itself (they ask it
# to: Inline), so the file needn't: here they stay functions, an expression that stands in several
# places becomes one too, and what is left is tidied up.  The eleven shaders' 702 KB are 307 KB so.
# Nothing is packed: Vulkan is given what this writes.
#   A card runs them no slower for it: 15 recordings drawn on an RTX PRO 6000 took 0.978 of the time
# they took with the shaders of `glslc -O`, none more than 1.003, and each frame buffer was the same
# to the bit (MEASURED 2026-12-29, docs/perf-ledger.md 39).
#
#   python gfx/shrink.py SOURCE OUT.spv [glslc's options]
#
# build.ps1 runs it for each shader.  glslc compiles without optimizing (-O0), so that all functions
# are there; then come the passes below, each a function that changes a module, with spirv-opt's
# between them (OPT, TIDY); spirv-val looks at the result.  A pass is written for what glslang
# makes of our shaders, not for any SPIR-V.  What each is worth of the 395 KB saved (2026-12-29, all
# of them less the one): by_value 74 KB, outline 16, eager 14, inline 11, casts 4, the others 1 or 2
# each.  tools/re/spvsame.py compares what goes in with what comes out.
import collections, heapq, json, os, struct, subprocess, sys, tempfile

SDK = os.environ.get("VULKAN_SDK") or "C:/src/VulkanSDK/1.4.363.0"

# spirv-opt's passes: what `-O` has, less putting the functions in place (and what only that makes
# worthwhile) and taking whole structures apart (which makes more words here)
OPT = """--eliminate-dead-members --eliminate-dead-functions --private-to-local --convert-local-access-chains
    --eliminate-local-single-block --eliminate-local-single-store --eliminate-dead-code-aggressive --ssa-rewrite
    --eliminate-dead-code-aggressive --ccp --eliminate-dead-code-aggressive --eliminate-dead-branches --simplify-instructions
    --if-conversion --copy-propagate-arrays --reduce-load-size --eliminate-dead-code-aggressive --merge-blocks
    --redundancy-elimination --eliminate-dead-branches --merge-blocks --simplify-instructions --eliminate-dead-inserts
    --vector-dce --eliminate-dead-code-aggressive --remove-duplicates --trim-capabilities""".split()
TIDY = "--simplify-instructions --redundancy-elimination --eliminate-dead-code-aggressive --merge-blocks".split()


# ── a module: read, written ─────────────────────────────────────────────────────────────────────
class Grammar:
    """what each instruction's words are, from the SDK's own tables"""
    def __init__(g):
        load = lambda n: json.load(open(SDK + "/Include/spirv/unified1/%s.grammar.json" % n,
                                        encoding="utf-8"))
        core = load("spirv.core")
        g.kinds = {k["kind"]: k for k in core["operand_kinds"]}
        g.enums = {n: {int(str(e["value"]), 0): e for e in k["enumerants"]} for n, k in g.kinds.items()
                   if "enumerants" in k}
        g.ops, g.num = {}, {}
        for i in core["instructions"]:
            g.ops.setdefault(i["opcode"], i); g.num[i["opname"]] = i["opcode"]
        g.ext = {i["opcode"]: i["opname"] for i in load("extinst.glsl.std.450")["instructions"]}


class Ins:
    """an instruction: its name, the ids of its type and its result (0: none), its other operands'
    words, and which of those are ids (ref)"""
    __slots__ = ("op", "type", "id", "w", "ref")

    def __init__(s, op, type=0, id=0, w=(), ref=None):
        s.op, s.type, s.id, s.w, s.ref = op, type, id, list(w), [True] * len(w) if ref is None else list(ref)

    def ids(s): return [x for x, r in zip(s.w, s.ref) if r]

    def size(s): return 1 + (s.type != 0) + (s.id != 0) + len(s.w)


class Block:
    """a block: its label's id, its instructions, the last one what ends it"""
    def __init__(s, id, ins): s.id, s.ins = id, ins


class Fn:
    """a function: its OpFunction, its parameters, its blocks"""
    def __init__(s, head, params, blocks): s.head, s.params, s.blocks, s.id = head, params, blocks, head.id


def refs(kind, w, at, ref):
    """marks in ref which words of an operand of that kind, at w[at], are ids; where the next
    operand begins"""
    k = G.kinds[kind]; c = k["category"]
    if c == "Id": ref[at] = True; return at + 1
    if c == "Composite":
        for b in k["bases"]: at = refs(b, w, at, ref)
        return at
    if kind == "LiteralString":
        while w[at] >> 24: at += 1
        return at + 1
    if c == "Literal": return at + 1
    en, v = G.enums[kind], w[at]; at += 1
    for e in [en.get(v)] if c == "ValueEnum" else [en.get(1 << b) for b in range(32) if v >> b & 1]:
        for p in e.get("parameters", ()) if e else (): at = refs(p["kind"], w, at, ref)
    return at


class Module:
    """glob: what stands before the functions; fns: the functions"""
    def __init__(m, data):
        w = struct.unpack("<%dI" % (len(data) // 4), data)
        assert w[0] == 0x07230203
        m.version, m.bound, m.glob, m.fns, i = w[1], w[3], [], [], 5
        while i < len(w):
            g = G.ops[w[i] & 0xffff]; a = list(w[i + 1:i + (w[i] >> 16)]); i += w[i] >> 16
            m.take(g["opname"], g.get("operands", []), a)

    def take(m, op, ks, a):
        """the next instruction"""
        ty = a.pop(0) if ks and ks[0]["kind"] == "IdResultType" else 0; ks = ks[ty != 0:]
        id = a.pop(0) if ks and ks[0]["kind"] == "IdResult" else 0; ks = ks[id != 0:]
        ref, at = [False] * len(a), 0
        if op == "OpSpecConstantOp":
            at = 1
            ks = [k for k in G.ops[a[0]]["operands"] if k["kind"] not in ("IdResultType", "IdResult")]
        if op == "OpSwitch": ref = [k < 2 or k % 2 == 1 for k in range(len(a))]
        # (theirs: one or two words of a number)
        elif op not in ("OpConstant", "OpSpecConstant"):
            for k in ks:
                while at < len(a):
                    at = refs(k["kind"], a, at, ref)
                    if k.get("quantifier") != "*": break
        i = Ins(op, ty, id, a, ref)
        if op == "OpFunction": m.fns.append(Fn(i, [], []))
        elif op == "OpFunctionParameter": m.fns[-1].params.append(i)
        elif op == "OpLabel": m.fns[-1].blocks.append(Block(id, []))
        elif op not in ("OpName", "OpMemberName", "OpSource", "OpSourceExtension", "OpModuleProcessed",
                        "OpFunctionEnd"):
            (m.fns[-1].blocks[-1].ins if m.fns else m.glob).append(i)

    def new(m): m.bound += 1; return m.bound - 1

    def decorate(m, new):
        """new decorations: their place is in front of the types"""
        at = next(k for k, i in enumerate(m.glob) if i.op.startswith("OpType")); m.glob[at:at] = new

    def body(m):
        """each (function, block, instruction)"""
        for f in m.fns:
            for b in f.blocks:
                for i in b.ins: yield f, b, i

    def all(m):
        yield from m.glob
        for f in m.fns:
            yield f.head
            yield from f.params
            for b in f.blocks: yield from b.ins

    def defs(m): return {i.id: i for i in m.all() if i.id}

    def uses(m):
        """id -> the instructions that have it among their operands"""
        u = collections.defaultdict(list)
        for i in m.all():
            for x in i.ids(): u[x].append(i)
        return u

    def calls(m):
        """function's id -> its calls, each (function, block, instruction)"""
        c = collections.defaultdict(list)
        for f, b, i in m.body():
            if i.op == "OpFunctionCall": c[i.w[0]].append((f, b, i))
        return c

    def glob_id(m, op, type, w, ref):
        """the id of a type or a constant: an existing one's or a new one's"""
        for i in m.glob:
            if i.op == op and i.type == type and i.w == w: return i.id
        m.glob.append(Ins(op, type, m.new(), w, ref))
        return m.glob[-1].id

    def bytes(m):
        """the file's, the ids numbered in the order they come"""
        seq = list(m.glob)
        for f in m.fns:
            seq += [f.head] + f.params
            for b in f.blocks: seq += [Ins("OpLabel", 0, b.id)] + b.ins
            seq.append(Ins("OpFunctionEnd"))
        ids, w = {}, []
        n = lambda x: ids.setdefault(x, len(ids) + 1)
        for i in seq:
            w += [i.size() << 16 | G.num[i.op]] + [n(x) for x in (i.type, i.id) if x] + [n(x) if r else x
                                                            for x, r in zip(i.w, i.ref)]
        return struct.pack("<%dI" % (len(w) + 5), 0x07230203, m.version, 0, len(ids) + 1, 0, *w)


def run(tool, *args):
    r = subprocess.run([SDK + "/Bin/" + tool + ".exe", *args], capture_output=True, text=True)
    if r.returncode: sys.exit("shrink.py: %s\n%s" % (tool, r.stdout + r.stderr))


def through(m, *passes):
    """a module through spirv-opt"""
    open(TMP + ".a", "wb").write(m.bytes())
    run("spirv-opt", "--target-env=vulkan1.3", *passes, TMP + ".a", "-o", TMP + ".b")
    return Module(open(TMP + ".b", "rb").read())


# ── the passes ──────────────────────────────────────────────────────────────────────────────────
def by_value(m):
    """An argument that a function only takes in goes as a value: glslang gives each a variable of
    its own at every call, filled right before it. In the function the parameter becomes a variable
    that is filled at its start (which spirv-opt then does away with)."""
    for f in m.fns:
        u, d, calls = m.uses(), m.defs(), m.calls()[f.id]
        types = list(d[f.head.w[1]].w)                                   # (the result's, the parameters')

        def store(k, b, call):
            """the one store that fills the variable of a call's argument k, before it, where
            nothing else has to do with it"""
            v = d[call.w[1 + k]]
            if v.op != "OpVariable" or len(v.w) > 1 or len(u[v.id]) != 2: return None
            s = next(i for i in u[v.id] if i is not call)
            return s if s.op == "OpStore" and s.w[0] == v.id and s in b.ins[:b.ins.index(call)] else None
        for k, p in enumerate(f.params):
            if not calls or d[p.type].op != "OpTypePointer": continue
            ss = [store(k, b, c) for g, b, c in calls]
            if None in ss: continue
            v = Ins("OpVariable", p.type, p.id, [7], [False])             # (7: Function)
            p.id, p.type = m.new(), d[p.type].w[1]; types[1 + k] = p.type
            f.blocks[0].ins.insert(sum(i.op == "OpVariable" for i in f.blocks[0].ins), Ins("OpStore", 0, 0,
                                                            [v.id, p.id]))
            f.blocks[0].ins.insert(0, v)
            for (g, b, c), s in zip(calls, ss):
                g.blocks[0].ins.remove(d[c.w[1 + k]]); b.ins.remove(s); c.w[1 + k] = s.w[1]
        f.head.w[1] = m.glob_id("OpTypeFunction", 0, types, None)


def inline(m):
    """A function that is called once goes into its caller, and so does one that is no longer than a
    call of it. (Not one with a return before its end: that would take more words than the call.)"""
    main = {i.w[1] for i in m.glob if i.op == "OpEntryPoint"}

    def fits(f, c):
        """may f, called at c, go in its callers' places?"""
        last = f.blocks[-1]
        if not c or f.id in main or any(b.ins[-1].op not in ("OpBranch", "OpBranchConditional", "OpSwitch")
                                        for b in f.blocks[:-1]):
            return False
        if last.ins[-1].op not in ("OpReturn", "OpReturnValue"): return False
        if len(c) == 1: return len(f.blocks) == 1 or all(i.op != "OpLoopMerge" for i in c[0][1].ins)
        n = sum(i.size() for i in last.ins[:-1])                         # (kept: its calls, itself, its type)
        return len(f.blocks) == 1 and len(c) * n < len(c) * (4 + len(f.params)) + n + 13 + 3 * len(f.params)
    while True:
        calls = m.calls(); f = next((f for f in m.fns if fits(f, calls[f.id])), None)
        if not f: return
        for g, b, c in calls[f.id]:
            ids = {i.id: m.new() for h, _, i in m.body() if h is f and i.id}  # (a copy's: ids of its own)
            ids.update({x.id: m.new() for x in f.blocks})
            ids.update({p.id: a for p, a in zip(f.params, c.w[1:])})
            # (its first block becomes a part of the caller's)
            ids[f.blocks[0].id] = b.id
            own = lambda x: ids.get(x, x)
            body = [Block(own(x.id), [Ins(i.op, i.type, own(i.id), [own(y) if r else y for y, r in zip(i.w,
                                                            i.ref)], i.ref) for i in x.ins])
                                                            for x in f.blocks]
            m.decorate([Ins(i.op, 0, 0, [ids[i.w[0]]] + i.w[1:], i.ref) for i in m.glob
                        if i.op == "OpDecorate" and i.w[0] in ids])
            for x in body:
                # (no first values: a loop would fill them but once)
                assert all(len(i.w) == 1 for i in x.ins if i.op == "OpVariable")
                g.blocks[0].ins[:0] = [i for i in x.ins if i.op == "OpVariable"]
                x.ins = [i for i in x.ins if i.op != "OpVariable"]
            k = b.ins.index(c); ret = body[-1].ins.pop(); rest = b.ins[k + 1:]
            b.ins = b.ins[:k] + body[0].ins; g.blocks[g.blocks.index(b) + 1:g.blocks.index(b) + 1] = body[1:]
            (b if len(body) == 1 else body[-1]).ins += rest
            if ret.op == "OpReturnValue": replace([g], {c.id: ret.w[0]})
            # (who came from b comes from the function's last block)
            for x in g.blocks:
                for i in x.ins:
                    if i.op == "OpPhi" and x not in body:
                        i.w[1::2] = [body[-1].id if y == b.id else y for y in i.w[1::2]]
        gone = {f.id} | {i.id for x in f.blocks for i in x.ins}
        m.fns.remove(f); m.glob = [i for i in m.glob if i.op != "OpDecorate" or i.w[0] not in gone]


def replace(fns, sub):
    """in those functions, every use of an id that sub has becomes one of sub[it]"""
    def end(x):
        while x in sub: x = sub[x]
        return x
    for f in fns:
        for b in f.blocks:
            for i in b.ins: i.w = [end(x) if r else x for x, r in zip(i.w, i.ref)]


# The instructions whose integer operands may be of either sign whatever their result's type (each
# does what its own name
# says to the bits), and of these the ones whose result may be of either too
FREE = {"OpIAdd", "OpISub", "OpIMul", "OpBitwiseAnd", "OpBitwiseOr", "OpBitwiseXor", "OpNot", "OpSNegate",
        "OpShiftLeftLogical",
        "OpShiftRightLogical", "OpShiftRightArithmetic"}
OPPOSITE = {"OpIEqual": "OpINotEqual", "OpULessThan": "OpUGreaterThanEqual",
            "OpSLessThan": "OpSGreaterThanEqual",
            "OpUGreaterThan": "OpULessThanEqual", "OpSGreaterThan": "OpSLessThanEqual"}
OPPOSITE.update({v: k for k, v in OPPOSITE.items()})
EITHER = FREE | set(OPPOSITE) | {"OpConvertSToF", "OpConvertUToF", "OpUConvert", "OpSConvert", "OpSDiv",
                                 "OpBitcast"}
EITHER_EXT = {"SMin", "SMax", "UMin", "UMax", "SClamp", "UClamp", "SAbs", "SSign", "FindILsb", "FindSMsb",
              "FindUMsb"}


def either(i, k):
    """may operand word k of an instruction be an integer of either sign?"""
    if i.op == "OpExtInst": return k > 1 and G.ext[i.w[1]] in EITHER_EXT
    return i.op in EITHER or k > 0 and i.op in ("OpAccessChain", "OpBitFieldUExtract",
                                                "OpBitFieldSExtract") or k == 0 and i.op == "OpSwitch"


def integer(d, t):
    """(bits, how many) of an integer type or a vector of them, else None"""
    n = 1
    if d[t].op == "OpTypeVector": t, n = d[t].w
    return (d[t].w[0], n) if d[t].op == "OpTypeInt" else None


def casts(m):
    """The casts between int and uint that nobody needs go."""
    d = m.defs()
    sub = {i.id: i.w[0] for f, b, i in m.body() if i.op == "OpBitcast" and integer(d, i.type) and integer(d,
                                                            i.type) == integer(d, d[i.w[0]].type)}
    for f, b, i in m.body():
        for k, r in enumerate(i.ref):
            while r and i.w[k] in sub and either(i, k): i.w[k] = sub[i.w[k]]
    # ... and where a value is only used cast, it is of that type
    u = m.uses()
    for f, b, i in m.body():
        if i.op in FREE:
            want = {x.type if x.id in sub else 0 for x in u[i.id] if x.id in sub or not all(either(x, k)
                                                            for k, y in enumerate(x.w) if x.ref[k]
                                                            and y == i.id)}
            if len(want) == 1 and 0 not in want: i.type = want.pop()
    replace(m.fns, {i.id: i.w[0] for f, b, i in m.body() if i.op == "OpBitcast" and d[i.w[0]].type == i.type})


def fields(m):
    """(x >> c) & (2^n - 1): one instruction cuts a field out"""
    d, u = m.defs(), m.uses()
    U = m.glob_id("OpTypeInt", 0, [32, 0], [False] * 2)
    num = lambda x: d[x].w[0] if d[x].op == "OpConstant" and len(d[x].w) == 1 else -1
    for f, b, i in m.body():
        if i.op != "OpBitwiseAnd" or i.type != U: continue
        for x, c in (i.w, i.w[::-1]):
            s, v = d[x], num(c)
            if v < 1 or v & v + 1 or s.op != "OpShiftRightLogical" or len(u[x]) != 1 or d[s.w[0]].type != U:
                continue
            if 0 <= num(s.w[1]) < 32 - v.bit_length():
                i.op, i.ref = "OpBitFieldUExtract", [True] * 3
                i.w = [s.w[0], s.w[1], m.glob_id("OpConstant", U, [v.bit_length()], [False])]
                break


# what may be done though nobody asked: no memory, nothing that can go wrong
PURE = FREE | set(OPPOSITE) | {"OpLogicalAnd", "OpLogicalOr", "OpLogicalNot", "OpLogicalEqual",
                               "OpLogicalNotEqual", "OpBitcast", "OpSelect",
        "OpBitFieldUExtract", "OpCompositeExtract", "OpCompositeConstruct", "OpFOrdEqual",
        "OpFUnordNotEqual", "OpFOrdLessThan",
        "OpFOrdGreaterThan", "OpFOrdLessThanEqual", "OpFOrdGreaterThanEqual", "OpFAdd", "OpFSub",
        "OpFMul", "OpFNegate", "OpVectorTimesScalar",
        "OpVectorShuffle", "OpCompositeInsert", "OpSConvert", "OpUConvert", "OpConvertSToF",
        "OpConvertUToF", "OpConvertFToS", "OpConvertFToU",
        "OpBitFieldSExtract", "OpBitFieldInsert", "OpDot", "OpAny", "OpAll", "OpIsNan", "OpIsInf"}
PURE_EXT = {"FAbs", "SAbs", "FSign", "SSign", "Floor", "Ceil", "Trunc", "Fract", "RoundEven", "FMin", "UMin",
            "SMin", "FMax", "UMax", "SMax", "FClamp",
            "UClamp", "SClamp", "FMix", "Step", "Fma", "FindILsb", "FindSMsb", "FindUMsb",
            "PackHalf2x16", "UnpackHalf2x16", "PackUnorm4x8", "UnpackUnorm4x8"}


def eager(m, most=6):
    """a && b, a || b, c ? a : b and other ways to a value past a branch, where what is done on the
    way is a few simple instructions: those are done always, without a branch, and the value is
    selected (what a graphics card does anyway)"""
    d = m.defs()
    true, false = [next((i.id for i in m.glob if i.op == "OpConstant" + x), 0) for x in ("True", "False")]
    pure = lambda i: i.op in PURE or i.op == "OpExtInst" and G.ext[i.w[1]] in PURE_EXT

    def one(f):
        """the first such place in f"""
        by = {b.id: b for b in f.blocks}
        into = collections.Counter(x for b in f.blocks for k, x in enumerate(b.ins[-1].w) if b.ins[-1].ref[k]
                                   and x in by)
        for b in f.blocks:
            if len(b.ins) < 2 or b.ins[-2].op != "OpSelectionMerge" or b.ins[-1].op != "OpBranchConditional":
                continue
            end = b.ins[-2].w[0]; c, yes, no = b.ins[-1].w[:3]; e = by[end]
            sides = [by[x] for x in (yes, no) if x != end]
            phis = [i for i in e.ins if i.op == "OpPhi"]; do = [i for s in sides for i in s.ins[:-1]]
            if yes == no or into[end] != 2 or any(into[s.id] != 1 or s.ins[-1].op != "OpBranch"
                                                  or s.ins[-1].w != [end] for s in sides):
                continue
            if not 1 <= len(phis) <= 2 or len(do) > most or not all(map(pure, do)): continue
            if any(d[p.type].op not in ("OpTypeBool", "OpTypeInt", "OpTypeFloat", "OpTypeVector")
                   for p in phis):
                continue
            for p in phis:
                v = dict(zip(p.w[1::2], p.w[::2])); x, y = [v[b.id if s == end else s] for s in (yes, no)]
                if d[p.type].op == "OpTypeBool" and y in (c, false): p.op, p.w = "OpLogicalAnd", [c, x]
                elif d[p.type].op == "OpTypeBool" and x in (c, true): p.op, p.w = "OpLogicalOr", [c, y]
                else: p.op, p.w = "OpSelect", [c, x, y]
                p.ref = [True] * len(p.w)
            b.ins[-2:] = do + e.ins                                      # (the end becomes a part of b)
            for s in sides + [e]: f.blocks.remove(s)
            for x in f.blocks:
                for i in x.ins:
                    if i.op == "OpPhi": i.w[1::2] = [b.id if y == end else y for y in i.w[1::2]]
            return True
    for f in m.fns:
        while one(f): pass


def direct(m):
    """A side of an if that has nothing in it, but is there for the value that comes from it: the
    branch goes past it."""
    for f in m.fns:
        by = {b.id: b for b in f.blocks}
        into = collections.Counter(x for b in f.blocks for k, x in enumerate(b.ins[-1].w) if b.ins[-1].ref[k]
                                   and x in by)
        for b in list(f.blocks):
            if len(b.ins) < 2 or b.ins[-2].op != "OpSelectionMerge" or b.ins[-1].op != "OpBranchConditional":
                continue
            end, w = b.ins[-2].w[0], b.ins[-1].w
            for k in (1, 2):
                s = by[w[k]]
                if end in w[1:3] or len(s.ins) != 1 or s.ins[0].op != "OpBranch" or s.ins[0].w != [end] or into[s.id] != 1:
                    continue
                w[k] = end; f.blocks.remove(s)
                for i in by[end].ins:
                    if i.op == "OpPhi": i.w[1::2] = [b.id if y == s.id else y for y in i.w[1::2]]


def nots(m):
    """a condition's opposite: the opposite compare, a branch's ways or a selection's values
    swapped"""
    d, u = m.defs(), m.uses()
    for f, b, i in m.body():
        s = d.get(i.w[0]) if i.w and i.ref[0] else None
        if s is None: continue
        if i.op == "OpLogicalNot" and s.op in OPPOSITE and len(u[s.id]) == 1:
            i.op, i.w, i.ref = OPPOSITE[s.op], list(s.w), list(s.ref)
        elif i.op in ("OpBranchConditional", "OpSelect") and s.op == "OpLogicalNot":
            i.w = [s.w[0], i.w[2], i.w[1]]
            i.ref = [True] * 3


def vectors(m):
    """a vector put together from another one's parts: that one with what differs put in, or a
    shuffle of one or two"""
    d, u = m.defs(), m.uses()
    wide = lambda x: d[d[x].type].w[1]
    for f in m.fns:
        for b in f.blocks:
            for i in list(b.ins):
                if i.op != "OpCompositeConstruct" or d[i.type].op != "OpTypeVector" or len(i.w) != d[i.type].w[1]:
                    continue
                # each part: (the vector it is of, its place there, for this alone)
                n = len(i.w); src = []
                for x in i.w:
                    e = d[x]
                    part = e.op == "OpCompositeExtract" and len(e.w) == 2 and d[d[e.w[0]].type].op == "OpTypeVector"
                    src.append((e.w[0], e.w[1], len(u[x]) == 1) if part else (0, 0, False))
                now = 3 + n + sum(5 for s in src if s[2]); ways = []
                for v in sorted({s[0] for s in src if s[0]}):
                    rest = [k for k, s in enumerate(src) if s[:2] != (v, k)]
                    if d[v].type == i.type and len(rest) < n:
                        ways.append((6 * len(rest) + sum(5 for k in rest if src[k][2]), v, rest))
                vs = list(dict.fromkeys(s[0] for s in src))
                if 0 not in vs and len(vs) < 3: ways.append((5 + n, 0, vs))
                if not ways or min(ways)[0] >= now: continue
                cost, v, w = min(ways)
                if not v:
                    lane = lambda s: s[1] + (0 if s[0] == w[0] else wide(w[0]))
                    i.op, i.w, i.ref = "OpVectorShuffle", [w[0], w[-1]] + [lane(s)
                                                            for s in src], [True] * 2 + [False] * n
                elif not w: replace([f], {i.id: v}); b.ins.remove(i)
                else:
                    new = []
                    for k in w:
                        new.append(Ins("OpCompositeInsert", i.type, i.id if k == w[-1] else m.new(), [i.w[k],
                                                            v, k], [True, True, False]))
                        v = new[-1].id
                    at = b.ins.index(i); b.ins[at:at + 1] = new


# what an expression that becomes a function may have in it; what writes memory or orders its
# writes; and the
# instructions whose two operands may change places
MOVES = PURE | {"OpLoad", "OpAccessChain", "OpExtInst", "OpFunctionCall", "OpVectorTimesMatrix",
                "OpMatrixTimesVector",
         "OpVectorExtractDynamic", "OpFDiv", "OpUDiv", "OpSDiv", "OpUMod", "OpFConvert",
         "OpBitCount", "OpUMulExtended", "OpArrayLength"}
WRITES = {"OpStore", "OpCopyMemory", "OpImageWrite", "OpControlBarrier", "OpMemoryBarrier", "OpKill",
          "OpTerminateInvocation",
          "OpBeginInvocationInterlockEXT", "OpEndInvocationInterlockEXT", "OpEmitVertex",
          "OpEndPrimitive"}
SWAP = {"OpIAdd", "OpIMul", "OpBitwiseAnd", "OpBitwiseOr", "OpBitwiseXor", "OpIEqual", "OpINotEqual",
        "OpFAdd", "OpFMul", "OpLogicalAnd", "OpLogicalOr"}


def outline(m, most=8, ways=200):
    """An expression that stands in several places becomes a function of what differs between them,
    where that is shorter: most of a shader's reads from a buffer and its tests of flags are such.
    (Up to `most` instructions with one result; `ways`: how many such trees are looked at from each
    result. More of either finds nothing more.) Does the best ones that don't overlap; true if there
    were any."""
    d, u, glob = m.defs(), m.uses(), {i.id for i in m.glob if i.id} | {f.id for f in m.fns}
    # (an instruction's decorations go with it)
    marked = collections.defaultdict(list)
    for i in m.glob:
        if i.op == "OpDecorate": marked[i.w[0]].append(tuple(i.w[1:]))
    writes = {}                                                          # the functions that write
    while True:
        new = {f.id for f in m.fns if any(i.op in WRITES or i.op.startswith("OpAtomic")
                                          or i.op == "OpFunctionCall" and i.w[0] in writes for b in f.blocks
                                          for i in b.ins)}
        if len(new) == len(writes): break
        writes = new
    pointer = lambda x: d[x].type and d[d[x].type].op == "OpTypePointer"

    def members(i):
        """the operands of an OpAccessChain that say which member of a structure: they must be
        constants"""
        t, out = d[d[d[i.w[0]].type].w[1]], set()
        for k, x in enumerate(i.w[1:], 1):
            if t.op == "OpTypeStruct": out.add(k); t = d[t.w[d[x].w[0]]]
            else: t = d[t.w[0]]
        return out
    # shape -> [(its instructions, what goes in, the block)]
    places = collections.defaultdict(list)
    for f in m.fns:
        for b in f.blocks:
            # id -> how many writes stand before it in this block
            here, n = {}, 0
            for i in b.ins:
                if i.op in WRITES or i.op.startswith("OpAtomic") or i.op == "OpFunctionCall" and i.w[0] in writes:
                    n += 1
                elif i.op in MOVES: here[i.id] = n

            def more(have, x):
                """the operands of x that nothing but the expression uses"""
                return [y for y in dict.fromkeys(d[x].ids()) if y in here and here[y] == here[have[0]]
                        and all(z.id in have for z in u[y])]

            def grow(have, front):
                if len(all_) < ways:
                    all_.append(have)
                    for k, x in enumerate(front):
                        if len(have) < most: grow(have + [x], front[k + 1:] + more(have + [x], x))

            def shape(have, free):
                """the expression's text, constants too left open or not; what goes in"""
                args, seen = [], {}

                def text(x):
                    if x in seen: return seen[x]
                    seen[x] = len(seen); i = d[x]
                    if i.op in SWAP: i.w.sort(key=lambda y: (y in glob, y not in have, d[y].op, d[y].type))
                    r = [i.op, i.type, tuple(marked[x])]
                    fixed = members(i) if i.op == "OpAccessChain" else ()
                    for k, (y, ref) in enumerate(zip(i.w, i.ref)):
                        if ref and y in have: r.append(text(y))
                        elif not ref or y in glob and not (free and d[y].op == "OpConstant"
                                                           and k not in fixed):
                            r.append((ref, y))
                        else:
                            if y not in args: args.append(y)
                            r.append(("in", d[y].type, args.index(y)))
                    return tuple(r)
                return text(have[0]), args
            for i in b.ins:
                if i.id not in here or pointer(i.id): continue
                all_ = []; grow([i.id], more([i.id], i.id))
                for have in all_:
                    size = sum(d[x].size() for x in have)
                    for free in (0, 1):
                        t, args = shape(have, free)
                        if size > 4 + len(args) and not any(pointer(x) for x in args):
                            places[t].append((have, args, b))

    def worth(l):
        """words saved by a function for these places; which of what goes in is the same constant in
        all of them"""
        have, args, b = l[0]
        same = [k for k, x in enumerate(args) if x in glob and all(p[1][k] == x for p in l)]
        n, s = len(args) - len(same), sum(d[x].size() for x in have)
        return len(l) * (s - 4 - n) - (s + 14 + 4 * n), same
    heap = [(-worth(l)[0], k, l) for k, l in enumerate(places.values()) if len(l) > 1 and worth(l)[0] > 0]
    heapq.heapify(heap)
    gone, some = set(), False
    while heap:
        w, k, l = heapq.heappop(heap); left, own = [], set()
        for p in l:
            if gone.isdisjoint(p[0]) and own.isdisjoint(p[0]): left.append(p); own.update(p[0])
        if len(left) < 2 or worth(left)[0] <= 0: continue
        if heap and -worth(left)[0] > heap[0][0]: heapq.heappush(heap, (-worth(left)[0], k, left)); continue
        same = worth(left)[1]; have, args, b = left[0]; gone |= own; some = True
        open_ = [x for k, x in enumerate(args) if k not in same]
        ids = {x: m.new() for x in have + open_}; t = d[have[0]].type
        body = [Ins(i.op, i.type, ids[i.id], [ids.get(x, x) if r else x for x, r in zip(i.w, i.ref)], i.ref)
                for i in b.ins if i.id in have]
        m.decorate([Ins("OpDecorate", 0, 0, (ids[x],) + w, i.ref) for x in have for w in marked[x]
                    for i in m.glob if i.op == "OpDecorate" and i.w == [x, *w]])
        f = Fn(Ins("OpFunction", t, m.new(), [0, m.glob_id("OpTypeFunction", 0, [t] + [d[x].type
                                                            for x in open_], None)], [False, True]),
               [Ins("OpFunctionParameter", d[x].type, ids[x]) for x in open_], [Block(m.new(), body
                                                            + [Ins("OpReturnValue", 0, 0, [ids[have[0]]])])])
        for h, a, b in left:
            r = d[h[0]]
            r.op, r.w = "OpFunctionCall", [f.id] + [x for k, x in enumerate(a) if k not in same]
            r.ref = [True] * len(r.w)
            b.ins = [i for i in b.ins if i is r or i.id not in h or not i.id]
        m.fns.append(f)
    m.glob = [i for i in m.glob if i.op != "OpDecorate" or i.w[0] not in gone]
    return some


def shrink(m):
    by_value(m); inline(m)
    m = through(m, *OPT)
    for p in (casts, fields, eager, nots, vectors): p(m); m = through(m, *TIDY)
    direct(m)
    while outline(m): pass
    # (Inline: please put it in its callers' places)
    for f in m.fns: f.head.w[0] |= 1
    return m


if __name__ == "__main__":
    G = Grammar()
    fd, TMP = tempfile.mkstemp(".spv"); os.close(fd)
    try:
        run("glslc", "-O0", "--target-env=vulkan1.3", *sys.argv[3:], sys.argv[1], "-o", TMP)
        out = shrink(Module(open(TMP, "rb").read())).bytes()
        open(TMP, "wb").write(out)
        run("spirv-val", "--target-env", "vulkan1.3", TMP)
        open(sys.argv[2], "wb").write(out)
    finally:
        for x in ("", ".a", ".b"):
            if os.path.exists(TMP + x): os.remove(TMP + x)
