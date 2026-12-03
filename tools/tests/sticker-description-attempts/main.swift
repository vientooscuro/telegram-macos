import Foundation

enum SyntheticError: Error { case refused }

@main
struct Test {
    static func main() async throws {
        precondition(PanelStickerDescriptionAvailabilityPolicy.localModel(tagging: .modelNotReady, general: .appleIntelligenceNotEnabled) == .appleIntelligenceNotEnabled)
        precondition(PanelStickerDescriptionAvailabilityPolicy.localModel(tagging: .available, general: .deviceNotEligible) == .available)
        precondition(PanelStickerDescriptionAvailabilityPolicy.localModel(tagging: .modelNotReady, general: .available) == .available)
        var attempts: [Int] = []
        let result = try await PanelStickerDescriptionAttempts.run([1, 2]) { candidate in
            attempts.append(candidate)
            if candidate == 1 { throw SyntheticError.refused }
            return "ok"
        }
        precondition(result.0 == 2 && result.1 == "ok" && attempts == [1, 2])

        attempts = []
        do {
            let _: (Int, String) = try await PanelStickerDescriptionAttempts.run([1, 2]) { candidate in
                attempts.append(candidate)
                throw PanelStickerDescriptionError.quotaExhausted
            }
            fatalError("quota failure was ignored")
        } catch PanelStickerDescriptionError.quotaExhausted {}
        precondition(attempts == [1])

        let task = Task {
            try await PanelStickerDescriptionAttempts.run([1, 2]) { candidate -> Int in
                if candidate == 1 { throw CancellationError() }
                fatalError("cancellation attempted another candidate")
            }
        }
        do {
            _ = try await task.value
            fatalError("cancellation was ignored")
        } catch is CancellationError {}

        let cancelledBeforeAttempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PanelStickerDescriptionAttempts.run([1]) { _ -> Int in
                fatalError("a cancelled task started a model")
            }
        }
        do {
            _ = try await cancelledBeforeAttempt.value
            fatalError("preexisting cancellation was ignored")
        } catch is CancellationError {}

        print("sticker description attempts checks passed")
    }
}
