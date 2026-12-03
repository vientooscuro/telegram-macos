import Darwin
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
if CommandLine.arguments.count > 2 {
    let scratch = try PanelStickerReembeddingScratch(root: root)
    try scratch.append(Data([1, 2, 3, 4, 5]))
    print(scratch.directory.path)
    fflush(stdout)
    _ = readLine()
    withExtendedLifetime(scratch) {}
    exit(0)
}

let child = Process()
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
child.arguments = [root.path, "child"]
let output = Pipe()
let input = Pipe()
child.standardOutput = output
child.standardInput = input
try child.run()
var line = Data()
while true {
    let byte = output.fileHandleForReading.readData(ofLength: 1)
    guard !byte.isEmpty else { fatalError("child exited before reporting directory") }
    if byte == Data([10]) { break }
    line.append(byte)
}
let activePath = String(data: line, encoding: .utf8)!
var first: PanelStickerReembeddingScratch? = try PanelStickerReembeddingScratch(root: root)
check(FileManager.default.fileExists(atPath: activePath), "cleanup deleted another process's active scratch")
try first!.append(Data([5, 4, 3, 2, 1]))
let firstData = try first!.read(0)
check(firstData == Data([5, 4, 3, 2, 1]), "live scratch page changed")
kill(child.processIdentifier, SIGKILL)
child.waitUntilExit()
let second = try PanelStickerReembeddingScratch(root: root)
check(!FileManager.default.fileExists(atPath: activePath), "crashed process scratch was not cleaned")
let firstAfterCleanup = try first!.read(0)
check(firstAfterCleanup == firstData, "cleanup deleted the local active scratch")
let unrelated = root.appendingPathComponent("unrelated")
try Data([1]).write(to: unrelated)
var active: [PanelStickerReembeddingScratch] = [first!, second]
for _ in 0..<14 { active.append(try PanelStickerReembeddingScratch(root: root)) }
do {
    _ = try PanelStickerReembeddingScratch(root: root)
    fatalError("scratch directory limit was not enforced")
} catch PanelStickerIndexBuilderError.busy {}
check(FileManager.default.fileExists(atPath: unrelated.path), "cleanup touched an unrelated file")
first = nil
active.removeAll()
print("sticker reembedding scratch checks passed")
