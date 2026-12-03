import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
tests = root / 'tools/tests/chat-protection-projection'
source = (root / 'packages/ChatHistoryModel/Sources/ChatHistoryModel/ChatHistoryEntry.swift').read_text()
start = source.index('public struct ChatHistoryEntryData : Equatable {')
end = source.index('\npublic enum ChatHistoryEntry:', start)
with tempfile.TemporaryDirectory() as directory:
    data = pathlib.Path(directory) / 'ChatHistoryEntryData.swift'
    data.write_text(source[start:end])
    media_source = (root / 'packages/ChatUI/Sources/ChatUI/ChatCompactMediaItem.swift').read_text()
    media_condition = next(line.strip() for line in media_source.splitlines() if line.strip().startswith('parameters.isProtected = message.containsSecretMedia'))
    media = pathlib.Path(directory) / 'MediaProtection.swift'
    media.write_text("""struct FakeMessage {
    let containsSecretMedia: Bool
    let serverProtected: Bool
    let bypass: Bool
    func isCopyProtected(cachedData: Int?) -> Bool { serverProtected && !bypass }
}
struct FakePresentation { let cachedData: Int? = nil }
struct FakeInteraction { let presentation = FakePresentation() }
final class FakeParameters { var isProtected = false }
func mediaProtection(_ message: FakeMessage) -> Bool {
    let parameters = FakeParameters()
    let chatInteraction = FakeInteraction()
    """ + media_condition + """
    return parameters.isProtected
}
""")
    output = pathlib.Path(directory) / 'test'
    subprocess.run(['swiftc', str(data), str(media), str(root / 'packages/ChatHistoryModel/Sources/ChatHistoryModel/ChatHistoryProtectionProjection.swift'), str(tests / 'main.swift'), '-o', str(output)], check=True)
    subprocess.run([str(output)], check=True)
