import DocumentXPC

enum PanelStickerJSONLSelection {
    struct ID: Hashable {
        let namespace: Int32
        let id: Int64
    }

    static func select(_ records: [DocumentStickerJSONLRecord], owns: (ID) -> Bool) -> (records: [ID: DocumentStickerJSONLRecord], unmatched: Int) {
        var selected: [ID: DocumentStickerJSONLRecord] = [:]
        var unmatched = 0
        for record in records {
            let id = ID(namespace: record.namespace, id: record.id)
            if owns(id) { selected[id] = record } else { unmatched += 1 }
        }
        return (selected, unmatched)
    }
}
