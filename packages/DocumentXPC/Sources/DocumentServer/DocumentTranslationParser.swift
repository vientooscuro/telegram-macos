import DocumentXPC
import Foundation

enum DocumentTranslationParser {
    private struct TextBatch: Decodable {
        struct Entry: Decodable {
            let text: String
        }

        let translations: [Entry]
    }

    static func parse(_ data: Data, kind: DocumentNativeKind) -> Data? {
        guard !data.isEmpty, data.count <= DocumentTranslationResult.maximumInputBytes else { return nil }
        let texts: [String]
        switch kind {
        case .googleTranslation:
            guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
                  let segments = root.first as? [[Any]] else { return nil }
            texts = [segments.compactMap { $0.first as? String }.joined()]
        case .deeplTranslation, .yandexTranslation:
            guard let batch = try? JSONDecoder().decode(TextBatch.self, from: data) else { return nil }
            texts = batch.translations.map(\.text)
        default:
            return nil
        }
        let result = DocumentTranslationResult(texts: texts)
        return result.isValid ? DocumentWire.encode(result) : nil
    }
}
