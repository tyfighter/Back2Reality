# inproc.py -- the test programs run in this process: getest, gfxview, rerast, repipe, tracescan and
# r3ktest as functions of the Python process that calls them (2026-12-10, Ty: the regression in one
# process, with one graphics context: it had started some 600 processes a run, 200 of them
# gfxviews, each with a window and a Vulkan device of its own, which the kernel makes and ends one
# at a time).
#
#   import inproc
#   r = inproc.run(['getest', '-t', TRACE, '-'], env={'GETEST_NOLOG': '1'})
#   r.returncode, r.stdout, r.stderr            as subprocess.run(..., text=True) gives them
#
# build.ps1 links each program's objects twice: NAME.exe, and build/inproc/NAME.dll with
# test/inproc.asm, which gives a run its own command line, variables and files and closes what the
# run leaves open (the C programs' with tools/re/inproc.c, the same for them).  A run starts as a
# process does, with the program's variables as its file has them: its DLL is loaded for it and
# unloaded after it, and runs at once each load a copy of the file (NAME_K.dll).
#
# gfxview is different in one thing: its Vulkan device, images and pipelines stay, for the next
# drawing.  So its DLLs stay loaded, and before a drawing every variable but those (gfx/vk.asm
# vk_dev to vk_obj_end) is put back.  All of them have the one device and its one queue; each has
# images of its own (two pipes' when it is given two streams), so VIEWERS of them draw at once, and
# a video format or a count of RM4s (--vof, --rms), whose images are another size, has its own.
# There is no window (gfxview -q).  All of it runs under the validation layer, with BREAK and sync,
# what it logs in VVL_LOG.
#
# A program that faults fails alone: its returncode is the exception's, and getest's crash_report
# is in its stderr.  One that takes too long is stopped and raises subprocess.TimeoutExpired.  But
# after a viewer does either, or the validation layer logs anything, nothing more is drawn: that
# drawing and all after it raise Broken.
import contextlib, ctypes, os, shutil, subprocess, sys, tempfile, threading
import msvcrt, _winapi
from concurrent.futures import ThreadPoolExecutor
from ctypes import c_char, c_uint16, c_uint32, c_uint64, c_void_p, c_wchar_p

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import ROOT, exe

BUILD = os.path.join(ROOT, 'build')
WORK = os.path.join(BUILD, 'inproc')             # (the DLLs, their copies, the validation layer's log)
VVL_LOG = os.path.join(WORK, 'vvl_%d.log' % os.getpid())
VVL = dict(VK_LOADER_LAYERS_ENABLE='*khronos_validation',
           VK_KHRONOS_VALIDATION_DEBUG_ACTION='VK_DBG_LAYER_ACTION_LOG_MSG,VK_DBG_LAYER_ACTION_BREAK',
           VK_KHRONOS_VALIDATION_REPORT_FLAGS='error,warn', VK_KHRONOS_VALIDATION_VALIDATE_SYNC='true',
           VK_KHRONOS_VALIDATION_LOG_FILENAME=VVL_LOG)
CPU = 'B2R_CPU'                                          # (v3: without AVX-512, sys/hostcpu.asm: for every run)
OURS = ('GETEST_', 'GFXVIEW_', 'REPIPE_', 'RERAST_', CPU)   # the variables the programs read
HOW_ENDED, HOW_FAULT, HOW_LATE = 0, 1, 2                 # (test/inproc.asm job_t.how)
VIEWERS = 16                                             # drawings at once (the GPU is busy from 8
                                                         # on; but each waits for its stream, too)

k32 = ctypes.WinDLL('kernel32', use_last_error=True)
k32.LoadLibraryW.restype = c_void_p; k32.LoadLibraryW.argtypes = [c_wchar_p]
k32.FreeLibrary.argtypes = [c_void_p]
k32.GetProcAddress.restype = c_void_p; k32.GetProcAddress.argtypes = [c_void_p, ctypes.c_char_p]
k32.VirtualAlloc.restype = c_void_p; k32.VirtualAlloc.argtypes = [c_void_p, ctypes.c_size_t, c_uint32, c_uint32]
k32.VirtualFree.argtypes = [c_void_p, ctypes.c_size_t, c_uint32]

class Failed(Exception):
    """A program failed, or what it made is wrong."""

class Broken(Failed):
    """Nothing more is drawn: a viewer faulted or was stopped, or the validation layer spoke."""

