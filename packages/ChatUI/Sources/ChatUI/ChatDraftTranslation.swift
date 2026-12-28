import Foundation
import ChatCore
import ChatModeTypes
import InputView
import Localization
import LoomCore
import OnDeviceSpeech
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramContext
import Translate

func chatTranslationLanguageOptions() -> [(code: String, title: String)] {
    Translate.codes.compactMap { language in
        language.code.first.map { (code: $0, title: _NSLocalizedString(language.localizationKey)) }
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
}

extension ChatInteraction {
    func addDraftTranslationMenu(facts: inout [String: Value], actions: inout [String: () -> Void]) {
        guard canTranslateCurrentDraft else { return }
        let last = UserDefaults.standard.string(forKey: draftTranslationTargetKey)
        facts["translationLanguages"] = .list(chatTranslationLanguageOptions().map { option in
            let key = "draftTranslation." + option.code
            actions[key] = { [weak self] in self?.translateDraft(to: option.code) }
            return .record(["id": .string(key), "title": .string(option.title), "last": .bool(last == option.code)])
        })
    }

    private var canTranslateCurrentDraft: Bool {
        guard TranslationProviderSettings.translateDraft, interactionContext.isCurrent,
              presentation.state == .normal, presentation.interfaceState.editState == nil,
              !presentation.effectiveInput.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              peerId.namespace != Namespaces.Peer.SecretChat else { return false }
        switch mode {
        case .history, .thread: return true
        default: return false
        }
    }

    private var draftTranslationTargetKey: String {
        "fork.translation.draftTarget.\(interactionContext.account.id.int64).\(peerId.toInt64())"
    }

    private func translateDraft(to language: String) {
        guard canTranslateCurrentDraft else { return }
        let location = chatLocation
        let original = presentation.effectiveInput
        let context = interactionContext
        UserDefaults.standard.set(language, forKey: draftTranslationTargetKey)
        let externalAllowed = presentation.peer.map {
            TranslationProviders.canUseExternalProvider(peer: $0, cachedData: presentation.cachedData)
        } ?? false
        let request = TranslationProviders.translate(
            text: original.inputText, from: Translate.detectLanguage(for: original.inputText), to: language, allowExternal: externalAllowed
        ) {
            context.engine.messages.translate(text: original.inputText, toLang: language, entities: original.messageTextEntities())
            |> mapError { _ in Translate.Error.generic }
            |> map { (detect: nil, result: $0?.0 ?? "", entities: $0?.1 ?? []) }
        }
        let matches: (ChatTextInputState, ChatTextInputState) -> Bool = {
            $0.inputText == $1.inputText && $0.attributes == $1.attributes
        }
        _ = (request |> deliverOnMainQueue).startStandalone(next: { [weak self] value in
            guard let self, chatLocation == location, canTranslateCurrentDraft, matches(presentation.effectiveInput, original) else { return }
            guard !value.result.isEmpty else {
                showToaster(L.chat.draftTranslationFailed)
                return
            }
            let length = (value.result as NSString).length
            let media = original.inlineMedia
            var attributes = chatTextAttributes(from: TextEntitiesMessageAttribute(entities: value.entities)).map { attribute -> ChatTextInputAttribute in
                guard case let .animated(range, key, id, _, collection) = attribute else { return attribute }
                return .animated(range, key, id, media[MediaId(namespace: Namespaces.Media.CloudFile, id: id)] as? TelegramMediaFile, collection)
            }
            if original.hasExcludedAnalytics {
                attributes.append(.analyticsExcluded(0 ..< length))
            }
            let translated = ChatTextInputState(inputText: value.result, selectionRange: length ..< length, attributes: attributes)
            replaceDraftForTranslation?(translated)
            update { $0.withUpdatedEffectiveInputState(translated) }
            showToaster(L.chat.draftTranslationDone)
        }, error: { [weak self] _ in
            guard let self, chatLocation == location, canTranslateCurrentDraft, matches(presentation.effectiveInput, original) else { return }
            showToaster(L.chat.draftTranslationFailed)
        })
    }
}
