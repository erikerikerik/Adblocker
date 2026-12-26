#!/bin/bash
# Emergency network recovery for StreamGuard.
# Restores DNS to DHCP/default and stops the StreamGuard user agents.

set -e

REAL_USER="${SUDO_USER:-$(whoami)}"
REAL_HOME=$(eval echo "~$REAL_USER")

echo "Recovering network settings..."

networksetup -listallnetworkservices 2>/dev/null \
    | grep -v "^\*" \
    | while IFS= read -r service; do
        networksetup -setdnsservers "$service" empty 2>/dev/null || true
    done

sudo -u "$REAL_USER" launchctl unload "$REAL_HOME/Library/LaunchAgents/com.streamguard.daemon.plist" 2>/dev/null || true
sudo -u "$REAL_USER" launchctl unload "$REAL_HOME/Library/LaunchAgents/com.streamguard.app.plist" 2>/dev/null || true

pkill -x streamguard-daemon 2>/dev/null || true
pkill -x StreamGuard 2>/dev/null || true

sudo dscacheutil -flushcache 2>/dev/null || dscacheutil -flushcache 2>/dev/null || true
sudo killall -HUP mDNSResponder 2>/dev/null || killall -HUP mDNSResponder 2>/dev/null || true

echo "Done. DNS has been restored to default/DHCP for all network services."
