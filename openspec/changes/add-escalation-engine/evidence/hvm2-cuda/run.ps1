# Runs <exe> N times, one at a time. Refuses to start with under 7 GB of GPU memory free, kills a run that hangs.
param([string]$Exe, [int]$Runs = 1, [int]$LimitSec = 60)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
for ($i = 1; $i -le $Runs; $i++) {
  $q = (nvidia-smi --query-gpu=memory.free,utilization.gpu --format=csv,noheader,nounits) -split ','
  $free = [int]$q[0]
  if ($free -lt 7168) { [Console]::Error.WriteLine("Only $free MiB of GPU memory are free, 7168 needed."); exit 3 }
  $si = New-Object Diagnostics.ProcessStartInfo (Join-Path $PSScriptRoot "$Exe.exe")
  $si.UseShellExecute = $false; $si.RedirectStandardOutput = $true; $si.RedirectStandardError = $true
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $p = [Diagnostics.Process]::Start($si)
  $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit($LimitSec * 1000)) { $p.Kill(); [Console]::Error.WriteLine("Killed after $LimitSec s."); $out.Result; $err.Result; exit 4 }
  $ms = $sw.Elapsed.TotalMilliseconds
  $out.Result.TrimEnd()
  if ($err.Result) { [Console]::Error.WriteLine($err.Result.TrimEnd()) }
  "- WALL: {0:F0}ms (exit {1}, {2} MiB free and GPU {3}% busy before)" -f $ms, $p.ExitCode, $free, $q[1].Trim()
  if ($p.ExitCode -ne 0) { exit $p.ExitCode }
}
