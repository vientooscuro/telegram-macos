import Foundation

public enum DocumentSettingsBackupValue: Codable, Equatable {
    case flag(Bool)
    case integer(Int)
    case text(String)
    case items([String])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let flag = try? value.decode(Bool.self) {
            self = .flag(flag)
        } else if let integer = try? value.decode(Int.self) {
            self = .integer(integer)
        } else if let text = try? value.decode(String.self) {
            self = .text(text)
        } else {
            self = .items(try value.decode([String].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case let .flag(flag): try value.encode(flag)
        case let .integer(integer): try value.encode(integer)
        case let .text(text): try value.encode(text)
        case let .items(items): try value.encode(items)
        }
    }
}

public enum DocumentSettingsBackupField: String, CaseIterable {
    case chooseFolderAfterJoin
    case confirmVoiceSend
    case jumpToStartInChatMenu
    case messageBookmarks
    case smartStickerSearch
    case instantPasscodeLock
    case pinBeyondLimit
    case recentChatsMenu
    case showChatCreationDate
    case showMutualContact
    case showOriginalForwardDate
    case stripTrackingParameters
    case showProfileId
    case profileIdBotApiFormat
    case showSessionApiId
    case showDC
    case ghostMode
    case ghostDontReadMessages
    case ghostDontReadStories
    case ghostDontSendOnline
    case ghostDontSendTyping
    case ghostGoOfflineAutomatically
    case ghostReadOnInteract
    case ghostAlertBeforeOpeningStory
    case translationBackend
    case transcriptionBackend
    case disableProfileMusicAutoplay
    case onlyAddedStickers
    case stickerSizePercent
    case hideStickerReplyColors
    case hideStickerReplyEmoji
    case hideStickerReplyBackground
    case hidePremiumReplyEmoji
    case disableColoredReplies
    case disableCustomBackgrounds
    case hideStickerStatus
    case hideStickerChecks
    case autoRevealSpoilers
    case translationFallback
    case translateBeforeSending
    case quickTranslateButton
    case hideServiceMessages
    case regexMessageFiltersEnabled
    case regexMessageFiltersCaseInsensitive
    case messageMenuHiddenItems
    case messageMenuOrder
    case showMediaInfo
    case messageJsonMenu
    case saveToCloudMenu
    case selectFromAuthor
    case repeatMessageMenu
    case defaultVideoQuality
    case outgoingPhotoQuality
    case macOutgoingPhotoQualityState
    case doubleTapSeekSeconds
    case sendWithReturnKey
    case parallelDownloads
    case accelerateUpload
    case downloadSpeedBoost
    case removeLinkPreviews
    case fixLinkPreviews
    case infiniteRecentStickers
    case keepStickerCache
    case localPremium
    case bypassDownloadRestrictions
    case roundVideoCountdown
    case roundVideoRecordAt60FPS
    case roundVideoMaximumQuality
    case roundVideoFocusOnTap
    case roundVideoRemembersCamera
    case roundVideoStartsWithRear
    case staticRoundVideoZoom
    case roundVideoAlwaysResetZoom
    case downloadTikTok
    case downloadYouTubeShorts
    case downloadInstagramReels
    case signDownloadedMedia
    case saveMessagesHistory
    case deletedMessageMark
    case editedMessageMark
    case saveForBots
    case saveMyDeletedMessages
    case saveMedia
    case proactiveSaveMedia
    case quoteRepliesToDeleted
    case pollResultsBeforeVoting
    case autoPauseMediaInBackground
    case stopAfterVoice
    case stopAfterRoundVideo
    case forceBuiltInMic
    case saveStickerToPhotos
    case showMessageSeconds
    case showMessageId
    case showGroupJoinDate
    case showHiddenAdminBadges
    case exactCounts
    case hideViaBot
    case hideBotAutomation
    case hideBirthdayNotifications
    case channelBottomDiscuss
    case expireTtlButton
    case hidePaidReactions
    case hideReactionsBar
    case hideChannelPostReactions
    case confirmReactionsInUnjoinedChats
    case stayAtLatestMessageAfterRefresh
    case useRecentEmojiInReactions
    case showChannelForwardCount
    case hideEmptyReplyDrafts
    case hideFolderUnreadCount
    case compactFolderNames
    case hideAllChats
    case hideArchive
    case wideChannelPosts
    case rememberLastFolder
    case hideShareButton
    case hideGiftButton
    case hideChannelBottomButton
    case hideRichTextEditor
    case hideGreetingSticker
    case mentionAvatars
    case avatarLongPressMention
    case commaAfterMention
    case hidePremiumStatuses
    case hideVerification
    case hidePrivateChatActivities
    case hideBlockedMessages
    case hidePhoneNumberInChatTitle
    case keepBannedChats
    case hashtagsPreferCurrentChat
    case hidePinnedNotifications
    case hideMentionNotifications
    case disableStoryCreation
    case confirmBeforeCall
    case removePings
    case showMessagesFromMember
    case confirmChatPreviewEntry
    case exactLastSeen
    case relativeLastSeen
    case showsOfflineDot
    case hideAIButton
    case defaultSendFormatting
    case accentColorSaturation
    case glassBubbles
    case glassBubbleTint
    case glassBubbleRimTop
    case glassBubbleRimSides
    case glassBubbleRimBottom

