#!/bin/sh
# Every boot, as root: SSH on, never sleep, no indexing or background updates.
launchctl enable system/com.openssh.sshd
launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
pmset -a sleep 0 displaysleep 0 disksleep 0 standby 0 powernap 0 autorestart 0 womp 0 2>/dev/null || true
mdutil -a -i off >/dev/null 2>&1 || true
softwareupdate --schedule off >/dev/null 2>&1 || true
exit 0
