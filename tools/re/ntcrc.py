# ntcrc.py TRACE [LOG]: newtoy's CRC pass as a live run's MPG trace carries it, for a run with
# venice HLE (--hle -g): the HLE's own stores (kind 6, all four byte lanes: head 0x6F0000RR).
#
# newtoy -c (SGI's newtoy_crc: build/re/hle/live/nt11.txt) saves each test with 1,025 PIO reads of
# one 1,281-pixel row (rdata: 0x63 = 0x7ff, 0x65 = 0, 0x60 = 0, then the row's words), then reads
# its window again, 1280 x 1024, through the kernel's DMA read in pieces (p.hi 11's buffer: 0x63 =
# the count, 519,680, 519,680 and 271,360 words, 0x65 = 0, then the words), and folds those words
# into its CRC as compute_crc does (the 6.2 diags' newtoy, 0x408c18, read in IDA 2026-12-02: crc =
# 0, then for each word crc = rotl(crc ^ (word & 0x7fffffff), 1)).  It prints "NAME CRC FAILED:
# got(CRC) expected(X)", X the number it reads for the test from the gold directory, or "NAME CRC
# PASSED".
#
# For each test (the DMA reads after a save, until the next save) this prints the words each read
# carried, whether they are the save's pixels where both cover the window (rows 0-1023, the bottom
# first; columns 0-1279), and their CRC; with LOG (the run's console, as drive.py writes it),
# newtoy's CRC lines beside them, in order.  docs/re-hle.md "Reads by DMA".
#
# The same ODMA set-up (0x63 the count, 0x65 = 0, 0x60 the words) carries other answers, which
# this skips: the PICKFEED message h_feed sends the kernel after each DMA read (p.hi 12: 2 words
# into 1,021), p.hi 15's buffer (157 words into 16,384 in nt11), X's reads.  So a save row here
# is an rdata answer of exactly 1,281 words, and a DMA read one of whole 1280-pixel rows that
# fills its count.  venice JIT's traces carry the GEs' pixels through the packer (0x20-0x31)
# instead, which this doesn't read.
import sys, re, array

W = 1280                                    # the CRC read's width (newtoy's window less column 1280)
SAVE_W, SAVE_ROWS = 1281, 1025              # SaveImage's rows: 1,281 x 1,025

def head(reg): return (6 << 28) | (0xF << 24) | reg
H60, H63, H65 = head(0x60), head(0x63), head(0x65)

def events(path):
    """The trace's reads, in order: ('pio', row words) and ('dma', count, words)."""
    d = open(path, 'rb').read()
    arr = array.array('I'); arr.frombytes(d[:len(d) // 8 * 8]); del d
    heads, vals = arr[0::2], arr[1::2]; del arr
    n = len(heads)

    def next_ge(i):                         # the next GE-side store at or after i
        while i < n and heads[i] >> 28 != 6: i += 1
        return i

    def run60(i):                           # the 0x60 words from i on, to the next other GE store
        out = array.array('I')
        while i < n:
            h = heads[i]
            if h == H60: out.append(vals[i])
            elif h >> 28 == 6: break
            i += 1
        return out, i

    out = []; i = 0
    while True:
        try: i = heads.index(H63, i)
        except ValueError: break
        count = vals[i] & 0x7fffff
        j = next_ge(i + 1)
        if j >= n or heads[j] != H65 or count < 2: i += 1; continue   # no read (the flag, h_feed)
        if count in (0x7ff, 0x800):                                    # rdata: word 0 cleared first
            k = next_ge(j + 1)
            if k >= n or heads[k] != H60 or vals[k] != 0: i += 1; continue
            w, i = run60(k + 1)
            if len(w) == SAVE_W: out.append(('pio', w))                # a SaveImage row
        else:                                                          # a buffer: p.hi 11's, ...
            w, i = run60(j + 1)
            if len(w) == count and count % W == 0: out.append(('dma', count, w))
    return out

def newtoy_crc(words, crc=0):
    for w in words:
        crc ^= w & 0x7fffffff
        crc = ((crc << 1) | (crc >> 31)) & 0xffffffff
    return crc

def main():
    if len(sys.argv) < 2:
        sys.exit('usage: ntcrc.py TRACE [LOG]  (a venice HLE run\'s MPG trace; LOG: its console)')
    lines = []
    if len(sys.argv) > 2:
        for t in open(sys.argv[2], encoding='latin-1'):
            m = re.search(r'(\S+) CRC (?:FAILED: got\(([0-9a-fA-F]+)\) expected\(([0-9a-fA-F]+)\)|PASSED)', t)
            if m: lines.append(m.groups())
    ev = events(sys.argv[1])
    tests = []; rows = []; dmas = None
    for e in ev:
        if e[0] == 'pio':
            if dmas: tests.append((rows[-SAVE_ROWS:], dmas)); rows = []; dmas = None
            rows.append(e[1])
        else:
            if dmas is None: dmas = []
            dmas.append(e[1:])
    if dmas: tests.append((rows[-SAVE_ROWS:], dmas))
    same_px = same_crc = 0
    for t, (save, reads) in enumerate(tests):
        words = array.array('I')
        for c, w in reads: words.extend(w)
        full = all(len(w) == c for c, w in reads)
        h = min(len(words) // W, len(save))
        bad = 0; first = None
        for r in range(h):
            a = words[r * W:(r + 1) * W]; b = save[r][:W]
            if a != b:
                for x in range(min(len(a), len(b))):
                    if a[x] != b[x]:
                        bad += 1
                        if first is None: first = (x, r, a[x], b[x])
        crc = newtoy_crc(words)
        same_px += bad == 0 and h > 0
        msg = 'test %d' % (t + 1)
        if t < len(lines): msg += ' ' + lines[t][0]
        msg += ': DMA reads %s words%s; the save\'s %d rows: %s pixels compared, %s differ' % (
            ' + '.join('{:,}'.format(len(w)) for c, w in reads),
            ' (the counts)' if full else ' (counts %s)' % ' + '.join('{:,}'.format(c) for c, w in reads),
            len(save), '{:,}'.format(h * W), '{:,}'.format(bad))
        if first: msg += ' (first at x %d, row %d: DMA %08x, save %08x)' % first
        msg += '; CRC %08x' % crc
        if t < len(lines):
            name, got, exp = lines[t]
            if got is None: msg += ', newtoy: PASSED'
            else:
                msg += ', newtoy got(%s) expected(%s): %s' % (got, exp, 'the same' if int(got, 16) == crc else 'DIFFERENT')
                same_crc += int(got, 16) == crc
        print(msg)
    s = '%d tests: the DMA words the save\'s pixels in %d' % (len(tests), same_px)
    if lines: s += ', newtoy\'s printed CRC this CRC in %d of %d CRC lines' % (same_crc, len(lines))
    print(s)

main()
