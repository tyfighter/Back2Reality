"""
specwatch.py - stamp a guest's benchmark markers with host time.

    python tools/specwatch.py CONSOLE OUT [--from-end] [--timeout S] [--proc NAME]

Follows a tools/drive.py console transcript (build/run/drive_console_TAG.txt) and writes to OUT one
line per marker the guest prints (tools/spec95/runall.sh): "SPECBEG name", "SPECEND name ...",
"SPECALL" (which ends it), each with the host time it was seen, and per benchmark the host
seconds between its two markers.  Polls every 50 ms, so a stamp is late by at most that much
plus the console's own buffering.  --from-end ignores what the file holds already.

--proc NAME (2026-11-15): also the emulator process's own CPU time between the markers, from
QueryProcessCycleTime (TSC cycles its threads ran, every thread of it), as "cyc G" after the
seconds: a run's wall time counts whatever else the host was doing on the emulator's cores (Ty's
own programs: one build ran 099.go in 40.5 s and again in 52.0 s, pinned), its cycles don't.
They still count the guest's idle loop (the emulator runs it), and a slower clock.
"""
import argparse, ctypes, ctypes.wintypes as W, os, re, sys, time


class Proc:
    """QueryProcessCycleTime of the first process named NAME (found when it exists)."""
    def __init__(self, name):
        self.name = name.lower() if name else None
        self.h = None
        self.k = ctypes.WinDLL('kernel32', use_last_error=True)
        self.k.OpenProcess.restype = W.HANDLE
        self.k.CreateToolhelp32Snapshot.restype = W.HANDLE

    def find(self):
        class PE(ctypes.Structure):
            _fields_ = [('dwSize', W.DWORD), ('cntUsage', W.DWORD), ('th32ProcessID', W.DWORD),
                        ('th32DefaultHeapID', ctypes.c_size_t), ('th32ModuleID', W.DWORD),
                        ('cntThreads', W.DWORD), ('th32ParentProcessID', W.DWORD),
                        ('pcPriClassBase', ctypes.c_long), ('dwFlags', W.DWORD),
                        ('szExeFile', ctypes.c_char * 260)]
        snap = self.k.CreateToolhelp32Snapshot(2, 0)          # TH32CS_SNAPPROCESS
        pe = PE()
        pe.dwSize = ctypes.sizeof(PE)
        ok = self.k.Process32First(snap, ctypes.byref(pe))
        while ok:
            if pe.szExeFile.decode('latin-1').lower() in (self.name, self.name + '.exe'):
                self.h = self.k.OpenProcess(0x1000, False, pe.th32ProcessID)   # QUERY_LIMITED_INFORMATION
                break
            ok = self.k.Process32Next(snap, ctypes.byref(pe))
        self.k.CloseHandle(snap)

    def cycles(self):
        if not self.name:
            return None
        if not self.h:
            self.find()
            if not self.h:
                return None
        c = ctypes.c_ulonglong(0)
        if not self.k.QueryProcessCycleTime(self.h, ctypes.byref(c)):
            return None
        return c.value

ap = argparse.ArgumentParser()
ap.add_argument('console')
ap.add_argument('out')
ap.add_argument('--from-end', action='store_true')
ap.add_argument('--timeout', type=float, default=7 * 24 * 3600)
ap.add_argument('--proc', help='the emulator process\'s name: its CPU cycles per benchmark too')
a = ap.parse_args()
P = Proc(a.proc)
begc = {}

pos = os.path.getsize(a.console) if a.from_end else 0
buf = ''
beg = {}
t0 = time.time()
with open(a.out, 'a', encoding='utf-8') as out:
    out.write('# specwatch %s from byte %d at %.3f\n' % (a.console, pos, t0))
    out.flush()
    while time.time() - t0 < a.timeout:
        with open(a.console, 'rb') as f:
            f.seek(pos)
            new = f.read()
        if not new:
            time.sleep(0.05)
            continue
        now = time.time()
        pos += len(new)
        buf += new.decode('latin-1').replace('\r', '')
        lines = buf.split('\n')
        buf = lines.pop()
        for l in lines:
            m = re.match(r'(SPECBEG|SPECEND|SPECALL)\b ?(\S*)(.*)$', l.strip())
            if not m:
                continue
            kind, name, rest = m.groups()
            if kind == 'SPECBEG':
                beg[name] = now
                begc[name] = P.cycles()
                out.write('%.3f BEG %s\n' % (now, name))
            elif kind == 'SPECEND':
                d = now - beg.get(name, now)
                c1, c0 = P.cycles(), begc.get(name)
                cyc = ' cyc %.3f G' % ((c1 - c0) / 1e9) if c1 is not None and c0 is not None else ''
                out.write('%.3f END %s %.3f s%s%s\n' % (now, name, d, cyc, rest))
            else:
                out.write('%.3f ALL\n' % now)
                out.flush()
                sys.exit(0)
            out.flush()
