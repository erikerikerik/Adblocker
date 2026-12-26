// CustomRulesView.swift — Add custom domains/IPs to block or allow

import SwiftUI

struct CustomRulesView: View {
    @EnvironmentObject var state: AppState
    @State private var tab: RuleTab = .domains
    @State private var newDomain = ""
    @State private var newIP     = ""
    @State private var editingDomains: [String] = []
    @State private var editingIPs:     [String] = []

    enum RuleTab: String, CaseIterable { case domains = "Domains", ips = "IP Addresses" }

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            HStack {
                Text("CUSTOM RULES")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.4))
                Spacer()
                Picker("", selection: $tab) {
                    ForEach(RuleTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.white.opacity(0.05))

            // Content
            if tab == .domains {
                RuleEditor(
                    items: $editingDomains,
                    newEntry: $newDomain,
                    placeholder: "ads.example.com",
                    icon: "globe",
                    color: .red,
                    hint: "Blocks the domain AND all subdomains"
                )
                .onAppear { editingDomains = state.customDomains }
                .onChange(of: editingDomains) { state.saveCustomDomains($0) }
            } else {
                RuleEditor(
                    items: $editingIPs,
                    newEntry: $newIP,
                    placeholder: "1.2.3.4 or 10.0.0.0/8",
                    icon: "network",
                    color: .orange,
                    hint: "Blocks DNS answers containing this IP or CIDR"
                )
                .onAppear { editingIPs = state.customIPs }
                .onChange(of: editingIPs) { state.saveCustomIPs($0) }
            }
        }
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
    }
}

// MARK: - Generic rule list editor

struct RuleEditor: View {
    @Binding var items: [String]
    @Binding var newEntry: String
    let placeholder: String
    let icon: String
    let color: Color
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Add row
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundColor(color)
                    .frame(width: 20)

                TextField(placeholder, text: $newEntry)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(.white)
                    .onSubmit { addEntry() }

                Button("Add", action: addEntry)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newEntry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(14)
            .background(Color.white.opacity(0.04))

            Text(hint)
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.35))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .background(Color.white.opacity(0.04))

            Divider().opacity(0.15)

            // Rule list
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "shield.slash")
                        .font(.system(size: 32))
                        .foregroundColor(.white.opacity(0.15))
                    Text("No custom rules yet")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.3))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                        HStack {
                            Image(systemName: "shield.fill")
                                .font(.system(size: 10))
                                .foregroundColor(color.opacity(0.7))
                            Text(item)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundColor(.white.opacity(0.85))
                            Spacer()
                            Button {
                                items.remove(at: idx)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundColor(.red.opacity(0.6))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(Color.white.opacity(0.025))
                        .listRowSeparatorTint(Color.white.opacity(0.07))
                    }
                    .onDelete { items.remove(atOffsets: $0) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(red: 0.08, green: 0.08, blue: 0.10))
            }
        }
    }

    private func addEntry() {
        let entry = newEntry.trimmingCharacters(in: .whitespaces).lowercased()
        guard !entry.isEmpty, !items.contains(entry) else { return }
        items.append(entry)
        items.sort()
        newEntry = ""
    }
}
