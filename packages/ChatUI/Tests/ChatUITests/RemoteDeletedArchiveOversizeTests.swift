import DocumentXPC
import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

final class RemoteDeletedArchiveOversizeTests: XCTestCase {
    func testLargeMediaRestoresAsDownloadableDocument() {
        let mib: Int64 = 1024 * 1024
        let descriptors = [
            DocumentRelayArchiveMedia(kind: .photo, mimeType: "image/jpeg", size: 64 * mib + 1),
            DocumentRelayArchiveMedia(kind: .sticker, mimeType: "image/webp", size: 64 * mib + 1),
            DocumentRelayArchiveMedia(kind: .gif, mimeType: "image/gif", size: 64 * mib + 1),
            DocumentRelayArchiveMedia(kind: .animatedSticker, mimeType: "application/x-tgsticker", size: 8 * mib + 1),
        ]

        for descriptor in descriptors {
            let resource = LocalFileMediaResource(fileId: 42, size: descriptor.size)
            guard let media = RemoteDeletedArchiveMedia.build(descriptor, resource: resource) as? TelegramMediaFile else {
                XCTFail("Expected a downloadable document")
                continue
            }
            XCTAssertEqual(media.resource.id, resource.id)
            XCTAssertEqual(media.size, descriptor.size)
            XCTAssertEqual(media.mimeType, "application/octet-stream")
            XCTAssertTrue(media.attributes.contains { attribute in
                if case let .FileName(fileName) = attribute {
                    return fileName == "attachment." + descriptor.fileExtension
                }
                return false
            })
        }
    }

    func testSupportedImageKeepsNativeMediaType() {
        let size: Int64 = 64 * 1024 * 1024
        let descriptor = DocumentRelayArchiveMedia(kind: .photo, mimeType: "image/jpeg", size: size)
        let resource = LocalFileMediaResource(fileId: 43, size: size)
        XCTAssertTrue(RemoteDeletedArchiveMedia.build(descriptor, resource: resource) is TelegramMediaImage)
    }
}
