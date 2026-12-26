// StreamGuardApp.swift — Menu bar + main window entry point

import SwiftUI
import AppKit

@main
struct StreamGuardApp: App {
    @StateObject private var appState = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // Menu bar item
        MenuBarExtra {
            MenuBarPopover()
                .environmentObject(appState)
        } label: {
            MenuBarLabel()
                .environmentObject(appState)
        }
        .menuBarExtraStyle(.window)

        // Main window — opened via openWindow(id: "main") from the menu bar
        WindowGroup("StreamGuard", id: "main") {
            MainWindow()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as accessory — no Dock icon, lives in menu bar
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
        return true
    }
}

// MARK: - Menu bar icon label

struct MenuBarLabel: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: iconName)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(iconColor)
            if appState.isConnected {
                Text(appState.stats.isPaused ? "PAUSE" : "\(appState.blockedPercent)%")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
        }
    }

    private var iconName: String {
        switch appState.protectionMode {
        case .networkFilter: return "checkmark.shield.fill"
        case .dns:           return appState.stats.isPaused ? "pause.circle.fill" : "shield.fill"
        case .inactive:      return "shield.slash"
        }
    }

    private var iconColor: Color {
        switch appState.protectionMode {
        case .networkFilter: return .green
        case .dns:           return appState.stats.isPaused ? .orange : .green
        case .inactive:      return .red
        }
    }
}

// MARK: - Menu bar popover

struct MenuBarPopover: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: headerShieldIcon)
                    .foregroundColor(headerShieldColor)
                    .font(.system(size: 20))
                    .symbolRenderingMode(.hierarchical)
                VStack(alignment: .leading, spacing: 2) {
                    Text("StreamGuard")
                        .font(.system(size: 14, weight: .bold))
                    Text(appState.statusDescription)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(14)

            Divider()

            // Mini stats
            HStack(spacing: 0) {
                MiniStat(label: "Blocked", value: "\(appState.stats.blockedQueries)", color: .red)
                Divider().frame(height: 40)
                MiniStat(label: "Allowed", value: "\(appState.stats.allowedQueries)", color: .green)
                Divider().frame(height: 40)
                MiniStat(label: "Rate", value: "\(appState.blockedPercent)%", color: .orange)
            }

            Divider()

            // Last 5 blocked
            VStack(alignment: .leading, spacing: 4) {
                Text("RECENT BLOCKS")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                ForEach(appState.liveFeed.filter(\.blocked).prefix(5)) { event in
                    HStack(spacing: 6) {
                        Image(systemName: "shield.fill")
                            .font(.system(size: 8))
                            .foregroundColor(.red)
                        Text(event.domain)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .foregroundColor(.primary)
                    }
                    .padding(.horizontal, 14)
                }
            }
            .padding(.bottom, 8)

            Divider()

            // Actions
            // Pause/resume only works in DNS mode; network filter has no pause API.
            if appState.protectionMode == .dns {
                Button {
                    appState.togglePaused()
                } label: {
                    Label(appState.stats.isPaused ? "Resume Blocking" : "Pause Blocking",
                          systemImage: appState.stats.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.borderless)
                .foregroundColor(appState.stats.isPaused ? .green : .orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            Button("Open Dashboard") {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                // Bring existing window to front, only create a new one if none exists
                if let existing = NSApp.windows.first(where: { $0.title == "StreamGuard" }) {
                    existing.makeKeyAndOrderFront(nil)
                } else {
                    openWindow(id: "main")
                }
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Button("Quit StreamGuard") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .foregroundColor(.red.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
        }
        .frame(width: 280)
        .background(Material.regular)
    }

    private var headerShieldIcon: String {
        switch appState.protectionMode {
        case .networkFilter: return "checkmark.shield.fill"
        case .dns:           return appState.stats.isPaused ? "pause.circle.fill" : "shield.fill"
        case .inactive:      return "shield.slash"
        }
    }

    private var headerShieldColor: Color {
        switch appState.protectionMode {
        case .networkFilter: return .green
        case .dns:           return appState.stats.isPaused ? .orange : .green
        case .inactive:      return .red
        }
    }
}

// MARK: - Status bar (download progress + transient messages)

struct StatusBarView: View {
    @EnvironmentObject var appState: AppState

    private var isActive: Bool {
        !appState.downloadingLists.isEmpty || !appState.statusMessage.isEmpty
    }

    var body: some View {
        if isActive {
            HStack(spacing: 8) {
                if !appState.downloadingLists.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                        .tint(.blue)
                }

                Text(appState.statusMessage)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(1)
                    .animation(.easeInOut(duration: 0.2), value: appState.statusMessage)

                Spacer()

                if appState.downloadingLists.count > 0 {
                    let n = appState.downloadingLists.count
                    Text("\(n) list\(n == 1 ? "" : "s") downloading")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.blue.opacity(0.8))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.04))
            .overlay(Rectangle().frame(height: 1).foregroundColor(.white.opacity(0.08)),
                     alignment: .top)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .animation(.easeInOut(duration: 0.25), value: isActive)
        }
    }
}

struct MiniStat: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundColor(color)
            Text(label)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }
}

// MARK: - Main window with tab navigation

struct MainWindow: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedTab: NavTab = .dashboard

    enum NavTab: String, CaseIterable {
        case dashboard = "Dashboard"
        case feed      = "Live Feed"
        case lists     = "Lists"
        case rules     = "Custom Rules"
        case settings  = "Settings"

        var icon: String {
            switch self {
            case .dashboard: return "gauge.with.dots.needle.50percent"
            case .feed:      return "waveform"
            case .lists:     return "list.bullet.rectangle"
            case .rules:     return "shield.lefthalf.filled"
            case .settings:  return "gearshape"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationSplitView {
                // Sidebar
                List(NavTab.allCases, id: \.self, selection: $selectedTab) { tab in
                    Label(tab.rawValue, systemImage: tab.icon)
                        .tag(tab)
                }
                .listStyle(.sidebar)
                .navigationTitle("StreamGuard")
                .background(Color(red: 0.07, green: 0.07, blue: 0.09))
            } detail: {
                Group {
                    switch selectedTab {
                    case .dashboard: DashboardView()
                    case .feed:      LiveFeedView()
                    case .lists:     ListsView()
                    case .rules:     CustomRulesView()
                    case .settings:  SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Status bar — only visible when something is happening
            StatusBarView()
        }
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
    }
}
