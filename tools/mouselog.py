#!/usr/bin/env python3
"""
mouselog.py - read a b2r --mouse-log timeline (sys/mouse.asm "the timeline") and account for the
mouse frame by frame: what went in, what reached IRIX's pointer, when the guest moved its own
pointer (SGIQuake's warps to the screen's centre), and the guest's frames (its swaps).

    python tools/mouselog.py FILE [--csv OUT] [--centre X,Y] [--rows N]

The file: a 64-byte header ("MLOG", version 1, the record count, the TSC and the QPC when the option
was read and at exit, the QPC's rate), then 32-byte records: the TSC, kind, a, b, c, d (32 bits each):
  1  the mouse's raw motion taken in a poll: dx, dy, the guest's cursor hidden
  2  a block of relative motion: x counts, y counts, x pixels, y pixels
  3  IRIX's pointer when it changed: x | y << 16, relative mode
  4  a button change sent in relative mode: the buttons
  5  the guest's swaps when they changed: the count (gfx/raster.asm g_swaps, the pipe's)
  6  a move of ours outside relative mode: its target x, y
All of it is sampled at the emulator's polls of the mouse (every 0.7-2 ms), so two things that
happen between polls are seen together.

What it works out, for the stretches in relative mode (the guest's cursor hidden):
  - the pointer's changes, each either our blocks landing or a move of the guest's (SGIQuake's warp
    to the centre, made by the X server when it gets to Quake's request);
  - each frame (from one swap to the next): the raw motion that came in, what landed, the pointer's
    offset from the centre at the frame's start (what SGIQuake can read then: it reads its X events
    at a frame's start, GUESS that the pipe's swap is close enough to that), and the first warp after
    the frame's start: how long the X server took to make it, and what landed between the read and
    the warp (lost: the warp puts the pointer back at the centre);
  - frames in which the mouse was moving but no warp came (SGIQuake read nothing new then).
"""
import struct
import sys
import statistics

KINDS = {1: 'raw', 2: 'block', 3: 'pointer', 4: 'button', 5: 'swap', 6: 'move'}


