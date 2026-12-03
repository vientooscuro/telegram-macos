import Foundation

public struct DocumentForkRelease: Equatable {
    public let tag: String
    public let title: String
    public let notes: String
    public let build: Int
    public let prerelease: Bool

    public init(tag: String, title: String, notes: String, build: Int, prerelease: Bool) {
        self.tag = tag
        self.title = title
        self.notes = notes
        self.build = build
        self.prerelease = prerelease
    }
}

public struct DocumentForkReleases: Equatable {
    public let releases: [DocumentForkRelease]
    public let hadEligibleReleases: Bool

    public init(releases: [DocumentForkRelease], hadEligibleReleases: Bool) {
        self.releases = releases
        self.hadEligibleReleases = hadEligibleReleases
    }
}

public enum DocumentForkReleaseWire {
    public static let maximumInputBytes = 4 * 1024 * 1024
    private static let magic = Data([68, 79, 67, 70, 82, 69, 76, 1])

    public static func encode(_ value: DocumentForkReleases) -> Data? {
        guard value.releases.count <= 100 else { return nil }
        var writer = DocumentWireWriter(data: magic)
        writer.integer(value.hadEligibleReleases ? 1 : 0)
        writer.integer(value.releases.count)
        for item in value.releases {
            guard valid(item) else { return nil }
            writer.string(item.tag)
            writer.string(item.title)
            writer.string(item.notes)
            writer.integer(item.build)
            writer.integer(item.prerelease ? 1 : 0)
        }
        return writer.data
    }

    static func decode(_ data: Data) -> DocumentForkReleases? {
        guard data.starts(with: magic), data.count <= 500_000 else { return nil }
        return try? data.withUnsafeBytes { bytes in
            var reader = DocumentWireReader(data: data, bytes: bytes)
            let eligible = try reader.integer()
            let count = try reader.integer()
            guard eligible <= 1, count <= 100 else { throw DocumentWireError.invalid }
            var releases: [DocumentForkRelease] = []
            for _ in 0..<count {
                let tag = try reader.string(limit: 200)
                let title = try reader.string(limit: 500)
                let notes = try reader.string(limit: 4000)
                let build = try reader.integer()
                let prerelease = try reader.integer()
                let item = DocumentForkRelease(tag: tag, title: title, notes: notes, build: build, prerelease: prerelease == 1)
                guard prerelease <= 1, valid(item) else { throw DocumentWireError.invalid }
                releases.append(item)
            }
            guard reader.offset == data.count, eligible == 1 || releases.isEmpty else { throw DocumentWireError.invalid }
            return DocumentForkReleases(releases: releases, hadEligibleReleases: eligible == 1)
        }
    }

    private static func valid(_ release: DocumentForkRelease) -> Bool {
        !release.tag.isEmpty && release.tag.utf8.count <= 200 && release.tag.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95
        } && release.title.utf8.count <= 500 && release.notes.utf8.count <= 4000
          && release.build >= 0 && release.build <= Int(UInt32.max)
    }
}
