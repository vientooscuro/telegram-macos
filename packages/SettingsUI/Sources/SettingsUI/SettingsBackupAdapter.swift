import DocumentXPC
import Foundation
import InAppSettings
import VideoPreload
import TelegramCore
import TelegramMediaUtils
import Translate

enum SettingsBackupAdapter {
    typealias Field = DocumentSettingsBackupField
    typealias Value = DocumentSettingsBackupValue
    typealias Values = [Field: Value]

    struct Plan {
        let previous: Values
        let changes: Values
        let unsupported: [String]
        let invalid: [String]
        let unlistedCount: Int
        let showsTranslationDisclosure: Bool
    }

    private struct Flag {
        let field: Field
        let read: () -> Bool
        let write: (Bool) -> Void
    }

    private static let flags: [Flag] = [
        Flag(field: .chooseFolderAfterJoin, read: { FastSettings.chooseFolderAfterJoin }, write: { FastSettings.chooseFolderAfterJoin = $0 }),
        Flag(field: .confirmVoiceSend, read: { FastSettings.previewRecordingBeforeSend }, write: { FastSettings.previewRecordingBeforeSend = $0 }),
        Flag(field: .jumpToStartInChatMenu, read: { FastSettings.jumpToStartInChatMenu }, write: { FastSettings.jumpToStartInChatMenu = $0 }),
        Flag(field: .messageBookmarks, read: { FastSettings.messageBookmarks }, write: { FastSettings.messageBookmarks = $0 }),
        Flag(field: .smartStickerSearch, read: { FastSettings.smartStickerSearch }, write: { FastSettings.smartStickerSearch = $0 }),
        Flag(field: .instantPasscodeLock, read: { FastSettings.instantPasscodeLock }, write: { FastSettings.instantPasscodeLock = $0 }),
        Flag(field: .pinBeyondLimit, read: { FastSettings.pinBeyondLimit }, write: { FastSettings.pinBeyondLimit = $0 }),
        Flag(field: .recentChatsMenu, read: { FastSettings.recentChatsMenu }, write: { FastSettings.recentChatsMenu = $0 }),
        Flag(field: .showChatCreationDate, read: { FastSettings.showChatCreationDate }, write: { FastSettings.showChatCreationDate = $0 }),
        Flag(field: .showMutualContact, read: { FastSettings.showMutualContact }, write: { FastSettings.showMutualContact = $0 }),
        Flag(field: .showOriginalForwardDate, read: { FastSettings.showOriginalForwardDate }, write: { FastSettings.showOriginalForwardDate = $0 }),
        Flag(field: .stripTrackingParameters, read: { FastSettings.stripTrackingParameters }, write: { FastSettings.stripTrackingParameters = $0 }),
        Flag(field: .showProfileId, read: { FastSettings.canViewPeerId }, write: { FastSettings.canViewPeerId = $0 }),
        Flag(field: .profileIdBotApiFormat, read: { FastSettings.useBotAPIProfileIDs }, write: { FastSettings.useBotAPIProfileIDs = $0 }),
        Flag(field: .showSessionApiId, read: { FastSettings.showSessionAPIIDs }, write: { FastSettings.showSessionAPIIDs = $0 }),
        Flag(field: .showDC, read: { FastSettings.showProfilePhotoDatacenter }, write: { FastSettings.showProfilePhotoDatacenter = $0 }),
        Flag(field: .ghostAlertBeforeOpeningStory, read: { GhostModePreferences.asksBeforeOpeningStory }, write: { GhostModePreferences.set($0, for: .askBeforeStory) }),
        Flag(field: .translationFallback, read: { TranslationProviderSettings.fallback }, write: { TranslationProviderSettings.fallback = $0 }),
        Flag(field: .translateBeforeSending, read: { TranslationProviderSettings.translateDraft }, write: { TranslationProviderSettings.translateDraft = $0 }),
        Flag(field: .quickTranslateButton, read: { TranslationProviderSettings.quickTranslate }, write: { TranslationProviderSettings.quickTranslate = $0 }),
        Flag(field: .saveMessagesHistory, read: { FastSettings.saveMessageEditHistory }, write: { FastSettings.saveMessageEditHistory = $0 }),
        Flag(field: .saveForBots, read: { FastSettings.saveEditHistoryForBots }, write: { FastSettings.saveEditHistoryForBots = $0 }),
        Flag(field: .hideAIButton, read: { FastSettings.hideAIButton }, write: { FastSettings.hideAIButton = $0 }),
        Flag(field: .saveStickerToPhotos, read: { FastSettings.saveStickerToPhotos }, write: { FastSettings.saveStickerToPhotos = $0 }),
        Flag(field: .sendWithReturnKey, read: { FastSettings.sendingType == .enter }, write: { FastSettings.changeSendingType($0 ? .enter : .cmdEnter) })
    ] + ForkMediaPreference.allCases.compactMap { option in
        guard let field = Field(rawValue: option.rawValue) else { return nil }
        return Flag(field: field, read: { option.isEnabled }, write: { option.isEnabled = $0 })
    } + ForkAudioPreference.allCases.compactMap { option in
        guard let field = Field(rawValue: option.rawValue) else { return nil }
        return Flag(field: field, read: { option.isEnabled }, write: { option.isEnabled = $0 })
    } + ForkChatDiagnosticPreference.allCases.compactMap { option in
        guard let field = Field(rawValue: option.rawValue) else { return nil }
        return Flag(field: field, read: { option.isEnabled }, write: { option.isEnabled = $0 })
    }

