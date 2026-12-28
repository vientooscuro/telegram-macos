import AppAnalytics
import ChatCore
import ChatListUI
import ChatModeTypes
import ChatUI
import DocumentXPC
import FeatureScreensUI
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import InAppSettings
import InputDataUI
import ChatInputText
import LockdownDialogs
import LockdownMode
import LoomUI
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramLinks
import TelegramUtils

func isTelegramUserLink(_ link: String) -> Bool {
    if link.hasPrefix("@") { return true }
    guard let components = URLComponents(string: link.contains("://") ? link : "https://" + link) else { return false }
    switch components.scheme?.lowercased() {
    case "tg", "telegram":
        return true
    case "http", "https":
        return components.host.map(isTelegramLinkHost) ?? false
    default:
        return false
    }
}

private final class PreparedMessageRecipientPicker: ShareObject {
    private let openDraft: (PeerId, Int64?) -> Void

    init(context: any AppAccountContext, openDraft: @escaping (PeerId, Int64?) -> Void) {
        self.openDraft = openDraft
        super.init(context, limit: 1)
    }

    override var multipleSelection: Bool { false }
    override var mutableSelection: Bool { false }
    override var hasCaptionView: Bool { false }
    override var blockCaptionView: Bool { true }

    override func perform(to peerIds: [PeerId], threadId: Int64?, comment: ChatTextInputState?, sendPaidMessageStars: [PeerId: StarsAmount]) -> Signal<Never, String> {
        if let peerId = peerIds.first {
            DispatchQueue.main.async {
                self.openDraft(peerId, threadId)
            }
        }
        return .complete()
    }
}

