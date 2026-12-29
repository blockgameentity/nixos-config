# status.desu.re: the one page for how everything is doing (Prometheus +
# Grafana on desu). It opens on the Status dashboard: every site up or down
# (checked through Cloudflare, and on loopback for the service itself),
# uptime, which machines are on, and every disk's SMART health. The Node
# Exporter Full dashboard has each machine's graphs in detail.
#
# Prometheus is the database behind it, with no page of its own: every machine
# runs the node and smartctl exporters on tailnet ports (modules/hub-fleet.nix),
# the blackbox exporter here checks the sites, and Prometheus scrapes them all
# and keeps 90 days. Grafana sits behind the Authentik login (desu.edge
# forwardAuth, services/authentik/apps.yaml) and trusts the username the
# outpost passes on, so there is no second login and no password. Everyone it
# lets in sees the dashboards (Viewer); the dashboards come from this
# repository, not from clicking.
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
  nodeAddress =
    name: node: if name == fleet.hub then "127.0.0.1" else "${host node}.${fleet.tailnet}";
  blackboxPort = config.services.prometheus.exporters.blackbox.port;
  sites = lib.filterAttrs (h: _: h != cfg.host) config.desu.edge.proxies;
  # One probe per site through Cloudflare (does the world reach it) and one on
  # loopback (is the service running), so a red row says which half broke.
  probes =
    lib.mapAttrsToList (h: _: {
      targets = [ "https://${h}/" ];
      labels = {
        site = h;
        via = "public";
      };
    }) sites
    ++ lib.mapAttrsToList (h: site: {
      targets = [ "http://127.0.0.1:${toString site.port}/" ];
      labels = {
        site = h;
        via = "local";
      };
    }) sites
    # Tor only (modules/forgejo.nix), so there is no public address to check.
    ++ lib.optional config.services.forgejo.enable {
      targets = [ "http://127.0.0.1:${toString config.services.forgejo.settings.server.HTTP_PORT}/" ];
      labels = {
        site = "Forgejo (Tor)";
        via = "local";
      };
    };
  blackboxConfig = pkgs.writeText "blackbox.yml" (
    builtins.toJSON {
      modules = {
        # Sites behind a login answer a redirect or 401/403 to a stranger: up.
        # Anything from 500 on, or no answer at all, is down.
        site = {
          prober = "http";
          timeout = "10s";
          http = {
            preferred_ip_protocol = "ip4";
            no_follow_redirects = true;
            valid_status_codes = [
              200
              201
              204
              301
              302
              303
              307
              308
              401
              403
              404
              405
            ];
          };
        };
        tcp = {
          prober = "tcp";
          timeout = "5s";
        };
      };
    }
  );
  probeJob = name: module: configs: {
    job_name = name;
    scrape_interval = "1m";
    metrics_path = "/probe";
    params.module = [ module ];
    static_configs = configs;
    relabel_configs = [
      {
        source_labels = [ "__address__" ];
        target_label = "__param_target";
      }
      {
        source_labels = [ "__param_target" ];
        target_label = "target";
      }
      {
        target_label = "__address__";
        replacement = "127.0.0.1:${toString blackboxPort}";
      }
    ];
  };
  # The Status dashboard, the page status.desu.re opens on.
  ds = {
    type = "prometheus";
    uid = "prometheus";
  };
  upDown = up: down: {
    mappings = [
      {
        type = "value";
        options = {
          "1" = {
            text = up;
            color = "green";
          };
          "0" = {
            text = down;
            color = if down == "Off" then "text" else "red";
          };
        };
      }
    ];
    color.mode = "thresholds";
    thresholds = {
      mode = "absolute";
      steps = [
        {
          color = "red";
          value = null;
        }
        {
          color = "green";
          value = 1;
        }
      ];
    };
  };
  timeline = y: h: title: expr: legend: up: down: {
    type = "state-timeline";
    inherit title;
    datasource = ds;
    gridPos = {
      inherit y h;
      x = 0;
      w = 24;
    };
    targets = [
      {
        refId = "A";
        inherit expr;
        legendFormat = legend;
      }
    ];
    fieldConfig = {
      defaults = upDown up down;
      overrides = [ ];
    };
    options = {
      showValue = "never";
      mergeValues = true;
      rowHeight = 0.8;
      legend.showLegend = false;
    };
  };
  stat = y: x: w: h: title: expr: legend: defaults: {
    type = "stat";
    inherit title;
    datasource = ds;
    gridPos = {
      inherit
        x
        y
        w
        h
        ;
    };
    targets = [
      {
        refId = "A";
        inherit expr;
        legendFormat = legend;
        instant = true;
      }
    ];
    fieldConfig = {
      inherit defaults;
      overrides = [ ];
    };
    options = {
      reduceOptions = {
        calcs = [ "lastNotNull" ];
        values = false;
      };
      colorMode = "background";
      graphMode = "none";
      textMode = "value_and_name";
      orientation = "auto";
    };
  };
  backupMetrics = "/var/lib/backup-metrics";
  # Completed oneshots disappear from the systemd collector. Persist the
  # result atomically across reboots, including failures during preparation.
  recordBackup = name: pkgs.writeShellScript "record-${name}" ''
    set -eu
    export PATH=${pkgs.coreutils}/bin
    file=${backupMetrics}/${name}.prom
    ok=0
    if [ "$SERVICE_RESULT" = success ]; then ok=1; fi
    {
      echo "desu_backup_success{backup=\"${name}\"} $ok"
      echo "desu_backup_completed_seconds{backup=\"${name}\"} $(date +%s)"
    } > "$file.tmp"
    chmod 0644 "$file.tmp"
    mv "$file.tmp" "$file"
  '';
  statusDashboard = pkgs.writeText "status.json" (
    builtins.toJSON {
      uid = "status";
      title = "Status";
      schemaVersion = 39;
      refresh = "1m";
      time = {
        from = "now-24h";
        to = "now";
      };
      links = [
        {
          title = "Machines in detail";
          type = "link";
          url = "/d/rYdddlPWk";
          icon = "dashboard";
        }
      ];
      panels = [
        (timeline 0 9 "Sites (through Cloudflare: does the world reach it)"
          ''probe_success{job="sites", via="public"}''
          "{{site}}"
          "Up"
          "Down"
        )
        (stat 9 0 24 4 "Uptime, last 30 days"
          ''avg_over_time(probe_success{job="sites", via="public"}[30d])''
          "{{site}}"
          {
            unit = "percentunit";
            decimals = 2;
            color.mode = "thresholds";
            thresholds = {
              mode = "absolute";
              steps = [
                {
                  color = "red";
                  value = null;
                }
                {
                  color = "orange";
                  value = 0.99;
                }
                {
                  color = "green";
                  value = 0.999;
                }
              ];
            };
          }
        )
        (timeline 13 9 "Services on desu (on loopback: is it running)"
          ''probe_success{job=~"sites|postgres", via="local"}''
          "{{site}}"
          "Up"
          "Down"
        )
        (timeline 22 5 "Machines" ''up{job="node"}'' "{{instance}}" "On" "Off")
        (stat 27 0 12 6 "Disk health (SMART)" "smartctl_device_smart_status" "{{instance}} {{device}}" (
          upDown "Healthy" "Failing"
        ))
        (stat 27 12 12 6 "Disk temperature" ''smartctl_device_temperature{temperature_type="current"}''
          "{{instance}} {{device}}"
          {
            unit = "celsius";
            color.mode = "thresholds";
            thresholds = {
              mode = "absolute";
              steps = [
                {
                  color = "green";
                  value = null;
                }
                {
                  color = "orange";
                  value = 50;
                }
                {
                  color = "red";
                  value = 60;
                }
              ];
            };
          }
        )
        (stat 33 0 12 4 "Last backup result"
          ''desu_backup_success{instance="desu"}'' "{{backup}}" (upDown "OK" "Failed"))
        (stat 33 12 12 4 "Time since last attempt"
          ''time() - desu_backup_completed_seconds{instance="desu",backup!="restore"}'' "{{backup}}" {
            unit = "s";
            color.mode = "thresholds";
            thresholds = {
              mode = "absolute";
              steps = [
                { color = "green"; value = null; }
                { color = "orange"; value = 108000; }
                { color = "red"; value = 172800; }
              ];
            };
          })
        (stat 37 0 24 5 "desu disk usage (bulk includes cloud)"
          ''1 - node_filesystem_avail_bytes{job="node",instance="desu",mountpoint=~"/|/srv/bulk|/mnt/bulk/(hdd|cold|games)"} / node_filesystem_size_bytes''
          "{{mountpoint}}" {
            unit = "percentunit";
            decimals = 1;
            color.mode = "thresholds";
            thresholds = {
              mode = "absolute";
              steps = [
                { color = "green"; value = null; }
                { color = "orange"; value = 0.85; }
                { color = "red"; value = 0.95; }
              ];
            };
          })
        # Wear, the early warning: the health flag above only flips once a disk
        # is already failing. SSDs: the share of their rated write endurance
        # used (NVMe "Percentage Used"; can pass 100%). HDDs: reallocated,
        # pending and uncorrectable sectors, NVMe: media errors; anything above
        # zero is worth a look, and a count that keeps rising means replace it.
        (stat 42 0 12 6 "SSD wear (rated life used)"
          "smartctl_device_percentage_used / 100" "{{instance}} {{device}}" {
            unit = "percentunit";
            decimals = 0;
            color.mode = "thresholds";
            thresholds = {
              mode = "absolute";
              steps = [
                { color = "green"; value = null; }
                { color = "orange"; value = 0.7; }
                { color = "red"; value = 0.9; }
              ];
            };
          })
        (stat 42 12 12 6 "Bad sectors and media errors"
          ''sum by (instance, device) (smartctl_device_attribute{attribute_name=~"Reallocated_Sector_Ct|Current_Pending_Sector|Offline_Uncorrectable", attribute_value_type="raw"}) or sum by (instance, device) (smartctl_device_media_errors)''
          "{{instance}} {{device}}" {
            decimals = 0;
            color.mode = "thresholds";
            thresholds = {
              mode = "absolute";
              steps = [
                { color = "green"; value = null; }
                { color = "orange"; value = 1; }
                { color = "red"; value = 10; }
              ];
            };
          })
        # comin (modules/deploy.nix): did the last fetch, evaluation, build and
        # switch of the deploy branch work.
        (stat 48 0 24 4 "Deployments (comin: deploy branch)"
          ''1 - max by (instance) ({job="comin", __name__=~"comin_last_(fetch|eval|build|deployment)_failed"})''
          "{{instance}}" (upDown "Deployed" "Failing"))
        (stat 52 0 18 5 "Checks from worker" "hub_watch_up" "{{probe}}" (upDown "OK" "Failed"))
        (stat 52 18 6 5 "Time since worker checked" "time() - hub_watch_timestamp_seconds" "{{instance}}" {
          unit = "s";
        })
      ];
    }
  );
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
      name = "status.json";
      path = statusDashboard;
    }
    {
      name = "node-exporter-full.json";
      path = nodeExporterFull;
    }
  ];
