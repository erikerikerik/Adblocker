# StreamGuard Network-Layer Pivot

StreamGuard's DNS proxy is now legacy mode. It is useful for parser, list, and
policy testing, but it is not reliable enough as the primary blocker because
macOS must point DNS at `127.0.0.1`. If the proxy path fails, normal browsing can
stall until DNS is restored.

## Goal

Move blocking below DNS so StreamGuard can see and control outbound connections
even when an app uses DNS-over-HTTPS, a cached DNS answer, or a direct IP.

## Preferred Architecture

Use an Apple Network Extension content filter:

- `NEFilterDataProvider` system extension observes outbound network flows.
- The containing app manages rules, status, onboarding, and approvals.
- The provider applies allow/block decisions by app, hostname, IP, port, and
  protocol.
- DNS proxy mode remains as a fallback/testing tool, not the default install
  path.

This is the closest public macOS architecture to Little Snitch-style behavior.
It requires Apple Developer signing and Network Extension entitlements before it
can run outside a developer machine.

## Practical Milestones

1. Create an Xcode app project or migrate the package into an app workspace.
2. Add a System Extension target containing an `NEFilterDataProvider`.
3. Add entitlements:
   - `com.apple.developer.system-extension.install`
   - Network Extension content filter entitlement
4. Implement an app-side activation flow using `OSSystemExtensionRequest`.
5. Move the rule engine into a shared module used by the app and provider.
6. Keep the emergency recovery script and remove automatic DNS changes.
7. Add explicit UI states:
   - Network filter active
   - DNS legacy mode active
   - Not protecting traffic
8. Only after the filter works, consider optional `pf` support for coarse IP
   emergency blocks.

## DNS Mode Boundary

DNS mode can block:

- Domains queried through macOS DNS.
- DNS answers whose A/AAAA records match blocked IP/CIDR rules.

DNS mode cannot reliably block:

- Apps using DNS-over-HTTPS.
- Hardcoded direct-IP connections.
- Streaming ads served from the same host/CDN as video content.
- Traffic while system DNS is not pointed at `127.0.0.1`.

## Safety Rule

The installer must not automatically set system DNS or install persistent packet
rules. Any network-affecting mode must be opt-in and reversible from one command:

```bash
sudo ./scripts/recover-network.sh
```
