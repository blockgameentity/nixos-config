# Turns a fresh Windows into the golden CI image, then powers off (docs/windows-ci.md).
# Runs once, as Administrator, from the configuration CD. Progress goes to COM1, which
# build.sh writes to a file; the last line is "desu-ci: OK" or "desu-ci: FAILED ...".
param([Parameter(Mandatory)][string]$Password)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'
$com = New-Object IO.Ports.SerialPort COM1, 115200
$com.Open()
function Say($m) { $com.WriteLine("desu-ci: $m") }
function Run($file, $arguments, $ok = @(0, 3010)) {
  $p = Start-Process $file -ArgumentList $arguments -Wait -PassThru
  if ($p.ExitCode -notin $ok) { throw "$file exited $($p.ExitCode)" }
}
try {
  Say "setup on $((Get-CimInstance Win32_OperatingSystem).Caption)"
  Get-ChildItem "$PSScriptRoot\drivers" -Recurse -Filter *.inf | ForEach-Object {
    pnputil /add-driver $_.FullName /install | Out-Null
  }
  for ($i = 0; -not (Test-NetConnection github.com -Port 443 -InformationLevel Quiet); $i++) {
    if ($i -gt 30) { throw 'no network' }
    Start-Sleep 5
  }
  Say 'network up'

  # A clone lives for one job: no updates, indexing, sleep or prompts.
  foreach ($n in 'wuauserv', 'UsoSvc', 'WSearch', 'SysMain', 'DiagTrack') {
    if (Get-Service $n -ErrorAction SilentlyContinue) {
      Stop-Service $n -Force -ErrorAction SilentlyContinue
      Set-Service $n -StartupType Disabled
    }
  }
  powercfg /hibernate off
  powercfg /setactive SCHEME_MIN
  $reg = 'HKLM:\SYSTEM\CurrentControlSet\Control'
  Set-ItemProperty "$reg\FileSystem" LongPathsEnabled 1 -Type DWord
  Set-ItemProperty "$reg\TimeZoneInformation" RealTimeIsUniversal 1 -Type DWord
  Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' EnableLUA 0 -Type DWord
  New-Item 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -Force |
    New-ItemProperty -Name AllowDevelopmentWithoutDevLicense -Value 1 -PropertyType DWord -Force | Out-Null
  Set-LocalUser runner -PasswordNeverExpires $true

  Say 'installing the package manager and tools'
  Invoke-WebRequest https://community.chocolatey.org/install.ps1 -OutFile "$env:TEMP\choco.ps1" -UseBasicParsing
  if ((Get-AuthenticodeSignature "$env:TEMP\choco.ps1").Status -ne 'Valid') { throw 'the Chocolatey installer is not signed' }
  & "$env:TEMP\choco.ps1" | Out-Null
  $choco = "$env:ProgramData\chocolatey\bin\choco.exe"
  foreach ($p in 'git', 'pwsh', '7zip', 'cmake', 'python', 'nodejs-lts') {
    Say "choco $p"
    $extra = if ($p -eq 'cmake') { '--installargs "ADD_CMAKE_TO_PATH=System"' } else { '' }
    Run $choco "install $p -y --no-progress $extra"
  }

  Say 'Visual Studio Build Tools (x64 and ARM64)'
  $vs = "$env:TEMP\vs_buildtools.exe"
  Invoke-WebRequest https://aka.ms/vs/17/release/vs_buildtools.exe -OutFile $vs -UseBasicParsing
  if ((Get-AuthenticodeSignature $vs).Status -ne 'Valid') { throw 'vs_buildtools.exe is not signed' }
  Run $vs ('--quiet --wait --norestart --nocache --add Microsoft.VisualStudio.Workload.VCTools ' +
    '--includeRecommended --add Microsoft.VisualStudio.Component.VC.Tools.ARM64 ' +
    '--add Microsoft.VisualStudio.Component.VC.Llvm.Clang --add Microsoft.VisualStudio.Component.VC.Llvm.ClangToolset')

  # `shell: bash` must find Git's bash, as on GitHub's image.
  $path = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  [Environment]::SetEnvironmentVariable('Path', "C:\Program Files\Git\bin;$path;C:\Program Files\Git\usr\bin", 'Machine')
  $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  foreach ($c in 'bash', 'git', 'pwsh', '7z', 'cmake', 'python', 'node') { Say "$c = $((Get-Command $c).Source)" }
  $where = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
  $vc = & $where -products * -latest -property installationPath
  foreach ($a in 'x64', 'arm64') {
    if (-not (Get-Item "$vc\VC\Tools\MSVC\*\bin\Hostx64\$a\cl.exe")) { throw "no $a compiler" }
  }
  Say "MSVC in $vc"

  New-Item C:\DesuCI -ItemType Directory -Force | Out-Null
  Copy-Item "$PSScriptRoot\job.ps1" C:\DesuCI\job.ps1
  $action = New-ScheduledTaskAction powershell.exe '-NoProfile -ExecutionPolicy Bypass -File C:\DesuCI\job.ps1'
  $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit 0 -Priority 4 -AllowStartIfOnBatteries
  Register-ScheduledTask desu-ci-job -Action $action -Trigger (New-ScheduledTaskTrigger -AtStartup) `
    -Settings $settings -User runner -Password $Password -RunLevel Highest | Out-Null

  # The answer file and the logon entry hold the password.
  Remove-Item C:\Windows\Panther\unattend.xml, C:\Windows\System32\Sysprep\unattend.xml -Force -ErrorAction SilentlyContinue
  $logon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
  Set-ItemProperty $logon AutoAdminLogon 0
  Remove-ItemProperty $logon DefaultPassword -ErrorAction SilentlyContinue
  Remove-Item "$env:TEMP\*", C:\Windows\Temp\*, "$env:ProgramData\chocolatey\lib-bad" -Recurse -Force -ErrorAction SilentlyContinue
  # Builds write thousands of small files, and a clone is thrown away after its job. On
  # Windows Server, Defender is a feature that can be removed; it goes with the next boot.
  Say 'removing the antivirus feature'
  Uninstall-WindowsFeature Windows-Defender | Out-Null
  Say 'component cleanup'
  dism /online /cleanup-image /startcomponentcleanup /resetbase | Out-Null
  Optimize-Volume -DriveLetter C -ReTrim
  Say 'OK'
} catch {
  Say "FAILED $_ at $($_.InvocationInfo.ScriptLineNumber)"
}
$com.Close()
Stop-Computer -Force
