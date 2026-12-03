import AppKit
import Foundation
import Photos
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramMedia
import TelegramMediaUtils
import TGUIKit

enum StickerPhotosAction {
    static func save(file: TelegramMediaFile, message: Message, context: any AccountContextProtocol) {
        if #available(macOS 11, *) {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                DispatchQueue.main.async {
                    guard status == .authorized else {
                        showModalText(for: context.window, text: L.stickerExport.failed)
                        return
                    }
                    export(file: file, message: message, context: context) { output in
                        importIntoPhotos(output, context: context)
                    }
                }
            }
        } else {
            export(file: file, message: message, context: context) { output in
                saveToFile(output, context: context)
            }
        }
    }

    private static func export(file: TelegramMediaFile, message: Message, context: any AccountContextProtocol,
                               completion: @escaping (StickerImageExport) -> Void) {
        let mediaBox = context.account.postbox.mediaBox
        let source = Signal<MediaResourceData?, NoError> { subscriber in
            let subscriptions = DisposableSet()
            subscriptions.add((mediaBox.resourceData(file.resource, option: .incremental(waitUntilFetchStatus: false))
            |> take(1)).start(next: { initial in
                if initial.complete {
                    subscriber.putNext(initial)
                    subscriber.putCompletion()
                } else {
                    subscriptions.add((mediaBox.resourceData(file.resource)
                    |> filter(\.complete)
                    |> take(1)).start(next: { data in
                        subscriber.putNext(data)
                        subscriber.putCompletion()
                    }))
                    subscriptions.add(messageMediaFileInteractiveFetched(context: context, messageId: message.id,
                                                                         messageReference: MessageReference(message), file: file,
                                                                         userInitiated: true).start())
                }
            }))
            return subscriptions
        }
        |> timeout(120, queue: .mainQueue(), alternate: .single(nil))
        |> mapToSignal { data -> Signal<StickerImageExport?, NoError> in
            guard let data else { return .single(nil) }
            return StickerImageExport.create(from: data, file: file)
        }

        _ = showModalProgress(signal: source, for: context.window).startStandalone(next: { output in
            DispatchQueue.main.async {
                if let output {
                    completion(output)
                } else {
                    showModalText(for: context.window, text: L.stickerExport.failed)
                }
            }
        })
    }

    @available(macOS 11, *)
    private static func importIntoPhotos(_ output: StickerImageExport, context: any AccountContextProtocol) {
        PHPhotoLibrary.shared().performChanges({
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = "Sticker.\(output.url.pathExtension)"
            options.uniformTypeIdentifier = output.uniformTypeIdentifier
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: output.url, options: options)
        }, completionHandler: { success, _ in
            withExtendedLifetime(output) {
                DispatchQueue.main.async {
                    showModalText(for: context.window, text: success ? L.stickerExport.saved : L.stickerExport.failed)
                }
            }
        })
    }

    private static func saveToFile(_ output: StickerImageExport, context: any AccountContextProtocol) {
        let panel = NSSavePanel()
        panel.allowedFileTypes = [output.url.pathExtension]
        panel.nameFieldStringValue = "Sticker.\(output.url.pathExtension)"
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let success: Bool
                do {
                    let data = try Data(contentsOf: output.url, options: .mappedIfSafe)
                    try data.write(to: destination, options: .atomic)
                    success = true
                } catch {
                    success = false
                }
                DispatchQueue.main.async {
                    showModalText(for: context.window, text: success ? L.stickerExport.saved : L.stickerExport.failed)
                }
            }
        }
    }
}
