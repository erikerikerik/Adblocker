// ListManager.swift
// Downloads, caches, and manages multiple blocklists.
// Each list is stored as a flat text file under the cache directory.
// The BlockEngine is rebuilt whenever lists change.

import Foundation
import StreamGuardShared

// MARK: - BlockList model

struct BlockList: Codable, Identifiable {
    var id: String           // UUID string
    var name: String
    var url: String          // source URL (empty for manual/custom)
    var enabled: Bool
    var format: ListFormat
    var domainCount: Int
    var lastUpdated: Date?
    var autoUpdate: Bool     // refresh on startup + every 24 h
    var domains: Set<String> = [] // in-memory only, not persisted in config
    var ips: Set<String> = []     // in-memory only, not persisted in config

    enum CodingKeys: String, CodingKey {
        case id, name, url, enabled, format, domainCount, lastUpdated, autoUpdate
        // `domains` is excluded from JSON
    }

    init(id: String = UUID().uuidString,
         name: String,
         url: String,
         enabled: Bool = true,
         format: ListFormat = .auto,
         domainCount: Int = 0,
         lastUpdated: Date? = nil,
         autoUpdate: Bool = true) {
        self.id = id; self.name = name; self.url = url
        self.enabled = enabled; self.format = format
        self.domainCount = domainCount; self.lastUpdated = lastUpdated
        self.autoUpdate = autoUpdate; self.domains = []; self.ips = []
    }
}

// MARK: - Config (persisted to disk)

struct Config: Codable {
    var lists: [BlockList]
    var customDomains: [String]
    var customIPs: [String]
    var upstreamDNS: String
    var blockResponseMode: String   // "nxdomain" or "zero"
    var logLimit: Int

    static var defaults: Config {
        Config(
            lists: [
                BlockList(
                    name: "Steven Black's Unified Hosts",
                    url: "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts",
                    format: .hosts),
                BlockList(
                    name: "OISD Big (Ads + Trackers)",
                    url: "https://big.oisd.nl/domainswild",
                    format: .domains),
                BlockList(
                    name: "HaGeZi Multi Pro",
                    url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/domains/pro.txt",
                    format: .domains),
            ],
            customDomains: [],
            customIPs: [],
            upstreamDNS: "8.8.8.8",
            blockResponseMode: "nxdomain",
            logLimit: 2000
        )
    }
}

// MARK: - ListManager

final class ListManager {

    let configURL: URL
    let cacheDir: URL
    private(set) var config: Config
    private let blockEngine: BlockEngine
    private let configQueue = DispatchQueue(label: "com.streamguard.config")

    var onChange: (() -> Void)?
    var onUpstreamChange: ((String) -> Void)?
    var onDownloadStart: ((String) -> Void)?              // listName
    var onDownloadComplete: ((String, Int, Bool) -> Void)? // listName, domainCount, success

    init(blockEngine: BlockEngine) {
        self.blockEngine = blockEngine

        let support = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
                   ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library")
        let appDir = support.appendingPathComponent("Application Support/StreamGuard")
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)

