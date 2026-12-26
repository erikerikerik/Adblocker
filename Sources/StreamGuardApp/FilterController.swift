// FilterController.swift
// App-side activation and lifecycle management for the NEFilterDataProvider
// System Extension. Owned by AppState; views observe it via @Published.

import Foundation
import NetworkExtension
import SystemExtensions

// MARK: - Filter status

/// Typed status of the Network Extension filter — replaces the old freeform String.
enum FilterStatus: Equatable {
    /// Extension not installed on this machine yet.
    case notInstalled
    /// OSSystemExtensionRequest submitted, waiting for macOS.
    case installing
    /// macOS asked the user to approve in System Settings → Privacy & Security.
    case needsApproval
    /// Extension installed and NEFilterManager.isEnabled == true.
    case active
    /// Extension installed but NEFilterManager.isEnabled == false.
    case disabled
    /// Something went wrong; `message` contains a short description.
    case failed(String)

    var isActive: Bool { self == .active }

    var displayTitle: String {
        switch self {
        case .notInstalled:  return "Not installed"
        case .installing:    return "Installing…"
        case .needsApproval: return "Approval required"
        case .active:        return "Active"
        case .disabled:      return "Disabled"
        case .failed(let m): return "Error — \(m)"
        }
    }

    var symbolName: String {
        switch self {
        case .active:        return "checkmark.shield.fill"
        case .needsApproval: return "exclamationmark.shield.fill"
        case .failed:        return "xmark.shield.fill"
        case .disabled:      return "shield.slash"
        case .installing:    return "arrow.clockwise.circle"
        case .notInstalled:  return "shield"
        }
    }
}

// MARK: - Controller

final class FilterController: NSObject, ObservableObject {
    static let extensionIdentifier = "com.streamguard.app.FilterExtension"

    @Published private(set) var filterStatus: FilterStatus = .notInstalled

    var isFilterActive: Bool { filterStatus.isActive }
    var needsUserApproval: Bool { filterStatus == .needsApproval }

    private let queue = DispatchQueue(label: "com.streamguard.filter.activation")

    override init() {
        super.init()
        checkCurrentStatus()
    }

    // MARK: - Read current state

    /// Reads NEFilterManager preferences to determine the real current state.
    /// Called on init and after any activation/disable operation.
    func checkCurrentStatus() {
        NEFilterManager.shared().loadFromPreferences { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.filterStatus = .failed(error.localizedDescription)
                    return
                }
                let mgr = NEFilterManager.shared()
                if mgr.providerConfiguration == nil {
                    self.filterStatus = .notInstalled
                } else {
                    self.filterStatus = mgr.isEnabled ? .active : .disabled
                }
            }
        }
    }

    // MARK: - Activate

    func activateSystemExtension() {
        filterStatus = .installing

        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: Self.extensionIdentifier,
            queue: queue
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    // MARK: - Enable / disable

    func enableContentFilter(completion: ((Error?) -> Void)? = nil) {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { [weak self] error in
            if let error {
                DispatchQueue.main.async {
                    self?.filterStatus = .failed(error.localizedDescription)
                    completion?(error)
                }
                return
            }

            // Configure or reconfigure the provider.
            if manager.providerConfiguration == nil {
                let cfg = NEFilterProviderConfiguration()
                cfg.filterSockets = true
                cfg.filterDataProviderBundleIdentifier = Self.extensionIdentifier
                manager.providerConfiguration = cfg
            }
            manager.localizedDescription = "StreamGuard Network Filter"
            manager.isEnabled = true

            manager.saveToPreferences { [weak self] saveError in
                DispatchQueue.main.async {
                    if let saveError {
                        self?.filterStatus = .failed(saveError.localizedDescription)
                    } else {
                        self?.filterStatus = .active
                    }
                    completion?(saveError)
                }
            }
        }
    }

    func disableContentFilter(completion: ((Error?) -> Void)? = nil) {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { [weak self] error in
            if let error {
                DispatchQueue.main.async {
                    self?.filterStatus = .failed(error.localizedDescription)
                    completion?(error)
                }
                return
            }

            manager.isEnabled = false
            manager.saveToPreferences { [weak self] saveError in
                DispatchQueue.main.async {
                    if let saveError {
                        self?.filterStatus = .failed(saveError.localizedDescription)
                    } else {
                        self?.filterStatus = .disabled
                    }
                    completion?(saveError)
                }
            }
        }
    }
}

// MARK: - OSSystemExtensionRequestDelegate

extension FilterController: OSSystemExtensionRequestDelegate {
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        DispatchQueue.main.async { self.filterStatus = .needsApproval }
    }

    func request(_ request: OSSystemExtensionRequest,
                 didFinishWithResult result: OSSystemExtensionRequest.Result) {
        DispatchQueue.main.async { [weak self] in
            // Extension is installed; now turn on the content filter.
            self?.enableContentFilter()
        }
    }

    func request(_ request: OSSystemExtensionRequest,
                 didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.filterStatus = .failed(error.localizedDescription)
        }
    }

    func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }
}
