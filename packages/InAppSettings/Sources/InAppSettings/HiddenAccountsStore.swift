import Postbox
import SwiftSignalKit
import TelegramCore

public enum HiddenAccountsStore {
    private static let key = applicationSpecificPreferencesKey(1103)

    public static func policy(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<HiddenAccountsPolicy?, NoError> {
        return accountManager.sharedData(keys: [key])
        |> map { decode($0.entries[key]) }
        |> distinctUntilChanged
    }

    public static func policy(transaction: AccountManagerModifier<TelegramAccountManagerTypes>) -> HiddenAccountsPolicy? {
        return decode(transaction.getSharedData(key))
    }

    public static func update(accountManager: AccountManager<TelegramAccountManagerTypes>,
                              _ update: @escaping (inout HiddenAccountsPolicy, Set<Int64>) -> Void) -> Signal<Bool, NoError> {
        return accountManager.transaction { transaction in
            guard let original = policy(transaction: transaction) else { return false }
            var updated = original
            let accounts = Set(transaction.getRecords().lazy.filter { record in
                !record.attributes.contains { attribute in
                    if case .loggedOut = attribute { return true }
                    return false
                }
            }.map { $0.id.int64 })
            update(&updated, accounts)
            guard updated != original else { return false }
            transaction.updateSharedData(key) { _ in PreferencesEntry(updated) }
            return true
        }
    }

    public static func release(owner: HiddenAccountOwner, accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Bool?, NoError> {
        return accountManager.transaction { transaction in
            release(owner: owner, transaction: transaction)
        }
    }

    static func release(owner: HiddenAccountOwner, transaction: AccountManagerModifier<TelegramAccountManagerTypes>) -> Bool? {
        guard var updated = policy(transaction: transaction) else { return nil }
        if updated.owners.values.contains(owner) {
            updated.release(owner: owner)
            transaction.updateSharedData(key) { _ in PreferencesEntry(updated) }
        }
        return updated.owners.values.contains { $0.authorizationID == owner.authorizationID }
    }

    private static func decode(_ entry: PreferencesEntry?) -> HiddenAccountsPolicy? {
        if let entry { return entry.get(HiddenAccountsPolicy.self) }
        return HiddenAccountsPolicy()
    }
}
