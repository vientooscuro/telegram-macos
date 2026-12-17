import TGUIKit
import ImageDecodeXPC
import Cocoa
import LoomCompilerXPC
import LoomCore
import LoomTelegram
import DocumentXPC
import ApiCredentials
import CrashRecoveryUI
import LockdownMode
import SharedCore
import LocalAnimations
import TelegramMediaResources
import MediaDecodeXPC
import InAppSettings
import SwiftSignalKit
import TelegramCore
import Darwin
import BuildConfig

private let profileLeaseSession = ProfileLeaseSession()
private let profileBootstrapStatus = ApiEnvironment.profileBootstrapStatus
private let profileLeaseSelection: ProfileLeaseBootstrap.Selection = {
    switch profileBootstrapStatus {
    case .unconfigured: return .unconfigured
    case let .pinned(profile), let .environment(profile): return .pinned(profile)
    case .invalid: return .invalid
    }
}()
private let profileLeaseOutcome = profileLeaseSession.begin(selection: profileLeaseSelection, recoveryRequested: ApiEnvironment.reusesExistingProfile, mainProcess: true) {
    ApiEnvironment.legacyContainerURL
}
private func refuseProfileBootstrap(_ reason: String) -> Never {
    fputs("Telegram: profile bootstrap failed (\(reason)).\n", stderr)
    let message = NSLocalizedString("ColdStart.PasslockController.DiskUnavailable", tableName: nil, bundle: .main, value: "Telegram can't open its data right now. Close other copies and try again.", comment: "")
    _ = CFUserNotificationDisplayAlert(0, CFOptionFlags(kCFUserNotificationStopAlertLevel), nil, nil, nil, "Telegram" as CFString, message as CFString, nil, nil, nil, nil)
    exit(EXIT_FAILURE)
}
switch profileLeaseOutcome {
case .ready:
    let profile: String
    switch profileBootstrapStatus {
    case let .pinned(value), let .environment(value): profile = value
    default: refuseProfileBootstrap("invalid-profile")
    }
    guard setenv("TG_ISOLATED_PROFILE", profile, 1) == 0 else {
        refuseProfileBootstrap("environment-unavailable")
    }
case .notRequired:
    break
case let .refused(reason):
    refuseProfileBootstrap(reason.rawValue)
}

if let profile = ApiEnvironment.releaseDirectProfile {
    AppEncryptionParameters.setExistingProfileOnly(true)
    guard let container = ApiEnvironment.containerURL, !localWipeMarkerExists(rootPath: container.path) else {
        refuseProfileBootstrap("pending-wipe-or-unavailable")
    }
    let staging = LocalMessageRestoreRecovery.stagingRoot(in: container)
    var stagingInfo = stat()
    if lstat(staging.path, &stagingInfo) == 0 {
        guard stagingInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: staging.path), entries.isEmpty else {
            refuseProfileBootstrap("pending-message-restore")
        }
    } else if errno != ENOENT {
        refuseProfileBootstrap("message-restore-unavailable")
    }
    let suite = "ru.keepcoder.Telegram.isolated." + profile
    guard let defaults = UserDefaults(suiteName: suite), defaults.persistentDomain(forName: suite) != nil,
          let method = class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard)) else {
        refuseProfileBootstrap("defaults-unavailable")
    }
    let standard: @convention(block) (AnyObject) -> UserDefaults = { _ in defaults }
    method_setImplementation(method, imp_implementationWithBlock(standard))
}
#if !APP_STORE
import SettingsUI

LoomDeveloperMCPLaunch.runIfRequested()
#endif

#if DEBUG || LOOM_BENCH
LaunchTimeline.start()
#endif

UserDefaults.standard.register(defaults: ["NSViewCanUseGPUAcceleration": false])

if let value = getenv("MallocSpaceEfficient"), String(cString: value) == "1" {
    unsetenv("MallocSpaceEfficient")
    if UserDefaults.standard.object(forKey: "CompactMemoryAllocator") as? Bool == false, let executable = Bundle.main.executablePath {
        execv(executable, CommandLine.unsafeArgv)
    }
}

MediaDecodeClient.shared.prewarm()

