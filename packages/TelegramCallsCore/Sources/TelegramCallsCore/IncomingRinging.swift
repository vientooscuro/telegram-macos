import Foundation
import TelegramCore

public enum IncomingRingingAction: Equatable {
    case present
    case dropAsMissed
    case dropForPrivacy
    case ignore
}

public func incomingRingingAction(_ id: CallSessionInternalId, hasActiveCall: Bool, activeCallId: CallSessionInternalId?, activeConferenceSourceId: CallSessionInternalId?, presentingId: CallSessionInternalId?, protectedByArchive: Bool = false) -> IncomingRingingAction {
    if activeCallId == id || activeConferenceSourceId == id || presentingId == id {
        return .ignore
    }
    if protectedByArchive {
        return .dropForPrivacy
    }
    if hasActiveCall || presentingId != nil {
        return .dropAsMissed
    }
    return .present
}
