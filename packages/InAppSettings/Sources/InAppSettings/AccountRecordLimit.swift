import Postbox
import TelegramCore

public func activeAccountRecordCount(_ records: [AccountRecord<TelegramAccountManagerTypes.Attribute>]) -> Int {
    return records.lazy.filter { record in
        !record.attributes.contains { attribute in
            if case .loggedOut = attribute { return true }
            return false
        }
    }.count
}
