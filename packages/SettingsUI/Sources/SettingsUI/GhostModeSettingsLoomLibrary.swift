import InAppSettings
import LoomCore
import LoomTelegram
import SwiftSignalKit
import TelegramCore

enum GhostModeSettingsLoomLibrary {
    private static func state() -> Value {
        let core = ForkGhostModeSettings.current
        return .record(Dictionary(uniqueKeysWithValues: GhostModeOption.allCases.map { option in
            let enabled = option == .askBeforeStory ? GhostModePreferences.asksBeforeOpeningStory : option.isEnabled(in: core)
            return (option.rawValue, .bool(enabled))
        }))
    }

    static func make() -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.ghostModeSettings])
        let local = ValuePromise(state(), ignoreRepeated: true)
        libraries.implementSource("ghostModeSettings.state") { _, _, update in
            let disposable = local.get().start(next: update)
            return { disposable.dispose() }
        }
        libraries.implementAction("ghostModeSettings.toggle") { args, _ in
            guard let id = args.first?.text, let option = GhostModeOption(rawValue: id) else { return }
            let enabled = option == .askBeforeStory
                ? GhostModePreferences.asksBeforeOpeningStory
                : option.isEnabled(in: ForkGhostModeSettings.current)
            GhostModePreferences.set(!enabled, for: option)
            local.set(state())
        }
        return libraries
    }
}
