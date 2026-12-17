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
        cloudflare.wait_for_unit("network.target")

    with subtest("vault.desu.re: Vaultwarden through Caddy, /admin hidden"):
        cloudflare.wait_until_succeeds(https("vault.desu.re", "/alive") + " | grep -qx 200", timeout=60)
        expect("vault.desu.re", "/admin", 404)
        expect("vault.desu.re", "/admin/users", 404)

    with subtest("git.desu.re: Forgejo through Caddy, public browsing, no sign-up"):
        cloudflare.wait_until_succeeds(https("git.desu.re", "/api/v1/version") + " | grep -qx 200", timeout=60)
        version = json.loads(cloudflare.succeed(
            "curl -sk --resolve git.desu.re:443:173.245.48.1 https://git.desu.re/api/v1/version"
        ))
        print(f"forgejo {version['version']}")
        expect("git.desu.re", "/explore/repos", 200)
        page = cloudflare.succeed(
            "curl -sk --resolve git.desu.re:443:173.245.48.1 https://git.desu.re/user/sign_up"
        )
        assert 'name="email"' not in page, "the sign-up form is shown"

    with subtest("container registry: proxied to Forgejo, which asks for a login"):
        server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5000/v2/ | grep -qx 401")
        server.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5000/ | grep -qx 404")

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
