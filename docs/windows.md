# Windows

## Windows-native config (from WSL)

`home/windows.nix` makes the native Windows programs match the NixOS machines and
the Mac. It takes their settings and Renai theme from the same Nix values
(`palette.nix`, `home/theme.nix`, `home/ghostty.nix`, `home/zed.nix`,
`home/shared.nix`, `home/firefox-renai.nix`). The Home Manager activation in the
NixOS-WSL host then copies the results to `C:\Users\<user>` through `/mnt/c`.
The files are copied, not symlinked, because Windows programs cannot follow a WSL
symlink into `/nix/store`.

### Updating

Edit the shared module (for example `palette.nix` or `home/ghostty.nix`), then run
`sudo nixos-rebuild switch` inside WSL. Restart the affected Windows program, or
reload noctty with Ctrl+Shift+, (comma). `.wslconfig` only takes effect after
`wsl --shutdown`, run from Windows.

If `/mnt/c/Users/<user>` does not exist (C: is not mounted, or the module is
evaluated on another host), activation prints a warning and copies nothing.
`home-manager switch --dry-run` (`DRY_RUN`) prints the copy commands without
running them.

### Options (`desu.windows.*`)

| Option | Default | Purpose |
| --- | --- | --- |
| `enable` | `false` | turn the copying on |
| `user` | `"desu"` | Windows account name. It is fixed so that evaluation stays pure and needs no interop. |
| `mountRoot` / `profileDir` | `/mnt` / `/mnt/c/Users/<user>` | `%USERPROFILE%` as seen from WSL |
| `distro` | `"NixOS"` | WSL distribution name used by the terminal profiles |
| `apps` | what the desktop's Windows has | which programs get config. `delta` and `gh` also decide whether the git config may call them. |
| `font` | `"JetBrainsMono NF"` | the Nerd Font under the family name Scoop's `jetbrainsmono-nf` registers |
| `windowsTerminal.makeDefault` | `true` | make the NixOS profile Windows Terminal's default |
| `powershellProfiles` | `Documents\PowerShell\Microsoft.PowerShell_profile.ps1` | the profiles that get the include line |
| `wslConfig` | mirrored networking, DNS tunnelling, gradual memory reclaim, sparse VHD | the contents of `.wslconfig`. Set it to `{}` to leave that file alone. |

Importing the module also imports `home/ghostty.nix` and `home/zed.nix`, with
`package = null`, so their settings exist without the Linux builds.

### What lands where

There are three ways a file can be written:

- **Owned:** the file is ours and is rewritten on every switch. Before the first
  overwrite, any existing content is copied to `<file>.hm-backup`. The same
  happens to content edited on Windows since the last switch. The hash of the last
  written version is kept in `~/.local/state/home-manager-windows`. If a
  `.hm-backup` already exists, a timestamped backup is made next to it.
- **Include:** the file belongs to you. A single include block is added once,
  found again by its marker, and the original is backed up to `.hm-backup` first.
  The file keeps its own line endings, and everything else in it is left alone.
- **Merge:** Nix keys are merged into the JSON on every switch, the way
  `programs.zed-editor` merges on Linux. Keys that only the program writes are
  kept. Merging drops comments, so the original is backed up once.

