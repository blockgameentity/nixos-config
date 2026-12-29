# Boot test for desu's public services: the real modules (edge, Vaultwarden,
# Forgejo) in a VM on desu's channel, checked end to end through Caddy.
#
# `config-eval` only proves the configuration evaluates. This proves the
# services start and answer: a broken setting, a renamed option that still
# evaluates, or a package update that no longer boots fails here instead of
# on the server.
#
# Two machines on one link:
#   server     the modules under test. Besides its usual test address it holds
#              173.245.48.1, inside a Cloudflare range (modules/edge.nix).
#   cloudflare a client that also holds 173.245.48.2, so it stands in for
#              Cloudflare's proxy: it passes the firewall and Caddy's
#              Cloudflare-only matcher. From its ordinary test address it is just
#              anyone on the internet, and must not get through.
#
# Only test plumbing differs from production: Caddy issues its own
# certificates (no ACME offline), and Vaultwarden's secrets file is empty.
#
#   nix build -L .#checks.x86_64-linux.services
#   nix run .#checks.x86_64-linux.services.driverInteractive   (to poke at it)
{ pkgs }:
let
  # Something to push to the registry.
  image = pkgs.dockerTools.buildImage {
    name = "hello";
    tag = "1";
    copyToRoot = pkgs.writeTextDir "hello" "hello";
  };
  cfAddress = host: {
    address = "173.245.48.${toString host}";
    prefixLength = 20;
  };
