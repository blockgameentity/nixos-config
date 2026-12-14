# Every machine, as hub sees it (github.com/blockgameentity/hub, home/hub.nix):
# which one keeps the queue, which ones run its jobs, which sleep and how to
# wake them, and where the shared services are on the tailnet. Each machine's
# copy of hub reads this, with its own name added. Also read by the NixOS
# modules that need the same facts (modules/hub-fleet.nix).
let
  tailnet = "taile365fb.ts.net";
  desu = "desu.${tailnet}";
in
{
  inherit tailnet;
  hub = "desu";
  # Ports on desu, tailnet only (modules/hub-fleet.nix opens them on tailscale0).
  ports = {
    serve = 7480; # hub serve: wake, the shared clipboard, ntfy publishing
    smartctl = 9633; # Prometheus smartctl exporter (every machine with disks)
    journal = 19532; # systemd-journal-remote: every machine's logs
    scheduler = 10600; # sccache-dist scheduler
    buildServer = 10501; # sccache-dist build servers (every builder)
    atuin = 8888; # atuin sync server: the shared shell history
    nodeExporter = 9100; # Prometheus node exporter (every machine)
  };
  services = {
    serve = "http://${desu}:7480";
    notify = "http://${desu}:7480/notify"; # hub serve adds the ntfy token
    flake = "github:blockgameentity/nixos-config";
    flake_dir = "/etc/nixos";
    cache = desu;
    build_scheduler = "http://${desu}:10600";
    # Image pushes (scripts/publish-image.sh), around Cloudflare (modules/forgejo.nix).
    registry = "${desu}:5000";
  };
  nodes = {
    desu = {
      ssh = "desu@desu";
      kind = "server";
      queue.group = "mutq";
      builds = true;
    };
    # The old DDR3 box (hosts/worker): runs queue jobs, suspends when idle,
    # woken by the hub (hub wake, hub queue balance, hub build, Nix builds).
    # mac: its wired NIC, from the install.
    worker = {
      ssh = "desu@worker";
      kind = "worker";
      queue.group = "mutq-worker";
      sleeps = true;
      builds = true;
      mac = "98:ee:cb:4c:21:e4";
      broadcast = "192.168.1.255";
    };
    # Woken from anywhere with `hub wake desktop` (enp3s0, Wake-on-LAN in
    # hosts/desktop; the BIOS must allow waking from PCIe/LAN as well), and by
    # `hub build` when it is off, so it joins the build swarm.
    desktop = {
      ssh = "desu@desktop-1";
      kind = "desktop";
      builds = true;
      mac = "7c:57:58:fd:7c:0f";
      broadcast = "192.168.1.255";
    };
    # Builds with the others while it is on (no Wake-on-LAN: it is never woken).
    laptop = {
      ssh = "desu@laptop";
      kind = "laptop";
      builds = true;
    };
  };
}
