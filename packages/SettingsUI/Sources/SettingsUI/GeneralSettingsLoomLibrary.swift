import Cocoa
import AVFoundation
import AppAnalytics
import InAppSettings
import InputDataUI
import LocalAgent
import LoomCore
import LoomTelegram
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TGUIKit

enum GeneralSettingsLoomLibrary {
    static let spellingKeys = [
        "spellWhileTyping": "ContinuousSpellCheckingEnabled" + "TGGrowingTextView",
        "spellGrammar": "GrammarCheckingEnabled" + "TGGrowingTextView",
        "spellAuto": "AutomaticSpellingCorrectionEnabled" + "TGGrowingTextView",
    ]

    static func forceTouchId(_ action: ForceTouchAction) -> String {
        switch action {
        case .reply: return "reply"
        case .edit: return "edit"
        case .forward: return "forward"
        case .react: return "react"
        case .previewMedia: return "previewMedia"
        }
    }

    static func smartStickerRecord(_ smartStatus: SmartStickerIndexStatus) -> Value {
        let smartState: String
        var smartDone = 0
        var smartTotal = 0
        switch smartStatus {
        case .off: smartState = "off"
        case .loading: smartState = "loading"
        case .unavailable: smartState = "unavailable"
        case .background: smartState = "background"
        case .thermal: smartState = "thermal"
        case .lowPower: smartState = "lowPower"
        case .externalPower: smartState = "externalPower"
        case .quota: smartState = "quota"
        case .cacheBusy: smartState = "cacheBusy"
        case .tooManyStickers: smartState = "tooManyStickers"
        case .incompatibleModel: smartState = "incompatibleModel"
        case .languageMismatch: smartState = "languageMismatch"
        case .unreadableCache: smartState = "unreadableCache"
        case .persistence: smartState = "persistence"
        case .accountBusy: smartState = "accountBusy"
        case let .indexing(done, total): smartState = "indexing"; smartDone = done; smartTotal = total
        case let .failed(skipped): smartState = "failed"; smartDone = skipped
        case .ready: smartState = "ready"
        }
        return .record([
            "enabled": .bool(FastSettings.smartStickerSearch),
            "status": .string(smartState),
            "done": .int(smartDone),
            "total": .int(smartTotal),
        ])
    }

