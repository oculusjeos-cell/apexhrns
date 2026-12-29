import CryptoKit
import Foundation
import Testing
@testable import ApexHRNS

/// The desktop's own test vectors, read from `Tests/Vectors`. Never a skipped test: a missing file,
/// a missing field or a version this code does not know is a failure.
struct Vectors {
    static let knownVersion: Int64 = 5

    enum Problem: Error, Equatable {
        case fileMissing(String), unknownVersion(Int64?), fieldMissing(String), badBytes(String)
    }

    let json: JSONValue

    static func load(_ name: String = "phone-protocol-v1") throws -> Vectors { try Vectors(Data(contentsOf: file(name))) }

    init(_ data: Data) throws {
        json = try JSONValue(parsing: data)
        guard json["version"]?.int == Self.knownVersion else { throw Problem.unknownVersion(json["version"]?.int) }
    }

    private static func file(_ name: String) throws -> URL {
        let bundle = Bundle(for: Marker.self)
        if let url = bundle.url(forResource: name, withExtension: "json")
            ?? bundle.url(forResource: name, withExtension: "json", subdirectory: "Vectors") { return url }
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Vectors/\(name).json")
        guard FileManager.default.fileExists(atPath: source.path(percentEncoded: false)) else { throw Problem.fileMissing(name) }
        return source
    }

    private final class Marker {}

    func value(_ path: String...) throws -> JSONValue {
        var value = json
        for part in path {
            guard let next = value[part] else { throw Problem.fieldMissing(path.joined(separator: "/")) }
            value = next
        }
        return value
    }

    func vector(_ name: String) throws -> Vector { Vector(json: try value("vectors", name), name: name) }

    func key(_ name: String, _ half: String) throws -> Data {
        guard let data = try value("keys", name, half).string.flatMap({ Data(base64URL: $0) }) else { throw Problem.badBytes(name) }
        return data
    }

    func id(_ name: String) throws -> String {
        guard let text = try value("ids", name).string else { throw Problem.fieldMissing(name) }
        return text
    }

    var channel: ChannelID {
        get throws { ChannelID(clientID: try id("clientId"), epoch: 7, desktopDeviceID: try id("desktopDeviceId")) }
    }

    var phoneKeys: SoftwareKeys {
        get throws { try SoftwareKeys(signing: key("phoneSigning", "privateKey"), exchange: key("phoneExchange", "privateKey")) }
    }

    var pcKeys: SoftwareKeys {
        get throws { try SoftwareKeys(signing: key("desktopSigning", "privateKey"), exchange: key("desktopExchange", "privateKey")) }
    }
}

struct Vector {
    let json: JSONValue
    let name: String

    func value(_ path: String...) throws -> JSONValue {
        var value = json
        for part in path {
            guard let next = value[part] else { throw Vectors.Problem.fieldMissing("\(name)/\(path.joined(separator: "/"))") }
            value = next
        }
        return value
    }

    func string(_ path: String...) throws -> String {
        guard let text = try walk(path).string else { throw Vectors.Problem.badBytes("\(name)/\(path)") }
        return text
    }

    func int(_ path: String...) throws -> Int64 {
        guard let number = try walk(path).int else { throw Vectors.Problem.badBytes("\(name)/\(path)") }
        return number
    }

    func hex(_ path: String...) throws -> Data {
        guard let data = try walk(path).string.flatMap({ Data(hex: $0) }) else { throw Vectors.Problem.badBytes("\(name)/\(path)") }
        return data
    }

    func bytes(_ path: String...) throws -> Data {
        guard let data = try walk(path).string.flatMap({ Data(base64URL: $0) }) else { throw Vectors.Problem.badBytes("\(name)/\(path)") }
        return data
    }

    private func walk(_ path: [String]) throws -> JSONValue {
        var value = json
        for part in path {
            guard let next = value[part] else { throw Vectors.Problem.fieldMissing("\(name)/\(path.joined(separator: "/"))") }
            value = next
        }
        return value
    }
}

@Suite("Vector loader")
struct VectorLoaderTests {
    @Test func loadsTheDesktopsFile() throws {
        let vectors = try Vectors.load()
        #expect(try vectors.id("nonce").isEmpty == false)
    }

    @Test func refusesAVersionItDoesNotKnow() {
        #expect(throws: Vectors.Problem.unknownVersion(4)) { try Vectors(Data(#"{"version":4}"#.utf8)) }
        #expect(throws: Vectors.Problem.unknownVersion(6)) { try Vectors(Data(#"{"version":6}"#.utf8)) }
        #expect(throws: Vectors.Problem.unknownVersion(nil)) { try Vectors(Data("{}".utf8)) }
    }

    @Test func failsOnAMissingFile() {
        #expect(throws: Vectors.Problem.fileMissing("no-such-file")) { try Vectors.load("no-such-file") }
    }
}
