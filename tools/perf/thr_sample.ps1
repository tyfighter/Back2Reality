# thr_sample.ps1 -Name PROCESS -Out FILE: every 5 s, each thread's CPU time (and the GPU's
# utilisation) for a running emulator, until it exits.  Read-only: it only queries.
#
# Two CPU times a thread, in ms (cyc_ms since 2026-11-26):
#   cyc_ms  its cycle count (QueryThreadCycleTime: the processor's time-stamp counter, added up at
#           every switch to and from the thread) over the counter's rate.  The rate is measured here
#           at the start, by spinning (the "# cycles a second" line).  On this host the counter runs
#           at a fixed 4.3 GHz whatever the cores' clocks do, so this is the thread's time on a core.
#           The reports (report.py, report62.py) use it when it is there.
#   cpu_ms  Windows' thread times (TotalProcessorTime), the only column before.  Windows charges them
#           a clock tick at a time to the thread running at the tick: a test on 2026-11-26 read whole
#           15.625 ms steps (0, 15.6, 31.3, 109.4 ms where the cycle counts said 0.8, 10.6, 27.5,
#           109.9).  Over many ticks that is a fair sample, unless the threads keep step with the
#           ticks: with the waker (host/b2r.asm wake_start) whole windows came out from a tenth
#           to twice the real work on the Crimson, and up to 30% low without it (docs/ip17.md
#           "Speed on the desktop").
param([string]$Name, [string]$Out)
$rate = 0.0
try {
  Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ThrCyc {
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenThread(uint access, bool inherit, uint id);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool QueryThreadCycleTime(IntPtr thread, out ulong cycles);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentThread();
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
  public static long Of(int id) {                 // a thread's cycles, -1 if it can't be opened (gone)
    IntPtr h = OpenThread(0x0800, false, (uint)id);  // THREAD_QUERY_LIMITED_INFORMATION
    if (h == IntPtr.Zero) return -1;
    ulong c; bool ok = QueryThreadCycleTime(h, out c);
    CloseHandle(h);
    return ok ? (long)c : -1;
  }
  public static long Mine() { ulong c; return QueryThreadCycleTime(GetCurrentThread(), out c) ? (long)c : -1; }
}
"@
  # The counter's rate: this thread spins 100 ms, three times, and the highest count a second wins.
  # The stopwatch starts before the first read and is read after the second, so a spin can only come
  # out low (another thread taking the core), never high.  A first spin, not counted, gets PowerShell's
  # first-call costs out of the way: counted, they made a test's first spin 1.5% high.
  $w = [Diagnostics.Stopwatch]::StartNew(); $null = [ThrCyc]::Mine()
  while ($w.ElapsedMilliseconds -lt 20) { }
  for ($k = 0; $k -lt 3; $k++) {
    $w = [Diagnostics.Stopwatch]::StartNew()
    $c0 = [ThrCyc]::Mine()
    while ($w.ElapsedMilliseconds -lt 100) { }
    $c1 = [ThrCyc]::Mine()
    $r = ($c1 - $c0) / $w.Elapsed.TotalSeconds
    if ($c0 -ge 0 -and $r -gt $rate) { $rate = $r }
  }
} catch { $rate = 0.0 }
$p = $null
for ($i = 0; $i -lt 240 -and -not $p; $i++) {
  $p = Get-Process -Name $Name -ErrorAction SilentlyContinue
  if (-not $p) { Start-Sleep -Milliseconds 500 }
}
if (-not $p) { "no process $Name" | Out-File -Encoding ascii $Out; exit 1 }
"t_ms,tid,start_ticks,cpu_ms,gpu_pct,cyc_ms" | Out-File -Encoding ascii $Out
if ($rate -gt 0) {
  "# cycles a second {0:F0} (measured by spinning; cyc_ms = a thread's cycles * 1000 / that)" -f $rate | Out-File -Encoding ascii -Append $Out
} else {
  "# no cycle counts (Add-Type or QueryThreadCycleTime failed): cyc_ms empty, the reports use cpu_ms" | Out-File -Encoding ascii -Append $Out
}
while ($true) {
  $p = Get-Process -Name $Name -ErrorAction SilentlyContinue
  if (-not $p) { break }
  $t = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $g = ''
  try { $g = (& nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits | Select-Object -First 1).Trim() } catch {}
  $rows = foreach ($th in $p.Threads) {
    try {
      $cy = ''
      if ($rate -gt 0) {
        $c = [ThrCyc]::Of($th.Id)
        if ($c -ge 0) { $cy = [int64]($c * 1000.0 / $rate) }
      }
      "{0},{1},{2},{3},{4},{5}" -f $t, $th.Id, $th.StartTime.Ticks, [int64]$th.TotalProcessorTime.TotalMilliseconds, $g, $cy
    } catch {}
  }
  if ($rows) { $rows | Out-File -Encoding ascii -Append $Out }
  Start-Sleep -Seconds 5
}
