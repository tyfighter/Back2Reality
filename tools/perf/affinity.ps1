# affinity.ps1 -Name PROCESS -Mask HEX [-Again S]: once the process is running, hold it to the logical
# processors in Mask (Process.ProcessorAffinity, every thread of it, new ones too), for placement
# experiments without a code change: tools/perf/run.sh's PERF_AFFINITY (docs/perf-ledger.md).
# Waits up to a minute for the process; prints what it did.  -Again S sets it once more S seconds
# later: -M's own placement (sys/mt.asm mt_place) sets the process's mask when the CPU threads start.
# On this host (Ryzen 9 9950X3D) logical processors 2n and 2n+1 are one core's two threads, and
# 0-15 are the CCD with the 96 MB L3.  sys/mt.asm mt_place picks it, one logical processor of each
# core (mask 0x5555), before the pipe thread starts (-H) and when -M's threads start, unless the
# process's mask is already the user's own; an IP17 run doesn't call it (host/b2r.asm), so its
# runs are held from outside (0x55550000, the other CCD).
param([string]$Name, [string]$Mask, [int]$Again = 0)
for ($i = 0; $i -lt 240; $i++) {
  $p = Get-Process -Name $Name -ErrorAction SilentlyContinue
  if ($p) {
    $p.ProcessorAffinity = [IntPtr][Convert]::ToInt64($Mask, 16)
    "affinity 0x$Mask set on $Name"
    if ($Again -gt 0) {
      Start-Sleep -Seconds $Again
      $p = Get-Process -Name $Name -ErrorAction SilentlyContinue
      if ($p) { $p.ProcessorAffinity = [IntPtr][Convert]::ToInt64($Mask, 16); "affinity 0x$Mask set again on $Name after $Again s" }
    }
    exit 0
  }
  Start-Sleep -Milliseconds 250
}
"affinity: no process $Name"
exit 1
