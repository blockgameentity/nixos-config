# windows-drift.ps1: compare what is installed with apps.nix. Reports only; it
# never installs or removes. Exit code 0 = no drift, 1 = drift.
#
#   (a) installed but undeclared: in the Uninstall keys, AppX or Scoop, not
#       claimed by any declared app and not on the ignore list. Either declare
#       it in apps.nix or uninstall it.
#   (b) declared but missing: apply-windows.ps1 installs these (tier 6: by hand).
#   (c) marked for removal but still installed: apply-windows.ps1 removes these.
#
# Uses the registry rather than `winget list`: winget only sees what it can
# correlate, and Scoop and pinned installers are not winget's at all. When the
# Microsoft.WinGet.Client module is present, its package IDs also count as
# "installed" for the winget/msstore apps, for installs that renamed themselves.

$inventory = @(Get-InstalledInventory)

$wingetIds = @{}
if (Get-Module -ListAvailable Microsoft.WinGet.Client) {
    try {
        Import-Module Microsoft.WinGet.Client -ErrorAction Stop
        Get-WinGetPackage -ErrorAction Stop | ForEach-Object { $wingetIds[$_.Id] = $true }
    } catch {
        Write-Warning "Get-WinGetPackage failed ($($_.Exception.Message)); using the registry only"
    }
}

$claimed = @{}
$missing = New-Object System.Collections.Generic.List[object]
$present = 0
foreach ($app in $Manifest.apps) {
    $hits = @(Find-App $app $inventory)
    foreach ($hit in $hits) { $claimed["$($hit.Source)|$($hit.Key)"] = $true }
    $viaWinget = $app.source -in 'winget', 'msstore' -and $wingetIds.ContainsKey($app.id)
    if ($hits.Count -gt 0 -or $viaWinget) { $present++ } else { $missing.Add($app) }
}

$toRemove = New-Object System.Collections.Generic.List[object]
foreach ($app in $Manifest.remove) {
    foreach ($hit in @(Find-App $app $inventory)) {
        $claimed["$($hit.Source)|$($hit.Key)"] = $true
        $toRemove.Add($hit)
    }
}

$undeclared = @($inventory | Where-Object {
        -not $claimed.ContainsKey("$($_.Source)|$($_.Key)") -and
        -not (Test-AnyMatch $_.Name $Manifest.ignore) -and
        -not (Test-AnyMatch $_.Key $Manifest.ignoreKeys)
    } | Sort-Object Source, Name)

Write-Host "Declared apps present: $present of $(@($Manifest.apps).Count)"

Write-Host ''
Write-Host "Installed but undeclared ($($undeclared.Count)):" -ForegroundColor Yellow
foreach ($item in $undeclared) {
    $version = if ($item.Version) { " $($item.Version)" } else { '' }
    Write-Host ("  [{0}] {1}{2}" -f $item.Source, $item.Name, $version)
}

Write-Host ''
Write-Host "Declared but missing ($($missing.Count)):" -ForegroundColor Yellow
foreach ($app in $missing | Sort-Object source, name) {
    $note = if ($app.source -eq 'manual') { " - $($app.note)" } else { '' }
    Write-Host "  $(Get-AppLabel $app)$note"
}

Write-Host ''
Write-Host "Marked for removal, still installed ($($toRemove.Count)):" -ForegroundColor Yellow
foreach ($item in $toRemove | Sort-Object Source, Name) {
    Write-Host ("  [{0}] {1}" -f $item.Source, $item.Name)
}

if ($undeclared.Count -gt 0 -or $missing.Count -gt 0 -or $toRemove.Count -gt 0) { exit 1 }
exit 0
