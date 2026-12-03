import Foundation

struct PanelStickerJSONLProgress {
    private(set) var imported = 0
    private(set) var publicationUncertain = false

    mutating func record(_ result: Result<Void, Error>, count: Int) -> Bool {
        switch result {
        case .success:
            imported += count
            return true
        case let .failure(error):
            if let error = error as? PanelStickerIndexBuilderError, case .publicationUncertain = error {
                publicationUncertain = true
            }
            return false
        }
    }
}
