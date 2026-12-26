// AppState.swift
// Central ObservableObject for all SwiftUI views.
//
// Protection modes:
//   .networkFilter  — NEFilterDataProvider system extension is active (primary)
//   .dns            — Legacy daemon is connected and intercepting DNS queries
//   .inactive       — Neither is running
//
// Stats sources:
//   Network filter mode → App Group UserDefaults (written by FilterDataProvider)
//   DNS mode            → IPC socket (written by StreamGuardDaemon)

import Foundation
import Combine

// MARK: - Protection mode

enum ProtectionMode {
    case networkFilter
    case dns
    case inactive

    var isProtecting: Bool { self != .inactive }
}

// MARK: - AppState

final class AppState: ObservableObject {

    // MARK: Published state

    @Published var stats = UIStats()
    @Published var liveFeed: [UIQueryEvent] = []        // ring buffer, newest first
    @Published var lists:    [UIList]        = []
    @Published var customDomains: [String]   = []
    @Published var customIPs:     [String]   = []
    @Published var topBlocked:    [TopDomain] = []
    @Published var downloadingLists: Set<String> = []   // list names in flight
    @Published var statusMessage: String = ""           // transient status line

    /// Network Extension controller — drives primary protection mode.
    @Published var filterController = FilterController()

    /// True when the legacy DNS daemon is connected via IPC.
    @Published private(set) var daemonConnected = false

    // MARK: Private

    private let client        = IPCClient()
    private let liveFeedLimit = 500
    private var blockedCounts: [String: Int] = [:]
    private var lastQPSTotal: Int = 0
    private var qpsTimer:   Timer?
    private var neStatsTimer: Timer?

    // MARK: Init

    init() {
        wireDaemonClient()
        client.connect()
        startQPSTimer()
        startNEStatsTimer()
    }

    // MARK: - Computed properties

    var protectionMode: ProtectionMode {
        if filterController.isFilterActive { return .networkFilter }
        if daemonConnected                  { return .dns }
        return .inactive
    }

    /// Convenience alias used by views that just need a Boolean.
    var isConnected: Bool { protectionMode.isProtecting }

    var blockedPercent: Int { Int(stats.blockRate.rounded()) }

    var statusDescription: String {
        switch protectionMode {
        case .networkFilter:
            if stats.isPaused { return "Network filter paused" }
            return "Network filter active"
        case .dns:
            if stats.isPaused { return "DNS proxy paused — traffic allowed" }
            return "DNS proxy active — \(formatCount(stats.domainCount)) rules"
        case .inactive:
            return "Not protecting traffic"
        }
    }

    // MARK: - Network Extension stats polling

