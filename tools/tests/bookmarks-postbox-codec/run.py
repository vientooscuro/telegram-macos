from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
ios = Path('/Users/vientooscuro/SyncFolder/iOS_projects/Telegram-iOS/submodules')
postbox = ios / 'Postbox/Sources'
murmur = ios / 'MurMurHash32'
with tempfile.TemporaryDirectory() as folder:
    out = Path(folder)
    (out / 'module.modulemap').write_text('module MurMurHash32 { header "' + str(murmur / 'PublicHeaders/MurMurHash32/MurMurHash32.h') + '" export * }\n')
    subprocess.run(['xcrun', 'clang', '-c', str(murmur / 'Sources/MurMurHash32.m'), '-I', str(murmur / 'PublicHeaders'), '-o', str(out / 'murmur.o')], check=True)
    codec = [postbox / 'Coding.swift', postbox / 'PreferencesEntry.swift', *sorted((postbox / 'Utils/Encoder').glob('*.swift')), *sorted((postbox / 'Utils/Decoder').glob('*.swift'))]
    (out / 'main.swift').write_text((root / 'tools/tests/bookmarks-postbox-codec/future.swift').read_text())
    subprocess.run(['xcrun', 'swiftc', '-I', str(out), *map(str, codec), str(out / 'main.swift'), str(out / 'murmur.o'), '-o', str(out / 'producer')], check=True)
    subprocess.run([str(out / 'producer'), str(out / 'future-record'), 'record'], check=True)
    subprocess.run([str(out / 'producer'), str(out / 'future-top'), 'top'], check=True)
    production = (root / 'packages/ChatUI/Sources/ChatUI/MessageBookmarksLoomLibrary.swift').read_text()
    expression = next(line.strip() for line in production.splitlines() if 'let isIOS = ' in line)
    test = (root / 'tools/tests/bookmarks-postbox-codec/main.swift').read_text().replace('BOOKMARK_IS_IOS_EXPRESSION', expression)
    (out / 'main.swift').write_text(test)
    sources = [*codec, root / 'packages/ChatUI/Sources/ChatUI/LocalMessageBookmarks.swift', out / 'main.swift']
    subprocess.run(['xcrun', 'swiftc', '-I', str(out), *map(str, sources), str(out / 'murmur.o'), '-o', str(out / 'test')], check=True)
    subprocess.run([str(out / 'test'), str(out / 'future-record'), str(out / 'future-top'), str(out / 'created')], check=True)

    source = (ios / 'TelegramUIPreferences/Sources/ForkMessageBookmarks.swift').read_text()
    start = source.index('public struct ForkMessageBookmark:')
    end = source.index('public func forkMessageBookmarks(engine:', start)
    (out / 'IOSBookmarks.swift').write_text('import Foundation\n' + source[start:end])
    (out / 'main.swift').write_text("""import Foundation
public struct MediaResourceId {}
func postboxLog(_ value: String) {}
func mdb_cmp_memn(_ lhs: UnsafeMutableRawPointer, _ lhsLength: Int, _ rhs: UnsafeMutableRawPointer, _ rhsLength: Int) -> Int32 { let r = memcmp(lhs, rhs, min(lhsLength, rhsLength)); return r != 0 ? r : (lhsLength == rhsLength ? 0 : (lhsLength < rhsLength ? -1 : 1)) }
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let item = PreferencesEntry(data: data).get(ForkMessageBookmarks.self)!.items.first!
precondition(item.peerId == 77 && item.threadId == 6 && item.messageId == 91 && item.chatTitle == \"Chat\" && item.snippet == \"Body\" && item.messageDate == 55 && item.createdAt == 123)
print(\"actual iOS decoder passed\")
""")
    subprocess.run(['xcrun', 'swiftc', '-I', str(out), *map(str, codec), str(out / 'IOSBookmarks.swift'), str(out / 'main.swift'), str(out / 'murmur.o'), '-o', str(out / 'ios-test')], check=True)
    subprocess.run([str(out / 'ios-test'), str(out / 'created')], check=True)
