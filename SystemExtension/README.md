# StreamGuard System Extension Scaffold

This folder contains the first Network Extension replacement for legacy DNS
mode. It is not part of the current SwiftPM build because macOS System
Extensions must be embedded in a signed app bundle by an Xcode target.

## Targets To Create In Xcode

1. Containing app target: `StreamGuard.app`
2. System Extension target: `StreamGuardFilter.systemextension`
3. Bundle identifier: `com.streamguard.app.FilterExtension`
4. Provider class: `FilterDataProvider`

There is also a starter `project.yml` at the repository root for XcodeGen. Once
full Xcode and XcodeGen are installed, try:

```bash
xcodegen generate
xcodebuild -list -project StreamGuard.xcodeproj
```

## Required Capabilities

Containing app:

- System Extension install entitlement
- Network Extension content filter entitlement
- App Group: `group.com.streamguard`

System Extension:

- Network Extension content filter entitlement:
  `content-filter-provider-systemextension`
- App Group: `group.com.streamguard`

## Current Pieces

- `StreamGuardFilter/FilterDataProvider.swift` contains a minimal socket-flow
  allow/drop provider.
- `StreamGuardFilter/Info.plist` declares the filter data provider class.
- `StreamGuardFilter/StreamGuardFilter.entitlements` captures the provider-side
  entitlements.
- `Sources/StreamGuardApp/FilterController.swift` contains app-side activation
  and `NEFilterManager` configuration code.

## Next Implementation Steps

1. Create the Xcode project/workspace and add this folder as the System Extension
   target source.
2. Move DNS rule persistence into the shared App Group so the provider can read
   domain/IP rules without IPC.
3. Replace the current Settings legacy-DNS controls with Network Filter status:
   installed, approval required, enabled, disabled, failed.
4. Keep `scripts/recover-network.sh` while testing; do not auto-enable legacy
   DNS again.