        self.configURL = appDir.appendingPathComponent("config.json")
        self.cacheDir  = appDir.appendingPathComponent("cache")
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        // Load existing config or use defaults
        if let data = try? Data(contentsOf: configURL),
           let saved = try? JSONDecoder().decode(Config.self, from: data) {
            self.config = saved
        } else {
            self.config = .defaults
            saveConfig()
        }
    }

    // MARK: - Startup

    func loadAndRebuild(completion: @escaping () -> Void) {
        // Load cached domain files for all lists, then rebuild BlockEngine
        let lists = config.lists
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var updated = lists
            for i in updated.indices {
                let cached = self.loadCached(listID: updated[i].id)
                updated[i].domains = cached.domains
                updated[i].ips = cached.ips
                updated[i].domainCount = updated[i].domains.count + updated[i].ips.count
            }
            self.configQueue.sync { self.config.lists = updated }
            self.saveConfig()
            self.blockEngine.setCustomDomains(self.config.customDomains)
            self.blockEngine.setCustomIPs(self.config.customIPs)
            self.publishSharedRules(from: updated)
            self.blockEngine.rebuild(from: updated, completion: completion)
        }
    }

    func autoUpdateIfNeeded() {
        for list in config.lists where list.autoUpdate && list.enabled {
            let stale = list.lastUpdated.map { Date().timeIntervalSince($0) > 86400 } ?? true
            if stale {
                downloadAndCache(list: list)
            }
        }
    }

    // MARK: - Download

    func downloadAndCache(list: BlockList, completion: ((Bool) -> Void)? = nil) {
        guard let url = URL(string: list.url), !list.url.isEmpty else {
            completion?(false); return
        }
        fputs("StreamGuard: downloading \(list.name)…\n", stderr)
        onDownloadStart?(list.name)

        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let self, let data, error == nil,
                  let text = String(data: data, encoding: .utf8) else {
                fputs("StreamGuard: failed to download \(list.name)\n", stderr)
                self?.onDownloadComplete?(list.name, 0, false)
                completion?(false); return
            }

            let result = ListParser.parse(text, format: list.format)
            self.writeCacheFile(listID: list.id, domains: result.domains, ips: result.ips)

            self.configQueue.sync {
                if let idx = self.config.lists.firstIndex(where: { $0.id == list.id }) {
                    self.config.lists[idx].domains = result.domains
                    self.config.lists[idx].ips = result.ips
                    self.config.lists[idx].domainCount = result.domains.count + result.ips.count
                    self.config.lists[idx].lastUpdated = Date()
                }
            }
            self.saveConfig()
            self.publishSharedRules()
            self.blockEngine.rebuild(from: self.config.lists)
            fputs("StreamGuard: loaded \(result.domains.count) domains and \(result.ips.count) IP rules from \(list.name)\n", stderr)
            self.onDownloadComplete?(list.name, result.domains.count + result.ips.count, true)
            completion?(true)
        }.resume()
    }

    // MARK: - CRUD operations

    func addList(name: String, url: String, format: ListFormat = .auto) -> BlockList {
        let list = BlockList(name: name, url: url, format: format)
        configQueue.sync { config.lists.append(list) }
        saveConfig()
        downloadAndCache(list: list)
        onChange?()
        return list
    }

    func removeList(id: String) {
        configQueue.sync { config.lists.removeAll { $0.id == id } }
        deleteCacheFile(listID: id)
        saveConfig()
        publishSharedRules()
        blockEngine.rebuild(from: config.lists)
        onChange?()
    }

    func toggleList(id: String, enabled: Bool) {
        configQueue.sync {
            if let idx = config.lists.firstIndex(where: { $0.id == id }) {
                config.lists[idx].enabled = enabled
            }
        }
        saveConfig()
        publishSharedRules()
        blockEngine.rebuild(from: config.lists)
        onChange?()
    }

    func refreshList(id: String) {
        guard let list = config.lists.first(where: { $0.id == id }) else { return }
        downloadAndCache(list: list)
    }

    // Custom rules
    func setCustomDomains(_ domains: [String]) {
        configQueue.sync { config.customDomains = domains }
        blockEngine.setCustomDomains(domains)
        saveConfig()
        publishSharedRules()
        onChange?()
    }

    func setCustomIPs(_ ips: [String]) {
        configQueue.sync { config.customIPs = ips }
        blockEngine.setCustomIPs(ips)
        saveConfig()
        publishSharedRules()
        onChange?()
    }

    func updateUpstreamDNS(_ dns: String) {
        configQueue.sync { config.upstreamDNS = dns }
        saveConfig()
        onUpstreamChange?(dns)
        onChange?()
    }

    // MARK: - Cache I/O

    private func cacheURL(for listID: String) -> URL {
        cacheDir.appendingPathComponent("\(listID).txt")
    }

    private func loadCached(listID: String) -> (domains: Set<String>, ips: Set<String>) {
        let file = cacheURL(for: listID)
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return ([], []) }
        let result = ListParser.parse(text, format: .domains)
        return (result.domains, result.ips)
    }

    private func writeCacheFile(listID: String, domains: Set<String>, ips: Set<String>) {
        let text = domains.union(ips).sorted().joined(separator: "\n")
        try? text.write(to: cacheURL(for: listID), atomically: true, encoding: .utf8)
    }

    private func deleteCacheFile(listID: String) {
        try? FileManager.default.removeItem(at: cacheURL(for: listID))
    }

    private func publishSharedRules(from lists: [BlockList]? = nil) {
        let currentLists = lists ?? config.lists
        var domains = Set(config.customDomains.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
        var ips = Set(config.customIPs.compactMap { ListParser.normalizedIPRule($0) })

        for list in currentLists where list.enabled {
            domains.formUnion(list.domains)
            ips.formUnion(list.ips)
        }

        let snapshot = SharedRuleSnapshot(
            blockedDomains: domains.filter { !$0.isEmpty }.sorted(),
            blockedIPs: ips.sorted()
        )

        do {
            try SharedRuleStore.write(snapshot)
        } catch {
            fputs("StreamGuard: failed to publish shared rules: \(error)\n", stderr)
        }
    }

    // MARK: - Persist config

    private func saveConfig() {
        guard let data = try? JSONEncoder().encode(config) else { return }
        try? data.write(to: configURL, options: .atomic)
    }

    // MARK: - IPC-friendly snapshot

    func listSnapshots() -> [ListSnapshot] {
        config.lists.map {
            ListSnapshot(id: $0.id, name: $0.name, url: $0.url, enabled: $0.enabled,
                         domainCount: $0.domainCount, lastUpdated: $0.lastUpdated)
        }
    }
}

struct ListSnapshot: Codable {
    var id: String
    var name: String
    var url: String
    var enabled: Bool
    var domainCount: Int
    var lastUpdated: Date?
}
