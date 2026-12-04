import Foundation
let values: [Int64] = [-1, 1, Int64.max]
let names = values.map { String(format: "%016llx", UInt64(bitPattern: $0)) }
let payload = try JSONEncoder().encode(names)
let wire = DocumentArchivePeersSpoolParser.parse(payload)!
precondition(DocumentArchivePeersSpoolWire.decode(wire) == values)
precondition(DocumentArchivePeersSpoolWire.decode(wire.dropLast()) == nil)
for invalid in [["0000000000000000"], ["8000000000000000"], ["short"], ["zzzzzzzzzzzzzzzz"], [names[0], names[0]]] {
    let data = try JSONEncoder().encode(invalid)
    precondition(DocumentArchivePeersSpoolParser.parse(data) == nil)
}
precondition(DocumentArchivePeersSpoolParser.parse(Data(repeating: 0, count: 8193)) == nil)
print("archive spool parser checks passed")
