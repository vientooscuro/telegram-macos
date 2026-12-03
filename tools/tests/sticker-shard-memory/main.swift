import Darwin
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let store = PanelStickerAtomicShards(root: root)
if CommandLine.arguments[1] == "prepare" {
    var builders: [Int: PanelStickerIndexBuilder] = [:]
    let vector = [Float](repeating: 0.01, count: 512)
    let description = StickerDescription(captionPrimary: "кот", captionEnglish: "cat", tags: ["cat"], hasText: false)
    for value in 0..<12000 {
        let id = StickerRankFileId(namespace: 5, id: Int64(value))
        let position = DocumentStickerShardWire.position(namespace: id.namespace, id: id.id)
        var builder = try builders[position] ?? PanelStickerIndexBuilder(dimension: 512, modelRevision: 1, existing: nil)
        try builder.upsert(id: id, description: description, timestamp: 1, primary: vector, english: vector, primaryLanguage: "ru")
        builders[position] = builder
    }
    var changes: [Int: Data] = [:]
    for (position, builder) in builders {
        let snapshot = try builder.snapshot()
        changes[position] = DocumentStickerIndexWire.request(metadata: snapshot.metadata, vectors: snapshot.vectors)!
    }
    _ = try store.publish(changes: changes, expected: nil)
    print("prepared 12000 synthetic records")
} else {
    var before = rusage()
    getrusage(RUSAGE_SELF, &before)
    let snapshot = try store.open()!
    var shards: [DocumentStickerIndex?] = []
    for position in 0..<DocumentStickerShardWire.shardCount {
        let parsed: DocumentStickerIndex? = try autoreleasepool {
            let data = try snapshot.readShard(position)
            let input = DocumentStickerShardWire.partRequest(manifest: snapshot.manifest, position: position, shard: data)!
            let output = DocumentStickerShardParser.parsePart(input)!
            let part = DocumentWire.decode(DocumentStickerShardPart.self, data: output)!
            precondition(part.isValid && part.position == position)
            return part.index
        }
        shards.append(parsed)
    }
    precondition(DocumentStickerShardIndex(shards: shards).isValid)
    precondition(shards.compactMap { $0 }.reduce(0) { $0 + $1.records.count } == 12000)
    var after = rusage()
    getrusage(RUSAGE_SELF, &after)
    print("bounded load: 12000 records, \(snapshot.sizes.reduce(0, +)) input bytes, peak RSS \(after.ru_maxrss), initial peak RSS \(before.ru_maxrss)")
}
