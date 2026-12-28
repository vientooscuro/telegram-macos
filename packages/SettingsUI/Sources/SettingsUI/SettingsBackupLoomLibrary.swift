import InputDataUI
import Foundation
import PlatformServices
import DocumentXPC
import LoomCore
import LoomTelegram
import SwiftSignalKit
import TelegramContext

final class SettingsBackupLoomLibrary: LoomBoundLibrary {
    private let libraries: LoomLibraries
    init?(_ arguments: LoomScreenArguments) {
        guard let context = arguments.context else { return nil }
        libraries = Self.make(context: context)
    }
    func bind(_ screen: inout LoomScreenConfiguration) { screen.libraries = screen.libraries?.merged(with: libraries) ?? libraries }

    static func make(context: any AccountContextProtocol) -> LoomLibraries {
        let session = Session(context: context)
        let libraries = LoomLibraries([LoomTelegramLibraries.library("settingsBackup")])
        libraries.implementSource("settingsBackup.state") { _, _, update in
            let subscription = session.state.get().start(next: update)
            return { subscription.dispose() }
        }
        libraries.implementAction("settingsBackup.perform") { args, _ in
            switch args.first?.asString {
            case "export": session.exportSettings()
            case "import": session.importSettings()
            case "apply": session.apply()
            case "discard": session.discard()
            default: break
            }
        }
        return libraries
    }

    private final class Session {
        let state = ValuePromise<Value>(.record([:]), ignoreRepeated: true)

        private weak var context: (any AccountContextProtocol)?
        private var plan: SettingsBackupAdapter.Plan?
        private var request: DocumentCancellation?
        private var busy = false

        init(context: any AccountContextProtocol) {
            self.context = context
            publish("idle")
        }

        deinit {
            request?.cancel()
        }

        private var canUseSettings: Bool {
            guard let context else { return false }
            return context.isCurrent && !context.isExternal && !context.isSupport && !context.isFrozen
        }

        func exportSettings() {
            guard let context, canUseSettings, !busy else { return }
            let panel = PlatformSavePanelRequest(nameFieldStringValue: "BananaGram-Settings.json", allowedFileExtensions: ["json"])
            busy = true
            publish("idle")
            Platform.current.filePanels.save(panel, host: .sheet(window: context.window)) { [weak self] response in
                guard let self else { return }
                guard self.canUseSettings, let url = response.value else {
                    self.finish("idle")
                    return
                }
                let values = SettingsBackupAdapter.snapshot()
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    #if os(macOS)
                    let hasAccess = url.startAccessingSecurityScopedResource()
                    defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                    #endif
                    let status: String
                    do {
                        let data = try DocumentSettingsBackup.exportData(values, version: version, build: build)
                        try data.write(to: url, options: .atomic)
                        status = "exported"
                    } catch {
                        status = "writeFailed"
                    }
                    DispatchQueue.main.async { [weak self] in self?.finish(status) }
                }
            }
        }

        func importSettings() {
            guard let context, canUseSettings, !busy else { return }
            let panel = PlatformOpenPanelRequest(allowedFileExtensions: ["json"])
            busy = true
            publish("idle")
            Platform.current.filePanels.open(panel, host: .sheet(window: context.window)) { [weak self] response in
                guard let self else { return }
                guard self.canUseSettings, let url = response.value?.first else {
                    self.finish("idle")
                    return
                }
                self.plan = nil
                self.publish("reading")
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let data = Self.read(url)
                    DispatchQueue.main.async { [weak self] in self?.parse(data) }
                }
            }
        }

        func apply() {
            guard canUseSettings, !busy, let plan, !plan.changes.isEmpty else { return }
            self.plan = nil
            publish(SettingsBackupAdapter.apply(plan) ? "applied" : "changed")
        }

        func discard() {
            guard !busy else { return }
            plan = nil
            publish("idle")
        }

        private func parse(_ data: Data?) {
            guard canUseSettings, let data else {
                finish("readFailed")
                return
            }
            request = DocumentClient.shared.parseSettingsBackup(data) { [weak self] backup in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.canUseSettings, let backup else {
                        self.finish("readFailed")
                        return
                    }
                    self.plan = SettingsBackupAdapter.preview(backup)
                    self.finish("preview")
                }
            }
        }

        private func finish(_ status: String) {
            busy = false
            request = nil
            publish(status)
        }

        private func publish(_ status: String) {
            let changes = settingsBackupPreviewFields(plan.map { Array($0.changes.keys) } ?? [])
            state.set(.record([
                "status": .string(plan != nil && status == "idle" ? "preview" : status),
                "busy": .bool(busy),
                "hasPreview": .bool(plan != nil),
                "count": .int(changes.count),
                "changes": .string(changes.map { field in
                    switch field {
                    case .outgoingPhotoQuality: return L.generalSettings.outgoingPhotoQuality
                    case .accentColorSaturation: return L.generalSettings.peerColorSaturation
                    case .glassBubbles: return L.generalSettings.glassBubbles
                    case .glassBubbleTint: return L.generalSettings.glassBubblesTint
                    case .glassBubbleRimTop: return L.generalSettings.glassBubblesRimTop
                    case .glassBubbleRimSides: return L.generalSettings.glassBubblesRimSides
                    case .glassBubbleRimBottom: return L.generalSettings.glassBubblesRimBottom
                    default: return field.rawValue
                    }
                }.joined(separator: ", ")),
                "unsupportedCount": .int(plan?.unsupported.count ?? 0),
                "unsupported": .string(plan?.unsupported.joined(separator: ", ") ?? ""),
                "invalidCount": .int(plan?.invalid.count ?? 0),
                "invalid": .string(plan?.invalid.joined(separator: ", ") ?? ""),
                "unlistedCount": .int(plan?.unlistedCount ?? 0),
                "translationDisclosure": .bool(plan?.showsTranslationDisclosure ?? false)
            ]))
        }

        private static func read(_ url: URL) -> Data? {
            #if os(macOS)
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            #endif
            guard let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  properties.isRegularFile == true, let size = properties.fileSize,
                  size > 0, size <= DocumentSettingsBackup.maximumInputBytes,
                  let stream = InputStream(url: url) else { return nil }
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 32 * 1024)
            var contents = Data()
            while contents.count <= DocumentSettingsBackup.maximumInputBytes {
                let available = min(buffer.count, DocumentSettingsBackup.maximumInputBytes - contents.count + 1)
                let count = stream.read(&buffer, maxLength: available)
                if count <= 0 { return count == 0 && !contents.isEmpty ? contents : nil }
                contents.append(contentsOf: buffer.prefix(count))
            }
            return nil
        }
    }
}
