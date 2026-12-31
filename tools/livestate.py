# livestate.py -- read the running emulator's display state, by symbol, without touching it.
#
#   python tools/livestate.py [--pid N] status
#   python tools/livestate.py [--pid N] did [ID]              display IDs: colormap base, length, BUFFER
#   python tools/livestate.py [--pid N] imp                   the IMP's registers
#   python tools/livestate.py [--pid N] cmap [BASE [N]]       colormap entries (no BASE: the runs in use)
#   python tools/livestate.py [--pid N] pixel X Y [--screen]  a frame-buffer pixel, if the host has it
#   python tools/livestate.py [--pid N] sym NAME [COUNT]      COUNT dwords at a symbol ("raster:seen")
#   python tools/livestate.py [--pid N] mem                   its memory (sys/mem.asm)
#   python tools/livestate.py fb FILE X Y [--screen]          a pixel of a frame-buffer dump (-F), offline
#   (--pipe 1 or 2, before the command: the second or third RealityEngine pipe's)
#
# Strictly read-only.  The process is opened with PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ
# and nothing more, so Windows itself refuses anything else; the only call made on it after that is
# ReadProcessMemory.  It doesn't suspend the emulator and sends it nothing.  So a value can tear
# against a write in progress (the emulator is running), which for these tables is one stale entry
# at worst.
#
# Finding things:
#   - The process: a running b2r.exe, or a copy drive.py runs (build/run/b2r_td480.exe;
#     before 2026-12-14 the board's, insane_ip15x8_256_td480.exe); --pid when there are several.
#   - The symbols: the image's debug directory names its PDB by GUID and age (Windows runs the file
#     it was linked as, which may be a copy; a relink makes a new PDB age).  This looks beside the
#     running exe (drive.py keeps a copy of the PDB there), at the path the image was linked with,
#     then at every build/*.pdb, and refuses a PDB that doesn't match: after a rebuild the .bss has
#     moved and the numbers would be silently wrong.
#   - A RealityEngine pipe's state (gfx/pipe.inc: nearly all of gfx/'s): the .psym sections of the
#     object files that the image was linked from (the PDB names them; until 2026-12-29 the image's
#     own) have its names and their offsets in the pipe's block, at g_pipes (pipe 0's; --pipe 1 or
#     2, another's).  Their module is the part of pipe_t they are in: "raster:seen", "vk:scratch".
#     After a rebuild they are gone, and it says so: only the PDB is kept beside a running copy.
#   - An array (sys/mem.inc's `array`, a module's or a pipe's) is apart from the variables, and has
#     its pointer among them: `sym g_texw` reads what g_texw_ptr points at, `sym g_texw_ptr` the
#     pointer.
#   - The tables: gfx/layout.py's offsets (read from it, so they follow it), at vk_lut.
#
# The frame buffer: only the GPU has it (gfx/vk.asm, a device-local image).  What the host has is rb,
# the host-visible buffer the last read-back landed in: a read's columns and the 64 rows either side
# of it (raster.asm raster_snap_pixel, rc_*), four u16 a pixel, R, G, B, A as stored.  So `pixel`
# answers only inside that rectangle, says how far behind it is (draw-list records made since), and
# otherwise says what rb holds and stops; reading any pixel needs the emulator's help, which is not
# read-only (docs/re-renderer.md "Captures").  A pixel's A (raster.comp): bit 0 a colour index, bits 15:4 the
# alpha planes.  The window ID (the display ID) and the popup planes are in the plane words' band
# (gfx/gfx.inc), which only X's ReadDisplay's read-backs bring (rc_pl: its rectangle after the
# colour's); the depth, stencil and clip ID are in a band no read-back brings to the host.  `fb`
# reads all of it from a dump: the emulator's -F at exit, or gfxview -F after a replay.
import argparse
import bisect
import ctypes
import glob
import os
import re
import struct
import sys
from ctypes import wintypes

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pdbsyms

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ACCESS = 0x1000 | 0x0010        # PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ: all it ever asks

