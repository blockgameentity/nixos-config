# Overleaf upgrades

Overleaf runs `rigon/sharelatex-full` (Overleaf CE with all of TeX Live and shell
escape), MongoDB 8.0 and Redis 7.4, pinned in `hosts/desu/local.nix`.

## 5.5.4 to 6.4.2

`overleaf-upgrade.service` runs `scripts/overleaf-upgrade.sh` once, before the
containers start, and leaves `/srv/overleaf/.upgraded-6` behind. In order:

1. Pull every image, then copy `/srv/overleaf` to `/srv/overleaf-pre-6`.
2. Start 5.5.7 on MongoDB 7 and flush the history queues.
3. Move binary files into the history store (`OVERLEAF_FILESTORE_MIGRATION_LEVEL`
   1, the script, then 2). 6.x reads them only from there.
4. Raise the feature compatibility version to 7.0, start MongoDB 8, raise it to 8.0.
5. Compare the document counts from before and after.

Overleaf is unreachable meanwhile. Follow it with `journalctl -fu overleaf-upgrade`.

Rehearsed on 2026-12-28 with the same script and a throwaway 5.5.4 project (official
5.5 images, the real 6.4.2 one): login, files, history and a PDF compile worked
after it, and killing it halfway put the old data back.

`overleaf-secret.service` makes `/var/lib/secrets/overleaf.env` with
`OVERLEAF_INVITE_TOKEN_SECRET`, which 6.2 and later need to start.

### If it fails

The script puts the 5.5 data back (the half-upgraded copy is kept as
`/srv/overleaf.failed`) and Overleaf stays down. `systemctl start podman-overleaf`
tries again. To return to 5.5.4, revert the commit.

### Going back after it succeeded

Revert the commit, and before it deploys, as root:

```console
systemctl stop podman-overleaf podman-overleaf-mongo podman-overleaf-redis
mv /srv/overleaf /srv/overleaf-6
cp -a --reflink=auto /srv/overleaf-pre-6 /srv/overleaf
rm /srv/overleaf/.complete
```

Everything written since the upgrade is lost. MongoDB cannot be downgraded in place.

### Cleaning up

After a few weeks, delete `/srv/overleaf-pre-6` and
`/srv/overleaf/data/data/old_user_files`, then remove the service and its script.

## Next versions

Read the [release notes](https://docs.overleaf.com/on-premises/release-notes), move
to the newest release of the current major first, then change the pin. For a MongoDB
major, set the feature compatibility version to the running major before the new one.
