"""mkicon.py [PICTURE.png]: host/b2r.ico, the program's icon, from the logo that the interface draws (ui/icons.asm parts_logo)

The picture is drawn at each size of an icon's (16 to 256 pixels), 64 samples a pixel, so the small ones are drawn and not
scaled.  With PICTURE.png also all of them side by side, on a dark and on a light ground, to look at.

  python -I -X utf8 tools/mkicon.py [PICTURE.png]

The paths are those of ui/icons.inc: F = filled, else lines of a width; R x y w h r = a rectangle with round corners, O x y r = a
circle; M, l, h, v, c, a, z as in SVG, capitals from the field's corner, small letters from where the pen is."""
import math, os, re, struct, sys, zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIZES = 16, 20, 24, 32, 40, 48, 64, 96, 128, 256
PER = 8                                                           # samples a pixel, each way
STAND = 0xff9a96a8                                                # (the interface has a text's colour there, which changes with the theme)


def logo():
    """the picture's field, in units, and its pieces: (colour, the lines' width, path)"""
    text = open(os.path.join(ROOT, "ui", "icons.asm"), encoding="utf-8").read()
    hues = re.findall(r"0x\w+|C_\w+", re.search(r"\nhues_logo:(.*)", text)[1])
    hues = [int(c, 16) if c[0] == "0" else STAND for c in hues]
    part = text[text.index("\nparts_logo:"):]
    part = part[:part.index("\n  dw 0\n")]
    field = int(re.search(r"\n  PICTURE (\d+) \* P_U,\s*logo,\s*logo", text)[1])
    pieces = [(hues[int(c)], int(w) / 10, p) for c, w, p in re.findall(r'PART (\d+),\s*(\d+),\s*0, MOST, "([^"]*)"', part)]
    assert pieces and len(pieces) == part.count("PART "), "parts_logo isn't as it was"
    return field, pieces


def lines(path):
    """a path as polygons, each a list of points"""
    if path[0] == "F": path = path[1:]
    words, out, pen, at = re.findall(r"[A-Za-z]|-?(?:\d+\.?\d*|\.\d+)", path), [], (0, 0), 0

    def numbers(n):
        nonlocal at
        v = [float(w) for w in words[at:at + n]]
        at += n
        return v

    def to(x, y):
        nonlocal pen
        pen = x, y
        out[-1].append(pen)

    def arc(r, large, clockwise, x, y):
        """the circle's arc of that radius from the pen to there"""
        (x0, y0), d = pen, math.dist(pen, (x, y))
        r = max(r, d / 2)
        h = math.sqrt(max(0, r * r - d * d / 4)) * (1 if bool(large) != bool(clockwise) else -1)
        cx, cy = (x0 + x) / 2 - h * (y - y0) / d, (y0 + y) / 2 + h * (x - x0) / d
        a0, a1 = math.atan2(y0 - cy, x0 - cx), math.atan2(y - cy, x - cx)
        if clockwise and a1 < a0: a1 += 2 * math.pi
        if not clockwise and a1 > a0: a1 -= 2 * math.pi
        for k in range(1, 25):
            a = a0 + (a1 - a0) * k / 24
            to(cx + r * math.cos(a), cy + r * math.sin(a))
        to(x, y)

    do = None
    while at < len(words):
        if words[at].isalpha():
            do = words[at]
            at += 1
        if do == "R":
            x, y, w, h, r = numbers(5)
            out.append([(x + r, y)])
            pen = x + r, y
            to(x + w - r, y), arc(r, 0, 1, x + w, y + r), to(x + w, y + h - r), arc(r, 0, 1, x + w - r, y + h)
            to(x + r, y + h), arc(r, 0, 1, x, y + h - r), to(x, y + r), arc(r, 0, 1, x + r, y)
        elif do == "O":
            x, y, r = numbers(3)
            out.append([(x + r * math.cos(k * math.pi / 36), y + r * math.sin(k * math.pi / 36)) for k in range(73)])
        elif do == "M":
            pen = tuple(numbers(2))
            out.append([pen])
        elif do == "l":
            x, y = numbers(2)
            to(pen[0] + x, pen[1] + y)
        elif do in "hH":
            to(numbers(1)[0] + (pen[0] if do == "h" else 0), pen[1])
        elif do in "vV":
            to(pen[0], numbers(1)[0] + (pen[1] if do == "v" else 0))
        elif do == "a":
            r, _, _, large, clockwise, x, y = numbers(7)
            arc(r, large, clockwise, pen[0] + x, pen[1] + y)
        elif do == "c":
            v, (x0, y0) = numbers(6), pen
            for k in range(1, 25):
                t, s = k / 24, 1 - k / 24
                to(*(p + 3 * s * s * t * v[i] + 3 * s * t * t * v[2 + i] + t * t * t * v[4 + i] for i, p in enumerate((x0, y0))))
        elif do == "z":
            to(*out[-1][0])
        else:
            raise SystemExit("no such command in a path: %s" % do)
    return out


