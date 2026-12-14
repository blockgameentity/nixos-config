# grafana.desu.re: graphs of every machine (Prometheus + Grafana on desu).
#
# Every machine runs the node exporter on its tailnet port
# (modules/hub-fleet.nix); Prometheus on desu scrapes them all over the tailnet
# and keeps 90 days. Grafana sits behind the Authentik login (desu.edge
# forwardAuth, services/authentik/apps.yaml) and trusts the username the
# outpost passes on, so there is no second login and no password. Everyone it
# lets in sees the dashboards (Viewer); the dashboards come from this
# repository, not from clicking.
#
# ntfy is the other half: Grafana shows how things are going, ntfy tells you
# when something broke.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desu.monitoring;
  fleet = import ./hub-nodes.nix;
  port = 3001;
  promPort = 9090;
  host = node: lib.last (lib.splitString "@" node.ssh);
  # Node Exporter Full (grafana.com 1860, revision 41), pointed at our
  # Prometheus instead of an import-time input.
  nodeExporterFull = pkgs.runCommand "node-exporter-full.json" { } ''
    sed 's/''${DS_PROMETHEUS}/prometheus/g' ${
      pkgs.fetchurl {
        name = "node-exporter-full-41.json";
        url = "https://grafana.com/api/dashboards/1860/revisions/41/download";
        sha256 = "0fwm95q12pjsc342ckdbvbixv8p7s87riliv314073xj8v220b0k";
      }
    } > $out
  '';
  dashboards = pkgs.linkFarm "grafana-dashboards" [
    {
      name = "node-exporter-full.json";
      path = nodeExporterFull;
    }
  ];
in
{
  options.desu.monitoring = {
    enable = lib.mkEnableOption "Prometheus + Grafana at grafana.desu.re";
    host = lib.mkOption {
      type = lib.types.str;
      default = "grafana.desu.re";
    };
  };

  config = lib.mkIf cfg.enable {
    services.prometheus = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = promPort;
      retentionTime = "90d";
      globalConfig.scrape_interval = "30s";
      scrapeConfigs = [
        {
          job_name = "node";
          static_configs = lib.mapAttrsToList (name: node: {
            targets = [
              "${
                if name == fleet.hub then "127.0.0.1" else "${host node}.${fleet.tailnet}"
              }:${toString fleet.ports.nodeExporter}"
            ];
            labels = {
              instance = name;
              kind = node.kind;
            };
          }) fleet.nodes;
        }
        {
          job_name = "prometheus";
          static_configs = [ { targets = [ "127.0.0.1:${toString promPort}" ]; } ];
        }
      ];
    };

    services.grafana = {
      enable = true;
      settings = {
        server = {
          http_addr = "127.0.0.1";
          http_port = port;
          domain = cfg.host;
          root_url = "https://${cfg.host}/";
          enforce_domain = false;
        };
        # Made by `sudo hub-setup`; encrypts data source secrets in the DB.
        security = {
          secret_key = "$__file{/run/credentials/grafana.service/secret-key}";
          cookie_secure = true;
          disable_gravatar = true;
        };
        # Authentik already logged the visitor in; Caddy passes the name on.
        "auth.proxy" = {
          enabled = true;
          header_name = "X-Authentik-Username";
          header_property = "username";
          auto_sign_up = true;
          whitelist = "127.0.0.1, ::1";
        };
        auth.disable_login_form = true;
        users = {
          allow_sign_up = false;
          auto_assign_org_role = "Viewer";
          default_theme = "dark";
        };
        analytics = {
          reporting_enabled = false;
          check_for_updates = false;
          check_for_plugin_updates = false;
        };
        news.news_feed_enabled = false;
      };
      provision = {
        enable = true;
        datasources.settings.datasources = [
          {
            name = "Prometheus";
            uid = "prometheus";
            type = "prometheus";
            url = "http://127.0.0.1:${toString promPort}";
            isDefault = true;
          }
        ];
        dashboards.settings.providers = [
          {
            name = "fleet";
            options.path = dashboards;
            allowUiUpdates = false;
          }
        ];
      };
    };
    systemd.services.grafana.unitConfig.ConditionPathExists = "/var/lib/secrets/grafana-secret-key";
    systemd.services.grafana.serviceConfig.LoadCredential = [ "secret-key:/var/lib/secrets/grafana-secret-key" ];

    desu.edge.proxies.${cfg.host} = {
      inherit port;
      forwardAuth = true;
    };
  };
}
