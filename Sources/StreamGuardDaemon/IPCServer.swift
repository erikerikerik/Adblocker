// IPCServer.swift
// Unix domain socket server.
// The UI app connects here to receive a stream of newline-delimited JSON events
// and to send commands back to the daemon.
//
// Protocol (both directions): one JSON object per line, newline-terminated.
//
// Daemon → UI events:
//   {"type":"query",  "ts":1234567890.1, "domain":"ads.x.com", "blocked":true,  "ms":0.4}
//   {"type":"stats",  "ts":1234567890.1, "total":1000, "blocked":300, "rate":30.0, "domains":150000}
//   {"type":"lists",  "ts":1234567890.1, "lists":[...ListSnapshot...]}
//   {"type":"pong",   "ts":1234567890.1}
//
// UI → Daemon commands:
//   {"cmd":"toggle_list",    "listId":"abc", "enabled":false}
//   {"cmd":"refresh_list",   "listId":"abc"}
//   {"cmd":"add_list",       "name":"My List", "url":"https://..."}
//   {"cmd":"remove_list",    "listId":"abc"}
//   {"cmd":"set_custom_domains", "domains":["a.com","b.com"]}
//   {"cmd":"set_custom_ips",     "ips":["1.2.3.4"]}
//   {"cmd":"set_upstream",   "dns":"1.1.1.1"}
//   {"cmd":"set_pause",      "paused":true}
//   {"cmd":"get_state"}
//   {"cmd":"ping"}

import Foundation
import Darwin

let socketPath = "/tmp/streamguard.sock"

final class IPCServer {
    private let listManager: ListManager
    private let blockEngine: BlockEngine
    private let logger: ConnectionLogger
    private var serverSocket: Int32 = -1
    private var clients: [Int32] = []
    private let clientsLock = NSLock()
    private let acceptQueue = DispatchQueue(label: "com.streamguard.ipc.accept")

    // Broadcast stats every second
    private var statsTimer: DispatchSourceTimer?

    init(listManager: ListManager, blockEngine: BlockEngine, logger: ConnectionLogger) {
        self.listManager = listManager
        self.blockEngine = blockEngine
        self.logger = logger
    }

