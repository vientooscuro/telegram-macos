import Foundation
#if canImport(CommonCrypto) && canImport(Security)
import CommonCrypto
import Security
#endif

public struct ArchiveLockCredential: Codable, Equatable {
    public static let minimumLength = 4
    public static let maximumBytes = 256

    public let authorizationID: Data
    private let salt: Data
    private let verifier: Data
    private let biometricOptIn: Bool?

    public var usesBiometrics: Bool { biometricOptIn == true }

    public func withBiometrics(_ enabled: Bool) -> Self {
        return Self(authorizationID: authorizationID, salt: salt, verifier: verifier, biometricOptIn: enabled ? true : nil)
    }

    var isValid: Bool {
        return authorizationID.count == 32 && salt.count == 32 && verifier.count == 32
    }

    public static func make(password: String, authorizationID: Data? = nil) -> Self? {
        guard password.count >= minimumLength, password.utf8.count <= maximumBytes,
              let salt = randomBytes(), let identifier = authorizationID ?? randomBytes(), identifier.count == 32,
              let verifier = derive(password: password, salt: salt) else { return nil }
        return Self(authorizationID: identifier, salt: salt, verifier: verifier, biometricOptIn: nil)
    }

    public func verifies(password: String) -> Bool {
        guard isValid, password.count >= Self.minimumLength, password.utf8.count <= Self.maximumBytes,
              let candidate = Self.derive(password: password, salt: salt) else { return false }
        return zip(candidate, verifier).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func randomBytes() -> Data? {
        #if canImport(CommonCrypto) && canImport(Security)
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
        #else
        return nil
        #endif
    }

    private static func derive(password: String, salt: Data) -> Data? {
        #if canImport(CommonCrypto) && canImport(Security)
        var result = [UInt8](repeating: 0, count: 32)
        let count = result.count
        let status = password.withCString { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes, password.utf8.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 210_000, &result, count)
            }
        }
        return status == kCCSuccess ? Data(result) : nil
        #else
        return nil
        #endif
    }
}