in
pkgs.testers.runNixOSTest {
  name = "desu-services";

  nodes.server =
    { lib, ... }:
    {
      imports = [
        ../modules/edge.nix
        ../modules/vaultwarden.nix
        ../modules/forgejo.nix
      ];
      desu.vaultwarden.enable = true;

      virtualisation.memorySize = 2048;
      virtualisation.podman.enable = true;
      environment.systemPackages = with pkgs; [ curl git git-lfs skopeo ];
      networking.interfaces.eth1.ipv4.addresses = [ (cfAddress 1) ];

      services.caddy.globalConfig = lib.mkAfter ''
        local_certs
        skip_install_trust
      '';
      # The unit only starts once the secrets file exists (modules/vaultwarden.nix).
      systemd.tmpfiles.rules = [
        "d /var/lib/secrets 0710 root root -"
        "f /var/lib/secrets/vaultwarden.env 0600 root root -"
      ];
    };

  nodes.cloudflare = {
    networking.interfaces.eth1.ipv4.addresses = [ (cfAddress 2) ];
    environment.systemPackages = [ pkgs.curl ];
  };

  testScript = ''
    import json
    import re

    def https(host, path, origin="173.245.48.1"):
        """curl a site the way Cloudflare's proxy reaches the origin."""
        return (
            "curl -sk --max-time 10 -o /dev/null -w '%{http_code}' "
            f"-H 'CF-Connecting-IP: 198.51.100.7' "
            f"--resolve {host}:443:{origin} https://{host}{path}"
        )

    def expect(host, path, code):
        got = cloudflare.succeed(https(host, path))
        assert got == str(code), f"{host}{path}: expected {code}, got {got}"

    start_all()

    with subtest("services start"):
        server.wait_for_unit("caddy.service")
        server.wait_for_unit("vaultwarden.service")
        server.wait_for_unit("forgejo.service")
        server.wait_for_open_port(443)
        server.wait_for_open_port(8222)
        server.wait_for_open_port(3030)
        server.wait_for_open_port(5000)
        cloudflare.wait_for_unit("network.target")

    with subtest("vault.desu.re: Vaultwarden through Caddy, /admin hidden"):
        cloudflare.wait_until_succeeds(https("vault.desu.re", "/alive") + " | grep -qx 200", timeout=60)
        expect("vault.desu.re", "/admin", 404)
        expect("vault.desu.re", "/admin/users", 404)

    with subtest("Forgejo: onion address only, no sign-up"):
        onion = server.succeed("cat /var/lib/tor/onion/forgejo/hostname").strip()
        assert re.fullmatch(r"[a-z2-7]{56}\.onion", onion), onion
        version = json.loads(server.succeed("curl -sf http://127.0.0.1:3030/api/v1/version"))
        print(f"forgejo {version['version']}")
        server.succeed("curl -sf -o /dev/null http://127.0.0.1:3030/explore/repos")
        page = server.succeed("curl -s http://127.0.0.1:3030/user/sign_up")
        assert 'name="email"' not in page, "the sign-up form is shown"
        # Tor is told to hand the onion's port 80 to Forgejo.
        server.succeed("systemctl is-active tor.service")
        # The old public name: Caddy has neither a site nor a certificate for it.
        cloudflare.fail(https("git.desu.re", "/api/v1/version"))
        # Nor is anything but the registry behind the tailnet port.
        server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5000/ | grep -qx 404")

    with subtest("Forgejo hands out onion links"):
        server.succeed(
            "runuser -u forgejo -- forgejo --work-path /var/lib/forgejo "
            "--config /var/lib/forgejo/custom/conf/app.ini admin user create --admin "
            "--username desu --email desu@example.org --password test-password "
            "--must-change-password=false"
        )
        repo = json.loads(server.succeed(
            "curl -sf -u desu:test-password --json '{\"name\":\"lfs\"}' http://127.0.0.1:3030/api/v1/user/repos"
        ))
        assert repo["clone_url"] == f"http://{onion}/desu/lfs.git", repo["clone_url"]

    with subtest("container registry: login, push and pull without the onion address"):
        server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5000/v2/ | grep -qx 401")
        server.succeed(
            "skopeo copy --dest-tls-verify=false --dest-creds desu:test-password --insecure-policy "
            "docker-archive:${image} docker://127.0.0.1:5000/desu/hello:1"
        )
        # As the container units do it (modules/apps.nix).
        server.succeed("echo test-password | podman login 127.0.0.1:5000 -u desu --password-stdin")
        server.succeed("podman pull 127.0.0.1:5000/desu/hello:1")

    with subtest("LFS over loopback, as github-sync.sh does it"):
        # The git configuration is cut out of the script itself.
        server.succeed(
            "mkdir -p /tmp/lfs/creds && cd /tmp/lfs && cp /var/lib/tor/onion/forgejo/hostname creds/onion && "
            "printf test-password > creds/github-mirror_forgejo.token && "
            "{ echo 'state=/tmp/lfs creds=/tmp/lfs/creds forge=http://127.0.0.1:3030'; "
            "sed -n '/^cat >\"$state\\/.gitconfig\"/,/^EOF$/p' ${../services/forgejo/github-sync.sh}; } > config.sh && "
            "bash -eu config.sh && sed -i 's/x-access-token/desu/' .gitconfig && cat .gitconfig >&2"
        )
        server.succeed(
            "export HOME=/tmp/lfs GIT_TERMINAL_PROMPT=0; cd /tmp/lfs && "
            "git config --global user.name t && git config --global user.email t@example.org && "
            "git init -q -b main work && cd work && git lfs install --local && git lfs track '*.bin' && "
            "head -c 100000 /dev/urandom > a.bin && git add -A && git commit -qm one && "
            "git remote add forgejo http://127.0.0.1:3030/desu/lfs.git && "
            "git lfs push forgejo main && git push -q forgejo main && "
            "rm -rf .git/lfs/objects && git lfs fetch forgejo main && git lfs fsck --objects"
        )

    with subtest("origin is Cloudflare-only"):
        # Anyone else: the firewall drops 80/443 outright.
        # ("server" in /etc/hosts is its Cloudflare-range address, so look up the other.)
        plain = server.succeed("ip -4 -o addr show eth1 | grep -o '192\\.168\\.[0-9.]*'").strip()
        cloudflare.fail(f"curl -sk --max-time 5 --resolve vault.desu.re:443:{plain} https://vault.desu.re/alive")
        # Past the firewall but not from Cloudflare (here: the server itself): Caddy answers 403.
        server.succeed(
            "curl -sk -o /dev/null -w '%{http_code}' --resolve vault.desu.re:443:127.0.0.1 "
            "https://vault.desu.re/alive | grep -qx 403"
        )
  '';
}