    func start() throws {
        // Remove stale socket
        unlink(socketPath)

        serverSocket = socket(AF_UNIX, SOCK_STREAM, 0)
        guard serverSocket >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = UInt8(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: 108) { p in
                _ = socketPath.withCString { strlcpy(p, $0, 108) }
            }
        }
        let addrLen = UInt32(MemoryLayout<sockaddr_un>.size)

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverSocket, $0, addrLen)
            }
        }
        guard bound == 0 else { return }
        listen(serverSocket, 5)

        // Wire download status events from ListManager
        listManager.onDownloadStart = { [weak self] name in
            self?.broadcastJSON([
                "type": "download_start",
                "name": name,
                "ts": Date().timeIntervalSince1970
            ])
        }
        listManager.onDownloadComplete = { [weak self] name, count, success in
            self?.broadcastJSON([
                "type": "download_done",
                "name": name,
                "count": count,
                "success": success,
                "ts": Date().timeIntervalSince1970
            ])
        }

        // Wire up the live-feed subscription BEFORE starting the accept loop
        logger.subscribe { [weak self] event in
            self?.broadcastQuery(event)
        }

        // Broadcast stats every second
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1.0)
        timer.setEventHandler { [weak self] in self?.broadcastStats() }
        timer.resume()
        statsTimer = timer

        acceptQueue.async { [weak self] in self?.acceptLoop() }
        fputs("StreamGuard IPC server at \(socketPath)\n", stderr)
    }

    // MARK: - Accept loop

    private func acceptLoop() {
        while serverSocket >= 0 {
            let client = accept(serverSocket, nil, nil)
            guard client >= 0 else { continue }

            clientsLock.lock(); clients.append(client); clientsLock.unlock()

            // Send current state to the newly connected client
            sendState(to: client)

            // Handle commands from this client on a dedicated thread
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.handleClient(client)
            }
        }
    }

    // MARK: - Client reader

    private func handleClient(_ fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 4096)
        var partial = ""

        while true {
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { break }
            partial += String(bytes: buf[0..<n], encoding: .utf8) ?? ""
            while let nl = partial.firstIndex(of: "\n") {
                let line = String(partial[..<nl])
                partial = String(partial[partial.index(after: nl)...])
                handleCommand(line, from: fd)
            }
        }

        close(fd)
        clientsLock.lock(); clients.removeAll { $0 == fd }; clientsLock.unlock()
    }

    // MARK: - Command dispatch

    private func handleCommand(_ json: String, from fd: Int32) {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cmd = obj["cmd"] as? String else { return }

        switch cmd {
        case "ping":
            sendJSON(["type": "pong", "ts": Date().timeIntervalSince1970], to: fd)

        case "get_state":
            sendState(to: fd)

        case "toggle_list":
            if let id = obj["listId"] as? String, let en = obj["enabled"] as? Bool {
                listManager.toggleList(id: id, enabled: en)
                broadcastLists()
            }

        case "refresh_list":
            if let id = obj["listId"] as? String {
                listManager.refreshList(id: id)
            }

        case "add_list":
            if let name = obj["name"] as? String, let url = obj["url"] as? String {
                _ = listManager.addList(name: name, url: url)
                broadcastLists()
            }

        case "remove_list":
            if let id = obj["listId"] as? String {
                listManager.removeList(id: id)
                broadcastLists()
            }

        case "set_custom_domains":
            if let domains = obj["domains"] as? [String] {
                listManager.setCustomDomains(domains)
            }

        case "set_custom_ips":
            if let ips = obj["ips"] as? [String] {
                listManager.setCustomIPs(ips)
            }

        case "set_upstream":
            if let dns = obj["dns"] as? String {
                listManager.updateUpstreamDNS(dns)
            }

        case "set_pause":
            if let paused = obj["paused"] as? Bool {
                blockEngine.setPaused(paused)
                broadcastStats()
            }

        default:
            break
        }
    }

    // MARK: - Broadcast helpers

    private func broadcastQuery(_ event: QueryEvent) {
        let payload: [String: Any] = [
            "type": "query",
            "ts": event.timestamp,
            "domain": event.domain,
            "blocked": event.blocked
        ]
        broadcastJSON(payload)
    }

    private func broadcastStats() {
        let snap = blockEngine.snapshot()
        let payload: [String: Any] = [
            "type": "stats",
            "ts": Date().timeIntervalSince1970,
            "total": snap.totalQueries,
            "blocked": snap.blockedQueries,
            "rate": snap.blockRate,
            "domains": snap.domainCount,
            "paused": snap.isPaused
        ]
        broadcastJSON(payload)
    }

    private func broadcastLists() {
        guard let listData = try? JSONEncoder().encode(listManager.listSnapshots()),
              let listArray = try? JSONSerialization.jsonObject(with: listData) else { return }
        let payload: [String: Any] = [
            "type": "lists",
            "ts": Date().timeIntervalSince1970,
            "lists": listArray
        ]
        broadcastJSON(payload)
    }

    private func sendState(to fd: Int32) {
        broadcastStats()
        broadcastLists()

        // Also send recent query history
        let recent = logger.recentEvents(limit: 100)
        if let data = try? JSONEncoder().encode(recent),
           let arr = try? JSONSerialization.jsonObject(with: data) {
            sendJSON(["type": "history", "ts": Date().timeIntervalSince1970, "events": arr], to: fd)
        }

        // Custom rules
        let rules: [String: Any] = [
            "type": "custom_rules",
            "ts": Date().timeIntervalSince1970,
            "domains": listManager.config.customDomains,
            "ips": listManager.config.customIPs
        ]
        sendJSON(rules, to: fd)
    }

    private func broadcastJSON(_ obj: [String: Any]) {
        clientsLock.lock()
        let fds = clients
        clientsLock.unlock()
        for fd in fds { sendJSON(obj, to: fd) }
    }

    private func sendJSON(_ obj: [String: Any], to fd: Int32) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        let result = line.withCString { ptr in write(fd, ptr, strlen(ptr)) }
        if result < 0 {
            // Write failed (broken pipe / client gone) — evict immediately so
            // the stats timer doesn't keep hammering a dead fd.
            clientsLock.lock(); clients.removeAll { $0 == fd }; clientsLock.unlock()
        }
    }
}
