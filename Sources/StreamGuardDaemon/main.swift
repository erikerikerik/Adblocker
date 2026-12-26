// main.swift — StreamGuard DNS Proxy Daemon (LEGACY / FALLBACK MODE)
//
// This daemon is NOT the primary protection mechanism.
// The NEFilterDataProvider System Extension is the recommended path.
// This daemon remains for:
//   • Rule and list engine testing without a signed System Extension.
//   • Fallback DNS blocking when the Network Extension is not installed.
//
// Runs as the logged-in user via a LaunchAgent (no root needed — port 5300).
// pf redirects system port 53 → 5300 at boot via com.streamguard.pfrules LaunchDaemon.
// Start order: BlockEngine → ListManager → DNSProxy → IPCServer

import Foundation
import Darwin

// Ignore SIGPIPE so write() to a disconnected IPC client returns -1 instead of
// killing the process. Essential for any server that writes to sockets.
signal(SIGPIPE, SIG_IGN)

fputs("""
╔══════════════════════════════════════════╗
║  StreamGuard DNS Proxy Daemon v1.4       ║
║  Legacy / fallback mode — use NE filter  ║
║  for production blocking.                ║
╚══════════════════════════════════════════╝
""", stderr)

// MARK: - pf redirect: 53 → 5300
// macOS may have mDNSResponder or another service on port 53.
// We run on 5300 and use pf to transparently redirect DNS queries.
func setupPFRedirect() {
    let rules = "rdr pass on lo0 proto udp from any to 127.0.0.1 port 53 -> 127.0.0.1 port 5300\n"
    let tmpPath = "/tmp/com.streamguard.pfrules"
    try? rules.write(toFile: tmpPath, atomically: true, encoding: .utf8)

    func pfctl(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/pfctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError  = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }

    pfctl(["-a", "com.streamguard", "-f", tmpPath])  // load anchor
    pfctl(["-e"])                                      // enable pf (no-op if already on)
    fputs("StreamGuard: pf redirect 53→5300 installed\n", stderr)
}

// MARK: - Global daemon objects
//
// IMPORTANT: These MUST be globals, not locals in a function.
//
// Swift's ARC releases local variables as soon as they can no longer be used.
// dispatchMain() / DispatchSemaphore.wait() are never-returning, so the
// compiler treats locals declared before them as dead and releases them eagerly —
// while background queues (DNS receive loop, IPC accept loop, stats timer) are
// still running those objects. That causes use-after-free → SIGTRAP.
//
// Global variables are never released for the lifetime of the process, which is
// exactly what a daemon needs.

let blockEngine  = BlockEngine()
let logger       = ConnectionLogger(capacity: 2000)
let listManager  = ListManager(blockEngine: blockEngine)
let ipcServer    = IPCServer(listManager: listManager, blockEngine: blockEngine, logger: logger)
let bootstrapUpstream = ProcessInfo.processInfo.environment["STREAMGUARD_BOOTSTRAP_UPSTREAM"] ?? "1.1.1.1"
let dnsProxy     = DNSProxy(port: 5300,
                             upstreamDNS: listManager.config.upstreamDNS,
                             fallbackDNS: [bootstrapUpstream, "1.1.1.1", "9.9.9.9", "8.8.8.8"],
                             blockEngine: blockEngine,
                             logger: logger)
listManager.onUpstreamChange = { dnsProxy.updateUpstreamDNS($0) }

// MARK: - Entry point

setupPFRedirect()

// 1. Load cached lists, then rebuild the block engine
fputs("StreamGuard: loading cached blocklists…\n", stderr)
listManager.loadAndRebuild {
    fputs("StreamGuard: \(blockEngine.domainCount) domains loaded.\n", stderr)
    // 2. Auto-update any stale lists in the background
    listManager.autoUpdateIfNeeded()
}

// 3. Start DNS proxy
do {
    try dnsProxy.start()
} catch {
    fputs("StreamGuard: failed to start DNS proxy on port 5300: \(error)\n", stderr)
    fputs("          → Another process may be using port 5300. Check: lsof -i :5300\n", stderr)
    exit(1)
}

// 4. Start IPC server
do {
    try ipcServer.start()
} catch {
    fputs("StreamGuard: IPC server error: \(error) (continuing without UI support)\n", stderr)
}

fputs("StreamGuard: daemon ready.\n", stderr)

// 5. Block the main thread forever.
// Named variable ensures the semaphore is retained for its entire blocking lifetime.
// (A temporary `DispatchSemaphore(value:0).wait()` is technically correct but some
// compiler versions may release the temporary before wait() parks the thread.)
let _keepAlive = DispatchSemaphore(value: 0)
_keepAlive.wait()
