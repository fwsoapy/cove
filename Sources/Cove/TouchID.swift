import CryptoKit
import Foundation
import LocalAuthentication
import CoveCore

/// The volume password is encrypted to a Secure Enclave key that only works after a fingerprint match.
/// Unlike a biometric Keychain item this needs no developer signature, and unlike an LAContext check in
/// front of a plain Keychain item the fingerprint is enforced by hardware. Adding a fingerprint to the
/// Mac invalidates the key; the next password unlock makes a new one.
enum TouchID {
    private struct Sealed: Codable { let key, ephemeral, box: Data }

    static var isAvailable: Bool {
        SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    static var isEnabled: Bool {
        isAvailable && FileManager.default.fileExists(atPath: Paths.touchID.path)
    }

    private static func derive(_ s: SharedSecret) -> SymmetricKey {
        s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("cove-volume".utf8), outputByteCount: 32)
    }

    static func store(_ password: String) {
        guard isAvailable else { return }
        do {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                               [.privateKeyUsage, .biometryCurrentSet], nil)
            else { throw CoveError("access control") }
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            let ephemeral = P256.KeyAgreement.PrivateKey()
            let secret = derive(try ephemeral.sharedSecretFromKeyAgreement(with: key.publicKey))
            let box = try AES.GCM.seal(Data(password.utf8), using: secret).combined!
            let sealed = Sealed(key: key.dataRepresentation, ephemeral: ephemeral.publicKey.rawRepresentation, box: box)
            try JSONEncoder().encode(sealed).write(to: Paths.touchID, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Paths.touchID.path)
        } catch { log("touch id setup failed") }
    }

    /// Shows the system fingerprint prompt. Blocks, so call it off the main thread. nil = cancelled or no longer valid.
    static func read(context: LAContext) -> String? {
        guard let s = loadJSON(Sealed.self, Paths.touchID) else { return nil }
        context.localizedReason = "unlock Cove"
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: s.key, authenticationContext: context)
            let peer = try P256.KeyAgreement.PublicKey(rawRepresentation: s.ephemeral)
            let secret = derive(try key.sharedSecretFromKeyAgreement(with: peer))
            return String(decoding: try AES.GCM.open(AES.GCM.SealedBox(combined: s.box), using: secret), as: UTF8.self)
        } catch { return nil }
    }

    static func forget() { try? FileManager.default.removeItem(at: Paths.touchID) }
}
