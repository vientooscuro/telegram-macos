import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum DocumentForkUpdateResult: Equatable {
    case noReleases
    case unrecognized
    case upToDate
    case available(DocumentForkRelease)
    case inaccessible
    case failed
}

public struct DocumentForkReleaseClient {
    typealias Load = (URLRequest, DocumentCancellation, @escaping (Result<Data, DocumentRelayArchiveFailure>) -> Void) -> Void
    typealias Parse = (Data, @escaping (DocumentForkReleases?) -> Void) -> DocumentCancellation
    private let load: Load
    private let parse: Parse

    public init(client: DocumentClient = .fast) {
        load = { request, cancellation, completion in
            DocumentRelayArchiveLoader.load(request, cancellation: cancellation, completion: completion)
        }
        parse = { data, completion in
            client.parseNative(data: data, kind: .forkReleases, decode: DocumentForkReleaseWire.decode, completion: completion)
        }
    }

    init(load: @escaping Load, parse: @escaping Parse) {
        self.load = load
        self.parse = parse
    }

    @discardableResult
    public func check(currentBuild: Int, includePrereleases: Bool, token: String?, completion: @escaping (DocumentForkUpdateResult) -> Void) -> DocumentCancellation {
        let cancellation = DocumentCancellation()
        let deliver: (DocumentForkUpdateResult) -> Void = { value in
            DispatchQueue.main.async { if !cancellation.isCancelled { completion(value) } }
        }
        guard let url = URL(string: "https://api.github.com/repos/vientooscuro/telegram-macos/releases?per_page=100") else {
            deliver(.failed)
            return cancellation
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("telegram-macos-fork", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            guard token.utf8.count <= 512, token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }) else {
                deliver(.inaccessible)
                return cancellation
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        load(request, cancellation) { result in
            guard !cancellation.isCancelled else { return }
            switch result {
            case let .failure(error):
                switch error {
                case .unauthorized, .serverStatus(403), .serverStatus(404): deliver(.inaccessible)
                default: deliver(.failed)
                }
            case let .success(data):
                let operation = parse(data) { result in
                    guard let result else { deliver(.failed); return }
                    let eligible = result.releases.filter { includePrereleases || !$0.prerelease }
                    guard let newest = eligible.max(by: { $0.build < $1.build }) else {
                        deliver(result.hadEligibleReleases && result.releases.isEmpty ? .unrecognized : .noReleases)
                        return
                    }
                    deliver(newest.build > currentBuild ? .available(newest) : .upToDate)
                }
                cancellation.install { operation.cancel() }
            }
        }
        return cancellation
    }
}
