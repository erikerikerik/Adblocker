// DNSMessage.swift
// Fast DNS packet parsing and response construction.
// All operations avoid unnecessary heap allocation in the hot path.

import Foundation
import Darwin

// MARK: - Parse incoming DNS query

/// Extracts the first question's domain name from a raw DNS query.
/// Returns (transactionID, lowercasedDomain, offsetAfterQuestion) or nil if malformed.
func parseDNSQuestion(from data: Data) -> (id: UInt16, domain: String, endOffset: Int)? {
    // DNS header is 12 bytes; minimum query = header + 1-byte root + 4-byte type+class = 17
    guard data.count >= 17 else { return nil }

    let id = (UInt16(data[0]) << 8) | UInt16(data[1])

    // QR bit must be 0 (query), not 1 (response)
    guard (data[2] & 0x80) == 0 else { return nil }

    // Parse QNAME starting at byte 12
    var offset = 12
    var labels: [String] = []
    labels.reserveCapacity(5)

    while offset < data.count {
        let labelLen = Int(data[offset])

        // Pointer compression (0xC0 prefix) — unusual in queries but handle safely
        if labelLen & 0xC0 == 0xC0 {
            offset += 2
            break
        }

        // Zero-length label = root label, marks end of QNAME
        if labelLen == 0 {
            offset += 1
            break
        }

        offset += 1
        guard offset + labelLen <= data.count else { return nil }

        // ASCII label — fold to lowercase
        let label = String(bytes: data[offset ..< offset + labelLen], encoding: .ascii)
                    ?? String(bytes: data[offset ..< offset + labelLen], encoding: .utf8)
                    ?? ""
        labels.append(label.lowercased())
        offset += labelLen
    }

    // QTYPE (2) + QCLASS (2) follow the name
    guard offset + 4 <= data.count else { return nil }
    let endOffset = offset + 4

    let domain = labels.joined(separator: ".")
    return (id, domain, endOffset)
}

// MARK: - Craft NXDOMAIN response

/// Builds a minimal NXDOMAIN (RCODE 3) response from the original query bytes.
/// We mirror the entire query back and flip the QR bit + set RCODE=3.
/// This is intentionally tiny and alloc-free for hot-path performance.
func makeNXDOMAINResponse(from query: Data) -> Data {
    guard query.count >= 4 else { return query }
    let questionEnd = parseDNSQuestion(from: query)?.endOffset ?? min(query.count, 12)
    var r = Data(query.prefix(questionEnd))
    // byte 2: set QR=1 (0x80), keep opcode, clear AA/TC, keep RD
    r[2] = (query[2] | 0x80) & 0xFB   // QR=1, TC=0
    // byte 3: set RA=1 (0x80), keep Z, set RCODE=3
    r[3] = (query[3] & 0xF0) | 0x83   // RA=1, RCODE=3 (NXDOMAIN)
    // Zero out answer/authority/additional counts (we add no records)
    if r.count >= 12 {
        r[4] = query[4]; r[5] = query[5]  // preserve QDCOUNT
        r[6] = 0; r[7] = 0               // ANCOUNT = 0
        r[8] = 0; r[9] = 0               // NSCOUNT = 0
        r[10] = 0; r[11] = 0             // ARCOUNT = 0
    }
    return r
}

/// Builds a minimal "blocked" A-record response pointing to 0.0.0.0
/// as an alternative to NXDOMAIN (some players handle this more gracefully).
func makeBlockedAResponse(from query: Data) -> Data {
    guard query.count >= 12 else { return makeNXDOMAINResponse(from: query) }
    let questionEnd = parseDNSQuestion(from: query)?.endOffset ?? query.count
    var r = Data(query.prefix(questionEnd))
    r[2] = (query[2] | 0x80) & 0xFB
    r[3] = (query[3] & 0xF0) | 0x80   // RCODE=0 (no error), RA=1
    r[6] = 0; r[7] = 1                // ANCOUNT = 1
    r[8] = 0; r[9] = 0
    r[10] = 0; r[11] = 0

    // Answer: pointer to question name (0xC00C), type A, class IN, TTL 0, rdlength 4, 0.0.0.0
    let answer: [UInt8] = [
        0xC0, 0x0C,             // name pointer to offset 12
        0x00, 0x01,             // type A
        0x00, 0x01,             // class IN
        0x00, 0x00, 0x00, 0x00, // TTL = 0
        0x00, 0x04,             // rdlength = 4
        0x00, 0x00, 0x00, 0x00  // 0.0.0.0
    ]
    r.append(contentsOf: answer)
    return r
}

// MARK: - Inspect upstream DNS responses

/// Extracts A and AAAA record addresses from the answer section of a DNS response.
func parseDNSResponseIPs(from data: Data) -> [String] {
    guard data.count >= 12 else { return [] }

    let questionCount = Int(readUInt16(data, at: 4) ?? 0)
    let answerCount = Int(readUInt16(data, at: 6) ?? 0)
    var offset = 12

    for _ in 0..<questionCount {
        guard skipDNSName(data, offset: &offset), offset + 4 <= data.count else { return [] }
        offset += 4
    }

    var ips: [String] = []
    ips.reserveCapacity(min(answerCount, 8))

    for _ in 0..<answerCount {
        guard skipDNSName(data, offset: &offset), offset + 10 <= data.count else { break }
        guard let type = readUInt16(data, at: offset),
              let rdLength = readUInt16(data, at: offset + 8) else { break }
        offset += 10

        let rdataEnd = offset + Int(rdLength)
        guard rdataEnd <= data.count else { break }

        if type == 1, rdLength == 4 {
            ips.append("\(data[offset]).\(data[offset + 1]).\(data[offset + 2]).\(data[offset + 3])")
        } else if type == 28, rdLength == 16 {
            var addr = in6_addr()
            withUnsafeMutableBytes(of: &addr) { raw in
                raw.copyBytes(from: data[offset..<rdataEnd])
            }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                ips.append(String(cString: buffer))
            }
        }

        offset = rdataEnd
    }

    return ips
}

private func readUInt16(_ data: Data, at offset: Int) -> UInt16? {
    guard offset + 1 < data.count else { return nil }
    return (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
}

private func skipDNSName(_ data: Data, offset: inout Int) -> Bool {
    while offset < data.count {
        let labelLen = Int(data[offset])

        if labelLen & 0xC0 == 0xC0 {
            guard offset + 1 < data.count else { return false }
            offset += 2
            return true
        }

        guard labelLen & 0xC0 == 0 else { return false }

        if labelLen == 0 {
            offset += 1
            return true
        }

        offset += 1
        guard offset + labelLen <= data.count else { return false }
        offset += labelLen
    }

    return false
}
