# apply-windows.ps1: install everything apps.nix declares that is missing.
# Re-runnable: winget configure skips what is in place, Scoop and the pinned
# installers are checked before anything is downloaded. It uninstalls only what
# apps.nix lists under `remove`; anything else undeclared is for
# windows-drift.ps1 to report and for you to decide.
#
# Run from a normal (non-elevated) PowerShell:
#   powershell -ExecutionPolicy Bypass -File apply-windows.ps1 [-Skip winget,scoop,direct,remove]

param(
    [ValidateSet('winget', 'scoop', 'direct', 'remove')]
    [string[]]$Skip = @()
)

$failures = New-Object System.Collections.Generic.List[string]

# Scoop refuses to run elevated, and Spotify's installer exits when it is; the
# machine-wide winget units elevate themselves (one UAC prompt), as do the
# pinned installers marked elevated.
if (Test-Elevated) {
    Write-Error 'Run this from a non-elevated PowerShell; it asks for elevation where an install needs it.'
    exit 1
}

# --- Tiers 1-2: winget configure ---------------------------------------------
if ($Skip -notcontains 'winget') {
    Write-Host '== winget configure' -ForegroundColor Cyan
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        $failures.Add('winget missing: install or update "App Installer" (Store ID 9NBLGGH4NNS1), then re-run')
    } else {
        # A local copy: winget configure is happier with a plain path than with
        # a \\wsl.localhost share, and the file must exist for the whole run.
        $dsc = Join-Path $env:TEMP 'windows-apps.configuration.winget'
        [IO.File]::WriteAllText($dsc, $DscText, (New-Object Text.UTF8Encoding $false))
        winget configure --file $dsc --accept-configuration-agreements --disable-interactivity
        if ($LASTEXITCODE -ne 0) { $failures.Add("winget configure exited with $LASTEXITCODE (see the unit list above)") }
    }
    # Pick up what the installers just added to PATH (Git for Scoop below).
    $env:PATH = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' +
        [Environment]::GetEnvironmentVariable('Path', 'User')
}

# --- Tier 3: Scoop -----------------------------------------------------------
if ($Skip -notcontains 'scoop') {
    Write-Host '== Scoop' -ForegroundColor Cyan
    if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
        # Scoop's documented per-user install; needs RemoteSigned for its shims.
        Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force
        Invoke-RestMethod -Uri 'https://get.scoop.sh' | Invoke-Expression
        $env:PATH = "$ScoopRoot\shims;$env:PATH"
    }
    # Buckets are git clones, made with Git for Windows from the winget step:
    # Scoop's own git is on the removal list.
    $haveGit = [bool](Get-Command git -ErrorAction SilentlyContinue)
    if (-not $haveGit) { $failures.Add('git not on PATH (Git.Git from the winget step); Scoop buckets not added') }
    foreach ($bucket in $Manifest.scoopBuckets.PSObject.Properties) {
        if ($haveGit -and -not (Test-Path "$ScoopRoot\buckets\$($bucket.Name)")) {
            scoop bucket add $bucket.Name $bucket.Value
        }
    }
    foreach ($app in $Manifest.apps | Where-Object source -eq 'scoop') {
        if (Test-Path "$ScoopRoot\apps\$($app.scoopName)\current") { continue }
        scoop install $app.id
        if (-not (Test-Path "$ScoopRoot\apps\$($app.scoopName)\current")) { $failures.Add("scoop install $($app.id) failed") }
    }
}

