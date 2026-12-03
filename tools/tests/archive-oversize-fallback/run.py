import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
source = (root / "packages/ChatUI/Sources/ChatUI/RemoteDeletedArchiveMedia.swift").read_text()
start = source.index("    static func build(")
end = source.index("    private static func inspect(", start)
stub = """import Foundation
class Media {}
final class LocalFileMediaResource { let fileId: Int64; let size: Int64; init(fileId: Int64, size: Int64) { self.fileId = fileId; self.size = size } }
final class BuiltMedia: Media { let kind: DocumentRelayArchiveMediaKind; let mime: String?; let fileName: String; let resource: LocalFileMediaResource; let size: Int64
init(kind: DocumentRelayArchiveMediaKind, mime: String?, fileName: String, resource: LocalFileMediaResource, size: Int64) { self.kind = kind; self.mime = mime; self.fileName = fileName; self.resource = resource; self.size = size } }
enum LocalDeletedArchiveMedia {
static func build(kind: DocumentRelayArchiveMediaKind, mime: String?, width: Int32?, height: Int32?, duration: Double?, emoji: String?, fileName: String, identifier: Int64, resource: LocalFileMediaResource, size: Int64) -> Media { BuiltMedia(kind: kind, mime: mime, fileName: fileName, resource: resource, size: size) }
}
enum RemoteDeletedArchiveMedia {
struct Dimensions { let width: Int32?; let height: Int32?; let duration: Double? }
"""
with tempfile.TemporaryDirectory() as directory:
    path = pathlib.Path(directory)
    (path / "fallback.swift").write_text(stub + source[start:end] + "\n}\n")
    (path / "main.swift").write_text((root / "tools/tests/archive-oversize-fallback/main.swift").read_text())
    subprocess.run(["xcrun", "swiftc", str(root / "packages/DocumentXPC/Sources/DocumentXPC/DocumentRelayArchiveMedia.swift"), str(path / "fallback.swift"), str(path / "main.swift"), "-o", str(path / "test")], check=True)
    subprocess.run([str(path / "test")], check=True)
