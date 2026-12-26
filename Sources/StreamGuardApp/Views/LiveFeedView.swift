// LiveFeedView.swift — Real-time stream of DNS queries (blocked + allowed)

import SwiftUI

struct LiveFeedView: View {
    @EnvironmentObject var state: AppState
    @State private var filter: FeedFilter = .all
    @State private var searchText = ""

    enum FeedFilter: String, CaseIterable {
        case all = "All"
        case blocked = "Blocked"
        case allowed = "Allowed"
    }

    var filteredFeed: [UIQueryEvent] {
        var items = state.liveFeed
        switch filter {
        case .blocked: items = items.filter { $0.blocked }
        case .allowed: items = items.filter { !$0.blocked }
        case .all: break
        }
        if !searchText.isEmpty {
            items = items.filter { $0.domain.localizedCaseInsensitiveContains(searchText) }
        }
        return items
    }

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.white.opacity(0.4))
                TextField("Filter domains…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(.white)

                Picker("", selection: $filter) {
                    ForEach(FeedFilter.allCases, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)

                Spacer()

                Button(action: { state.clearFeed() }) {
                    Label("Clear", systemImage: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .foregroundColor(.white.opacity(0.5))

                // Live indicator — NE mode doesn't stream per-flow events to the app
                HStack(spacing: 5) {
                    Circle()
                        .fill(indicatorColor)
                        .frame(width: 6, height: 6)
                        .opacity(indicatorOpacity)
                    Text(indicatorLabel)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(indicatorColor.opacity(0.85))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.05))

            // Column headers
            HStack(spacing: 0) {
                Text("TIME")
                    .feedHeader()
                    .frame(width: 70)
                Text("DOMAIN")
                    .feedHeader()
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("STATUS")
                    .feedHeader()
                    .frame(width: 80, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.3))

            // NE-mode info banner — extension runs out-of-process so individual
            // flows aren't streamed to the app.
            if state.protectionMode == .networkFilter {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundColor(.blue.opacity(0.7))
                        .font(.system(size: 12))
                    Text("Network filter is active. Per-flow logging is not available in this mode — stats are polled from the App Group.")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.45))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.blue.opacity(0.07))
            }

            // Scrolling feed
            ScrollViewReader { proxy in
                List(filteredFeed) { event in
                    QueryRow(event: event)
                        .listRowBackground(
                            event.blocked
                            ? Color.red.opacity(0.05)
                            : Color.clear
                        )
                        .listRowSeparatorTint(Color.white.opacity(0.06))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(red: 0.08, green: 0.08, blue: 0.10))
            }
        }
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
    }

    // MARK: - Live indicator helpers

    private var indicatorColor: Color {
        switch state.protectionMode {
        case .networkFilter: return .blue
        case .dns:           return state.isConnected ? .green : .red
        case .inactive:      return .red
        }
    }

    private var indicatorOpacity: Double {
        state.protectionMode == .inactive ? 0.3 : 1.0
    }

    private var indicatorLabel: String {
        switch state.protectionMode {
        case .networkFilter: return "NE FILTER"
        case .dns:           return state.isConnected ? "LIVE" : "OFFLINE"
        case .inactive:      return "OFFLINE"
        }
    }
}

// MARK: - Query row

struct QueryRow: View {
    let event: UIQueryEvent
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    var body: some View {
        HStack(spacing: 0) {
            // Timestamp
            Text(Self.fmt.string(from: event.timestamp))
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.white.opacity(0.35))
                .frame(width: 70, alignment: .leading)

            // Domain
            Text(event.domain)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(event.blocked ? .red.opacity(0.9) : .white.opacity(0.8))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Badge
            Text(event.blocked ? "BLOCKED" : "ALLOWED")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(event.blocked ? Color.red.opacity(0.2) : Color.green.opacity(0.15))
                )
                .foregroundColor(event.blocked ? .red : .green)
                .frame(width: 80, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Header style helper

extension Text {
    func feedHeader() -> some View {
        self.font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundColor(.white.opacity(0.35))
            .textCase(.uppercase)
    }
}
