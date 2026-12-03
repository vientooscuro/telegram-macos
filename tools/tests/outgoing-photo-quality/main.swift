import Foundation

if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "migration-restart" {
    guard let source = UserDefaults(suiteName: CommandLine.arguments[2]),
          let destination = UserDefaults(suiteName: CommandLine.arguments[3]) else { fatalError("suite unavailable") }
    OutgoingPhotoQualityMigration.migrate(source: source, destination: destination)
    precondition(destination.integer(forKey: "outgoingPhotoQuality") == 1)
    precondition(!destination.bool(forKey: "kPhotoSize"))
    exit(0)
}

func expect(_ quality: Int?, _ hd: Bool, _ stressed: Bool, _ dimension: Double, _ jpeg: Double) {
    let result = OutgoingPhotoQualityPolicy.resolve(level: quality, hd: hd, thermallyStressed: stressed)
    precondition(result.dimension == dimension && abs(result.jpegQuality - jpeg) < 0.0001)
}

expect(nil, false, false, 1280, 0.75)
expect(nil, true, false, 2560, 0.75)
expect(nil, false, true, 1280, 0.75)
expect(nil, true, true, 2560, 0.75)
expect(0, false, false, 1280, 0.6)
expect(1, false, false, 1920, 0.75)
expect(2, false, false, 1920, 0.85)
expect(0, true, false, 1920, 0.85)
expect(2, false, true, 1280, 0.6)
expect(0, true, true, 1280, 0.6)

let explicitLegacy = OutgoingPhotoQualityState(level: nil, hd: false, legacyPhotoSettingPresent: true)
precondition(explicitLegacy.backupValue == 8)
precondition(OutgoingPhotoQualityState(backupValue: 8)?.legacyPhotoSettingPresent == true)
let legacyNormal = OutgoingPhotoQualityPolicy.resolve(level: nil, hd: false, thermallyStressed: false)
precondition(legacyNormal.dimension == 1280 && legacyNormal.jpegQuality == 0.75)
let legacyShare = OutgoingPhotoQualityPolicy.resolve(level: nil, hd: true, thermallyStressed: false, shareExtension: true)
precondition(legacyShare.dimension == 1280 && legacyShare.jpegQuality == 0.83)
let legacyShareWithoutKey = OutgoingPhotoQualityPolicy.resolve(level: nil, hd: false, thermallyStressed: false, shareExtension: true)
precondition(legacyShareWithoutKey.dimension == 1280 && legacyShareWithoutKey.jpegQuality == 0.83)
let selected = OutgoingPhotoQualityState(level: 2, hd: true).selecting(level: 1)
precondition(selected.level == 1 && !selected.hd)
let selectedQuality = OutgoingPhotoQualityPolicy.resolve(level: selected.level, hd: selected.hd, thermallyStressed: false)
precondition(selectedQuality.dimension == 1920 && selectedQuality.jpegQuality == 0.75)

for level: Int? in [nil, 0, 1, 2] {
    for hd in [false, true] {
        let state = OutgoingPhotoQualityState(level: level, hd: hd)
        let restored = OutgoingPhotoQualityState(backupValue: state.backupValue)
        precondition(restored?.level == level && restored?.hd == hd)
        let before = OutgoingPhotoQualityPolicy.resolve(level: state.level, hd: state.hd, thermallyStressed: false)
        let after = OutgoingPhotoQualityPolicy.resolve(level: restored?.level, hd: restored?.hd ?? false, thermallyStressed: false)
        precondition(before.dimension == after.dimension && before.jpegQuality == after.jpegQuality)
    }
}
precondition(OutgoingPhotoQualityState(backupValue: -1) == nil)
precondition(OutgoingPhotoQualityState(backupValue: 9) == nil)

let sourceName = "photo-migration-source-\(UUID().uuidString)"
let destinationName = "photo-migration-target-\(UUID().uuidString)"
guard let source = UserDefaults(suiteName: sourceName), let destination = UserDefaults(suiteName: destinationName) else { fatalError("suite unavailable") }
defer {
    source.removePersistentDomain(forName: sourceName)
    destination.removePersistentDomain(forName: destinationName)
}
source.set(true, forKey: "kPhotoSize")
OutgoingPhotoQualityMigration.migrate(source: source, destination: destination)
precondition(destination.bool(forKey: "kPhotoSize"))
destination.set(1, forKey: "outgoingPhotoQuality")
destination.removeObject(forKey: "kPhotoSize")
destination.synchronize()
source.synchronize()
let restartedProcess = Process()
restartedProcess.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
restartedProcess.arguments = ["migration-restart", sourceName, destinationName]
try restartedProcess.run()
restartedProcess.waitUntilExit()
precondition(restartedProcess.terminationStatus == 0)

let existingName = "photo-migration-existing-\(UUID().uuidString)"
guard let existing = UserDefaults(suiteName: existingName) else { fatalError("suite unavailable") }
defer { existing.removePersistentDomain(forName: existingName) }
existing.set(0, forKey: "outgoingPhotoQuality")
OutgoingPhotoQualityMigration.migrate(source: source, destination: existing)
precondition(!existing.bool(forKey: "kPhotoSize"))
print("Outgoing photo quality policy passed")
