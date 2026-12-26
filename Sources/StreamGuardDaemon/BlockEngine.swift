// BlockEngine.swift
// O(1) average-case domain lookup backed by a concurrent-read hash set.
// Large list rebuild uses a barrier write so queries keep flowing during updates.

import Foundation
import Darwin
import StreamGuardShared

// MARK: - Block Engine

final class BlockEngine {

    // Primary in-memory set of all blocked domains (pre-lowercased)
    // We use a concurrent queue with barrier writes as a swift reader-writer lock.
    private var _blocked: Set<String> = []
    private var _blockedIPs: Set<String> = []
    private var _paused = false
    private let queue = DispatchQueue(label: "com.streamguard.blockengine",
                                      qos: .userInteractive,
                                      attributes: .concurrent)

    // Custom rules layer — separate so it can be toggled independently
    private var _customDomains: Set<String> = []
    private var _customIPs: Set<String> = []
    private let builtinAllowedDomains = Set(SharedRuleStore.defaultAllowedDomains)

    // Stats (approximate, not locked — minor inaccuracy is acceptable)
    private(set) var totalQueries: Int = 0
    private(set) var blockedQueries: Int = 0
    private let statsLock = NSLock()

    // MARK: - Hot path

    /// Returns true if the domain (or any of its parent zones) is blocked.
    /// This is called for every DNS query; keep it tight.
    func isBlocked(_ domain: String) -> Bool {
        queue.sync {
            guard !_paused else { return false }
            return _checkBlocked(domain)
        }
    }

    func isAllowed(_ domain: String) -> Bool {
        queue.sync {
            _checkAllowed(domain)
        }
    }

    @inline(__always)
    private func _checkBlocked(_ domain: String) -> Bool {
        if _checkAllowed(domain) { return false }

        // 1. Exact match — most common hit
        if _blocked.contains(domain) || _customDomains.contains(domain) { return true }

        // 2. Walk up the domain hierarchy
        //    "ads.tracking.example.com" → "tracking.example.com" → "example.com"
        var searchFrom = domain.startIndex
        while let dot = domain[searchFrom...].firstIndex(of: ".") {
            let afterDot = domain.index(after: dot)
            guard afterDot < domain.endIndex else { break }
            let parent = String(domain[afterDot...])
            if _blocked.contains(parent) || _customDomains.contains(parent) { return true }
            searchFrom = afterDot
        }

        return false
    }

    private func _checkAllowed(_ domain: String) -> Bool {
        if builtinAllowedDomains.contains(domain) { return true }

        var searchFrom = domain.startIndex
        while let dot = domain[searchFrom...].firstIndex(of: ".") {
            let afterDot = domain.index(after: dot)
            guard afterDot < domain.endIndex else { break }
            let parent = String(domain[afterDot...])
            if builtinAllowedDomains.contains(parent) { return true }
            searchFrom = afterDot
        }

        return false
    }

    // MARK: - Query accounting

    func recordQuery(blocked: Bool) {
        statsLock.lock()
        defer { statsLock.unlock() }
        totalQueries += 1
        if blocked { blockedQueries += 1 }
    }

    var blockRate: Double {
        statsLock.lock()
        defer { statsLock.unlock() }
        guard totalQueries > 0 else { return 0 }
        return Double(blockedQueries) / Double(totalQueries) * 100.0
    }

    var domainCount: Int {
        queue.sync { _blocked.count + _customDomains.count + _blockedIPs.count + _customIPs.count }
    }

    var isPaused: Bool {
        queue.sync { _paused }
    }

    func setPaused(_ paused: Bool) {
        queue.sync(flags: .barrier) {
            _paused = paused
        }
    }

    // MARK: - List rebuild (barrier write — non-blocking for readers)

