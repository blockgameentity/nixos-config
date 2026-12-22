# One CI job in a Windows clone, from the job disk job.ps1 unpacked: address (10.203.N),
# jit (the runner's JIT config) and the runner archive. The clone powers off when this
# returns (docs/windows-ci.md).
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$j = $PSScriptRoot
$address = (Get-Content "$j\address" -Raw).Trim()
$if = (Get-NetAdapter | Where-Object Status -eq Up | Select-Object -First 1).ifIndex
Set-NetIPInterface -InterfaceIndex $if -Dhcp Disabled
New-NetIPAddress -InterfaceIndex $if -IPAddress "$address.2" -PrefixLength 30 -DefaultGateway "$address.1" | Out-Null
Set-DnsClientServerAddress -InterfaceIndex $if -ServerAddresses 1.1.1.1, 1.0.0.1
$r = 'C:\actions-runner'
New-Item $r -ItemType Directory -Force | Out-Null
& "$env:windir\System32\tar.exe" -xf "$j\runner.tar.gz" -C $r   # bsdtar reads the .zip too
$jit = (Get-Content "$j\jit" -Raw).Trim()
Remove-Item $j\* -Force
for ($i = 0; $i -lt 60 -and -not (Resolve-DnsName github.com -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
# On PATH as on GitHub's image; ring, for one, compiles its ARM64 code with it.
$env:Path += ";${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\BuildTools\VC\Tools\Llvm\x64\bin"
Set-Location $r
& .\bin\Runner.Listener.exe run --jitconfig $jit
