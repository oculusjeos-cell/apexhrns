import CryptoKit
import Foundation
import Security

/// The phone's two lasting keys. Public keys are 65-byte uncompressed points.
protocol DeviceKeys: Sendable {
    var signingPublicKey: Data { get }
    var exchangePublicKey: Data { get }
    /// ECDSA over SHA-256, as 64 bytes `r || s`.
    func sign(_ message: Data) throws -> Data
    /// The x coordinate, always 32 bytes, also when it starts with zeros.
    func sharedSecret(with publicKey: Data) throws -> Data
}

extension DeviceKeys {
    /// This phone's name for the PC and the relay: the hash of its signing key.
    var keyID: String { signingPublicKey.sha256.base64URL }
    var clientID: String { "dk." + keyID }
}

/// Keys in memory. For tests, the simulator, and one-time keys.
struct SoftwareKeys: DeviceKeys {
    private let signing: P256.Signing.PrivateKey
    private let exchange: P256.KeyAgreement.PrivateKey

    init() {
        signing = P256.Signing.PrivateKey()
        exchange = P256.KeyAgreement.PrivateKey()
    }

    init(signing: Data, exchange: Data) throws {
        self.signing = try P256.Signing.PrivateKey(rawRepresentation: signing)
        self.exchange = try P256.KeyAgreement.PrivateKey(rawRepresentation: exchange)
    }

    var signingPublicKey: Data { signing.publicKey.x963Representation }
    var exchangePublicKey: Data { exchange.publicKey.x963Representation }

    func sign(_ message: Data) throws -> Data { try signing.signature(for: message).rawRepresentation }

    func sharedSecret(with publicKey: Data) throws -> Data {
        try exchange.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: publicKey)).bytes
    }

    var saved: SavedKeys { SavedKeys(isEnclave: false, signing: signing.rawRepresentation, exchange: exchange.rawRepresentation) }
}

/// Keys that never leave the phone's security chip. They work after the first unlock, so the
/// lock screen can answer. No simulator and no GitHub Mac can prove this one: it needs an iPhone.
struct EnclaveKeys: DeviceKeys {
    private let signing: SecureEnclave.P256.Signing.PrivateKey
    private let exchange: SecureEnclave.P256.KeyAgreement.PrivateKey

    static var isAvailable: Bool { SecureEnclave.isAvailable }

    init() throws {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error) else {
            if let error { throw error.takeRetainedValue() }
            throw CocoaError(.featureUnsupported)
        }
        signing = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        exchange = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
    }

    /// From what `saved` gave. The data is of no use on any other device.
    init(signing: Data, exchange: Data) throws {
        self.signing = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: signing)
        self.exchange = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: exchange)
    }

    var signingPublicKey: Data { signing.publicKey.x963Representation }
    var exchangePublicKey: Data { exchange.publicKey.x963Representation }

    func sign(_ message: Data) throws -> Data { try signing.signature(for: message).rawRepresentation }

    func sharedSecret(with publicKey: Data) throws -> Data {
        try exchange.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: publicKey)).bytes
    }

    var saved: SavedKeys { SavedKeys(isEnclave: true, signing: signing.dataRepresentation, exchange: exchange.dataRepresentation) }
}

/// What goes into the keychain.
struct SavedKeys: Codable, Equatable, Sendable {
    var isEnclave: Bool
    var signing: Data
    var exchange: Data

    func open() throws -> any DeviceKeys {
        if isEnclave { try EnclaveKeys(signing: signing, exchange: exchange) } else { try SoftwareKeys(signing: signing, exchange: exchange) }
    }

    /// New keys, in the chip when there is one.
    static func make() throws -> SavedKeys {
        try EnclaveKeys.isAvailable ? EnclaveKeys().saved : SoftwareKeys().saved
    }
}

private extension SharedSecret {
    var bytes: Data { withUnsafeBytes { Data($0) } }
}

/// ECDSA over SHA-256, both given as raw bytes.
func isSigned(_ message: Data, by publicKey: Data, signature: Data) -> Bool {
    guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
          let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
    return key.isValidSignature(signature, for: message)
}
