# Runs at every boot of the Windows image, as runner. A clone has a job disk: a raw tar
# whose first member is desu-ci-job/ (Desmonika src/vm.rs `disk`). Unpack it, run the
# host's run.ps1 and power off. Without a job disk (the golden VM) this does nothing.
$ErrorActionPreference = 'Stop'
$job = 'C:\DesuCI\job.tar'
foreach ($disk in Get-Disk) {
  $in = New-Object IO.FileStream "\\.\PhysicalDrive$($disk.Number)", Open, Read, ReadWrite
  $buf = New-Object byte[] (1MB)
  $n = $in.Read($buf, 0, $buf.Length)
  if ($n -ge 512 -and [Text.Encoding]::ASCII.GetString($buf, 0, 12) -eq 'desu-ci-job/') {
    $out = [IO.File]::Create($job)
    for ($left = $disk.Size; $n -gt 0; $n = $in.Read($buf, 0, [Math]::Min($buf.Length, $left))) {
      $out.Write($buf, 0, $n)
      $left -= $n
      if ($left -le 0) { break }
    }
    $out.Close(); $in.Close()
    try {
      & "$env:windir\System32\tar.exe" -xf $job -C C:\DesuCI
      Remove-Item $job
      & C:\DesuCI\desu-ci-job\run.ps1
    } finally {
      Stop-Computer -Force
    }
    return
  }
  $in.Close()
}