class Job(ctypes.Structure):
    """One run, as test/inproc.asm's job_t has it."""
    _fields_ = [('cmd', c_void_p), ('env', c_void_p), ('stdin', c_void_p), ('stdout', c_void_p),
                ('stderr', c_void_p), ('lock', c_void_p), ('ms', c_uint32), ('code', c_uint32), ('how', c_uint32)]

class Result:
    """What subprocess.run gives: args, returncode, and the outputs as text."""
    def __init__(self, args, returncode, stdout, stderr, how=HOW_ENDED):
        self.args, self.returncode, self.stdout, self.stderr, self.how = args, returncode, stdout, stderr, how
    def check(self):
        if self.returncode: raise subprocess.CalledProcessError(self.returncode, self.args, self.stdout, self.stderr)
        return self

# ---- the DLLs ----

class Dll:
    """One loaded copy of a program's DLL."""
    def __init__(self, path):
        self.path = path
        self.h = k32.LoadLibraryW(path)
        if not self.h: raise OSError('%s: %s' % (path, ctypes.FormatError(ctypes.get_last_error())))
        self.run = ctypes.CFUNCTYPE(c_uint32, c_void_p)(self.at('inproc_run'))
    def at(self, name):
        """An export's address."""
        p = k32.GetProcAddress(self.h, name.encode())
        if not p: raise OSError('%s has no %s' % (self.path, name))
        return p
    def free(self):
        k32.FreeLibrary(self.h)
        self.h = self.run = None

class Copies:
    """A program's DLL's copies: as many files as there are runs at once."""
    def __init__(self, name):
        self.src, self.name = os.path.join(WORK, name + '.dll'), name
        self.lock, self.idle, self.made = threading.Lock(), [], 0
        dll, prog = (os.path.getmtime(p) if os.path.exists(p) else 0 for p in (self.src, exe(name)))
        if dll < prog or not dll: raise Failed('%s is missing or older than %s.exe: run build.ps1' % (self.src, name))
    def take(self):
        """A copy's path, no one else's until give()."""
        with self.lock:
            if self.idle: return self.idle.pop()
            self.made += 1
            path = os.path.join(WORK, '%s_%d.dll' % (self.name, self.made))
        st = os.stat(self.src)
        if os.path.exists(path):
            got = os.stat(path)
            if (got.st_size, got.st_mtime_ns) == (st.st_size, st.st_mtime_ns): return path
        shutil.copy2(self.src, path)             # (its time too: the test above)
        return path
    def give(self, path):
        with self.lock: self.idle.append(path)

copies, copies_lock = {}, threading.Lock()

def copies_of(name):
    with copies_lock:
        if name not in copies: copies[name] = Copies(name)
        return copies[name]

# ---- a run ----

def call(dll, args, env, stdin, stdout, stderr, timeout, lock=None):
    """The program in dll run -> (its Job, what it wrote to each output that isn't the caller's)."""
    cmd = ctypes.create_string_buffer(' '.join('"%s"' % a if ' ' in a else a for a in args).encode('mbcs'))
    env = os.environ if env is None else env
    if CPU in os.environ: env = dict(env, **{CPU: os.environ[CPU]})
    block = ctypes.create_string_buffer(b''.join(('%s=%s\0' % (k, v)).encode('mbcs') for k, v in env.items()
                                                 if k.startswith(OURS)) + b'\0')
    with contextlib.ExitStack() as made:
        def file(given, mode):
            if given is not None: return given if isinstance(given, int) else msvcrt.get_osfhandle(given.fileno()), None
            f = made.enter_context(open(os.devnull, 'rb') if mode == 'r' else tempfile.TemporaryFile())
            return msvcrt.get_osfhandle(f.fileno()), f
        (i, _), (o, fo), (e, fe) = file(stdin, 'r'), file(stdout, 'w'), file(stderr, 'w')
        j = Job(ctypes.addressof(cmd), ctypes.addressof(block), i, o, e, lock,
                0xFFFFFFFF if timeout is None else int(timeout * 1000), 0, 0)
        dll.run(ctypes.addressof(j))
        text = []
        for f in (fo, fe):
            if f: f.seek(0)
            text.append(f.read().decode('utf-8', 'replace').replace('\r\n', '\n') if f else '')
        return j, text

