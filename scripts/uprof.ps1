# uprof.ps1 - profile a running emulator with AMD uProf and fold the report into source terms
#
#   .\scripts\uprof.ps1 -Name NAME [-Proc b2r] [-Config tbp] [-Seconds 90] [-Top 30]
#   .\scripts\uprof.ps1 -Name NAME -ReportOnly         (report the session in build\run\uprof\NAME again)
#
# Attaches AMDuProfCLI to the first process whose name starts with -Proc, collects -Config
# (tbp, assess, assess_ext, branch, data_access, inst_access, ...) for -Seconds, writes the
# detailed report to build\run\uprof\NAME\detail.csv (the 1000 hottest functions: uProf's own cutoff is
# 10) and the folded summary (tools\uprof_lines.py, every event column) to
# build\run\uprof\NAME\summary.txt.  uProf's own --help waits for a key, so everything runs with stdin
# from NUL.
#
# uProf 5.3's report generator asserts on r3k\r3k.asm (gtString::lineNumberFromCharacterIndex)
# and then leaves its functions - r3k_fused, r3k_fpu_op - out of the detail altogether.  With
# the file out of reach it reports every line anyway (from the PDB, "SOURCE FILE NOT FOUND"), and
# uprof_lines.py reads the text itself: so the files in -Hide are renamed while the report runs.
param([Parameter(Mandatory)][string]$Name, [string]$Proc = "b2r", [string]$Config = "tbp",
      [int]$Seconds = 90, [int]$Top = 30, [switch]$ReportOnly, [string[]]$Hide = @("r3k\r3k.asm"))
$cli = "C:\Program Files\AMD\AMDuProf\bin\AMDuProfCLI.exe"
$root = Split-Path $PSScriptRoot
$out = Join-Path $root "build\run\uprof\$Name"
if (-not $ReportOnly) {
    Remove-Item -Recurse -Force $out -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $out | Out-Null
    $p = Get-Process | Where-Object { $_.ProcessName -like "$Proc*" } | Select-Object -First 1
    if (-not $p) { throw "no process $Proc*" }
    cmd /c """$cli"" collect --config $Config --pid $($p.Id) --duration $Seconds -o ""$out"" > ""$out\collect.txt"" 2>&1 < NUL"
}
$session = (Get-ChildItem $out -Directory | Select-Object -First 1).FullName
$hidden = @()
try {
    foreach ($h in $Hide) {
        $f = Join-Path $root $h
        if (Test-Path $f) { Rename-Item $f "$f.uprof-hidden"; $hidden += $f }
    }
    cmd /c """$cli"" report -i ""$session"" --detail --disasm --cutoff 1000 --report-output ""$out\detail.csv"" > ""$out\report.txt"" 2>&1 < NUL"
} finally {
    foreach ($f in $hidden) { Rename-Item "$f.uprof-hidden" (Split-Path $f -Leaf) }
}
$tool = Join-Path $root "tools\uprof_lines.py"
cmd /c "python ""$tool"" ""$out\detail.csv"" --events --top $Top > ""$out\summary.txt"""   # (UTF-8, not UTF-16)
Get-Content "$out\summary.txt"
