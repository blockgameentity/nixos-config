# Desktop-only additions on top of modules/graphical.nix. The laptop must not
# import this: the NVIDIA driver, the CUDA toolkit and the unfree policy below
# only apply to this machine.
{
  config,
  lib,
  invokeai,
  ...
}: {
  # Sound processing: GigaWorks T20 speakers (onboard line out) and the Focal
  # Bathys headphones (DG60P Bluetooth transmitter). The InvokeAI module comes
  # from the flake in packages/invokeai.
  imports = [ ./gigaworks-eq.nix ./bathys-eq.nix invokeai.nixosModules.default ];

  # `invokeai-web` on PATH (web UI on http://127.0.0.1:9090, data in ~/invokeai).
  # It ships its own CUDA 13 userspace, so only the driver below is needed. For an
  # always-on service instead, use `services.invokeai.enable`.
  programs.invokeai.enable = true;

  # No global `nixpkgs.config.cudaSupport`: neither cache.nixos.org nor
  # Chaotic-Nyx builds packages with it, so it turned firefox, obs-studio,
  # onnxruntime, opencv, openvino, TensorRT, cuDNN and NCCL into hours of local
  # compiling on every nixpkgs bump. Enable CUDA per package instead, here or
  # with `.override { cudaSupport = true; }` where the package is installed
  # (e.g. torch in a project's devShell). obs-studio needs nothing: it links its
  # NVENC plugins against the driver unconditionally.
  nixpkgs.overlays = [
    (final: prev: {
      # GPU panel: btop dlopens libnvidia-ml, found only via the driver runpath
      # that cudaSupport adds. Small C++ build, no CUDA closure.
      btop = prev.btop.override { cudaSupport = true; };
    })
  ];

  # modules/graphical.nix allows only steam, obsidian and the NVIDIA driver. On
  # this host that narrow list is not workable: cudatoolkit ships a whole family
  # of EULA packages (cccl, cuBLAS, ...) plus Unity Hub, whose names move
  # between nixpkgs releases. The desktop therefore allows unfree packages
  # outright; the laptop keeps the narrow predicate.
  nixpkgs.config.allowUnfree = lib.mkForce true;
  nixpkgs.config.allowUnfreePredicate = lib.mkForce null;

  # RTX 4090 (Ada) with the open kernel modules and KMS. CUDA userspace
  # (cudatoolkit) comes from home/desktop.nix.
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    modesetting.enable = true;
    # Ada (4090) runs the open kernel modules.
    open = true;
    # Screen updates without contiguous memory: no more processes killed for them.
    package = import ../packages/nvidia-kvzalloc.nix {
      nvidia = config.boot.kernelPackages.nvidiaPackages.${config.hardware.nvidia.branch};
    };
    # Keeps the GPU driver state resident across clock locks and VR sessions.
    nvidiaPersistenced = true;
    # The 4090 is always the primary GPU, never a render-offload helper: the
    # iGPU (UHD 770) stays bound to i915 but nothing is routed to it. Both
    # PRIME modes are off on purpose - `offload` would make the dGPU on-demand
    # only, and `sync` would copy every frame through the iGPU.
    prime = {
      offload.enable = false;
      sync.enable = false;
    };
  };

  # Some applications pick a GPU through libdri/GLX heuristics and would land on
  # the iGPU with both cards present. These force the NVIDIA vendor libraries
  # for OpenGL and VA-API in every session, including Wayland.
  environment.sessionVariables = {
    __GLX_VENDOR_LIBRARY_NAME = "nvidia";
    LIBVA_DRIVER_NAME = "nvidia";
  };

  # wlroots otherwise lets i915 win device enumeration, leaving Wayfire itself
  # on the UHD 770 even when clients render on the 4090. The first device is
  # the compositor's primary. WLR_DRM_DEVICES is ':'-separated, so the
  # /dev/dri/by-path names (pci-0000:01:00.0-card) cannot be used: wlroots
  # splits them into "pci-0000", "01", "00.0-card", finds 0 GPUs and Wayfire
  # dies at login (generations 44-47). The udev rule below gives the cards
  # colon-free stable names.
  #
  # Set in the session wrapper, not environment.sessionVariables: a fixed list
  # naming a node that does not exist is the same "0 GPUs, logged out" failure,
  # so only nodes present at login are listed, and with none of them wlroots
  # falls back to its own enumeration and the session still starts.
  services.xserver.displayManager.sessionCommands = ''
    unset WLR_DRM_DEVICES
    for dev in /dev/dri/gpu-nvidia /dev/dri/gpu-intel; do
      if [ -e "$dev" ]; then
        WLR_DRM_DEVICES="''${WLR_DRM_DEVICES:+$WLR_DRM_DEVICES:}$dev"
      fi
    done
    if [ -n "''${WLR_DRM_DEVICES:-}" ]; then
      export WLR_DRM_DEVICES
    fi
  '';

  # Exact ID_PATH match (set by 60-drm.rules), so the simpledrm card that sits
  # under the same PCI device (pci-0000:01:00.0-platform-simple-framebuffer.0)
  # does not get the name.
  services.udev.extraRules = ''
    SUBSYSTEM=="drm", KERNEL=="card[0-9]*", ENV{ID_PATH}=="pci-0000:01:00.0", SYMLINK+="dri/gpu-nvidia"
    SUBSYSTEM=="drm", KERNEL=="card[0-9]*", ENV{ID_PATH}=="pci-0000:00:02.0", SYMLINK+="dri/gpu-intel"
  '';

  home-manager.users.${config.desu.primaryUser}.imports = [ ../home/desktop.nix ];
}
