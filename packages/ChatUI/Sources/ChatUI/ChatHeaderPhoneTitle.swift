enum ChatHeaderPhoneTitle {
    static func override(phone: String?, hasName: Bool, isContact: Bool, isSupport: Bool, isBot: Bool, hidesPhone: Bool) -> String? {
        guard let phone, !phone.isEmpty else { return nil }
        if !hidesPhone, !isContact, !isSupport, !isBot {
            return phone
        }
        return hasName ? nil : ""
    }
}
