# Bifröst (github.com/KartoffelChipss/bifrost): a bot that bridges channels between a
# Discord server and our Fluxer instance (chat.desu.re). One Podman container, no
# ports: it only connects out, to Discord and to Fluxer's public API and gateway.
# Its tokens live in /var/lib/secrets/bifrost.env; the container waits for that file
# (docs/bifrost.md).
{ config, lib, ... }:
let
  cfg = config.desu.bifrost;
in {
  options.desu.bifrost = {
    image = lib.mkOption {
      type = lib.types.str;
      description = "Bifröst image, pinned by digest (scripts/update-image.sh bifrost).";
    };
    environmentFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/secrets/bifrost.env";
      description = ''
        BF_DISCORD_TOKEN, BF_DISCORD_APP_ID, BF_FLUXER_TOKEN, BF_FLUXER_APP_ID and the
        owners' user IDs (BF_DISCORD_OWNER_ID, BF_FLUXER_OWNER_ID). Root-only.
      '';
    };
  };
  config = {
    # Its SQLite database (links between channels, webhooks) and settings.
    systemd.tmpfiles.rules = [ "d /srv/bifrost 0700 root root -" ];
    virtualisation.oci-containers.containers.bifrost = {
      inherit (cfg) image;
      volumes = [ "/srv/bifrost:/config" ];
      environmentFiles = [ cfg.environmentFile ];
      environment = {
        BF_FLUXER_AUTODISCOVERY_DOMAIN = config.desu.fluxer.domain;
        # Autodiscovery does not set this; the invite links it prints are built from it.
        BF_FLUXER_BASE_URL = "https://${config.desu.fluxer.domain}";
        BF_DB_DIALECT = "sqlite";
        BF_COMMAND_PREFIX = "!b ";
        # The dashboard would need a public URL, OAuth secrets and a proxy; the bot
        # is set up with commands instead.
        BF_ENABLE_WEB_DASHBOARD = "false";
      };
    };
    # Not started until the tokens exist (docs/bifrost.md); modules/apps.nix restarts
    # it whenever it exits once they do.
    systemd.services.podman-bifrost.unitConfig.ConditionPathExists = cfg.environmentFile;
  };
}
