import Foundation

enum PanelStickerDescriptionError: Error {
    case unavailable
    case refused
    case quotaExhausted
}

enum PanelStickerLocalAvailability: Equatable {
    case available
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
}

enum PanelStickerDescriptionAvailabilityPolicy {
    static func localModel(tagging: PanelStickerLocalAvailability, general: PanelStickerLocalAvailability) -> PanelStickerLocalAvailability {
        tagging == .available ? .available : general
    }
}

enum PanelStickerDescriptionAttempts {
    @available(macOS 10.15, *)
    static func run<Candidate, Output>(_ candidates: [Candidate], perform: (Candidate) async throws -> Output) async throws -> (Candidate, Output) {
        var attempted = false
        for candidate in candidates {
            try Task.checkCancellation()
            attempted = true
            do {
                return (candidate, try await perform(candidate))
            } catch is CancellationError {
                throw CancellationError()
            } catch PanelStickerDescriptionError.quotaExhausted {
                throw PanelStickerDescriptionError.quotaExhausted
            } catch {
                continue
            }
        }
        throw attempted ? PanelStickerDescriptionError.refused : PanelStickerDescriptionError.unavailable
    }
}