def run(args, env=None, stdin=None, stdout=None, stderr=None, timeout=120):
    """A program run in this process -> Result.  args[0] is its name (or its exe's path); env its
    variables (this process's; a viewer's, those and env's); stdin, stdout, stderr a file or a
    Windows handle each (none: nothing to read; its output as text)."""
    name = os.path.splitext(os.path.basename(str(args[0])))[0]
    args = [name] + [str(a) for a in args[1:]]
    if name == 'gfxview': return view(args, stdin=stdin, timeout=timeout, env=env)
    c = copies_of(name)
    path = c.take()
    try:
        dll = Dll(path)
        try: j, (out, err) = call(dll, args, env, stdin, stdout, stderr, timeout)
        finally: dll.free()
    finally: c.give(path)
    if j.how == HOW_LATE: raise subprocess.TimeoutExpired(args, timeout, out, err)
    return Result(args, j.code, out, err, j.how)

def piped(args, take, **kw):
    """run(args), what it writes read while it runs by take(h), a pipe's handle, on a thread of its
    own -> (its Result, take's value)."""
    r, w = _winapi.CreatePipe(None, 1 << 20)
    def taken():
        try: return take(r)
        finally: _winapi.CloseHandle(r)         # (one that stopped early: the run's writes fail)
    with ThreadPoolExecutor(1) as ex:
        t = ex.submit(taken)
        try: res = run(args, stdout=w, **kw)
        finally: _winapi.CloseHandle(w)         # (the end of what it writes)
    return res, t.result()

# ---- frames in memory ----

class Mem:
    """A buffer that a program writes as a file: its name for the program is str(), "mem:" and its
    address (test/inproc.asm mem_t); data() is what has been written.  A frame-buffer dump is 63
    MB, and a regression's were tens of GB of files.  Its cap bytes are reserved, committed as the
    programs write them (mem_t .done) and decommitted when it is idle (frames), so it costs the
    machine's commit only while it holds a dump in use (2026-12-14: committed whole, a run's 211
    frames took 27 GiB of it, and pipe writes failed; committed as written, the idle ones held 9
    GiB at a run's peak)."""
    HEAD = 32                                   # (mem_t: the room there is, the length, the bytes
                                                # committed, and a word that aligns the data)
    def __init__(self, cap):
        self.p, self.cap = k32.VirtualAlloc(None, cap + self.HEAD, 0x2000, 4), cap  # MEM_RESERVE
        if not self.p or not k32.VirtualAlloc(self.p, 4096, 0x1000, 4):            # MEM_COMMIT
            raise MemoryError('%d bytes' % cap)
        c_uint64.from_address(self.p).value = cap
        c_uint64.from_address(self.p + 16).value = 4096     # (.done: the header's page)
        self.clear()
    def clear(self): c_uint64.from_address(self.p + 8).value = 0
    def decommit(self):
        """Nothing written, and its pages but the header's given back (the next writes commit them
        again, zeroed)."""
        done = c_uint64.from_address(self.p + 16).value
        if done > 4096 and not k32.VirtualFree(self.p + 4096, done - 4096, 0x4000):  # MEM_DECOMMIT
            raise OSError(ctypes.get_last_error(), 'VirtualFree of %s' % self)
        c_uint64.from_address(self.p + 16).value = 4096
        self.clear()
    def __str__(self): return 'mem:%016x' % self.p
    def __len__(self): return c_uint64.from_address(self.p + 8).value
    @property
    def address(self): return self.p + self.HEAD
    def data(self):
        """What has been written, as a memoryview (of the buffer itself)."""
        return memoryview((c_char * len(self)).from_address(self.address)).cast('B')
    def save(self, path):
        """What has been written, as a file (to look at)."""
        with open(path, 'wb') as f: f.write(self.data())

FRAME = 128 << 20                               # (reserved; a dump is 63 MB, at 1920 x 1080 100)
idle_frames, frames_lock = [], threading.Lock()

@contextlib.contextmanager
def frames(n):
    """n buffers for frame-buffer dumps, decommitted when they come back (what reads one reads it
    in the with: dump() copies)."""
    with frames_lock: got = [idle_frames.pop() for _ in range(min(n, len(idle_frames)))]
    got += [Mem(FRAME) for _ in range(n - len(got))]
    try: yield got
    finally:
        for m in got: m.decommit()
        with frames_lock: idle_frames.extend(got)

# ---- the viewers ----

