# Shared by apply-windows.ps1 and windows-drift.ps1 (default.nix prepends it,
# after $Manifest and $DscText). Windows PowerShell 5.1 syntax throughout: a
# fresh install has nothing newer until the winget step brings PowerShell 7.
# Keep these files and the names/notes in apps.nix ASCII: 5.1 reads a UTF-8
# file without a BOM as ANSI.

$ProgressPreference = 'SilentlyContinue' # Invoke-WebRequest is 10x slower with the bar
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ScoopRoot = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $HOME 'scoop' }

function Test-Elevated {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Everything installed, as { Source; Key; Name; Version }: both Uninstall views
# of HKLM plus HKCU (what Settings > Apps lists), AppX packages, Scoop apps.
# Hidden components, updates and patches are skipped, like Settings does.
function Get-InstalledInventory {
    $items = New-Object System.Collections.Generic.List[object]
    $roots = @(
        @('HKLM', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'),
        @('HKLM32', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'),
        @('HKCU', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall')
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root[1])) { continue }
        foreach ($key in Get-ChildItem $root[1] -ErrorAction SilentlyContinue) {
            $p = Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue
            if (-not $p -or -not $p.DisplayName) { continue }
            if ($p.SystemComponent -eq 1 -or $p.ParentKeyName -or $p.ReleaseType) { continue }
            $items.Add([pscustomobject]@{
                    Source = $root[0]; Key = $key.PSChildName
                    Name = $p.DisplayName; Version = $p.DisplayVersion
                })
        }
    }
    try {
        # Frameworks and system-signed packages are Windows itself.
        Get-AppxPackage -ErrorAction Stop |
            Where-Object { -not $_.IsFramework -and -not $_.NonRemovable -and $_.SignatureKind -ne 'System' } |
            ForEach-Object {
                $items.Add([pscustomobject]@{
                        Source = 'AppX'; Key = $_.PackageFamilyName
                        Name = $_.Name; Version = [string]$_.Version
                    })
            }
    } catch {
        Write-Warning "AppX packages not listed ($($_.Exception.Message)); in PowerShell 7 run: Import-Module Appx -UseWindowsPowerShell"
    }
    if (Test-Path "$ScoopRoot\apps") {
        Get-ChildItem "$ScoopRoot\apps" -Directory | Where-Object Name -ne 'scoop' | ForEach-Object {
            $items.Add([pscustomobject]@{ Source = 'Scoop'; Key = $_.Name; Name = $_.Name; Version = '' })
        }
    }
    $items
}

function Test-AnyMatch([string]$Text, $Patterns) {
    foreach ($p in $Patterns) { if ($Text -match $p) { return $true } }
    $false
}

# The inventory items that belong to a declared app (empty when missing).
function Find-App($App, $Inventory) {
    $hits = @()
    if ($App.source -eq 'scoop') {
        $hits = @($Inventory | Where-Object { $_.Source -eq 'Scoop' -and $_.Name -eq $App.scoopName })
    } else {
        $hits = @($Inventory | Where-Object { $_.Source -ne 'Scoop' -and (Test-AnyMatch $_.Name $App.detect) })
    }
    foreach ($path in $App.paths) {
        $expanded = [Environment]::ExpandEnvironmentVariables($path)
        if (Test-Path $expanded) {
            $hits += [pscustomobject]@{ Source = 'Path'; Key = $expanded; Name = $expanded; Version = '' }
        }
    }
    $hits
}

function Get-AppLabel($App) {
    $id = if ($App.id) { " ($($App.id))" } else { '' }
    "[$($App.source)] $($App.name)$id"
}
