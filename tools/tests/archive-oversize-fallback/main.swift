import Foundation

let mib = Int64(1024 * 1024)

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}

let resource = LocalFileMediaResource(fileId: 42, size: 100 * mib)
let oversized = [
    DocumentRelayArchiveMedia(kind: .photo, mimeType: "image/jpeg", size: 64 * mib + 1),
    DocumentRelayArchiveMedia(kind: .sticker, mimeType: "image/webp", size: 64 * mib + 1),
    DocumentRelayArchiveMedia(kind: .gif, mimeType: "image/gif", size: 64 * mib + 1),
    DocumentRelayArchiveMedia(kind: .animatedSticker, mimeType: "application/x-tgsticker", size: 8 * mib + 1),
]
for descriptor in oversized {
    let result = RemoteDeletedArchiveMedia.build(descriptor, resource: resource) as! BuiltMedia
    check(result.kind == .document, "oversized media must be a document")
    check(result.mime == "application/octet-stream", "fallback must not trigger media decoding")
    check(result.fileName == "attachment." + descriptor.fileExtension, "extension must be preserved")
    check(result.resource === resource, "resource must be preserved")
    check(result.size == descriptor.size, "size must be preserved")
}
for descriptor in [
    DocumentRelayArchiveMedia(kind: .photo, mimeType: "image/jpeg", size: 64 * mib),
    DocumentRelayArchiveMedia(kind: .animatedSticker, mimeType: "application/x-tgsticker", size: 8 * mib),
    DocumentRelayArchiveMedia(kind: .gif, mimeType: "video/mp4", size: 65 * mib),
    DocumentRelayArchiveMedia(kind: .document, mimeType: "application/pdf", size: 65 * mib),
] {
    let result = RemoteDeletedArchiveMedia.build(descriptor, resource: resource) as! BuiltMedia
    check(result.kind == descriptor.kind, "supported media must keep its kind")
    check(result.mime == descriptor.mimeType, "supported media must keep its MIME type")
}
print("oversized archive fallback: ok")