in
{
  options.desu.monitoring = {
    enable = lib.mkEnableOption "Prometheus + Grafana at status.desu.re";
    host = lib.mkOption {
      type = lib.types.str;
      default = "status.desu.re";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [ "d ${backupMetrics} 0755 root root -" ];
    services.prometheus.exporters.node.extraFlags = [
      "--collector.textfile.directory=${backupMetrics}"
    ];
    systemd.services.restic-backups-desu.serviceConfig.ExecStopPost =
      lib.mkAfter [ "-+${recordBackup "restic"}" ];
    systemd.services.bulk-history.serviceConfig.ExecStopPost = [ "-+${recordBackup "bulk-history"}" ];
    systemd.services.bulk-vault.serviceConfig.ExecStopPost = [ "-+${recordBackup "bulk-vault"}" ];
    systemd.services.worker-backup.serviceConfig.ExecStopPost = [ "-+${recordBackup "worker"}" ];
    systemd.services.fleet-restore-test.serviceConfig.ExecStopPost = [ "-+${recordBackup "restore"}" ];
    systemd.services.postgresqlBackup.serviceConfig.ExecStopPost =
      lib.mkAfter [ "-+${recordBackup "postgresql"}" ];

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
            targets = [ "${nodeAddress name node}:${toString fleet.ports.nodeExporter}" ];
            labels = {
              instance = name;
              kind = node.kind;
            };
          }) fleet.nodes;
        }
        {
          job_name = "smartctl";
          scrape_interval = "5m";
          static_configs = lib.mapAttrsToList (name: node: {
            targets = [ "${nodeAddress name node}:${toString fleet.ports.smartctl}" ];
            labels.instance = name;
          }) fleet.nodes;
        }
        {
          # comin on the machines that pull the deploy branch (modules/deploy.nix).
          job_name = "comin";
          static_configs = map (name: {
            targets = [ "${nodeAddress name fleet.nodes.${name}}:${toString fleet.ports.comin}" ];
            labels.instance = name;
          }) (lib.filter (name: fleet.nodes ? ${name}) [ "desu" "worker" ]);
        }
        (probeJob "sites" "site" probes)
        (probeJob "postgres" "tcp" [
          {
            targets = [ "127.0.0.1:5432" ];
            labels = {
              site = "PostgreSQL";
              via = "local";
            };
          }
        ])
        {
          job_name = "prometheus";
          static_configs = [ { targets = [ "127.0.0.1:${toString promPort}" ]; } ];
        }
      ];
    };

    services.prometheus.exporters.blackbox = {
      enable = true;
      listenAddress = "127.0.0.1";
      configFile = blackboxConfig;
    };

    services.grafana = {
      enable = true;
      settings = {
        dashboards.default_home_dashboard_path = "${statusDashboard}";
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
    systemd.services.grafana.serviceConfig.LoadCredential = [
      "secret-key:/var/lib/secrets/grafana-secret-key"
    ];

    desu.edge.proxies.${cfg.host} = {
      inherit port;
      forwardAuth = true;
    };
  };
}
