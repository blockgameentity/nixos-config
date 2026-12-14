{ config, lib, ... }:
# Cloudflare ranges are shared with opt-in hosting sites.
# desu.edge.cloudflareRanges includes both IPv4 and IPv6 networks.
let
  # Review against https://www.cloudflare.com/ips-v4 and /ips-v6 before deployment.
  v4 = [
    "173.245.48.0/20"
    "103.21.244.0/22"
    "103.22.200.0/22"
    "103.31.4.0/22"
    "141.101.64.0/18"
    "108.162.192.0/18"
    "190.93.240.0/20"
    "188.114.96.0/20"
    "197.234.240.0/22"
    "198.41.128.0/17"
    "162.158.0.0/15"
    "104.16.0.0/13"
    "104.24.0.0/14"
    "172.64.0.0/13"
    "131.0.72.0/22"
  ];
  v6 = [
    "2400:cb00::/32"
    "2606:4700::/32"
    "2803:f800::/32"
    "2405:b500::/32"
    "2405:8100::/32"
    "2a06:98c0::/29"
    "2c0f:f248::/32"
  ];
  proxyType = lib.types.submodule {
    options = {
      port = lib.mkOption {
        type = lib.types.port;
        description = "Loopback port the site's service listens on.";
      };
      extraConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = "Extra Caddy directives for this site, e.g. `header Cache-Control \"no-store\"`.";
      };
      forwardAuth = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Put the site behind an Authentik login (the embedded outpost on
          127.0.0.1:9000, a forward-auth proxy provider for this host; see
          services/authentik/apps.yaml). Everything then runs in one `route`,
          in the written order: Caddy's default order would run `route` (and
          forward_auth) before the Cloudflare-only `respond`.
        '';
      };
    };
  };
in
{
  options.desu.edge = {
    cloudflareRanges = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = v4 ++ v6;
      readOnly = true;
    };
    # The one definition of a public site: Cloudflare-only, real client address
    # from CF-Connecting-IP, proxied to a loopback port. Modules add entries here
    # instead of writing their own Caddy block.
    proxies = lib.mkOption {
      type = lib.types.attrsOf proxyType;
      default = { };
      example = lib.literalExpression ''{ "git.desu.re" = { port = 3030; }; }'';
    };
  };
  config = {
    networking.firewall = {
      enable = true;
      allowedTCPPorts = [ 7881 ];
      allowedUDPPorts = [ 7882 ];
      extraCommands =
        lib.concatMapStringsSep "\n" (
          range: "iptables -A nixos-fw -s ${range} -p tcp -m multiport --dports 80,443 -j nixos-fw-accept"
        ) v4
        + "\n"
        + lib.concatMapStringsSep "\n" (
          range: "ip6tables -A nixos-fw -s ${range} -p tcp -m multiport --dports 80,443 -j nixos-fw-accept"
        ) v6;
    };
    # Certificates: Caddy gets Let's Encrypt certificates itself (ACME), as on the old
    # server. The domains are Cloudflare-proxied, so the HTTP-01 challenge arrives
    # from Cloudflare addresses and passes the firewall below; Cloudflare SSL mode
    # must be Full (strict). A DNS-only (grey cloud) record could not be validated.
    services.caddy = {
      enable = true;
      globalConfig = ''
        servers {
          protocols h1 h2
        }
      '';
      virtualHosts = lib.mapAttrs (
        _: site:
        let
          proxy = port: ''
            reverse_proxy 127.0.0.1:${toString port} {
              header_up X-Forwarded-For {http.request.header.CF-Connecting-IP}
              header_up X-Real-IP {http.request.header.CF-Connecting-IP}
            }
          '';
        in
        {
          extraConfig = ''
            @notCloudflare not remote_ip ${lib.concatStringsSep " " (v4 ++ v6)}
          ''
          + (
            if site.forwardAuth then
              ''
                route {
                  respond @notCloudflare 403
                  ${site.extraConfig}
                  @outpost path /outpost.goauthentik.io/*
                  handle @outpost {
                    ${proxy 9000}
                  }
                  forward_auth 127.0.0.1:9000 {
                    uri /outpost.goauthentik.io/auth/caddy
                    header_up X-Forwarded-For {http.request.header.CF-Connecting-IP}
                    copy_headers X-Authentik-Username X-Authentik-Email
                  }
                  ${proxy site.port}
                }
              ''
            else
              ''
                respond @notCloudflare 403
                ${site.extraConfig}
                ${proxy site.port}
              ''
          );
        }
      ) config.desu.edge.proxies;
    };
    desu.edge.proxies = {
      "chat.desu.re".port = 42295;
      "overleaf.desu.re".port = 1337;
      "ttml.desu.re".port = 8000;
    };
  };
}
