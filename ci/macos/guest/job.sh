#!/bin/sh
# Every boot, as root (LaunchDaemon re.desu.ci.job). A CI clone gets a job disk: a
# tar archive written by the host's controller (ci/controller.py, macos_job_disk),
# whose first member is "desu-ci-job/". This unpacks it and runs its run.sh
# (ci/macos/run.sh), so the job's steps live in the repository, not in the image.
# The golden image boots without one, so this does nothing there.
set -u
find_job() {
  for dev in /dev/rdisk[0-9] /dev/rdisk[0-9][0-9]; do
    [ -e "$dev" ] || continue
    if [ "$(dd if="$dev" bs=512 count=1 2>/dev/null | head -c 12)" = "desu-ci-job/" ]; then
      echo "$dev"; return 0
    fi
  done
  return 1
}
dev=""
for _ in $(seq 20); do dev=$(find_job) && break; sleep 1; done
[ -n "$dev" ] || { echo "desu-ci: no job disk"; exit 0; }
echo "desu-ci: job disk $dev"
W=/private/var/ci-job
rm -rf "$W"
mkdir -m 700 "$W"
if dd if="$dev" bs=1m 2>/dev/null | tar -xf - -C "$W"; then
  /bin/sh "$W/desu-ci-job/run.sh" "$W/desu-ci-job"
  echo "desu-ci: run.sh exited $?"
else
  echo "desu-ci: unreadable job disk"
fi
shutdown -h now
