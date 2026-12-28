import Foundation
import PlatformServices

public enum ForkSecurityWarnings {
    public static func mayImpersonateSupport(name: String, verified: Bool, serviceAccount: Bool, ownAccount: Bool) -> Bool {
        guard !verified, !serviceAccount, !ownAccount else { return false }
        let markers = ["telegram", "телеграм", "безопасност", "security", "support", "поддержк", "служба", "модерац", "moderat", "verification", "верификац", "notification", "уведомлен"]
        let name = name.lowercased()
        return markers.contains { name.contains($0) }
    }

    public static func claimMiniAppWarning(account: Int64, bot: Int64) -> Bool {
        claim(key: "BananaSecurity.miniAppWarned", account: account, peer: bot)
    }

    public static func claimSupportWarning(account: Int64, peer: Int64) -> Bool {
        claim(key: "BananaSecurity.fakeSupportWarned", account: account, peer: peer)
    }

    private static func claim(key: String, account: Int64, peer: Int64) -> Bool {
        let defaults = UserDefaults.settings
        var shown = defaults.stringArray(forKey: key) ?? []
        let item = "\(account):\(peer)"
        guard !shown.contains(item) else { return false }
        shown.append(item)
        defaults.set(shown, forKey: key)
        return true
    }
}
