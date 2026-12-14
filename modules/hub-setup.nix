# `sudo hub-setup` on desu: every secret the hub's services need, made once
# (running it again only fills in what is missing), and the handoff the other
# machines collect with `hub join`. Nothing here is ever printed except the
# two things a person has to type somewhere: the ntfy password (the phone
# app) and, once, where Vaultwarden's invitation went.
#
#   ntfy          /var/lib/secrets/ntfy.env (the account + publishing token),
#                 ~desu/.config/hub/ntfy.token (hub serve publishes with it),
#                 /var/lib/secrets/ntfy-password (the phone's login)
#   Grafana       /var/lib/secrets/grafana-secret-key
#   Vaultwarden   /var/lib/secrets/vaultwarden.env (ADMIN_TOKEN hash) and
#                 vaultwarden-admin (its plain form); `--invite EMAIL` invites
#                 the account
#   sccache-dist  /var/lib/secrets/sccache-dist.env, desu's server token
#   registry      the private Forgejo organization `registry`, desu's pull
#                 token, the desktop's push token; copies the pinned TTML and
#                 SPAR images over from GHCR, digests unchanged
#   atuin         one account for the shared history
#   handoff       ~desu/hub-handoff/{all,HOST}/ for `hub join`
#
# Run it before switching to a configuration that needs these (it only uses
# services that already run: Forgejo for the registry), and once more after,
# for the steps that talk to the new services (Vaultwarden, atuin).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  user = config.desu.primaryUser;
  home = config.users.users.${user}.home;
  fleet = import ./hub-nodes.nix;
  forgejo = config.services.forgejo;
  # name@sha256:... of each pinned image, as it sits in the registry org.
  images = lib.filter (x: x != null) [
    config.desu.images.ttml
    config.desu.images.spar
  ];
  imageNames = lib.concatMapStringsSep " " (
    i: lib.removePrefix "git.desu.re/registry/" i
  ) images;
  setup = pkgs.writeShellApplication {
    name = "hub-setup";
    runtimeInputs = with pkgs; [
      coreutils
      gnused
      gnugrep
      curl
      jq
      openssl
      mkpasswd
      libargon2
      skopeo
      util-linux
      config.systemd.package
      config.services.atuin.package
      forgejo.package
    ];
    text = ''
      [ "$(id -u)" = 0 ] || { echo "run it with sudo" >&2; exit 1; }
      invite=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --invite) invite=$2; shift 2 ;;
          *) echo "usage: hub-setup [--invite EMAIL]" >&2; exit 2 ;;
        esac
      done
      umask 077
      secrets=/var/lib/secrets
      install -d -m 0710 -g caddy "$secrets"
      hand=${home}/hub-handoff
      install -d -m 0700 -o ${user} -g users "$hand" "$hand/all" "$hand/desktop" "$hand/laptop" "$hand/worker"
      # Lowercase hex of a fixed length: no pipe for pipefail to trip on
      # (tr | head dies of SIGPIPE).
      rnd() { local s; s=$(openssl rand -hex "$1"); printf '%s' "''${s:0:$1}"; }
      as_user() { runuser -u ${user} -- env HOME=${home} "$@"; }
      up() { curl -fsS -o /dev/null --max-time 3 "$1" 2>/dev/null; }
      step() { printf '\n== %s\n' "$*"; }

      step ntfy
      if [ ! -s $secrets/ntfy.env ]; then
        pw=$(rnd 24)
        # shellcheck disable=SC2016 # a literal $2a$ prefix: ntfy wants it
        hash=$(mkpasswd -m bcrypt -R 10 "$pw" | sed 's/^\$2b\$/$2a$/')
        token="tk_$(rnd 29)"
        printf "NTFY_AUTH_USERS='desu:%s:admin'\nNTFY_AUTH_TOKENS='desu:%s:hub-serve'\n" "$hash" "$token" > $secrets/ntfy.env
        printf '%s\n' "$pw" > $secrets/ntfy-password
        install -d -m 0700 -o ${user} -g users ${home}/.config ${home}/.config/hub
        printf '%s\n' "$token" > ${home}/.config/hub/ntfy.token
        chown ${user}:users ${home}/.config/hub/ntfy.token
        chmod 0600 ${home}/.config/hub/ntfy.token
        echo "made the ntfy account. Phone: ntfy app, server https://ntfy.desu.re, user desu,"
        echo "password: $pw  (also in $secrets/ntfy-password); subscribe to alerts and hub"
      else
        echo "ntfy: already set up (password in $secrets/ntfy-password)"
      fi
      systemctl try-restart ntfy-sh.service || true

      step Grafana
      [ -s $secrets/grafana-secret-key ] || { openssl rand -hex 32 > $secrets/grafana-secret-key; echo "made the secret key"; }
      systemctl try-restart grafana.service || true

      step Vaultwarden
      if [ ! -s $secrets/vaultwarden.env ]; then
        admin=$(rnd 40)
        hash=$(printf '%s' "$admin" | argon2 "$(openssl rand -base64 32)" -e -id -k 65540 -t 3 -p 4)
        printf "ADMIN_TOKEN='%s'\n" "$hash" > $secrets/vaultwarden.env
        printf '%s\n' "$admin" > $secrets/vaultwarden-admin
        echo "made the admin token"
      fi
      if [ -n "$invite" ]; then
        systemctl start vaultwarden.service
        for _ in $(seq 30); do up http://127.0.0.1:8222/alive && break; sleep 1; done
        jar=$(mktemp)
        curl -fsS -o /dev/null -c "$jar" --data-urlencode "token=$(cat $secrets/vaultwarden-admin)" http://127.0.0.1:8222/admin
        # The cookie is marked Secure (the site is https), so curl would not
        # send it back over loopback http by itself.
        cookie=$(awk '$6 == "VW_ADMIN" { print $7 }' "$jar"); rm -f "$jar"
        [ -n "$cookie" ] || { echo "Vaultwarden admin login failed" >&2; exit 1; }
        curl -fsS -o /dev/null -H "Cookie: VW_ADMIN=$cookie" -H 'Content-Type: application/json' \
          --data "$(jq -nc --arg e "$invite" '{email: $e}')" http://127.0.0.1:8222/admin/invite
        echo "invited $invite: create the account in a Bitwarden app (server https://vault.desu.re)"
      fi

      step sccache-dist
      if [ ! -s $secrets/sccache-dist.env ]; then
        printf 'SCCACHE_CLIENT_TOKEN=%s\nSCCACHE_SERVER_TOKEN=%s\n' "$(rnd 48)" "$(rnd 48)" > $secrets/sccache-dist.env
        echo "made the scheduler tokens"
      fi
      # shellcheck disable=SC1091
      . $secrets/sccache-dist.env
      printf '%s\n' "$SCCACHE_SERVER_TOKEN" > $secrets/sccache-dist-server.token
      printf '%s\n' "$SCCACHE_CLIENT_TOKEN" > "$hand/all/sccache-client.token"
      printf '%s\n' "$SCCACHE_SERVER_TOKEN" > "$hand/all/sccache-server.token"
      systemctl try-restart sccache-dist-scheduler.service sccache-dist-server.service || true
      systemctl start sccache-dist-scheduler.service sccache-dist-server.service 2>/dev/null || true

      step "registry (Forgejo)"
      fj() { runuser -u forgejo -- forgejo --work-path ${forgejo.stateDir} --config ${forgejo.customDir}/conf/app.ini "$@"; }
      api=http://127.0.0.1:${toString forgejo.settings.server.HTTP_PORT}/api/v1
      admin_user=$(fj admin user list --admin | awk 'NR == 2 { print $2 }')
      [ -n "$admin_user" ] || { echo "no Forgejo admin user" >&2; exit 1; }
      tok() { # file name scopes
        [ -s "$1" ] && return
        fj admin user generate-access-token --username "$admin_user" --token-name "$2" --scopes "$3" --raw > "$1"
        echo "made Forgejo token $2 ($3)"
      }
      tok $secrets/forgejo-setup.token hub-setup write:organization,write:package,read:user
      tok $secrets/forgejo-registry-token desu-pull read:package
      tok "$hand/desktop/registry.token" desktop-push write:package
      printf '%s\n' "$admin_user" > "$hand/desktop/registry.user"
      auth="Authorization: token $(cat $secrets/forgejo-setup.token)"
      if ! curl -fsS -o /dev/null -H "$auth" "$api/orgs/registry"; then
        curl -fsS -o /dev/null -H "$auth" -H 'Content-Type: application/json' \
          --data '{"username":"registry","visibility":"private","description":"Container images"}' "$api/orgs"
        echo "made the private organization registry"
      fi
      # The pinned images, copied from GHCR with their digests unchanged.
      creds="$admin_user:$(cat $secrets/forgejo-setup.token)"
      for img in ${imageNames}; do
        name=''${img%@*}; digest=''${img#*@}
        if skopeo inspect --raw --creds "$creds" "docker://git.desu.re/registry/$img" >/dev/null 2>&1; then
          echo "$name: already there"
          continue
        fi
        if [ ! -s $secrets/ghcr-token ]; then echo "$name: missing, and no $secrets/ghcr-token to copy it from GHCR" >&2; continue; fi
        echo "$name: copying $digest from GHCR"
        skopeo copy --quiet --preserve-digests \
          --src-creds "blockgameentity:$(cat $secrets/ghcr-token)" \
          --dest-creds "$creds" --dest-tls-verify=false \
          "docker://ghcr.io/blockgameentity/$img" "docker://127.0.0.1:${toString forgejo.settings.server.HTTP_PORT}/registry/$name:migrated"
      done

      step atuin
      if [ ! -s "$hand/all/atuin.key" ]; then
        if up http://127.0.0.1:${toString fleet.ports.atuin}/; then
          pw=$(rnd 32)
          as_user atuin register --username desu --email desu@desu.re --password "$pw" >/dev/null
          printf 'desu\n' > "$hand/all/atuin.user"
          printf '%s\n' "$pw" > "$hand/all/atuin.password"
          as_user atuin key > "$hand/all/atuin.key"
          as_user atuin sync >/dev/null || true
          echo "made the atuin account; this machine is logged in"
        else
          echo "atuin server not running yet: run hub-setup again after the switch"
        fi
      else
        echo "atuin: already set up"
      fi

      step handoff
      # Tokens from nix-cache-setup's older handoff folder.
      for f in ${home}/attic-handoff/*.token; do
        [ -e "$f" ] || continue
        h=$(basename "$f" .token)
        install -d -m 0700 -o ${user} -g users "$hand/$h"
        mv -f "$f" "$hand/$h/attic.token"
        echo "moved $h's cache token"
      done
      rmdir ${home}/attic-handoff 2>/dev/null || true
      chown -R ${user}:users "$hand"
      chmod -R go-rwx "$hand"
      echo "ready: on each machine, as yourself: hub join"
    '';
  };
in
{
  environment.systemPackages = [ setup ];
}
