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
  virtualisation.docker.enable = true;
  # Host-side (non-container) JS actions run the upstream node above.
  programs.nix-ld.enable = true;
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  environment.systemPackages = with pkgs; [ git bash coreutils curl cacert jq nix docker ];
  systemd.services.ci-network = {
    wantedBy = [ "multi-user.target" ];
    before = [ "ci-job.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    path = [ pkgs.iproute2 ];
    script = ''
      address=$(cat /sys/firmware/qemu_fw_cfg/by_name/opt/address/raw)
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
    path = with pkgs; [ bash coreutils git docker curl gzip gnutar ];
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
      jit=$(cat /sys/firmware/qemu_fw_cfg/by_name/opt/runner/raw)
      exec ${githubRunner}/bin/Runner.Listener run --jitconfig "$jit"
    '';
  };
  system.stateVersion = "26.05";
}
