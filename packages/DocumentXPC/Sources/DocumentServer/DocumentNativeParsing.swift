import DocumentXPC
import Foundation

public enum DocumentNativeParser {
    public static func parse(data: Data, kind: Int32, surface: DocumentSurface?) -> Data? {
        guard surface == nil, let kind = DocumentNativeKind(rawValue: kind),
              !data.isEmpty, data.count <= kind.maximumBytes else { return nil }
        switch kind {
        case .relayArchive:
            return DocumentRelayArchiveParser.parse(data)
        case .relayArchivePeers:
            return DocumentRelayArchivePeersParser.parse(data)
        case .relayArchivePeersError:
            return DocumentRelayArchivePeersErrorParser.parse(data)
        case .relayArchivePeerRetry:
            return DocumentRelayArchivePeerRetryParser.parse(data)
        case .archivePeersSpool:
            return DocumentArchivePeersSpoolParser.parse(data)
        case .archivePeersCheckpoint:
            return DocumentArchivePeersCheckpointParser.parse(data)
        case .relayArchivePeerRetryError:
            return DocumentRelayArchivePeerRetryErrorParser.parse(data)
        case .googleTranslation, .deeplTranslation, .yandexTranslation:
            return DocumentTranslationParser.parse(data, kind: kind)
        case .stickerIndex:
            return DocumentStickerIndexParser.parse(data)
        case .stickerShardIndex:
            return DocumentStickerShardParser.parse(data)
        case .stickerShardPart:
            return DocumentStickerShardParser.parsePart(data)
        case .stickerPageManifest:
            return DocumentStickerPageManifestParser.parse(data)
        case .regexFilterList:
            return DocumentRegexFilterParser.parse(data)
        case .savedMessagesBackup:
            return DocumentSavedMessagesBackupParser.parse(data)
        case .settingsBackup:
            return DocumentSettingsBackupParser.parse(data)
        case .relayProvisioning:
            return DocumentRelayProvisioningParser.parse(data)
        case .relayEditHistory:
            return DocumentRelayEditHistoryParser.parse(data)
        case .forkReleases:
            return DocumentForkReleaseParser.parse(data)
        case .socialMediaManifest:
            guard let input = DocumentSocialMediaRequest.decode(data),
                  let result = DocumentWire.encode(DocumentSocialMediaParser.manifest(input)),
                  result.count <= DocumentSocialMediaRequest.maximumReplyBytes else { return nil }
            return result
        default: return nil
        }
    }
}