    private static let ghostFlags: [Field: GhostModeOption] = [
        .ghostDontReadMessages: .reads,
        .ghostDontReadStories: .stories,
        .ghostDontSendOnline: .online,
        .ghostDontSendTyping: .typing,
        .ghostGoOfflineAutomatically: .autoOffline,
        .ghostReadOnInteract: .readOnInteract
    ]

    private static let menuFlags: [Field: MessageMenuAction] = [
        .showMediaInfo: .mediaInfo,
        .messageJsonMenu: .messageJson,
        .saveToCloudMenu: .saveToSavedMessages,
        .selectFromAuthor: .selectFromAuthor,
        .repeatMessageMenu: .repeatMessage
    ]

    static func snapshot() -> Values {
        let ghost = ForkGhostModeSettings.current
        let menu = MessageMenuPreferences.current
        let filters = LocalMessageFilterPreferences.current
        var values = Dictionary(uniqueKeysWithValues: flags.map { ($0.field, Value.flag($0.read())) })
        for (field, option) in ghostFlags {
            values[field] = .flag(option.isEnabled(in: ghost))
        }
        for (field, item) in menuFlags {
            values[field] = .flag(menu.isShown(item))
        }
        values[.ghostMode] = .flag(ghost.suppressMessageReads && ghost.suppressOutgoingActivity && ghost.suppressOnline)
        values[.translationBackend] = .text(backendName(TranslationProviderSettings.preferred))
        values[.transcriptionBackend] = .text(ForkChatDiagnosticPreference.appleVoiceTranscription.isEnabled ? "apple" : "default")
        values[.messageMenuHiddenItems] = .items(menu.hidden.map(\.rawValue).sorted())
        values[.messageMenuOrder] = .items(menu.order.map(\.rawValue))
        values[.hideServiceMessages] = .flag(filters.hidesServiceMessages)
        values[.regexMessageFiltersEnabled] = .flag(filters.filtersIncomingMessages)
        values[.regexMessageFiltersCaseInsensitive] = .flag(filters.ignoresCase)
        values[.defaultSendFormatting] = .integer(DefaultSendFormatting.current.rawValue)
        values[.outgoingPhotoQuality] = .integer(FastSettings.outgoingPhotoQuality)
        values[.macOutgoingPhotoQualityState] = .integer(FastSettings.outgoingPhotoQualityState.backupValue)
        values[.doubleTapSeekSeconds] = .integer(VideoDoubleClickSeekSetting.seconds)
        values[.stickerSizePercent] = .integer(StickerSizePreference.current)
        values[.accentColorSaturation] = .integer(PeerColorSaturation.current)
        let glass = GlassBubblePreferences.current
        values[.glassBubbles] = .flag(glass.enabled)
        values[.glassBubbleTint] = .integer(glass.tint)
        values[.glassBubbleRimTop] = .integer(glass.rimTop)
        values[.glassBubbleRimSides] = .integer(glass.rimSides)
        values[.glassBubbleRimBottom] = .integer(glass.rimBottom)
        values[.deletedMessageMark] = .text(MessageMarkerPreferences.current.deleted)
        values[.editedMessageMark] = .text(MessageMarkerPreferences.current.edited)
        switch FastSettings.videoQuality {
        case .auto: values[.defaultVideoQuality] = .integer(0)
        case .highest: values[.defaultVideoQuality] = .integer(1)
        case .lowest: values[.defaultVideoQuality] = .integer(2)
        case .quality: break
        }
        return values
    }

