// DashboardView.swift — Main stats dashboard (dark theme)

import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Status header
                StatusHeader()

                // Stat cards row — labels adapt to the active protection mode
                HStack(spacing: 16) {
                    let flowLabel = state.protectionMode == .networkFilter ? "TOTAL FLOWS" : "TOTAL QUERIES"
                    let flowsPerSec = state.protectionMode == .networkFilter ? "FLOWS/s" : "Q/s"
                    let rulesLabel  = state.protectionMode == .networkFilter ? "RULES ACTIVE" : "RULES LOADED"

                    StatCard(title: flowLabel,
                             value: formatLarge(state.stats.totalQueries),
                             icon: "arrow.up.arrow.down.circle.fill",
                             color: .blue)
                    StatCard(title: "BLOCKED",
                             value: formatLarge(state.stats.blockedQueries),
                             icon: "shield.fill",
                             color: .red)
                    StatCard(title: "ALLOWED",
                             value: formatLarge(state.stats.allowedQueries),
                             icon: "checkmark.circle.fill",
                             color: .green)
                    StatCard(title: "BLOCK RATE",
                             value: "\(state.blockedPercent)%",
                             icon: "percent",
                             color: .orange)
                    StatCard(title: flowsPerSec,
                             value: String(format: "%.0f", state.stats.queriesPerSecond),
                             icon: "bolt.fill",
                             color: .yellow)
                    StatCard(title: rulesLabel,
                             value: formatLarge(state.stats.domainCount),
                             icon: "list.bullet.rectangle.fill",
                             color: .purple)
                }
                .padding(.horizontal)

                // Block rate gauge + top blocked domains side by side
                HStack(alignment: .top, spacing: 16) {
                    BlockRateGauge(rate: state.stats.blockRate)
                        .frame(maxWidth: 200)

                    TopBlockedView(top: state.topBlocked)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal)

                Spacer(minLength: 20)
            }
            .padding(.vertical, 20)
        }
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
    }

    private func formatLarge(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n)/1_000_000) }
        if n >= 1_000     { return String(format: "%.1fK", Double(n)/1_000) }
        return "\(n)"
    }
}

// MARK: - Status header

struct StatusHeader: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 12) {
            // Indicator dot + mode badge
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 10, height: 10)
                    .shadow(color: dotColor, radius: 4)

                // Protection-mode badge
                Text(modeBadge)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(badgeTextColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(badgeFill)
                    )
            }

            Text(state.statusDescription)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundColor(state.stats.isPaused ? .orange : .white.opacity(0.8))

            Spacer()

            // Pause/resume only makes sense in DNS mode (NE filter has no pause API)
            if state.protectionMode == .dns {
                Button {
                    state.togglePaused()
                } label: {
                    Label(state.stats.isPaused ? "Resume" : "Pause",
                          systemImage: state.stats.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(state.stats.isPaused ? .green : .orange)
            }

            Text("StreamGuard")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.05))
    }

    private var dotColor: Color {
        switch state.protectionMode {
        case .networkFilter: return .green
        case .dns:           return state.stats.isPaused ? .orange : .green
        case .inactive:      return .red
        }
    }

    private var modeBadge: String {
        switch state.protectionMode {
        case .networkFilter: return "NETWORK FILTER"
        case .dns:           return state.stats.isPaused ? "DNS · PAUSED" : "DNS · LEGACY"
        case .inactive:      return "INACTIVE"
        }
    }

    private var badgeFill: Color {
        switch state.protectionMode {
        case .networkFilter: return .green.opacity(0.2)
        case .dns:           return state.stats.isPaused ? .orange.opacity(0.2) : .blue.opacity(0.2)
        case .inactive:      return .red.opacity(0.2)
        }
    }

    private var badgeTextColor: Color {
        switch state.protectionMode {
        case .networkFilter: return .green
        case .dns:           return state.stats.isPaused ? .orange : .blue
        case .inactive:      return .red
        }
    }
}

// MARK: - Stat card

struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundColor(color)
                    .font(.system(size: 11))
                Text(title)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 24, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
                .minimumScaleFactor(0.7)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(color.opacity(0.25), lineWidth: 1))
        )
    }
}

// MARK: - Block rate gauge

struct BlockRateGauge: View {
    let rate: Double
    private let strokeWidth: CGFloat = 14

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.08), lineWidth: strokeWidth)
                Circle()
                    .trim(from: 0, to: CGFloat(rate / 100))
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: [.green, .yellow, .orange, .red]),
                            center: .center,
                            startAngle: .degrees(-90),
                            endAngle: .degrees(270)
                        ),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.5), value: rate)

                VStack(spacing: 2) {
                    Text(String(format: "%.1f%%", rate))
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                    Text("blocked")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.5))
                }
            }
            .frame(width: 160, height: 160)
            .padding()

            Text("Block Rate")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.5))
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white.opacity(0.05))
        )
    }
}

// MARK: - Top blocked domains

struct TopBlockedView: View {
    let top: [TopDomain]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TOP BLOCKED DOMAINS")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.4))

            if top.isEmpty {
                Text("No blocked queries yet")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.3))
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
            } else {
                let maxCount = top.first?.count ?? 1
                ForEach(top) { item in
                    HStack(spacing: 10) {
                        Text(item.domain)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.red.opacity(0.6))
                                .frame(width: geo.size.width * CGFloat(item.count) / CGFloat(maxCount),
                                       height: 12)
                        }
                        .frame(width: 100, height: 12)

                        Text("\(item.count)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.red.opacity(0.9))
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white.opacity(0.05))
        )
    }
}
