// IPCClient.swift
// Connects to the StreamGuard daemon Unix socket and streams events to AppState.

import Foundation
import Darwin

final class IPCClient {
    private let socketPath = "/tmp/streamguard.sock"
    private var fd: Int32 = -1
    private var reconnectTimer: Timer?
    private var isConnected = false

    // Callbacks (called on main queue)
    var onStats: (([String: Any]) -> Void)?
    var onQuery: (([String: Any]) -> Void)?
    var onLists: (([[String: Any]]) -> Void)?
    var onHistory: (([[String: Any]]) -> Void)?
    var onCustomRules: (([String: Any]) -> Void)?
    var onDownloadEvent: (([String: Any]) -> Void)?
    var onConnectionChange: ((Bool) -> Void)?

    func connect() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.tryConnect()
        }
    }

    private func tryConnect() {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { scheduleReconnect(); return }

        var addr = sockaddr_un()
        addr.sun_family = UInt8(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: 108) { p in
                _ = socketPath.withCString { strlcpy(p, $0, 108) }
            }
        }

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, UInt32(MemoryLayout<sockaddr_un>.size))
            }
        }

        guard connected == 0 else {
            close(fd); fd = -1
            scheduleReconnect(); return
        }

        DispatchQueue.main.async { [weak self] in
            self?.isConnected = true
            self?.onConnectionChange?(true)
        }

        readLoop()
    }

    private func readLoop() {
        var buf = [UInt8](repeating: 0, count: 65536)
        var partial = ""

        while fd >= 0 {
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { break }
            partial += String(bytes: buf[0..<n], encoding: .utf8) ?? ""
            while let nl = partial.firstIndex(of: "\n") {
                let line = String(partial[..<nl])
                partial = String(partial[partial.index(after: nl)...])
                processLine(line)
            }
        }

        close(fd); fd = -1
        DispatchQueue.main.async { [weak self] in
            self?.isConnected = false
            self?.onConnectionChange?(false)
        }
        scheduleReconnect()
    }

    private func processLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch type {
            case "stats":   self.onStats?(obj)
            case "query":   self.onQuery?(obj)
            case "lists":
                if let arr = obj["lists"] as? [[String: Any]] { self.onLists?(arr) }
            case "history":
                if let arr = obj["events"] as? [[String: Any]] { self.onHistory?(arr) }
            case "custom_rules": self.onCustomRules?(obj)
            case "download_start", "download_done": self.onDownloadEvent?(obj)
            default: break
            }
        }
    }

    // MARK: - Send commands

    func send(_ command: [String: Any]) {
        guard fd >= 0,
              let data = try? JSONSerialization.data(withJSONObject: command),
              var json = String(data: data, encoding: .utf8) else { return }
        json += "\n"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, self.fd >= 0 else { return }
            json.withCString { ptr in _ = write(self.fd, ptr, strlen(ptr)) }
        }
    }

    func toggleList(id: String, enabled: Bool) {
        send(["cmd": "toggle_list", "listId": id, "enabled": enabled])
    }

    func refreshList(id: String) {
        send(["cmd": "refresh_list", "listId": id])
    }

    func addList(name: String, url: String) {
        send(["cmd": "add_list", "name": name, "url": url])
    }

    func removeList(id: String) {
        send(["cmd": "remove_list", "listId": id])
    }

    func setCustomDomains(_ domains: [String]) {
        send(["cmd": "set_custom_domains", "domains": domains])
    }

    func setCustomIPs(_ ips: [String]) {
        send(["cmd": "set_custom_ips", "ips": ips])
    }

    func setUpstream(_ dns: String) {
        send(["cmd": "set_upstream", "dns": dns])
    }

    func setPaused(_ paused: Bool) {
        send(["cmd": "set_pause", "paused": paused])
    }

    func requestState() {
        send(["cmd": "get_state"])
    }

    // MARK: - Reconnect

    private func scheduleReconnect() {
        DispatchQueue.main.async { [weak self] in
            self?.reconnectTimer?.invalidate()
            self?.reconnectTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                DispatchQueue.global(qos: .utility).async { self?.tryConnect() }
            }
        }
    }

    func disconnect() {
        reconnectTimer?.invalidate()
        if fd >= 0 { close(fd); fd = -1 }
    }
}
