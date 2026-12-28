import TelegramCore

public enum UniversalVideoContentVideoQuality: Equatable {
    case auto
    case quality(Int)
    case highest
    case lowest

    public func manualQuality(from available: [Int]) -> Int? {
        switch self {
        case .auto:
            return nil
        case let .quality(quality):
            func distance(_ key: Int) -> UInt { UInt(bitPattern: max(key, quality) &- min(key, quality)) }
            return available.min { (distance($0), $0) < (distance($1), $1) }
        case .highest:
            return available.max()
        case .lowest:
            return available.min()
        }
    }
}

public func isHLSVideo(file: TelegramMediaFile) -> Bool {
    for alternativeFile in file.alternativeRepresentations {
        if alternativeFile.mimeType == "application/x-mpegurl" {
            return true
        }
    }
    return false
}

public func shouldUseChunkedVideoPlayer(file: TelegramMediaFile) -> Bool {
    guard !isHLSVideo(file: file) else {
        return false
    }
    for attribute in file.attributes {
        if case let .Video(_, _, _, _, _, videoCodec, _) = attribute {
            return videoCodec == nil || videoCodec == "av1" || videoCodec == "av01"
        }
    }
    return false
}