def load(path):
    data = open(path, 'rb').read()
    magic, ver, n, tsc0, tsc1, qpc0, qpc1, qf = struct.unpack_from('<4sIQQQQQQ', data, 0)
    if magic != b'MLOG':
        sys.exit('%s: not a --mouse-log file' % path)
    hz = (tsc1 - tsc0) * qf / (qpc1 - qpc0) if qpc1 > qpc0 else 3e9
    recs = []
    for i in range(min(n, (len(data) - 64) // 32)):
        t, kind, a, b, c, d = struct.unpack_from('<QIiiii', data, 64 + 32 * i)
        recs.append([t, kind, a, b, c, d])
    if recs:
        t0 = recs[0][0]
        for r in recs:
            r[0] = (r[0] - t0) / hz
    return recs, hz


def pct(v, p):
    if not v:
        return float('nan')
    v = sorted(v)
    return v[min(len(v) - 1, int(p / 100 * len(v)))]


def main(argv):
    if not argv or argv[0] in ('-h', '--help'):
        print(__doc__)
        return
    path = argv[0]
    csv_out, centre, rows = None, (640, 512), 25
    i = 1
    while i < len(argv):
        if argv[i] == '--csv':
            csv_out = argv[i + 1]; i += 2
        elif argv[i] == '--centre':
            centre = tuple(int(x) for x in argv[i + 1].split(',')); i += 2
        elif argv[i] == '--rows':
            rows = int(argv[i + 1]); i += 2
        else:
            sys.exit('unknown option ' + argv[i])
    recs, hz = load(path)
    print('%s: %d records over %.1f s (TSC %.3f GHz)' % (path, len(recs), recs[-1][0] if recs else 0, hz / 1e9))
    counts = {}
    for r in recs:
        counts[KINDS.get(r[1], r[1])] = counts.get(KINDS.get(r[1], r[1]), 0) + 1
    print('  kinds:', ', '.join('%s %d' % kv for kv in sorted(counts.items())))

    # the pointer's changes, classified; the swaps as frame boundaries
    cx, cy = centre
    ptr = None                      # (x, y)
    rel = 0
    pend = [0, 0]                   # block pixels sent, not yet seen landed
    raws, blocks, lands, warps, others, swaps = [], [], [], [], [], []
    off_track = []                  # (t, offset x, offset y) after every change, for the frames
    for t, kind, a, b, c, d in recs:
        if kind == 1:
            raws.append((t, a, b, c))
        elif kind == 2:
            blocks.append((t, c, d))
            pend[0] += c
            pend[1] += d
        elif kind == 5:
            swaps.append((t, a))
        elif kind == 3:
            x, y = a & 0xffff, (a >> 16) & 0xffff
            rel = b
            if ptr is not None:
                dx, dy = x - ptr[0], y - ptr[1]
                if (x, y) == (cx, cy) and ptr != (cx, cy):
                    warps.append((t, ptr[0] - cx, ptr[1] - cy))
                elif (x - cx, y - cy) == tuple(pend) and pend != [0, 0] and ptr != (cx, cy):
                    warps.append((t, ptr[0] - cx, ptr[1] - cy))       # a warp, then our blocks landed
                    lands.append((t, pend[0], pend[1]))
                    pend = [0, 0]
                elif [dx, dy] == pend:
                    lands.append((t, dx, dy))
                    pend = [0, 0]
                elif all((p == 0 and q == 0) or (p * q > 0 and abs(q) <= abs(p)) for p, q in zip(pend, (dx, dy))):
                    lands.append((t, dx, dy))                         # part of what was sent
                    pend = [pend[0] - dx, pend[1] - dy]
                else:
                    others.append((t, ptr, (x, y), tuple(pend)))
                    pend = [0, 0]
            ptr = (x, y)
            off_track.append((t, x - cx, y - cy))
    print('  pointer changes: %d landings of our blocks, %d moves of the guest\'s to the centre (warps), %d other'
          % (len(lands), len(warps), len(others)))
    if len(swaps) < 2:
        print('  fewer than two swaps: no frames')
        return

    # frames: from each swap to the next
    def offset_at(t):              # the pointer's offset from the centre at time t (the last change before it)
        lo, hi = 0, len(off_track)
        while lo < hi:
            mid = (lo + hi) // 2
            if off_track[mid][0] <= t:
                lo = mid + 1
            else:
                hi = mid
        return off_track[lo - 1][1:] if lo else (0, 0)

    frames = []
    ri = li = wi = 0
    for k in range(len(swaps) - 1):
        t0, t1 = swaps[k][0], swaps[k + 1][0]
        rx = ry = 0
        while ri < len(raws) and raws[ri][0] < t1:
            if raws[ri][0] >= t0:
                rx += raws[ri][1]; ry += raws[ri][2]
            ri += 1
        lx = 0
        while li < len(lands) and lands[li][0] < t1:
            if lands[li][0] >= t0:
                lx += lands[li][1]
            li += 1
        fw = []
        while wi < len(warps) and warps[wi][0] < t1:
            if warps[wi][0] >= t0:
                fw.append(warps[wi])
            wi += 1
        read = offset_at(t0)
        f = dict(t=t0, dt=t1 - t0, raw_x=rx, raw_y=ry, landed_x=lx, read_x=read[0], read_y=read[1], warps=len(fw))
        if fw:
            w = fw[0]
            f['x_latency_ms'] = (w[0] - t0) * 1e3
            f['at_warp_x'] = w[1]
            f['lost_x'] = w[1] - read[0]
        frames.append(f)

    moving = [f for i, f in enumerate(frames) if f['raw_x'] or f['raw_y'] or (i and (frames[i - 1]['raw_x'] or frames[i - 1]['raw_y']))]
    fps = len(frames) / (swaps[-1][0] - swaps[0][0]) if swaps[-1][0] > swaps[0][0] else 0
    print('  frames: %d (%.1f a second); with the mouse moving: %d' % (len(frames), fps, len(moving)))
    if moving:
        with_w = [f for f in moving if f['warps']]
        no_w = [f for f in moving if not f['warps']]
        print('    with a warp (SGIQuake read motion and asked for one): %d (%.0f%%); without: %d'
              % (len(with_w), 100.0 * len(with_w) / len(moving), len(no_w)))
        lat = [f['x_latency_ms'] for f in with_w]
        print('    the X server\'s warp after the frame\'s start: median %.1f ms, 90%% %.1f ms, most %.1f ms'
              % (statistics.median(lat), pct(lat, 90), max(lat)))
        tot_raw = sum(abs(f['raw_x']) for f in moving)
        tot_land = sum(abs(f['landed_x']) for f in moving)
        tot_read = sum(abs(f['read_x']) for f in with_w)
        tot_lost = sum(abs(f['lost_x']) for f in with_w if f['lost_x'] * f['at_warp_x'] > 0)
        print('    x motion: in %d, landed %d, readable at frames\' starts %d, landed after the read and before the warp %d'
              % (tot_raw, tot_land, tot_read, tot_lost))
        multi = [f for f in moving if f['warps'] > 1]
        if multi:
            print('    frames with more than one warp: %d' % len(multi))
    blk_dt = [b[0] - a[0] for a, b in zip(blocks, blocks[1:]) if b[0] - a[0] < 0.1]
    if blk_dt:
        print('  blocks: %d, %.2f ms apart (median) while moving' % (len(blocks), statistics.median(blk_dt) * 1e3))
    if others:
        print('  unexplained pointer changes (first 5):', others[:5])

    if rows and moving:
        print('\n  %-9s %6s %6s %7s %6s %6s %8s %7s %6s' % ('t (s)', 'ms', 'raw x', 'landed', 'read', 'warps', 'X (ms)', 'atwarp', 'lost'))
        start = frames.index(moving[0])
        for f in frames[start:start + rows]:
            print('  %-9.3f %6.1f %6d %7d %6d %6d %8s %7s %6s' % (
                f['t'], f['dt'] * 1e3, f['raw_x'], f['landed_x'], f['read_x'], f['warps'],
                '%.1f' % f['x_latency_ms'] if 'x_latency_ms' in f else '-',
                f.get('at_warp_x', '-'), f.get('lost_x', '-')))
    if csv_out:
        keys = ['t', 'dt', 'raw_x', 'raw_y', 'landed_x', 'read_x', 'read_y', 'warps', 'x_latency_ms', 'at_warp_x', 'lost_x']
        with open(csv_out, 'w') as fo:
            fo.write(','.join(keys) + '\n')
            for f in frames:
                fo.write(','.join(str(f.get(k, '')) for k in keys) + '\n')
        print('\n  per frame: %s' % csv_out)


if __name__ == '__main__':
    main(sys.argv[1:])
