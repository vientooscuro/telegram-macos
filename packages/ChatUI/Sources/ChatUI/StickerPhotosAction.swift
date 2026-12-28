import InputDataUI
import LoomUI
import PlatformServices
import Foundation
#if canImport(Photos)
import Photos
#endif
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramMedia

enum StickerPhotosAction {
    static func save(file: TelegramMediaFile, message: Message, context: any AccountContextProtocol) {
        #if canImport(Photos)
        if #available(macOS 11, *) {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                DispatchQueue.main.async {
                    guard status == .authorized else {
                        LoomAppUI.infoAbove(L.stickerExport.failed, for: context.window)
                        return
                    }
                    export(file: file, message: message, context: context) { output in
                        importIntoPhotos(output, context: context)
                    }
                }
            }
            return
        }
        #endif
        export(file: file, message: message, context: context) { output in
            saveToFile(output, context: context)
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

        _ = withLoomSpinner(source, progress: LoomSpinnerBinding.current, window: context.window).startStandalone(next: { output in
            DispatchQueue.main.async {
                if let output {
                    completion(output)
                } else {
                    LoomAppUI.infoAbove(L.stickerExport.failed, for: context.window)
                }
            }
        })
    }

    #if canImport(Photos)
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
                    LoomAppUI.infoAbove(success ? L.stickerExport.saved : L.stickerExport.failed, for: context.window)
                }
            }
        })
    }
    #endif

    private static func saveToFile(_ output: StickerImageExport, context: any AccountContextProtocol) {
        let panel = PlatformSavePanelRequest(nameFieldStringValue: "Sticker.\(output.url.pathExtension)", allowedFileExtensions: [output.url.pathExtension])
        Platform.current.filePanels.save(panel, host: .sheet(window: context.window)) { response in
            guard let destination = response.value else { return }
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
                    LoomAppUI.infoAbove(success ? L.stickerExport.saved : L.stickerExport.failed, for: context.window)
                }
            }
        }
    }
}
