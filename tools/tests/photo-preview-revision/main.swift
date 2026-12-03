import Foundation

var applied = ["first"]
let stale = applyPhotoPreviewTransition(currentRevision: 2, transitionRevision: 1) {
    applied = ["first", "second"]
    return applied
}
precondition(stale == nil && applied == ["first"])
let fresh = applyPhotoPreviewTransition(currentRevision: 2, transitionRevision: 2) {
    applied = ["first", "second", "third"]
    return applied
}
precondition(fresh == ["first", "second", "third"] && applied.count == 3)
print("Photo preview revision passed")
