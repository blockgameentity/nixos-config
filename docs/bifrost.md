# Bifröst: the Discord ↔ Fluxer bridge

[Bifröst](https://github.com/KartoffelChipss/bifrost) (GPL-3.0) relays messages, replies,
attachments, emojis, stickers, embeds and polls between linked channels of a Discord
server and a server on our Fluxer (`chat.desu.re`). It is one Podman container on desu
(`modules/bifrost.nix`, unit `podman-bifrost`) with no open ports: it connects out to
Discord and to Fluxer's public API and gateway, found through Fluxer's
`/.well-known/fluxer`. Its SQLite database (which channels are linked, the webhooks
it made) is in `/srv/bifrost`, which the nightly backup includes.

The image is pinned by digest in `hosts/desu/local.nix` (`desu.bifrost.image`) and
follows the `latest` tag through the weekly image-update PRs
(`scripts/update-image.sh bifrost`).

## Setting it up

The container waits until `/var/lib/secrets/bifrost.env` exists.

1. **Discord bot**: <https://discord.com/developers/applications> → New Application.
   Copy the Application ID (General Information). Under Bot, reset and copy the token,
   and enable **Message Content Intent** under Privileged Gateway Intents.
2. **Fluxer bot**: on chat.desu.re, User Settings → Applications → Create Application.
   Copy its bot token and Application ID.
3. Your own user IDs on both sides (Developer Mode, right-click yourself → Copy ID),
   for the owner-only debug commands.
4. On desu, as root:

   ```sh
   install -m 600 /dev/null /var/lib/secrets/bifrost.env
   $EDITOR /var/lib/secrets/bifrost.env
   systemctl start podman-bifrost
   journalctl -u podman-bifrost -f     # prints both invite links
   ```

   ```sh
   BF_DISCORD_TOKEN=...
   BF_DISCORD_APP_ID=...
   BF_FLUXER_TOKEN=...
   BF_FLUXER_APP_ID=...
   BF_DISCORD_OWNER_ID=...
   BF_FLUXER_OWNER_ID=...
   ```

5. Invite both bots with the links from the log.

## Linking

The prefix is `!b ` (`BF_COMMAND_PREFIX` in `modules/bifrost.nix`). IDs come from
Developer Mode → Copy ID, on either side.

- Servers: `!b link <other server's ID>`, then `!b link confirm`.
- One channel: in that channel, `!b link <other channel's ID>`, then `!b link confirm`.
- Every channel with the same name: `!b autolink`, then `!b autolink confirm`.
- `!b list` shows the links, `!b help` the rest.

The web dashboard is off: it would need a public URL, OAuth secrets and a route in
`modules/edge.nix`.