    public func accepts(_ value: DocumentSettingsBackupValue) -> Bool {
        switch self {
        case .deletedMessageMark, .editedMessageMark:
            if case .text = value { return true }
            return false
        case .translationBackend:
            guard case let .text(backend) = value else { return false }
            return ["default", "system", "google", "deepl", "yandex"].contains(backend)
        case .transcriptionBackend:
            guard case let .text(backend) = value else { return false }
            return backend == "default" || backend == "apple"
        case .accentColorSaturation, .glassBubbleTint, .glassBubbleRimTop, .glassBubbleRimSides, .glassBubbleRimBottom:
            guard case let .integer(percent) = value else { return false }
            return (0...100).contains(percent)
        case .stickerSizePercent:
            guard case let .integer(size) = value else { return false }
            return (50...150).contains(size)
        case .defaultVideoQuality, .outgoingPhotoQuality:
            guard case let .integer(quality) = value else { return false }
            return (0...2).contains(quality)
        case .macOutgoingPhotoQualityState:
            guard case let .integer(state) = value else { return false }
            return (0...8).contains(state)
        case .defaultSendFormatting:
            guard case let .integer(style) = value else { return false }
            return (0...5).contains(style)
        case .doubleTapSeekSeconds:
            guard case let .integer(seconds) = value else { return false }
            return [0, 5, 10, 15, 30].contains(seconds)
        case .messageMenuHiddenItems, .messageMenuOrder:
            guard case let .items(items) = value else { return false }
            return items.count <= 64 && items.allSatisfy(DocumentSettingsBackup.isDisplayableKey)
        default:
            if case .flag = value { return true }
            return false
        }
    }
}

public struct DocumentSettingsBackup: Codable, Equatable {
    public static let application = "BananaGram"
    public static let maximumInputBytes = 8 * 1024 * 1024
    public static let maximumFieldCount = 512
    public static let maximumReplyBytes = 64 * 1024
    public static let excludedKeys: Set<String> = [
        "bananaIslandDefaultOff", "deeplApiKey", "duressLogOutAccountIds",
        "duressPasscodeAction", "enhancedPowerSaving", "enhancedPowerSavingSnapshot",
        "glowDefaultOff", "regexMessageFilterPatterns", "sessionKeychainBackup",
        "visualPhoneNumber", "yandexApiKey"
    ]

    public let settings: [String: DocumentSettingsBackupValue]
    public let unsupported: [String]
    public let invalid: [String]
    public let unlistedCount: Int

    public init(settings: [String: DocumentSettingsBackupValue], unsupported: [String], invalid: [String], unlistedCount: Int) {
        self.settings = settings
        self.unsupported = unsupported
        self.invalid = invalid
        self.unlistedCount = unlistedCount
    }

    public var isValid: Bool {
        let names = Set(settings.keys).union(unsupported).union(invalid)
        return unlistedCount >= 0 && unlistedCount <= Self.maximumFieldCount
            && unlistedCount + settings.count + unsupported.count + invalid.count <= Self.maximumFieldCount
            && names.count == settings.count + unsupported.count + invalid.count
            && settings.allSatisfy { DocumentSettingsBackupField(rawValue: $0.key)?.accepts($0.value) == true }
            && unsupported.allSatisfy { Self.isDisplayableKey($0) && !Self.excludedKeys.contains($0) && DocumentSettingsBackupField(rawValue: $0) == nil }
            && invalid.allSatisfy { DocumentSettingsBackupField(rawValue: $0) != nil }
    }

    public static func isDisplayableKey(_ key: String) -> Bool {
        guard !key.isEmpty, key.utf8.count <= 64 else { return false }
        return key.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
        }
    }

    public static func exportData(_ settings: [DocumentSettingsBackupField: DocumentSettingsBackupValue], version: String, build: String, date: Date = Date()) throws -> Data {
        struct Envelope: Encodable {
            let app: String
            let version: String
            let build: String
            let exportedAt: String
            let settings: [String: DocumentSettingsBackupValue]
        }
        let supported = settings.compactMap { field, value in
            field.accepts(value) ? (field.rawValue, value) : nil
        }
        let envelope = Envelope(
            app: application,
            version: version,
            build: build,
            exportedAt: ISO8601DateFormatter().string(from: date),
            settings: Dictionary(uniqueKeysWithValues: supported)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }
}

public extension DocumentClient {
    @discardableResult
    func parseSettingsBackup(_ data: Data, completion: @escaping (DocumentSettingsBackup?) -> Void) -> DocumentCancellation {
        parseNativeValue(data: data, kind: .settingsBackup, decode: { data in
            guard data.count <= DocumentSettingsBackup.maximumReplyBytes,
                  let result = DocumentWire.decode(DocumentSettingsBackup.self, data: data), result.isValid else { return nil }
            return result
        }, completion: completion)
    }
}
