import Foundation
import Darwin

public enum ProfileLeaseBootstrap {
    public enum Selection {
        case unconfigured
        case pinned(String)
        case invalid
    }

    public enum Failure: String {
        case invalidProfile = "invalid-profile"
        case recoveryNotReady = "recovery-not-ready"
        case groupUnavailable = "group-unavailable"
        case busy = "busy"
        case unavailable = "unavailable"
    }

    public enum Outcome {
        case ready
        case notRequired
        case refused(Failure)
    }
}

public final class ProfileLeaseSession {
    private let queue = DispatchQueue(label: "org.telegram.profile-lease-bootstrap")
    private var lease: ProfileLifetimeLease?
    private var mainLease: ProfileLifetimeLease?

    public init() {}

    public func begin(selection: ProfileLeaseBootstrap.Selection, recoveryRequested: Bool, mainProcess: Bool = false, groupURL: () -> URL?) -> ProfileLeaseBootstrap.Outcome {
        return queue.sync {
            if recoveryRequested { return .refused(.recoveryNotReady) }
            let profile: String
            switch selection {
            case .unconfigured:
                return lease == nil ? .notRequired : .refused(.invalidProfile)
            case .invalid:
                return .refused(.invalidProfile)
            case let .pinned(value):
                guard Self.validProfile(value) else { return .refused(.invalidProfile) }
                profile = "debug-" + value
            }
            guard let groupURL = groupURL(), let chain = TrustedDirectoryChain.open(groupURL) else {
                return .refused(.groupUnavailable)
            }
            guard chain.isValid else { return .refused(.groupUnavailable) }
            if let lease {
                guard lease.validates(groupDirectory: chain.lastDescriptor, profile: profile, mode: .shared), chain.isValid else { return .refused(.unavailable) }
            } else {
                switch ProfileLifetimeLease.acquire(groupDirectory: chain.lastDescriptor, profile: profile, mode: .shared) {
                case let .acquired(acquired):
                    guard chain.isValid, acquired.validates(groupDirectory: chain.lastDescriptor, profile: profile, mode: .shared) else {
                        return .refused(.unavailable)
                    }
                    lease = acquired
                case .busy:
                    return .refused(.busy)
                case .invalid, .unavailable:
                    return .refused(.unavailable)
                }
            }
            guard mainProcess else { return .ready }
            let mainProfile = "main-" + profile
            if let mainLease {
                return mainLease.validates(groupDirectory: chain.lastDescriptor, profile: mainProfile, mode: .exclusive) && chain.isValid ? .ready : .refused(.unavailable)
            }
            switch ProfileLifetimeLease.acquire(groupDirectory: chain.lastDescriptor, profile: mainProfile, mode: .exclusive) {
            case let .acquired(acquired):
                guard chain.isValid, acquired.validates(groupDirectory: chain.lastDescriptor, profile: mainProfile, mode: .exclusive) else { return .refused(.unavailable) }
                mainLease = acquired
                return .ready
            case .busy: return .refused(.busy)
            case .invalid, .unavailable: return .refused(.unavailable)
            }
        }
    }

    private static func validProfile(_ value: String) -> Bool {
        let bytes = value.utf8
        return !bytes.isEmpty && bytes.count <= 32 && bytes.allSatisfy {
            ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45
        }
    }
}

private final class TrustedDirectoryChain {
    private struct Entry {
        let descriptor: Int32
        let name: String?
        let device: dev_t
        let inode: ino_t
    }

    private var entries: [Entry] = []

    deinit {
        for entry in entries.reversed() { close(entry.descriptor) }
    }

    var lastDescriptor: Int32 { entries.last?.descriptor ?? -1 }

    static func open(_ url: URL) -> TrustedDirectoryChain? {
        guard url.isFileURL else { return nil }
        let path = url.path
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, components.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        let chain = TrustedDirectoryChain()
        let root = Darwin.open("/", O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return nil }
        var info = stat()
        guard fstat(root, &info) == 0, safeDirectory(root, information: info) else {
            close(root)
            return nil
        }
        chain.entries.append(Entry(descriptor: root, name: nil, device: info.st_dev, inode: info.st_ino))
        for (index, component) in components.enumerated() {
            let parent = chain.lastDescriptor
            let access = index == components.count - 1 ? O_RDONLY | O_DIRECTORY : O_SEARCH
            let descriptor = component.withCString { openat(parent, $0, access | O_NOFOLLOW | O_CLOEXEC) }
            guard descriptor >= 0 else { return nil }
            var opened = stat()
            var linked = stat()
            let linkStatus = component.withCString { fstatat(parent, $0, &linked, AT_SYMLINK_NOFOLLOW) }
            guard fstat(descriptor, &opened) == 0, linkStatus == 0,
                  safeDirectory(descriptor, information: opened), sameIdentity(opened, linked) else {
                close(descriptor)
                return nil
            }
            chain.entries.append(Entry(descriptor: descriptor, name: component, device: opened.st_dev, inode: opened.st_ino))
        }
        return chain.isValid ? chain : nil
    }

    var isValid: Bool {
        guard !entries.isEmpty else { return false }
        for (index, entry) in entries.enumerated() {
            var opened = stat()
            guard fstat(entry.descriptor, &opened) == 0,
                  opened.st_dev == entry.device, opened.st_ino == entry.inode,
                  Self.safeDirectory(entry.descriptor, information: opened) else { return false }
            if let name = entry.name {
                guard index > 0 else { return false }
                var linked = stat()
                let status = name.withCString { fstatat(entries[index - 1].descriptor, $0, &linked, AT_SYMLINK_NOFOLLOW) }
                guard status == 0, Self.sameIdentity(opened, linked) else { return false }
            }
        }
        return true
    }

    private static func sameIdentity(_ first: stat, _ second: stat) -> Bool {
        first.st_dev == second.st_dev && first.st_ino == second.st_ino &&
            first.st_uid == second.st_uid && first.st_mode == second.st_mode
    }

    private static func safeDirectory(_ descriptor: Int32, information: stat) -> Bool {
        guard information.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              information.st_uid == 0 || information.st_uid == getuid(),
              information.st_mode & 0o022 == 0 else { return false }
        errno = 0
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        var position = ACL_FIRST_ENTRY.rawValue
        while true {
            errno = 0
            guard acl_get_entry(acl, position, &entry) == 0 else { return errno == EINVAL }
            guard let entry else { return false }
            var tag = ACL_EXTENDED_DENY
            guard acl_get_tag_type(entry, &tag) == 0, tag == ACL_EXTENDED_DENY else { return false }
            position = ACL_NEXT_ENTRY.rawValue
        }
    }
}
