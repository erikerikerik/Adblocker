// SettingsView.swift — Network filter controls, legacy diagnostics, maintenance

import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @State private var upstreamDNS = "8.8.8.8"
    @State private var upstreamSaved = false
    @State private var showLegacyDiagnostics = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {

                // ── Primary: Network Filter ────────────────────────────────
                NetworkFilterSection()

                // ── Allowlist notice ──────────────────────────────────────
                AllowlistSection()

                // ── Maintenance ───────────────────────────────────────────
                GroupBox {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Clear live feed")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white)
                            Text("Removes in-app flow history; filter counters persist until the extension restarts.")
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.4))
                        }
                        Spacer()
                        Button("Clear Feed") { state.clearFeed() }
                            .buttonStyle(.borderless)
                            .foregroundColor(.orange)
                    }
                } label: {
                    Text("MAINTENANCE").settingsLabel()
                }

                // ── Legacy / Diagnostics (collapsed by default) ───────────
                DisclosureGroup(
                    isExpanded: $showLegacyDiagnostics,
                    content: { LegacyDiagnosticsSection(upstreamDNS: $upstreamDNS,
                                                        saved: $upstreamSaved,
                                                        state: state) },
                    label: {
                        HStack(spacing: 6) {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 10))
                                .foregroundColor(.white.opacity(0.35))
                            Text("LEGACY DNS / DIAGNOSTICS")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white.opacity(0.35))
                        }
                    }
                )
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.white.opacity(0.04))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 1))
                )
                .accentColor(.white.opacity(0.35))

                Spacer(minLength: 30)
            }
            .padding(24)
        }
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
    }
}

// MARK: - Network Filter Section

private struct NetworkFilterSection: View {
    @EnvironmentObject var state: AppState

    private var fc: FilterController { state.filterController }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 16) {

                // Status indicator row
                HStack(spacing: 14) {
                    StatusIcon(status: fc.filterStatus)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(fc.filterStatus.displayTitle)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(titleColor)

                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()
                }

                // Action buttons
                HStack(spacing: 10) {
                    switch fc.filterStatus {
                    case .notInstalled, .failed:
                        Button("Install & Activate") {
                            fc.activateSystemExtension()
                        }
                        .buttonStyle(.borderedProminent)

                    case .installing:
                        ProgressView()
                            .controlSize(.small)
                            .tint(.blue)
                        Text("Installing extension…")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.5))

                    case .needsApproval:
                        Button {
                            NSWorkspace.shared.open(
                                URL(string: "x-apple.systempreferences:com.apple.preference.security")!)
                        } label: {
                            Label("Open Privacy & Security", systemImage: "lock.shield")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)

                    case .active:
                        Button("Disable Filter") {
                            fc.disableContentFilter()
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(.orange)

                    case .disabled:
                        Button("Enable Filter") {
                            fc.enableContentFilter()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)

                        Button("Reinstall") {
                            fc.activateSystemExtension()
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(.white.opacity(0.4))
                    }

                    Spacer()

                    Button("Refresh Status") {
                        fc.checkCurrentStatus()
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.white.opacity(0.4))
                    .font(.system(size: 11))
                }
            }
        } label: {
            Text("NETWORK FILTER").settingsLabel()
        }
    }

    private var titleColor: Color {
        switch fc.filterStatus {
        case .active:        return .green
        case .needsApproval: return .orange
        case .failed:        return .red
        default:             return .white
        }
    }

    private var subtitle: String {
        switch fc.filterStatus {
        case .notInstalled:
            return "Filters outbound connections at the network layer — works even with DoH and cached DNS."
        case .installing:
            return "Registering the system extension with macOS."
        case .needsApproval:
            return "macOS requires your approval before the extension can run. Open Privacy & Security and allow StreamGuard Filter."
        case .active:
            return "All outbound traffic is inspected. Blocked flows are dropped before any data leaves your device."
        case .disabled:
            return "The extension is installed but the content filter is turned off. Traffic is not being inspected."
        case .failed(let msg):
            return "Error: \(msg). Try reinstalling the extension."
        }
    }
}

// MARK: - Status icon

private struct StatusIcon: View {
    let status: FilterStatus

    var body: some View {
        ZStack {
            Circle()
                .fill(bgColor.opacity(0.18))
                .frame(width: 48, height: 48)
            Image(systemName: status.symbolName)
                .font(.system(size: 22))
                .foregroundColor(bgColor)
                .symbolRenderingMode(.hierarchical)
        }
    }