private final class MessageFilterImportDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let completion: (Data?) -> Void
    private var data = Data()

    init(completion: @escaping (Data?) -> Void) {
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(AyuMessageFilterLink.allowsImportURL) == true ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              response.url.map(AyuMessageFilterLink.allowsImportURL) == true,
              response.expectedContentLength <= Int64(DocumentRegexFilterList.maximumBytes) else {
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= DocumentRegexFilterList.maximumBytes - self.data.count else {
            dataTask.cancel()
            return
        }
        self.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        completion(error == nil && !data.isEmpty ? data : nil)
    }

    static func download(_ url: URL) -> Signal<Data?, NoError> {
        return Signal { subscriber in
            let delegate = MessageFilterImportDownload { data in
                subscriber.putNext(data)
                subscriber.putCompletion()
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            let task = session.dataTask(with: url)
            task.resume()
            return ActionDisposable { task.cancel() }
        }
    }
}

extension LinkResolver {
    func openPreparedMessage(_ payload: PreparedMessageLink, afterComplete: @escaping (Bool) -> Void) {
        let context = context, window = window, origin = InAppLinkOrigin(analyticsContext)
        let url = payload.url.flatMap { $0.isEmpty ? nil : $0 }
        let text = payload.text.flatMap { $0.isEmpty ? nil : $0 }
        let recipient = payload.recipient.flatMap { $0.isEmpty ? nil : $0 }
        let draft = [url, text].compactMap { $0 }.joined(separator: "\n")
        let start = url.map { $0.utf16.count + 1 } ?? 0
        let selectionRange = url != nil && text != nil ? start..<draft.utf16.count : draft.utf16.count..<draft.utf16.count

        let openDraft: (PeerId, Int64?) -> Void = { [weak context] peerId, threadId in
            guard let context, context.isCurrent else { return }
            confirmLockdownChatNavigation(context: context, peerId: peerId) {
                guard context.isCurrent, !context.sharedContext.lockState.isPasscodeLocked else { return }
                let action: ChatInitialAction? = draft.isEmpty ? nil : .inputText(
                    text: ChatTextInputState(inputText: draft, selectionRange: selectionRange, attributes: []),
                    behavior: .automatic
                )
                let navigation = context.bindings.rootNavigation()
                if let threadId {
                    _ = ForumUI.openTopic(threadId, peerId: peerId, context: context, animated: true, addition: true, initialAction: action).start()
                } else if let current = chatSession(navigation.controller), current.chatLocation == .peer(peerId) {
                    if let action {
                        current.chatInteraction.invokeInitialAction(action: action)
                    }
                } else {
                    context.pushChat(peerId, in: navigation, action: action)
                }
            }
        }
        let proceed: () -> Void = {
            guard context.isCurrent, !context.sharedContext.lockState.isPasscodeLocked,
                  LockdownMode.effectiveRule(for: .links) != .never else {
                afterComplete(false)
                return
            }
            if let recipient {
                let signal: Signal<EnginePeer?, NoError>
                if recipient.hasPrefix("@") {
                    signal = context.engine.peers.resolvePeerByName(name: String(recipient.dropFirst()), referrer: nil) |> filter { $0 != .progress } |> map { $0.result }
                } else {
                    signal = context.engine.peers.resolvePeerByPhone(phone: recipient)
                }
                let resolution = self.pending(signal |> take(1) |> deliverOnMainQueue)
                _ = origin.preserving(resolution).start(next: { peer in
                    guard context.isCurrent else {
                        afterComplete(false)
                        return
                    }
                    if let peer {
                        openDraft(peer.id, nil)
                        afterComplete(true)
                    } else {
                        LoomAppUI.toast(L.alert.userDoesntExists, for: window)
                        afterComplete(false)
                    }
                })
            } else {
                let selection: ShareObject
                if let url, !url.hasPrefix("@") {
                    selection = ShareLinkObject(context, link: url, text: text)
                } else if text != nil {
                    selection = PreparedMessageRecipientPicker(context: context, openDraft: openDraft)
                } else {
                    afterComplete(false)
                    return
                }
                afterComplete(LoomScreens.present("share.modal", context: context, native: ["share": selection], window: window) != nil)
            }
        }

        guard FastSettings.confirmShareLinks else {
            proceed()
            return
        }
        func preview(_ value: String) -> String {
            return value.count > 400 ? String(value.prefix(400)) + "…" : value
        }
        var lines = [L.protection.shareLinkWarning]
        if let recipient { lines.append(L.protection.shareLinkTo(preview(recipient))) }
        if let url { lines.append(L.protection.shareLinkURL(preview(url))) }
        if let text { lines.append(L.protection.shareLinkText(preview(text))) }
        let information = lines.joined(separator: "\n\n")
        let decision = AnalyticsDecision(context: origin.context)
        let complete: (Bool) -> Void = { confirmed in
            decision.resolve { if confirmed { proceed() } else { afterComplete(false) } }
        }
        origin.perform {
            if LockdownMode.effectiveRule(for: .links) != .allow {
                confirmLockdownCategory(for: window, category: .links, title: L.protection.openShareLink, information: information, action: L.inApp.linksOpenLink, blockedInformation: L.lockdown.blockedLinks, completion: complete)
            } else {
                LoomAppUI.ask(information, title: L.protection.openShareLink, ok: L.inApp.linksOpenLink, plain: true, for: window) { answer in
                    complete(answer.ok)
                    decision.dismissed()
                }
            }
        }
    }

    func openMessageFilterLink(_ link: AyuMessageFilterLink) {
        let context = context
        guard context.isCurrent else { return }
        switch link {
        case .unsupported:
            break
        case .settings:
            LoomScreens.open("settings.messagefilters", context: context, presentation: .modal)
        case let .importList(url):
            confirmLockdownCategory(for: context.window, category: .links, title: L.inAppLinks.confirmOpenExternalHeader, information: url.absoluteString, action: L.inAppLinks.confirmOpenExternalOK, blockedInformation: L.lockdown.blockedLinks) { [weak context] confirmed in
                guard confirmed, let context, context.isCurrent else { return }
                let parsed = MessageFilterImportDownload.download(url)
                |> mapToSignal { data -> Signal<DocumentRegexFilterList?, NoError> in
                    guard let data else { return .single(nil) }
                    return Signal { subscriber in
                        let cancellation = DocumentClient.shared.parseRegexFilterList(data) { list in
                            subscriber.putNext(list)
                            subscriber.putCompletion()
                        }
                        return ActionDisposable { cancellation.cancel() }
                    }
                }
                _ = (self.pending(parsed) |> deliverOnMainQueue).startStandalone(next: { [weak context] list in
                    guard let context, context.isCurrent else { return }
                    guard let list else {
                        LoomAppUI.toast(L.messageFilters.importFailed, for: context.window)
                        return
                    }
                    var preferences = LocalMessageFilterPreferences.current
                    preferences.appendPatterns(list.patterns)
                    preferences.save()
                    LoomScreens.open("settings.messagefilters", context: context, presentation: .modal)
                })
            }
        }
    }
}
