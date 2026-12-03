import Postbox
import TelegramCore
import XCTest
@testable import ChatUI

final class ChatAppleVoiceTranscriptionPolicyTests: XCTestCase {
    func testAppleBackendAppliesOnlyToNonSecretChats() {
        XCTAssertTrue(ChatAppleVoiceTranscriptionPolicy.usesApple(enabled: true, namespace: Namespaces.Peer.CloudUser))
        XCTAssertTrue(ChatAppleVoiceTranscriptionPolicy.usesApple(enabled: true, namespace: Namespaces.Peer.CloudChannel))
        XCTAssertFalse(ChatAppleVoiceTranscriptionPolicy.usesApple(enabled: true, namespace: Namespaces.Peer.SecretChat))
        XCTAssertFalse(ChatAppleVoiceTranscriptionPolicy.usesApple(enabled: false, namespace: Namespaces.Peer.CloudUser))
    }

    func testDeniedSpeechPermissionNeverStartsRecognition() {
        XCTAssertFalse(ChatAppleVoiceTranscriptionPolicy.canRecognize(authorized: false))
        XCTAssertTrue(ChatAppleVoiceTranscriptionPolicy.canRecognize(authorized: true))
    }
}
