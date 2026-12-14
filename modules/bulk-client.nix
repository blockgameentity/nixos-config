# desu's /srv/bulk (every bulk disk as one folder, modules/bulk.nix) at the
# same path here, over NFSv4.2 on Tailscale; desu lists this machine in
# desu.bulk.share.clients. Mounted on first use and let go after 10 idle
# minutes; away from the tailnet, a look into it fails after a few seconds
# instead of hanging. (The small private share at /mnt/desu is
# modules/nfs-clients.nix.)
{
  fileSystems."/srv/bulk" = {
    device = "desu.taile365fb.ts.net:/srv/bulk";
    fsType = "nfs4";
    options = [
      "vers=4.2"
      "noauto"
      "x-systemd.automount"
      "x-systemd.idle-timeout=10min"
      "x-systemd.mount-timeout=15s"
      "_netdev"
      "soft"
      "timeo=30"
      "retrans=3"
      "noatime"
    ];
  };
}
