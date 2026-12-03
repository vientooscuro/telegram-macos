import Foundation

let context = FakeContext()
precondition(RecentChatsAccess.capture(context: context) == nil)
let session = ArchiveLockSession()
AppActions.session = session
precondition(RecentChatsAccess.capture(context: context) == nil)
session.state.value = .disabled
let first = RecentChatsAccess.capture(context: context)!
precondition(first.isValid(context: context))
session.state.value = .locked
precondition(!first.isValid(context: context))
session.state.value = .unlocked
session.state.generation += 1
precondition(!first.isValid(context: context))
let second = RecentChatsAccess.capture(context: context)!
precondition(second.isValid(context: context) && first.token != second.token)
let replacement = ArchiveLockSession()
replacement.state.value = .unlocked
replacement.state.generation = session.state.generation
AppActions.session = replacement
precondition(!second.isValid(context: context))
let third = RecentChatsAccess.capture(context: context)!
precondition(second.token != third.token)
AppActions.unlocked = false
precondition(!third.isValid(context: context))
AppActions.unlocked = true
context.isCurrent = false
precondition(!third.isValid(context: context))
print("recent access context passed")
