# Every application on the Windows install of the desktop (dual boot), declared
# once, with the best source that can install it unattended. default.nix turns
# this into the WinGet configuration, apply-windows.ps1 and windows-drift.ps1;
# docs/windows.md explains the tiers and how to run them.
#
# Taken from the installed system on 2026-12-11 (registry Uninstall keys, Scoop,
# AppX state); winget IDs checked against microsoft/winget-pkgs and Store IDs
# against the msstore source the same day.
#
# Per app:
#   source   winget | msstore | scoop | direct | manual
#   id       winget/Store ID; for scoop "bucket/name"
#   detect   regexes (case-insensitive) matched against the registry
#            DisplayName and the AppX package Name; default ^<name>
#   paths    files/dirs whose existence also counts as installed (env vars ok),
#            for tools without an Uninstall entry
#   user     winget only: run without elevation (per-user installers; Spotify
#            refuses to install elevated). Everything else gets one UAC prompt.
#   version  winget only: pin instead of latest
#   url, sha256, args, elevated   direct only; the hash is the release asset's
#            SHA-256 as GitHub publishes it
#   note     why the app is here or is the way it is
let
  winget = id: extra: { source = "winget"; inherit id; } // extra;
  msstore = id: extra: { source = "msstore"; inherit id; } // extra;
  scoop = id: { source = "scoop"; inherit id; };
  manual = note: extra: { source = "manual"; inherit note; } // extra;
