# Every machine, as hub sees it (github.com/blockgameentity/hub, home/hub.nix):
# which one keeps the queue, which ones run its jobs, which sleep and how to
# wake them. Each machine's copy of hub reads this, with its own name added.
{
  hub = "desu";
  nodes = {
    desu = {
      ssh = "desu@desu";
      kind = "server";
      queue.group = "mutq";
    };
    # The old DDR3 box (hosts/worker): runs queue jobs, suspends when idle,
    # woken by the hub (hub wake, hub queue balance). mac: its wired NIC, from
    # the install.
    worker = {
      ssh = "desu@worker";
      kind = "worker";
      queue.group = "mutq-worker";
      sleeps = true;
      mac = null;
      broadcast = "192.168.1.255";
    };
    desktop = {
      ssh = "desu@desktop-1";
      kind = "desktop";
    };
    laptop = {
      ssh = "desu@laptop";
      kind = "laptop";
    };
  };
}
