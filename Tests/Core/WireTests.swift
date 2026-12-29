import CryptoKit
import Foundation
import Testing
@testable import ApexHRNS

@Suite("JSON bytes")
struct JSONTests {
    @Test func writesWhatTheDesktopSigns() {
        let value: JSONValue = ["a/b", "say \"hi\"", "Müller 漢字 🙂", 7, true, .null, "tab\t\u{1}\u{7f}\u{2028}"]
        #expect(value.text == "[\"a/b\",\"say \\\"hi\\\"\",\"Müller 漢字 🙂\",7,true,null,\"tab\\t\\u0001\u{7f}\u{2028}\"]")
    }

    @Test func readsHalfAnEmojiInsteadOfLosingTheMessage() throws {
        // The PC cuts long text by UTF-16 units, which can leave half of a pair.
        let value = try JSONValue(parsing: #"{"a":"cut \ud83d","b":"\ud83d\ude42","c":"\ude42x"}"#)
        #expect(value["a"]?.string == "cut \u{fffd}")
        #expect(value["b"]?.string == "🙂")
        #expect(value["c"]?.string == "\u{fffd}x")
    }

    @Test func keepsWholeNumbersAndEmptyValues() throws {
        let value = try JSONValue(parsing: #" {"n":1800000000000000,"z":0,"e":"","f":false,"l":[],"d":0.5,"x":1e3,"m":-0} "#)
        #expect(value["n"]?.int == 1_800_000_000_000_000)
        #expect(value["z"]?.int == 0)
        #expect(value["e"]?.string == "")
        #expect(value["f"]?.bool == false)
        #expect(value["l"]?.array == [])
        #expect(value["d"]?.double == 0.5)
        #expect(value["x"]?.int == 1_000)
        #expect(value["f"]?.int == nil)
        #expect(value["z"]?.bool == nil)
    }

    @Test(arguments: ["", "{", "[1,]", "{\"a\"}", "{\"a\":1,}", "01", "nul", "\"open", "[1] 2", "\"\\x\"", "\"a\nb\"", "{a:1}", "--1", "1."])
    func refusesWhatIsNotJSON(_ text: String) {
        #expect(throws: (any Error).self) { try JSONValue(parsing: text) }
    }

    @Test func refusesNestingWithoutEnd() {
        let text = String(repeating: "[", count: 100_000)
        #expect(throws: (any Error).self) { try JSONValue(parsing: text) }
    }

    @Test func roundTrips() throws {
        let value: JSONValue = ["a": [1, "two", ["three": .null]], "b": ["": false], "c": .double(0.25)]
        #expect(try JSONValue(parsing: value.text) == value)
    }
}

@Suite("Bytes")
struct BytesTests {
    @Test func bothBase64Forms() {
        let data = Data([0xfb, 0xff, 0xfe, 0x00])
        #expect(data.base64URL == "-__-AA")
        #expect(Data(base64URL: "-__-AA") == data)
        #expect(data.base64EncodedString() == "+//+AA==")
        #expect(Data(base64URL: "+//+AA==") == nil)
        #expect(Data(base64URL: "") == Data())
    }

    @Test func hex() {
        #expect(Data(hex: "00ff10")?.hex == "00ff10")
        #expect(Data(hex: "0") == nil)
        #expect(Data(hex: "zz") == nil)
        #expect(Data(hex: "\u{ff11}1") == nil)
    }

    @Test func checksums() throws {
        let vectors = try Vectors.load()
        let list = try #require(try vectors.value("vectors", "8_fnv1a32").array)
        #expect(list.count == 3)
        for item in list { #expect(fnv1a32(try #require(item["slice"]?.string)) == item["checksum"]?.string) }
    }
}

/// Vectors 4 to 7 come from the desktop version people run. They must pass.
@Suite("Sealed frames")
struct SealedFrameTests {
    let vectors: Vectors
    let id: ChannelID
    let keys: ChannelKeys

    init() throws {
        vectors = try Vectors.load()
        id = try vectors.channel
        let vector = try vectors.vector("4_channel")
        keys = ChannelKeys(shared: try vector.hex("sharedXHex"), id: id, salts: try Self.salts(vector))
    }

    private static func salts(_ vector: Vector) throws -> ChannelSalts {
        ChannelSalts(phone: try vector.string("phoneSalt"), pc: try vector.string("desktopSalt"))
    }

    @Test(arguments: ["4_channel", "6_shared_secret_with_leading_zero"])
    func channelKeys(_ name: String) throws {
        let vector = try vectors.vector(name)
        let shared = try vector.hex("sharedXHex")
        #expect(shared.count == 32)
        let salts = try Self.salts(vector)
        #expect(ChannelSalts.isValid(salts.phone) && ChannelSalts.isValid(salts.pc))
        #expect(try ChannelKeys.secret(shared: shared, id: id, salts: salts) == vector.hex("channelSecretHex"))
        let keys = ChannelKeys(shared: shared, id: id, salts: salts)
        #expect(try keys.phoneToPC.bytes == vector.hex("phoneToDesktopKeyHex"))
        #expect(try keys.pcToPhone.bytes == vector.hex("desktopToPhoneKeyHex"))
    }

    @Test func sharedSecretFromBothSides() throws {
        let vector = try vectors.vector("4_channel")
        let expected = try vector.hex("sharedXHex")
        #expect(try vectors.phoneKeys.sharedSecret(with: vectors.key("desktopExchange", "publicKey")) == expected)
        #expect(try vectors.pcKeys.sharedSecret(with: vectors.key("phoneExchange", "publicKey")) == expected)
    }

    @Test func sharedSecretKeepsItsLeadingZero() throws {
        let vector = try vectors.vector("6_shared_secret_with_leading_zero")
        let phone = try SoftwareKeys(signing: vectors.key("phoneSigning", "privateKey"), exchange: vector.bytes("phoneExchangePrivateKey"))
        let shared = try phone.sharedSecret(with: vector.bytes("desktopExchangePublicKey"))
        #expect(shared.first == 0)
        #expect(shared.count == 32)
        #expect(try shared == vector.hex("sharedXHex"))
        #expect(try phone.exchangePublicKey == vector.bytes("phoneExchangePublicKey"))
    }

    @Test func sealsTheDesktopsExactFrame() throws {
        let vector = try vectors.vector("5_envelopes")
        for (name, side) in [("phoneToDesktop", Side.phone), ("desktopToPhone", .pc)] {
            let expected = try #require(SealedFrame(try vector.value(name, "frame")))
            var channel = SecureChannel(id: id, keys: keys, side: side, lastSent: expected.counter - 1)
            let sealed = try channel.seal(
                Data(try vector.string(name, "plaintext").utf8), operationID: expected.operationID,
                now: expected.expiresAt - SecureChannel.lifetime, iv: expected.iv
            )
            // A slash, a quote and a non-ASCII letter are in the signed ID of this frame.
            #expect(sealed.operationID == "op/1 \"ä\"")
            #expect(try sealed.associatedData == vector.hex(name, "associatedData", "utf8Hex"))
            #expect(sealed == expected)
            #expect(try JSONValue(parsing: sealed.json.text) == vector.value(name, "frame"))
        }
    }

    @Test func opensBothWays() throws {
        let vector = try vectors.vector("5_envelopes")
        for (name, side) in [("phoneToDesktop", Side.pc), ("desktopToPhone", .phone)] {
            let frame = try #require(SealedFrame(try vector.value(name, "frame")))
            var channel = SecureChannel(id: id, keys: keys, side: side)
            let opened = try channel.open(frame, now: 1_800_000_000_000)
            #expect(try opened == JSONValue(parsing: vector.string(name, "plaintext")))
            #expect(channel.lastAccepted == frame.counter)
        }
    }

    @Test func unlinkOverTheConnection() throws {
        let vector = try vectors.vector("14_phone_unlink")
        for (name, side) in [("phoneToDesktop", Side.phone), ("desktopToPhone", .pc)] {
            let expected = try #require(SealedFrame(try vector.value("connection", name, "frame")))
            let text = try vector.string("connection", name, "plaintext")
            var channel = SecureChannel(id: id, keys: keys, side: side, lastSent: expected.counter - 1)
            let sealed = try channel.seal(Data(text.utf8), operationID: expected.operationID, now: expected.expiresAt - SecureChannel.lifetime, iv: expected.iv)
            #expect(try sealed.associatedData == vector.hex("connection", name, "associatedData", "utf8Hex"))
            #expect(sealed == expected)
            var other = SecureChannel(id: id, keys: keys, side: side == .pc ? .phone : .pc)
            let opened = try other.open(expected, now: 1_800_000_000_000)
            #expect(try opened == JSONValue(parsing: text))
            if side == .phone {
                #expect(opened == ["v": 1, "t": "phone.unlink", "id": opened["id"] ?? .null])
                #expect(opened["id"]?.string == expected.operationID)
            } else {
                #expect(Decoded(opened).message == .unlinkResult(id: expected.operationID, ok: true, error: nil))
            }
        }
    }

    @Test(arguments: ["accepted", "replayed", "rollback", "expired"])
    func refusesLikeTheDesktop(_ name: String) throws {
        let vector = try vectors.vector("7_refusals")
        let frame = try #require(SealedFrame(try vector.value(name, "frame")))
        var channel = SecureChannel(id: id, keys: keys, side: .pc, lastAccepted: try vector.int(name, "lastAcceptedCounter"))
        #expect(try result(of: frame, in: &channel, now: try vector.int(name, "now")) == vector.string(name, "result"))
    }

    private func result(of frame: SealedFrame, in channel: inout SecureChannel, now: Int64) -> String {
        do throws(FrameRefusal) {
            _ = try channel.open(frame, now: now)
            return "accepted"
        } catch {
            return error.rawValue
        }
    }

    private func sealed(_ change: (inout SealedFrame) -> Void = { _ in }) throws -> SealedFrame {
        var pc = SecureChannel(id: id, keys: keys, side: .pc)
        var frame = try pc.seal(Data(#"{"t":"x"}"#.utf8), operationID: "one", now: 1_000)
        change(&frame)
        return frame
    }

    @Test func everyRefusal() throws {
        let cases: [(FrameRefusal, (inout SealedFrame) -> Void)] = [
            (.badVersion, { $0.version = 2 }),
            (.unknownEpoch, { $0.epoch = 8 }),
            (.roleMismatch, { $0.role = Side.phone.role }),
            (.receiverMismatch, { $0.receiverDeviceID = "someone-else" }),
            (.expired, { $0.expiresAt = 1_000 }),
            // Everything the seal covers, one at a time.
            (.authFailed, { $0.counter += 1 }),
            (.authFailed, { $0.operationID = "two" }),
            (.authFailed, { $0.expiresAt += 1 }),
            (.authFailed, { $0.senderDeviceID = "someone-else" }),
            (.authFailed, { $0.ciphertext[0] ^= 1 }),
            (.authFailed, { $0.tag[0] ^= 1 }),
            (.authFailed, { $0.iv[0] ^= 1 }),
            (.authFailed, { $0.iv = Data([1]) }),
        ]
        for (expected, change) in cases {
            var phone = SecureChannel(id: id, keys: keys)
            #expect(result(of: try sealed(change), in: &phone, now: 1_000) == expected.rawValue)
            // A bad frame must not move the counter, or one forgery would block the real ones.
            #expect(phone.lastAccepted == 0)
            #expect(result(of: try sealed(), in: &phone, now: 1_000) == "accepted")
            #expect(result(of: try sealed(), in: &phone, now: 1_000) == "replayed_counter")
        }
    }

    @Test func aFrameSentBackToItsSenderIsRefused() throws {
        var phone = SecureChannel(id: id, keys: keys)
        let frame = try phone.seal(Data("{}".utf8), operationID: nil, now: 1_000)
        #expect(result(of: frame, in: &phone, now: 1_000) == "role_mismatch")
    }

    @Test func countersOnlyGrow() throws {
        var phone = SecureChannel(id: id, keys: keys)
        let counters = try [5_000, 5_000, 4_000, 6_000].map { try phone.seal(Data("{}".utf8), operationID: nil, now: $0).counter }
        #expect(counters == [5_000_000, 5_000_001, 5_000_002, 6_000_000])
    }

    @Test func longOperationIDsAreCutAsTheDesktopDoes() throws {
        var phone = SecureChannel(id: id, keys: keys)
        #expect(try phone.seal(Data(), operationID: String(repeating: "é", count: 200), now: 1).operationID.utf16.count == 128)
    }

    @Test func shapesThatAreNoFrames() throws {
        let good = try sealed().json
        #expect(SealedFrame(good) != nil)
        guard case .object(let fields) = good else { return }
        for key in fields.keys {
            var broken = fields
            broken[key] = nil
            #expect(SealedFrame(.object(broken)) == nil, "without \(key)")
        }
        var negative = fields
        negative["counter"] = -1
        #expect(SealedFrame(.object(negative)) == nil)
        #expect(SealedFrame([]) == nil)
    }
}

/// Provisional: vectors 1, 2, 3 and 9 to 13 are the desktop's new link, notification and one-shot
/// formats, not yet run end to end against a relay. If a byte changes, the file's version goes up and the loader refuses it.
@Suite("Provisional formats")
struct ProvisionalVectorTests {
    let vectors: Vectors
    let phone: SoftwareKeys

    init() throws {
        vectors = try Vectors.load()
        phone = try vectors.phoneKeys
    }

    private func requestBytes() throws -> Data {
        Pairing.requestBytes(
            nonce: try vectors.id("nonce"), clientID: try vectors.id("clientId"), requestKey: try vectors.key("phoneRequest", "publicKey"),
            signingKey: phone.signingPublicKey, exchangeKey: phone.exchangePublicKey
        )
    }

    @Test func names() throws {
        #expect(try phone.keyID == vectors.id("phoneKeyId"))
        #expect(try phone.clientID == vectors.id("clientId"))
    }

    @Test func pairRequest() throws {
        let vector = try vectors.vector("1_pair_request")
        let bytes = try requestBytes()
        #expect(try bytes == vector.hex("signedText", "utf8Hex"))
        #expect(isSigned(bytes, by: phone.signingPublicKey, signature: try vector.bytes("proof")))
        #expect(isSigned(bytes, by: phone.signingPublicKey, signature: try phone.sign(bytes)))
        #expect(!isSigned(bytes + Data([0]), by: phone.signingPublicKey, signature: try vector.bytes("proof")))
    }

    @Test func grant() throws {
        let vector = try vectors.vector("2_grant")
        let requestID = try vector.string("requestId")
        let request = try P256.KeyAgreement.PrivateKey(rawRepresentation: vectors.key("phoneRequest", "privateKey"))
        let desktopKey = try vector.bytes("desktopPublicKey")
        let shared = try request.sharedSecretFromKeyAgreement(with: .init(x963Representation: desktopKey)).withUnsafeBytes { Data($0) }
        #expect(try shared == vector.hex("sharedXHex"))
        let key = Pairing.grantKey(shared: shared, requestID: requestID)
        #expect(try key.bytes == vector.hex("keyHex"))
        let opened = try Pairing.openGrant(iv: vector.bytes("iv"), sealed: vector.bytes("ciphertext"), key: key, requestID: requestID)
        #expect(try String(decoding: opened, as: UTF8.self) == vector.string("opened"))
        #expect(try Pairing.sealGrant(opened, iv: vector.bytes("iv"), key: key, requestID: requestID) == vector.bytes("ciphertext"))

        let pc = try vectors.pcKeys
        let identity = Pairing.grantIdentityBytes(
            requestID: requestID, nonce: try vectors.id("nonce"), requestKey: request.publicKey.x963Representation,
            desktopKey: desktopKey, desktopExchangeKey: pc.exchangePublicKey, id: try vectors.channel
        )
        #expect(try identity == vector.hex("identitySignedText", "utf8Hex"))
        #expect(isSigned(identity, by: pc.signingPublicKey, signature: try vector.bytes("identityProof")))
    }

    @Test func pairProof() throws {
        let vector = try vectors.vector("3_pair_prove")
        let bytes = Pairing.proofBytes(nonce: try vectors.id("nonce"), id: try vectors.channel, salt: try vector.string("fields", "salt"))
        #expect(try bytes == vector.hex("signedText", "utf8Hex"))
        #expect(isSigned(bytes, by: phone.signingPublicKey, signature: try vector.bytes("proof")))
    }

    @Test func whatTheGrantTells() throws {
        let grant = try JSONValue(parsing: vectors.vector("2_grant").string("opened"))
        #expect(grant["desktopName"]?.string == #"Desk/PC "é""#)
        #expect(grant["linkedAt"].plausibleTime == 1_799_999_940_000)
    }

    @Test func removalNotice() throws {
        let vector = try vectors.vector("13_removal")
        let notice = try #require(RemovalNotice(vector.json))
        #expect(try RemovalNotice.signedBytes(keyID: notice.keyID, date: notice.date) == vector.hex("signedText", "utf8Hex"))
        var link = SavedLink(
            fingerprint: "f", relay: URL(string: "https://relay.invalid")!, bridgeID: "b", keys: phone.saved,
            pcSigningKey: try vectors.pcKeys.signingPublicKey, linkedAt: 1_799_999_940_000
        )
        #expect(notice.isProof(for: phone.keyID, of: link))
        #expect(!notice.isProof(for: "another", of: link))
        link.linkedAt = notice.date
        #expect(!notice.isProof(for: phone.keyID, of: link))
        link.linkedAt = nil
        #expect(!notice.isProof(for: phone.keyID, of: link))
    }

    @Test func relayPaths() throws {
        for call in [RelayCall.challenge, .ticket, .link, .message] {
            #expect(try "/" + RelayPaths.path(of: call) == vectors.value("relayPaths", call.rawValue).string)
        }
        #expect(try "/" + RelayPaths.socket == vectors.value("relayPaths", "socket").string)
    }

    /// Anyone can make a link, so its name is only a label and cannot dress up as more.
    @Test func aNameInALinkIsOnlyALabel() throws {
        let link = try vectors.vector("9_link").string("text")
        let bare = String(link.prefix(upTo: try #require(link.range(of: "&n=")).lowerBound))
        #expect(try LinkCode(bare).pcName == nil)
        #expect(try LinkCode(bare + "&n=").pcName == nil)
        #expect(try LinkCode(bare + "&n=%20%0A").pcName == nil)
        #expect(try LinkCode(bare + "&n=%E2%80%AEStu%0Adio%E2%80%8B&later=1").pcName == "Studio")
        #expect(try LinkCode(bare + "&n=" + String(repeating: "a", count: 300)).pcName?.count == 80)
        #expect(try LinkCode(bare + "&n=a" + String(repeating: "%CC%81", count: 200)).pcName?.utf8.count == 401)
        #expect(try LinkCode(link).fingerprint == LinkCode(bare).fingerprint)
    }

    @Test func linkCode() throws {
        let vector = try vectors.vector("9_link")
        let pc = try vectors.pcKeys
        let code = try LinkCode(vector.string("text"))
        #expect(try code.relay.absoluteString == vector.string("relayUrl"))
        #expect(try code.bridgeID == vectors.id("bridgeId"))
        #expect(try code.secret == vector.bytes("secret"))
        #expect(code.expiresAt == Date(timeIntervalSince1970: TimeInterval(try vector.int("expiresAtSeconds"))))
        #expect(try code.fingerprint == vector.string("fingerprint"))
        #expect(Pairing.fingerprint(signingKey: pc.signingPublicKey, exchangeKey: pc.exchangePublicKey) == code.fingerprint)
        #expect(try code.pcName == vector.string("name"))
        #expect(try code.relayPart == vector.bytes("relayPart"))
        #expect(try code.relayPart.sha256.base64URL == vector.string("relayPartHash"))
        #expect(try code.desktopPart == vector.bytes("desktopPart"))
        #expect(try code.proof(over: try requestBytes()) == vector.bytes("linkProof"))
        #expect(try code.shortCode == vector.string("checkCode"))
        #expect(LinkState(phase: .connecting, fingerprint: code.fingerprint).shortCode == code.shortCode)
        #expect(LinkState.notLinked.shortCode == nil)
    }

    @Test func aShortCodeNeedsAWholeFingerprint() throws {
        #expect(Pairing.shortCode(of: Data(repeating: 0, count: 32).base64URL) == "0000 0000")
        #expect(Pairing.shortCode(of: Data(repeating: 0xff, count: 32).base64URL) == "ZZZZ ZZZZ")
        for count in [0, 5, 31, 33] { #expect(Pairing.shortCode(of: Data(repeating: 1, count: count).base64URL) == nil) }
        let good = try LinkCode(vectors.vector("9_link").string("text"))
        let link = try vectors.vector("9_link").string("text")
        for broken in ["", String(good.fingerprint.dropLast(2)), good.fingerprint + "AA", "not a fingerprint"] {
            #expect(throws: LinkCode.Problem.notAnApexCode, "\(broken)") { try LinkCode(link.replacingOccurrences(of: good.fingerprint, with: broken)) }
        }
    }

    /// The same link as a person taps it in a text.
    @Test func theSpellingWithSlashes() throws {
        let good = try vectors.vector("9_link").string("text")
        func spelled(_ start: String) -> String { good.replacingOccurrences(of: "apexhrns:link?", with: start) }
        #expect(spelled("apexhrns://link?") != good)
        #expect(try LinkCode(spelled("apexhrns://link?")) == LinkCode(good))
        #expect(try LinkCode(" " + spelled("APEXHRNS://link?") + "\n") == LinkCode(good))
        for start in [
            "apexhrns://other?", "apexhrns://link/extra?", "apexhrns://link/?", "apexhrns:///link?", "apexhrns://link:1?", "apexhrns://me@link?",
            "apexhrns://link.example.com?", "apexhrns:/link?", "apexhrns:link/extra?",
        ] {
            #expect(throws: LinkCode.Problem.notAnApexCode, "\(start)") { try LinkCode(spelled(start)) }
        }
        let slashed = spelled("apexhrns://link?")
        for text in [slashed + "&v=1", slashed + "&x=" + String(repeating: "a", count: 2_048)] {
            #expect(throws: LinkCode.Problem.notAnApexCode) { try LinkCode(text) }
        }
    }

    @Test func codesThatAreNotOurs() throws {
        let good = try vectors.vector("9_link").string("text")
        for text in [
            "", "hello", "https://relay.invalid", good.replacingOccurrences(of: "apexhrns:", with: "other:"), good + "&v=1",
            good.replacingOccurrences(of: "https", with: "http"), good.replacingOccurrences(of: "&s=", with: "&s=x"),
        ] {
            #expect(throws: LinkCode.Problem.notAnApexCode, "\(text)") { try LinkCode(text) }
        }
        #expect(throws: LinkCode.Problem.newerVersion) { try LinkCode(good.replacingOccurrences(of: "v=1", with: "v=2")) }
    }

    @Test func deviceSignIn() throws {
        let vector = try vectors.vector("10_device_sign_in")
        let bridge = try vectors.id("bridgeId")
        let challenge = try vector.string("challenge")
        let ticket = Pairing.deviceTicketBytes(bridgeID: bridge, keyID: phone.keyID, clientID: phone.clientID, challenge: challenge)
        #expect(try ticket == vector.hex("ticket", "signedText", "utf8Hex"))
        #expect(isSigned(ticket, by: phone.signingPublicKey, signature: try vector.bytes("ticket", "signature")))
        let link = Pairing.deviceLinkBytes(
            bridgeID: bridge, keyID: phone.keyID, clientID: phone.clientID, challenge: challenge,
            relayPart: try vectors.vector("9_link").bytes("relayPart")
        )
        #expect(try link == vector.hex("link", "signedText", "utf8Hex"))
        #expect(isSigned(link, by: phone.signingPublicKey, signature: try vector.bytes("link", "signature")))
    }

    @Test func push() throws {
        let vector = try vectors.vector("11_push")
        let install = try vector.string("installId")
        let blob = try vector.value("blob")
        let collapse = try vector.string("blob", "collapse")
        #expect(PushSeal.collapseID("approval", "approval-vector-1") == collapse)
        #expect(try PushSeal.chatReference(try vector.string("sessionRef", "sessionId")) == vector.string("sessionRef", "ref"))
        #expect(try PushSeal.associatedData(installID: install, event: "approval", collapse: collapse) == vector.hex("associatedData", "utf8Hex"))
        let key = try vector.bytes("notifyKey")
        #expect(try PushSeal.open(blob, key: key, installID: install) == JSONValue(parsing: vector.string("opened")))
        #expect(PushSeal.open(blob, key: key, installID: "another") == nil)
    }

    @Test func oneShot() throws {
        let vector = try vectors.vector("12_one_shot")
        let pc = try vectors.pcKeys
        let message = try vector.value("request", "message")
        let request = try OneShotRequest(
            JSONValue(parsing: vector.string("request", "opened")), bridgeID: vectors.id("bridgeId"), keys: phone,
            desktopExchangeKey: pc.exchangePublicKey, now: vector.int("request", "message", "ts"),
            messageID: vector.string("request", "message", "messageId"), salt: vector.bytes("request", "message", "salt"),
            iv: vector.bytes("request", "message", "iv")
        )
        #expect(try request.associatedData(from: .phone) == vector.hex("request", "associatedData", "utf8Hex"))
        #expect(try OneShotRequest.key(shared: try vector.hex("sharedXHex"), salt: request.salt, sender: .phone).bytes == vector.hex("request", "keyHex"))
        #expect(try OneShotRequest.key(shared: try vector.hex("sharedXHex"), salt: request.salt, sender: .pc).bytes == vector.hex("reply", "keyHex"))
        let opened = try open(message, with: vector.hex("request", "keyHex"), data: request.associatedData(from: .phone))
        #expect(try opened == JSONValue(parsing: vector.string("request", "opened")))
        #expect(isSigned(try vector.hex("request", "signedText", "utf8Hex"), by: phone.signingPublicKey, signature: try vector.bytes("request", "message", "signature")))

        let sent = OneShotRequest(
            bridgeID: request.bridgeID, keyID: request.keyID, messageID: request.messageID, timestamp: request.timestamp, salt: request.salt,
            iv: request.iv, ciphertext: try vector.bytes("request", "message", "ciphertext"), tag: try vector.bytes("request", "message", "tag"),
            signature: try vector.bytes("request", "message", "signature")
        )
        #expect(try sent.sealedHash == vector.string("request", "sealedHash"))
        #expect(try sent.signedBytes == vector.hex("request", "signedText", "utf8Hex"))
        #expect(sent.json == message)
        #expect(isSigned(request.signedBytes, by: phone.signingPublicKey, signature: request.signature))

        let reply = request.open(reply: try vector.value("reply", "message"), keys: phone, desktopExchangeKey: pc.exchangePublicKey)
        #expect(try reply == JSONValue(parsing: vector.string("reply", "opened")))
        #expect(QuickAnswer.read(try #require(reply)) == .done(.allowed))
    }

    /// One field only, so the sealed bytes are the desktop's too.
    @Test func unlinkWithoutAConnection() throws {
        let vector = try vectors.vector("14_phone_unlink")
        let pc = try vectors.pcKeys
        let message = try vector.value("oneShot", "request", "message")
        let request = try OneShotRequest(
            ["type": "phone.unlink"], bridgeID: vectors.id("bridgeId"), keys: phone, desktopExchangeKey: pc.exchangePublicKey,
            now: vector.int("oneShot", "request", "message", "ts"), messageID: vector.string("oneShot", "request", "message", "messageId"),
            salt: vector.bytes("oneShot", "request", "message", "salt"), iv: vector.bytes("oneShot", "request", "message", "iv")
        )
        #expect(try JSONValue(parsing: vector.string("oneShot", "request", "opened")) == ["type": "phone.unlink"])
        #expect(try request.ciphertext == vector.bytes("oneShot", "request", "message", "ciphertext"))
        #expect(try request.tag == vector.bytes("oneShot", "request", "message", "tag"))
        #expect(try request.sealedHash == vector.string("oneShot", "request", "sealedHash"))
        #expect(try request.signedBytes == vector.hex("oneShot", "request", "signedText", "utf8Hex"))
        #expect(isSigned(request.signedBytes, by: phone.signingPublicKey, signature: try vector.bytes("oneShot", "request", "message", "signature")))
        #expect(OneShotRequest(reading: message).json == message)

        let reply = request.open(reply: try vector.value("oneShot", "reply", "message"), keys: phone, desktopExchangeKey: pc.exchangePublicKey)
        #expect(try reply == JSONValue(parsing: vector.string("oneShot", "reply", "opened")))
        #expect(reply?["ok"]?.bool == true)
    }

    private func open(_ message: JSONValue, with key: Data, data: Data) throws -> JSONValue {
        func bytes(_ name: String) throws -> Data { try #require(message[name]?.string.flatMap { Data(base64URL: $0) }) }
        let box = try AES.GCM.SealedBox(nonce: .init(data: bytes("iv")), ciphertext: bytes("ciphertext"), tag: bytes("tag"))
        return try JSONValue(parsing: AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: data))
    }
}