    /// Rebuilds the primary blocked set from all enabled lists.
    /// Runs asynchronously; in-flight queries keep using the old set until done.
    func rebuild(from lists: [BlockList], completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var newSet = Set<String>()
            newSet.reserveCapacity(500_000)

            for list in lists where list.enabled {
                newSet.formUnion(list.domains)
            }

            var newIPSet = Set<String>()
            for list in lists where list.enabled {
                newIPSet.formUnion(list.ips)
            }

            // Synchronous barrier: atomically swaps in the new set, then returns to
            // the global queue. Calling completion() here — from DispatchQueue.global —
            // means any queue.sync{} call inside the completion is safe (different queue).
            // The previous async(flags:.barrier) called completion() from *inside* the
            // barrier, so domainCount's queue.sync re-entered the same queue → SIGTRAP.
            self.queue.sync(flags: .barrier) {
                self._blocked = newSet
                self._blockedIPs = newIPSet
            }
            completion?()
        }
    }

    // MARK: - Custom rules

    func addCustomDomain(_ domain: String) {
        let d = domain.lowercased().trimmingCharacters(in: .whitespaces)
        queue.async(flags: .barrier) { [weak self] in
            self?._customDomains.insert(d)
        }
    }

    func removeCustomDomain(_ domain: String) {
        let d = domain.lowercased().trimmingCharacters(in: .whitespaces)
        queue.async(flags: .barrier) { [weak self] in
            self?._customDomains.remove(d)
        }
    }

    func addCustomIP(_ ip: String) {
        guard let normalized = Self.normalizedIPRule(ip) else { return }
        queue.async(flags: .barrier) { [weak self] in
            self?._customIPs.insert(normalized)
        }
    }

    func removeCustomIP(_ ip: String) {
        let normalized = Self.normalizedIPRule(ip) ?? ip.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        queue.async(flags: .barrier) { [weak self] in
            self?._customIPs.remove(normalized)
        }
    }

    func setCustomDomains(_ domains: [String]) {
        let set = Set(domains.map { $0.lowercased().trimmingCharacters(in: .whitespaces) })
        queue.async(flags: .barrier) { [weak self] in
            self?._customDomains = set
        }
    }

    func setCustomIPs(_ ips: [String]) {
        let set = Set(ips.compactMap { Self.normalizedIPRule($0) })
        queue.async(flags: .barrier) { [weak self] in
            self?._customIPs = set
        }
    }

    var customDomains: [String] {
        queue.sync { Array(_customDomains).sorted() }
    }

    var customIPs: [String] {
        queue.sync { Array(_customIPs).sorted() }
    }

    // MARK: - Snapshot for IPC

    func snapshot() -> EngineSnapshot {
        statsLock.lock()
        let total = totalQueries
        let blocked = blockedQueries
        statsLock.unlock()

        let rate = total > 0 ? Double(blocked) / Double(total) * 100.0 : 0
        return queue.sync {
            EngineSnapshot(
                domainCount: _blocked.count + _customDomains.count + _blockedIPs.count + _customIPs.count,
                totalQueries: total,
                blockedQueries: blocked,
                blockRate: rate,
                isPaused: _paused
            )
        }
    }

    // MARK: - Custom IP matching

    func firstBlockedIP(in ips: [String]) -> String? {
        queue.sync {
            guard !_paused else { return nil }
            for ip in ips {
                if _checkBlockedIP(ip) { return ip }
            }
            return nil
        }
    }

    private func _checkBlockedIP(_ ip: String) -> Bool {
        let normalized = Self.normalizedIPAddress(ip) ?? ip.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if _blockedIPs.contains(normalized) || _customIPs.contains(normalized) { return true }

        for rule in _blockedIPs where rule.contains("/") {
            if Self.ip(normalized, matchesCIDR: rule) { return true }
        }

        for rule in _customIPs where rule.contains("/") {
            if Self.ip(normalized, matchesCIDR: rule) { return true }
        }

        return false
    }

    private static func normalizedIPRule(_ rule: String) -> String? {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2,
                  let base = normalizedIPAddress(parts[0]),
                  Int(parts[1]) != nil else { return nil }
            return "\(base)/\(parts[1])"
        }

        return normalizedIPAddress(trimmed) ?? trimmed
    }

    private static func normalizedIPAddress(_ ip: String) -> String? {
        if let (family, bytes) = ipBytes(ip) {
            if family == AF_INET {
                return bytes.prefix(4).map(String.init).joined(separator: ".")
            }

            var addr = in6_addr()
            withUnsafeMutableBytes(of: &addr) { raw in
                raw.copyBytes(from: bytes.prefix(16))
            }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                return String(cString: buffer)
            }
        }

        return nil
    }

    private static func ip(_ ip: String, matchesCIDR cidr: String) -> Bool {
        let parts = cidr.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let prefix = Int(parts[1]),
              let addressBytes = ipBytes(ip),
              let networkBytes = ipBytes(parts[0]),
              addressBytes.family == networkBytes.family else { return false }

        let bitCount = addressBytes.family == AF_INET ? 32 : 128
        guard prefix >= 0, prefix <= bitCount else { return false }

        let fullBytes = prefix / 8
        let remainder = prefix % 8

        if fullBytes > 0,
           !zip(addressBytes.bytes.prefix(fullBytes), networkBytes.bytes.prefix(fullBytes)).allSatisfy({ $0 == $1 }) {
            return false
        }

        guard remainder > 0 else { return true }
        let mask = UInt8.max << (8 - remainder)
        return (addressBytes.bytes[fullBytes] & mask) == (networkBytes.bytes[fullBytes] & mask)
    }

    private static func ipBytes(_ ip: String) -> (family: Int32, bytes: [UInt8])? {
        var ipv4 = in_addr()
        if ip.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            return (AF_INET, withUnsafeBytes(of: ipv4) { Array($0) })
        }

        var ipv6 = in6_addr()
        if ip.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            return (AF_INET6, withUnsafeBytes(of: ipv6) { Array($0) })
        }

        return nil
    }
}

struct EngineSnapshot: Codable {
    var domainCount: Int
    var totalQueries: Int
    var blockedQueries: Int
    var blockRate: Double
    var isPaused: Bool
}
