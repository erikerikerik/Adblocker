// ListsView.swift — Manage blocklists (add, remove, toggle, refresh)

import SwiftUI

struct ListsView: View {
    @EnvironmentObject var state: AppState
    @State private var showAddSheet = false
    @State private var newListName = ""
    @State private var newListURL  = ""

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            HStack {
                Text("BLOCKLISTS")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.4))
                Spacer()
                Button(action: { showAddSheet = true }) {
                    Label("Add List", systemImage: "plus.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.blue)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.white.opacity(0.05))

            // Column headers
            HStack(spacing: 0) {
                Text("").frame(width: 44)
                Text("NAME").listHeader().frame(maxWidth: .infinity, alignment: .leading)
                Text("RULES").listHeader().frame(width: 100, alignment: .trailing)
                Text("UPDATED").listHeader().frame(width: 120, alignment: .trailing)
                Text("").frame(width: 80)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.3))

            // List rows
            List {
                ForEach(state.lists) { list in
                    ListRow(list: list)
                        .listRowBackground(Color.white.opacity(0.03))
                        .listRowSeparatorTint(Color.white.opacity(0.07))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        }
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .sheet(isPresented: $showAddSheet) {
            AddListSheet(isPresented: $showAddSheet)
        }
    }
}

// MARK: - Individual list row

struct ListRow: View {
    @EnvironmentObject var state: AppState
    let list: UIList
    @State private var isRefreshing = false

    private var isDownloading: Bool { state.downloadingLists.contains(list.name) }

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; return f
    }()

    var body: some View {
        HStack(spacing: 0) {
            // Toggle
            Toggle("", isOn: Binding(
                get: { list.enabled },
                set: { state.toggleList(id: list.id, enabled: $0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .frame(width: 44)

            // Name + URL
            VStack(alignment: .leading, spacing: 3) {
                Text(list.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(list.enabled ? .white : .white.opacity(0.4))
                    .lineLimit(1)
                Text(list.url)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.3))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Domain count / downloading indicator
            Group {
                if isDownloading {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small).scaleEffect(0.7).tint(.blue)
                        Text("syncing…")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.blue.opacity(0.8))
                    }
                } else {
                    Text(formatCount(list.domainCount))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(list.enabled ? .purple : .white.opacity(0.3))
                }
            }
            .frame(width: 100, alignment: .trailing)

            // Last updated
            Text(list.lastUpdated.map { Self.dateFmt.string(from: $0) } ?? "Never")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.35))
                .frame(width: 120, alignment: .trailing)

            // Action buttons
            HStack(spacing: 8) {
                Button {
                    isRefreshing = true
                    state.refreshList(id: list.id)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { isRefreshing = false }
                } label: {
                    Image(systemName: isRefreshing ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                        .rotationEffect(isRefreshing ? .degrees(360) : .zero)
                        .animation(isRefreshing ? .linear(duration: 1).repeatForever(autoreverses: false)
                                                 : .default, value: isRefreshing)
                }
                .buttonStyle(.borderless)
                .foregroundColor(.blue.opacity(0.7))
                .help("Refresh list")

                Button {
                    state.removeList(id: list.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .foregroundColor(.red.opacity(0.6))
                .help("Remove list")
            }
            .frame(width: 80, alignment: .trailing)
        }
        .padding(.vertical, 6)
    }

    private func formatCount(_ n: Int) -> String {
        if n == 0 { return "—" }
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n)/1_000_000) }
        if n >= 1_000 { return String(format: "%.0fK", Double(n)/1_000) }
        return "\(n)"
    }
}

// MARK: - Add list sheet

struct AddListSheet: View {
    @EnvironmentObject var state: AppState
    @Binding var isPresented: Bool
    @State private var name = ""
    @State private var url  = ""

    // Common popular lists for quick-add
    private let presets: [(name: String, url: String)] = [
        ("Steven Black (Unified Hosts)",
         "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts"),
        ("OISD Big",
         "https://big.oisd.nl/domainswild"),
        ("HaGeZi Multi Pro",
         "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/domains/pro.txt"),
        ("AdGuard DNS",
         "https://adguardteam.github.io/AdGuardSDNSFilter/Filters/filter.txt"),
        ("EasyList",
         "https://easylist.to/easylist/easylist.txt"),
        ("Energized Blu",
         "https://block.energized.pro/blu/formats/domains.txt"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Add Blocklist")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                Button("Cancel") { isPresented = false }
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding(20)
            .background(Color.white.opacity(0.05))

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Manual entry
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Custom URL")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white.opacity(0.4))

                        TextField("List name", text: $name)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8)
                                            .fill(Color.white.opacity(0.08)))

                        TextField("https://github.com/…/hosts.txt", text: $url)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8)
                                            .fill(Color.white.opacity(0.08)))

                        Button {
                            guard !name.isEmpty, !url.isEmpty else { return }
                            state.addList(name: name, url: url)
                            isPresented = false
                        } label: {
                            Text("Add & Download")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(name.isEmpty || url.isEmpty)
                    }

                    Divider().opacity(0.2)

                    // Quick-add presets
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Quick Add (Popular Lists)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white.opacity(0.4))

                        ForEach(presets, id: \.url) { preset in
                            Button {
                                state.addList(name: preset.name, url: preset.url)
                                isPresented = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(preset.name)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundColor(.white)
                                        Text(preset.url)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.white.opacity(0.3))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "plus.circle")
                                        .foregroundColor(.blue)
                                }
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 8)
                                                .fill(Color.white.opacity(0.05))
                                                .overlay(RoundedRectangle(cornerRadius: 8)
                                                            .stroke(Color.white.opacity(0.1), lineWidth: 1)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(20)
            }
        }
        .background(Color(red: 0.10, green: 0.10, blue: 0.12))
        .frame(width: 520, height: 580)
    }
}

// MARK: - Header style

extension Text {
    func listHeader() -> some View {
        self.font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundColor(.white.opacity(0.35))
    }
}
