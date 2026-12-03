import Foundation

func check(_ condition: @autoclosure () -> Bool) {
    if !condition() { fatalError("large archive media validation failed") }
}

let mib = Int64(1024 * 1024)
check(DocumentRelayArchiveMedia(kind: .document, mimeType: "application/pdf", size: 33 * mib).isValid)
check(DocumentRelayArchiveMedia(kind: .video, mimeType: "video/mp4", size: 512 * mib).isValid)
check(!DocumentRelayArchiveMedia(kind: .document, mimeType: "application/pdf", size: 512 * mib + 1).isValid)
print("archive large media bounds: ok")
