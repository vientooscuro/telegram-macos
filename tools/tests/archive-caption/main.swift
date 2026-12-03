import Foundation

func record(_ text: String, synthetic: Bool = false) -> MessageSavingRecord {
    MessageSavingRecord(id: "id", accountPeerId: 1, peerId: 2, messageId: 3, namespace: 0, date: 4,
                        authorId: nil, authorName: "", text: text, kind: .deleted, savedAt: 5, topicId: 0,
                        mediaKind: .photo, isSyntheticText: synthetic)
}

precondition(restoredText(record("[Photo]"), hasMedia: true) == "[Photo]", "legacy photo caption must be preserved")
precondition(restoredText(record("[Photo]", synthetic: true), hasMedia: true) == "", "synthetic text should be removed with media")
precondition(restoredText(record("[Photo]", synthetic: true), hasMedia: false) == "[Photo]", "synthetic text must remain without media")
precondition(isRestoredPlaceholder(record("[Photo]", synthetic: true), hasMedia: false), "pending synthetic media must retain placeholder provenance")
precondition(staysPlaceholderAfterSameEvent(record("[Photo]", synthetic: true)), "reimport before media must retain placeholder provenance")
precondition(!isRestoredPlaceholder(record("[Photo]"), hasMedia: false), "real legacy captions are not placeholders")
precondition(!isRestoredPlaceholder(record("[Photo]", synthetic: true), hasMedia: true), "loaded media should clear placeholder provenance")
precondition(restoredText(record("[Video]"), hasMedia: true) == "[Video]")
precondition(restoredText(record("[Sticker]"), hasMedia: true) == "[Sticker]")
let encoded = try JSONEncoder().encode(record("[Photo]", synthetic: true))
let decoded = try JSONDecoder().decode(MessageSavingRecord.self, from: encoded)
precondition(decoded.isSyntheticText)
precondition(decoded.withMediaPath("media").isSyntheticText)
let legacy = try JSONEncoder().encode(record("[Photo]"))
precondition(!String(decoding: legacy, as: UTF8.self).contains("isSyntheticText"))
let decodedLegacy = try JSONDecoder().decode(MessageSavingRecord.self, from: legacy)
precondition(!decodedLegacy.isSyntheticText)
print("archive caption tests passed")