    static func preview(_ backup: DocumentSettingsBackup) -> Plan {
        let previous = snapshot()
        var unsupported = backup.unsupported
        var changes: Values = [:]
        for (key, value) in backup.settings {
            guard let field = Field(rawValue: key), field != .ghostMode, field.accepts(value) else { continue }
            if field == .outgoingPhotoQuality,
               let macValue = backup.settings[Field.macOutgoingPhotoQualityState.rawValue],
               Field.macOutgoingPhotoQualityState.accepts(macValue) {
                continue
            }
            var imported = value
            switch (field, value) {
            case let (.translationBackend, .text(name)):
                guard let backend = backend(named: name), backend.isAvailable else {
                    unsupported.append(key)
                    continue
                }
            case let (.messageMenuHiddenItems, .items(items)), let (.messageMenuOrder, .items(items)):
                var seen = Set<MessageMenuAction>()
                let supported = items.compactMap { raw -> MessageMenuAction? in
                    guard let item = MessageMenuAction(rawValue: raw), field != .messageMenuOrder || item.isMovable else {
                        unsupported.append(key + "." + raw)
                        return nil
                    }
                    return seen.insert(item).inserted ? item : nil
                }
                guard !supported.isEmpty || items.isEmpty else { continue }
                imported = .items(field == .messageMenuHiddenItems ? supported.map(\.rawValue).sorted() : supported.map(\.rawValue))
            default:
                break
            }
            let photoState = FastSettings.outgoingPhotoQualityState
            if previous[field] != imported || (field == .outgoingPhotoQuality && (photoState.level == nil || photoState.hd)) {
                changes[field] = imported
            }
        }
        let backendResult = changes[.translationBackend] ?? previous[.translationBackend]
        let fallbackResult = changes[.translationFallback] ?? previous[.translationFallback]
        var usesExternalTranslation = false
        if case let .text(name)? = backendResult {
            usesExternalTranslation = backend(named: name)?.isExternal == true
        }
        let showsTranslationDisclosure = (changes[.translationBackend] != nil || changes[.translationFallback] != nil
            || changes[.translateBeforeSending] != nil || changes[.quickTranslateButton] != nil)
            && (usesExternalTranslation || fallbackResult == .flag(true))
        return Plan(previous: previous, changes: changes, unsupported: Set(unsupported).sorted(), invalid: backup.invalid,
                    unlistedCount: backup.unlistedCount, showsTranslationDisclosure: showsTranslationDisclosure)
    }

