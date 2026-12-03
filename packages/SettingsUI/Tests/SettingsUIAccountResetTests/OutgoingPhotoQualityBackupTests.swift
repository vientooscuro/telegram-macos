import DocumentXPC
import Foundation
import XCTest
@testable import InAppSettings
@testable import SettingsUI

final class OutgoingPhotoQualityBackupTests: XCTestCase {
    func testRoundTripPreservesLegacyAndExplicitPhotoStates() throws {
        let suite = "photo-backup-tests-\(UUID().uuidString)"
        let previous = FastSettings.photoDefaults
        FastSettings.configurePhotoQuality(groupIdentifier: suite, migrate: false)
        defer {
            FastSettings.photoDefaults = previous
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        for level: Int? in [nil, 0, 1, 2] {
            for hd in [false, true] {
                let original = OutgoingPhotoQualityState(level: level, hd: hd)
                FastSettings.outgoingPhotoQualityState = original
                let snapshot = SettingsBackupAdapter.snapshot()
                let settings = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.key.rawValue, $0.value) })
                let backup = DocumentSettingsBackup(settings: settings, unsupported: [], invalid: [], unlistedCount: 0)
                FastSettings.outgoingPhotoQualityState = OutgoingPhotoQualityState(level: 1, hd: !hd)
                let plan = SettingsBackupAdapter.preview(backup)
                XCTAssertEqual(Set(plan.changes.keys), [.macOutgoingPhotoQualityState])
                XCTAssertTrue(SettingsBackupAdapter.apply(plan))
                XCTAssertEqual(FastSettings.outgoingPhotoQualityState.level, level)
                XCTAssertEqual(FastSettings.outgoingPhotoQualityState.hd, hd)
            }
        }
    }

    func testIOSBackupWithoutMacStateAppliesExplicitQuality() {
        let suite = "photo-backup-tests-\(UUID().uuidString)"
        let previous = FastSettings.photoDefaults
        FastSettings.configurePhotoQuality(groupIdentifier: suite, migrate: false)
        defer {
            FastSettings.photoDefaults = previous
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        FastSettings.outgoingPhotoQualityState = OutgoingPhotoQualityState(level: nil, hd: true)
        let backup = DocumentSettingsBackup(settings: ["outgoingPhotoQuality": .integer(2)], unsupported: [], invalid: [], unlistedCount: 0)
        let plan = SettingsBackupAdapter.preview(backup)
        XCTAssertEqual(Set(plan.changes.keys), [.outgoingPhotoQuality])
        XCTAssertTrue(SettingsBackupAdapter.apply(plan))
        XCTAssertEqual(FastSettings.outgoingPhotoQualityState.level, 2)
        XCTAssertFalse(FastSettings.outgoingPhotoQualityState.hd)
    }

    func testBackupWithoutEitherPhotoFieldLeavesStateAlone() {
        let suite = "photo-backup-tests-\(UUID().uuidString)"
        let previous = FastSettings.photoDefaults
        FastSettings.configurePhotoQuality(groupIdentifier: suite, migrate: false)
        defer {
            FastSettings.photoDefaults = previous
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        FastSettings.outgoingPhotoQualityState = OutgoingPhotoQualityState(level: nil, hd: true)
        let backup = DocumentSettingsBackup(settings: [:], unsupported: [], invalid: [], unlistedCount: 0)
        let plan = SettingsBackupAdapter.preview(backup)
        XCTAssertTrue(plan.changes.isEmpty)
        XCTAssertTrue(SettingsBackupAdapter.apply(plan))
        XCTAssertNil(FastSettings.outgoingPhotoQualityState.level)
        XCTAssertTrue(FastSettings.outgoingPhotoQualityState.hd)
    }

    func testBackupRetainsExplicitLegacyFalse() {
        let suite = "photo-backup-tests-\(UUID().uuidString)"
        let previous = FastSettings.photoDefaults
        FastSettings.configurePhotoQuality(groupIdentifier: suite, migrate: false)
        defer {
            FastSettings.photoDefaults = previous
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        FastSettings.outgoingPhotoQualityState = OutgoingPhotoQualityState(level: nil, hd: false, legacyPhotoSettingPresent: true)
        let snapshot = SettingsBackupAdapter.snapshot()
        let settings = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.key.rawValue, $0.value) })
        let backup = DocumentSettingsBackup(settings: settings, unsupported: [], invalid: [], unlistedCount: 0)
        FastSettings.outgoingPhotoQualityState = OutgoingPhotoQualityState(level: 1, hd: true)
        XCTAssertTrue(SettingsBackupAdapter.apply(SettingsBackupAdapter.preview(backup)))
        let restored = FastSettings.outgoingPhotoQualityState
        XCTAssertNil(restored.level)
        XCTAssertFalse(restored.hd)
        XCTAssertTrue(restored.legacyPhotoSettingPresent)
        let encoding = OutgoingPhotoQualityPolicy.resolve(level: restored.level, hd: restored.hd, thermallyStressed: false)
        XCTAssertEqual(encoding.jpegQuality, 0.75)
    }

    func testChoosingPhotoQualityClearsExistingHDOverride() {
        let suite = "photo-backup-tests-\(UUID().uuidString)"
        let previous = FastSettings.photoDefaults
        FastSettings.configurePhotoQuality(groupIdentifier: suite, migrate: false)
        defer {
            FastSettings.photoDefaults = previous
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        for level in [0, 1, 2] {
            FastSettings.outgoingPhotoQualityState = OutgoingPhotoQualityState(level: nil, hd: true)
            FastSettings.outgoingPhotoQuality = level
            XCTAssertEqual(FastSettings.outgoingPhotoQualityState.level, level)
            XCTAssertFalse(FastSettings.sendLargePhotos)
        }
    }
}
