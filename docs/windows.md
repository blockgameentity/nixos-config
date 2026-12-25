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
source that can install it unattended. `packages/windows-apps/default.nix`
turns that list into a WinGet configuration (DSC schema 0.2: one
`Microsoft.WinGet.DSC/WinGetPackage` unit per winget/msstore app, plus a
`Microsoft.VisualStudio.DSC/VSComponents` unit that adds the Build Tools
workload) and a JSON manifest, and embeds both in one program,
`windows-apps.exe` (the Rust crate in the same directory):

| Command | What it does |
| --- | --- |
| `windows-apps apply` | installs whatever is missing, tier by tier, and removes what `remove` lists. It can be run again at any time. |
| `windows-apps drift` | compares what is installed with the list and only reports |
| `windows-apps list` | each declared app, installed or MISSING |
| `windows-apps dsc [-o FILE]` | prints (or writes) the embedded WinGet configuration |

The exe needs nothing installed besides Windows itself, so it works on a fresh
install and from wherever it is copied, a `\\wsl.localhost` share included. The
WSL host copies it to `%USERPROFILE%\.config\windows-apps\windows-apps.exe` on
every switch (`desu.windows.appsPackage`). A switch cannot replace it while it
is running; run the switch again afterwards.

### Building

It is cross-compiled on Linux for `x86_64-pc-windows-gnu`: fenix's stable
toolchain with the Windows `rust-std`, linked by the mingw-w64 GCC from
`pkgsCross.mingw-msvcrt-x86_64`, built with crane.

```sh
nix build /etc/nixos#windows-apps            # result/bin/windows-apps.exe
nix build /etc/nixos#windows-apps.tests.unit /etc/nixos#windows-apps.tests.clippy
```

The exe is never committed (`*.exe` is in `.gitignore`). It carries no build
paths: the sandbox and the vendored crates are remapped to relative names
(`--remap-path-prefix`), symbols and debug info are stripped, and the build
fails if any absolute Unix path (`/nix/store`, `/build/`, `/home/`, ...) is left
in the file. `allowedReferences = [ ]` also makes Nix refuse any store
reference. A plain `cargo build` outside Nix embeds an empty list and refuses
to run `apply` and `drift`; it also embeds your local paths, so do not share
one.

`tests.unit` runs the unit tests on Linux with the real list embedded (every
`detect` pattern compiles, every app has what its tier needs). `tests.clippy`
runs Clippy against the Windows target, where the registry, AppX and
elevation code is compiled. Both are in `checks.x86_64-linux`.

### Tiers

A tier is used only when the ones above it cannot install the app:

| Tier | Source | Used for | In `apps.nix` |
| --- | --- | --- | --- |
| 1 | winget community repository | most desktop apps | `winget "Publisher.App" { ... }` |
| 2 | Microsoft Store via winget (`msstore`) | apps that were installed from the Store and should keep its updates (PowerShell, NanaZip, To Do), or that are only in the Store (NVIDIA App) | `msstore "9N..." { ... }` |
| 3 | Scoop (`main`, `extras`, `versions`, `nerd-fonts`) | CLI and dev tools: portable, put on PATH as shims, no UAC prompt | `scoop "bucket/name"` |
| 4 | Chocolatey | not used: everything installed today is covered by tiers 1-3, 5 or 6 | - |
| 5 | pinned installer: a URL plus SHA-256, run silently | GitHub-only apps (VRChat tools, limusic, Atlas) | `{ source = "direct"; url; sha256; args; elevated; }` |
| 6 | manual | source builds (Mirrordweller), licensed installers behind a login (Maple, Affinity Photo 2, audio plugins), vendor hardware tools | `manual "why" { ... }` |

Manual apps are still declared. `apply` lists each one as installed or MISSING
along with the reason, and the drift check counts them as expected.

[Mirrordweller](https://github.com/blockgameentity/mirrordweller#building-from-source)
has no Windows installer yet. With Rust and the Visual Studio C++ build tools
installed, run `cargo install --locked --git https://github.com/blockgameentity/mirrordweller mirrordweller`.
The inventory checks for `%USERPROFILE%\.cargo\bin\mirrordweller.exe`.

Not declared, on purpose: runtimes, redistributables, drivers and SDK parts that
other installers pull in; Windows' own apps; and Steam games (their Uninstall
keys are `Steam App <id>`). These are matched by `ignore` / `ignoreKeys` in
`apps.nix`. Games stay in Steam.

### Applying

Run it from a normal, **non-elevated** terminal:

```powershell
~\.config\windows-apps\windows-apps.exe apply                # everything
~\.config\windows-apps\windows-apps.exe apply --skip winget  # only Scoop, pinned, removals
```

`--skip` takes `winget`, `scoop`, `direct` and `remove`, repeated or
comma-separated. The steps run in this order:

