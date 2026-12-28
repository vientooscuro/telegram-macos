import Foundation
import PlatformServices
import SwiftSignalKit
import TelegramCore

public enum ForkAudioPreference: String, CaseIterable {
    case autoPauseMediaInBackground
    case stopAfterVoice
    case stopAfterRoundVideo
    case forceBuiltInMic

    private static let microphonePreference = ValuePromise(ForkAudioPreference.forceBuiltInMic.isEnabled, ignoreRepeated: true)

    private var key: String { "ForkAudioPreference." + rawValue }

    public var isEnabled: Bool {
        get { UserDefaults.settings.bool(forKey: key) }
        nonmutating set {
            UserDefaults.settings.set(newValue, forKey: key)
            switch self {
            case .stopAfterVoice, .stopAfterRoundVideo: Self.applyPlaybackFlags()
            case .forceBuiltInMic: Self.microphonePreference.set(newValue)
            case .autoPauseMediaInBackground: break
            }
        }
    }

    public static var forceBuiltInMicChanged: Signal<Bool, NoError> { microphonePreference.get() }

    public static func applyPlaybackFlags() {
        var state = ForkExtrasHotFlags.current
        state.stopAfterVoice = Self.stopAfterVoice.isEnabled
        state.stopAfterRoundVideo = Self.stopAfterRoundVideo.isEnabled
        ForkExtrasHotFlags.update(state)
    }
}
