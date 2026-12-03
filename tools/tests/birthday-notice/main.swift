import Foundation

for hidden in [false, true] {
    for hasSetup in [false, true] {
        for hasBirthday in [false, true] {
            let actual = BirthdayNoticePolicy.show(hidden: hidden, setupSuggested: hasSetup, hasOwnBirthday: false, hasContactBirthdays: hasBirthday)
            precondition(actual == (!hidden && (hasSetup || hasBirthday)))
        }
    }
}
precondition(!BirthdayNoticePolicy.show(hidden: false, setupSuggested: true, hasOwnBirthday: true, hasContactBirthdays: false))
precondition(BirthdayNoticePolicy.show(hidden: false, setupSuggested: true, hasOwnBirthday: true, hasContactBirthdays: true))
print("Birthday notice policy passed")
