import Foundation

var control = LocalArchiveImportControl()
precondition(control.request())
let generation = control.generation
var importedPages = [Int]()
for page in 0..<100 {
    for _ in 0..<100 {
        precondition(!control.request())
        precondition(control.running)
        precondition(!control.mayRelease(observers: 0, remoteRunning: false))
    }
    importedPages.append(page)
}
precondition(importedPages.count == 100 && importedPages.last == 99)
precondition(control.finish(retryPending: true))
precondition(control.request())
precondition(!control.finish(retryPending: true))
precondition(control.mayRelease(observers: 0, remoteRunning: false))
precondition(control.request())
precondition(!control.request())
precondition(!control.finish(retryPending: false))
precondition(!control.running)
precondition(control.request())
control.cancel()
precondition(control.generation != generation)
precondition(!control.running)
precondition(!control.mayRelease(observers: 1, remoteRunning: false))
precondition(!control.mayRelease(observers: 0, remoteRunning: true))
print("local archive run control tests passed")