# --- Tier 5: pinned installers -----------------------------------------------
if ($Skip -notcontains 'direct') {
    Write-Host '== Pinned installers' -ForegroundColor Cyan
    $inventory = Get-InstalledInventory
    foreach ($app in $Manifest.apps | Where-Object source -eq 'direct') {
        if (@(Find-App $app $inventory).Count -gt 0) {
            Write-Host "  $($app.name): installed"
            continue
        }
        $file = Join-Path $env:TEMP ([IO.Path]::GetFileName(([Uri]$app.url).AbsolutePath))
        Write-Host "  $($app.name): downloading $($app.url)"
        try {
            Invoke-WebRequest -Uri $app.url -OutFile $file -UseBasicParsing -ErrorAction Stop
        } catch {
            $failures.Add("$($app.name): download failed: $($_.Exception.Message)")
            continue
        }
        $hash = (Get-FileHash -Algorithm SHA256 -Path $file).Hash
        if ($hash -ne $app.sha256) {
            Remove-Item $file -Force
            $failures.Add("$($app.name): SHA-256 $hash does not match the pinned $($app.sha256); not run")
            continue
        }
        if ($file -like '*.msi') {
            $exe = 'msiexec.exe'
            $arguments = "/i `"$file`" /qn /norestart $($app.args)"
        } else {
            $exe = $file
            $arguments = $app.args
        }
        $start = @{ FilePath = $exe; Wait = $true; PassThru = $true }
        if ($arguments) { $start.ArgumentList = $arguments }
        if ($app.elevated) { $start.Verb = 'RunAs' }
        $proc = Start-Process @start
        # 3010: success, reboot required.
        if ($proc.ExitCode -notin 0, 3010) { $failures.Add("$($app.name): installer exited with $($proc.ExitCode)") }
        Remove-Item $file -Force -ErrorAction SilentlyContinue
    }
}

# --- Removals ----------------------------------------------------------------
# apps.nix `remove`. Scoop apps run as the user; the registry entries are MSI
# products, uninstalled together by one elevated PowerShell (one UAC prompt).
if ($Skip -notcontains 'remove') {
    Write-Host '== Removals' -ForegroundColor Cyan
    $inventory = Get-InstalledInventory
    if (Get-Command scoop -ErrorAction SilentlyContinue) {
        foreach ($app in $Manifest.remove | Where-Object source -eq 'scoop') {
            if (@(Find-App $app $inventory).Count -eq 0) { continue }
            if ($app.scoopName -eq 'git' -and -not (Get-Command git -All -ErrorAction SilentlyContinue | Where-Object Source -notlike "$ScoopRoot\*")) {
                $failures.Add('Scoop git kept: no other git on PATH yet (Git.Git from the winget step)')
                continue
            }
            Write-Host "  scoop uninstall $($app.scoopName): $($app.note)"
            scoop uninstall $app.scoopName
        }
    }
    $products = New-Object System.Collections.Generic.List[string]
    foreach ($app in $Manifest.remove | Where-Object source -eq 'registry') {
        foreach ($hit in @(Find-App $app $inventory)) {
            if ($hit.Key -match '^\{[0-9A-Fa-f-]{36}\}$') {
                Write-Host "  msiexec /x $($hit.Key): $($hit.Name) ($($app.note))"
                $products.Add($hit.Key)
            } else {
                $failures.Add("$($hit.Name): not an MSI product; uninstall it from Settings > Apps")
            }
        }
    }
    if ($products.Count -gt 0) {
        # 1605: already gone; 3010: removed, reboot pending.
        $helper = Join-Path $env:TEMP 'windows-apps-remove.ps1'
        $helperText = @'
foreach ($product in $args) {
    $p = Start-Process msiexec.exe -ArgumentList "/x $product /qn /norestart" -Wait -PassThru
    if ($p.ExitCode -notin 0, 1605, 3010) { Write-Host "msiexec /x $product exited with $($p.ExitCode)" }
}
'@
        [IO.File]::WriteAllText($helper, $helperText, (New-Object Text.UTF8Encoding $false))
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$helper`"") + $products
        Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList $arguments
        Remove-Item $helper -Force -ErrorAction SilentlyContinue
    }
    # Whatever is still there failed (or the UAC prompt was declined).
    $inventory = Get-InstalledInventory
    foreach ($app in $Manifest.remove) {
        foreach ($hit in @(Find-App $app $inventory)) { $failures.Add("$($hit.Name): still installed after removal") }
    }
}

# --- Tier 6: manual ----------------------------------------------------------
Write-Host '== Manual installs (declared, not automated)' -ForegroundColor Cyan
$inventory = Get-InstalledInventory
foreach ($app in $Manifest.apps | Where-Object source -eq 'manual') {
    $state = if (@(Find-App $app $inventory).Count -gt 0) { 'installed' } else { 'MISSING  ' }
    Write-Host "  $state $($app.name): $($app.note)"
}

if ($failures.Count -gt 0) {
    Write-Host '== Failures' -ForegroundColor Red
    $failures | ForEach-Object { Write-Host "  $_" }
    exit 1
}
Write-Host 'Done. windows-drift.ps1 shows what is installed but not declared.' -ForegroundColor Green
