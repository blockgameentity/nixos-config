# File hosting, identity and network access

## Implemented configuration

`modules/hosting.nix` is imported only on desu and all services default to disabled. It provides
Zipline 4.8.4, OxiCloud 0.10.1, Authentik 2026.8.7 by verified image digest, a loopback WebDAV
forwarder and a separate NFSv4.2 export. Enabling any persistent service requires
`desu.storage.enable`; required services depend on the storage mount and cannot write fallback
files on the root filesystem. PostgreSQL retains its stable NixOS versioned data path by default;
mixed Btrfs RAID1 does not guarantee SSD placement.

The application packages are built by Nix from the separate `nixpkgs-apps` revision. This avoids
stable Zipline 4.7.0's `CVE-2026-33672` marker without switching the stable server OS or Rust tools
to unstable. Authentik uses host networking with application listeners on loopback, not published
container ports. Caddy rejects non-Cloudflare source ranges, overwrites forwarded client addresses
with `CF-Connecting-IP`, and disables caching for OxiCloud/Authentik. Zipline public files remain
available through its intentional unauthenticated file routes; dashboards and APIs are not made
public by this proxy configuration.

## Secrets (never in Git or the Nix store)

Create root-owned 0600 files under `/var/lib/secrets`. Run preflight only after selecting services:

```console
sudo install -d -m 0700 /var/lib/secrets
sudo python3 scripts/preflight.py --hosting all
```

| File | Required values |
| --- | --- |
| `zipline.env` | `CORE_SECRET=<random>`, `OAUTH_OIDC_CLIENT_ID=zipline`, `OAUTH_OIDC_CLIENT_SECRET=<random>` |
| `oxicloud.env` | `OXICLOUD_JWT_SECRET=<random>`, `OXICLOUD_OIDC_CLIENT_SECRET=<random>` |
| `authentik.env` | `AUTHENTIK_SECRET_KEY=<random>`, `AUTHENTIK_POSTGRESQL__PASSWORD=<random>`, `DISCORD_CLIENT_ID=<id>`, `DISCORD_CLIENT_SECRET=<random>`, `OXICLOUD_OIDC_CLIENT_SECRET=<same as oxicloud.env>`, `ZIPLINE_OIDC_CLIENT_SECRET=<same as zipline.env>` |
| `discord-allowlist` | One approved immutable numeric Discord user ID per line; blank lines and `#` comments allowed, also after an ID (`123456789012345678 # alice`) |

Also give the Authentik PostgreSQL role the matching password with an administrative `psql`
session, and use the same password only in its runtime environment file. Do not echo files into
shell history. Discord `identify` is sufficient for the immutable ID; `email` is optional and is
not used for allowlist matching.

## Discord and Authentik

Create Discord OAuth redirect
`https://auth.desu.re/source/oauth/callback/discord/`; the client ID and secret go in the
Authentik environment file as `DISCORD_CLIENT_ID`/`DISCORD_CLIENT_SECRET`. Everything else is the
checked-in `services/authentik/discord-allowlist.yaml` blueprint, which the worker container mounts
from the Nix store (a change restarts it) and applies on start. It creates the Discord
source with the default source authentication/enrollment flows, puts it on the default login page,
and binds a policy that reads the profile's `oauth_userinfo.id`, loads
`/run/secrets/discord-allowlist`, and fails closed if either is unavailable.

The blueprint binds the policy to the Discord source so source authentication and enrollment both
use the same allowlist, which runs before an account is created or logged in;
a live Discord login was tested on 2026-12-09. Removing an ID blocks new Discord logins but does not
automatically erase existing application sessions or public links.

The `services/authentik/apps.yaml` blueprint (also mounted into the worker) creates the
confidential OIDC providers/applications for `zipline` and `oxicloud`, with redirects
`https://i.desu.re/api/auth/oauth/oidc` and `https://files.desu.re/api/auth/oidc/callback`, and
the `oxicloud-admins` group whose members are OxiCloud admins. Their client secrets are read from
`authentik.env` and must match the ones in the app files above. Keep issuer/subject linking; OxiCloud email auto-linking is disabled. Do not enable another
source or local enrollment without equivalent approval policies.

