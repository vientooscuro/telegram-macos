import Foundation

var run = DeletedArchiveLoomLibrary.RunControl()
precondition(run.start())
for page in 1...75 {
    precondition(run.accepted(hasMore: true), "stopped at page \(page)")
}
precondition(!run.accepted(hasMore: false))
precondition(run.start())
run.cancel()
precondition(!run.accepted(hasMore: true))
precondition(!run.retry())
precondition(run.start())
precondition(run.retry() && run.retry() && !run.retry())
let advancing = DocumentRelayArchivePage(messages: [], hasMore: true, nextOffset: 400)
precondition(advancing.acceptsCursor(offset: 200, limit: 200))
let repeated = DocumentRelayArchivePage(messages: [], hasMore: true, nextOffset: 200)
precondition(!repeated.acceptsCursor(offset: 200, limit: 200))
let backwards = DocumentRelayArchivePage(messages: [], hasMore: true, nextOffset: 0)
precondition(!backwards.acceptsCursor(offset: 200, limit: 200))
print("archive pagination control passed")
