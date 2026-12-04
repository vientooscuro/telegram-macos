import Foundation
import IOSurface
import OCR
import TGPassportMRZ
import libphonenumber
import DocumentXPC
import DocumentNative

public enum DocumentNativeParser {
    private static let phoneNumberUtility = NBPhoneNumberUtil()
    private static let contactPhoneFormatter = DocumentContactPhoneFormatter { formatPhone($0)?.formatted }
    public static func parse(data: Data, kind: Int32, surface: IOSurface?) -> Data? {
        switch DocumentNativeKind(rawValue: kind) {
        case .contact:
            return parseContact(data).flatMap { DocumentWire.encode($0) }
        case .passport:
            guard data.count <= DocumentLimits.maximumInputBytes, let surface, let image = DocumentSurfaceImage.make(surface) else { return nil }
            let passport = recognizeMRZ(image, nil, data).flatMap { parsePassportText($0) }
            return DocumentWire.encode(DocumentPassportResult(passport: passport))
        case .phone:
            guard data.count <= 16384, let source = String(data: data, encoding: .utf8) else { return nil }
            return formatPhone(source).flatMap { DocumentWire.encode($0) }
        case .favicon:
            guard let input = DocumentWire.decode(DocumentFaviconInput.self, data: data), input.isValid else { return nil }
            return DocumentParser.renderFavicon(input).flatMap { DocumentWire.encode($0) }
        case .sizedImage:
            guard let input = DocumentWire.decode(DocumentFaviconInput.self, data: data), input.isValid, input.size.width >= 1, input.size.height >= 1 else { return nil }
            return DocumentParser.renderFavicon(input, imageSize: input.size).flatMap { DocumentWire.encode($0) }
        case .wallpaper:
            guard let input = DocumentWire.decode(DocumentWallpaperInput.self, data: data), input.isValid else { return nil }
            return DocumentParser.wallpaperSVG(input).flatMap { DocumentWire.encode($0) }
        case .preparedSVG:
            guard let input = DocumentWire.decode(DocumentFaviconInput.self, data: data) else { return nil }
            return DocumentParser.preparedSVG(input).flatMap { DocumentWire.encode($0) }
        case .receivedPDFPreview:
            return DocumentParser.renderReceivedPDFPreviewReply(data: data)
        case .boundedImage:
            guard let input = DocumentWire.decode(DocumentFaviconInput.self, data: data) else { return nil }
            return DocumentParser.renderBoundedReply(input)
        case .relayArchive:
            guard surface == nil else { return nil }
            return DocumentRelayArchiveParser.parse(data)
        case .relayArchivePeers:
            guard surface == nil else { return nil }
            return DocumentRelayArchivePeersParser.parse(data)
        case .relayArchivePeersError:
            guard surface == nil else { return nil }
            return DocumentRelayArchivePeersErrorParser.parse(data)
        case .relayArchivePeerRetry:
            guard surface == nil else { return nil }
            return DocumentRelayArchivePeerRetryParser.parse(data)
        case .archivePeersSpool:
            guard surface == nil else { return nil }
            return DocumentArchivePeersSpoolParser.parse(data)
        case .archivePeersCheckpoint:
            guard surface == nil else { return nil }
            return DocumentArchivePeersCheckpointParser.parse(data)
        case .relayArchivePeerRetryError:
            guard surface == nil else { return nil }
            return DocumentRelayArchivePeerRetryErrorParser.parse(data)
        case .googleTranslation, .deeplTranslation, .yandexTranslation:
            guard surface == nil, let kind = DocumentNativeKind(rawValue: kind) else { return nil }
            return DocumentTranslationParser.parse(data, kind: kind)
        case .stickerIndex:
            guard surface == nil else { return nil }
            return DocumentStickerIndexParser.parse(data)
        case .stickerShardIndex:
            guard surface == nil else { return nil }
            return DocumentStickerShardParser.parse(data)
        case .stickerShardPart:
            guard surface == nil else { return nil }
            return DocumentStickerShardParser.parsePart(data)
        case .stickerPageManifest:
            guard surface == nil else { return nil }
            return DocumentStickerPageManifestParser.parse(data)
        case .regexFilterList:
            guard surface == nil else { return nil }
            return DocumentRegexFilterParser.parse(data)
        case .savedMessagesBackup:
            guard surface == nil else { return nil }
            return DocumentSavedMessagesBackupParser.parse(data)
        case .settingsBackup:
            guard surface == nil else { return nil }
            return DocumentSettingsBackupParser.parse(data)
        case .relayProvisioning:
            guard surface == nil else { return nil }
            return DocumentRelayProvisioningParser.parse(data)
        case .relayEditHistory:
            guard surface == nil else { return nil }
            return DocumentRelayEditHistoryParser.parse(data)
        case .forkReleases:
            guard surface == nil else { return nil }
            return DocumentForkReleaseParser.parse(data)
        case .socialMediaManifest:
            guard surface == nil, let input = DocumentSocialMediaRequest.decode(data),
                  let result = DocumentWire.encode(DocumentSocialMediaParser.manifest(input)),
                  result.count <= DocumentSocialMediaRequest.maximumReplyBytes else { return nil }
            return result
        case nil:
            return nil
        }
    }

    public static func parseContact(_ data: Data) -> DocumentContact? {
        DocumentContactParser.parse(data, formatPhone: contactPhoneFormatter.format)
    }

    public static func parsePassportText(_ text: String) -> DocumentPassport? {
        guard text.utf16.count <= 1024, let mrz = TGPassportMRZ.parseLines(text.components(separatedBy: "\n")), let birthDate = mrz.birthDate, let expiryDate = mrz.expiryDate else { return nil }
        let result = DocumentPassport(documentType: mrz.documentType ?? "", issuingCountry: mrz.issuingCountry ?? "", firstName: mrz.firstName ?? "", lastName: mrz.lastName ?? "", documentNumber: mrz.documentNumber ?? "", nationality: mrz.nationality ?? "", birthDate: birthDate, gender: mrz.gender ?? "", expiryDate: expiryDate)
        return result.isValid ? result : nil
    }

    public static func formatPhone(_ source: String) -> DocumentPhone? {
        guard source.utf16.count <= 4096 else { return nil }
        let utility = phoneNumberUtility
        let result: DocumentPhone
        do {
            let number = try utility.parse("+" + source, defaultRegion: nil)
            result = DocumentPhone(formatted: try utility.format(number, numberFormat: .INTERNATIONAL))
        } catch {
            result = DocumentPhone(formatted: source)
        }
        return result.isValid ? result : nil
    }
}
