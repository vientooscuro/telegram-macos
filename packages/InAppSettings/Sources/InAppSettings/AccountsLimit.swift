public let maximumAccountsLimit = 500
public let normalAccountsLimit = maximumAccountsLimit

public func canAddAccount(recordCount: Int) -> Bool { recordCount < maximumAccountsLimit }
public func canAddAccount(count: Int, premium: Bool) -> Bool { canAddAccount(recordCount: count) }
