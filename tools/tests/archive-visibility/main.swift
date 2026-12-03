import Foundation

precondition(ArchiveFolderVisibility.shouldShow(protected: false, lockedFolderVisible: false, hideArchive: false))
precondition(!ArchiveFolderVisibility.shouldShow(protected: false, lockedFolderVisible: true, hideArchive: true))
precondition(ArchiveFolderVisibility.shouldShow(protected: true, lockedFolderVisible: true, hideArchive: true))
precondition(!ArchiveFolderVisibility.shouldShow(protected: true, lockedFolderVisible: false, hideArchive: false))