def inside(polygons, x, y):
    n = 0
    for p in polygons:
        for (x0, y0), (x1, y1) in zip(p, p[1:] + p[:1]):
            if (y0 > y) != (y1 > y) and x < x0 + (y - y0) * (x1 - x0) / (y1 - y0):
                n += 1
    return n & 1


def near(polygons, x, y, r):
    for p in polygons:
        for (x0, y0), (x1, y1) in zip(p, p[1:]):
            dx, dy = x1 - x0, y1 - y0
            t = min(max(((x - x0) * dx + (y - y0) * dy) / (dx * dx + dy * dy or 1), 0), 1)
            if (x - x0 - t * dx) ** 2 + (y - y0 - t * dy) ** 2 <= r * r:
                return True
    return False


def cover(path, wide, field, size):
    """how much of each pixel a piece covers, 0 to 1"""
    polygons, out, step = lines(path), [0.0] * (size * size), field / size / PER
    xs, ys = [q[0] for p in polygons for q in p], [q[1] for p in polygons for q in p]
    x0, x1 = (int((min(xs) - wide) / step / PER) - 1, int((max(xs) + wide) / step / PER) + 2)
    y0, y1 = (int((min(ys) - wide) / step / PER) - 1, int((max(ys) + wide) / step / PER) + 2)
    for j in range(max(y0, 0), min(y1, size)):
        for sy in range(PER):
            y = (j * PER + sy + .5) * step
            if path[0] == "F":                                    # the row's crossings: inside is between them
                cross = sorted(ax + (y - ay) * (bx - ax) / (by - ay) for p in polygons for (ax, ay), (bx, by) in zip(p, p[1:] + p[:1]) if (ay > y) != (by > y))
                for a, b in zip(cross[::2], cross[1::2]):
                    for s in range(max(math.ceil(a / step - .5), 0), min(math.ceil(b / step - .5), size * PER)):
                        out[j * size + s // PER] += 1 / (PER * PER)
            else:
                for i in range(max(x0, 0), min(x1, size)):
                    out[j * size + i] += sum(near(polygons, (i * PER + s + .5) * step, y, wide / 2) for s in range(PER)) / (PER * PER)
    return out


def draw(field, pieces, size):
    """the picture as rows of (r, g, b, a), not multiplied"""
    rgba = [(0.0, 0.0, 0.0, 0.0)] * (size * size)
    for colour, wide, path in pieces:
        c = [(colour >> k & 255) / 255 for k in (16, 8, 0)]
        for i, a in enumerate(cover(path, wide, field, size)):
            if a:
                r, g, b, under = rgba[i]
                a = min(a, 1)
                rgba[i] = *(c[k] * a + v * (1 - a) for k, v in enumerate((r, g, b))), a + under * (1 - a)      # (multiplied by the alpha meanwhile)
    return [tuple(round(min(v / p[3], 1) * 255) for v in p[:3]) + (round(p[3] * 255),) if p[3] else (0, 0, 0, 0) for p in rgba]


def filtered(kind, row, over, n):
    """a row as one of PNG's five filters has it, n bytes a pixel; over: the row above it"""
    left, corner = bytes(n) + row, bytes(n) + over
    if kind == 0: return row
    if kind == 1: return bytes(v - a & 255 for v, a in zip(row, left))
    if kind == 2: return bytes(v - b & 255 for v, b in zip(row, over))
    if kind == 3: return bytes(v - (a + b >> 1) & 255 for v, a, b in zip(row, left, over))
    return bytes(v - min((abs(b - c), 0, a), (abs(a - c), 1, b), (abs(a + b - 2 * c), 2, c))[2] & 255 for v, a, b, c in zip(row, left, over, corner))


def png(w, h, data, alpha=True, small=False):
    """small: the smallest of what each filter alone, and the one that looks best for each row, come to"""
    n = 4 if alpha else 3
    c = lambda t, b: struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
    rows = [bytes(v for p in data[y * w:(y + 1) * w] for v in p[:n]) for y in range(h)]
    ways = [b"".join(b"\0" + r for r in rows)]
    if small:
        each = [[bytes([k]) + filtered(k, r, over, n) for k in range(5)] for r, over in zip(rows, [bytes(w * n)] + rows)]
        ways = [b"".join(e[k] for e in each) for k in range(5)]
        ways += [b"".join(min(e, key=weigh) for e in each) for weigh in (lambda r: sum(min(v, 256 - v) for v in r[1:]), lambda r: len(set(r)), lambda r: len(zlib.compress(r, 9)))]
    packed = []
    for way in ways:
        for plan in (zlib.Z_DEFAULT_STRATEGY, zlib.Z_FILTERED) if small else (zlib.Z_DEFAULT_STRATEGY,):
            for memory in (range(1, 10) if small else (9,)):
                z = zlib.compressobj(9, zlib.DEFLATED, 15, memory, plan)
                packed.append(z.compress(way) + z.flush())
    return b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6 if alpha else 2, 0, 0, 0)) + c(b"IDAT", min(packed, key=len)) + c(b"IEND", b"")


