import AVFoundation
import ChatHistoryModel
import Foundation
import Postbox
import Speech
import SwiftSignalKit
import TelegramCore

@available(macOS 10.15, *)
func appleTranscribeVoiceMessage(account: Account, message: Message, file: TelegramMediaFile) -> Signal<LocalVoiceTranscriptionUpdate, NoError> {
    return requestSpeechRecognitionPermission()
    |> mapToSignal { authorized -> Signal<LocalVoiceTranscriptionUpdate, NoError> in
        guard ChatAppleVoiceTranscriptionPolicy.canRecognize(authorized: authorized) else { return .single(.failed) }
        return voiceTranscriptionPath(account: account, message: message, file: file)
        |> mapToSignal { path -> Signal<LocalVoiceTranscriptionUpdate, NoError> in
            guard let path else { return .single(.failed) }
            return Signal { subscriber in
                let cancelled = Atomic(value: false)
                let recognition = MetaDisposable()
                let task = Task.detached(priority: .userInitiated) {
                    guard let pcm = await VoiceTranscriptionDecoder.read(path: path), !pcm.isEmpty, !Task.isCancelled,
                          let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
                          let recognizer = SFSpeechRecognizer(locale: .current), recognizer.isAvailable else {
                        if !cancelled.with({ $0 }) { subscriber.putNext(.failed); subscriber.putCompletion() }
                        return
                    }
                    let request = SFSpeechAudioBufferRecognitionRequest()
                    request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
                    request.shouldReportPartialResults = false
                    if #available(macOS 13.0, *) { request.addsPunctuation = true }
                    let speechTask = recognizer.recognitionTask(with: request) { result, error in
                        guard !cancelled.with({ $0 }) else { return }
                        if let result, result.isFinal {
                            let text = result.bestTranscription.formattedString
                            if text.isEmpty {
                                subscriber.putNext(.failed)
                            } else {
                                let transcript = LocalVoiceTranscript(resourceId: file.resource.id.stringRepresentation, text: text, words: [])
                                subscriber.putNext(.complete(transcript))
                            }
                            subscriber.putCompletion()
                        } else if error != nil {
                            subscriber.putNext(.failed)
                            subscriber.putCompletion()
                        }
                    }
                    recognition.set(ActionDisposable { speechTask.cancel() })
                    for offset in stride(from: 0, to: pcm.count, by: 16_000) {
                        guard !cancelled.with({ $0 }) else { return }
                        let count = min(16_000, pcm.count - offset)
                        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                              let channel = buffer.floatChannelData?.pointee else {
                            subscriber.putNext(.failed)
                            subscriber.putCompletion()
                            return
                        }
                        buffer.frameLength = AVAudioFrameCount(count)
                        pcm.withUnsafeBufferPointer { input in
                            if let base = input.baseAddress { channel.update(from: base.advanced(by: offset), count: count) }
                        }
                        request.append(buffer)
                    }
                    request.endAudio()
                }
                return ActionDisposable {
                    _ = cancelled.swap(true)
                    task.cancel()
                    recognition.dispose()
                }
            }
        }
    }
    |> mapToSignal { update -> Signal<LocalVoiceTranscriptionUpdate, NoError> in
        guard case let .complete(transcript) = update else { return .single(update) }
        guard let entry = CodableEntry(transcript) else { return .single(.failed) }
        let engine = TelegramEngine(account: account)
        let store = engine.messages.storeLocallyTranscribedAudio(messageId: message.id, text: transcript.text, isFinal: true, error: nil)
        |> then(engine.messages.updateLocallyDerivedData(messageId: message.id, update: { data in
            var data = data
            data[LocalVoiceTranscript.derivedDataKey(resourceId: transcript.resourceId)] = entry
            return data
        }))
        return store |> map { _ -> LocalVoiceTranscriptionUpdate in } |> then(.single(update))
    }
}
