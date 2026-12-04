import Foundation

enum LocalMessageArchivePaths {
    static func siblingAttachments(file: URL, authorizedFolder: URL) -> URL? {
        let parent = file.standardizedFileURL.deletingLastPathComponent()
        guard parent == authorizedFolder.standardizedFileURL else { return nil }
        return authorizedFolder.appendingPathComponent("Saved Attachments", isDirectory: true)
    }
}
