import CommonCrypto
import CryptoKit
import Foundation

/// What the library keeps so encrypted notes can be opened again with the password.
/// The password itself is never stored.
public struct VaultRecord: Codable, Equatable {
    public var salt: Data
    public var iterations: Int
    /// The key that encrypts the notes, itself encrypted with a key made from the password.
    public var wrappedKey: Data

    public init(salt: Data, iterations: Int, wrappedKey: Data) {
        self.salt = salt
        self.iterations = iterations
        self.wrappedKey = wrappedKey
    }
}

public enum VaultError: Error {
    case keyDerivationFailed
    case damaged
}

/// Encryption for locked notes: AES-256-GCM, with the key protected by a password (PBKDF2-HMAC-SHA256).
public enum NoteVault {
    /// About a third of a second on a recent Mac: unnoticeable once, slow for anyone guessing passwords.
    public static let defaultIterations = 2_000_000

    private struct Content: Codable {
        var text: String
        var references: [Reference]
    }

    private static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    private static func passwordKey(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let bytes = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBuffer -> Int32 in
            bytes.withUnsafeBufferPointer { passwordBuffer -> Int32 in
                passwordBuffer.withMemoryRebound(to: CChar.self) { chars in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        chars.baseAddress, chars.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(max(iterations, 1)),
                        &derived, derived.count
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw VaultError.keyDerivationFailed }
        return SymmetricKey(data: derived)
    }

    private static func wrap(_ key: SymmetricKey, password: String, iterations: Int) throws -> VaultRecord {
        let salt = randomBytes(16)
        let wrapping = try passwordKey(password, salt: salt, iterations: iterations)
        let raw = key.withUnsafeBytes { Data($0) }
        guard let wrapped = try AES.GCM.seal(raw, using: wrapping).combined else { throw VaultError.damaged }
        return VaultRecord(salt: salt, iterations: iterations, wrappedKey: wrapped)
    }

    /// Starts a new vault protected by `password`.
    public static func create(password: String, iterations: Int = defaultIterations) throws -> (record: VaultRecord, key: SymmetricKey) {
        let key = SymmetricKey(size: .bits256)
        return (try wrap(key, password: password, iterations: iterations), key)
    }

    /// The notes key, or nil when the password is wrong.
    public static func open(_ record: VaultRecord, password: String) -> SymmetricKey? {
        guard let wrapping = try? passwordKey(password, salt: record.salt, iterations: record.iterations),
              let box = try? AES.GCM.SealedBox(combined: record.wrappedKey),
              let raw = try? AES.GCM.open(box, using: wrapping), raw.count == 32
        else { return nil }
        return SymmetricKey(data: raw)
    }

    /// The same notes key under a new password, so notes need not be encrypted again.
    public static func rewrap(_ key: SymmetricKey, password: String, iterations: Int = defaultIterations) throws -> VaultRecord {
        try wrap(key, password: password, iterations: iterations)
    }

    public static func seal(text: String, references: [Reference], key: SymmetricKey) throws -> Data {
        let plain = try JSONEncoder().encode(Content(text: text, references: references))
        guard let sealed = try AES.GCM.seal(plain, using: key).combined else { throw VaultError.damaged }
        return sealed
    }

    public static func unseal(_ sealed: Data, key: SymmetricKey) throws -> (text: String, references: [Reference]) {
        let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: key)
        let content = try JSONDecoder().decode(Content.self, from: plain)
        return (content.text, content.references)
    }
}
