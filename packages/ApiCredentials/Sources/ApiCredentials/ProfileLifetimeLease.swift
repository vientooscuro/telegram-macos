import Foundation
import Darwin

public final class ProfileLifetimeLease {
    public enum Mode: Equatable {
        case shared
        case exclusive
    }

    public enum Acquisition {
        case acquired(ProfileLifetimeLease)
        case busy
        case invalid
        case unavailable
    }

    private let groupDirectory: Int32
    private let descriptor: Int32
    private let name: String
    public let mode: Mode
    public let profile: String
    private let groupDevice: dev_t
    private let groupInode: ino_t
    private let lockDevice: dev_t
    private let lockInode: ino_t

    private init(groupDirectory: Int32, descriptor: Int32, name: String, mode: Mode, profile: String, group: stat, lock: stat) {
        self.groupDirectory = groupDirectory
        self.descriptor = descriptor
        self.name = name
        self.mode = mode
        self.profile = profile
        self.groupDevice = group.st_dev
        self.groupInode = group.st_ino
        self.lockDevice = lock.st_dev
        self.lockInode = lock.st_ino
    }

    deinit {
        close(descriptor)
        close(groupDirectory)
    }

    public static func acquire(groupDirectory: Int32, profile: String, mode: Mode) -> Acquisition {
        guard validProfile(profile) else { return .invalid }
        let groupFD = fcntl(groupDirectory, F_DUPFD_CLOEXEC, 0)
        guard groupFD >= 0 else { return .unavailable }
        var group = stat()
        guard fstat(groupFD, &group) == 0 else {
            close(groupFD)
            return .unavailable
        }
        guard validGroup(groupFD, information: group) else {
            close(groupFD)
            return .invalid
        }
        let name = ".profile-lifetime-" + profile + ".lock"
        var descriptor = name.withCString {
            openat(groupFD, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        let created = descriptor >= 0
        if descriptor < 0 && errno == EEXIST {
            descriptor = name.withCString { openat(groupFD, $0, O_RDWR | O_NOFOLLOW | O_CLOEXEC) }
        }
        guard descriptor >= 0 else {
            let error = errno
            close(groupFD)
            return error == ELOOP ? .invalid : .unavailable
        }
        if created && fchmod(descriptor, mode_t(0o600)) != 0 {
            close(descriptor)
            close(groupFD)
            return .unavailable
        }
        var lock = stat()
        guard fstat(descriptor, &lock) == 0 else {
            close(descriptor)
            close(groupFD)
            return .unavailable
        }
        guard validLock(descriptor, information: lock), matchesPath(groupFD, name: name, information: lock) else {
            close(descriptor)
            close(groupFD)
            return .invalid
        }
        let operation = (mode == .shared ? LOCK_SH : LOCK_EX) | LOCK_NB
        while flock(descriptor, operation) != 0 {
            let error = errno
            if error == EINTR { continue }
            close(descriptor)
            close(groupFD)
            return error == EWOULDBLOCK || error == EAGAIN ? .busy : .unavailable
        }
        let lease = ProfileLifetimeLease(groupDirectory: groupFD, descriptor: descriptor, name: name, mode: mode, profile: profile, group: group, lock: lock)
        guard lease.isValid else { return .invalid }
        return .acquired(lease)
    }

    public var isValid: Bool {
        var group = stat()
        var lock = stat()
        guard fstat(groupDirectory, &group) == 0, fstat(descriptor, &lock) == 0,
              group.st_dev == groupDevice, group.st_ino == groupInode,
              lock.st_dev == lockDevice, lock.st_ino == lockInode,
              Self.validGroup(groupDirectory, information: group),
              Self.validLock(descriptor, information: lock),
              Self.matchesPath(groupDirectory, name: name, information: lock) else { return false }
        return true
    }

    public func validates(groupDirectory: Int32, profile: String, mode: Mode) -> Bool {
        guard self.profile == profile, self.mode == mode else { return false }
        var group = stat()
        guard fstat(groupDirectory, &group) == 0,
              group.st_dev == groupDevice, group.st_ino == groupInode,
              Self.validGroup(groupDirectory, information: group) else { return false }
        return isValid
    }

    private static func validProfile(_ profile: String) -> Bool {
        return !profile.isEmpty && profile.utf8.count <= 64 && profile.utf8.allSatisfy {
            ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45
        }
    }

    private static func validGroup(_ descriptor: Int32, information: stat) -> Bool {
        return information.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) &&
            information.st_uid == getuid() && information.st_mode & 0o022 == 0 && noExtendedACL(descriptor)
    }

    private static func validLock(_ descriptor: Int32, information: stat) -> Bool {
        return information.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) &&
            information.st_uid == getuid() && information.st_nlink == 1 &&
            information.st_mode & 0o7777 == 0o600 && noExtendedACL(descriptor)
    }

    private static func matchesPath(_ groupDirectory: Int32, name: String, information: stat) -> Bool {
        var current = stat()
        let status = name.withCString { fstatat(groupDirectory, $0, &current, AT_SYMLINK_NOFOLLOW) }
        return status == 0 && current.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) &&
            current.st_dev == information.st_dev && current.st_ino == information.st_ino &&
            current.st_uid == information.st_uid && current.st_nlink == 1
    }

    private static func noExtendedACL(_ descriptor: Int32) -> Bool {
        errno = 0
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        acl_free(UnsafeMutableRawPointer(acl))
        return false
    }
}
