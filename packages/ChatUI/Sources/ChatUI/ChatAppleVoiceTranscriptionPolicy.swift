import Postbox
import TelegramCore

enum ChatAppleVoiceTranscriptionPolicy {
    static func usesApple(enabled: Bool, namespace: PeerId.Namespace) -> Bool {
        return enabled && namespace != Namespaces.Peer.SecretChat
    }

    static func canRecognize(authorized: Bool) -> Bool {
        return authorized
    }
}