SharedCore.initializeOpenSSL()
#if DEBUG
if let profile = ApiEnvironment.isolatedTestProfile, let defaults = UserDefaults(suiteName: "ru.keepcoder.Telegram.isolated." + profile) {
    let standard: @convention(block) (AnyObject) -> UserDefaults = { _ in defaults }
    if let method = class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard)) {
        method_setImplementation(method, imp_implementationWithBlock(standard))
    }
}
#endif
if ApiEnvironment.isolatedTestProfile == nil {
    FastSettings.configurePhotoQuality(groupIdentifier: ApiEnvironment.group, migrate: true)
}
ForkMediaPreference.apply()
ForkLocalPremiumPreference.apply()
ForkAudioPreference.applyPlaybackFlags()
_ = macOutgoingMessageProtection.swap { account, destination, messages in
    guard let check = RecentLoginCodeProtection.check(account: account, destination: destination, messages: messages) else { return nil }
    return check |> deliverOnMainQueue |> map { decision in
        guard decision != .allowed else { return true }
        appDelegate?.enumerateAccountContexts { context in
            guard context.account === account, context.isCurrent else { return }
            let text = decision == .recentCode ? L.protection.loginCodeBlocked : L.protection.richLoginCodeUnchecked
            showModalText(for: context.window, text: text)
        }
        return false
    }
}
_ = combineLatest(FastSettings.showDeletedMessagesChanged, FastSettings.saveMessageEditHistoryChanged,
                  FastSettings.saveEditHistoryForBotsChanged, ForkChatDiagnosticPreference.changed).startStandalone(next: { saveDeleted, saveEdits, saveForBots, preferences in
    _ = MessageSavingBridge.settings.swap(.init(
        saveDeleted: saveDeleted,
        saveEdits: saveEdits,
        saveForBots: saveForBots,
        saveMedia: preferences.contains(.saveMedia),
        proactiveSaveMedia: preferences.contains(.proactiveSaveMedia),
        saveMyDeleted: preferences.contains(.saveMyDeletedMessages)
    ))
})
if LockdownMode.restrictImageFormats() { ImageDecodeImageIOPolicy.restrictFormats() }

if ApiEnvironment.releaseDirectProfile == nil, let groupURL = ApiEnvironment.legacyContainerURL {
    armCrashMarker(folder: groupURL.appendingPathComponent(ApiEnvironment.prefix).path)
}

LoomHostProfile.current = .telegram
LoomCompilerClient.install()
#if DEBUG
LoomDebugEditor.installLiveReload()
#endif

installLegacyPresentationAdapters()
installTelegramThemeHooks()
installInputDataUIHooks()
installTooltipBodyHooks()
installFeatureNavigationHooks()
installLoomScreens()
installLoomUpdates()
installAppActions()
installLocalAgentHooks()
installPasscodeUIHooks()
installNotificationListenerHooks()
installFilePanelsHooks()
installTelegramLinksHooks()
installInputTextViewHooks()
installInstantPageRenderHooks()
installMediaRenderHooks()
installLottieRenderHooks()
DispatchQueue.global(qos: .userInitiated).async {
    ImageDecodeClient.shared.prewarm()
}
installCollageHooks()
installMessagePermissionsHooks()
installMessageTextUtilsHooks()
installInstantPageUIHooks()
installBrowserUIHooks()
installCallsCoreUIHooks()
installPaymentsUIHooks()
installStarsUIHooks()
installMediaRecorderUIHooks()
installVideoRecorderPresentationHooks()
installProxyUIHooks()
installGalleryUIHooks()
installPollResultsUIHooks()
installWallpaperUIHooks()
installCallSettingsUIHooks()
installSettingsUIHooks()
installDataUsageUIHooks()
installStoriesUIHooks()
installPhoneCallUIHooks()
installBoostUIHooks()
installGroupCallUIHooks()
installScreenCaptureUIHooks()
installChatHistoryModelHooks()
installChatPanelsUIHooks()
installSelectPeersUIHooks()
installChatInterfaceUIHooks()
installChatMediaUIHooks()
installWidgetEngineService()
installChatHistoryUIHooks()
installChatInputUIHooks()
installChatUIHooks()
installEntertainmentUIHooks()
installPeerMediaUIHooks()
installAuthUIHooks()
installPassportPhoneInputHooks()
installGroupCallScreenUIHooks()
installChatListUIHooks()
installShareUIHooks()
installChannelAdminUIHooks()
installAudioPlayerUIHooks()
installPeerInfoUIHooks()
installAIAssistantHooks()
installAIAssistantActivityHooks()
installLoomEngines()
installLoomTelegramReadHooks()
installLoomAgentScreens()
installLoomStoreHooks()
LoomEditorTools.install()
#if DEBUG || LOOM_BENCH
LaunchTimeline.mark("main.hooksInstalled")
#endif

#if DEBUG
installAppLabs()
DispatchQueue.main.async { LoomDebugEditor.install(); DevInspector.install(); Mockups.install() }
#if !APP_STORE
if UpdateArchitectureLab.runIfRequested() {
    exit(0)
}
#endif
#endif

LocalBundleResources.install(RemoteAnimations.shared)

DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
    DocumentClient.shared.prewarm()
    DocumentClient.fast.prewarm()
}

#if DEBUG || LOOM_BENCH
LaunchTimeline.mark("main.applicationMain")
#endif
withExtendedLifetime(profileLeaseSession) {
    _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
}
