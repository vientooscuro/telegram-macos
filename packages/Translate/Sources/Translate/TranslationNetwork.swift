import TranslationLanguages
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import DocumentXPC
import Foundation
import SwiftSignalKit

enum TranslationNetwork {
    static func translate(_ texts: [String], to language: String, via backend: TranslationBackend) -> Signal<[String?], NoError> {
        let key = backend.needsCredential ? TranslationProviderCredentials.read(backend) : nil
        if backend.needsCredential && key == nil {
            return .single(texts.map { _ in nil })
        }
        if backend == .google {
            var signal: Signal<[String?], NoError> = .single([])
            for start in stride(from: 0, to: texts.count, by: 3) {
                let group = texts[start ..< min(start + 3, texts.count)]
                signal = signal |> mapToSignal { translated in
                    guard translated.isEmpty || translated.suffix(3).contains(where: { $0 != nil }) else {
                        return .single(translated + group.map { _ in nil })
                    }
                    return combineLatest(group.map { text in
                        send([text], to: language, via: backend, key: key) |> map { $0.first ?? nil }
                    }) |> map { translated + $0 }
                }
            }
            return signal
        }

        var result: Signal<[String?], NoError> = .single([])
        for group in groups(texts, maximumBytes: backend == .yandex ? 10000 : 48000) {
            result = result |> mapToSignal { previous in
                return send(group, to: language, via: backend, key: key) |> map { previous + $0 }
            }
        }
        return result
    }

    private static func groups(_ texts: [String], maximumBytes: Int) -> [[String]] {
        var groups: [[String]] = []
        var current: [String] = []
        var bytes = 0
        for text in texts {
            let size = text.utf8.count
            if !current.isEmpty && (current.count == DocumentTranslationResult.maximumTexts || size > maximumBytes - bytes) {
                groups.append(current)
                current.removeAll(keepingCapacity: true)
                bytes = 0
            }
            current.append(text)
            bytes += size
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    private static func send(_ texts: [String], to language: String, via backend: TranslationBackend, key: String?) -> Signal<[String?], NoError> {
        return Signal { subscriber in
            let failure: [String?] = texts.map { _ in nil }
            guard let (request, kind) = request(texts, to: language, via: backend, key: key) else {
                subscriber.putNext(failure)
                subscriber.putCompletion()
                return EmptyDisposable
            }
            let operation = MetaDisposable()
            let cancelled = Atomic(value: false)
            let finish: ([String?]) -> Void = { values in
                guard !cancelled.with({ $0 }) else { return }
                subscriber.putNext(values)
                subscriber.putCompletion()
            }
            let loader = TranslationResponseLoader { data in
                guard !cancelled.with({ $0 }) else { return }
                guard let data else {
                    finish(failure)
                    return
                }
                let parse = DocumentClient.fast.parseNative(data: data, kind: kind.rawValue, validate: { reply in
                    DocumentWire.decode(DocumentTranslationResult.self, data: reply)?.isValid == true
                }, completion: { reply in
                    guard let reply, let output = DocumentWire.decode(DocumentTranslationResult.self, data: reply),
                          output.isValid, output.texts.count == texts.count else {
                        finish(failure)
                        return
                    }
                    finish(output.texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 })
                })
                operation.set(ActionDisposable { parse.cancel() })
            }
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.urlCredentialStorage = nil
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 25
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: loader, delegateQueue: queue)
            operation.set(ActionDisposable { [weak session] in session?.invalidateAndCancel() })
            session.dataTask(with: request).resume()
            return ActionDisposable {
                _ = cancelled.swap(true)
                operation.dispose()
            }
        }
    }

    private static func request(_ texts: [String], to language: String, via backend: TranslationBackend, key: String?) -> (URLRequest, DocumentNativeKind)? {
        guard !texts.isEmpty, texts.count <= DocumentTranslationResult.maximumTexts,
              !language.isEmpty, language.utf8.count <= 24,
              language.utf8.allSatisfy({ (65 ... 90).contains($0) || (97 ... 122).contains($0) || $0 == 45 }) else { return nil }

        switch backend {
        case .google:
            guard let text = texts.first, texts.count == 1, text.utf8.count <= 16000 else { return nil }
            var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
            components?.queryItems = [
                URLQueryItem(name: "client", value: "gtx"),
                URLQueryItem(name: "sl", value: "auto"),
                URLQueryItem(name: "tl", value: language == "zh" ? "zh-CN" : language),
                URLQueryItem(name: "dt", value: "t"),
            ]
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            guard let url = components?.url, let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(("q=" + encoded).utf8)
            return (request, .googleTranslation)
        case .deepl:
            guard let key else { return nil }
            let host = key.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
            let normalized = Translate.normalizeLanguageCode(language)
            let target: String
            switch normalized.lowercased() {
            case "en": target = "EN-US"
            case "pt": target = "PT-BR"
            case "zh": target = "ZH-HANS"
            case "zh-tw": target = "ZH-HANT"
            case "no": target = "NB"
            default: target = normalized.uppercased()
            }
            guard let request = jsonRequest(
                url: "https://\(host)/v2/translate", authorization: "DeepL-Auth-Key \(key)",
                parameters: ["text": texts, "target_lang": target]
            ) else { return nil }
            return (request, .deeplTranslation)
        case .yandex:
            guard let key, texts.reduce(0, { $0 + $1.utf8.count }) <= 10000 else { return nil }
            guard let request = jsonRequest(
                url: "https://translate.api.cloud.yandex.net/translate/v2/translate", authorization: "Api-Key \(key)",
                parameters: ["texts": texts, "targetLanguageCode": language, "format": "PLAIN_TEXT"]
            ) else { return nil }
            return (request, .yandexTranslation)
        case .apple, .telegram:
            return nil
        }
    }

    private static func jsonRequest(url: String, authorization: String, parameters: [String: Any]) -> URLRequest? {
        guard let url = URL(string: url), let body = try? JSONSerialization.data(withJSONObject: parameters), body.count <= 128 * 1024 else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }
}

private final class TranslationResponseLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let completion: (Data?) -> Void
    private var data = Data()
    private var accepted = false

    init(completion: @escaping (Data?) -> Void) {
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        accepted = false
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        accepted = (response as? HTTPURLResponse)?.statusCode == 200 &&
            response.expectedContentLength <= Int64(DocumentTranslationResult.maximumInputBytes)
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard accepted, chunk.count <= DocumentTranslationResult.maximumInputBytes - data.count else {
            accepted = false
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        completion(accepted && error == nil && !data.isEmpty ? data : nil)
    }
}