| App (`apps`) | Windows path | Policy | Content |
| --- | --- | --- | --- |
| noctty | `%LOCALAPPDATA%\noctty\config.ghostty`, `...\noctty\shaders\*.glsl` | owned | Ghostty settings, the font, and noctty profiles: NixOS (default, starts in the Linux home), then PowerShell 7, then cmd. The detected `wsl:NixOS` duplicate and the git-only SSH aliases are hidden. |
| windows-terminal | `%LOCALAPPDATA%\Microsoft\Windows Terminal\Fragments\Renai\renai.json` | owned | the `Renai` scheme and a `NixOS` profile (`wsl.exe -d NixOS --cd ~`) |
| windows-terminal | `...\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json` (also Preview and unpackaged, if present) | merge | sets `profiles.defaults` (scheme, font, bar cursor) and `defaultProfile`, and hides generated duplicate NixOS profiles. This step is needed because fragments cannot set global settings. |
| zed | `%APPDATA%\Zed\settings.json` | merge | `programs.zed-editor.userSettings` (the theme) |
| zed | `%APPDATA%\Zed\themes\renai.json` | owned | the Renai theme |
| git | `%USERPROFILE%\.config\git\home-manager.gitconfig` | owned | `programs.git` settings. Store paths become `delta` or `!gh auth git-credential` when those apps are listed and are dropped otherwise. Adds `credential.helper = manager` and `core.autocrlf = input`. |
| git | `%USERPROFILE%\.gitconfig` | include (prepended) | `[include] path = ~/.config/git/home-manager.gitconfig`, so your own entries below it win |
| openssh | `%USERPROFILE%\.ssh\home-manager.conf` | owned | `programs.ssh` hosts and defaults, without the `Control*` multiplexing options, which Windows OpenSSH does not support |
| openssh | `%USERPROFILE%\.ssh\config` | include (appended) | `Match all` + `Include home-manager.conf`, so your own hosts above it win |
| powershell | `%USERPROFILE%\.config\powershell\home-manager.ps1` | owned | `EZA_COLORS`, PSReadLine colours from the palette, a `bat cache --build` when bat's themes change, and the starship/zoxide init only if the profile has not run it |
| powershell | each of `powershellProfiles` | include (appended) | dot-sources the script above if it exists |
| starship | `%USERPROFILE%\.config\starship.toml` | owned | `home/files/starship.toml` |
| lig | `%USERPROFILE%\.config\lig\config.toml` | owned | `programs.lig.settings` |
| bat | `%APPDATA%\bat\config`, `%APPDATA%\bat\themes\renai.tmTheme` | owned | `programs.bat` config and theme |
| helix (off) | `%APPDATA%\helix\config.toml`, `themes\renai.toml` | owned | `programs.helix` |
| lazygit (off) | `%LOCALAPPDATA%\lazygit\config.yml` | owned | `programs.lazygit.settings` |
| firefox | every profile in `%APPDATA%\Mozilla\Firefox\profiles.ini` (and the MSIX build's) | owned | `user.js`, `chrome\userChrome.css`, `chrome\userContent.css`, the same as on the Mac |
| (always, unless `wslConfig = {}`) | `%USERPROFILE%\.wslconfig` | owned | `wslConfig` |

All files are written with LF line endings. Every program above accepts LF.
`home-manager.ps1` is ASCII only, because Windows PowerShell 5.1 reads UTF-8
files without a BOM as ANSI.

### Notes

- **noctty** (formerly winghostty) reads `%LOCALAPPDATA%\noctty\config.ghostty`.
  Until that file exists, it falls back to the legacy
  `%LOCALAPPDATA%\winghostty\config.ghostty`. The module does not touch that
  legacy file. After the first switch, check `noctty +list-profiles` and
  `noctty +validate-config`. If the old Gruvbox settings still show up, delete
  the winghostty file. noctty's Settings window writes back into the file it
  loaded, so changes made there are backed up and replaced on the next switch.
  Make them in Nix instead.
- **Windows Terminal** is kept because Windows still opens WSL consoles in it,
  for example the Start menu's NixOS entry.
- **PowerShell** scripts need an execution policy that allows local scripts:
  `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`. This is already the
  case if your profile runs today.
- **Documents redirected to OneDrive:** point `powershellProfiles` at the
  OneDrive path.

## Windows apps

winget cannot install everything on the Windows side, and it does not notice
what it did not install itself. So the list of apps lives in Nix instead:
`packages/windows-apps/apps.nix` declares every app once, together with the best
source that can install it unattended. Three files are generated from that list
(`packages/windows-apps/default.nix`):

| File | What it does |
| --- | --- |
| `configuration.winget` | WinGet configuration (DSC schema 0.2): one `Microsoft.WinGet.DSC/WinGetPackage` unit per winget/msstore app, plus a `Microsoft.VisualStudio.DSC/VSComponents` unit that adds the Build Tools workload |
| `apply-windows.ps1` | installs whatever is missing, tier by tier. It can be run again at any time. |
| `windows-drift.ps1` | compares what is installed with the list and only reports |

Both scripts contain the list and the configuration inline, so each one works
on its own wherever it is copied.

### Tiers

A tier is used only when the ones above it cannot install the app:

| Tier | Source | Used for | In `apps.nix` |
| --- | --- | --- | --- |
| 1 | winget community repository | most desktop apps | `winget "Publisher.App" { ... }` |
| 2 | Microsoft Store via winget (`msstore`) | apps that were installed from the Store and should keep its updates (PowerShell, NanaZip, To Do), or that are only in the Store (NVIDIA App) | `msstore "9N..." { ... }` |
| 3 | Scoop (`main`, `extras`, `versions`, `nerd-fonts`) | CLI and dev tools: portable, put on PATH as shims, no UAC prompt | `scoop "bucket/name"` |
| 4 | Chocolatey | not used: everything installed today is covered by tiers 1-3, 5 or 6 | - |
| 5 | pinned installer: a URL plus SHA-256, run silently | GitHub-only apps (VRChat tools, limusic, VRCX-0, Atlas) | `{ source = "direct"; url; sha256; args; elevated; }` |
| 6 | manual | licensed installers behind a login (Maple, Affinity Photo 2, audio plugins), vendor hardware tools, apps with no upstream to pin | `manual "why" { ... }` |

Manual apps are still declared. `apply-windows.ps1` lists each one as installed
or MISSING along with the reason, and the drift check counts them as expected.

Not declared, on purpose: runtimes, redistributables, drivers and SDK parts that
other installers pull in; Windows' own apps; and Steam games (their Uninstall
keys are `Steam App <id>`). These are matched by `ignore` / `ignoreKeys` in
`apps.nix`. Games stay in Steam.