    private var bgColor: Color {
        switch status {
        case .active:        return .green
        case .needsApproval: return .orange
        case .failed:        return .red
        case .installing:    return .blue
        default:             return .white.opacity(0.5)
        }
    }
}

// MARK: - Allowlist section

private struct AllowlistSection: View {
    private let allowedDomains = SharedRuleStore.defaultAllowedDomains

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("The following domains are always allowed regardless of blocklists:")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.45))

                FlowLayout(spacing: 6) {
                    ForEach(allowedDomains, id: \.self) { domain in
                        Text(domain)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.green.opacity(0.8))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.green.opacity(0.1))
                                    .overlay(RoundedRectangle(cornerRadius: 4)
                                                .stroke(Color.green.opacity(0.2), lineWidth: 1))
                            )
                    }
                }
            }
        } label: {
            Text("BUILT-IN ALLOWLIST").settingsLabel()
        }
    }
}

// MARK: - Legacy / Diagnostics section

private struct LegacyDiagnosticsSection: View {
    @Binding var upstreamDNS: String
    @Binding var saved: Bool
    let state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {

            // Daemon status
            VStack(alignment: .leading, spacing: 8) {
                Text("DNS PROXY DAEMON (LEGACY)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.3))

                HStack(spacing: 10) {
                    Circle()
                        .fill(state.daemonConnected ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                    Text(state.daemonConnected
                         ? "Connected — DNS proxy running on port 5300"
                         : "Not connected")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.white.opacity(0.6))
                }

                if !state.daemonConnected {
                    CopyableCommand("launchctl load ~/Library/LaunchAgents/com.streamguard.daemon.plist")
                    CopyableCommand("cat ~/Library/Logs/StreamGuard/daemon-error.log")
                }
            }

            // Upstream DNS (only relevant in DNS mode)
            VStack(alignment: .leading, spacing: 8) {
                Text("UPSTREAM DNS SERVER (DNS MODE ONLY)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.3))

                HStack(spacing: 10) {
                    TextField("e.g. 8.8.8.8 or 1.1.1.1", text: $upstreamDNS)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.08)))

                    Button {
                        state.setUpstream(upstreamDNS)
                        saved = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { saved = false }
                    } label: {
                        Text(saved ? "✓ Saved" : "Apply")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                }

                HStack(spacing: 6) {
                    ForEach([("Google", "8.8.8.8"), ("Cloudflare", "1.1.1.1"),
                             ("Quad9", "9.9.9.9")], id: \.0) { name, ip in
                        Button {
                            upstreamDNS = ip
                            state.setUpstream(ip)
                        } label: {
                            Text("\(name) \(ip)")
                                .font(.system(size: 10, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 5)
                                                .fill(Color.white.opacity(0.07)))
                                .foregroundColor(.white.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // DNS redirect commands
            VStack(alignment: .leading, spacing: 8) {
                Text("POINT SYSTEM DNS AT PROXY (TESTING ONLY)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(.orange.opacity(0.6))

                Text("Do not run these unless testing DNS mode. Use the Network Filter above for normal use.")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.35))

                CopyableCommand("networksetup -setdnsservers Wi-Fi 127.0.0.1")
                CopyableCommand("networksetup -setdnsservers Ethernet 127.0.0.1")

                Text("Revert with:")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.35))

                CopyableCommand("sudo ./scripts/recover-network.sh")
                CopyableCommand("networksetup -setdnsservers Wi-Fi empty")
            }
        }
        .padding(.top, 12)
    }
}

// MARK: - Simple flow layout for the allowlist chips

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxY: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if currentX + size.width > width, currentX > 0 {
                currentY += rowHeight + spacing
                currentX = 0
                rowHeight = 0
            }
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxY = currentY + rowHeight
        }

        return CGSize(width: width, height: maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if currentX + size.width > bounds.maxX, currentX > bounds.minX {
                currentY += rowHeight + spacing
                currentX = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Helper views (reused across the app)

struct CodeBlock: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(.green.opacity(0.85))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .textSelection(.enabled)
    }
}

struct CopyableCommand: View {
    let command: String
    @State private var copied = false

    init(_ command: String) { self.command = command }

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.green.opacity(0.85))
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.4))
                .clipShape(RoundedRectangle(cornerRadius: 7))

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy",
                      systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(copied ? .green : .white.opacity(0.55))
            }
            .buttonStyle(.borderless)
            .animation(.easeInOut(duration: 0.15), value: copied)
        }
    }
}

extension Text {
    func settingsLabel() -> some View {
        self.font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundColor(.white.opacity(0.4))
    }
}
