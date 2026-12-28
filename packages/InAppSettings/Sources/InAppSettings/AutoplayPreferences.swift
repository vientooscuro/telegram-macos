import Postbox
import SwiftSignalKit
import TelegramCore


public struct AutoplayMediaPreferences: Codable, SettingsRecord, Equatable {
    public var gifs: Bool
    public var videos: Bool
    public var soundOnHover: Bool
    public var preloadVideos: Bool
    public var loopAnimatedStickers: Bool
    
    public static var defaultSettings: AutoplayMediaPreferences {
        return AutoplayMediaPreferences(gifs: true, videos: true, soundOnHover: true, preloadVideos: true, loopAnimatedStickers: true)
    }
}

extension AutoplayMediaPreferences {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)

        self.gifs = try container.decode(Int32.self, forKey: "g") == 1
        self.videos = try container.decode(Int32.self, forKey: "v") == 1
        self.soundOnHover = try container.decode(Int32.self, forKey: "soh") == 1
        self.preloadVideos = try container.decode(Int32.self, forKey: "pv") == 1
        self.loopAnimatedStickers = try container.decode(Int32.self, forKey: "las") == 1

    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)

        try container.encode(Int32(self.gifs ? 1 : 0), forKey: "g")
        try container.encode(Int32(self.videos ? 1 : 0), forKey: "v")
        try container.encode(Int32(self.soundOnHover ? 1 : 0), forKey: "soh")
        try container.encode(Int32(self.preloadVideos ? 1 : 0), forKey: "pv")
        try container.encode(Int32(self.loopAnimatedStickers ? 1 : 0), forKey: "las")
    }
}


public func updateAutoplayMediaSettingsInteractively(postbox: Postbox, accountManager: AccountManager<TelegramAccountManagerTypes>, _ f: @escaping (AutoplayMediaPreferences) -> AutoplayMediaPreferences) -> Signal<Void, NoError> {
    return accountManager.transaction { transaction in
        (transaction.getSharedData(ApplicationSharedPreferencesKeys.baseAppSettings)?.get(BaseApplicationSettings.self) ?? .defaultSettings).liteMode
    } |> mapToSignal { mode in
        postbox.transaction { transaction in
            let previous = transaction.getPreferencesEntry(key: ApplicationSpecificPreferencesKeys.enhancedPowerSaving)?.get(ForkPowerSavingAccountState.self) ?? ForkPowerSavingAccountState()
            var state = previous
            let old = transaction.getPreferencesEntry(key: ApplicationSpecificPreferencesKeys.autoplayMedia)?.get(AutoplayMediaPreferences.self) ?? .defaultSettings
            var media = ForkPowerSavingMedia(gifs: old.gifs, videos: old.videos, loopStickers: old.loopAnimatedStickers)
            state.applyUserEdit(enabled: mode.enhancedPowerSaving, generation: mode.enhancedPowerSavingGeneration, revision: mode.enhancedPowerSavingRevision, media: &media) { value in
                let baseline = old.with(\.gifs, value.gifs).with(\.videos, value.videos).with(\.loopAnimatedStickers, value.loopStickers)
                let edited = f(baseline)
                value = ForkPowerSavingMedia(gifs: edited.gifs, videos: edited.videos, loopStickers: edited.loopAnimatedStickers)
            }
            let updated = f(old).with(\.gifs, media.gifs).with(\.videos, media.videos).with(\.loopAnimatedStickers, media.loopStickers)
            if state != previous {
                transaction.updatePreferencesEntry(key: ApplicationSpecificPreferencesKeys.enhancedPowerSaving) { _ in PreferencesEntry(state) }
            }
            if updated != old {
                transaction.updatePreferencesEntry(key: ApplicationSpecificPreferencesKeys.autoplayMedia) { _ in PreferencesEntry(updated) }
            }
        }
    }
}

public func updateAutoplayMediaSettingsInteractively(postbox: Postbox, _ f: @escaping (AutoplayMediaPreferences) -> AutoplayMediaPreferences) -> Signal<Void, NoError> {
    return postbox.updateSetting(ApplicationSpecificPreferencesKeys.autoplayMedia, default: .defaultSettings, f)
}


public func autoplayMediaSettings(postbox: Postbox) -> Signal<AutoplayMediaPreferences, NoError> {
    return postbox.observeSetting(ApplicationSpecificPreferencesKeys.autoplayMedia, default: AutoplayMediaPreferences.defaultSettings)
}

public func reconcileEnhancedPowerSaving(postbox: Postbox, enabled: Bool, generation: Int64, revision: Int64) -> Signal<Void, NoError> {
    return postbox.transaction { transaction in
        let previous = transaction.getPreferencesEntry(key: ApplicationSpecificPreferencesKeys.enhancedPowerSaving)?.get(ForkPowerSavingAccountState.self) ?? ForkPowerSavingAccountState()
        var state = previous
        let old = transaction.getPreferencesEntry(key: ApplicationSpecificPreferencesKeys.autoplayMedia)?.get(AutoplayMediaPreferences.self) ?? .defaultSettings
        var media = ForkPowerSavingMedia(gifs: old.gifs, videos: old.videos, loopStickers: old.loopAnimatedStickers)
        state.reconcile(enabled: enabled, generation: generation, revision: revision, media: &media)
        let updated = old.with(\.gifs, media.gifs).with(\.videos, media.videos).with(\.loopAnimatedStickers, media.loopStickers)
        if state != previous {
            transaction.updatePreferencesEntry(key: ApplicationSpecificPreferencesKeys.enhancedPowerSaving) { _ in PreferencesEntry(state) }
        }
        if updated != old {
            transaction.updatePreferencesEntry(key: ApplicationSpecificPreferencesKeys.autoplayMedia) { _ in PreferencesEntry(updated) }
        }
    }
}
