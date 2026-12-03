import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

public enum RecentLoginCodeProtection {
    public enum Decision: Equatable {
        case allowed
        case recentCode
        case opaqueRichContent
    }

    private static let servicePeer = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(777000))

    public static func check(account: Account, destination: PeerId, messages: [EnqueueMessage]) -> Signal<Decision, NoError>? {
        guard FastSettings.guardRecentLoginCodes, destination != servicePeer else { return nil }
        var texts: [String] = []
        var forwardsServiceMessage = false
        for message in messages {
            switch message {
            case let .message(text, attributes, _, _, _, _, _, _, _, _):
                if !text.isEmpty { texts.append(text) }
                for case let rich as RichTextMessageAttribute in attributes {
                    guard let text = rich.instantPage.loginCodeGuardText else { return .single(.opaqueRichContent) }
                    texts.append(text)
                }
            case let .forward(source, _, _, _, _):
                forwardsServiceMessage = forwardsServiceMessage || source.peerId == servicePeer
            }
        }
        return check(account: account, texts: texts, forwardsServiceMessage: forwardsServiceMessage)
    }

    public static func check(account: Account, destination: PeerId, text: String, forwards: [MessageId]) -> Signal<Decision, NoError>? {
        guard FastSettings.guardRecentLoginCodes, destination != servicePeer else { return nil }
        return check(account: account, texts: [text], forwardsServiceMessage: forwards.contains { $0.peerId == servicePeer })
    }

    private static func check(account: Account, texts: [String], forwardsServiceMessage: Bool) -> Signal<Decision, NoError>? {
        guard forwardsServiceMessage || texts.contains(where: { $0.lazy.filter(\.isNumber).prefix(5).count == 5 }) else { return nil }
        return TelegramEngine(account: account).data.get(TelegramEngine.EngineData.Item.Messages.TopMessage(id: servicePeer))
        |> map { message in
            guard let message, FastSettings.guardRecentLoginCodes else { return .allowed }
            let codes = recentCodes(in: message.text, timestamp: Int64(message.timestamp), now: Int64(Date().timeIntervalSince1970))
            return shouldBlock(texts: texts, forwardsServiceMessage: forwardsServiceMessage, codes: codes) ? .recentCode : .allowed
        }
    }

    static func recentCodes(in text: String, timestamp: Int64, now: Int64) -> Set<String> {
        guard timestamp <= now, now >= 0, timestamp > now - 15 * 60 else { return [] }
        var codes = Set<String>()
        var current = ""
        for character in text + " " {
            if character.isASCII && character.isNumber {
                current.append(character)
            } else {
                if current.count == 5 || current.count == 6 { codes.insert(current) }
                current = ""
            }
        }
        return codes
    }

    static func shouldBlock(texts: [String], forwardsServiceMessage: Bool, codes: Set<String>) -> Bool {
        guard !codes.isEmpty else { return false }
        return forwardsServiceMessage || texts.contains { text in
            let digits = text.filter(\.isNumber)
            return codes.contains { text.contains($0) || digits.contains($0) }
        }
    }
}