    static func record(base: BaseApplicationSettings, additional: AdditionalSettings, showAssistant: Bool) -> Value {
        var fields: [String: Value] = [
            "ready": .bool(true),
            "liteMode": .bool(base.liteMode.enabled),
            "emojiReplacements": .bool(FastSettings.isPossibleReplaceEmojies),
            "predictEmoji": .bool(base.predictEmoji),
            "bigEmoji": .bool(base.bigEmoji),
            "showAssistant": .bool(showAssistant),
            "contactsTab": .bool(base.showContactsTab),
            "callsTab": .bool(base.showCallsTab),
            "statusBar": .bool(base.statusBar),
            "previewChats": .bool(additional.previewChats),
            "rtf": .bool(FastSettings.enableRTF),
            "largePhotos": .bool(FastSettings.sendLargePhotos),
            "outgoingPhotoQuality": .string(String(FastSettings.outgoingPhotoQuality)),
            "forceTouch": .string(forceTouchId(FastSettings.forceTouchAction)),
            "sending": .string(FastSettings.sendingType == .cmdEnter ? "cmdEnter" : "enter"),
            "profileId": .bool(FastSettings.canViewPeerId),
            "showOriginalForwardDate": .bool(FastSettings.showOriginalForwardDate),
            "previewRecordingBeforeSend": .bool(FastSettings.previewRecordingBeforeSend),
            "saveStickerToPhotos": .bool(FastSettings.saveStickerToPhotos),
            "hideAIButton": .bool(FastSettings.hideAIButton),
            "hideViaBot": .bool(ForkChatDiagnosticPreference.hideViaBot.isEnabled),
            "hidePaidReactions": .bool(ForkChatDiagnosticPreference.hidePaidReactions.isEnabled),
            "showChannelForwardCount": .bool(ForkChatDiagnosticPreference.showChannelForwardCount.isEnabled),
            "hideEmptyReplyDrafts": .bool(ForkChatDiagnosticPreference.hideEmptyReplyDrafts.isEnabled),
            "hideFolderUnreadCount": .bool(ForkChatDiagnosticPreference.hideFolderUnreadCount.isEnabled),
            "compactFolderNames": .bool(ForkChatDiagnosticPreference.compactFolderNames.isEnabled),
            "hideAllChats": .bool(ForkChatDiagnosticPreference.hideAllChats.isEnabled),
            "rememberLastFolder": .bool(ForkChatDiagnosticPreference.rememberLastFolder.isEnabled),
            "hideShareButton": .bool(ForkChatDiagnosticPreference.hideShareButton.isEnabled),
            "hideGiftButton": .bool(ForkChatDiagnosticPreference.hideGiftButton.isEnabled),
            "hideChannelBottomButton": .bool(ForkChatDiagnosticPreference.hideChannelBottomButton.isEnabled),
            "hideRichTextEditor": .bool(ForkChatDiagnosticPreference.hideRichTextEditor.isEnabled),
            "hideGreetingSticker": .bool(ForkChatDiagnosticPreference.hideGreetingSticker.isEnabled),
            "mentionAvatars": .bool(ForkChatDiagnosticPreference.mentionAvatars.isEnabled),
            "avatarLongPressMention": .bool(ForkChatDiagnosticPreference.avatarLongPressMention.isEnabled),
            "hidePremiumStatuses": .bool(ForkChatDiagnosticPreference.hidePremiumStatuses.isEnabled),
            "hideVerification": .bool(ForkChatDiagnosticPreference.hideVerification.isEnabled),
            "hidePrivateChatActivities": .bool(ForkChatDiagnosticPreference.hidePrivateChatActivities.isEnabled),
            "quoteRepliesToDeleted": .bool(ForkChatDiagnosticPreference.quoteRepliesToDeleted.isEnabled),
            "pollResultsBeforeVoting": .bool(ForkChatDiagnosticPreference.pollResultsBeforeVoting.isEnabled),
            "appleVoiceTranscription": .bool(ForkChatDiagnosticPreference.appleVoiceTranscription.isEnabled),
            "disableProfileMusicAutoplay": .bool(ForkChatDiagnosticPreference.disableProfileMusicAutoplay.isEnabled),
            "stickerSizePercent": .string(String(StickerSizePreference.current)),
            "onlyAddedStickers": .bool(ForkChatDiagnosticPreference.onlyAddedStickers.isEnabled),
            "hideStickerStatus": .bool(ForkChatDiagnosticPreference.hideStickerStatus.isEnabled),
            "hideStickerChecks": .bool(ForkChatDiagnosticPreference.hideStickerChecks.isEnabled),
            "autoRevealSpoilers": .bool(ForkChatDiagnosticPreference.autoRevealSpoilers.isEnabled),
            "hideBlockedMessages": .bool(ForkChatDiagnosticPreference.hideBlockedMessages.isEnabled),
            "hidePhoneNumberInChatTitle": .bool(ForkChatDiagnosticPreference.hidePhoneNumberInChatTitle.isEnabled),
            "keepBannedChats": .bool(ForkChatDiagnosticPreference.keepBannedChats.isEnabled),
            "hashtagsPreferCurrentChat": .bool(ForkChatDiagnosticPreference.hashtagsPreferCurrentChat.isEnabled),
            "hidePinnedNotifications": .bool(ForkChatDiagnosticPreference.hidePinnedNotifications.isEnabled),
            "confirmBeforeCall": .bool(ForkChatDiagnosticPreference.confirmBeforeCall.isEnabled),
            "removePings": .bool(ForkChatDiagnosticPreference.removePings.isEnabled),
            "showMessagesFromMember": .bool(ForkChatDiagnosticPreference.showMessagesFromMember.isEnabled),
            "confirmChatPreviewEntry": .bool(ForkChatDiagnosticPreference.confirmChatPreviewEntry.isEnabled),
            "exactLastSeen": .bool(ForkChatDiagnosticPreference.exactLastSeen.isEnabled),
            "relativeLastSeen": .bool(ForkChatDiagnosticPreference.relativeLastSeen.isEnabled),
            "showsOfflineDot": .bool(ForkChatDiagnosticPreference.showsOfflineDot.isEnabled),
            "defaultSendFormatting": .string(String(DefaultSendFormatting.current.rawValue)),
            "blockQRDeviceLogin": .bool(FastSettings.blockQRDeviceLogin),
            "guardRecentLoginCodes": .bool(FastSettings.guardRecentLoginCodes),
            "blockPhoneSharing": .bool(FastSettings.blockPhoneSharing),
            "warnMiniApps": .bool(FastSettings.warnMiniApps),
            "flagFakeSupport": .bool(FastSettings.flagFakeSupport),
            "confirmExternalLinks": .bool(FastSettings.confirmExternalLinks),
            "confirmTelegramLinks": .bool(FastSettings.confirmTelegramLinks),
            "confirmShareLinks": .bool(FastSettings.confirmShareLinks),
            "showMutualContact": .bool(FastSettings.showMutualContact),
            "showChatCreationDate": .bool(FastSettings.showChatCreationDate),
            "showProfilePhotoDatacenter": .bool(FastSettings.showProfilePhotoDatacenter),
            "botAPIProfileIDs": .bool(FastSettings.useBotAPIProfileIDs),
            "showSessionAPIIDs": .bool(FastSettings.showSessionAPIIDs),
            "stripTrackingParameters": .bool(FastSettings.stripTrackingParameters),
            "showDeletedMessages": .bool(FastSettings.showDeletedMessages),
            "saveMessageEditHistory": .bool(FastSettings.saveMessageEditHistory),
            "saveEditHistoryForBots": .bool(FastSettings.saveEditHistoryForBots),
            "messageBookmarks": .bool(FastSettings.messageBookmarks),
            "recentChatsMenu": .bool(FastSettings.recentChatsMenu),
            "chooseFolderAfterJoin": .bool(FastSettings.chooseFolderAfterJoin),
            "pinBeyondLimit": .bool(FastSettings.pinBeyondLimit),
            "jumpToStartInChatMenu": .bool(FastSettings.jumpToStartInChatMenu),
            "plugins": .bool(SettingsPluginHooks.showsInSettings),
        ]
        for option in ForkMediaPreference.allCases where ![.roundVideoFocusOnTap, .roundVideoRemembersCamera, .roundVideoStartsWithRear, .staticRoundVideoZoom, .roundVideoAlwaysResetZoom].contains(option) {
            fields[option.rawValue] = .bool(option.isEnabled)
        }
        for option in ForkAudioPreference.allCases {
            fields[option.rawValue] = .bool(option.isEnabled)
        }
        for option in ForkChatDiagnosticPreference.allCases where option != .hideBotAutomation && option != .hideBirthdayNotifications && option != .channelBottomDiscuss && option != .expireTtlButton {
            fields[option.rawValue] = .bool(option.isEnabled)
        }
        for (field, key) in spellingKeys {
            fields[field] = .bool(UserDefaults.standard.bool(forKey: key))
        }
        return .record(fields)
    }

