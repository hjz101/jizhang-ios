import CryptoKit
import Foundation

/// Zero-knowledge AES-256-GCM payload encryption for cloud sync relay.
/// Wire format: `E2EE:v1:<base64(nonce12 || ciphertext || tag16)>`
/// Compatible 1:1 with browser Web Crypto API (HKDF-SHA256 + AES-GCM).
public enum SyncPayloadCrypto {
    public static let prefix = "E2EE:v1:"

    public static func isEncrypted(_ payload: String) -> Bool {
        payload.hasPrefix(prefix)
    }

    public static func deriveKey(passphrase: String, roomCode: String) -> SymmetricKey {
        let ikm = SymmetricKey(data: Data(passphrase.utf8))
        let salt = Data("jizhang-e2ee-v1:\(roomCode.trimmingCharacters(in: .whitespacesAndNewlines))".utf8)
        let info = Data("sync-payload-aes256gcm".utf8)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: info,
            outputByteCount: 32
        )
    }

    public static func encrypt(_ plaintext: String, passphrase: String, roomCode: String) throws -> String {
        let key = deriveKey(passphrase: passphrase, roomCode: roomCode)
        let sealed = try AES.GCM.seal(Data(plaintext.utf8), using: key)
        guard let combined = sealed.combined else {
            throw HTTPSyncError.e2eeEncryptionFailed
        }
        return prefix + combined.base64EncodedString()
    }

    public static func decrypt(_ wireText: String, passphrase: String, roomCode: String) throws -> String {
        guard wireText.hasPrefix(prefix) else {
            throw HTTPSyncError.e2eeDecryptionFailed
        }
        let b64 = String(wireText.dropFirst(prefix.count))
        guard let combined = Data(base64Encoded: b64) else {
            throw HTTPSyncError.e2eeDecryptionFailed
        }
        let key = deriveKey(passphrase: passphrase, roomCode: roomCode)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let opened = try AES.GCM.open(box, using: key)
            guard let text = String(data: opened, encoding: .utf8) else {
                throw HTTPSyncError.e2eeDecryptionFailed
            }
            return text
        } catch {
            throw HTTPSyncError.e2eeDecryptionFailed
        }
    }
}
