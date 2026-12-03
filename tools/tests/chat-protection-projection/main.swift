public struct MessageHistoryEntryLocation: Equatable {}
public struct MessageEntryAdditionalData: Equatable { public init() {} }
public struct AutoplayMediaPreferences: Equatable {}
public enum ForkChatDiagnosticPreference: Hashable { case sample }
public struct MessageMarkerPreferences: Equatable {}
public struct GlassBubbleStyle: Equatable { public init() {} }

let off = ChatHistoryProtectionProjection.bypass(enabled: false, isSecret: false)
let on = ChatHistoryProtectionProjection.bypass(enabled: true, isSecret: false)
precondition(off == false && on == true)
let before = ChatHistoryEntryData(copyProtectionBypass: off)
let after = ChatHistoryEntryData(copyProtectionBypass: on)
precondition(before != after && after != before)
precondition(ChatHistoryEntryData(copyProtectionBypass: false) == before)
let secretOff = ChatHistoryProtectionProjection.bypass(enabled: false, isSecret: true)
let secretOn = ChatHistoryProtectionProjection.bypass(enabled: true, isSecret: true)
precondition(!secretOff && !secretOn)
precondition(ChatHistoryEntryData(copyProtectionBypass: secretOff) == ChatHistoryEntryData(copyProtectionBypass: secretOn))
for bypass in [false, true, false] {
    let protected = FakeMessage(containsSecretMedia: false, serverProtected: true, bypass: bypass)
    precondition(mediaProtection(protected) == !bypass)
    let secret = FakeMessage(containsSecretMedia: true, serverProtected: true, bypass: bypass)
    precondition(mediaProtection(secret))
    let secretWithoutCopyFlag = FakeMessage(containsSecretMedia: true, serverProtected: false, bypass: bypass)
    precondition(mediaProtection(secretWithoutCopyFlag))
}
print("chat protection projection tests passed")
