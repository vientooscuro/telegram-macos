import CoreGraphics
import Foundation
import StickerSemanticIndex

#if canImport(FoundationModels)
import FoundationModels
#endif

enum PanelStickerDescriptionAvailability: Equatable {
    case available(PanelStickerDescriptionBackend)
    case unsupportedSystem
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
}

enum PanelStickerDescriptionBackend: Equatable {
    case onDevice
    case privateCloudCompute
}

protocol PanelStickerDescriptionProvider {
    var availability: PanelStickerDescriptionAvailability { get }
    func describe(image: CGImage, primaryLanguage: String) async throws -> StickerDescription
}

enum PanelStickerDescriptionProviderFactory {
    static func make() -> any PanelStickerDescriptionProvider {
        #if canImport(FoundationModels)
        if #available(macOS 27.0, *) {
            return PanelFoundationStickerDescriptionProvider()
        }
        #endif
        return PanelUnavailableStickerDescriptionProvider()
    }
}

private struct PanelUnavailableStickerDescriptionProvider: PanelStickerDescriptionProvider {
    var availability: PanelStickerDescriptionAvailability { .unsupportedSystem }

    func describe(image: CGImage, primaryLanguage: String) async throws -> StickerDescription {
        throw PanelStickerDescriptionError.unavailable
    }
}

#if canImport(FoundationModels)
@available(macOS 27.0, *)
@Generable
private struct PanelGeneratedStickerDescription {
    @Guide(description: "One short sentence naming what is drawn, its subject and its mood, in the requested language. Empty string if that language cannot be written.")
    var captionPrimary: String

    @Guide(description: "The same one-sentence description in English.")
    var captionEnglish: String

    @Guide(description: "Three to eight single lowercase keywords covering subject, mood and action, in both the requested language and English.")
    var tags: [String]

    @Guide(description: "True when the image contains written words.")
    var hasText: Bool
}

@available(macOS 27.0, *)
private final class PanelFoundationStickerDescriptionProvider: PanelStickerDescriptionProvider {
    private var workingCandidate: String?

    var availability: PanelStickerDescriptionAvailability {
        let tagging = SystemLanguageModel(useCase: .contentTagging)
        func local(_ availability: SystemLanguageModel.Availability) -> PanelStickerLocalAvailability {
            switch availability {
            case .available: return .available
            case let .unavailable(reason):
            switch reason {
                case .deviceNotEligible: return .deviceNotEligible
                case .appleIntelligenceNotEnabled: return .appleIntelligenceNotEnabled
                case .modelNotReady: return .modelNotReady
                @unknown default: return .modelNotReady
                }
            @unknown default: return .modelNotReady
            }
        }
        switch PanelStickerDescriptionAvailabilityPolicy.localModel(tagging: local(tagging.availability), general: local(SystemLanguageModel.default.availability)) {
        case .available: return .available(.onDevice)
        case .deviceNotEligible: return .deviceNotEligible
        case .appleIntelligenceNotEnabled: return .appleIntelligenceNotEnabled
        case .modelNotReady: return .modelNotReady
        }
    }

    func describe(image: CGImage, primaryLanguage: String) async throws -> StickerDescription {
        guard case .available = availability else { throw PanelStickerDescriptionError.unavailable }
        let languageName = Locale(identifier: "en_US").localizedString(forLanguageCode: primaryLanguage) ?? primaryLanguage
        var candidates: [(String, SystemLanguageModel)] = [
            ("general", .default),
            ("contentTagging", SystemLanguageModel(useCase: .contentTagging))
        ]
        if let workingCandidate {
            candidates.sort { $0.0 == workingCandidate && $1.0 != workingCandidate }
        }
        candidates = candidates.filter { _, model in
            if case .available = model.availability { return true }
            return false
        }
        let (candidate, description) = try await PanelStickerDescriptionAttempts.run(candidates) { _, model in
            do {
                let session = LanguageModelSession(model: model, instructions: """
                You label sticker images for a personal search index. Describe only what is visibly drawn: the \
                subject, its expression and what it is doing. Do not speculate about context or intent, and \
                do not mention that this is a sticker.
                """)
                let response = try await session.respond(
                    to: Prompt {
                        "Describe this sticker. The requested language is \(languageName)."
                        Attachment(image)
                    },
                    generating: PanelGeneratedStickerDescription.self,
                    options: GenerationOptions(temperature: 0.0)
                )
                let content = response.content
                return StickerDescription(
                    captionPrimary: content.captionPrimary.trimmingCharacters(in: .whitespacesAndNewlines),
                    captionEnglish: content.captionEnglish.trimmingCharacters(in: .whitespacesAndNewlines),
                    tags: content.tags.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                    hasText: content.hasText
                )
            } catch PrivateCloudComputeLanguageModel.Error.quotaLimitReached(_) {
                throw PanelStickerDescriptionError.quotaExhausted
            }
        }
        workingCandidate = candidate.0
        return description
    }
}
#endif
