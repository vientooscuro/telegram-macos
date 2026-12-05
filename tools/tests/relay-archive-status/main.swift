import Darwin
import Foundation

let origin = URL(string: "https://relay.invalid")!

func pageFailure(_ code: Int) -> DocumentRelayArchiveFailure? {
    let session = URLSession(configuration: .ephemeral)
    let task = session.dataTask(with: origin)
    var failure: DocumentRelayArchiveFailure?
    let loader = DocumentRelayArchiveLoader { result in
        if case let .failure(error) = result { failure = error }
    }
    let response = HTTPURLResponse(url: origin, statusCode: code, httpVersion: nil, headerFields: nil)!
    loader.urlSession(session, dataTask: task, didReceive: response) { precondition($0 == .cancel) }
    loader.urlSession(session, task: task, didCompleteWithError: nil)
    return failure
}

func mediaFailure(_ code: Int) -> DocumentRelayArchiveFailure? {
    let session = URLSession(configuration: .ephemeral)
    let task = session.dataTask(with: origin)
    let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let descriptor = open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
    precondition(descriptor >= 0)
    var failure: DocumentRelayArchiveFailure?
    let file = DocumentRelayArchiveMediaFile(url: fileURL)
    let loader = DocumentRelayArchiveMediaLoader(mediaFile: file, fileDescriptor: descriptor, expectedSize: 1) { result in
        if case let .failure(error) = result { failure = error }
    }
    let response = HTTPURLResponse(url: origin, statusCode: code, httpVersion: nil, headerFields: nil)!
    loader.urlSession(session, dataTask: task, didReceive: response) { precondition($0 == .cancel) }
    loader.urlSession(session, task: task, didCompleteWithError: nil)
    return failure
}

for (code, expected) in [(401, DocumentRelayArchiveFailure.unauthorized), (403, .serverStatus(403)), (404, .serverStatus(404))] {
    guard pageFailure(code) == expected, mediaFailure(code) == expected else {
        fputs("Unexpected relay status mapping for HTTP \(code)\n", stderr)
        exit(1)
    }
}
var completions: [Bool] = []
let background = Background { completions.append($0) }
background.publish(status: "loading")
precondition(completions.isEmpty)
background.publish(status: "forbidden")
guard completions == [false] else {
    fputs("Forbidden relay response did not finish background restore\n", stderr)
    exit(1)
}
background.publish(status: "forbidden")
precondition(completions == [false])
print("relay archive HTTP status checks passed")