k32 = ctypes.WinDLL('kernel32', use_last_error=True)
ntdll = ctypes.WinDLL('ntdll')
k32.OpenProcess.restype = wintypes.HANDLE
k32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
k32.ReadProcessMemory.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
                                  ctypes.POINTER(ctypes.c_size_t)]
k32.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
k32.QueryFullProcessImageNameW.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR,
                                           ctypes.POINTER(wintypes.DWORD)]


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [('dwSize', wintypes.DWORD), ('cntUsage', wintypes.DWORD), ('th32ProcessID', wintypes.DWORD),
                ('th32DefaultHeapID', ctypes.c_size_t), ('th32ModuleID', wintypes.DWORD),
                ('cntThreads', wintypes.DWORD), ('th32ParentProcessID', wintypes.DWORD),
                ('pcPriClassBase', ctypes.c_long), ('dwFlags', wintypes.DWORD), ('szExeFile', ctypes.c_wchar * 260)]


def emulators():
    """(pid, exe name) of every running b2r.exe or b2r_*.exe (veduta..., insane...: builds from before 2026-12-28)."""
    k32.Process32FirstW.argtypes = [wintypes.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
    k32.Process32NextW.argtypes = [wintypes.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
    snap = k32.CreateToolhelp32Snapshot(2, 0)       # TH32CS_SNAPPROCESS
    e = PROCESSENTRY32W()
    e.dwSize = ctypes.sizeof(e)
    out = []
    ok = k32.Process32FirstW(snap, ctypes.byref(e))
    while ok:
        n = e.szExeFile.lower()
        if n in ('b2r.exe', 'veduta.exe', 'insane.exe') or n.startswith(('b2r_', 'veduta_', 'insane_')):
            out.append((e.th32ProcessID, e.szExeFile))
        ok = k32.Process32NextW(snap, ctypes.byref(e))
    k32.CloseHandle(snap)
    return out


def gfx_constants():
    """gfx/layout.py's table (the display tables' offsets among them), and the equ lines of
    gfx/gfx.inc that are plain expressions."""
    sys.path.insert(0, os.path.join(ROOT, 'gfx'))
    import layout
    c = dict(layout.V)
    for line in open(os.path.join(ROOT, 'gfx', 'gfx.inc'), encoding='utf-8'):
        m = re.match(r'^([A-Z_0-9]+)\s+equ\s+([^;]+)', line)
        if m:
            try:
                c[m.group(1)] = eval(m.group(2), {'__builtins__': {}}, c)
            except (NameError, SyntaxError, TypeError):
                pass
    return c


def pipe_symbols(psym):
    """The .psym section (gfx/pipe.inc: {u32 offset in the pipe's block, name, 0}, with offset -1
    the name of the part of pipe_t that the names after it are in) -> {name: [(part, offset)]}."""
    out, p, part = {}, 0, None
    while p + 4 < len(psym):
        off, = struct.unpack_from('<I', psym, p)
        end = psym.index(b'\0', p + 4)
        name = psym[p + 4:end].decode('ascii')
        p = end + 1
        if off == 0xffffffff:
            part = name
        else:
            out.setdefault(name, []).append((part, off))
    return out


class Live:
    def __init__(self, pid, pipe=0):
        self.pid, self.pipe = pid, pipe
        self.h = k32.OpenProcess(ACCESS, False, pid)
        if not self.h:
            sys.exit('livestate: cannot open process %d (error %d)' % (pid, ctypes.get_last_error()))
        n = wintypes.DWORD(1024)
        buf = ctypes.create_unicode_buffer(1024)
        self.image = buf.value if k32.QueryFullProcessImageNameW(self.h, 0, buf, ctypes.byref(n)) else '?'
        pbi = (ctypes.c_size_t * 6)()
        if ntdll.NtQueryInformationProcess(self.h, 0, ctypes.byref(pbi), ctypes.sizeof(pbi), None):
            sys.exit('livestate: NtQueryInformationProcess failed')
        self.base = struct.unpack('<Q', self.read(pbi[1] + 0x10, 8))[0]     # PEB.ImageBaseAddress
        self._headers()
        self.pdb = self._find_pdb()
        self.syms = self.pdb.symbols()
        self.pipe_syms = pipe_symbols(self.read(*self.psym)) if self.psym else self._object_names()

    def read(self, addr, n):
        buf = ctypes.create_string_buffer(n)
        got = ctypes.c_size_t()
        if not k32.ReadProcessMemory(self.h, addr, buf, n, ctypes.byref(got)) or got.value != n:
            raise OSError('cannot read %d bytes at %#x (error %d)' % (n, addr, ctypes.get_last_error()))
        return buf.raw

    def _headers(self):
        """The running image's sections and its RSDS record (the PDB's GUID, age and path)."""
        head = self.read(self.base, 4096)
        nt = struct.unpack_from('<I', head, 0x3c)[0]
        nsec, optsize = struct.unpack_from('<H', head, nt + 6)[0], struct.unpack_from('<H', head, nt + 20)[0]
        self.sections, self.psym = [], None
        for i in range(nsec):
            at = nt + 24 + optsize + 40 * i
            size, rva = struct.unpack_from('<II', head, at + 8)
            self.sections.append(rva)
            if head[at:at + 8].rstrip(b'\0') == b'.psym':
                self.psym = self.base + rva, size
        dbg_rva, dbg_size = struct.unpack_from('<II', head, nt + 24 + 112 + 6 * 8)     # (PE32+)
        self.guid = None
        d = self.read(self.base + dbg_rva, dbg_size)
        for off in range(0, dbg_size, 28):
            if struct.unpack_from('<I', d, off + 12)[0] == 2:       # IMAGE_DEBUG_TYPE_CODEVIEW
                rva = struct.unpack_from('<I', d, off + 20)[0]
                r = self.read(self.base + rva, 512)
                if r[:4] == b'RSDS':
                    self.guid, self.age = r[4:20], struct.unpack_from('<I', r, 20)[0]
                    self.pdbpath = r[24:].split(b'\0', 1)[0].decode('latin-1')
        if not self.guid:
            sys.exit('livestate: the image has no debug record')

    def _object_names(self):
        """The pipe's names, from the object files' .psym sections."""
        out, linked = {}, os.path.getmtime(self.pdb.path)
        for path in self.pdb.modules:
            if not path.lower().endswith('.obj') or not os.path.exists(path):
                continue
            with open(path, 'rb') as f:
                d = f.read()
            for i in range(struct.unpack_from('<H', d, 2)[0]):
                name, _, _, size, at = struct.unpack_from('<8sIIII', d, 20 + 40 * i)
                if name.rstrip(b'\0') != b'.psym':
                    continue
                if os.path.getmtime(path) > linked:
                    print("livestate: no names of the RealityEngine pipe's state: %s was made again after this program" % path, file=sys.stderr)
                    return {}
                for k, v in pipe_symbols(d[at:at + size]).items():
                    out.setdefault(k, []).extend(v)
        return out

    def _find_pdb(self):
        tried = []
        for path in [os.path.splitext(self.image)[0] + '.pdb', self.pdbpath] + glob.glob(os.path.join(ROOT, 'build', '*.pdb')):
            if not os.path.exists(path) or path in tried:
                continue
            tried.append(path)
            try:
                pdb = pdbsyms.Pdb(path)
            except (ValueError, struct.error):
                continue
            # (the age too: link.exe reuses a PDB's GUID across relinks and only ages it)
            if pdb.guid == self.guid and struct.unpack_from('<I', pdb.stream(3), 8)[0] == self.age:
                return pdb
        sys.exit('livestate: no PDB matches %s (guid %s age %d; linked as %s).\n'
                 'It was probably rebuilt since this run started: the symbols would be wrong.'
                 % (self.image, self.guid.hex(), self.age, self.pdbpath))

    def addr(self, name):
        mod = None
        if ':' in name:
            mod, name = name.split(':', 1)
        # (a global name of the pipe's is in the PDB too, in a section past the image's: the offset)
        hits = [(m, self.sections[s - 1] + o, False) for m, s, o in self.syms.get(name, []) if s <= len(self.sections)]
        hits += [(m, o, True) for m, o in self.pipe_syms.get(name, [])]
        if mod is not None:
            hits = [h for h in hits if h[0] == mod]
        where = sorted({(o, pipe) for _, o, pipe in hits})
        if not where and (name + '_ptr' in self.pipe_syms or name + '_ptr' in self.syms):
            # an array: through its pointer
            return self.u64((mod + ':' if mod else '') + name + '_ptr')
        if not where:
            sys.exit('livestate: no symbol %s' % name)
        if len(where) > 1:
            sys.exit('livestate: %s is ambiguous, name its module: %s' % (name, ', '.join('%s:%s' % (h[0], name) for h in hits if h[0])))
        off, pipe = where[0]
        if not pipe:
            return self.base + off
        block = struct.unpack('<Q', self.read(self.addr('g_pipes') + 8 * self.pipe, 8))[0]
        if not block:
            sys.exit("livestate: %s is a RealityEngine pipe's, and there is no pipe %d" % (name, self.pipe))
        return block + off

    def u32(self, name):
        return struct.unpack('<I', self.read(self.addr(name), 4))[0]

    def u64(self, name):
        return struct.unpack('<Q', self.read(self.addr(name), 8))[0]

    def tables(self):
        """The display tables (gfx.inc), a u32 array, or None without a window."""
        p = self.u64('vk_lut')
        if not p:
            return None
        c = gfx_constants()
        return struct.unpack('<%dI' % c['DISPLAY_WORDS'], self.read(p, c['DISPLAY_WORDS'] * 4))


def rgb10(c):
    return (c >> 20) & 0x3ff, (c >> 10) & 0x3ff, c & 0x3ff


def did_line(t, c, i):
    dd = t[c['DID_BASE'] + i]
    imp = t[c['IMP_DID'] + i]
    return 'DID %2d  %08x  colormap base %#06x  length %2d   IMP %02x  shows buffer %d' % (
        i, dd, (dd >> 4) & 0x7fff, dd & 15, imp, 1 if imp & 8 else 0)


def cmd_status(lv, a):
    print('process %d  %s' % (lv.pid, lv.image))
    print('symbols %s (age %d, matches the image)' % (lv.pdb.path, lv.age))
    print('retraces %d  swaps %d  draw records %d  pending %d' % (lv.u32('g_retraces'), lv.u32('g_swaps'), lv.u32('g_draw_seq'), lv.u32('g_draw_n')))
    print('host reads %d, served from an earlier read-back %d; read-backs (g_rb_gen) %d' % (lv.u32('g_snap_reads'), lv.u32('g_snap_hits'), lv.u32('g_rb_gen')))
    print('GEs %d  cursor at chips\' (%d, %d)' % (lv.u32('g_pipe_nge'), lv.u32('g_dg_cur_x'), lv.u32('g_dg_cur_y')))
    print('read-back in rb: ' + rb_describe(lv))
    print('window: ' + ('yes' if lv.u64('vk_lut') else 'none (-G not given, or not up yet)'))


def rb_describe(lv):
    if not lv.u32('rc_ok'):
        return 'none (no host read has fetched pixels yet)'
    behind = (lv.u32('g_draw_seq') - lv.u32('rc_seq')) & 0xffffffff
    gen = 'current' if lv.u32('rc_gen') == lv.u32('g_rb_gen') else 'OVERWRITTEN by a later read-back or dump'
    return 'x %d-%d, y %d-%d, colour buffer %d; %d records behind the draw list; %s' % (
        lv.u32('rc_x0'), lv.u32('rc_x1'), lv.u32('rc_y0'), lv.u32('rc_y1'), lv.u32('rc_buf'), behind, gen)


def cmd_did(lv, a):
    t = lv.tables()
    if t is None:
        sys.exit('livestate: no window, no tables')
    c = gfx_constants()
    for i in ([a.id] if a.id is not None else range(c['DID_SIZE'])):
        print(did_line(t, c, i))
    pd = t[c['XMAP_PDID']]
    print('popup DID %08x  colormap base %#06x' % (pd, (pd >> 4) & 0x7fff))


def cmd_imp(lv, a):
    t = lv.tables()
    if t is None:
        sys.exit('livestate: no window, no tables')
    c = gfx_constants()
    for i in range(0, 64, 8):
        print('%2d: ' % i + ' '.join('%02x' % t[c['IMP_DID'] + i + j] for j in range(8)))
    print('(DIDs are registers 0-31; bit 3, 0x08, is BUFFER)')


def cmd_cmap(lv, a):
    t = lv.tables()
    if t is None:
        sys.exit('livestate: no window, no tables')
    c = gfx_constants()
    size = c['CMAP_SIZE']
    m = t[c['CMAP_BASE']:c['CMAP_BASE'] + size]
    if a.base is None:                  # which parts are in use
        i = 0
        while i < size:
            if m[i]:
                j = i
                while j + 1 < size and m[j + 1]:
                    j += 1
                print('%#06x-%#06x  %d entries, first %s' % (i, j, j - i + 1, rgb10(m[i])))
                i = j
            i += 1
        return
    for i in range(a.base, min(a.base + a.n, size)):
        print('%#06x  %08x  R %4d  G %4d  B %4d' % ((i, m[i]) + rgb10(m[i])))


def show_tables(t, c, id_, pop, idx):
    """What present.comp does with a pixel's ID, popup planes and colour index."""
    print(did_line(t, c, id_))
    if pop:
        pd = t[c['XMAP_PDID']]
        e = t[c['CMAP_BASE'] + ((((pd >> 4) & 0x7fff) + pop) & 0x7fff)]
        print('the popup planes are on top: popup colormap entry %08x  R %d G %d B %d (10 bits)' % ((e,) + rgb10(e)))
    elif idx is not None:
        dd = t[c['DID_BASE'] + id_]
        ln = dd & 15
        i = ((dd >> 4) & 0x7fff) + (idx & ((1 << ln) - 1 if ln else 0xff))
        e = t[c['CMAP_BASE'] + (i & 0x7fff)]
        print('colormap entry %#06x  %08x  R %d G %d B %d (10 bits)' % ((i & 0x7fff, e) + rgb10(e)))


def describe_colour(r, g, b, a, band):
    print('  R %03x G %03x B %03x A %04x%s  alpha %03x' % (r, g, b, a, '  (colour index %d)' % r if a & 1 else '',
                                                           a >> 4))


def describe_planes(w3, w2, w0):
    """The plane words' band (gfx/gfx.inc): R word 3, G word 2, B word 0 but its bits 9:8."""
    print('  window ID (display ID) %d, popup planes %d, overlay display ID %d, opaque-normal %x'
          % ((w0 >> 3) & 31, w0 >> 14, w0 & 7, (w0 >> 10) & 15))
    print('  overlay bank 0 %02x, bank 1 %02x; underlay %02x (enable %d), overlay clip ID %d, underlay clip ID %d'
          % (w3 >> 8, w3 & 0xff, w2 >> 8, w2 & 1, (w2 >> 4) & 15, (w2 >> 1) & 7))


def cmd_pixel(lv, a):
    x, y = a.x, (lv.u32('g_vof_h') - 1 - a.y) if a.screen else a.y   # (the video format's rows)
    print('pixel (%d, %d), raster coordinates (row 0 is the bottom)' % (x, y))
    if not lv.u32('rc_ok') or lv.u32('rc_gen') != lv.u32('g_rb_gen'):
        print('not available: only the GPU has the frame buffer, and rb holds no read-back now.')
        print('rb: ' + rb_describe(lv))
        return 3
    x0, x1, y0, y1 = lv.u32('rc_x0'), lv.u32('rc_x1'), lv.u32('rc_y0'), lv.u32('rc_y1')
    if not (x0 <= x <= x1 and y0 <= y <= y1):
        print('not available: only the GPU has the frame buffer, and the last read-back doesn\'t cover it.')
        print('rb: ' + rb_describe(lv))
        print('Ask for it at exit (-F) or from a replay (gfxview -F, then: livestate.py fb FILE X Y).')
        return 3
    ptr = lv.u64('rc_ptr')
    off = ((y - y0) * (x1 - x0 + 1) + (x - x0)) * 8
    r, g, b, al = struct.unpack('<4H', lv.read(ptr + off, 8))
    buf = lv.u32('rc_buf')
    print('from the last read-back: ' + rb_describe(lv))
    print('colour buffer %d:' % buf)
    describe_colour(r, g, b, al, buf)
    if not lv.u32('rc_pl'):
        print('  (the window ID is in the plane words\' band, which this read-back didn\'t bring)')
        return 0
    w3, w2, w0, _ = struct.unpack('<4H', lv.read(ptr + off + (x1 - x0 + 1) * (y1 - y0 + 1) * 8, 8))
    describe_planes(w3, w2, w0)
    t = lv.tables()
    if t is not None:
        show_tables(t, gfx_constants(), (w0 >> 3) & 31, w0 >> 14, r if al & 1 else None)
    return 0


def cmd_sym(lv, a):
    addr = lv.addr(a.name)
    words = struct.unpack('<%dI' % a.count, lv.read(addr, a.count * 4))
    print('%s at %#x' % (a.name, addr))
    for i in range(0, a.count, 8):
        print('  +%04x: %s' % (i * 4, ' '.join('%08x' % w for w in words[i:i + 8])))


def cmd_mem(lv, a):
    """The emulator's memory (sys/mem.asm): the regions that g_mem_tab lists, the blocks of
    g_blk_tab, and who asked for each block."""
    base, n, tab = lv.u64('g_mem_base'), lv.u32('g_mem_n'), lv.addr('g_mem_tab')
    print('the range at %#x: %d regions' % (base, n))
    total = 0
    for i in range(n):
        at, size, name, flags, _ = struct.unpack('<QQQII', lv.read(tab + 32 * i, 32))
        text = lv.read(name, min(280, 4096 - name % 4096)).split(b'\0', 1)[0].decode('latin-1')
        how = [w for bit, w in ((1, 'code'), (4, '2 MiB pages')) if flags & bit]
        print('%#x  +%#011x  %9.3f MiB  %s%s' % (at, at - base, size / 2 ** 20, text, '  (%s)' % ', '.join(how) if how else ''))
        total += size
    print('%.1f MiB' % (total / 2 ** 20))
    n = lv.u32('g_blk_n')
    print('%d blocks (their addresses; who asked)' % n)
    code = sorted((lv.base + lv.sections[s - 1] + o, name) for name, at in lv.syms.items()
                  if '.' not in name for _, s, o in at if s <= len(lv.sections))
    blocks = lv.read(lv.u64('g_blk_tab'), 24 * n) if n else b''
    for at, size, who in struct.iter_unpack('<QQQ', blocks):
        i = bisect.bisect_right(code, (who, '\x7f')) - 1
        who = '%s+%#x' % (code[i][1], who - code[i][0]) if i >= 0 else hex(who)
        print('%#x  +%#011x  %9.3f MiB  %s' % (at, at - base, size / 2 ** 20, who))


def cmd_fb(a):
    """A pixel of a dump (vk_dump_fb's format, the emulator's -F, gfxview -F) or of a capture
    (.rcap, gfx/capture.asm: drive.py "state N"; its frame buffer is the same pixels at the
    offset its header's +112 gives, the width and height at +76 / +80): every plane.  --screen
    counts from the frame buffer's top row, 1024 rows or a larger video format's: a smaller one's
    display starts lower, at row H - its height."""
    with open(a.file, 'rb') as f:
        magic, w, h = struct.unpack('<8sII', f.read(16))
        base = 16
        if magic == b'B2R-RCAP':
            f.seek(76); w, h = struct.unpack('<II', f.read(8))
            f.seek(112); base = struct.unpack('<Q', f.read(8))[0]
        elif magic not in (b'B2R-FBUF', b'VEDUTAFB', b'INSANEFB'):
            sys.exit('livestate: %s is not a frame-buffer dump or a capture' % a.file)
        bw = w // 6 if w > 6 * 1280 else 1280               # (a band's width: the frame buffer's)
        x, y = a.x, (h - 1 - a.y) if a.screen else a.y
        def at(px):
            f.seek(base + (y * w + px) * 8)
            return struct.unpack('<4H', f.read(8))
        print('pixel (%d, %d), raster coordinates (row 0 is the bottom), from %s' % (x, y, a.file))
        print('colour buffer 0:')
        describe_colour(*at(x), 0)
        print('colour buffer 1:')
        describe_colour(*at(x + bw), 1)
        zl, zh, st, cl = at(x + 2 * bw)
        print('depth %08x  stencil %02x  clip ID %d' % (zl | zh << 16, st, cl))
        if w >= 4 * bw:                                     # (the accumulation buffer, signed)
            s16 = lambda v: v - 0x10000 if v & 0x8000 else v
            r, g, b, _ = at(x + 3 * bw)
            print('accumulation buffer R %d G %d B %d' % (s16(r), s16(g), s16(b)))
        if w >= 5 * bw:                                     # (a 24-bit one: high 12 bits, low 12 bits)
            hi, lo = at(x + 4 * bw), at(x + 3 * bw)
            u = [hi[k] << 12 | lo[k] & 0xfff for k in range(3)]
            print('as a 24-bit buffer R %06x G %06x B %06x (%+d %+d %+d from 0x800000)'
                  % tuple(u + [v - 0x800000 for v in u]))
        if w >= 6 * bw:                                     # (the plane words)
            w3, w2, w0, _ = at(x + 5 * bw)
            print('plane words:')
            describe_planes(w3, w2, w0)


def main():
    ap = argparse.ArgumentParser(description='Read the running emulator, strictly read-only (see the header).')
    ap.add_argument('--pid', type=int)
    ap.add_argument('--pipe', type=int, choices=(0, 1, 2), default=0, help="which RealityEngine pipe's state")
    sp = ap.add_subparsers(dest='cmd', required=True)
    sp.add_parser('status')
    p = sp.add_parser('did'); p.add_argument('id', nargs='?', type=int)
    sp.add_parser('imp')
    p = sp.add_parser('cmap')
    p.add_argument('base', nargs='?', type=lambda s: int(s, 0))
    p.add_argument('n', nargs='?', type=lambda s: int(s, 0), default=16)
    p = sp.add_parser('pixel')
    p.add_argument('x', type=int); p.add_argument('y', type=int); p.add_argument('--screen', action='store_true', help='y counts from the top')
    p = sp.add_parser('sym'); p.add_argument('name'); p.add_argument('count', nargs='?', type=int, default=1)
    sp.add_parser('mem')
    p = sp.add_parser('fb')
    p.add_argument('file'); p.add_argument('x', type=int); p.add_argument('y', type=int); p.add_argument('--screen', action='store_true')
    a = ap.parse_args()
    if a.cmd == 'fb':
        return cmd_fb(a)
    pid = a.pid
    if pid is None:
        found = emulators()
        if not found:
            sys.exit('livestate: no b2r.exe or b2r_*.exe is running')
        if len(found) > 1:
            sys.exit('livestate: several are running, give --pid: ' + ', '.join('%d %s' % f for f in found))
        pid = found[0][0]
    lv = Live(pid, a.pipe)
    return {'status': cmd_status, 'did': cmd_did, 'imp': cmd_imp, 'cmap': cmd_cmap, 'pixel': cmd_pixel, 'sym': cmd_sym,
            'mem': cmd_mem}[a.cmd](lv, a)


if __name__ == '__main__':
    sys.exit(main() or 0)
