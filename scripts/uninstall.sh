#!/bin/bash
# StreamGuard Uninstall Script
# sudo ./scripts/uninstall.sh

set -e
[[ $EUID -ne 0 ]] && echo "Run as root: sudo ./scripts/uninstall.sh" && exit 1

REAL_USER="${SUDO_USER:-$(whoami)}"
REAL_HOME=$(eval echo "~$REAL_USER")

echo "Uninstalling StreamGuard…"

# ── System LaunchDaemon (pf rules) ──────────────────────────────────────────
launchctl bootout system/com.streamguard.pfrules 2>/dev/null || \
launchctl unload /Library/LaunchDaemons/com.streamguard.pfrules.plist 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.streamguard.pfrules.plist

# Also clean up old-style system daemon plist if present
launchctl bootout system/com.streamguard.daemon 2>/dev/null || \
launchctl unload /Library/LaunchDaemons/com.streamguard.daemon.plist 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.streamguard.daemon.plist

# ── User LaunchAgent — Swift daemon ─────────────────────────────────────────
DAEMON_AGENT="$REAL_HOME/Library/LaunchAgents/com.streamguard.daemon.plist"
sudo -u "$REAL_USER" launchctl unload "$DAEMON_AGENT" 2>/dev/null || true
rm -f "$DAEMON_AGENT"
pkill -x streamguard-daemon 2>/dev/null || true

# ── User LaunchAgent — menu-bar app ─────────────────────────────────────────
APP_AGENT="$REAL_HOME/Library/LaunchAgents/com.streamguard.app.plist"
sudo -u "$REAL_USER" launchctl unload "$APP_AGENT" 2>/dev/null || true
rm -f "$APP_AGENT"
pkill -x StreamGuard 2>/dev/null || true

# ── Remove binaries and app ──────────────────────────────────────────────────
rm -f /usr/local/bin/streamguard-daemon
rm -rf /Applications/StreamGuard.app

# ── Restore pf ───────────────────────────────────────────────────────────────
if [[ -f /etc/pf.conf.before-streamguard ]]; then
    cp /etc/pf.conf.before-streamguard /etc/pf.conf
    pfctl -f /etc/pf.conf 2>/dev/null || true
    echo "pf.conf restored from backup"
fi
rm -f /etc/pf.anchors/com.streamguard

# ── Restore DNS ───────────────────────────────────────────────────────────────
for iface in "Wi-Fi" "Ethernet" "Thunderbolt Bridge"; do
    networksetup -setdnsservers "$iface" empty 2>/dev/null || true
done

echo "StreamGuard removed. DNS and pf restored."
echo "(Config/cache remain in $REAL_HOME/Library/Application Support/StreamGuard — delete manually if desired)"