class Viewer:
    """A loaded copy of gfxview's DLL, its Vulkan objects kept from a drawing to the next."""
    def __init__(self):
        self.dll = Dll(copies_of('gfxview').take())
        self.dev, self.dev_end, self.end = (self.dll.at(n) for n in ('vk_dev', 'vk_dev_end', 'vk_obj_end'))
        self.parts = []                         # its writable sections: (address, bytes, as the file has it)
        h = self.dll.h
        u32 = lambda a: c_uint32.from_address(a).value
        u16 = lambda a: c_uint16.from_address(a).value
        pe = h + u32(h + 0x3c)
        for i in range(u16(pe + 6)):
            s = pe + 24 + u16(pe + 20) + 40 * i
            size, at, raw = u32(s + 8), h + u32(s + 12), u32(s + 16)
            if u32(s + 36) & 0x80000000: self.parts.append((at, size, ctypes.string_at(at, min(size, raw))))
        self.keep = None                        # its Vulkan objects (none yet)
    def reset(self, device):
        """Every variable as the file has it, but its Vulkan objects, or (its first drawing) the
        device that is there."""
        for at, size, raw in self.parts:
            ctypes.memmove(at, raw, len(raw))
            ctypes.memset(at + len(raw), 0, size - len(raw))
        keep = self.keep or device
        if keep: ctypes.memmove(self.dev, keep, len(keep))
    def drawn(self):
        self.keep = ctypes.string_at(self.dev, self.end - self.dev)
        return self.keep[:self.dev_end - self.dev]

view_lock = threading.Lock()                    # (idle_viewers, device, broken)
idle_viewers = {}                               # --vof and --rms's arguments -> the viewers for them
slots = threading.BoundedSemaphore(VIEWERS)
device = None                                   # vk_dev's words, once the first viewer has made one
first = threading.Lock()                        # (held while it is made)
queue_lock = c_void_p()                         # an SRWLOCK: vkQueueSubmit's
broken = None                                   # why nothing more is drawn

def view(args, stdin=None, feed=None, timeout=120, env=None):
    """gfxview ARGS -> Result.  feed(h), when given, writes its standard input into the pipe's end h,
    on a thread of its own from when the drawing starts; what it raises, view raises.  env: variables
    it has besides this process's."""
    with slots:
        if device is None:                      # (the first drawing makes the device, alone, so it's
            with first:                         # one of nothing: the others wait for it)
                if device is None:
                    start_layers()
                    fed(['gfxview', '-', '-q'], None, lambda h: None, timeout)
        return fed(args, stdin, feed, timeout, env)

def fed(args, stdin, feed, timeout, env=None):
    env = dict(os.environ, **(env or {}))
    if feed is None: return draw(args, stdin, timeout, env)
    r, w = _winapi.CreatePipe(None, 1 << 20)
    def write_it():
        try: feed(w)
        finally: _winapi.CloseHandle(w)         # (the stream's end)
    with ThreadPoolExecutor(1) as ex:
        f = ex.submit(write_it)
        try: v = draw(args, r, timeout, env)
        finally: _winapi.CloseHandle(r)         # (a drawing that stopped early: the writes fail)
    if v.returncode == 0: f.result()            # (the drawing's failure, if both failed, is the cause)
    return v

def draw(args, stdin, timeout, env):
    global device, broken
    key, rest = [], iter(args)
    for a in rest:
        if a in ('--vof', '--rms'): key.append((a, next(rest)))
    key = tuple(sorted(k for k in key if k != ('--rms', '1')))
    with view_lock:
        if broken: raise Broken(broken)
        free = idle_viewers.setdefault(key, [])
        v = free.pop() if free else None
    v = v or Viewer()
    v.reset(device)
    j, (out, err) = call(v.dll, args if '-q' in args else args + ['-q'], env, stdin, None, None, timeout,
                         ctypes.addressof(queue_lock))
    said = os.path.getsize(VVL_LOG) if os.path.exists(VVL_LOG) else 0
    with view_lock:
        if j.how != HOW_ENDED or said:
            broken = broken or 'gfxview %s%s: %s' % (
                {HOW_FAULT: 'stopped at %08x' % j.code, HOW_LATE: 'took over %s s' % timeout, HOW_ENDED: 'ended'}[j.how],
                ', and the validation layer logged %d bytes (%s)' % (said, VVL_LOG) if said else '', ' '.join(args))
            raise Broken(broken)
        made = v.drawn()
        if device is None and any(made): device = made
        if j.code == 0: idle_viewers[key].append(v)     # (one that stopped halfway isn't used again)
    return Result(args, j.code, out, err, j.how)

def start_layers():
    """The validation layer's settings, which it reads when the device is made."""
    for f in os.listdir(WORK):                  # (its log, and what earlier runs' left)
        if f.startswith('vvl_') and f.endswith('.log'):
            try: os.remove(os.path.join(WORK, f))
            except OSError: pass
    os.environ.update(VVL)