    static func make(context: any AccountContextProtocol) -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.generalSettings])
        let accountManager = context.sharedContext.accountManager
        let revision = ValuePromise<Int>(0, ignoreRepeated: true)
        var revisionValue = 0
        let refresh = {
            revisionValue += 1
            revision.set(revisionValue)
        }
        let updateBase: (@escaping (BaseApplicationSettings) -> BaseApplicationSettings) -> Void = { f in
            _ = updateBaseAppSettingsInteractively(accountManager: accountManager, f).start()
        }

        libraries.implementSource("generalSettings.state") { _, _, update in
            let base: Signal<BaseApplicationSettings, NoError> = .single(context.sharedContext.baseSettings) |> then(baseAppSettings(accountManager: accountManager))
            let signal = combineLatest(base, additionalSettings(accountManager: accountManager), AIAssistantService.shared.assistantTabVisibility, revision.get())
            let disposable = (signal |> deliverOnMainQueue).start(next: { base, additional, showAssistant, _ in
                update(record(base: base, additional: additional, showAssistant: showAssistant))
            })
            return { disposable.dispose() }
        }
        libraries.implementSource("generalSettings.roundVideoCamera") { _, _, update in
            let publish = {
                let devices = AVCaptureDevice.devices(for: .video).filter { $0.isConnected && !$0.isSuspended }
                let canFocus: Bool
                if #available(macOS 10.15, *) {
                    canFocus = devices.contains { $0.isFocusPointOfInterestSupported && ($0.isFocusModeSupported(.autoFocus) || $0.isFocusModeSupported(.continuousAutoFocus)) }
                } else {
                    canFocus = false
                }
                update(.record([
                    "focus": .bool(ForkMediaPreference.roundVideoFocusOnTap.isEnabled),
                    "remember": .bool(ForkMediaPreference.roundVideoRemembersCamera.isEnabled),
                    "rear": .bool(ForkMediaPreference.roundVideoStartsWithRear.isEnabled),
                    "keepZoom": .bool(ForkMediaPreference.staticRoundVideoZoom.isEnabled),
                    "resetZoom": .bool(ForkMediaPreference.roundVideoAlwaysResetZoom.isEnabled),
                    "canFocus": .bool(canFocus),
                    "canSelect": .bool(devices.count > 1),
                    "canRear": .bool(devices.contains { $0.position == .back }),
                    "hasCamera": .bool(!devices.isEmpty)
                ]))
            }
            let disposable = revision.get().start(next: { _ in publish() })
            let center = NotificationCenter.default
            let connected = center.addObserver(forName: .AVCaptureDeviceWasConnected, object: nil, queue: .main) { _ in publish() }
            let disconnected = center.addObserver(forName: .AVCaptureDeviceWasDisconnected, object: nil, queue: .main) { _ in publish() }
            return { disposable.dispose(); center.removeObserver(connected); center.removeObserver(disconnected) }
        }
        libraries.implementSource("generalSettings.smartStickerState") { _, _, update in
            let publish = { update(smartStickerRecord(SmartStickerIndexStatuses.status(account: context.account.id.int64))) }
            let center = NotificationCenter.default
            let status = center.addObserver(forName: SmartStickerIndexStatuses.didChange, object: nil, queue: .main) { _ in publish() }
            let preference = center.addObserver(forName: FastSettings.smartStickerSearchDidChange, object: nil, queue: .main) { _ in publish() }
            publish()
            return {
                center.removeObserver(status)
                center.removeObserver(preference)
            }
        }
        libraries.implementSource("generalSettings.deletedMessageMark") { _, _, update in
            let disposable = (MessageMarkerPreferences.changed |> deliverOnMainQueue).start(next: { update(.string($0.deleted)) })
            return { disposable.dispose() }
        }
        libraries.implementSource("generalSettings.hideBirthdayNotifications") { _, _, update in
            let disposable = (ForkChatDiagnosticPreference.changed |> map { $0.contains(.hideBirthdayNotifications) } |> distinctUntilChanged |> deliverOnMainQueue).start(next: { update(.bool($0)) })
            return { disposable.dispose() }
        }
        libraries.implementSource("generalSettings.expireTtlButton") { _, _, update in
            let disposable = (ForkChatDiagnosticPreference.changed |> map { $0.contains(.expireTtlButton) } |> distinctUntilChanged |> deliverOnMainQueue).start(next: { update(.bool($0)) })
            return { disposable.dispose() }
        }
        libraries.implementSource("generalSettings.channelBottomDiscuss") { _, _, update in
            let disposable = (ForkChatDiagnosticPreference.changed |> map { $0.contains(.channelBottomDiscuss) } |> distinctUntilChanged |> deliverOnMainQueue).start(next: { update(.bool($0)) })
            return { disposable.dispose() }
        }
        let glassLevels = [0, 10, 20, 25, 40, 50, 55, 60, 75, 80, 95, 100]
        libraries.implementSource("generalSettings.glassBubbles") { _, _, update in
            let disposable = (GlassBubblePreferences.changed |> deliverOnMainQueue).start(next: { style in
                func index(_ value: Int) -> Int {
                    glassLevels.indices.min(by: { abs(glassLevels[$0] - value) < abs(glassLevels[$1] - value) }) ?? 0
                }
                update(.record(LoomRecord([
                    "enabled": .bool(style.enabled), "available": .bool(System.liquidGlassAvailable),
                    "tint": .int(style.tint), "top": .int(style.rimTop), "sides": .int(style.rimSides), "bottom": .int(style.rimBottom),
                    "tintIndex": .int(index(style.tint)), "topIndex": .int(index(style.rimTop)),
                    "sidesIndex": .int(index(style.rimSides)), "bottomIndex": .int(index(style.rimBottom))
                ])))
            })
            return { disposable.dispose() }
        }
        libraries.implementAction("generalSettings.toggleGlassBubbles") { _, _ in
            let old = GlassBubblePreferences.current
            GlassBubblePreferences.update(GlassBubbleStyle(enabled: !old.enabled, tint: old.tint, rimTop: old.rimTop, rimSides: old.rimSides, rimBottom: old.rimBottom))
        }
        libraries.implementAction("generalSettings.setGlassBubbleLevel") { args, _ in
            guard args.count == 2, let index = args[1].asInt, glassLevels.indices.contains(index) else { return }
            let field = args[0].text
            let old = GlassBubblePreferences.current
            let level = glassLevels[index]
            switch field {
            case "tint": GlassBubblePreferences.update(GlassBubbleStyle(enabled: old.enabled, tint: level, rimTop: old.rimTop, rimSides: old.rimSides, rimBottom: old.rimBottom))
            case "top": GlassBubblePreferences.update(GlassBubbleStyle(enabled: old.enabled, tint: old.tint, rimTop: level, rimSides: old.rimSides, rimBottom: old.rimBottom))
            case "sides": GlassBubblePreferences.update(GlassBubbleStyle(enabled: old.enabled, tint: old.tint, rimTop: old.rimTop, rimSides: level, rimBottom: old.rimBottom))
            case "bottom": GlassBubblePreferences.update(GlassBubbleStyle(enabled: old.enabled, tint: old.tint, rimTop: old.rimTop, rimSides: old.rimSides, rimBottom: level))
            default: break
            }
        }
        libraries.implementSource("generalSettings.peerColorSaturation") { _, _, update in
            let disposable = (PeerColorSaturation.changed |> deliverOnMainQueue).start(next: { update(.string(String($0))) })
            return { disposable.dispose() }
        }
        libraries.implementAction("generalSettings.setPeerColorSaturation") { args, _ in
            guard let text = args.first?.text, let percent = Int(text), [0, 25, 50, 75, 100].contains(percent) else { return }
            PeerColorSaturation.update(percent)
        }
        libraries.implementSource("generalSettings.hideBotAutomation") { _, _, update in
            let disposable = (ForkChatDiagnosticPreference.changed |> map { $0.contains(.hideBotAutomation) } |> distinctUntilChanged |> deliverOnMainQueue).start(next: { update(.bool($0)) })
            return { disposable.dispose() }
        }
        libraries.implementSource("generalSettings.editedMessageMark") { _, _, update in
            let disposable = (MessageMarkerPreferences.changed |> deliverOnMainQueue).start(next: { update(.string($0.edited)) })
            return { disposable.dispose() }
        }
        libraries.implementAction("generalSettings.setMessageMark") { args, _ in
            guard args.count == 2 else { return }
            let kind = args[0].text
            let text = args[1].text
            switch kind {
            case "deleted": MessageMarkerPreferences.update(deleted: String(text.prefix(8)))
            case "edited": MessageMarkerPreferences.update(edited: String(text.prefix(8)))
            default: return
            }
        }
        libraries.implementAction("generalSettings.toggle") { args, _ in
            let field = args.first?.text ?? ""
            if let key = spellingKeys[field] {
                UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
                refresh()
                return
            }
            switch field {
            case "emojiReplacements":
                FastSettings.toggleAutomaticReplaceEmojies(!FastSettings.isPossibleReplaceEmojies)
            case "predictEmoji":
                updateBase { $0.withUpdatedPredictEmoji(!$0.predictEmoji) }
            case "bigEmoji":
                updateBase { $0.withUpdatedBigEmoji(!$0.bigEmoji) }
            case "contactsTab":
                updateBase { $0.withUpdatedShowContactsTab(!$0.showContactsTab) }
            case "callsTab":
                updateBase { $0.withUpdatedShowCallsTab(!$0.showCallsTab) }
            case "statusBar":
                updateBase { $0.withUpdatedStatusBar(!$0.statusBar) }
            case "previewChats":
                _ = updateAdditionalSettingsInteractively(accountManager: accountManager, { $0.withUpdatedPreviewChats(!$0.previewChats) }).startStandalone()
            case "rtf":
                FastSettings.enableRTF = !FastSettings.enableRTF
            case "largePhotos":
                FastSettings.sendLargePhotos(!FastSettings.sendLargePhotos)
            case "profileId":
                FastSettings.canViewPeerId = !FastSettings.canViewPeerId
            case "showOriginalForwardDate":
                FastSettings.showOriginalForwardDate = !FastSettings.showOriginalForwardDate
            case "previewRecordingBeforeSend":
                FastSettings.previewRecordingBeforeSend = !FastSettings.previewRecordingBeforeSend
            case "saveStickerToPhotos":
                FastSettings.saveStickerToPhotos = !FastSettings.saveStickerToPhotos
            case "hideAIButton":
                FastSettings.hideAIButton = !FastSettings.hideAIButton
            case "blockQRDeviceLogin":
                FastSettings.blockQRDeviceLogin = !FastSettings.blockQRDeviceLogin
            case "guardRecentLoginCodes":
                FastSettings.guardRecentLoginCodes = !FastSettings.guardRecentLoginCodes
            case "blockPhoneSharing":
                FastSettings.blockPhoneSharing = !FastSettings.blockPhoneSharing
            case "warnMiniApps":
                FastSettings.warnMiniApps = !FastSettings.warnMiniApps
            case "flagFakeSupport":
                FastSettings.flagFakeSupport = !FastSettings.flagFakeSupport
            case "confirmExternalLinks":
                FastSettings.confirmExternalLinks = !FastSettings.confirmExternalLinks
            case "confirmTelegramLinks":
                FastSettings.confirmTelegramLinks = !FastSettings.confirmTelegramLinks
            case "confirmShareLinks":
                FastSettings.confirmShareLinks = !FastSettings.confirmShareLinks
            case "showMutualContact":
                FastSettings.showMutualContact = !FastSettings.showMutualContact
            case "showChatCreationDate":
                FastSettings.showChatCreationDate = !FastSettings.showChatCreationDate
            case "showProfilePhotoDatacenter":
                FastSettings.showProfilePhotoDatacenter = !FastSettings.showProfilePhotoDatacenter
            case "botAPIProfileIDs":
                FastSettings.useBotAPIProfileIDs = !FastSettings.useBotAPIProfileIDs
            case "showSessionAPIIDs":
                FastSettings.showSessionAPIIDs = !FastSettings.showSessionAPIIDs
            case "stripTrackingParameters":
                FastSettings.stripTrackingParameters = !FastSettings.stripTrackingParameters
            case "jumpToStartInChatMenu":
                FastSettings.jumpToStartInChatMenu = !FastSettings.jumpToStartInChatMenu
            case "showDeletedMessages":
                FastSettings.showDeletedMessages = !FastSettings.showDeletedMessages
            case "saveMessageEditHistory":
                FastSettings.saveMessageEditHistory = !FastSettings.saveMessageEditHistory
            case "saveEditHistoryForBots":
                FastSettings.saveEditHistoryForBots = !FastSettings.saveEditHistoryForBots
            case "messageBookmarks":
                FastSettings.messageBookmarks = !FastSettings.messageBookmarks
            case "smartStickerSearch":
                FastSettings.smartStickerSearch = !FastSettings.smartStickerSearch
            case "recentChatsMenu":
                FastSettings.recentChatsMenu = !FastSettings.recentChatsMenu
            case "chooseFolderAfterJoin":
                FastSettings.chooseFolderAfterJoin = !FastSettings.chooseFolderAfterJoin
            case "pinBeyondLimit":
                FastSettings.pinBeyondLimit = !FastSettings.pinBeyondLimit
            default:
                if let option = ForkMediaPreference(rawValue: field) {
                    option.isEnabled.toggle()
                } else if let option = ForkAudioPreference(rawValue: field) {
                    option.isEnabled.toggle()
                } else if let option = ForkChatDiagnosticPreference(rawValue: field) {
                    option.isEnabled.toggle()
                } else {
                    return
                }
            }
            refresh()
        }
        libraries.implementAction("generalSettings.setForceTouch") { args, _ in
            let action: ForceTouchAction
            switch args.first?.text {
            case "reply": action = .reply
            case "edit": action = .edit
            case "forward": action = .forward
            case "react": action = .react
            case "previewMedia": action = .previewMedia
            default: return
            }
            FastSettings.toggleForceTouchAction(action)
            refresh()
        }
        libraries.implementAction("generalSettings.setOutgoingPhotoQuality") { args, _ in
            guard let text = args.first?.text, let value = Int(text), (0...2).contains(value) else { return }
            FastSettings.outgoingPhotoQuality = value
            refresh()
        }
        libraries.implementAction("generalSettings.setStickerSize") { args, _ in
            guard let text = args.first?.text, let percent = Int(text), [50, 75, 100, 125, 150].contains(percent) else { return }
            StickerSizePreference.update(percent)
            refresh()
        }
        libraries.implementAction("generalSettings.setDefaultSendFormatting") { args, _ in
            guard let value = args.first?.text, let rawValue = Int(value),
                  let formatting = DefaultSendFormatting(rawValue: rawValue) else { return }
            DefaultSendFormatting.current = formatting
            refresh()
        }
        libraries.implementAction("generalSettings.setSending") { args, _ in
            let input: SendingType = args.first?.text == "cmdEnter" ? .cmdEnter : .enter
            if FastSettings.sendingType != input {
                Analytics.shared.send(AnalyticsEvents.settingsChange(.chatSendWith(input == .cmdEnter ? .cmdEnter : .enter)))
            }
            FastSettings.changeSendingType(input)
            refresh()
        }
        libraries.implementAction("generalSettings.open") { args, _ in
            let controller: ViewController?
            switch args.first?.text {
            case "liteMode": controller = LoomScreens.controller("settings.litemode", context: context)
            case "shortcuts": controller = ShortcutListController(context: context)
            case "calls": controller = LoomScreens.controller("calls.settings", context: context)
            case "forkUpdates":
                LoomScreens.open("settings.forkupdates", context: context, presentation: .modal)
                return
            case "relayArchive":
                LoomScreens.open("settings.relayarchive", context: context, presentation: .modal)
                return
            case "deletedCatalog":
                LoomScreens.open("chat.deleted_catalog", context: context, presentation: .modal)
                return
            case "translation":
                LoomScreens.open("settings.translation", context: context, presentation: .modal)
                return
            case "ghostMode":
                LoomScreens.open("settings.ghostmode", context: context, presentation: .modal)
                return
            case "messageFilters":
                LoomScreens.open("settings.messagefilters", context: context, presentation: .modal)
                return
            case "messageMenu":
                LoomScreens.open("settings.messagemenu", context: context, presentation: .modal)
                return
            case "backup":
                LoomScreens.open("settings.backup", context: context, presentation: .modal)
                return
            case "plugins":
                SettingsPluginHooks.open?(context)
                return
            default: controller = nil
            }
            if let controller {
                context.bindings.rootNavigation().push(controller)
            }
        }
        return libraries
    }
}