1. `winget configure` on the embedded configuration (written to `%TEMP%`
   first). Machine-wide packages carry `securityContext: elevated`, so you get
   one UAC prompt for all of them. Per-user packages (`user = true`) run as
   you; some installers refuse to run elevated. Units that are already in place
   are skipped. Afterwards PATH is re-read from the registry, so the next steps
   see what was just installed.
2. Scoop. It installs Scoop if it is missing (Scoop's own PowerShell
   installer, with the `RemoteSigned` policy Scoop requires), then the buckets
   and any missing apps. Buckets are git clones made with Git for Windows from
   step 1; Scoop has no git or python of its own (Python is the winget install,
   and project interpreters come from uv).
3. Pinned installers. For each app that is not detected, it downloads the
   installer to `%TEMP%` with the `curl.exe` that ships with Windows, checks the
   SHA-256 (and refuses to run the file on a mismatch), then runs it silently.
   Installers marked `elevated` get their own UAC prompt.
4. Removals: everything under `remove` in `apps.nix` that is still installed.
   Scoop apps go through `scoop uninstall` (Scoop's git is kept until another
   git is on PATH). The registry entries must be MSI products. They are removed
   with `msiexec /x` by one elevated copy of the exe (copied to `%TEMP%` first,
   since the elevated process may not see a network path), so there is one UAC
   prompt for all of them.
5. It prints the manual list.

It exits with 1 if any step failed, including a removal that left the app in
place. It never upgrades anything, and it removes only what `remove` lists.
winget, Scoop and the apps' own updaters handle updates (to update Scoop apps:
`scoop update *`).

On a fresh Windows install WSL is not there yet, because it is one of the
declared apps. Build the exe on the NixOS side of the dual boot instead
(`nix build /etc/nixos#windows-apps`), then copy `result/bin/windows-apps.exe`
to the Windows partition.

### Drift

```powershell
~\.config\windows-apps\windows-apps.exe drift              # with winget's IDs
~\.config\windows-apps\windows-apps.exe drift --no-winget  # faster
```

This reads the HKLM (64- and 32-bit) and HKCU Uninstall keys (what Settings >
Apps shows, minus hidden components and updates), the current user's
non-framework, non-system AppX packages (through the WinRT `PackageManager`,
which needs no elevation and works the same from PowerShell 7), and the folders
in `~\scoop\apps`. It then prints three lists:

- **Installed but undeclared:** not claimed by any app's `detect` patterns and
  not ignored. Either declare it in `apps.nix` or uninstall it.
- **Declared but missing:** `apply` will install it (tier 6: install it by
  hand).
- **Marked for removal, still installed:** on the `remove` list; `apply`
  uninstalls it.

It exits with 0 when there is no drift and 1 otherwise. It never uninstalls
anything. This is the answer to "winget does not see everything": the declared
list is the source of truth, and anything outside it shows up here, however it
got installed. Unless `--no-winget` is given, the package IDs from
`winget export` also count as "installed" for the winget and msstore apps, for
installs that renamed themselves.

`Get-AppxPackage` also hid packages flagged NonRemovable; WinRT does not expose
that flag. Those packages are system-signed, so they are skipped anyway.

Against the inventory taken on 2026-12-11 it reports nothing undeclared, and
seven entries marked for removal: JetBrains' ETW Host (left over from Rider),
four NVIDIA Nsight tools (left over from a CUDA toolkit that is no longer
installed), and Scoop's git and python. The CUDA v13.3/v13.4 folders under
`Program Files\NVIDIA GPU Computing Toolkit` have no Uninstall entry, so the
drift check cannot see them; delete them by hand if they are unused. Spotify
and Spicetify were dropped from the list on 2026-12-12; while they are still
installed, drift shows them as undeclared.

### Adding or changing an app

Add one entry to `apps.nix` under its tier. If the app's name in Settings > Apps
(or its AppX package name) does not start with `name`, set `detect`. For a tool
with no Uninstall entry, set `paths` (`%VAR%` expanded). Then rebuild and run
`windows-apps apply`. Only the crate is rebuilt, not its dependencies.

To check without building:

```sh
nix eval --raw /etc/nixos#windows-apps.text.dsc       # the WinGet configuration
nix eval --raw /etc/nixos#windows-apps.text.manifest  # the embedded app list
```

For a pinned installer on GitHub, the asset's SHA-256 is shown without
downloading it:
`gh api repos/OWNER/REPO/releases/tags/TAG --jq '.assets[] | [.name, .digest]'`.

Not yet confirmed on Windows:

- the `securityContext: elevated` directive and the `VSComponents` unit
  (`Microsoft.VisualStudio.DSC`, product `Microsoft.VisualStudio.Product.BuildTools`,
  channel `VisualStudio.18.Release`, as recorded in the installed instance's
  `state.json`)
- `--disable-interactivity` on `winget configure`
- `windows-apps.exe` itself: it has run under Wine (`--help`, `dsc`, `list`,
  `drift`), which has no AppX or winget, but not yet on the real install

If winget rejects a unit, `windows-apps dsc -o configuration.winget` followed by
`winget configure validate -f configuration.winget` shows which one is at fault.
