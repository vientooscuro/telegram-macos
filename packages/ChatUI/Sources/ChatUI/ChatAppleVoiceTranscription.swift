import ChatHistoryModel
import Foundation
import PlatformServices
import Postbox
@preconcurrency import SwiftSignalKit
import TelegramCore

@available(macOS 10.15, *)
func appleTranscribeVoiceMessage(account: Account, message: Message, file: TelegramMediaFile) -> Signal<LocalVoiceTranscriptionUpdate, NoError> {
    let speech = Platform.current.speech
    return Signal<Bool, NoError> { subscriber in
        speech.requestAuthorization { granted in
            subscriber.putNext(granted)
            subscriber.putCompletion()
        }
        return EmptyDisposable
    }
    |> deliverOnMainQueue
    |> mapToSignal { authorized -> Signal<LocalVoiceTranscriptionUpdate, NoError> in
        guard ChatAppleVoiceTranscriptionPolicy.canRecognize(authorized: authorized) else { return .single(.failed) }
        return voiceTranscriptionPath(account: account, message: message, file: file)
        |> mapToSignal { path -> Signal<LocalVoiceTranscriptionUpdate, NoError> in
            guard let path else { return .single(.failed) }
            return Signal { subscriber in
                let finished = Atomic(value: false)
                let recognition = MetaDisposable()
                let complete: (LocalVoiceTranscriptionUpdate) -> Void = { update in
                    guard !finished.swap(true) else { return }
                    subscriber.putNext(update)
                    subscriber.putCompletion()
                }
                let task = Task.detached(priority: .userInitiated) {
                    guard let pcm = await VoiceTranscriptionDecoder.read(path: path), !pcm.isEmpty, !Task.isCancelled else {
                        return complete(.failed)
                    }
                    DispatchQueue.main.async {
                        guard !finished.with({ $0 }) else { return }
                        speech.makeRecognizer(locale: Locale.current.identifier, requiresOnDevice: false, punctuates: { true }) { recognizer in
                            guard !finished.with({ $0 }), let recognizer else { return complete(.failed) }
                            let request = recognizer.makeTask(sampleRate: 16_000)
                            let queue = DispatchQueue(label: "org.telegram.apple-voice", qos: .userInitiated)
                            var parts: [String] = []
                            request.start { event in
                                switch event {
                                case let .transcript(text, _, true) where !text.isEmpty:
                                    parts.append(text)
                                case let .ended(reason):
                                    guard reason != .failed, !parts.isEmpty else { return complete(.failed) }
                                    complete(.complete(LocalVoiceTranscript(resourceId: file.resource.id.stringRepresentation, text: parts.joined(separator: " "), words: [])))
                                default: break
                                }
                            }
                            recognition.set(ActionDisposable { queue.async { request.cancel() } })
                            queue.async {
                                for offset in stride(from: 0, to: pcm.count, by: 16_000) {
                                    guard !finished.with({ $0 }) else { return }
                                    request.append(Array(pcm[offset ..< min(offset + 16_000, pcm.count)]))
                                }
                                request.endAudio()
                            }
                        }
                    }
                }
                return ActionDisposable {
                    _ = finished.swap(true)
                    task.cancel()
                    recognition.dispose()
                }
            }
        }
    }
    |> mapToSignal { update -> Signal<LocalVoiceTranscriptionUpdate, NoError> in
        guard case let .complete(transcript) = update else { return .single(update) }
        guard let entry = CodableEntry(transcript) else { return .single(.failed) }
        let engine = TelegramEngine(account: account).messages
        let store = engine.storeLocallyDerivedData(messageId: message.id, key: LocalVoiceTranscript.derivedDataKey(resourceId: transcript.resourceId), value: entry)
        let index = file.isVoice && (message.audioTranscription?.id ?? 0) == 0
        return (index ? store |> then(engine.storeLocallyTranscribedAudio(messageId: message.id, text: transcript.text, isFinal: true, error: nil)) : store)
        |> map { _ -> LocalVoiceTranscriptionUpdate in }
        |> then(.single(update))
    }
}
