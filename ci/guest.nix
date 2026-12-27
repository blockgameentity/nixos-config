{ modulesPath, pkgs, ... }:
let
  # Container jobs bind-mount the runner's externals at /__e and exec
  # /__e/node24/bin/node inside the job image. nixpkgs makes externals/node24 a
  # symlink into /nix/store, which the container does not have, so every JS
  # action (actions/checkout first) died with "stat /__e/node24/bin/node: no
  # such file or directory". Ship the upstream generic-glibc build as a real
  # directory instead; on the guest itself it runs through nix-ld.
  nodeVersion = "24.22.3";
  upstreamNode = pkgs.fetchurl {
    url = "https://nodejs.org/dist/v${nodeVersion}/node-v${nodeVersion}-linux-x64.tar.xz";
    hash = "sha256-TysXWm1TpcYXqA26JnYjigaIzvKMbaTro1x9hE5m/Ps=";
  };
  githubRunner = pkgs.github-runner.overrideAttrs (old: {
    postInstall = (old.postInstall or "") + ''
      rm $out/lib/externals/node24
      mkdir -p $out/lib/externals/node24
      tar -xJf ${upstreamNode} --strip-components=1 -C $out/lib/externals/node24
    '';
    # Leave the upstream ELF alone: patching it would point it back into /nix/store.
    dontPatchELF = true;
    dontAutoPatchelf = true;
  });
in {
  imports = [ (modulesPath + "/virtualisation/disk-image.nix") ];
  image = { format = "qcow2"; efiSupport = false; baseName = "ci-guest"; };
  virtualisation.diskSize = 16000;
  boot.initrd.availableKernelModules = [ "virtio_pci" "virtio_blk" "virtio_net" ];
  boot.kernelModules = [ "qemu_fw_cfg" ];
  boot.kernelParams = [ "console=ttyS0" ];
  networking.hostName = "disposable-ci";
  networking.useDHCP = false;
  networking.usePredictableInterfaceNames = false;
  networking.firewall.enable = true;
  services.openssh.enable = false;
  virtualisation.docker = {
    enable = true;
    # Pull container layers faster on fresh single-job VMs (default is 3).
    daemon.settings = {
      "max-concurrent-downloads" = 10;
      "max-concurrent-uploads" = 10;
    };
  };
  # Compressed RAM swap absorbs brief rustc/LTO linker spikes inside smaller
  # VMs without touching disk, letting more VMs fit in a host's memory budget.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };
  # Jobs that build in containers with podman (desu-renai/renai's scripts/ci/leg.sh runs
  # `podman run --userns=keep-id`, which Podman 5 also allows as root).
  virtualisation.podman.enable = true;
  # Host-side (non-container) JS actions run the upstream node above.
  programs.nix-ld.enable = true;
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  # nix.desu.re's public cache, which holds what desu's builder made of every public flake
  # of the CI owners (modules/nix-cache-projects.nix), the development shells too, so a
  # job downloads them instead of building them in a VM that starts empty. The private
  # `workstations` cache is left out: a job's code is untrusted and gets no token.
  nix.settings.substituters = [ "https://nix.desu.re/desu" ];
  nix.settings.trusted-public-keys = [ (import ../modules/nix-cache-keys.nix).desu ];
  # rustup: workflows install the toolchain their rust-toolchain.toml pins; its downloads
  # run through nix-ld like the runner's node. Pre-bake sccache, fast linkers (mold/lld),
  # cargo-nextest, and common build tools so single-job VMs skip re-downloading them.
  environment.systemPackages = with pkgs; [
    git
    bash
    coreutils
    curl
    cacert
    jq
    nix
    docker
    podman
    rustup
    fd
    ripgrep
    sccache
    mold
    lld
    cargo-nextest
    pkg-config
    cmake
    ninja
    zstd
  ];
  systemd.services.ci-network = {
    wantedBy = [ "multi-user.target" ];
    before = [ "ci-job.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    path = [ pkgs.iproute2 ];
    script = ''
      address=$(cat /sys/firmware/qemu_fw_cfg/by_name/opt/address/raw)
      if [ "$address" = snapshot ]; then exit 0; fi
      ip link set eth0 up
      ip address add "$address.2/30" dev eth0
      ip route add default via "$address.1"
    '';
  };
  networking.nameservers = [ "1.1.1.1" "1.0.0.1" ];
  systemd.services.ci-job = {
    wantedBy = [ "multi-user.target" ];
    requires = [ "ci-network.service" "docker.service" ];
    after = [ "ci-network.service" "docker.service" ];
    # The system profile last, so jobs find everything above (nix, rustup, ...) without
    # putting /run/current-system/sw/bin on PATH themselves.
    path = with pkgs; [ bash coreutils git docker podman curl gzip gnutar gnugrep iproute2 "/run/current-system/sw" ];
    environment = {
      HOME = "/var/lib/ci-job";
      RUNNER_ROOT = "/var/lib/ci-job";
      RUNNER_ALLOW_RUNASROOT = "1";
    };
    serviceConfig = {
      Type = "simple";
      StateDirectory = "ci-job";
      WorkingDirectory = "/var/lib/ci-job";
      ExecStopPost = "${pkgs.systemd}/bin/systemctl --no-block poweroff";
    };
    script = ''
      if [ "$(cat /sys/firmware/qemu_fw_cfg/by_name/opt/address/raw)" = snapshot ]; then
        # The template has no network address or credentials. Direct I/O bypasses
        # the template's cached sectors when the new job disk appears on resume.
        signal() { printf '%s' "$1" | dd of=/dev/vdb bs=512 count=1 conv=sync,notrunc,fsync status=none; }
        signal READY
        until dd if=/dev/vdb bs=512 skip=1 count=1 iflag=direct status=none | grep -aq '^DESUJOB'; do
          sleep .1
        done
        dd if=/dev/vdb bs=512 skip=2 count=128 iflag=direct status=none | tar xf - -C /run
        cd /run/desu-job
        cat seed >/dev/urandom
        date -u -s "@$(cat epoch)"
        address=$(cat address)
        ip link set eth0 up
        ip address add "$address.2/30" dev eth0
        ip route add default via "$address.1"
        jit=$(cat jit)
        cd /var/lib/ci-job
        rm -rf /run/desu-job
        signal ACK
        if [ "$jit" = DESU_PROBE ]; then sleep 3; exit 0; fi
      else
        jit=$(cat /sys/firmware/qemu_fw_cfg/by_name/opt/runner/raw)
      fi
      exec ${githubRunner}/bin/Runner.Listener run --jitconfig "$jit"
    '';
  };
  system.stateVersion = "26.05";
}
