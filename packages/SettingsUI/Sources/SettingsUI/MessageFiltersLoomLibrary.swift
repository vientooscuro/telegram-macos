import InputDataUI
import InAppSettings
import LoomCore
import LoomTelegram
import SwiftSignalKit

final class MessageFiltersLoomLibrary: LoomBoundLibrary {
    private let libraries: LoomLibraries
    init?(_ arguments: LoomScreenArguments) {
        libraries = Self.make()
    }
    func bind(_ screen: inout LoomScreenConfiguration) { screen.libraries = screen.libraries?.merged(with: libraries) ?? libraries }

    static func make() -> LoomLibraries {
        let libraries = LoomLibraries([LoomTelegramLibraries.library("messageFilters")])
        let invalid = ValuePromise(false, ignoreRepeated: true)
        libraries.implementSource("messageFilters.state") { _, _, update in
            let disposable = (combineLatest(LocalMessageFilterPreferences.changed, invalid.get())
            |> deliverOnMainQueue).start(next: { preferences, invalid in
                update(.record([
                    "service": .bool(preferences.hidesServiceMessages),
                    "regex": .bool(preferences.filtersIncomingMessages),
                    "caseInsensitive": .bool(preferences.ignoresCase),
                    "invalid": .bool(invalid)
                ]))
            })
            return { disposable.dispose() }
        }
        libraries.implementSource("messageFilters.patterns") { _, _, update in
            let disposable = (LocalMessageFilterPreferences.changed
            |> map { $0.patterns.joined(separator: "\n") }
            |> distinctUntilChanged
            |> deliverOnMainQueue).start(next: { update(.string($0)) })
            return { disposable.dispose() }
        }
        libraries.implementAction("messageFilters.toggle") { args, _ in
            var preferences = LocalMessageFilterPreferences.current
            switch args.first?.text {
            case "service": preferences.hidesServiceMessages.toggle()
            case "regex": preferences.filtersIncomingMessages.toggle()
            case "caseInsensitive": preferences.ignoresCase.toggle()
            default: return
            }
            preferences.save()
        }
        libraries.implementAction("messageFilters.save") { args, _ in
            guard let text = args.first?.text else { return }
            var preferences = LocalMessageFilterPreferences.current
            guard preferences.replacePatterns(with: text) else {
                invalid.set(true)
                return
            }
            invalid.set(false)
            preferences.save()
        }
        return libraries
    }
}
