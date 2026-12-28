import InputDataUI
import Foundation
import LoomCore
import LoomTelegram
import LoomUI
import SwiftSignalKit
import Translate

final class TranslationSettingsLoomLibrary: LoomBoundLibrary {
    private let libraries: LoomLibraries
    init?(_ arguments: LoomScreenArguments) {
        libraries = Self.make()
    }
    func bind(_ screen: inout LoomScreenConfiguration) { screen.libraries = screen.libraries?.merged(with: libraries) ?? libraries }

    private static func state() -> Value {
        return .record([
            "provider": .string(TranslationProviderSettings.preferred.rawValue),
            "fallback": .bool(TranslationProviderSettings.fallback),
            "translateDraft": .bool(TranslationProviderSettings.translateDraft),
            "quickTranslate": .bool(TranslationProviderSettings.quickTranslate),
            "appleAvailable": .bool(TranslationBackend.apple.isAvailable),
            "deeplConfigured": .bool(TranslationProviderCredentials.isConfigured(.deepl)),
            "yandexConfigured": .bool(TranslationProviderCredentials.isConfigured(.yandex)),
        ])
    }

    static func make() -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.library("translationSettings")])
        let value = ValuePromise(state(), ignoreRepeated: true)
        libraries.implementSource("translationSettings.state") { _, _, update in
            let subscription = value.get().start(next: update)
            return { subscription.dispose() }
        }
        libraries.implementAction("translationSettings.select") { args, _ in
            guard let id = args.first?.text, let provider = TranslationBackend(rawValue: id), provider.isAvailable else { return }
            TranslationProviderSettings.preferred = provider
            value.set(state())
        }
        libraries.implementAction("translationSettings.toggle") { args, _ in
            switch args.first?.text {
            case "fallback":
                TranslationProviderSettings.fallback.toggle()
            case "translateDraft":
                TranslationProviderSettings.translateDraft.toggle()
            case "quickTranslate":
                TranslationProviderSettings.quickTranslate.toggle()
            default:
                return
            }
            value.set(state())
        }
        libraries.implementAction("translationSettings.credential") { args, call in
            guard args.count == 3, let view = call.origin as? LoomView else { return }
            let id = args[0].text
            let event = args[2].text
            guard let provider = TranslationBackend(rawValue: id), provider.needsCredential, !event.isEmpty else { return }
            let field = view.secretField("translation." + id)
            let operation = args[1].text
            guard operation == "save" || operation == "remove" else { return }
            let key = operation == "remove" ? "" : field.text
            if operation == "save" && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                call.send(event, [.string("invalid")])
                return
            }
            let result: String
            do {
                try TranslationProviderCredentials.save(key, for: provider)
                field.clear()
                value.set(state())
                result = "saved"
            } catch TranslationProviderCredentials.Failure.invalidKey {
                result = "invalid"
            } catch {
                result = "failed"
            }
            call.send(event, [.string(result)])
        }
        return libraries
    }
}
