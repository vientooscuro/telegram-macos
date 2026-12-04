import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

public final class ArchiveLockSession {
    public let identity = UUID()
    public enum Status: Equatable {
        case unavailable
        case disabled
        case locked
        case unlocked
    }

    public struct State: Equatable {
        public fileprivate(set) var generation: UInt64 = 0
        fileprivate var settings: [Int64: ArchiveLockCredential]?
        fileprivate var unlocked: [Int64: ArchiveLockCredential] = [:]
        fileprivate var revealed: Set<Int64> = []

        public func credential(_ accountId: AccountRecordId) -> ArchiveLockCredential? {
            return settings?[accountId.int64]
        }

        public func status(_ accountId: AccountRecordId) -> Status {
            guard let settings else { return .unavailable }
            guard let credential = settings[accountId.int64] else { return .disabled }
            return unlocked[accountId.int64] == credential ? .unlocked : .locked
        }

        public func showsFolder(_ accountId: AccountRecordId) -> Bool {
            switch status(accountId) {
            case .disabled, .unlocked: return true
            case .locked: return revealed.contains(accountId.int64)
            case .unavailable: return false
            }
        }
    }

    private let stateValue = Atomic(value: State())
    private let statePromise = ValuePromise(State(), ignoreRepeated: true)
    private let settingsDisposable = MetaDisposable()
    private var biometricAttempt: UInt64?

    public init(accountManager: AccountManager<TelegramAccountManagerTypes>) {
        settingsDisposable.set((ArchiveLockStore.settings(accountManager: accountManager) |> deliverOnMainQueue).start(next: { [weak self] settings in
            self?.update { state in
                if state.settings != settings {
                    state.generation &+= 1
                }
                state.settings = settings
                state.unlocked = state.unlocked.filter { settings?[$0.key] == $0.value }
                state.revealed = state.revealed.filter { settings?[$0] != nil }
            }
        }))
    }

    public var state: State { stateValue.with { $0 } }
    public var changes: Signal<State, NoError> { statePromise.get() }

    @discardableResult
    public func authorize(accountId: AccountRecordId, credential: ArchiveLockCredential, generation: UInt64) -> Bool {
        var accepted = false
        update { state in
            guard state.generation == generation, state.credential(accountId) == credential else { return }
            state.unlocked[accountId.int64] = credential
            accepted = true
        }
        return accepted
    }

    public func reveal(accountId: AccountRecordId) {
        update { state in
            guard state.credential(accountId) != nil else { return }
            state.revealed.insert(accountId.int64)
        }
    }

    public func beginBiometricAttempt(accountId: AccountRecordId) -> UInt64? {
        assert(Queue.mainQueue().isCurrent())
        let state = self.state
        guard biometricAttempt == nil, state.status(accountId) == .locked, state.credential(accountId)?.usesBiometrics == true else { return nil }
        biometricAttempt = state.generation
        return state.generation
    }

    public func finishBiometricAttempt(generation: UInt64) -> Bool {
        assert(Queue.mainQueue().isCurrent())
        guard biometricAttempt == generation else { return false }
        biometricAttempt = nil
        return state.generation == generation
    }

    public func relock(preserveBiometricPrompt: Bool = false) {
        assert(Queue.mainQueue().isCurrent())
        if preserveBiometricPrompt, biometricAttempt != nil { return }
        biometricAttempt = nil
        update { state in
            state.generation &+= 1
            state.unlocked.removeAll()
            state.revealed.removeAll()
        }
    }

    private func update(_ f: (inout State) -> Void) {
        assert(Queue.mainQueue().isCurrent())
        let state = LocalMessageRestoreAccessGate.withAccessMutation {
            stateValue.modify { existing in
                var updated = existing
                f(&updated)
                return updated
            }
        }
        statePromise.set(state)
    }
}
