import Postbox
import TelegramCore
import ChatModeTypes

func gallerySecretTimer(_ message: Message) -> GallerySecretTTLPolicy.Timer? {
    if let timer = message.autoclearTimeout {
        return .init(kind: .autoclear, begin: timer.countdownBeginTime, timeout: timer.timeout)
    }
    if let timer = message.autoremoveAttribute {
        return .init(kind: .autoremove, begin: timer.countdownBeginTime, timeout: timer.timeout)
    }
    return nil
}
