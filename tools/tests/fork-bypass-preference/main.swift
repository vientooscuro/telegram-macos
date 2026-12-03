import Foundation
import TelegramCore
let suite = "story-bypass-test-" + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
precondition(ForkBypassPreference.read(from: defaults))
var changes: [Bool] = []
ForkBypassPreference.changed.start(next: { changes.append($0) })
ForkBypassPreference.write(false, to: defaults)
precondition(!ForkBypassPreference.read(from: defaults))
precondition(!ForkBypassDownloadRestrictionsSettings.enabled)
precondition(changes.last == false)
ForkBypassDownloadRestrictionsSettings.enabled = true
ForkBypassPreference.apply(from: defaults)
precondition(!ForkBypassDownloadRestrictionsSettings.enabled)
ForkBypassPreference.write(true, to: defaults)
precondition(ForkBypassPreference.read(from: defaults))
precondition(ForkBypassDownloadRestrictionsSettings.enabled)
precondition(changes.suffix(2).elementsEqual([false, true]))
print("fork bypass preference tests passed")
