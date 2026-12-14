# status.desu.re: one page with whether everything on desu is up (Gatus),
# behind the Authentik login (desu.edge forwardAuth; the provider and the
# embedded outpost's binding are in services/authentik/apps.yaml).
#
# Every public site is checked twice: its service on loopback (is it running)
# and its public URL through Cloudflare (does the world reach it), so a red
# row says which half broke. History is kept in SQLite under /var/lib/gatus.
{ config, lib, ... }:
let
  cfg = config.desu.status;
  port = 8085;
  # Sites behind a login answer 302 to a stranger; anything under 500 is up,
  # provided there was an answer: a failed DNS lookup or connection has status 0.
  sites = lib.filterAttrs (host: _: host != cfg.host) config.desu.edge.proxies;
  check = group: name: url: {
    inherit name group url;
    interval = "1m";
    conditions = [
      "[CONNECTED] == true"
      "[STATUS] < 500"
      "[RESPONSE_TIME] < 5000"
    ];
  };
in
{
  options.desu.status = {
    enable = lib.mkEnableOption "the status page (Gatus) behind Authentik";
    host = lib.mkOption {
      type = lib.types.str;
      default = "status.desu.re";
    };
  };

  config = lib.mkIf cfg.enable {
    services.gatus = {
      enable = true;
      settings = {
        web = {
          address = "127.0.0.1";
          inherit port;
        };
        storage = {
          type = "sqlite";
          path = "/var/lib/gatus/data.db";
        };
        ui = {
          title = "desu status";
          header = "desu";
          dark-mode = true;
        };
        endpoints =
          lib.mapAttrsToList (host: _: check "Public" host "https://${host}/") sites
          ++ lib.mapAttrsToList (host: site: check "Services" host "http://127.0.0.1:${toString site.port}/") sites
          ++ [
            {
              name = "PostgreSQL";
              group = "Services";
              url = "tcp://127.0.0.1:5432";
              interval = "1m";
              conditions = [ "[CONNECTED] == true" ];
            }
          ];
      };
    };

    desu.edge.proxies.${cfg.host} = {
      inherit port;
      forwardAuth = true;
    };
  };
}
