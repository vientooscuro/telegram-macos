import Foundation
import Localization

enum L {
    enum stickerPack {
        static var previewModalControllerEditNameTitle: String { Localization.translate(key: "StickerPack.PreviewModalController.EditNameTitle", hash: 0xfb9a048e06db7e40) }
    }

    enum stickers {
        static var semanticDeleteRecoveryDone: String { Localization.translate(key: "Stickers.Semantic.DeleteRecoveryDone", hash: 0xc21db1b73969cb85) }
        static var semanticDeleteRecoveryFailed: String { Localization.translate(key: "Stickers.Semantic.DeleteRecoveryFailed", hash: 0x34620b1aa69efda6) }
        static func semanticExportComplete(_ p1: String, _ p2: String, _ p3: String) -> String { Localization.translate(key: "Stickers.Semantic.ExportComplete", hash: 0x2d7eefd3c3afc7dd, [p1, p2, p3]) }
        static var semanticExportConflict: String { Localization.translate(key: "Stickers.Semantic.ExportConflict", hash: 0xd10dfb0339f6d2cd) }
        static var semanticExportFailed: String { Localization.translate(key: "Stickers.Semantic.ExportFailed", hash: 0xdfe6ecd601735d43) }
        static var semanticExportLimit: String { Localization.translate(key: "Stickers.Semantic.ExportLimit", hash: 0x6f0b93ae8bba568e) }
        static var semanticImportFailed: String { Localization.translate(key: "Stickers.Semantic.ImportFailed", hash: 0x9397fff74d300b0a) }
        static var semanticImported: String { Localization.translate(key: "Stickers.Semantic.Imported", hash: 0xc5bd94dc8a8f046d) }
        static var semanticJSONLAutoCompleted: String { Localization.translate(key: "Stickers.Semantic.JSONLAutoCompleted", hash: 0xd5a13edd85a927d9) }
        static func semanticJSONLAutoCounts(_ p1: String, _ p2: String, _ p3: String) -> String { Localization.translate(key: "Stickers.Semantic.JSONLAutoCounts", hash: 0xeba51b0c43db8a35, [p1, p2, p3]) }
        static var semanticJSONLAutoFailed: String { Localization.translate(key: "Stickers.Semantic.JSONLAutoFailed", hash: 0x84a3fb4c6ae05680) }
        static var semanticJSONLAutoInterrupted: String { Localization.translate(key: "Stickers.Semantic.JSONLAutoInterrupted", hash: 0x244b00574014f126) }
        static var semanticJSONLAutoModelUnavailable: String { Localization.translate(key: "Stickers.Semantic.JSONLAutoModelUnavailable", hash: 0x83d161575a5e980f) }
        static var semanticJSONLAutoNoMatches: String { Localization.translate(key: "Stickers.Semantic.JSONLAutoNoMatches", hash: 0x93c24f431a55cdd1) }
        static var semanticJSONLAutoRunning: String { Localization.translate(key: "Stickers.Semantic.JSONLAutoRunning", hash: 0xb296a94f8a974cf2) }
        static func semanticJSONLAutoStatus(_ p1: String, _ p2: String) -> String { Localization.translate(key: "Stickers.Semantic.JSONLAutoStatus", hash: 0xc7ee4ce7bdf2f66b, [p1, p2]) }
        static var semanticJSONLAutoUncertain: String { Localization.translate(key: "Stickers.Semantic.JSONLAutoUncertain", hash: 0x3606eeb3728094b2) }
        static var semanticJSONLAutoWaiting: String { Localization.translate(key: "Stickers.Semantic.JSONLAutoWaiting", hash: 0x93523c77532b8016) }
        static var semanticJSONLFailed: String { Localization.translate(key: "Stickers.Semantic.JSONLFailed", hash: 0xd5e6979a11b91848) }
        static func semanticJSONLImported(_ p1: String, _ p2: String, _ p3: String) -> String { Localization.translate(key: "Stickers.Semantic.JSONLImported", hash: 0x24997a4aa3a7b300, [p1, p2, p3]) }
        static func semanticJSONLModelUnavailable(_ p1: String) -> String { Localization.translate(key: "Stickers.Semantic.JSONLModelUnavailable", hash: 0x06ac4bccd3709187, [p1]) }
        static func semanticJSONLPartial(_ p1: String) -> String { Localization.translate(key: "Stickers.Semantic.JSONLPartial", hash: 0xf9ce9ad36dff1cf5, [p1]) }
        static var semanticJSONLResultEmpty: String { Localization.translate(key: "Stickers.Semantic.JSONLResultEmpty", hash: 0x77f84465df9b309a) }
        static var semanticJSONLResultSaveFailed: String { Localization.translate(key: "Stickers.Semantic.JSONLResultSaveFailed", hash: 0xd5857d24d945be13) }
        static var semanticJSONLTruncated: String { Localization.translate(key: "Stickers.Semantic.JSONLTruncated", hash: 0x8765de989b7d7238) }
        static func semanticJSONLUncertain(_ p1: String) -> String { Localization.translate(key: "Stickers.Semantic.JSONLUncertain", hash: 0x74937f2d82d4fadd, [p1]) }
        static var semanticRebuildBackupLimit: String { Localization.translate(key: "Stickers.Semantic.RebuildBackupLimit", hash: 0x7b2df2f8b816e869) }
        static var semanticRebuildFailed: String { Localization.translate(key: "Stickers.Semantic.RebuildFailed", hash: 0xb33a23bbea5f6833) }
        static var semanticRebuildStarted: String { Localization.translate(key: "Stickers.Semantic.RebuildStarted", hash: 0x5cf362b61569fd75) }
        static var semanticRestoreFailed: String { Localization.translate(key: "Stickers.Semantic.RestoreFailed", hash: 0x2b8ee18b3d8ff7a1) }
        static var semanticRestoreImport: String { Localization.translate(key: "Stickers.Semantic.RestoreImport", hash: 0x358d7ab641b04429) }
        static func semanticRestoreVersion(_ p1: String) -> String { Localization.translate(key: "Stickers.Semantic.RestoreVersion", hash: 0xe9b261de0f9619f1, [p1]) }
        static var semanticRestored: String { Localization.translate(key: "Stickers.Semantic.Restored", hash: 0x7224cae27a682d13) }
    }
}
