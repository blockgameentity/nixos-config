#!/bin/sh
# Run once from macOS Recovery's Terminal, after macOS is installed on the golden disk:
#   curl -fsS http://10.0.2.2:8090/setup.sh | sh
# (`ci-macos serve` serves this folder there.) Makes the runner user, skips Setup
# Assistant and installs the boot and job daemons (docs/macos-ci.md).
set -eux
D="/Volumes/Macintosh HD - Data"
[ -d "$D/private/var/db" ] || diskutil mount "Macintosh HD - Data"
N="$D/private/var/db/dslocal/nodes/Default"
U=runner
dscl -f "$N" localhost -create /Local/Default/Users/$U
dscl -f "$N" localhost -create /Local/Default/Users/$U UserShell /bin/zsh
dscl -f "$N" localhost -create /Local/Default/Users/$U RealName "CI runner"
dscl -f "$N" localhost -create /Local/Default/Users/$U UniqueID 501
dscl -f "$N" localhost -create /Local/Default/Users/$U PrimaryGroupID 20
dscl -f "$N" localhost -create /Local/Default/Users/$U NFSHomeDirectory /Users/$U
dscl -f "$N" localhost -passwd /Local/Default/Users/$U "$(head -c 24 /dev/urandom | base64)"
dscl -f "$N" localhost -append /Local/Default/Groups/admin GroupMembership $U
mkdir -p "$D/Users/$U/.ssh"
curl -fsS http://10.0.2.2:8090/authorized_keys -o "$D/Users/$U/.ssh/authorized_keys"
chmod 700 "$D/Users/$U/.ssh"; chmod 600 "$D/Users/$U/.ssh/authorized_keys"
chown -R 501:20 "$D/Users/$U"
mkdir -p "$D/private/etc/sudoers.d"
echo "$U ALL=(ALL) NOPASSWD: ALL" > "$D/private/etc/sudoers.d/$U"
chmod 440 "$D/private/etc/sudoers.d/$U"
touch "$D/private/var/db/.AppleSetupDone"
mkdir -p "$D/Library/DesuCI" "$D/Library/LaunchDaemons"
for f in boot.sh job.sh; do curl -fsS "http://10.0.2.2:8090/$f" -o "$D/Library/DesuCI/$f"; chmod 755 "$D/Library/DesuCI/$f"; done
for f in re.desu.ci.boot.plist re.desu.ci.job.plist; do curl -fsS "http://10.0.2.2:8090/$f" -o "$D/Library/LaunchDaemons/$f"; chmod 644 "$D/Library/LaunchDaemons/$f"; done
chown -R 0:0 "$D/Library/DesuCI" "$D/Library/LaunchDaemons"
echo SETUP-DONE