in
{
  apps = {
    # --- Tier 1: winget community repository --------------------------------
    alcom = winget "anatawa12.ALCOM" { name = "ALCOM"; user = true; };
    antigravity = winget "Google.Antigravity" { name = "Antigravity"; user = true; };
    bitwarden = winget "Bitwarden.Bitwarden" { name = "Bitwarden"; user = true; };
    blender = winget "BlenderFoundation.Blender" {
      name = "Blender";
      detect = [ "^Blender$" ];
      note = "5.1 and 5.2 are both installed; winget keeps one, the newest";
    };
    claude = winget "Anthropic.Claude" {
      name = "Claude";
      detect = [ "^Claude$" ];
      user = true;
    };
    deadlock-mod-manager = winget "Stormix.DeadlockModManager" {
      name = "Deadlock Mod Manager";
      user = true;
    };
    deepseek-harness = winget "DeepSeek.DeepSeekHarnessDesktop" {
      name = "DeepSeek Harness";
      user = true;
    };
    discord = winget "Discord.Discord" { name = "Discord"; user = true; };
    docker-desktop = winget "Docker.DockerDesktop" { name = "Docker Desktop"; };
    dotnet-sdk = winget "Microsoft.DotNet.SDK.10" {
      name = ".NET SDK 10";
      detect = [ "^Microsoft \\.NET SDK 10\\." ];
    };
    elgato-wave-link = winget "Elgato.WaveLink" {
      name = "Elgato Wave Link";
      detect = [ "^Elgato\\.WaveLink$" ];
      note = "brings its virtual audio driver";
    };
    firefox = winget "Mozilla.Firefox" { name = "Firefox"; detect = [ "^Mozilla Firefox" ]; };
    flameshot = winget "Flameshot.Flameshot" { name = "Flameshot"; };
    fluxer-canary = winget "Fluxer.Fluxer.Canary" { name = "Fluxer Canary"; user = true; };
    focusrite-control-2 = winget "FocusriteAudioEngineeringLtd.FocusriteControl2" {
      name = "Focusrite Control 2";
      note = "installs the Focusrite USB audio driver with it";
    };
    gh = winget "GitHub.cli" { name = "GitHub CLI"; };
    git = winget "Git.Git" {
      name = "Git";
      detect = [ "^Git$" ];
      note = "the only git: machine-wide Git for Windows (Git Bash, credential manager); Scoop uses it for buckets";
    };
    intiface-central = winget "NonpolynomialLabs.IntifaceCentral" {
      name = "Intiface Central";
      user = true;
    };
    just = winget "Casey.Just" { name = "Just"; detect = [ "^Just$" ]; user = true; };
    libreoffice = winget "TheDocumentFoundation.LibreOffice" { name = "LibreOffice"; };
    mullvad-vpn = winget "MullvadVPN.MullvadVPN" { name = "Mullvad VPN"; };
    noctty = winget "AmanThanvi.noctty" {
      name = "noctty";
      note = "Ghostty for Windows, the terminal the Linux and Mac setups use";
    };
    obs-studio = winget "OBSProject.OBSStudio" { name = "OBS Studio"; };
    obsidian = winget "Obsidian.Obsidian" { name = "Obsidian"; user = true; };
    olympus = winget "Olympus.Olympus" {
      name = "Olympus";
      user = true;
      note = "Everest (Celeste mod loader) manager";
    };
    powertoys = winget "Microsoft.PowerToys" {
      name = "PowerToys";
      detect = [
        "^PowerToys"
        "^Microsoft\\.PowerToys\\."
        "^Microsoft\\.CommandPalette$"
      ];
    };
    prismlauncher = winget "PrismLauncher.PrismLauncher" { name = "Prism Launcher"; user = true; };
    python = winget "Python.Python.3.13" {
      name = "Python 3.13";
      detect = [ "^Python 3\\.13\\.\\d+ \\(64-bit\\)$" ];
      user = true;
      note = "the system Python; project interpreters and tools come from uv";
    };
    qbittorrent = winget "qBittorrent.qBittorrent" { name = "qBittorrent"; };
    signal = winget "OpenWhisperSystems.Signal" { name = "Signal"; user = true; };
    spicetify = winget "Spicetify.Spicetify" {
      name = "Spicetify";
      detect = [ ];
      paths = [ "%LOCALAPPDATA%\\spicetify" ];
      user = true;
      note = "no Uninstall entry; found by its directory";
    };
    spotify = winget "Spotify.Spotify" {
      name = "Spotify";
      user = true;
      note = "the installer exits when elevated";
    };
    steam = winget "Valve.Steam" {
      name = "Steam";
      detect = [ "^Steam$" ];
      note = "games stay in Steam's hands (Steam App keys are ignored by the drift check)";
    };
    steam-link = winget "Valve.SteamLink" { name = "Steam Link"; detect = [ "^Steam Link$" ]; };
    teams = winget "Microsoft.Teams" { name = "Microsoft Teams"; detect = [ "^MSTeams$" ]; };
    unigetui = winget "Devolutions.UniGetUI" { name = "UniGetUI"; user = true; };
    unity-hub = winget "Unity.UnityHub" {
      name = "Unity Hub";
      detect = [
        "^Unity Hub"
        "^UnityTechnologies\\.UnityHub$"
      ];
    };
    unity-2022 = winget "Unity.Unity.2022" {
      name = "Unity 2022.3.22f1";
      version = "2022.3.22f1";
      note = "the editor version VRChat requires; pinned, never upgraded";
    };
    vs-buildtools = winget "Microsoft.VisualStudio.BuildTools" {
      name = "Visual Studio Build Tools 2026";
      # Added by a Microsoft.VisualStudio.DSC/VSComponents unit after the
      # package; what the installed instance has selected (state.json).
      vsComponents = {
        productId = "Microsoft.VisualStudio.Product.BuildTools";
        channelId = "VisualStudio.18.Release";
        components = [ "Microsoft.VisualStudio.Workload.VCTools" ];
        includeRecommended = true;
      };
      note = "MSVC, Windows 11 SDK, CMake, ASan and vcpkg via the VCTools workload";
    };
    vscode = winget "Microsoft.VisualStudioCode" {
      name = "Visual Studio Code";
      detect = [
        "^Microsoft Visual Studio Code"
        "^Microsoft\\.VisualStudioCode$"
      ];
      user = true;
    };
    winlibs = winget "BrechtSanders.WinLibs.POSIX.UCRT" { name = "WinLibs"; user = true; };
    winscp = winget "WinSCP.WinSCP" { name = "WinSCP"; user = true; };
    wiztree = winget "AntibodySoftware.WizTree" { name = "WizTree"; };
    wsl = winget "Microsoft.WSL" {
      name = "WSL";
      detect = [ "^MicrosoftCorporationII\\.WindowsSubsystemForLinux$" ];
      note = "the Store WSL the NixOS-WSL host runs on";
    };
    xnviewmp = winget "XnSoft.XnViewMP" { name = "XnView MP"; };
    zed = winget "ZedIndustries.Zed" {
      name = "Zed";
      detect = [
        "^Zed$"
        "^ZedIndustries\\.Zed$"
      ];
      user = true;
    };

    # --- Tier 2: Microsoft Store through winget (msstore source) -------------
    # Installed from the Store today; same channel, so they keep Store updates.
    nanazip = msstore "9N8G7TSCL18R" {
      name = "NanaZip";
      detect = [ "^40174MouriNaruto\\.NanaZip$" ];
      user = true;
    };
    nvidia-app = msstore "XP8CLZL93F5Z4P" {
      name = "NVIDIA App";
      note = "installs and updates the GPU driver; winget has no package";
    };
    powershell = msstore "9MZ1SNWT0N5D" {
      name = "PowerShell 7";
      detect = [ "^Microsoft\\.PowerShell$" ];
      user = true;
    };
    todo = msstore "9NBLGGH5R558" {
      name = "Microsoft To Do";
      detect = [ "^Microsoft\\.Todos$" ];
      user = true;
    };

    # --- Tier 3: Scoop -------------------------------------------------------
    # CLI and dev tools: portable, shimmed onto PATH, no UAC. Matched by name.
    "7zip" = scoop "main/7zip";
    act = scoop "main/act";
    bat = scoop "main/bat";
    bleachbit = scoop "extras/bleachbit";
    btop = scoop "main/btop";
    bun = scoop "main/bun";
    cheat-engine = scoop "extras/cheat-engine";
    cmake = scoop "main/cmake";
    croc = scoop "main/croc";
    dark = scoop "main/dark"; # WiX's dark.exe; Scoop's installer-unpacking helper
    deno = scoop "main/deno";
    dnspyex = scoop "extras/dnspyex";
    dust = scoop "main/dust";
    eza = scoop "main/eza";
    fd = scoop "main/fd";
    ffmpeg = scoop "main/ffmpeg";
    go = scoop "main/go";
    godot-mono = scoop "extras/godot-mono";
    jetbrainsmono-nf = scoop "nerd-fonts/JetBrainsMono-NF";
    kalker = scoop "main/kalker";
    "llama.cpp-cu133" = scoop "versions/llama.cpp-cu133";
    llama-swap = scoop "main/llama-swap";
    llvm = scoop "main/llvm";
    neovim = scoop "main/neovim";
    ninja = scoop "main/ninja";
    nodejs = scoop "main/nodejs";
    pnpm = scoop "main/pnpm";
    ripgrep = scoop "main/ripgrep";
    rustup = scoop "main/rustup";
    scoop-search = scoop "main/scoop-search";
    sfsu = scoop "extras/sfsu";
    starship = scoop "main/starship";
    tokei = scoop "main/tokei";
    typst = scoop "main/typst";
    uv = scoop "main/uv";
    vcpkg = scoop "main/vcpkg";
    wezterm-nightly = scoop "versions/wezterm-nightly";
    zig = scoop "main/zig";
    zoxide = scoop "main/zoxide";

    # --- Tier 5: pinned vendor/GitHub installers -----------------------------
    # In no package manager. The pin is only the first install: all of these
    # update themselves afterwards, and the drift check looks at presence, not
    # version. Bump url+sha256 when a fresh install should start newer.
    atlas = {
      source = "direct";
      name = "Atlas";
      detect = [ "^Atlas \\d" ];
      url = "https://github.com/towerwatchman/Atlas/releases/download/v0.9.15/Atlas-Setup-0.9.15.exe";
      sha256 = "5c67de0348a0fe8d38e0b2b6b0ebb8cd440d65224ebea6d963ca4c4809ce2207";
      args = "/S /allusers";
      elevated = true;
    };
    limusic = {
      source = "direct";
      name = "limusic";
      detect = [ "^limusic$" ];
      # Same app as packages/limusic.nix on Linux and the Mac.
      url = "https://github.com/SimoHypers/limusic/releases/download/v1.5.0/limusic_1.5.0_x64-setup.exe";
      sha256 = "b44b5a1f55faf8d73d54aa58d16f8c6d229d5fa361daefd0c0b0f3eef0a02ade";
      args = "/S";
    };
    oscgoesbrrr = {
      source = "direct";
      name = "OscGoesBrrr";
      url = "https://github.com/OscToys/OscGoesBrrr/releases/download/v2.1.40/OscGoesBrrr-windows-setup-2.1.40.exe";
      sha256 = "77ea89ed23fa655a76bc97a06d60cb8da79ea41a42b97edaf19ac12dd1bdec76";
      args = "/S";
    };
    oscleash = {
      source = "direct";
      name = "OSCLeash";
      detect = [ "^OSCLeash$" ];
      # 2.2.1 is a GitHub pre-release, but it is what is installed; 2.2.0's
      # assets predate GitHub's published digests.
      url = "https://github.com/ZenithVal/OSCLeash/releases/download/v2.2.1/OSCLeash-Installer.msi";
      sha256 = "323a9d6c07dd6f9d14b03d02058493c3ac3516fac182fbb8b92e4ba28f8dbcc5";
      elevated = true;
    };
    ovr-lighthouse-manager = {
      source = "direct";
      name = "OVR Lighthouse Manager";
      url = "https://github.com/kurotu/OVR-Lighthouse-Manager/releases/download/1.3.0/OVRLighthouseManager-1.3.0-Setup.exe";
      sha256 = "d5e6bc1e3b1a4c70f54c1c550d7af5a89ec90ce664d89035bfa99473022875af";
      args = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART";
      elevated = true;
    };
    vrcx-0 = {
      source = "direct";
      name = "VRCX-0";
      detect = [ "^VRCX-0$" ];
      # The Map1en fork; winget's VRCX.VRCX is upstream VRCX, a different app.
      url = "https://github.com/Map1en/VRCX-0/releases/download/v2.36.0/VRCX-0_2.36.0_windows_x86_64_setup.exe";
      sha256 = "b606802a19a6b9e8cae8140e179f9899c980c77a9f534fac53283dccf2c119ff";
      args = "/S";
    };

    # --- Tier 6: manual ------------------------------------------------------
    # Declared so the drift check expects them; apply-windows.ps1 only lists them.
    ableton-usb-driver = manual "vendor driver for Ableton hardware, from ableton.com" {
      name = "Ableton USB Audio Driver";
    };
    affinity-photo-2 = manual "licensed: download from the Serif account (Affinity by Canva, winget Canva.Affinity, is the free successor)" {
      name = "Affinity Photo 2";
    };
    alienware-command-center = manual "Dell ships it per model through Alienware Update / support.dell.com; no package" {
      name = "Alienware Command Center";
      detect = [ "^Alienware Command Center" ];
    };
    fabfilter = manual "licensed plugins; the installed copy is a third-party repack (Publisher \"FabFilter & Team V.R\"), only fabfilter.com's installer is a real source" {
      name = "FabFilter Total Bundle";
    };
    hg-2 = manual "licensed plugin, installed through Plugin Alliance's Installation Manager" {
      name = "Black Box Analog Design HG-2";
    };
    izotope-rx-9 = manual "licensed; the installed copy is a third-party repack (Publisher \"iZotope & Team V.R\"), iZotope Product Portal (winget iZotope.ProductPortal) is the vendor route" {
      name = "iZotope RX 9";
    };
    maple = manual "licensed: installer and activation behind the Maplesoft account (as on the Mac)" {
      name = "Maple 2026";
    };
    mumuplayer = manual "NetEase only offers it from mumuplayer.com; no stable download URL to pin" {
      name = "MuMuPlayer";
    };
    openvr-smoothtracking = manual "no package and no findable upstream release to pin" {
      name = "OpenVR-SmoothTracking";
    };
  };

  # Uninstalled by apply-windows.ps1 while still present, and reported by
  # windows-drift.ps1 until they are gone. `detect` as for apps; registry
  # entries must be MSI products (msiexec /x, all under one UAC prompt).
  remove = {
    scoop-git = {
      source = "scoop";
      id = "main/git";
      note = "git comes from Git.Git (winget) only";
    };
    scoop-python = {
      source = "scoop";
      id = "main/python";
      note = "Python is the winget install plus uv";
    };
    nvidia-nsight = {
      name = "NVIDIA Nsight tools";
      detect = [ "^NVIDIA Nsight (Systems|Compute|Visual Studio Edition) " ];
      note = "left over from a CUDA toolkit that is no longer installed";
    };
    jetbrains-etw-host = {
      name = "JetBrains ETW Host Service";
      note = "left over from Rider, which is gone";
    };
  };

  # Installed but deliberately not declared: runtimes, drivers and components
  # that other installs pull in, and Windows' own apps. Matched like `detect`,
  # after it; everything else undeclared is drift.
  ignore = [
    # Runtimes, SDK parts, redistributables
    "^Microsoft Visual C\\+\\+ "
    "^Microsoft \\.NET "
    "^Microsoft ASP\\.NET "
    "^Microsoft Windows Desktop Runtime"
    "^Microsoft XNA Framework"
    "^Microsoft GameInput"
    "^ClickOnce Bootstrapper"
    "^Microsoft Visual Studio Installer"
    "^vs_"
    "^Windows Software Development Kit"
    "^Windows SDK AddOn"
    "^Python Launcher$"
    "^Mozilla Maintenance Service"
    # Drivers and the parts of vendor suites declared above
    "^NVIDIA Graphics Driver"
    "^NVIDIA PhysX"
    "^NVIDIA FrameView"
    "^Focusrite Audio Drivers"
    "^Elgato Wave Link Driver"
    "^Alienware "
    "^Dell "
    "^AppUp\\.IntelGraphicsExperience$"
    "^NVIDIACorp\\.NVIDIAControlPanel$"
    "^Microsoft Teams Meeting Add-in"
    # Windows' own
    "^Microsoft Edge"
    "^Microsoft OneDrive"
    "^Photos$"
    "^Xbox Service"
    "^Microsoft Windows Application Compatibility"
    "^Microsoft\\."
    "^MicrosoftWindows\\."
    "^MicrosoftCorporationII\\."
    "^Clipchamp\\."
    "^windows\\."
    "^MdOdrMcpFilterPackage$"
    "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
  ];

  # Same, matched against the Uninstall key name instead of DisplayName: Steam's
  # games (and the VR tools installed through Steam) are "Steam App <appid>".
  ignoreKeys = [ "^Steam App \\d+$" ];

  scoopBuckets = {
    main = "https://github.com/ScoopInstaller/Main";
    extras = "https://github.com/ScoopInstaller/Extras";
    versions = "https://github.com/ScoopInstaller/Versions";
    nerd-fonts = "https://github.com/matthewjberger/scoop-nerd-fonts";
  };
}
