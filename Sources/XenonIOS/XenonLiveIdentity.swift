import CryptoKit
import Foundation
import Security

/// The player's P-256 key. The account on the server is this key and nothing else.
public struct XenonLiveIdentity: Sendable {
    private enum Key: @unchecked Sendable {
        case enclave(SecureEnclave.P256.Signing.PrivateKey)
        case software(P256.Signing.PrivateKey)
    }

    private let key: Key

    /// A key that is not stored anywhere.
    public init(key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) { self.key = .software(key) }

    private init(_ key: Key) { self.key = key }

    /// The uncompressed point, 65 bytes.
    public var publicKey: Data {
        switch key {
        case .enclave(let key): key.publicKey.x963Representation
        case .software(let key): key.publicKey.x963Representation
        }
    }

    /// The XUID that belongs to the key. On a linked device the account has another one.
    public var xuid: String { "0009" + SHA256.hash(data: publicKey).prefix(6).hex }

    /// r and s, 64 bytes.
    public func sign(_ message: Data) throws -> Data {
        switch key {
        case .enclave(let key): try key.signature(for: message).rawRepresentation
        case .software(let key): try key.signature(for: message).rawRepresentation
        }
    }

    /// The text that a sign-in signs.
    public static func challenge(audience: String, nonce: String, xuid: String) -> Data {
        Data("xenon-live-auth-v1\n\(audience)\n\(nonce)\n\(xuid)".utf8)
    }

    /// The key from the keychain, made the first time: in the Secure Enclave if there is one. A key that cannot be
    /// read is an error, and never replaced: that would lose the account.
    public static func stored() throws -> XenonLiveIdentity {
        if let data = try Keychain.read("player") {
            guard let kind = data.first else { throw Keychain.Failure.damaged }
            let rest = Data(data.dropFirst())
            return XenonLiveIdentity(kind == 1
                ? .enclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: rest))
                : .software(try P256.Signing.PrivateKey(rawRepresentation: rest)))
        }
        if SecureEnclave.isAvailable, let key = try? SecureEnclave.P256.Signing.PrivateKey() {
            try Keychain.add("player", Data([1]) + key.dataRepresentation)
            return XenonLiveIdentity(.enclave(key))
        }
        let key = P256.Signing.PrivateKey()
        try Keychain.add("player", Data([0]) + key.rawRepresentation)
        return XenonLiveIdentity(.software(key))
    }
}

/// Encrypts saves before they leave the device: AES-256-GCM with the tag after the text, as in the examples of the
/// xenon-live SDK. To read a save on another device, the player takes the key there.
public struct SaveCipher: Sendable {
    public let key: SymmetricKey

    public init(key: SymmetricKey = SymmetricKey(size: .bits256)) { self.key = key }

    public static func stored() throws -> SaveCipher {
        if let data = try Keychain.read("saves") {
            return SaveCipher(key: SymmetricKey(data: data))
        }
        let cipher = SaveCipher()
        try Keychain.add("saves", cipher.key.withUnsafeBytes { Data($0) })
        return cipher
    }

    public func encrypt(_ save: Data) throws -> (data: Data, nonce: Data) {
        let box = try AES.GCM.seal(save, using: key)
        return (box.ciphertext + box.tag, Data(box.nonce))
    }

    public func decrypt(_ data: Data, nonce: Data) throws -> Data {
        guard data.count >= 16 else { throw CryptoKitError.incorrectParameterSize }
        return try AES.GCM.open(AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: data.dropLast(16),
                                                  tag: data.suffix(16)), using: key)
    }
}

enum Keychain {
    enum Failure: LocalizedError {
        case status(OSStatus)
        case damaged

        var errorDescription: String? {
            switch self {
            case .status(let status):
                "The keychain answered: \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))."
            case .damaged: "The key in the keychain is damaged."
            }
        }
    }

    private static func item(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "xenon-live", kSecAttrAccount: account]
    }

    static func read(_ account: String) throws -> Data? {
        var found: CFTypeRef?
        let query = item(account).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = found as? Data else { throw Failure.status(status) }
        return data
    }

    static func add(_ account: String, _ data: Data) throws {
        let attributes = item(account).merging([
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.status(status) }
    }
}

extension Sequence<UInt8> {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

extension Data {
    init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        self.init(capacity: digits.count / 2)
        for at in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Character(UnicodeScalar(digits[at])).hexDigitValue,
                  let low = Character(UnicodeScalar(digits[at + 1])).hexDigitValue else { return nil }
            append(UInt8(high << 4 | low))
        }
    }
}
