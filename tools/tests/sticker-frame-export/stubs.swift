import CoreGraphics

struct FakeMediaId {
    let namespace: Int32
    let id: Int64
}

struct TelegramMediaFile {
    let fileId: FakeMediaId
}

struct PanelStickerCollectionSnapshot {
    let files: [TelegramMediaFile]
    let mayBeTruncated: Bool
}
