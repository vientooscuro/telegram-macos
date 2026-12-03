import Foundation

enum ForkUpdatesPolicy {
    static let retryInterval: TimeInterval = 900
    static let successInterval: TimeInterval = 86400

    static func shouldStart(now: TimeInterval, lastCheck: TimeInterval, lastAttempt: TimeInterval, enabled: Bool, inFlight: Bool) -> Bool {
        guard enabled, !inFlight else { return false }
        let successDue = lastCheck == 0 || now < lastCheck || now - lastCheck >= successInterval
        let attemptDue = lastAttempt == 0 || now < lastAttempt || now - lastAttempt >= retryInterval
        return successDue && attemptDue
    }

    static func acceptsResponse(requestRevision: Int, currentRevision: Int, requestedPrereleases: Bool, currentPrereleases: Bool, enabled: Bool) -> Bool {
        enabled && requestRevision == currentRevision && requestedPrereleases == currentPrereleases
    }
}
