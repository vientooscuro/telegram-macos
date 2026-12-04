import Foundation
import Darwin

let args = CommandLine.arguments
guard args.count == 4 else { exit(2) }
let group = open(args[1], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
guard group >= 0 else { print("bad-group"); exit(0) }
let mode: ProfileLifetimeLease.Mode = args[3] == "shared" ? .shared : .exclusive
let result = ProfileLifetimeLease.acquire(groupDirectory: group, profile: args[2], mode: mode)
close(group)
switch result {
case let .acquired(lease):
    print("acquired")
    fflush(stdout)
    while let line = readLine() {
        if line == "check" {
            print(lease.isValid ? "valid" : "invalid")
            fflush(stdout)
        } else if line == "mode" {
            switch lease.mode {
            case .shared: print("shared")
            case .exclusive: print("exclusive")
            }
            fflush(stdout)
        } else if line == "profile" {
            print(lease.profile)
            fflush(stdout)
        } else if line.hasPrefix("proof ") {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count == 4 else { exit(3) }
            let otherGroup = open(parts[1], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let requestedMode: ProfileLifetimeLease.Mode = parts[3] == "shared" ? .shared : .exclusive
            let valid = lease.validates(groupDirectory: otherGroup, profile: parts[2], mode: requestedMode)
            if otherGroup >= 0 { close(otherGroup) }
            print(valid ? "proved" : "denied")
            fflush(stdout)
        } else if line == "quit" {
            break
        }
    }
case .busy:
    print("busy")
case .invalid:
    print("invalid")
case .unavailable:
    print("unavailable")
}
