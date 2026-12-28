@_exported import ChatTranslation
import InAppSettings
import InputDataUI
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramTheme
import TelegramCore
import Translate

extension ChatLiveTranslateContext {
    public convenience init(peerId: PeerId, context: any AccountContextProtocol, visit: (from: String, to: String)? = nil, visibleHistory: Signal<[Message], NoError>? = nil) {
        self.init(peerId: peerId, environment: ChatTranslationEnvironment(
            engine: context.engine, accountManager: context.sharedContext.accountManager, language: appearanceSignal |> map(\.languageCode), currentLanguage: { appAppearance.languageCode },
            isAvailable: { (AppConfigTranslateState(rawValue: context.appConfiguration.getStringValue("translations_auto_enabled", orElse: "enabled")) ?? .disabled).canTranslate },
            summaryFailed: { LoomAppUI.toast($0 == .limitExceeded ? L.login.floodWait : L.unscoped.unknownError, for: context.window) },
            translateBatch: { ids, from, to, tone in
                let telegram: TranslationProviders.ChatRequest = { service in
                    context.engine.messages.translateMessages(messageIds: ids, fromLang: service == nil ? nil : from, toLang: to, enableLocalIfPossible: false, tone: tone, translationService: service)
                }
                guard TranslationProviders.hasOverride else { return telegram(nil) }
                return context.account.postbox.transaction { transaction in
                    ids.allSatisfy { id in
                        guard let message = transaction.getMessage(id) else { return false }
                        return TranslationProviders.canUseExternalProvider(message: message, cachedData: transaction.getPeerCachedData(peerId: id.peerId))
                    }
                }
                |> castError(TelegramCore.TranslationError.self)
                |> mapToSignal { TranslationProviders.translateChat(allowExternal: $0, telegram: telegram) }
            }), visit: visit, visibleHistory: visibleHistory)
    }
}