For revocation: remove the Discord ID, invalidate Authentik sessions and refresh tokens, deactivate
or remove the user's Zipline/OxiCloud accounts, revoke application/API tokens and OxiCloud DAV app
passwords, and review public shares. Public links may remain accessible until explicitly revoked.
Retain an Authentik recovery key/password in the independent vault; do not put it in the repository.

## OxiCloud capabilities and limits

The configured local backend uses OxiCloud's content hashes, optional logical quotas, native OIDC,
public/permanent/expiring shares and individually revocable WebDAV app passwords. Registration is
OIDC-only; approved Authentik identities provision local accounts. The initial logical default is
50 GiB (`defaultQuotaBytes`), with per-user administrator overrides. WebDAV uses
`https://files.desu.re/dav`; users create their own app password after OIDC login. Linux can mount
with davfs2/systemd, Windows with Map Network Drive using that endpoint, and rclone can use a
`webdav` remote with `vendor = other`, the `/dav` URL and an obscured app password. All paths pass
through OxiCloud authorization and quota logic.

OxiCloud documentation states share expiry hides a link without deleting data, and that automatic
file expiry is not currently provided. Do not run custom deletion against `.blobs`: deduplicated
reference counts and trash semantics would be bypassed. Deduplication and logical/physical usage
must be measured on the live service before making quota-security claims. Range/resume behavior,
Cloudflare chunking and WebDAV large transfers require live acceptance tests.

## Zipline uploads

After creating an approved user's API token in its private dashboard, upload with:

```console
curl -fsS -H 'authorization: <token>' -F 'file=@screenshot.png' https://i.desu.re/api/upload
```

Zipline is configured for 64 MiB chunks with a 95 MiB chunk maximum. Public sharing and Discord
embeds need a live anonymous-fetch test. Keep registration disabled; OIDC registration creates only
identities that passed Authentik.

## Cloudflare

Create proxied DNS records for `i.desu.re`, `files.desu.re` and `auth.desu.re`, use Full (strict)
TLS and retain the origin firewall. Do not cache authenticated responses, WebDAV, shares or login
callbacks. Verify the current request-body limit for the actual Cloudflare plan; the commonly
documented 100 MiB Free/Pro ceiling is not assumed to be every plan's limit. Chunked uploads do not
make ordinary WebDAV clients resumable.

## Tailscale and NFS

Enable `webdavTailscale` only with OxiCloud, then configure `tailscale serve` outside Git to forward
an approved tailnet HTTPS name to `https://127.0.0.1:8443` (or `http://127.0.0.1:8443` when using
Tailscale's appropriate HTTP backend mode). This listener is loopback-only and uses the same
OxiCloud application authorization, not a separate file tree. Restrict the tailnet ACL to trusted
devices/users. Large WebDAV transfers here avoid Cloudflare but still depend on client/server HTTP
semantics.

The NFS export is an independent ordinary directory at `/srv/storage/nfs`, never OxiCloud's blob
store. NFSv4.2 is restricted to tailscale0 and explicit `nfsClients`; all users are squashed to
nobody, including root. AUTH_SYS trusts the tailnet endpoint's UID assertions, not per-user
cryptographic identity. Do not treat this as multi-tenant security; use tailnet device ACLs and a
dedicated trusted export. No Kerberos/NFS identity complexity is added silently.

Example client (enabled deliberately on desktop/laptop):

```nix
fileSystems."/mnt/desu" = {
  device = "desu.example.ts.net:/srv/storage/nfs";
  fsType = "nfs4";
  options = [ "vers=4.2" "noauto" "x-systemd.automount" "x-systemd.idle-timeout=10min"
              "_netdev" "soft" "timeo=30" "retrans=3" ];
};
```

Replace the hostname with the server's real tailnet name outside public operational records.
`noauto`/automount avoids blocking workstation boot. NFS and WebDAV expose different data and are
not interchangeable views of OxiCloud files.

## Required live acceptance tests

Test approved/unapproved Discord login and enrollment, existing-account login, alternate flows,
session revocation and account-linking attempts. Verify private UI/API denial, user isolation,
logical quota enforcement, deduplication, interrupted/resumed/concurrent uploads, public/permanent/
expiring links, anonymous range downloads and WebDAV app-password revocation. Test non-Cloudflare
origin access and cache behavior. Run disposable service and storage-failure tests before enabling
production. No OAuth, Cloudflare, real Google Drive, physical RAID or end-to-end file transfer test
has been performed by the repository checks.
