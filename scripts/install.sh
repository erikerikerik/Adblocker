#!/bin/bash
# StreamGuard Install Script
# Run from the project root: sudo ./scripts/install.sh
# Requires: Xcode Command Line Tools (xcode-select --install)
#
# Architecture:
#   • com.streamguard.daemon   — user LaunchAgent (Swift binary, port 5300)
#   • com.streamguard.app      — user LaunchAgent (SwiftUI menu-bar app)
# DNS routing is opt-in. The installer no longer points system DNS at
# StreamGuard automatically because that can strand the machine if the proxy
# path fails.

set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
info()    { echo -e "${BLUE}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

# Detect the real user even when running under sudo
REAL_USER="${SUDO_USER:-$(whoami)}"
REAL_HOME=$(eval echo "~$REAL_USER")

detect_interface() {
    networksetup -listallnetworkservices 2>/dev/null \
        | grep -v "^\*" \
        | grep -iE "wi-fi|wifi|ethernet|thunderbolt" \
        | head -1
}

INTERFACE=$(detect_interface)

detect_bootstrap_upstream() {
    local dns=""

    if [[ -n "$INTERFACE" ]]; then
        dns=$(networksetup -getdnsservers "$INTERFACE" 2>/dev/null \
            | awk '$0 ~ /^[0-9]+(\.[0-9]+){3}$/ && $0 != "127.0.0.1" { print; exit }')
    fi

    if [[ -z "$dns" ]]; then
        dns=$(scutil --dns 2>/dev/null \
            | awk '/nameserver\[[0-9]+\] :/ && $3 ~ /^[0-9]+(\.[0-9]+){3}$/ && $3 != "127.0.0.1" { print $3; exit }')
    fi

    echo "${dns:-1.1.1.1}"
}

BOOTSTRAP_UPSTREAM=$(detect_bootstrap_upstream)

echo ""
echo "  ╔══════════════════════════════════╗"
echo "  ║   StreamGuard Installer v1.3c    ║"
echo "  ╚══════════════════════════════════╝"
echo ""

# Check root
[[ $EUID -ne 0 ]] && error "Please run as root: sudo ./scripts/install.sh"

# Check Swift
command -v swift &>/dev/null || error "Swift not found. Install Xcode or swift.org toolchain."
SWIFT_BIN="$(command -v swift)"
info "Swift: $($SWIFT_BIN --version 2>&1 | head -1)"

# Build
info "Building StreamGuard (release)…"
cd "$PROJECT_DIR"
if [[ -d "$PROJECT_DIR/.build" ]]; then
    chown -R "$REAL_USER" "$PROJECT_DIR/.build" 2>/dev/null || true
fi
sudo -u "$REAL_USER" env HOME="$REAL_HOME" "$SWIFT_BIN" build -c release --arch arm64 2>&1 \
    | grep -E "(error:|Build complete|Compiling)" || true

BUILD_DIR="$PROJECT_DIR/.build/arm64-apple-macosx/release"
[[ -f "$BUILD_DIR/StreamGuardDaemon" ]] || error "Daemon binary not found. Build may have failed."
[[ -f "$BUILD_DIR/StreamGuard" ]]       || error "App binary not found. Build may have failed."

success "Build complete"

# Install daemon binary
info "Installing daemon to /usr/local/bin…"
install -m 755 "$BUILD_DIR/StreamGuardDaemon" /usr/local/bin/streamguard-daemon

# Ad-hoc sign (helps with Gatekeeper quarantine on some systems, but not required for LaunchAgent)
info "Signing daemon binary (ad-hoc)…"
codesign --sign - --force --preserve-metadata=entitlements \
    /usr/local/bin/streamguard-daemon 2>/dev/null || \
codesign --sign - --force /usr/local/bin/streamguard-daemon || true
success "Daemon installed"

# Create log directories
mkdir -p /Library/Logs/StreamGuard
chmod 755 /Library/Logs/StreamGuard
mkdir -p "$REAL_HOME/Library/Logs/StreamGuard"
chown "$REAL_USER" "$REAL_HOME/Library/Logs/StreamGuard"

# Remove legacy pf redirect from older installs. DNS mode now works by
# explicitly setting the chosen network service DNS server to 127.0.0.1.
launchctl bootout system/com.streamguard.pfrules  2>/dev/null || true
launchctl bootout system/com.streamguard.daemon   2>/dev/null || true
launchctl unload /Library/LaunchDaemons/com.streamguard.pfrules.plist  2>/dev/null || true
launchctl unload /Library/LaunchDaemons/com.streamguard.daemon.plist   2>/dev/null || true
rm -f /Library/LaunchDaemons/com.streamguard.pfrules.plist
rm -f /Library/LaunchDaemons/com.streamguard.daemon.plist
rm -f /etc/pf.anchors/com.streamguard

# ---------------------------------------------------------------------------
# 3.  USER LaunchAgent — Swift daemon (no root, no signing enforcement)
# ---------------------------------------------------------------------------
info "Installing Swift daemon as user LaunchAgent…"

AGENT_DIR="$REAL_HOME/Library/LaunchAgents"
mkdir -p "$AGENT_DIR"

DAEMON_AGENT="$AGENT_DIR/com.streamguard.daemon.plist"

# Write plist with real home path and current resolver substituted
sed -e "s|__HOME__|$REAL_HOME|g" \
    -e "s|__UPSTREAM_DNS__|$BOOTSTRAP_UPSTREAM|g" \
    "$PROJECT_DIR/LaunchDaemon/com.streamguard.daemon.plist" > "$DAEMON_AGENT"
chown "$REAL_USER" "$DAEMON_AGENT"
chmod 644          "$DAEMON_AGENT"

# Stop any running instance of the daemon
pkill -x streamguard-daemon 2>/dev/null || true
sleep 0.5

# Unload old version if loaded, then load fresh
sudo -u "$REAL_USER" launchctl unload "$DAEMON_AGENT" 2>/dev/null || true
sudo -u "$REAL_USER" launchctl load -w "$DAEMON_AGENT"
sleep 1

# Verify daemon started
if pgrep -x streamguard-daemon &>/dev/null; then
    success "Swift daemon is running (port 5300, fallback DNS $BOOTSTRAP_UPSTREAM)"
else
    warn "Daemon may not have started — check $REAL_HOME/Library/Logs/StreamGuard/daemon-error.log"
fi

# ---------------------------------------------------------------------------
# 4.  Install the UI app bundle
# ---------------------------------------------------------------------------
APP_SRC="$BUILD_DIR/StreamGuard"
APP_DEST="/Applications/StreamGuard.app"
MACOS_DIR="$APP_DEST/Contents/MacOS"
RES_DIR="$APP_DEST/Contents/Resources"

info "Creating StreamGuard.app bundle…"
rm -rf "$APP_DEST"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$APP_SRC" "$MACOS_DIR/StreamGuard"
chmod 755 "$MACOS_DIR/StreamGuard"

cat > "$APP_DEST/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>     <string>StreamGuard</string>
    <key>CFBundleIdentifier</key>     <string>com.streamguard.app</string>
    <key>CFBundleName</key>           <string>StreamGuard</string>
    <key>CFBundleVersion</key>        <string>1.3c</string>
    <key>CFBundleShortVersionString</key> <string>1.3c</string>
    <key>LSUIElement</key>            <true/>
    <key>NSPrincipalClass</key>       <string>NSApplication</string>
    <key>CFBundlePackageType</key>    <string>APPL</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSMinimumSystemVersion</key> <string>13.0</string>
</dict>
</plist>
PLIST

success "StreamGuard.app installed to /Applications"

# ---------------------------------------------------------------------------
# 5.  USER LaunchAgent — menu-bar app
# ---------------------------------------------------------------------------
info "Installing menu-bar app LaunchAgent…"
APP_AGENT="$AGENT_DIR/com.streamguard.app.plist"
cp "$PROJECT_DIR/LaunchDaemon/com.streamguard.app.plist" "$APP_AGENT"
chown "$REAL_USER" "$APP_AGENT"
chmod 644          "$APP_AGENT"

pkill -x StreamGuard 2>/dev/null || true
sleep 0.5
sudo -u "$REAL_USER" launchctl unload "$APP_AGENT" 2>/dev/null || true
sudo -u "$REAL_USER" launchctl load -w "$APP_AGENT"
success "Menu bar app launched and will auto-start at login"

# ---------------------------------------------------------------------------
# 6.  DNS mode is opt-in
# ---------------------------------------------------------------------------
if [[ -n "$INTERFACE" ]]; then
    warn "DNS was NOT changed. To opt into legacy DNS mode:"
    warn "  networksetup -setdnsservers \"$INTERFACE\" 127.0.0.1"
else
    warn "DNS was NOT changed. To opt into legacy DNS mode:"
    warn "  networksetup -setdnsservers \"Wi-Fi\" 127.0.0.1"
fi

echo ""
echo -e "${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║  StreamGuard installed successfully!     ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}"
echo ""
echo -e "  → DNS proxy available on ${BLUE}127.0.0.1:5300${NC}"
echo -e "  → Daemon and menu-bar app auto-start at login"
echo -e "  → System DNS left unchanged for safety"
echo -e "  → Daemon logs: ${BLUE}$REAL_HOME/Library/Logs/StreamGuard/${NC}"
echo ""
echo -e "  ${YELLOW}Pivot note: DNS mode is now legacy/opt-in; network-layer blocking is next.${NC}"
echo ""
