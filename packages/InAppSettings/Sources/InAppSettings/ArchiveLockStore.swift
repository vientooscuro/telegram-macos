import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

public enum ArchiveLockStore {
    private static let key = applicationSpecificPreferencesKey(1104)

    public static func settings(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<[Int64: ArchiveLockCredential]?, NoError> {
        return accountManager.sharedData(keys: [key])
        |> map { decode($0.entries[key]) }
        |> distinctUntilChanged
    }

    public static func replace(accountManager: AccountManager<TelegramAccountManagerTypes>, accountId: AccountRecordId,
                               expected: ArchiveLockCredential?, replacement: ArchiveLockCredential?,
                               isAllowed: @escaping () -> Bool) -> Signal<Bool, NoError> {
        return accountManager.transaction { transaction in
            guard isAllowed(), var credentials = decode(transaction.getSharedData(key)), credentials[accountId.int64] == expected,
                  transaction.getRecords().contains(where: { record in
                      guard record.id == accountId else { return false }
                      return !record.attributes.contains { attribute in
                          if case .loggedOut = attribute { return true }
                          return false
                      }
                  }) else { return false }
            if replacement == nil, let expected {
                let owner = HiddenAccountOwner(accountId: accountId.int64, authorizationID: expected.authorizationID)
                guard HiddenAccountsStore.release(owner: owner, transaction: transaction) != nil else { return false }
            }
            credentials[accountId.int64] = replacement
            transaction.updateSharedData(key) { _ in PreferencesEntry(credentials) }
            return true
        }
    }

    private static func decode(_ entry: PreferencesEntry?) -> [Int64: ArchiveLockCredential]? {
        guard let entry else { return [:] }
        guard let credentials = entry.get([Int64: ArchiveLockCredential].self), credentials.values.allSatisfy(\.isValid) else { return nil }
        return credentials
    }
}
