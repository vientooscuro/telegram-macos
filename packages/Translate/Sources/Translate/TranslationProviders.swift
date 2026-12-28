@_exported import TranslationLanguages
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore
#if canImport(Translation)
import Translation
#endif

public enum TranslationProviders {
    public typealias TextResult = (detect: String?, result: String, entities: [MessageTextEntity])
    public typealias ChatRequest = (ExperimentalInternalTranslationService?) -> Signal<Never, TelegramCore.TranslationError>

    public static var hasOverride: Bool {
        TranslationProviderSettings.preferred != .telegram || TranslationProviderSettings.fallback
    }

    public static func canUseExternalProvider(peer: Peer, cachedData: CachedPeerData?) -> Bool {
        switch peer {
        case is TelegramUser:
            guard let cachedData = cachedData as? CachedUserData else { return false }
            return !cachedData.flags.contains(.copyProtectionEnabled) && !cachedData.flags.contains(.myCopyProtectionEnabled)
        case let group as TelegramGroup:
            return !group.flags.contains(.copyProtectionEnabled)
        case let channel as TelegramChannel:
            return !channel.flags.contains(.copyProtectionEnabled)
        default:
            return false
        }
    }

    public static func canUseExternalProvider(message: Message, cachedData: CachedPeerData?) -> Bool {
        guard let peer = message.peers[message.id.peerId], !message.containsSecretMedia, !message.hasServerCopyProtection() else { return false }
        return canUseExternalProvider(peer: peer, cachedData: cachedData)
    }

    public static func translate(
        text: String, from: String?, to: String, allowExternal: Bool = true,
        telegram: @escaping () -> Signal<TextResult, Translate.Error>
    ) -> Signal<TextResult, Translate.Error> {
        return firstTranslation(
            order(allowExternal: allowExternal), text: text, from: from, to: to, telegram: telegram
        )
    }

    public static func translateChat(allowExternal: Bool, telegram: @escaping ChatRequest) -> Signal<Never, TelegramCore.TranslationError> {
        let order = order(allowExternal: allowExternal)
        let plainText = order.filter { $0 != .telegram }
        guard !plainText.isEmpty else { return telegram(nil) }
        let service = OrderedChatTranslationService(providers: plainText)
        if order.first == .telegram {
            return telegram(nil) |> `catch` { _ in telegram(service) }
        }
        let preferred = telegram(service)
        return order.contains(.telegram) ? preferred |> `catch` { _ in telegram(nil) } : preferred
    }

    private static func order(allowExternal: Bool) -> [TranslationBackend] {
        let preferred = TranslationProviderSettings.preferred
        let fallback = TranslationProviderSettings.fallback
        let credentials: Set<TranslationBackend> = fallback && allowExternal
            ? Set([.deepl, .yandex].filter { TranslationProviderCredentials.isConfigured($0) })
            : []
        let choices = TranslationBackend.order(preferred: preferred, fallback: fallback, credentials: credentials)
            .filter { allowExternal || !$0.isExternal }
        return choices.isEmpty ? [.telegram] : choices
    }

    private static func firstTranslation(
        _ providers: [TranslationBackend], text: String, from: String?, to: String,
        telegram: @escaping () -> Signal<TextResult, Translate.Error>
    ) -> Signal<TextResult, Translate.Error> {
        guard let provider = providers.first else { return .fail(.generic) }
        let result: Signal<TextResult, Translate.Error>
        if provider == .telegram {
            result = telegram() |> mapToSignal { value in
                value.result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .fail(.generic) : .single(value)
            }
        } else {
            result = translatePlain([text], from: from, to: to, via: provider)
            |> castError(Translate.Error.self)
            |> mapToSignal { values -> Signal<TextResult, Translate.Error> in
                guard let value = values.first ?? nil else { return .fail(.generic) }
                return .single((detect: from, result: value, entities: []))
            }
        }
        return result |> `catch` { error -> Signal<TextResult, Translate.Error> in
            guard providers.count > 1 else { return .fail(error) }
            return firstTranslation(Array(providers.dropFirst()), text: text, from: from, to: to, telegram: telegram)
        }
    }

    fileprivate static func translatePlain(
        _ texts: [String], from: String?, to: String, via backend: TranslationBackend
    ) -> Signal<[String?], NoError> {
        if backend.isExternal {
            return TranslationNetwork.translate(texts, to: to, via: backend)
        }
        #if canImport(Translation)
        if backend == .apple, #available(macOS 26.0, *) {
            return systemTranslation(texts, from: from, to: to)
        }
        #endif
        return .single(texts.map { _ in nil })
    }
}

private final class OrderedChatTranslationService: ExperimentalInternalTranslationService {
    private let providers: [TranslationBackend]

    init(providers: [TranslationBackend]) {
        self.providers = providers
    }

    func translate(texts: [AnyHashable: String], fromLang: String, toLang: String) -> Signal<[AnyHashable: String]?, NoError> {
        let items = texts.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { ($0.key, $0.value) }
        guard !items.isEmpty else { return .single([:]) }
        let values = items.map(\.1)
        return translate(values, from: fromLang, to: toLang, using: providers)
        |> map { results in
            let output = Dictionary(uniqueKeysWithValues: zip(items, results).compactMap { item, text in
                text.map { (item.0, $0) }
            })
            return output.isEmpty ? nil : output
        }
    }

    private func translate(_ texts: [String], from: String, to: String, using providers: [TranslationBackend]) -> Signal<[String?], NoError> {
        guard let first = providers.first else { return .single(texts.map { _ in nil }) }
        return TranslationProviders.translatePlain(texts, from: from, to: to, via: first)
        |> mapToSignal { current in
            let failed = current.indices.filter { current[$0] == nil }
            guard providers.count > 1, !failed.isEmpty else { return .single(current) }
            return self.translate(failed.map { texts[$0] }, from: from, to: to, using: Array(providers.dropFirst()))
            |> map { replacements in
                var result = current
                for (index, replacement) in zip(failed, replacements) {
                    result[index] = replacement
                }
                return result
            }
        }
    }
}

#if canImport(Translation)
@available(macOS 26.0, *)
private func systemTranslation(_ texts: [String], from: String?, to: String) -> Signal<[String?], NoError> {
    return Signal { subscriber in
        let task = Task {
            let configuredSource = from.flatMap { $0.isEmpty || $0 == "auto" ? nil : $0 }
            let items = texts.enumerated().compactMap { index, text -> (Int, String)? in
                guard let language = configuredSource ?? Translate.detectLanguage(for: text) else { return nil }
                return (index, language)
            }
            var translated: [String?] = texts.map { _ in nil }
            let groups = Dictionary(grouping: items, by: \.1)
            for (language, group) in groups {
                if Task.isCancelled { return }
                if language == to {
                    for (index, _) in group { translated[index] = texts[index] }
                    continue
                }
                let session = TranslationSession(
                    installedSource: Locale.Language(identifier: language),
                    target: Locale.Language(identifier: to)
                )
                let requests = group.map { item in
                    TranslationSession.Request(sourceText: texts[item.0], clientIdentifier: String(item.0))
                }
                guard let responses = try? await session.translations(from: requests) else { continue }
                for response in responses {
                    if let index = response.clientIdentifier.flatMap(Int.init), translated.indices.contains(index),
                       !response.targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        translated[index] = response.targetText
                    }
                }
            }
            if !Task.isCancelled {
                subscriber.putNext(translated)
                subscriber.putCompletion()
            }
        }
        return ActionDisposable { task.cancel() }
    }
}
#endif
