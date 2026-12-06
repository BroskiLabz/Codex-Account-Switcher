import Foundation

public enum RuntimeSwitchError: LocalizedError, Equatable, Sendable {
    case indeterminate
    case credentialChanged

    public var errorDescription: String? {
        switch self {
        case .indeterminate:
            "The running Codex account could not be confirmed. Automatic switching is suspended until the connection is verified."
        case .credentialChanged:
            "The Codex login changed during the handoff. The newer login was preserved; reconnect before switching again."
        }
    }
}

public protocol RuntimeAccountSwitching: Sendable {
    func prepare(profileHome: URL) async throws
    func select(profileHome: URL, expectedAccountID: String) async throws
    func release() async throws
}

/// Only this service is used by the macOS client: no Desktop termination path.
public actor SeamlessSwitchService: SwitchServicing {
    private let store: AccountStore
    private let runtime: any RuntimeAccountSwitching
    private var switching = false

    public init(store: AccountStore, runtime: any RuntimeAccountSwitching) {
        self.store = store
        self.runtime = runtime
    }

    public func switchAccount(to targetID: UUID) async throws {
        try Task.checkCancellation()
        guard !switching else { throw AccountStoreError.accountOperationInProgress }
        switching = true
        defer { switching = false }
        let registry = try await store.loadRegistry()
        guard let originalID = registry.activeAccountID else { throw AccountStoreError.activeProfileMissing }
        guard originalID != targetID else { return }
        let original = try await store.profile(id: originalID)
        let target = try await store.profile(id: targetID)
        guard let originalAccount = original.accountID, let targetAccount = target.accountID,
              let current = try CredentialIdentity.read(from: await store.activeCodexHome()), current.matches(original),
              let next = try CredentialIdentity.read(from: await store.profileHome(id: targetID)), next.matches(target) else {
            throw AccountStoreError.activeCredentialMismatch
        }
        guard try await store.syncActiveCredential().activeAccountID == originalID else {
            throw AccountStoreError.activeCredentialMismatch
        }
        var mayHaveChanged = false
        do {
            try await runtime.prepare(profileHome: await store.profileHome(id: originalID))
            try Task.checkCancellation()
            mayHaveChanged = true
            try await runtime.select(profileHome: await store.profileHome(id: targetID), expectedAccountID: targetAccount)
            try await store.activateTargetCredential(id: targetID)
            try await store.commitActiveAccountID(targetID)
        } catch {
            let originalError = error
            if mayHaveChanged {
                do {
                    try await runtime.select(profileHome: await store.profileHome(id: originalID), expectedAccountID: originalAccount)
                    try await store.restoreActiveCredential(id: originalID)
                    try await store.commitActiveAccountID(originalID)
                } catch {
                    try? await runtime.release()
                    throw RuntimeSwitchError.indeterminate
                }
            }
            try? await runtime.release()
            throw originalError
        }
        try await runtime.release()
    }
}