    static func apply(_ plan: Plan) -> Bool {
        guard snapshot() == plan.previous else { return false }
        for flag in flags {
            if case let .flag(value)? = plan.changes[flag.field] {
                flag.write(value)
            }
        }
        let changes = plan.changes
        if case let .text(value)? = changes[.deletedMessageMark] { MessageMarkerPreferences.update(deleted: value) }
        if case let .text(value)? = changes[.editedMessageMark] { MessageMarkerPreferences.update(edited: value) }
        if case let .text(name)? = changes[.transcriptionBackend] {
            ForkChatDiagnosticPreference.appleVoiceTranscription.isEnabled = name == "apple"
        }
        if case let .text(name)? = changes[.translationBackend], let backend = backend(named: name) {
            TranslationProviderSettings.preferred = backend
        }
        if case let .integer(quality)? = changes[.outgoingPhotoQuality] {
            FastSettings.outgoingPhotoQuality = quality
        }
        if case let .integer(value)? = changes[.macOutgoingPhotoQualityState], let state = OutgoingPhotoQualityState(backupValue: value) {
            FastSettings.outgoingPhotoQualityState = state
        }
        if case let .integer(quality)? = changes[.defaultVideoQuality] {
            switch quality {
            case 0: FastSettings.videoQuality = .auto
            case 1: FastSettings.videoQuality = .highest
            case 2: FastSettings.videoQuality = .lowest
            default: break
            }
        }
        if case let .integer(style)? = changes[.defaultSendFormatting], let formatting = DefaultSendFormatting(rawValue: style) {
            DefaultSendFormatting.current = formatting
        }
        if [.glassBubbles, .glassBubbleTint, .glassBubbleRimTop, .glassBubbleRimSides, .glassBubbleRimBottom].contains(where: { changes[$0] != nil }) {
            let current = GlassBubblePreferences.current
            func flag(_ field: Field, fallback: Bool) -> Bool {
                if case let .flag(value)? = changes[field] { return value }
                return fallback
            }
            func integer(_ field: Field, fallback: Int) -> Int {
                if case let .integer(value)? = changes[field] { return value }
                return fallback
            }
            GlassBubblePreferences.update(GlassBubbleStyle(
                enabled: flag(.glassBubbles, fallback: current.enabled),
                tint: integer(.glassBubbleTint, fallback: current.tint),
                rimTop: integer(.glassBubbleRimTop, fallback: current.rimTop),
                rimSides: integer(.glassBubbleRimSides, fallback: current.rimSides),
                rimBottom: integer(.glassBubbleRimBottom, fallback: current.rimBottom)
            ))
        }
        if case let .integer(percent)? = changes[.accentColorSaturation] {
            PeerColorSaturation.update(percent)
        }
        if case let .integer(size)? = changes[.stickerSizePercent] {
            StickerSizePreference.update(size)
        }
        if case let .integer(seconds)? = changes[.doubleTapSeekSeconds] {
            VideoDoubleClickSeekSetting.seconds = seconds
        }
        applyGhost(changes)
        applyMenu(changes)
        applyFilters(changes)
        return true
    }

    private static func applyGhost(_ changes: Values) {
        let current = ForkGhostModeSettings.current
        var updated = current
        for (field, option) in ghostFlags {
            if case let .flag(value)? = changes[field] {
                updated = option.changing(value, in: updated)
            }
        }
        guard updated != current else { return }
        ForkGhostModeSettings.applyPreferences(
            suppressOutgoingActivity: updated.suppressOutgoingActivity,
            suppressOnline: updated.suppressOnline,
            suppressMessageReads: updated.suppressMessageReads,
            suppressStoryViews: updated.suppressStoryViews,
            goOfflineAutomatically: updated.goOfflineAutomatically,
            readOnInteract: updated.readOnInteract
        )
    }

    private static func applyMenu(_ changes: Values) {
        let current = MessageMenuPreferences.current
        var hidden = current.hidden
        if case let .items(items)? = changes[.messageMenuHiddenItems] {
            hidden = Set(items.compactMap(MessageMenuAction.init(rawValue:)))
        }
        var order = current.order
        if case let .items(items)? = changes[.messageMenuOrder] {
            order = items.compactMap(MessageMenuAction.init(rawValue:))
        }
        var updated = MessageMenuPreferences(hidden: hidden, order: order, showsMediaInfo: current.showsMediaInfo,
                                             showsMessageJSON: current.showsMessageJSON, showsSaveToSavedMessages: current.showsSaveToSavedMessages,
                                             showsSelectFromAuthor: current.showsSelectFromAuthor, showsRepeatMessage: current.showsRepeatMessage)
        for (field, item) in menuFlags {
            if case let .flag(value)? = changes[field] {
                updated.setShown(value, for: item)
            }
        }
        if updated != current { updated.save() }
    }

    private static func applyFilters(_ changes: Values) {
        let current = LocalMessageFilterPreferences.current
        var updated = current
        if case let .flag(value)? = changes[.hideServiceMessages] { updated.hidesServiceMessages = value }
        if case let .flag(value)? = changes[.regexMessageFiltersEnabled] { updated.filtersIncomingMessages = value }
        if case let .flag(value)? = changes[.regexMessageFiltersCaseInsensitive] { updated.ignoresCase = value }
        if updated != current { updated.save() }
    }

    private static func backend(named name: String) -> TranslationBackend? {
        switch name {
        case "default": return .telegram
        case "system": return .apple
        default: return TranslationBackend(rawValue: name)
        }
    }

    private static func backendName(_ backend: TranslationBackend) -> String {
        switch backend {
        case .telegram: return "default"
        case .apple: return "system"
        default: return backend.rawValue
        }
    }
}
