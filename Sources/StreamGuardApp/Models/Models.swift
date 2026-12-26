// Models.swift — shared data models for the UI layer

import Foundation

// MARK: - Query event (mirrored from daemon)

struct UIQueryEvent: Identifiable, Codable {
    let id: UUID
    let timestamp: Date
    let domain: String
    let blocked: Bool

    init(domain: String, blocked: Bool, timestamp: Date = Date()) {
        self.id = UUID()
        self.domain = domain
        self.blocked = blocked
        self.timestamp = timestamp
    }

    // Decode from IPC JSON
    init?(json: [String: Any]) {
        guard let domain = json["domain"] as? String,
              let blocked = json["blocked"] as? Bool else { return nil }
        self.id = UUID()
        self.domain = domain
        self.blocked = blocked
        let ts = json["ts"] as? TimeInterval ?? Date().timeIntervalSince1970
        self.timestamp = Date(timeIntervalSince1970: ts)
    }
}

// MARK: - List snapshot (mirrored from daemon)

struct UIList: Identifiable, Codable {
    var id: String
    var name: String
    var url: String
    var enabled: Bool
    var domainCount: Int
    var lastUpdated: Date?

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String,
              let name = json["name"] as? String,
              let url = json["url"] as? String,
              let enabled = json["enabled"] as? Bool else { return nil }
        self.id = id; self.name = name; self.url = url; self.enabled = enabled
        self.domainCount = json["domainCount"] as? Int ?? 0
        if let ts = json["lastUpdated"] as? TimeInterval {
            self.lastUpdated = Date(timeIntervalSince1970: ts)
        }
    }
}

// MARK: - Stats snapshot

struct UIStats {
    var totalQueries: Int = 0
    var blockedQueries: Int = 0
    var blockRate: Double = 0
    var domainCount: Int = 0
    var queriesPerSecond: Double = 0
    var isPaused: Bool = false

    var allowedQueries: Int { totalQueries - blockedQueries }

    mutating func update(json: [String: Any]) {
        totalQueries   = json["total"]   as? Int    ?? totalQueries
        blockedQueries = json["blocked"] as? Int    ?? blockedQueries
        blockRate      = json["rate"]    as? Double ?? blockRate
        domainCount    = json["domains"] as? Int    ?? domainCount
        isPaused       = json["paused"]  as? Bool   ?? isPaused
    }
}

// MARK: - Top blocked domains

struct TopDomain: Identifiable {
    let id = UUID()
    var domain: String
    var count: Int
}
