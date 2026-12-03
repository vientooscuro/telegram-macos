enum BirthdayNoticePolicy {
    static func show(hidden: Bool, setupSuggested: Bool, hasOwnBirthday: Bool, hasContactBirthdays: Bool) -> Bool {
        !hidden && ((setupSuggested && !hasOwnBirthday) || hasContactBirthdays)
    }
}
