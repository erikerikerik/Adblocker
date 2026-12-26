# StreamGuard

StreamGuard is a macOS menu-bar app for filtering outbound connections using domain and IP rules.

Open `StreamGuard.xcodeproj` in Xcode to work on the app and network filter. Select your own signing team for both targets. The system extension needs the appropriate Apple developer capabilities and macOS approval.

The Swift package also includes a legacy DNS proxy for testing. Running the proxy alone does not enable system-wide filtering. Leave system DNS unchanged when testing the network extension.

See [project status](PROJECT_STATUS.md) for build steps and known limitations.