### Applying

Run this from a normal, **non-elevated** PowerShell. Windows PowerShell 5.1 is
enough:

```powershell
powershell -ExecutionPolicy Bypass -File apply-windows.ps1            # everything
powershell -ExecutionPolicy Bypass -File apply-windows.ps1 -Skip winget  # only Scoop + pinned
```

The script runs in this order:

1. `winget configure` on the inline configuration. Machine-wide packages carry
   `securityContext: elevated`, so you get one UAC prompt for all of them.
   Per-user packages (`user = true`) run as you; Spotify's installer refuses to
   run elevated. Units that are already in place are skipped.
2. Scoop. The script installs Scoop if it is missing, then the buckets and any
   missing apps. Buckets are git clones made with Git for Windows from step 1;
   Scoop has no git or python of its own (Python is the winget install, and
   project interpreters come from uv).
3. Pinned installers. For each app that is not detected, it downloads the
   installer to `%TEMP%`, checks the SHA-256 (and refuses to run the file on a
   mismatch), then runs it silently. Installers marked `elevated` get their own
   UAC prompt.
4. Removals: everything under `remove` in `apps.nix` that is still installed.
   Scoop apps go through `scoop uninstall` (Scoop's git is kept until another
   git is on PATH). The registry entries must be MSI products, and they are
   removed with `msiexec /x` in one elevated PowerShell, so there is one UAC
   prompt for all of them. Skip this step with `-Skip remove`.
5. It prints the manual list.

It exits with 1 if any step failed, including a removal that left the app in
place. It never upgrades anything, and it removes only what `remove` lists.
winget, Scoop and the apps' own updaters handle updates (to update Scoop apps:
`scoop update *`).

On a fresh Windows install WSL is not there yet, because it is one of the
declared apps. Build the files on the NixOS side of the dual boot instead
(`nix build /etc/nixos#windows-apps`, once the output is wired up), then copy
the three files to the Windows partition.

### Drift

```powershell
powershell -ExecutionPolicy Bypass -File windows-drift.ps1
```

This reads the HKLM (64- and 32-bit) and HKCU Uninstall keys (what Settings >
Apps shows, minus hidden components and updates), the non-system AppX packages,
and the folders in `~\scoop\apps`. It then prints three lists:

- **Installed but undeclared:** not claimed by any app's `detect` patterns and
  not ignored. Either declare it in `apps.nix` or uninstall it.
- **Declared but missing:** `apply-windows.ps1` will install it (tier 6: install
  it by hand).
- **Marked for removal, still installed:** on the `remove` list;
  `apply-windows.ps1` uninstalls it.

It exits with 0 when there is no drift and 1 otherwise. It never uninstalls
anything. This is the answer to "winget does not see everything": the declared
list is the source of truth, and anything outside it shows up here, however it
got installed. If the `Microsoft.WinGet.Client` module is present, its package
IDs also count as "installed" for the winget and msstore apps.

Against the inventory taken on 2026-12-11 it reports nothing undeclared, and
seven entries marked for removal: JetBrains' ETW Host (left over from Rider),
four NVIDIA Nsight tools (left over from a CUDA toolkit that is no longer
installed), and Scoop's git and python. The CUDA v13.3/v13.4 folders under
`Program Files\NVIDIA GPU Computing Toolkit` have no Uninstall entry, so the
drift check cannot see them; delete them by hand if they are unused.

### Adding or changing an app

Add one entry to `apps.nix` under its tier. If the app's name in Settings > Apps
(or its AppX package name) does not start with `name`, set `detect`. For a tool
with no Uninstall entry, set `paths`. Then rebuild and run `apply-windows.ps1`.

To check without building:

```sh
nix eval --raw --impure --expr \
  '((builtins.getFlake "/etc/nixos").inputs.nixpkgs.legacyPackages.x86_64-linux.callPackage /etc/nixos/packages/windows-apps { }).text.dsc'
```

`.text.apply` and `.text.drift` print the two scripts. For a pinned installer
on GitHub, the asset's SHA-256 is shown without downloading it:
`gh api repos/OWNER/REPO/releases/tags/TAG --jq '.assets[] | [.name, .digest]'`.

Not yet confirmed on Windows:

- the `securityContext: elevated` directive and the `VSComponents` unit
  (`Microsoft.VisualStudio.DSC`, product `Microsoft.VisualStudio.Product.BuildTools`,
  channel `VisualStudio.18.Release`, as recorded in the installed instance's
  `state.json`)
- `--disable-interactivity` on `winget configure`

If winget rejects one of them, `winget configure validate -f configuration.winget`
shows which unit is at fault.
