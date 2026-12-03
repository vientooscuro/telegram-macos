import Foundation

public let maximumAccountsLimit: Int = 500

public func canAddAccount(recordCount: Int) -> Bool {
    return recordCount < maximumAccountsLimit
}
