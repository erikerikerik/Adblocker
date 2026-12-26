// DNSProxy.swift
// UDP DNS proxy using raw BSD sockets for maximum throughput.
// Blocked domains → instant NXDOMAIN (<1 ms).
// Allowed domains → forwarded to upstream DNS.

import Foundation
import Darwin

// MARK: - Errors

enum DNSError: Error {
    case socketFailed(Int32)
    case bindFailed(Int32)
}

// MARK: - DNS Proxy

final class DNSProxy {

    let port: UInt16
    private var upstreamDNS: String
    private let fallbackDNS: [String]
    let blockEngine: BlockEngine
    let logger: ConnectionLogger
    private let upstreamLock = NSLock()

    // Called for every query: (domain, wasBlocked)
    var onQuery: ((String, Bool, Double) -> Void)?

    private var serverSocket: Int32 = -1
    private let recvQueue  = DispatchQueue(label: "com.streamguard.dns.recv",  qos: .userInteractive)
    private let fwdQueue   = DispatchQueue(label: "com.streamguard.dns.fwd",   qos: .userInteractive,
                                            attributes: .concurrent)

    init(port: UInt16 = 53, upstreamDNS: String = "1.1.1.1",
         fallbackDNS: [String] = ["1.1.1.1", "9.9.9.9", "8.8.8.8"],
         blockEngine: BlockEngine, logger: ConnectionLogger) {
        self.port = port
        self.upstreamDNS = upstreamDNS
        self.fallbackDNS = fallbackDNS
        self.blockEngine = blockEngine
        self.logger = logger
    }

    // MARK: - Start / Stop

    func start() throws {
        serverSocket = socket(AF_INET, SOCK_DGRAM, 0)
        guard serverSocket >= 0 else { throw DNSError.socketFailed(errno) }

        // Allow port reuse so restarts are instant
        var yes: Int32 = 1
        setsockopt(serverSocket, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        setsockopt(serverSocket, SOL_SOCKET, SO_REUSEPORT, &yes, 4)

        var addr = sockaddr_in()
        addr.sin_len    = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = UInt8(AF_INET)
        addr.sin_port   = port.bigEndian
        addr.sin_addr   = in_addr(s_addr: INADDR_ANY)

        let ret = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverSocket, $0, UInt32(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard ret == 0 else { throw DNSError.bindFailed(errno) }

        fputs("StreamGuard DNS proxy listening on 127.0.0.1:\(port)\n", stderr)
        recvQueue.async { [weak self] in self?.receiveLoop() }
    }

    func stop() {
        if serverSocket >= 0 { close(serverSocket); serverSocket = -1 }
    }

    func updateUpstreamDNS(_ dns: String) {
        upstreamLock.lock()
        upstreamDNS = dns
        upstreamLock.unlock()
    }

    // MARK: - Receive loop (runs on dedicated thread)

    private func receiveLoop() {
        var buf = [UInt8](repeating: 0, count: 512)
        var clientAddr = sockaddr_in()
        var clientLen  = UInt32(MemoryLayout<sockaddr_in>.size)

        while serverSocket >= 0 {
            let n = withUnsafeMutablePointer(to: &clientAddr) { cPtr in
                cPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sPtr in
                    recvfrom(serverSocket, &buf, buf.count, 0, sPtr, &clientLen)
                }
            }
            guard n > 0 else { continue }

            let query  = Data(buf[0 ..< n])
            let client = clientAddr          // value copy — safe across threads

            // Dispatch each query concurrently on the forward queue
            fwdQueue.async { [weak self] in
                self?.handle(query: query, from: client)
            }
        }
    }

    // MARK: - Per-query handler

    private func handle(query: Data, from client: sockaddr_in) {
        let start = DispatchTime.now()

        guard let (_, domain, _) = parseDNSQuestion(from: query) else {
            // Malformed packet — forward blindly
            forward(query: query, to: client)
            return
        }

        if blockEngine.isBlocked(domain) {
            record(domain: domain, blocked: true, start: start)
            let response = makeNXDOMAINResponse(from: query)
            send(response: response, to: client)
        } else {
            forward(query: query, to: client, domain: domain, start: start)
        }
    }

    // MARK: - Forward to upstream

    private func forward(query: Data, to client: sockaddr_in, domain: String? = nil, start: DispatchTime? = nil) {
        guard let response = forwardToAnyUpstream(query: query) else { return }

        if let domain, let start,
           !blockEngine.isAllowed(domain),
           let blockedIP = blockEngine.firstBlockedIP(in: parseDNSResponseIPs(from: response)) {
            fputs("StreamGuard: blocked \(domain) because it resolved to \(blockedIP)\n", stderr)
            record(domain: domain, blocked: true, start: start)
            send(response: makeNXDOMAINResponse(from: query), to: client)
            return
        }

        if let domain, let start {
            record(domain: domain, blocked: false, start: start)
        }
        send(response: response, to: client)
    }

    private func forwardToAnyUpstream(query: Data) -> Data? {
        for upstream in upstreamCandidates() {
            if let response = forward(query: query, upstream: upstream) {
                return response
            }
        }
        return nil
    }

    private func upstreamCandidates() -> [String] {
        upstreamLock.lock()
        let primary = upstreamDNS
        upstreamLock.unlock()

        var seen = Set<String>()
        var candidates: [String] = []
        for dns in [primary] + fallbackDNS {
            let trimmed = dns.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "127.0.0.1", seen.insert(trimmed).inserted else { continue }
            candidates.append(trimmed)
        }
        return candidates
    }

    private func forward(query: Data, upstream: String) -> Data? {
        let upSock = socket(AF_INET, SOCK_DGRAM, 0)
        guard upSock >= 0 else { return nil }
        defer { close(upSock) }

        // Short timeout keeps a bad upstream from wedging browsing for seconds.
        var tv = timeval(); tv.tv_sec = 1; tv.tv_usec = 0
        setsockopt(upSock, SOL_SOCKET, SO_RCVTIMEO, &tv, UInt32(MemoryLayout<timeval>.size))

        var upAddr = sockaddr_in()
        upAddr.sin_len    = UInt8(MemoryLayout<sockaddr_in>.size)
        upAddr.sin_family = UInt8(AF_INET)
        upAddr.sin_port   = UInt16(53).bigEndian
        guard inet_pton(AF_INET, upstream, &upAddr.sin_addr) == 1 else { return nil }

        let sent = withUnsafePointer(to: &upAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sPtr in
                query.withUnsafeBytes { qBytes in
                    sendto(upSock, qBytes.baseAddress!, query.count, 0, sPtr,
                           UInt32(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent > 0 else { return nil }

        var buf = [UInt8](repeating: 0, count: 4096)
        let n = recv(upSock, &buf, buf.count, 0)
        guard n > 0 else { return nil }
        return Data(buf[0 ..< n])
    }

    // MARK: - Send response back to client

    private func send(response: Data, to client: sockaddr_in) {
        var c = client
        _ = withUnsafePointer(to: &c) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sPtr in
                response.withUnsafeBytes { rBytes in
                    sendto(serverSocket, rBytes.baseAddress!, response.count, 0, sPtr,
                           UInt32(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func record(domain: String, blocked: Bool, start: DispatchTime) {
        blockEngine.recordQuery(blocked: blocked)
        let end = DispatchTime.now()
        let latencyMs = Double(end.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
        logger.log(domain: domain, blocked: blocked)
        onQuery?(domain, blocked, latencyMs)
    }
}
