import CryptoKit
import Foundation

/// A channel this phone may prove itself on.
struct StoredChannel: Equatable, Codable, Sendable {
    var id: ChannelID
    var desktopExchangeKey: Data
}

/// Where a channel stands. It outlives a socket, so an old frame stays old on the next one.
struct ChannelCounters: Equatable, Sendable {
    var id: ChannelID
    var lastSent: Int64
    var lastAccepted: Int64
}

/// The phone's side of one socket, without the socket: text in, effects out, in order.
/// It pairs, proves, opens and seals. The owner runs it in one place at a time.
struct Handshake {
    enum Effect: Equatable, Sendable {
        case send(String)
        /// Save this: the PC gave the phone a channel.
        case store(StoredChannel)
        /// The saved channel is void. A new pairing follows by itself.
        case forgetChannel
        /// Proved. Everything the phone knew about live changes starts over.
        case ready
        case denied(code: String?, reason: String)
        case presence(isOnline: Bool)
        case message(JSONValue)
        case refused(FrameRefusal)
        /// Something in clear that has no business there, or a pairing frame of another attempt.
        case ignored(String)
        case deauthorized(String)
        /// The last frame was too large and the relay dropped it.
        case tooLarge
        case pong
    }

    private struct Attempt {
        var key: P256.KeyAgreement.PrivateKey
        var requestID: String?
        var desktopKey: Data?
    }

    let id: ChannelID
    private let keys: any DeviceKeys
    private let code: LinkCode?
    /// The PC this phone was linked to. A grant from any other is refused.
    private let fingerprint: String?
    private let label: String
    private var stored: StoredChannel?
    private var nonce: String?
    private var attempt: Attempt?
    private var channel: SecureChannel?
    private(set) var isReady = false
    private(set) var counters: ChannelCounters?

    init(id: ChannelID, keys: any DeviceKeys, stored: StoredChannel?, code: LinkCode?, fingerprint: String?, label: String, counters: ChannelCounters? = nil) {
        self.id = id
        self.keys = keys
        self.code = code
        self.fingerprint = code?.fingerprint ?? fingerprint
        self.label = label
        self.counters = counters?.id == id ? counters : nil
        self.stored = stored?.id == id && code == nil ? stored : nil
    }

    /// The sealed text, or nil while the PC has not accepted this phone's proof.
    mutating func seal(_ message: JSONValue, now: Int64) -> String? {
        guard isReady else { return nil }
        defer { noteCounters() }
        return try? channel?.seal(message.data, operationID: message["id"]?.string, now: now).json.text
    }

    mutating func receive(_ text: String, now: Int64) -> [Effect] {
        guard let frame = try? JSONValue(parsing: text), frame.object != nil else { return [.refused(.badShape)] }
        if frame["ciphertext"] != nil, frame["t"] == nil { return [open(frame, now: now)] }
        guard let type = frame["t"]?.string else { return [.ignored("untyped")] }

        switch type {
        case "presence":
            guard let desktop = frame["desktop"]?.string else { return [.ignored(type)] }
            return [.presence(isOnline: desktop == "online")]
        case "pong": return [.pong]
        case "deauth": return [.deauthorized(frame["reason"]?.string ?? "")]
        case "toast": return [frame["code"]?.string == "frame-too-large" ? .tooLarge : .ignored(type)]
        case "pair.nonce":
            guard let nonce = frame["nonce"]?.string, !nonce.isEmpty else { return [.ignored(type)] }
            self.nonce = nonce
            isReady = false
            attempt = nil
            return stored == nil ? request() : prove()
        case "pair.challenge", "pair.grant", "pair.ready", "pair.denied":
            guard let nonce, frame["nonce"]?.string == nonce else { return [.ignored(type)] }
            switch type {
            case "pair.challenge": return challenge(frame)
            case "pair.grant": return grant(frame)
            case "pair.ready": return ready()
            default: return denied(frame)
            }
        default: return [.ignored("plain.\(type.prefix(40))")]
        }
    }

    // MARK: Steps

    private mutating func open(_ json: JSONValue, now: Int64) -> Effect {
        guard isReady, channel != nil else { return .ignored("sealed before ready") }
        guard let frame = SealedFrame(json) else { return .refused(.badShape) }
        defer { noteCounters() }
        do throws(FrameRefusal) {
            guard let message = try channel?.open(frame, now: now) else { return .refused(.badShape) }
            return .message(message)
        } catch {
            return .refused(error)
        }
    }

