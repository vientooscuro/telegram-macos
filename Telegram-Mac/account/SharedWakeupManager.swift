import Cocoa
import SwiftSignalKit
import Postbox
import TelegramCore
import HiddenChats
import InAppSettings
import CallsUI
import TelegramCallsCore



private struct AccountTasks {
    let stateSynchronization: Bool
    let importantTasks: AccountRunningImportantTasks
    let backgroundDownloads: Bool
    let backgroundAudio: Bool
    let activeCalls: Bool
    let userInterfaceInUse: Bool

    var isEmpty: Bool {
        !stateSynchronization && importantTasks.isEmpty && !backgroundDownloads && !backgroundAudio && !activeCalls && !userInterfaceInUse
    }
}



class SharedWakeupManager {
    private var accountsAndTasks: [(Account, Bool, AccountTasks)] = []
    private let sharedContext: SharedAccountContext
    
    private var stateManagmentReseted: Set<AccountRecordId> = Set()
    private var ringingStatesDisposables: [AccountRecordId: Disposable] = [:]
    private var presentingIncomingCallId: CallSessionInternalId?
    private var inForeground: Bool = false

    private(set) var isSleeping: Bool = false {
        didSet {
            onSleepValueUpdated?(isSleeping)
        }
    }
    
    var onSleepValueUpdated:((Bool)->Void)?
    
