// ListParser.swift
// Parses common blocklist formats into a flat Set<String> of domains.
// Supported formats:
//   • hosts  — "0.0.0.0 ads.example.com" or "127.0.0.1 ads.example.com"
//   • domains — one bare domain per line
//   • adblock — basic "||domain.com^" entries (no regex or options)

import Foundation
import Darwin

enum ListFormat: String, Codable, CaseIterable {
    case hosts    = "hosts"
    case domains  = "domains"
    case adblock  = "adblock"
    case auto     = "auto"     // detect automatically
}

struct ParseResult {
    var domains: Set<String>
    var ips: Set<String>
    var parseErrors: Int
    var format: ListFormat
}

final class ListParser {

    // MARK: - Public entry point

    static func parse(_ text: String, format: ListFormat = .auto) -> ParseResult {
        let detected = format == .auto ? detect(text) : format
        switch detected {
        case .hosts:   return parseHosts(text)
        case .adblock: return parseAdblock(text)
        case .domains, .auto: return parseDomains(text)
        }
    }

    // MARK: - Format detection

    private static func detect(_ text: String) -> ListFormat {
        // Sample the first 50 non-comment lines
        var count = 0
        var hostsHits = 0, adblockHits = 0
        for line in text.split(separator: "\n", maxSplits: 200, omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), !trimmed.hasPrefix("!"), !trimmed.isEmpty else { continue }
            if hostsLineRegex(trimmed) { hostsHits += 1 }
            if trimmed.hasPrefix("||")  { adblockHits += 1 }
            count += 1
            if count >= 50 { break }
        }
        if adblockHits > count / 3 { return .adblock }
        if hostsHits > count / 3   { return .hosts }
        return .domains
    }

    private static func hostsLineRegex(_ line: String) -> Bool {
        // Starts with 0.0.0.0, 127.0.0.1, or "::"
        return line.hasPrefix("0.0.0.0") || line.hasPrefix("127.0.0.1") || line.hasPrefix("::")
    }

    // MARK: - Hosts format

    private static func parseHosts(_ text: String) -> ParseResult {
        var domains = Set<String>()
        var errors = 0
        domains.reserveCapacity(50_000)

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var l = line.trimmingCharacters(in: .whitespaces)

            // Strip inline comments
            if let hash = l.firstIndex(of: "#") { l = String(l[..<hash]).trimmingCharacters(in: .whitespaces) }
            guard !l.isEmpty else { continue }

            let parts = l.components(separatedBy: .whitespaces)
                         .filter { !$0.isEmpty }
            guard parts.count >= 2 else { continue }

            // parts[0] is the IP, parts[1..] are domain names
            for domain in parts.dropFirst() {
                let d = domain.lowercased()
                if isValidDomain(d) && d != "localhost" {
                    domains.insert(d)
                } else if !d.isEmpty {
                    errors += 1
                }
            }
        }
        return ParseResult(domains: domains, ips: [], parseErrors: errors, format: .hosts)
    }

    // MARK: - Plain domains format

    private static func parseDomains(_ text: String) -> ParseResult {
        var domains = Set<String>()
        var ips = Set<String>()
        var errors = 0
        domains.reserveCapacity(50_000)

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("#") || l.hasPrefix("!") || l.isEmpty { continue }
            if let hash = l.firstIndex(of: "#") { l = String(l[..<hash]).trimmingCharacters(in: .whitespaces) }

            let d = l.lowercased()
            if let ip = normalizedIPRule(d) {
                ips.insert(ip)
            } else if isValidDomain(d) {
                domains.insert(d)
            } else {
                errors += 1
            }
        }
        return ParseResult(domains: domains, ips: ips, parseErrors: errors, format: .domains)
    }

    // MARK: - Adblock format

    private static func parseAdblock(_ text: String) -> ParseResult {
        var domains = Set<String>()
        var errors = 0
        domains.reserveCapacity(50_000)

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("||") else { continue }

            // Strip "||" prefix and everything from "^" or "/" onwards
            var domain = String(l.dropFirst(2))
            if let caret = domain.firstIndex(of: "^") { domain = String(domain[..<caret]) }
            if let slash = domain.firstIndex(of: "/") { domain = String(domain[..<slash]) }
            domain = domain.trimmingCharacters(in: .whitespaces).lowercased()

            // Skip entries with options, wildcards inside the domain, or port numbers
            guard !domain.contains("*"), !domain.contains("$"), !domain.contains(":") else { continue }

            if isValidDomain(domain) {
                domains.insert(domain)
            } else {
                errors += 1
            }
        }
        return ParseResult(domains: domains, ips: [], parseErrors: errors, format: .adblock)
    }

    // MARK: - Validation

    /// Very light domain validation — rejects obviously bad strings without regex overhead.
    static func isValidDomain(_ domain: String) -> Bool {
        guard !domain.isEmpty, domain.count <= 253 else { return false }
        // Must contain at least one dot (no TLD-only entries)
        guard domain.contains(".") else { return false }
        // No spaces, no protocol prefixes
        guard !domain.contains(" "), !domain.hasPrefix("http") else { return false }
        // Labels must be non-empty on both sides of each dot
        for label in domain.split(separator: ".", omittingEmptySubsequences: false) {
            if label.isEmpty || label.count > 63 { return false }
        }
        return true
    }

    static func normalizedIPRule(_ rule: String) -> String? {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2,
                  let prefix = Int(parts[1]),
                  let base = normalizedIPAddress(parts[0]) else { return nil }
            let maxPrefix = base.contains(":") ? 128 : 32
            guard prefix >= 0, prefix <= maxPrefix else { return nil }
            return "\(base)/\(prefix)"
        }

        return normalizedIPAddress(trimmed)
    }

    static func normalizedIPAddress(_ ip: String) -> String? {
        var ipv4 = in_addr()
        if ip.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            return withUnsafeBytes(of: ipv4) { raw in
                raw.map(String.init).joined(separator: ".")
            }
        }

        var ipv6 = in6_addr()
        if ip.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6, &ipv6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil {
                return String(cString: buffer)
            }
        }

        return nil
    }
}
