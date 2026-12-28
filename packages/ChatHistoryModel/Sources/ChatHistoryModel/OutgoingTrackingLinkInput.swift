import ChatInputText

extension ChatTextInputState {
    func removingTrackingLinks() -> ChatTextInputState {
        var codeRanges: [Range<Int>] = []
        var hiddenLinks: [Range<Int>: String] = [:]
        for attribute in attributes {
            switch attribute {
            case let .pre(range, _), let .code(range):
                codeRanges.append(range)
            case let .url(range, url):
                hiddenLinks[range] = url
            default:
                break
            }
        }
        guard let result = OutgoingTrackingLinks.clean(inputText, codeRanges: codeRanges, hiddenLinks: hiddenLinks) else {
            return self
        }
        let projectedAttributes: [ChatTextInputAttribute] = attributes.compactMap { attribute in
            let newRange = result.project(attribute.range)
            guard !newRange.isEmpty else { return nil }
            if case let .url(range, _) = attribute, let cleanURL = result.hiddenLinks[range] {
                return .url(newRange, cleanURL)
            }
            return attribute.updateRange(newRange)
        }
        return ChatTextInputState(inputText: result.text, selectionRange: result.project(selectionRange), attributes: projectedAttributes)
    }
}
