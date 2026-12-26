// FilterDataProvider.swift
// NEFilterDataProvider — socket-flow allow/drop provider for StreamGuard.
//
// Compiled by the Xcode System Extension target (StreamGuardFilter).
// NOT part of the SwiftPM package.
//
// Rule lifecycle:
//   1. startFilter() loads current rules from the App Group on launch.
//   2. A Darwin notification observer calls reload() whenever the containing
//      app writes new rules via SharedRuleStore.write(_:).
//   3. handleNewFlow() checks each outbound connection synchronously —
//      must be fast (no I/O, no locks except the barrier-protected matcher).
//
// Stats lifecycle:
//   After every StatsFlushInterval flows the counters are flushed to the
//   App Group so the containing app can display them without IPC.

import Foundation
import NetworkExtension

final class FilterDataProvider: NEFilterDataProvider {

    // MARK: - State

    private var matcher = FlowRuleMatcher()

    // Stats — accumulated here, flushed to App Group periodically.
    private var totalFlows:   Int = 0
    private var blockedFlows: Int = 0
    private let statsFlushInterval = 50   // flush every N flows

    // Retained observer token so we can remove it in stopFilter.
    private var ruleObserverAdded = false

    // MARK: - Lifecycle

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        matcher.reload()
        addRuleChangeObserver()
        completionHandler(nil)
    }

    override func stopFilter(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        removeRuleChangeObserver()
        flushStats()
        completionHandler()
    }

    // MARK: - Flow handling

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let socketFlow = flow as? NEFilterSocketFlow else {
            return .allow()
        }

        let blocked = checkBlocked(socketFlow)
        recordFlow(blocked: blocked)
        return blocked ? .drop() : .allow()
    }

    private func checkBlocked(_ flow: NEFilterSocketFlow) -> Bool {
        // 1. Hostname match (covers the vast majority of flows)
        if let hostname = flow.remoteHostname,
           matcher.isBlockedDomain(hostname) {
            return true
        }

        // 2. IP match — extract from remoteEndpoint without deprecated cast
        if let ip = remoteIP(from: flow.remoteEndpoint),
           matcher.isBlockedIP(ip) {
            return true
        }

        return false
    }

    // MARK: - Endpoint extraction (no deprecated NWHostEndpoint cast)

    /// Extracts the raw IP string from an NWEndpoint without casting to the
    /// deprecated NWHostEndpoint. Uses the endpoint's description, which is
    /// stable across macOS 13+ and takes the form "1.2.3.4:port" or "[::1]:port".
    private func remoteIP(from endpoint: NWEndpoint?) -> String? {
        guard let endpoint else { return nil }
        let desc = endpoint.description
        // IPv6: "[addr]:port"
        if desc.hasPrefix("["),
           let close = desc.firstIndex(of: "]") {
            let addr = String(desc[desc.index(after: desc.startIndex)..<close])
            return addr.isEmpty ? nil : addr
        }
        // IPv4 / hostname: "addr:port" — take everything before the last colon
        if let colon = desc.lastIndex(of: ":") {
            let addr = String(desc[..<colon])
            return addr.isEmpty ? nil : addr
        }
        return desc.isEmpty ? nil : desc
    }

    // MARK: - Stats

    private func recordFlow(blocked: Bool) {
        totalFlows += 1
        if blocked { blockedFlows += 1 }
        if totalFlows % statsFlushInterval == 0 { flushStats() }
    }

    private func flushStats() {
        SharedRuleStore.writeStats(total: totalFlows, blocked: blockedFlows)
    }

    // MARK: - Darwin notification observer

    private func addRuleChangeObserver() {
        guard !ruleObserverAdded else { return }
        ruleObserverAdded = true

        // Darwin notifications cross process boundaries — the containing app
        // posts this name after every SharedRuleStore.write().
        let selfPtr = Unmanaged.passRetained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            selfPtr,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let provider = Unmanaged<FilterDataProvider>
                    .fromOpaque(observer)
                    .takeUnretainedValue()
                provider.matcher.reload()
            },
            SharedRuleStore.ruleDidChangeNotification as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func removeRuleChangeObserver() {
        guard ruleObserverAdded else { return }
        ruleObserverAdded = false
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            selfPtr,
            CFNotificationName(SharedRuleStore.ruleDidChangeNotification as CFString),
            nil
        )
    }
}

// MARK: - FlowRuleMatcher

/// Value-type rule store read by the hot path. All mutations happen on the
/// extension's main queue (startFilter / Darwin callback), so no additional
/// synchronisation is needed.
private struct FlowRuleMatcher {

    private var blockedDomains: Set<String> = []
    private var blockedIPs:     Set<String> = []
    private var allowedDomains: Set<String> = Set(SharedRuleStore.defaultAllowedDomains)

    // MARK: Reload from App Group

    mutating func reload() {
        let snapshot = SharedRuleStore.read()
        blockedDomains = Set(snapshot.blockedDomains)
        blockedIPs     = Set(snapshot.blockedIPs)
        // Use persisted allowlist; fall back to the compiled-in default.
        allowedDomains = snapshot.allowedDomains.isEmpty
            ? Set(SharedRuleStore.defaultAllowedDomains)
            : Set(snapshot.allowedDomains)
    }

    // MARK: Domain check

    func isBlockedDomain(_ hostname: String) -> Bool {
        let domain = hostname.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domain.isEmpty, !isAllowedDomain(domain) else { return false }
        return matchesDomainSet(domain, in: blockedDomains)
    }

    private func isAllowedDomain(_ domain: String) -> Bool {
        matchesDomainSet(domain, in: allowedDomains)
    }

    /// Checks exact match first, then walks up the domain hierarchy.
    /// "ads.tracking.example.com" → tries "tracking.example.com", "example.com"
    private func matchesDomainSet(_ domain: String, in set: Set<String>) -> Bool {
        if set.contains(domain) { return true }

        var searchFrom = domain.startIndex
        while let dot = domain[searchFrom...].firstIndex(of: ".") {
            let afterDot = domain.index(after: dot)
            guard afterDot < domain.endIndex else { break }
            let parent = String(domain[afterDot...])
            if set.contains(parent) { return true }
            searchFrom = afterDot
        }

        return false
    }

    // MARK: IP check

    func isBlockedIP(_ ip: String) -> Bool {
        blockedIPs.contains(ip.lowercased())
    }
}
