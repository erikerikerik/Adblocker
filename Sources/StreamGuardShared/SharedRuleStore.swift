// SharedRuleStore.swift
// Shared policy snapshot used by the containing app and the
// NEFilterDataProvider System Extension via an App Group.
//
// Both the app and extension read/write through this single module so
// all key names and notification names stay in sync automatically.

import Foundation

// MARK: - Rule snapshot

public struct SharedRuleSnapshot: Codable {
    public var blockedDomains: [String]
    public var blockedIPs: [String]
    public var allowedDomains: [String]
    public var generatedAt: Date

    public init(
        blockedDomains: [String],
        blockedIPs: [String],
        allowedDomains: [String] = SharedRuleStore.defaultAllowedDomains,
        generatedAt: Date = Date()
    ) {
        self.blockedDomains = blockedDomains
        self.blockedIPs = blockedIPs
        self.allowedDomains = allowedDomains
        self.generatedAt = generatedAt
    }
}

// MARK: - Stats snapshot (written by extension, read by app)

public struct SharedStatsSnapshot {
    public var totalFlows: Int
    public var blockedFlows: Int
    public var updatedAt: Date

    public var blockRate: Double {
        guard totalFlows > 0 else { return 0 }
        return Double(blockedFlows) / Double(totalFlows) * 100.0
    }

    public var allowedFlows: Int { totalFlows - blockedFlows }
}

// MARK: - Store

public enum SharedRuleStore {
    // MARK: Identity
    public static let appGroupID = "group.com.streamguard"
    public static let fileName   = "rules.json"

    // MARK: Darwin notification
    /// Posted (system-wide) after rules are written so the extension reloads immediately.
    public static let ruleDidChangeNotification = "com.streamguard.rulesDidChange"

    // MARK: Default allowlist
    public static let defaultAllowedDomains: [String] = [
        "openai.com",
        "chatgpt.com",
        "oaistatic.com",
        "oaiusercontent.com",
        "openaiusercontent.com",
        "openaiapi-site.azureedge.net",
        "ai.com"
    ]

    // MARK: UserDefaults keys (private to this module — use typed API above)
    private enum Key {
        static let blockedDomains = "blockedDomains"
        static let blockedIPs     = "blockedIPs"
        static let allowedDomains = "allowedDomains"
        static let generatedAt    = "generatedAt"
        static let statsTotal     = "statsTotal"
        static let statsBlocked   = "statsBlocked"
        static let statsUpdatedAt = "statsUpdatedAt"
    }

    // MARK: - Rule I/O

    /// Writes a rule snapshot to the App Group and posts a Darwin notification
    /// so the filter extension reloads without restarting.
    public static func write(_ snapshot: SharedRuleSnapshot) throws {
        let data = try JSONEncoder().encode(snapshot)

        if let defaults = UserDefaults(suiteName: appGroupID) {
            defaults.set(snapshot.blockedDomains, forKey: Key.blockedDomains)
            defaults.set(snapshot.blockedIPs,     forKey: Key.blockedIPs)
            defaults.set(snapshot.allowedDomains, forKey: Key.allowedDomains)
            defaults.set(snapshot.generatedAt.timeIntervalSince1970, forKey: Key.generatedAt)
            defaults.synchronize()
        }

        try data.write(to: fallbackURL(), options: .atomic)

        // Signal the extension in-process (and any other listener in the system).
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(ruleDidChangeNotification as CFString),
            nil, nil, true
        )
    }

    public static func read() -> SharedRuleSnapshot {
        if let defaults = UserDefaults(suiteName: appGroupID),
           let blocked = defaults.stringArray(forKey: Key.blockedDomains),
           let ips     = defaults.stringArray(forKey: Key.blockedIPs) {
            let allowed     = defaults.stringArray(forKey: Key.allowedDomains) ?? defaultAllowedDomains
            let generatedAt = Date(timeIntervalSince1970: defaults.double(forKey: Key.generatedAt))
            return SharedRuleSnapshot(
                blockedDomains: blocked,
                blockedIPs: ips,
                allowedDomains: allowed,
                generatedAt: generatedAt
            )
        }

        if let data     = try? Data(contentsOf: fallbackURL()),
           let snapshot = try? JSONDecoder().decode(SharedRuleSnapshot.self, from: data) {
            return snapshot
        }

        return SharedRuleSnapshot(blockedDomains: [], blockedIPs: [])
    }

    // MARK: - Stats I/O (extension → app)

    /// Called by the filter extension after each batch of flows to publish counters.
    public static func writeStats(total: Int, blocked: Int) {
        guard let defaults = UserDefaults(suiteName: appGroupID) else { return }
        defaults.set(total,   forKey: Key.statsTotal)
        defaults.set(blocked, forKey: Key.statsBlocked)
        defaults.set(Date().timeIntervalSince1970, forKey: Key.statsUpdatedAt)
        defaults.synchronize()
    }

    /// Called by the app to display current filter stats.
    public static func readStats() -> SharedStatsSnapshot {
        guard let defaults = UserDefaults(suiteName: appGroupID) else {
            return SharedStatsSnapshot(totalFlows: 0, blockedFlows: 0, updatedAt: .distantPast)
        }
        return SharedStatsSnapshot(
            totalFlows:   defaults.integer(forKey: Key.statsTotal),
            blockedFlows: defaults.integer(forKey: Key.statsBlocked),
            updatedAt:    Date(timeIntervalSince1970: defaults.double(forKey: Key.statsUpdatedAt))
        )
    }

    // MARK: - File fallback

    public static func fallbackURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = support.appendingPathComponent("StreamGuard", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName)
    }
}
