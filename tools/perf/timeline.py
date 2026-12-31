# tools/perf/timeline.py FILE [START END]: what the pipe's timeline (b2r -L FILE, gfx/pstat.asm)
# says about frames, within START..END seconds of the run (the emulator's pstat_init; default all).
# tools/perf/run.sh passes the load's steady window, from its stamps.
#
#   - each display ID (a GL window: the IMP entry whose BUFFER bit a swap flips): its swaps and
#     their rate, and the spread of the gaps between them
#   - the queue: how long a swap's FIFO store waited between the CPU side queueing it and the pipe
#     running it.  The CPU side logs every 1024th store's ring index with its time; the swap's
#     store is placed between the two around it.  Only with -H (without the thread a store runs
#     when it is made, and there are no checkpoints)
#   - swap to present: from the swap to the end of the present made that showed it (gfx/vk.asm
#     win_show: vkQueuePresentKHR took it)
#   - presents asked for and made a second, and the guest frames presented: the swaps whose frame
#     a present made carried.  A present carries the latest frame, so a swap overtaken before one
#     was made never reached the window (with one GL window swapping; with several, a present
#     that carries another window's later swap shows this one's frame too, uncounted).  A frame
#     presented is on the screen only if no later present replaced it first, which a mailbox
#     swapchain can do before a refresh
#   - the retraces' rate (the guest's 60 Hz)
#
# The file (gfx/pstat.asm's header has it too): a 64-byte header, "PSTL", u32 version, u32 CPU-side
# events, u32 pipe events, u32 and u32 dropped, u64 TSC ticks per second, u64 the TSC at the start;
# then 16-byte events: u64 TSC, u32 value, u16 aux, u8 kind, u8 0.  Kinds: 1 a FIFO store queued
# (value = its ring index), 2 a retrace, 3 a guest swap (value = the ring index the pipe was
# running, aux = the display ID), 4 a present asked for (value = the guest swaps so far), 5 a
# present made (value = the guest swaps its display shows).  Version 1 files, until 2026-12-13,
# have no kind 5, and without the Vulkan thread (--vk-inline; before 2026-11-29, no -2) their
# kind 4 is a present made: swap to present then uses kind 4.
import struct, sys, bisect

def pct(v, p):
    if not v:
        return float('nan')
    v = sorted(v)
    return v[min(len(v) - 1, int(p / 100.0 * len(v)))]

