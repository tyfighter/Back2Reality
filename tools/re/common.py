# common.py: what the RE tools (tools/re/*.py) share: the checkout's root and its executables, a
# file's SHA-256, the frame-buffer dump's reader and where two dumps differ, an RGB PNG writer, a
# float's bits and back, and sign extension.  A script imports it after putting its own folder on sys.path (python
# -I leaves that folder off):
#
#   sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
#   from common import ROOT, exe, fb_read
#
# (geaot.py keeps its own ROOT: IDA's Python runs it.)
import array, ctypes, msvcrt, os, struct, zlib

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))

def exe(name):
    """build/NAME.exe in this checkout (getest, gfxview, rerast, repipe, tracescan, ...)."""
    return os.path.join(ROOT, 'build', name + '.exe')

def fb_read(path):
    """A frame-buffer dump (gfxview -F and B2R's, gfx/vk.asm vk_dump_fb; rerast's third
    argument, raster.c fbdump; fbcmp.py names its bands), a file or one in memory (inproc.py Mem):
    "B2R-FBUF" ("INSANEFB" until 2026-12-26, then "VEDUTAFB" until 2026-12-28), u32 width, u32 height,
    then the pixels in raster order (row 0 the bottom), four u16 each -> (width, height, the pixels'
    bytes)."""
    if hasattr(path, 'data'): d = path.data()
    else:
        with open(path, 'rb') as f: d = f.read()
    assert bytes(d[:8]) in (b'B2R-FBUF', b'VEDUTAFB', b'INSANEFB'), '%s: not a frame-buffer dump' % path
    w, h = struct.unpack_from('<II', d, 8)
    return w, h, d[16:]

_native = []                                    # (native.dll, once it's loaded)

def native():
    """build/inproc/native.dll (tools/re/native.c): what can't wait for Python's one thread."""
    if not _native:
        d = ctypes.CDLL(os.path.join(ROOT, 'build', 'inproc', 'native.dll'))
        d.fb_diff.restype = d.fb_diff4.restype = ctypes.c_size_t
        d.fb_diff.argtypes = [ctypes.c_void_p] * 2 + [ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t]
        d.fb_diff4.argtypes = [ctypes.c_void_p] * 4 + [ctypes.c_size_t, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t]
        d.sha256.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        _native.append(d)
    return _native[0]

def sha_handle(h):
    """The SHA-256, in hex, of the rest of an open file, or of all that comes through a pipe, by its
    Windows handle."""
    digest = ctypes.create_string_buffer(32)
    if not native().sha256(h, digest): raise OSError('reading what is to be hashed failed')
    return digest.raw.hex()

def sha_file(path):
    """A file's SHA-256, in hex."""
    with open(path, 'rb') as f: return sha_handle(msvcrt.get_osfhandle(f.fileno()))

def fb_diff(a, b, base=None):
    """Where two dumps' pixels (fb_read's, as many of each) differ: (an array of the pixels'
    numbers, in order, None, None).  Given base, both dumps' pixels at an earlier time, only
    where either has changed since: (the array, how many of a's have, how many of b's)."""
    ptr = lambda x: x if isinstance(x, bytes) else ctypes.addressof(ctypes.c_char.from_buffer(x))
    assert len(a) == len(b) and (base is None or len(base[0]) == len(a) == len(base[1])), 'sizes differ'
    n, cap = len(a) // 8, 1 << 14
    while True:
        out, changed = (ctypes.c_uint32 * cap)(), (ctypes.c_size_t * 2)()
        if base is None: k = native().fb_diff(ptr(a), ptr(b), n, out, cap)
        else: k = native().fb_diff4(ptr(base[0]), ptr(a), ptr(base[1]), ptr(b), n, changed, out, cap)
        if k <= cap: return array.array('I', bytes(out)[:4 * k]), *((None, None) if base is None else changed)
        cap = k

def fb_band(w):
    """The width of a dump's bands, the dump's own w: a sixth of it, or 1280 in the dumps of a
    1280 x 1024 frame buffer, which had fewer bands until 2026-12-06 (a larger video format's is
    wider: gfx/vof.asm recfg_fb)."""
    return w // 6 if w > 6 * 1280 else 1280

def fb_words(path):
    """fb_read's pixels as an array of u16, four a pixel -> (width, height, the words)."""
    w, h, px = fb_read(path)
    a = array.array('H')
    a.frombytes(px[:w * h * 8])
    return w, h, a

def png(path, w, h, rows):
    """An 8-bit RGB PNG, w x h pixels, from rows (the top first, each w * 3 bytes)."""
    def chunk(t, b):
        return struct.pack('>I', len(b)) + t + b + struct.pack('>I', zlib.crc32(t + b) & 0xffffffff)
    raw = b''.join(b'\0' + bytes(r) for r in rows)
    with open(path, 'wb') as f:
        f.write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
                + chunk(b'IDAT', zlib.compress(raw, 6)) + chunk(b'IEND', b''))

def f2b(x):
    """x's single-precision bits."""
    return struct.unpack('<I', struct.pack('<f', x))[0]

def b2f(v):
    """The single-precision float whose bits are v's low 32."""
    return struct.unpack('<f', struct.pack('<I', v & 0xffffffff))[0]

def f32(x):
    """x rounded to single precision."""
    return struct.unpack('<f', struct.pack('<f', x))[0]

def sx(v, b):
    """v's low b bits, sign-extended."""
    v &= (1 << b) - 1
    return v - (1 << b) if v >> (b - 1) else v
