import Foundation

/// What the relay is asked outside the socket. The relay's address always comes from the code on the PC.
enum RelayCall: String, Sendable {
    case challenge, ticket, link, message
}

/// Sends one JSON call to the relay and gives back its JSON, whatever the status.
protocol RelayCalls: Sendable {
    func call(_ call: RelayCall, _ body: JSONValue, at relay: URL) async throws -> JSONValue
}

struct RelayProblem: Error, Equatable, Sendable {
    /// The relay's own code, or `network` or `bad-reply` from here.
    var code: String
    var text: String = ""
    /// The relay's clock, when it says the phone's is off.
    var now: Int64?

    static let network = RelayProblem(code: "network")
    static let badReply = RelayProblem(code: "bad-reply")
    static let notConfigured = RelayProblem(code: "not-configured", text: "This build cannot reach a relay.")
}

/// Lets a phone in for one socket.
struct Ticket: Equatable, Sendable {
    var value: String
    var channel: ChannelID
    /// Add this to the phone's clock to get the relay's, in milliseconds.
    var clockOffset: Int64
    var isPCOnline: Bool?
}

/// Gets tickets. `code` is set for the first link only.
protocol SignIn: Sendable {
    func ticket(relay: URL, bridgeID: String, keys: any DeviceKeys, code: LinkCode?) async throws -> Ticket
}

/// Signs in with the phone's own key: no account and no token on the phone.
struct DeviceSignIn: SignIn {
    /// A clock further off than this cannot be corrected safely.
    static let maxOffset: Int64 = 15 * 60_000

    let relay: any RelayCalls
    var now: @Sendable () -> Date = { .now }

    func ticket(relay url: URL, bridgeID: String, keys: any DeviceKeys, code: LinkCode?) async throws -> Ticket {
        let keyID = keys.keyID
        let clientID = keys.clientID
        let hello = try await ask(.challenge, ["v": 1, "bridgeId": .string(bridgeID), "phoneKeyId": .string(keyID)], at: url)
        guard let challenge = hello["challenge"]?.string, !challenge.isEmpty else { throw RelayProblem.badReply }

        var body: [String: JSONValue] = [
            "v": 1, "bridgeId": .string(bridgeID), "phoneKeyId": .string(keyID), "clientId": .string(clientID), "challenge": .string(challenge),
        ]
        let signed: Data
        if let code {
            signed = Pairing.deviceLinkBytes(bridgeID: bridgeID, keyID: keyID, clientID: clientID, challenge: challenge, relayPart: code.relayPart)
            body["signingKey"] = .string(keys.signingPublicKey.base64URL)
            body["linkPart"] = .string(code.relayPart.base64URL)
        } else {
            signed = Pairing.deviceTicketBytes(bridgeID: bridgeID, keyID: keyID, clientID: clientID, challenge: challenge)
        }
        body["signature"] = .string(try keys.sign(signed).base64URL)

        let sentAt = now().milliseconds
        let reply = try await ask(code == nil ? .ticket : .link, .object(body), at: url)
        return try Self.read(reply, clientID: clientID, sentAt: sentAt, receivedAt: now().milliseconds)
    }

    private func ask(_ call: RelayCall, _ body: JSONValue, at url: URL) async throws -> JSONValue {
        let reply: JSONValue
        do { reply = try await relay.call(call, body, at: url) } catch let problem as RelayProblem { throw problem } catch { throw RelayProblem.network }
        guard reply["ok"]?.bool == true else {
            guard let code = reply["code"]?.string else { throw RelayProblem.badReply }
            throw RelayProblem(code: code, text: reply["error"]?.string ?? "", now: reply["now"]?.int)
        }
        return reply
    }

    static func read(_ reply: JSONValue, clientID: String, sentAt: Int64, receivedAt: Int64) throws -> Ticket {
        guard let value = reply["ticket"]?.string, value.wholeMatch(of: #/[a-f0-9]{64}\.[A-Za-z0-9_\-]{40,96}/#) != nil,
              let epoch = reply["epoch"]?.int, (1...4_294_967_295).contains(epoch),
              let desktop = reply["desktopDeviceId"]?.string, desktop.wholeMatch(of: #/[A-Za-z0-9._\-]{8,128}/#) != nil,
              reply["phoneDeviceId"]?.string == clientID,
              let relayNow = reply["now"]?.int ?? reply["expiresAt"]?.int.map({ $0 - 30_000 })
        else { throw RelayProblem.badReply }
        let offset = clockOffset(relayNow: relayNow, sentAt: sentAt, receivedAt: receivedAt)
        guard abs(offset) <= maxOffset else { throw RelayProblem(code: "clock", now: relayNow) }
        return Ticket(
            value: value, channel: ChannelID(clientID: clientID, epoch: epoch, desktopDeviceID: desktop), clockOffset: offset,
            isPCOnline: reply["desktop"]?.string.map { $0 == "online" }
        )
    }

    /// Zero while the relay's time lies between asking and hearing back.
    static func clockOffset(relayNow: Int64, sentAt: Int64, receivedAt: Int64) -> Int64 {
        if relayNow < sentAt { relayNow - sentAt } else if relayNow > receivedAt { relayNow - receivedAt } else { 0 }
    }
}

/// Where each relay call goes. Not written here: this repository is public.
struct RelayPaths: Sendable {
    var calls: [RelayCall: String]
    var socket: String
    var socketTicketItem: String

    /// From the `RelayPaths` dictionary of an Info.plist, filled when the app is built. Without it
    /// every link attempt says so.
    init(bundle: Bundle = .main) {
        let values = bundle.object(forInfoDictionaryKey: "RelayPaths") as? [String: String] ?? [:]
        self.init(
            calls: Dictionary(uniqueKeysWithValues: values.compactMap { name, path in RelayCall(rawValue: name).map { ($0, path) } }),
            socket: values["socket"] ?? "", socketTicketItem: values["socketTicketItem"] ?? ""
        )
    }

    init(calls: [RelayCall: String], socket: String, socketTicketItem: String) {
        self.calls = calls
        self.socket = socket
        self.socketTicketItem = socketTicketItem
    }
}

/// The real calls, over HTTPS.
struct URLSessionRelay: RelayCalls {
    let paths: RelayPaths
    var session: URLSession = .shared

    func call(_ call: RelayCall, _ body: JSONValue, at relay: URL) async throws -> JSONValue {
        guard let path = paths.calls[call] else { throw RelayProblem.notConfigured }
        var request = URLRequest(url: relay.appending(path: path), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body.data
        let data: Data
        do { data = try await session.data(for: request).0 } catch { throw RelayProblem.network }
        guard data.count <= 1_048_576, let reply = try? JSONValue(parsing: data) else { throw RelayProblem.badReply }
        return reply
    }
}

extension Date {
    var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1_000).rounded()) }
    init(milliseconds: Int64) { self.init(timeIntervalSince1970: Double(milliseconds) / 1_000) }
}
