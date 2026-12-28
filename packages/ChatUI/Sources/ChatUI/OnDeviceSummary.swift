import Foundation
import ChatCore
import InputDataUI
import SwiftSignalKit
import LoomUI
#if canImport(FoundationModels)
@_weakLinked import FoundationModels
#endif

enum OnDeviceSummary {
    enum Failure: Error {
        case unavailable
        case busy
        case generation
    }

    private static let inProgress = Atomic(value: false)

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    static func supports(text: String, copyProtected: Bool, available: Bool, hidden: Bool) -> Bool {
        !copyProtected && available && !hidden && text.count >= 280
    }

    static func summarize(_ text: String) -> Signal<String, Failure> {
        return Signal { subscriber in
            guard !inProgress.swap(true) else { subscriber.putError(.busy); return EmptyDisposable }
            #if canImport(FoundationModels)
            if #available(macOS 26, *), isAvailable {
                let cancelled = Atomic(value: false)
                let task = Task {
                    defer { _ = inProgress.swap(false) }
                    do {
                        try Task.checkCancellation()
                        let session = LanguageModelSession(instructions: "You summarise chat messages. Reply with at most three short sentences, in the same language as the message. Output only the summary, with no introduction and no comments.")
                        let response = try await session.respond(to: text)
                        try Task.checkCancellation()
                        guard !cancelled.with({ $0 }) else { return }
                        subscriber.putNext(response.content)
                        subscriber.putCompletion()
                    } catch {
                        if !cancelled.with({ $0 }) { subscriber.putError(.generation) }
                    }
                }
                return ActionDisposable {
                    _ = cancelled.swap(true)
                    task.cancel()
                }
            }
            #endif
            _ = inProgress.swap(false)
            subscriber.putError(.unavailable)
            return EmptyDisposable
        }
    }

    static func present(text: String, interaction: ChatInteraction, canPresent: @escaping () -> Bool) {
        let context = interaction.interactionContext
        guard canPresent() else { return }
        _ = withLoomSpinner(summarize(text), progress: LoomSpinnerBinding.current, window: context.window).startStandalone(next: { summary in
            DispatchQueue.main.async {
                guard canPresent() else { return }
                let payload = MessageInspectorLoomLibrary.Payload(text: summary, canCopy: { false })
                LoomScreens.open("chat.message.on-device-summary", context: context, native: ["payload": payload], presentation: .modal)
            }
        }, error: { error in
            DispatchQueue.main.async {
                guard canPresent() else { return }
                LoomAppUI.infoAbove(error == .busy ? L.onDeviceSummary.busy : L.onDeviceSummary.failed, for: context.window)
            }
        })
    }
}