    init(sharedContext: SharedAccountContext, inForeground: Signal<Bool, NoError>) {
        self.sharedContext = sharedContext
        
        
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(receiveSleepNote(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(receiveWakeNote(_:)), name: NSWorkspace.didWakeNotification, object: nil)

        
         NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(receiveWakeNote(_:)), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(receiveSleepNote(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)

        
        _ = (inForeground |> deliverOnMainQueue).start(next: { value in
                self.inForeground = value
                self.checkTasks()
            })

       
        let signal = (sharedContext.activeAccounts |> map { ($0.0, $0.1.map { ($0.0, $0.1) }) } |> mapToSignal { primary, accounts -> Signal<[(Account, Bool, AccountTasks)], NoError> in
            
            let result: [Signal<(Account, Bool, AccountTasks), NoError>] = accounts.map { (_, account) -> Signal<(Account, Bool, AccountTasks), NoError> in
                return account.importantTasksRunning |> map { importantTasks in
                    return (account, primary?.id == account.id, AccountTasks(stateSynchronization: false, importantTasks: importantTasks, backgroundDownloads: false, backgroundAudio: false, activeCalls: false, userInterfaceInUse: false))
                }
            }
            
            return combineLatest(result)
            
        } |> deliverOnMainQueue)

        
        _ = signal.start(next: { accountsAndTasks in
            let active = Set(accountsAndTasks.map { $0.0.id })
            for (account, _, _) in self.accountsAndTasks where !active.contains(account.id) {
                account.shouldBeServiceTaskMaster.set(.single(.never))
                account.shouldExplicitelyKeepWorkerConnections.set(.single(false))
                account.shouldKeepOnlinePresence.set(.single(false))
                account.shouldKeepBackgroundDownloadConnections.set(.single(false))
            }
            self.accountsAndTasks = accountsAndTasks
            self.updateRindingsStatuses(self.accountsAndTasks.map( { $0.0 } ))
            self.checkTasks()
        })
    }
    
    private func checkTasks() {
        updateAccounts()
    }
    
    @objc func receiveSleepNote(_ notification: Notification) {
        if !self.isSleeping {
            for (account, _, _) in self.accountsAndTasks {
               account.shouldBeServiceTaskMaster.set(.single(.never))
            }
        }
        self.isSleeping = true
        
    }
    
    @objc func receiveWakeNote(_ notificaiton:Notification) {
        if self.isSleeping {
            for (account, _, _) in self.accountsAndTasks {
                account.shouldBeServiceTaskMaster.set(.single(.never))
            }
        }
        self.isSleeping = false
        self.checkTasks()
    }

    private func updateRindingsStatuses(_ accounts:[Account]) {
        
        let activeIds = Set(accounts.map { $0.id })
        for (id, disposable) in self.ringingStatesDisposables where !activeIds.contains(id) {
            disposable.dispose()
            self.ringingStatesDisposables.removeValue(forKey: id)
            HiddenChatsContext.remove(accountId: id)
        }
        let accountManager = sharedContext.accountManager
        let archiveLock = sharedContext.archiveLockSession
        for account in accounts {
            if self.ringingStatesDisposables[account.id] == nil {
                let hiddenChats = HiddenChatsContext.context(for: account)
                let protectedPeers = archiveProtectedPeerIds(account: account, session: archiveLock)
                let combine = combineLatest(account.stateManager.isUpdating, account.callSessionManager.ringingStates(), protectedPeers) |> mapToSignal { loading, states, protectedPeers -> Signal<(Bool, CallSessionRingingState, PCallSession.InitialData?, Bool, Bool, Bool)?, NoError> in
                    if let state = states.first {
                        if protectedPeers.contains(state.peerId) {
                            return .single((loading, state, nil, false, true, true))
                        }
                        let acceptedOnThisDevice: Signal<Bool, NoError> = state.conferenceSource != nil ? currentSessionAcceptsIncomingCalls(TelegramEngine(account: account)) : .single(true)
                        return combineLatest(getPrivateCallSessionData(account, accountManager: accountManager, peerId: state.peerId), hiddenChats.currentWhenLoaded, acceptedOnThisDevice) |> map { data, visibility, accepted in
                            (loading, state, data, visibility.allowsActivity(from: state.peerId), false, accepted)
                        }
                    } else {
                        return .single(nil)
                    }
                }
                |> filter { $0 != nil && !$0!.0 }
                |> map { $0! }
                |> deliverOnMainQueue
                self.ringingStatesDisposables[account.id] = combine.start(next: { data in
                    let state = data.1
                    let initialData = data.2
                    let allowedByHiddenChats = data.3
                    let protectedByArchive = data.4
                    let acceptedOnThisDevice = data.5
                    
                    let conferenceSourceId = (self.sharedContext.getCrossAccountGroupCall()?.call as? PresentationGroupCallImpl)?.conferenceSource
                    switch incomingRingingAction(state.id, hasActiveCall: self.sharedContext.hasActiveCall, activeCallId: self.sharedContext.p2pCall?.internalId, activeConferenceSourceId: conferenceSourceId, presentingId: self.presentingIncomingCallId, protectedByArchive: protectedByArchive, acceptedOnThisDevice: acceptedOnThisDevice) {
                    case .dropAsMissed:
                        account.callSessionManager.drop(internalId: state.id, reason: .missed, debugLog: .single(nil))
                    case .dropForPrivacy:
                        account.callSessionManager.drop(internalId: state.id, reason: .hangUp, debugLog: .single(nil))
                    case .ignore:
                        break
                    case .present:
                        if !allowedByHiddenChats {
                            account.callSessionManager.drop(internalId: state.id, reason: .busy, debugLog: .single(nil))
                            return
                        }
                        guard let initialData else { return }
                        
                        var otherParticipants: [EnginePeer] = state.otherParticipants
                        
                        #if DEBUG
                        let fake = TelegramUser(id: PeerId(1), accessHash: nil, firstName: L.appearanceSettings.chatPreviewUserName1, lastName: "", username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
                        
                        otherParticipants = [.init(fake)]
                        
                        #endif
                        
                        
                        if state.peerId != account.peerId {
                            self.presentingIncomingCallId = state.id
                            showCallWindow(PCallSession(sharedContext: self.sharedContext, account: account, isOutgoing: false, incomingConferenceSource: state.conferenceSource, incomingParticipants: otherParticipants, peerId: state.peerId, id: state.id, initialState: nil, startWithVideo: state.isVideo, isVideoPossible: state.isVideoPossible, data: initialData))
                            DispatchQueue.main.async { [weak self] in
                                self?.presentingIncomingCallId = nil
                            }
                        }
                    }
                })
            }
            
        }
        
    }
    
    private func updateAccounts() {
        for (account, primary, tasks) in self.accountsAndTasks {
            let based = appDelegate?.supportAccountContextValue?.find(account.id)
            let visible = sharedContext.canExposeAccountOutsideApp(account.id)
            let inUse = (primary || based != nil) && self.inForeground
            let allowsNetwork = !self.isSleeping && (visible || inUse || !tasks.isEmpty)
            account.shouldBeServiceTaskMaster.set(.single(allowsNetwork ? .always : .never))
            account.shouldExplicitelyKeepWorkerConnections.set(.single(allowsNetwork && tasks.backgroundAudio))
            account.shouldKeepOnlinePresence.set(.single(allowsNetwork && inUse))
            account.shouldKeepBackgroundDownloadConnections.set(.single(allowsNetwork && tasks.backgroundDownloads))
            
            if allowsNetwork, !stateManagmentReseted.contains(account.id) {
                account.resetStateManagement()
                stateManagmentReseted.insert(account.id)
            }
        }
    }

}