def main():
    field, pieces = logo()
    drawn = {n: draw(field, pieces, n) for n in SIZES}
    parts = [png(n, n, drawn[n], small=True) for n in SIZES]          # (Windows takes a PNG for each since Vista, if it has 32 bits a pixel)
    at, head = 6 + 16 * len(SIZES), struct.pack("<HHH", 0, 1, len(SIZES))
    for n, b in zip(SIZES, parts):
        head += struct.pack("<BBBBHHII", n & 255, n & 255, 0, 0, 1, 32, len(b), at)
        at += len(b)
    out = os.path.join(ROOT, "host", "b2r.ico")
    open(out, "wb").write(head + b"".join(parts))
    print("%s: %d pictures, %d bytes" % (os.path.relpath(out, ROOT), len(SIZES), at))
    if len(sys.argv) > 1:
        w, h = sum(n + 16 for n in SIZES) + 16, 2 * (256 + 32)
        sheet = [(32, 32, 32) if y < h // 2 else (243, 243, 243) for y in range(h) for _ in range(w)]
        for ground in (0, h // 2):
            x = 16
            for n in SIZES:
                for j in range(n):
                    for i in range(n):
                        k, p = (ground + 16 + j) * w + x + i, drawn[n][j * n + i]
                        sheet[k] = tuple(round(v * p[3] / 255 + u * (1 - p[3] / 255)) for v, u in zip(p, sheet[k]))
                x += n + 16
        open(sys.argv[1], "wb").write(png(w, h, sheet, False))


if __name__ == "__main__":
    main()
