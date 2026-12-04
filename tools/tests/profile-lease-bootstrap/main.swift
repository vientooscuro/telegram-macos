import Foundation
import Darwin

setbuf(stdout, nil)
let arguments = CommandLine.arguments
let command = arguments[1]
let groupPath = arguments[2]
let session = ProfileLeaseSession()
var groupReads = 0

func acquire(_ selection: ProfileLeaseBootstrap.Selection, recovery: Bool = false, main: Bool = false) -> ProfileLeaseBootstrap.Outcome {
    session.begin(selection: selection, recoveryRequested: recovery, mainProcess: main) {
        groupReads += 1
        return URL(fileURLWithPath: groupPath, isDirectory: true)
    }
}

func describe(_ outcome: ProfileLeaseBootstrap.Outcome) -> String {
    switch outcome {
    case .ready: return "ready"
    case .notRequired: return "not-required"
    case let .refused(failure): return failure.rawValue
    }
}

switch command {
case "ordinary":
    print("\(describe(acquire(.unconfigured))):\(groupReads)")
case "invalid":
    print("\(describe(acquire(.invalid))):\(groupReads)")
case "bad-profile":
    print("\(describe(acquire(.pinned("../local-prod")))):\(groupReads)")
case "recovery":
    print("\(describe(acquire(.pinned("local-prod"), recovery: true))):\(groupReads)")
case "hold", "hold-main", "recheck":
    print(describe(acquire(.pinned("local-prod"), main: command == "hold-main")))
    if readLine() != nil && command == "recheck" {
        print(describe(acquire(.pinned("local-prod"))))
    }
case "exclusive":
    let group = open(groupPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard group >= 0 else { print("group-unavailable"); break }
    defer { close(group) }
    switch ProfileLifetimeLease.acquire(groupDirectory: group, profile: "debug-local-prod", mode: .exclusive) {
    case .acquired: print("exclusive")
    case .busy: print("busy")
    default: print("error")
    }
default:
    exit(2)
}
