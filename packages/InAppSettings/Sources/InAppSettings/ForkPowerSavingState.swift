import Foundation

public struct ForkPowerSavingMedia: Codable, Equatable {
    public var gifs: Bool
    public var videos: Bool
    public var loopStickers: Bool

    public init(gifs: Bool, videos: Bool, loopStickers: Bool) {
        self.gifs = gifs
        self.videos = videos
        self.loopStickers = loopStickers
    }
}

public struct ForkPowerSavingAccountState: Codable, Equatable {
    public private(set) var generation: Int64?
    public private(set) var snapshot: ForkPowerSavingMedia?
    public private(set) var revision: Int64?

    public init() {}

    public mutating func reconcile(enabled: Bool, generation: Int64, revision: Int64 = 0, media: inout ForkPowerSavingMedia) {
        if let current = self.revision, revision < current { return }
        if self.revision == nil && revision == 0 && !enabled && self.snapshot == nil { return }
        self.revision = revision
        if self.generation != generation || !enabled {
            if let snapshot {
                media = snapshot
            }
            self.snapshot = nil
            self.generation = nil
        }
        if enabled && self.snapshot == nil {
            self.snapshot = media
            self.generation = generation
            media = ForkPowerSavingMedia(gifs: false, videos: false, loopStickers: false)
        }
    }

    public mutating func applyUserEdit(enabled: Bool, generation: Int64, revision: Int64, media: inout ForkPowerSavingMedia, edit: (inout ForkPowerSavingMedia) -> Void) {
        if let current = self.revision, revision < current {
            if !enabled {
                if var snapshot = self.snapshot {
                    edit(&snapshot)
                    self.snapshot = snapshot
                } else {
                    edit(&media)
                }
            }
            return
        }
        self.reconcile(enabled: enabled, generation: generation, revision: revision, media: &media)
        edit(&media)
    }
}