    /// A fresh request key every time: the PC takes each one once.
    private mutating func request() -> [Effect] {
        guard let nonce else { return [] }
        let key = P256.KeyAgreement.PrivateKey()
        let requestKey = key.publicKey.x963Representation
        let bytes = Pairing.requestBytes(
            nonce: nonce, clientID: id.clientID, requestKey: requestKey,
            signingKey: keys.signingPublicKey, exchangeKey: keys.exchangePublicKey
        )
        guard let proof = try? keys.sign(bytes) else { return [.denied(code: "bad-keys", reason: "This phone could not use its key.")] }
        attempt = Attempt(key: key)
        var frame: [String: JSONValue] = [
            "v": 1, "t": "pair.request", "clientPublicKey": .string(requestKey.base64URL),
            "deviceSigningPublicKey": .string(keys.signingPublicKey.base64URL),
            "deviceExchangePublicKey": .string(keys.exchangePublicKey.base64URL),
            "proof": .string(proof.base64URL), "deviceLabel": .string(label),
        ]
        if let code { frame["linkProof"] = .string(code.proof(over: bytes).base64URL) }
        return [.send(JSONValue.object(frame).text)]
    }

    private mutating func challenge(_ frame: JSONValue) -> [Effect] {
        guard attempt != nil, let requestID = frame["requestId"]?.string, !requestID.isEmpty,
              let key = frame["desktopPublicKey"]?.string.flatMap({ Data(base64URL: $0) }), key.count == 65
        else { return [.ignored("pair.challenge")] }
        attempt?.requestID = requestID
        attempt?.desktopKey = key
        return []
    }

    private mutating func grant(_ frame: JSONValue) -> [Effect] {
        guard let nonce, let attempt, let requestID = attempt.requestID, let desktopKey = attempt.desktopKey,
              frame["requestId"]?.string == requestID,
              let iv = frame["iv"]?.string.flatMap({ Data(base64URL: $0) }),
              let sealed = frame["ciphertext"]?.string.flatMap({ Data(base64URL: $0) })
        else { return [.ignored("pair.grant")] }
        self.attempt = nil

        guard let publicKey = try? P256.KeyAgreement.PublicKey(x963Representation: desktopKey),
              let shared = try? attempt.key.sharedSecretFromKeyAgreement(with: publicKey),
              let plaintext = try? Pairing.openGrant(
                  iv: iv, sealed: sealed, key: Pairing.grantKey(shared: shared.withUnsafeBytes { Data($0) }, requestID: requestID), requestID: requestID
              ),
              let grant = try? JSONValue(parsing: plaintext),
              grant["epoch"]?.int == id.epoch, grant["desktopDeviceId"]?.string == id.desktopDeviceID,
              grant["phoneDeviceId"]?.string == id.clientID,
              let exchangeKey = grant["desktopExchangePublicKey"]?.string.flatMap({ Data(base64URL: $0) }), exchangeKey.count == 65
        else { return [.denied(code: "bad-grant", reason: "The PC's answer could not be read.")] }

        if let fingerprint {
            let identity = Pairing.grantIdentityBytes(
                requestID: requestID, nonce: nonce, requestKey: attempt.key.publicKey.x963Representation,
                desktopKey: desktopKey, desktopExchangeKey: exchangeKey, id: id
            )
            guard let signingKey = grant["desktopSigningPublicKey"]?.string.flatMap({ Data(base64URL: $0) }),
                  let proof = grant["identityProof"]?.string.flatMap({ Data(base64URL: $0) }),
                  Pairing.fingerprint(signingKey: signingKey, exchangeKey: exchangeKey) == fingerprint,
                  isSigned(identity, by: signingKey, signature: proof)
            else { return [.denied(code: "wrong-pc", reason: "This is not the PC you linked.")] }
        }
        let channel = StoredChannel(id: id, desktopExchangeKey: exchangeKey)
        stored = channel
        // Counters belong to a channel, and this is a new one.
        counters = nil
        return [.store(channel)] + prove()
    }

    private mutating func prove() -> [Effect] {
        guard let nonce, let proof = try? keys.sign(Pairing.proofBytes(nonce: nonce, id: id)) else {
            return [.denied(code: "bad-keys", reason: "This phone could not use its key.")]
        }
        return [.send(JSONValue.object(["v": 1, "t": "pair.prove", "proof": .string(proof.base64URL)]).text)]
    }

    private mutating func ready() -> [Effect] {
        guard !isReady, let stored, let shared = try? keys.sharedSecret(with: stored.desktopExchangeKey) else { return [.ignored("pair.ready")] }
        // Counters go on where they were: they only ever grow within a channel.
        channel = SecureChannel(
            id: id, keys: ChannelKeys(shared: shared, id: id),
            lastSent: counters?.lastSent ?? 0, lastAccepted: counters?.lastAccepted ?? 0
        )
        isReady = true
        return [.ready]
    }

    private mutating func noteCounters() {
        guard let channel else { return }
        counters = ChannelCounters(id: id, lastSent: channel.lastSent, lastAccepted: channel.lastAccepted)
    }

    private mutating func denied(_ frame: JSONValue) -> [Effect] {
        isReady = false
        let code = frame["code"]?.string
        let reason = frame["reason"]?.string ?? ""
        // The one sentence that must be acted on: older desktops send it without a code.
        if stored != nil, code == "proof-rejected" || reason == "device proof was rejected" {
            stored = nil
            return [.forgetChannel] + request()
        }
        attempt = nil
        return [.denied(code: code, reason: reason)]
    }
}
