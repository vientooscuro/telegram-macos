import Foundation

public enum DocumentRelayProvisioningReply: Codable {
    public static let maximumBytes = 4096

    case challenge(id: String, token: Data)
    case grant(userID: Int64, token: String)

    public var isValid: Bool {
        switch self {
        case let .challenge(id, token):
            return id.utf8.count == 32 && id.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
                && !token.isEmpty && token.count <= 512
        case let .grant(userID, token):
            return userID > 0 && !token.isEmpty && token.utf8.count <= 512 && token.utf8.allSatisfy { (0x21 ... 0x7e).contains($0) }
        }
    }
}

public struct DocumentRelayProvisioningClient {
    public static let origin = URL(string: "https://push.gelfand.dev")!

    public enum Step {
        case begin
        case complete(id: String)
        case password(id: String, password: String)

        var payload: (path: String, body: [String: String]) {
            switch self {
            case .begin: return ("/v1/login-token", [:])
            case let .complete(id): return ("/v1/login-complete", ["login_id": id])
            case let .password(id, password): return ("/v1/login-password", ["login_id": id, "password": password])
            }
        }
    }

    private let credential: String

    public init(credential: String) {
        self.credential = credential
    }

    static func makeRequest(step: Step, credential: String) -> URLRequest? {
        let payload = step.payload
        guard var request = DocumentRelayArchiveRequest.make(origin: origin, token: credential, path: payload.path, query: []),
              let body = try? JSONEncoder().encode(payload.body) else { return nil }
        request.httpMethod = "POST"
        request.timeoutInterval = 115
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    public func request(_ step: Step, completion: @escaping (Result<DocumentRelayProvisioningReply, DocumentRelayArchiveFailure>) -> Void) -> DocumentCancellation {
        let cancellation = DocumentCancellation()
        let deliver: (Result<DocumentRelayProvisioningReply, DocumentRelayArchiveFailure>) -> Void = { result in
            DispatchQueue.main.async {
                if !cancellation.isCancelled { completion(result) }
            }
        }
        guard let request = Self.makeRequest(step: step, credential: credential) else {
            deliver(.failure(.invalidConfiguration))
            return cancellation
        }
        DocumentRelayArchiveLoader.load(request, cancellation: cancellation, maximumBytes: DocumentRelayProvisioningReply.maximumBytes, resourceTimeout: 120) { result in
            guard !cancellation.isCancelled else { return }
            switch result {
            case let .failure(error):
                deliver(.failure(error))
            case let .success(data):
                let parse = DocumentClient.fast.parseNativeValue(data: data, kind: .relayProvisioning, decode: { data -> DocumentRelayProvisioningReply? in
                    guard data.count <= DocumentRelayProvisioningReply.maximumBytes,
                          let reply = DocumentWire.decode(DocumentRelayProvisioningReply.self, data: data),
                          reply.isValid else { return nil }
                    return reply
                }) { reply in
                    if let reply {
                        deliver(.success(reply))
                    } else {
                        deliver(.failure(.invalidResponse))
                    }
                }
                cancellation.install { parse.cancel() }
            }
        }
        return cancellation
    }
}
