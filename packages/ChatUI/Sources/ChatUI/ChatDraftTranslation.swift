import Cocoa
import InputView
import LocalAnimations
import Localization
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramTheme
import TGUIKit
import Translate

extension ChatInteraction {
    func draftTranslationMenuItems() -> [ContextMenuItem] {
        guard canTranslateCurrentDraft else { return [] }
        let targetKey = draftTranslationTargetKey
        let last = UserDefaults.standard.string(forKey: targetKey).flatMap { Translate.find($0) }
        var items: [ContextMenuItem] = []
        if let last, let code = last.code.first {
            let name = _NSLocalizedString(last.localizationKey)
            items.append(ContextMenuItem(L.chat.draftTranslationTo(name), handler: { [weak self] in
                self?.translateDraft(to: code)
            }, itemImage: MenuAnimation.menu_translate.value))
        }
        let picker = ContextMenuItem(L.chat.draftTranslationChooseLanguage, itemImage: MenuAnimation.menu_translate.value)
        let languages = ContextMenu()
        for language in Translate.codes.sorted(by: {
            _NSLocalizedString($0.localizationKey).localizedStandardCompare(_NSLocalizedString($1.localizationKey)) == .orderedAscending
        }) {
            guard let code = language.code.first else { continue }
            languages.addItem(ContextMenuItem(_NSLocalizedString(language.localizationKey), handler: { [weak self] in
                self?.translateDraft(to: code)
            }))
        }
        picker.submenu = languages
        items.append(picker)
        return items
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
        let original = presentation.effectiveInput
        let context = interactionContext
        let undo = (context.window.firstResponder as? NSTextView)?.undoManager ?? context.window.undoManager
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
            guard let self, canTranslateCurrentDraft, matches(presentation.effectiveInput, original) else { return }
            let length = (value.result as NSString).length
            var attributes = chatTextAttributes(from: TextEntitiesMessageAttribute(entities: value.entities), associatedMedia: original.inlineMedia)
            if original.hasExcludedAnalytics {
                attributes.append(.analyticsExcluded(0 ..< length))
            }
            let translated = ChatTextInputState(inputText: value.result, selectionRange: length ..< length, attributes: attributes)
            update { $0.withUpdatedEffectiveInputState(translated) }
            undo?.registerUndo(withTarget: self) { interaction in
                guard matches(interaction.presentation.effectiveInput, translated) else { return }
                interaction.update { $0.withUpdatedEffectiveInputState(original) }
            }
            showToaster(NSAttributedString(string: L.chat.draftTranslationDone))
        }, error: { [weak self] _ in
            guard let self, canTranslateCurrentDraft, matches(presentation.effectiveInput, original) else { return }
            showToaster(NSAttributedString(string: L.chat.draftTranslationFailed))
        })
    }
}
