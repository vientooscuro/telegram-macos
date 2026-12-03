import Foundation

func wait(_ seconds: Double) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
let first = Account(1001)
let second = Account(1002)
let coordinator = StickerIndexAccountsCoordinator()
coordinator.update(accounts: [first, second], primary: first, language: "en")
precondition(PanelStickerSemanticSearch.entries.isEmpty)
FastSettings.smartStickerSearch = true
NotificationCenter.default.post(name: FastSettings.smartStickerSearchDidChange, object: nil)
wait(0.05)
let one = PanelStickerSemanticSearch.entries[ObjectIdentifier(first)]!.worker
let two = PanelStickerSemanticSearch.entries[ObjectIdentifier(second)]!.worker
precondition(one.enabled && two.enabled && one.foreground && !two.foreground)
precondition(SmartStickerIndexStatuses.status(account: first.id.int64) == .ready)
coordinator.update(accounts: [first, second], primary: second, language: "en")
precondition(!one.foreground && two.foreground)
coordinator.update(accounts: [first, second], primary: second, language: "ru")
precondition(one.language == "ru" && two.language == "ru")
coordinator.update(accounts: [second], primary: second, language: "en")
precondition(!one.enabled && two.enabled)
FastSettings.smartStickerSearch = false
NotificationCenter.default.post(name: FastSettings.smartStickerSearchDidChange, object: nil)
precondition(!two.enabled)
precondition(SmartStickerIndexStatuses.status(account: second.id.int64) == .off)

let third = Account(1003)
PanelStickerSemanticSearch.conflict = true
FastSettings.smartStickerSearch = true
coordinator.update(accounts: [third], primary: third, language: "en")
precondition(SmartStickerIndexStatuses.status(account: third.id.int64) == .accountBusy)
PanelStickerSemanticSearch.conflict = false
wait(1.2)
precondition(PanelStickerSemanticSearch.entries[ObjectIdentifier(third)]?.worker.enabled == true)
precondition(SmartStickerIndexStatuses.status(account: third.id.int64) == .ready)
FastSettings.smartStickerSearch = false
NotificationCenter.default.post(name: FastSettings.smartStickerSearchDidChange, object: nil)
print("sticker accounts coordinator checks passed")