def main():
    f = sys.argv[1]
    t_lo = float(sys.argv[2]) if len(sys.argv) > 2 else -1e18
    t_hi = float(sys.argv[3]) if len(sys.argv) > 3 else 1e18
    d = open(f, 'rb').read()
    magic, ver, ncpu, npipe, dcpu, dpipe, hz, tsc0 = struct.unpack_from('<4sIIIIIQQ', d, 0)
    if magic != b'PSTL':
        sys.exit('%s: not a pstat timeline' % f)
    ev = [struct.unpack_from('<QIHBB', d, 64 + 16 * i) for i in range(ncpu + npipe)]
    sec = lambda tsc: (tsc - tsc0) / float(hz)
    cpu, pipe = ev[:ncpu], ev[ncpu:]
    print('%s: %d CPU-side events, %d pipe events (dropped %d, %d); TSC %.1f MHz'
          % (f, ncpu, npipe, dcpu, dpipe, hz / 1e6))
    cps = [(e[1], sec(e[0])) for e in cpu if e[3] == 1]          # (ring index, time)
    rets = [sec(e[0]) for e in cpu if e[3] == 2]
    swaps = sorted((sec(e[0]), e[1], e[2]) for e in pipe if e[3] == 3)  # (time, ring index,
                                                                         #  display ID)
    asked = sorted((sec(e[0]), e[1]) for e in pipe if e[3] == 4)  # (time, swaps so far)
    made = sorted((sec(e[0]), e[1]) for e in pipe if e[3] == 5)   # (time, swaps shown)
    pres = made if ver >= 2 else asked                             # (each kind has one writer,
                                                                   # so sorting keeps its order)
    span = (max(t_lo, 0.0), t_hi) if t_hi < 1e17 else None
    if span is None and swaps:
        span = (swaps[0][0], swaps[-1][0])
    # The events counted are those in the span the rates divide by: without START END, the swaps'
    # span.  (Until 2026-12-13 that case counted every event in the file against it, so the
    # retraces before the first swap came out at 317 a second when they ran at 240.)
    inwin = (lambda t: span[0] <= t <= span[1]) if span else (lambda t: True)
    secs = span[1] - span[0] if span else 0.0
    print('  window %.1f-%.1f s (%.1f s)' % (span[0], span[1], secs) if span else '  no window')

    # each display ID
    by = {}
    for t, idx, did in swaps:
        if inwin(t):
            by.setdefault(did, []).append(t)
    for did in sorted(by):
        ts = by[did]
        gaps = [1000.0 * (b - a) for a, b in zip(ts, ts[1:])]
        print('  display ID %2d: %6d swaps, %6.1f per s; gaps ms median %.1f, p90 %.1f, p99 %.1f, max %.1f'
              % (did, len(ts), len(ts) / secs if secs else 0, pct(gaps, 50), pct(gaps, 90), pct(gaps, 99),
                 max(gaps) if gaps else float('nan')))
    n = sum(len(v) for v in by.values())
    print('  all: %d swaps, %.1f per s' % (n, n / secs if secs else 0))
    first = {}                                                    # (the whole run, not the window)
    for t, idx, did in swaps:
        first.setdefault(did, t)
    if first:
        print('  first swap of each display ID, s from the start: '
              + ', '.join('%d at %.2f' % (k, first[k]) for k in sorted(first, key=first.get)))

    # the queue: the swap's store, queued (between checkpoints) to run
    if cps:
        ci = [c[0] for c in cps]
        q = []
        for t, idx, did in swaps:
            if not inwin(t):
                continue
            k = bisect.bisect_right(ci, idx) - 1
            if k < 0 or k + 1 >= len(cps):
                continue
            (i0, t0), (i1, t1) = cps[k], cps[k + 1]
            tq = t0 + (t1 - t0) * (idx - i0) / float(i1 - i0) if i1 > i0 else t0
            q.append(max(0.0, 1000.0 * (t - tq)))              # (see below)
        # The store's queueing time is interpolated between checkpoints 1024 stores apart, which
        # assumes the CPU side queued them at an even rate.  When the ring is nearly empty that is
        # off by up to the time of 1024 stores either way, and can put the queueing after the run:
        # such swaps count as 0.
        print('  queue (CPU side queued the swap\'s store -> the pipe ran it), ms: median %.2f, p90 %.2f, p99 %.2f, max %.2f (%d swaps; %d at 0)'
              % (pct(q, 50), pct(q, 90), pct(q, 99), max(q) if q else float('nan'), len(q), sum(1 for x in q if x == 0.0)))
    else:
        print('  queue: no checkpoints (no -H)')

    # swap to present
    pt = [p[0] for p in pres]
    pv = [p[1] for p in pres]
    sp = []
    k = 0
    for i, (t, idx, did) in enumerate(swaps):
        n_after = i + 1                                           # this swap's number (1-based)
        j = bisect.bisect_left(pv, n_after)
        if j < len(pres) and inwin(t):
            sp.append(1000.0 * (pt[j] - t))
    print('  swap -> its present%s, ms: median %.2f, p90 %.2f, p99 %.2f, max %.2f (%d swaps)'
          % (' made' if ver >= 2 else '', pct(sp, 50), pct(sp, 90), pct(sp, 99), max(sp) if sp else float('nan'), len(sp)))
    rate = lambda v: sum(1 for t in v if inwin(t)) / secs if secs else 0
    nret = rate(rets)
    if ver >= 2:
        print('  presents asked for %.1f per s, made %.1f per s; retraces %.1f per s'
              % (rate([p[0] for p in asked]), rate([p[0] for p in made]), nret))
        shown = set(p[1] for p in made)                         # (the whole run's: a swap near
        nsw = nshown = 0                                        # the end has its present after)
        for i, (t, idx, did) in enumerate(swaps):
            if inwin(t):
                nsw += 1
                nshown += (i + 1) in shown
        print('  guest frames presented: %d of %d swaps (%.1f%%) had their frame in a present made'
              % (nshown, nsw, 100.0 * nshown / nsw if nsw else 0.0))
    else:
        print('  presents %.1f per s, retraces %.1f per s' % (rate(pt), nret))

main()
