import BasicAlerts
import AppAnalytics
import InAppSettings
import InputDataUI
import Postbox
import TelegramContext
import TelegramCore
import TelegramUtils
import TGUIKit

public enum StoryModalController<Context: AccountContextProtocol> {
    public static func make(context: Context, stories: StoryContentContext, initialId: StoryInitialIndex?, analyticsContext: AnalyticsContext? = nil) -> ModalViewController? {
        guard let environment = InputDataUIHooks.shared.loomEnvironment(darkAppearance) else { return nil }
        let screen = StoryViewerLoomLibrary.make(context: context, stories: stories, initialId: initialId, analyticsContext: analyticsContext)
        return LoomScreens.make(
            .bundled(id: "stories.viewer", bundle: .module),
            environment: environment,
            account: context,
            state: screen.state,
            libraries: screen.libraries,
            media: screen.media,
            layers: screen.layers,
            images: screen.images,
            modal: screen.modal,
            presentation: darkAppearance,
            meta: screen.meta,
            onClose: screen.onClose
        ) as? ModalViewController
    }

    public static func ShowStories(context: Context, isHidden: Bool, initialId: StoryInitialIndex?, singlePeer: Bool = false, analyticsContext: AnalyticsContext? = nil) {
        confirmOpening(context: context) {
            StoryViewerLoomLibrary.showStories(context: context, isHidden: isHidden, initialId: initialId, singlePeer: singlePeer, analyticsContext: analyticsContext, make: make)
        }
    }

    public static func ShowSingleStory(context: Context, storyId: StoryId, initialId: StoryInitialIndex?, readGlobally: Bool = true, emptyCallback: (() -> Void)? = nil, analyticsContext: AnalyticsContext? = nil) {
        confirmOpening(context: context) {
            StoryViewerLoomLibrary.showSingleStory(context: context, storyId: storyId, initialId: initialId, readGlobally: readGlobally, emptyCallback: emptyCallback, analyticsContext: analyticsContext, make: make)
        }
    }

    public static func ShowListStory(context: Context, listContext: StoryListContext, peerId: PeerId, initialId: StoryInitialIndex?, analyticsContext: AnalyticsContext? = nil) {
        confirmOpening(context: context) {
            StoryViewerLoomLibrary.showListStory(context: context, listContext: listContext, peerId: peerId, initialId: initialId, analyticsContext: analyticsContext, make: make)
        }
    }

    private static func confirmOpening(context: Context, proceed: @escaping () -> Void) {
        guard GhostModePreferences.asksBeforeOpeningStory else {
            proceed()
            return
        }
        verifyAlert(for: context.window, header: L.ghostMode.title, information: L.ghostMode.storyInfo, ok: L.ghostMode.openStory) { _ in
            proceed()
        }
    }
}
