// ConnectionLogger.swift
// Ring-buffer log of recent DNS queries (blocked and allowed).
// Thread-safe; used by the IPC server to stream events to the UI.

import Foundation

struct QueryEvent: Codable {
    let timestamp: TimeInterval   // Unix time
    let domain: String
    let blocked: Bool
}

final class ConnectionLogger {
    private let capacity: Int
    private var events: [QueryEvent] = []
    private let lock = NSLock()

    // Subscribers receive new events for live-feed streaming
    private var subscribers: [(QueryEvent) -> Void] = []

    init(capacity: Int = 2000) {
        self.capacity = capacity
        events.reserveCapacity(capacity)
    }

    func log(domain: String, blocked: Bool) {
        let event = QueryEvent(timestamp: Date().timeIntervalSince1970,
                               domain: domain, blocked: blocked)
        lock.lock()
        if events.count >= capacity { events.removeFirst() }
        events.append(event)
        let subs = subscribers
        lock.unlock()

        // Notify subscribers outside the lock
        for sub in subs { sub(event) }
    }

    func recentEvents(limit: Int = 200) -> [QueryEvent] {
        lock.lock(); defer { lock.unlock() }
        let start = max(0, events.count - limit)
        return Array(events[start...])
    }

    func subscribe(_ handler: @escaping (QueryEvent) -> Void) {
        lock.lock(); defer { lock.unlock() }
        subscribers.append(handler)
    }

    func clearSubscribers() {
        lock.lock(); defer { lock.unlock() }
        subscribers.removeAll()
    }
}
