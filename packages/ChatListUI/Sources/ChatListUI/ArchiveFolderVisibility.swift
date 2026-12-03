enum ArchiveFolderVisibility {
    static func shouldShow(protected: Bool, lockedFolderVisible: Bool, hideArchive: Bool) -> Bool {
        protected ? lockedFolderVisible : !hideArchive
    }
}