    /// Polls App Group stats every second when the filter is active.
    private func startNEStatsTimer() {
        neStatsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.filterController.isFilterActive else { return }
            let snap = SharedRuleStore.readStats()
            // Only update if the extension has written at least once.
            guard snap.totalFlows > 0 else { return }
            self.stats.totalQueries   = snap.totalFlows
            self.stats.blockedQueries = snap.blockedFlows
            self.stats.blockRate      = snap.blockRate
        }
    }

    // MARK: - Legacy daemon IPC wiring

    private func wireDaemonClient() {
        client.onConnectionChange = { [weak self] connected in
            self?.daemonConnected = connected
            if connected { self?.client.requestState() }
        }

        client.onStats = { [weak self] json in
            // Only apply daemon stats when the NE filter is not active;
            // otherwise NE stats (from neStatsTimer) take precedence.
            guard let self, !self.filterController.isFilterActive else { return }
            self.stats.update(json: json)
        }

        client.onQuery = { [weak self] json in
            guard let self, let event = UIQueryEvent(json: json) else { return }
            self.liveFeed.insert(event, at: 0)
            if self.liveFeed.count > self.liveFeedLimit {
                self.liveFeed.removeLast()
            }
            if event.blocked {
                self.blockedCounts[event.domain, default: 0] += 1
                self.updateTopBlocked()
            }
        }

        client.onLists = { [weak self] arr in
            self?.lists = arr.compactMap { UIList(json: $0) }
        }

        client.onHistory = { [weak self] arr in
            guard let self else { return }
            let events = arr.compactMap { UIQueryEvent(json: $0) }
            if self.liveFeed.isEmpty { self.liveFeed = events.reversed() }
        }

        client.onCustomRules = { [weak self] json in
            self?.customDomains = json["domains"] as? [String] ?? []
            self?.customIPs     = json["ips"]     as? [String] ?? []
        }

        client.onDownloadEvent = { [weak self] json in
            guard let self, let name = json["name"] as? String else { return }
            let type_ = json["type"] as? String ?? ""
            if type_ == "download_start" {
                self.downloadingLists.insert(name)
                self.statusMessage = "Downloading \(name)…"
            } else {
                self.downloadingLists.remove(name)
                let count   = json["count"]   as? Int  ?? 0
                let success = json["success"]  as? Bool ?? false
                if success {
                    let fmt = count >= 1000 ? String(format: "%.0fK", Double(count)/1000) : "\(count)"
                    self.statusMessage = "✓  \(name) — \(fmt) rules loaded"
                } else {
                    self.statusMessage = "⚠  Failed to download \(name)"
                }
                let snapshot = self.statusMessage
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                    if self?.statusMessage == snapshot { self?.statusMessage = "" }
                }
            }
        }
    }

    // MARK: - QPS (works for both modes — delta over 1 s)

    private func startQPSTimer() {
        qpsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let delta = self.stats.totalQueries - self.lastQPSTotal
            self.stats.queriesPerSecond = Double(delta)
            self.lastQPSTotal = self.stats.totalQueries
        }
    }

    private func updateTopBlocked() {
        topBlocked = blockedCounts
            .sorted { $0.value > $1.value }
            .prefix(10)
            .map { TopDomain(domain: $0.key, count: $0.value) }
    }

    // MARK: - Public actions

    func toggleList(id: String, enabled: Bool) {
        client.toggleList(id: id, enabled: enabled)
        if let idx = lists.firstIndex(where: { $0.id == id }) {
            lists[idx].enabled = enabled
        }
    }

    func refreshList(id: String) { client.refreshList(id: id) }

    func addList(name: String, url: String) { client.addList(name: name, url: url) }

    func removeList(id: String) {
        client.removeList(id: id)
        lists.removeAll { $0.id == id }
    }

    /// Saves custom blocked domains to both the legacy daemon (IPC) and
    /// the App Group (so the NE filter extension picks them up immediately).
    func saveCustomDomains(_ domains: [String]) {
        customDomains = domains
        client.setCustomDomains(domains)
        syncRulesToExtension()
    }

    /// Saves custom blocked IPs to both the legacy daemon and the App Group.
    func saveCustomIPs(_ ips: [String]) {
        customIPs = ips
        client.setCustomIPs(ips)
        syncRulesToExtension()
    }

    func setUpstream(_ dns: String) { client.setUpstream(dns) }

    func setPaused(_ paused: Bool) {
        stats.isPaused = paused
        client.setPaused(paused)
    }

    func togglePaused() { setPaused(!stats.isPaused) }

    func clearFeed() { liveFeed.removeAll() }

    // MARK: - Rule sync to extension

    /// Writes the current custom rules into the App Group so the NE filter
    /// extension reloads them via Darwin notification immediately.
    private func syncRulesToExtension() {
        let snapshot = SharedRuleStore.read()
        var updated = snapshot
        updated.blockedDomains = (Set(snapshot.blockedDomains).union(customDomains)).sorted()
        updated.blockedIPs     = (Set(snapshot.blockedIPs).union(customIPs)).sorted()
        try? SharedRuleStore.write(updated)
    }

    // MARK: - Helpers

    private func formatCount(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n)/1_000_000)
                       : n >= 1_000 ? "\(n/1_000)K" : "\(n)"
    }
}
