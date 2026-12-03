import Foundation

public struct HiddenAccountOwner: Codable, Equatable {
    public let accountId: Int64
    public let authorizationID: Data

    public init(accountId: Int64, authorizationID: Data) {
        self.accountId = accountId
        self.authorizationID = authorizationID
    }
}

public struct HiddenAccountsPolicy: Codable, Equatable {
    public private(set) var owners: [Int64: HiddenAccountOwner] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let owners = try container.decode([Int64: HiddenAccountOwner].self, forKey: .owners)
        var authorizationIDs: [Int64: Data] = [:]
        var ownersByAuthorization: [Data: Int64] = [:]
        for owner in owners.values {
            guard owners[owner.accountId] == nil, owner.authorizationID.count == 32,
                  authorizationIDs[owner.accountId].map({ $0 == owner.authorizationID }) ?? true,
                  ownersByAuthorization[owner.authorizationID].map({ $0 == owner.accountId }) ?? true else {
                throw DecodingError.dataCorruptedError(forKey: .owners, in: container, debugDescription: "Invalid hidden account owners")
            }
            authorizationIDs[owner.accountId] = owner.authorizationID
            ownersByAuthorization[owner.authorizationID] = owner.accountId
        }
        self.owners = owners
    }

    public func canManage(_ accountId: Int64, owner: HiddenAccountOwner, activeAccountIds: Set<Int64>) -> Bool {
        guard accountId != owner.accountId, owner.authorizationID.count == 32,
              activeAccountIds.contains(accountId), activeAccountIds.contains(owner.accountId), owners[owner.accountId] == nil,
              !owners.values.contains(where: {
                  $0.accountId == accountId || ($0 != owner && ($0.accountId == owner.accountId || $0.authorizationID == owner.authorizationID))
              }) else { return false }
        return owners[accountId].map { $0 == owner } ?? true
    }

    @discardableResult
    public mutating func setHidden(_ hidden: Bool, accountId: Int64, owner: HiddenAccountOwner, activeAccountIds: Set<Int64>) -> Bool {
        guard canManage(accountId, owner: owner, activeAccountIds: activeAccountIds) else { return false }
        let replacement = hidden ? owner : nil
        guard owners[accountId] != replacement else { return false }
        owners[accountId] = replacement
        return true
    }

    public mutating func release(owner: HiddenAccountOwner) {
        owners = owners.filter { $0.value != owner }
    }

    public mutating func removeInactive(accountIds: Set<Int64>) {
        owners = owners.filter { accountIds.contains($0.key) && accountIds.contains($0.value.accountId) }
    }
}

public struct HiddenAccountsSessionState: Equatable {
    public private(set) var policy: HiddenAccountsPolicy?
    private var unlockedAccounts: [Int64: HiddenAccountOwner] = [:]

    public init() {}

    public mutating func updatePolicy(_ policy: HiddenAccountsPolicy?) {
        self.policy = policy
        unlockedAccounts = unlockedAccounts.filter { policy?.owners[$0.key] == $0.value }
    }

    public mutating func unlock(owner: HiddenAccountOwner) {
        guard let policy else { return }
        for (accountId, savedOwner) in policy.owners where savedOwner == owner {
            unlockedAccounts[accountId] = owner
        }
    }

    public mutating func relock() {
        unlockedAccounts.removeAll()
    }

    public func canOpen(_ accountId: Int64, externally: Bool = false) -> Bool {
        guard let policy else { return false }
        guard let owner = policy.owners[accountId] else { return true }
        return !externally && unlockedAccounts[accountId] == owner
    }

    public func preferredAccountId(_ orderedAccountIds: [Int64], preferred: Int64?, externally: Bool = false) -> Int64? {
        if let preferred, orderedAccountIds.contains(preferred) {
            if canOpen(preferred, externally: externally) { return preferred }
            if let owner = policy?.owners[preferred]?.accountId, orderedAccountIds.contains(owner), canOpen(owner, externally: externally) {
                return owner
            }
        }
        return orderedAccountIds.first(where: { canOpen($0, externally: externally) })
    }
}
