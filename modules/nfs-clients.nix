{ config, lib, ... }:
let
  cfg = config.desu.nfsClient;
in {
  options.desu.nfsClient = {
    enable = lib.mkEnableOption "a non-blocking NFSv4.2 client mount";
    server = lib.mkOption {
      type = lib.types.str;
      default = "desu.example.ts.net";
      description = "Tailnet hostname; replace this non-routable example before enabling.";
    };
    mountPoint = lib.mkOption { type = lib.types.path; default = "/mnt/desu"; };
  };
  config = lib.mkMerge [
    {
      assertions = [{
        assertion = cfg.enable -> cfg.server != "desu.example.ts.net";
        message = "desu.nfsClient.server must be the actual Tailscale hostname.";
      }];
    }
    (lib.mkIf cfg.enable {
      fileSystems.${cfg.mountPoint} = {
        device = "${cfg.server}:/srv/storage/nfs";
        fsType = "nfs4";
        options = [
          "vers=4.2" "noauto" "x-systemd.automount" "x-systemd.idle-timeout=10min"
          "_netdev" "soft" "timeo=30" "retrans=3"
        ];
      };
    })
  ];
}
