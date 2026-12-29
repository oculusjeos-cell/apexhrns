import Foundation

/// Any JSON. Kept apart from `Codable` for two reasons: signed bytes need one exact spelling,
/// and the PC cuts text by UTF-16 units, which can leave half an emoji that Foundation refuses whole.
enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    var object: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }
    var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
    var string: String? { if case .string(let value) = self { value } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }

    /// Whole numbers, also when written as `5.0` or `5e3`.
    var int: Int64? {
        switch self {
        case .int(let value): value
        case .double(let value): Int64(exactly: value)
        default: nil
        }
    }

    var double: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        default: nil
        }
    }

    subscript(key: String) -> JSONValue? { object?[key] }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int64) { self = .int(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

// MARK: Writing

extension JSONValue {
    /// The spelling `JSON.stringify` gives: no spaces, `/` and non-ASCII as they are. Object keys are sorted.
    var text: String {
        var out = ""
        write(to: &out)
        return out
    }

    var data: Data { Data(text.utf8) }

    private func write(to out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .int(let value): out += String(value)
        case .double(let value):
            if let whole = Int64(exactly: value), abs(value) < 9e15 { out += String(whole) } else { out += value.isFinite ? "\(value)" : "null" }
        case .string(let value): Self.write(value, to: &out)
        case .array(let values):
            out += "["
            for (index, value) in values.enumerated() {
                if index > 0 { out += "," }
                value.write(to: &out)
            }
            out += "]"
        case .object(let values):
            out += "{"
            for (index, key) in values.keys.sorted().enumerated() {
                if index > 0 { out += "," }
                Self.write(key, to: &out)
                out += ":"
                values[key]?.write(to: &out)
            }
            out += "}"
        }
    }

    private static func write(_ value: String, to out: inout String) {
        out += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{00}"..."\u{1F}":
                let hex = String(scalar.value, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}

// MARK: Reading

extension JSONValue {
    struct ParseError: Error, Equatable { var offset: Int }

    /// Strict JSON, except that half of a surrogate pair becomes U+FFFD instead of an error.
    init(parsing data: some Sequence<UInt8>) throws {
        var parser = Parser(bytes: Array(data))
        self = try parser.document()
    }

    init(parsing text: String) throws { try self.init(parsing: text.utf8) }

    private struct Parser {
        static let maxDepth = 128
        let bytes: [UInt8]
        var at = 0
        var depth = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        var peek: UInt8? { at < bytes.count ? bytes[at] : nil }
        var failure: ParseError { ParseError(offset: at) }

        mutating func document() throws -> JSONValue {
            let value = try self.value()
            skipSpace()
            guard at == bytes.count else { throw failure }
            return value
        }

        mutating func skipSpace() {
            while let byte = peek, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { at += 1 }
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard peek == byte else { return false }
            at += 1
            return true
        }

        mutating func word(_ word: StaticString, _ value: JSONValue) throws -> JSONValue {
            for index in 0..<word.utf8CodeUnitCount where !take(word.utf8Start[index]) { throw failure }
            return value
        }

        mutating func value() throws -> JSONValue {
            skipSpace()
            switch peek {
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "{"): return try nested { try $0.object() }
            case UInt8(ascii: "["): return try nested { try $0.array() }
            case UInt8(ascii: "t"): return try word("true", .bool(true))
            case UInt8(ascii: "f"): return try word("false", .bool(false))
            case UInt8(ascii: "n"): return try word("null", .null)
            default: return try number()
            }
        }

        mutating func nested(_ body: (inout Parser) throws -> JSONValue) throws -> JSONValue {
            depth += 1
            guard depth <= Self.maxDepth else { throw failure }
            let value = try body(&self)
            depth -= 1
            return value
        }

        mutating func object() throws -> JSONValue {
            at += 1
            var values: [String: JSONValue] = [:]
            skipSpace()
            if take(UInt8(ascii: "}")) { return .object(values) }
            repeat {
                skipSpace()
                guard peek == UInt8(ascii: "\"") else { throw failure }
                let key = try string()
                skipSpace()
                guard take(UInt8(ascii: ":")) else { throw failure }
                values[key] = try value()
                skipSpace()
            } while take(UInt8(ascii: ","))
            guard take(UInt8(ascii: "}")) else { throw failure }
            return .object(values)
        }

        mutating func array() throws -> JSONValue {
            at += 1
            var values: [JSONValue] = []
            skipSpace()
            if take(UInt8(ascii: "]")) { return .array(values) }
            repeat {
                values.append(try value())
                skipSpace()
            } while take(UInt8(ascii: ","))
            guard take(UInt8(ascii: "]")) else { throw failure }
            return .array(values)
        }

        mutating func digits() throws {
            let start = at
            while let byte = peek, (0x30...0x39).contains(byte) { at += 1 }
            guard at > start else { throw failure }
        }

        mutating func number() throws -> JSONValue {
            let start = at
            _ = take(UInt8(ascii: "-"))
            if take(UInt8(ascii: "0")) {
                if let byte = peek, (0x30...0x39).contains(byte) { throw failure }
            } else {
                try digits()
            }
            var isWhole = true
            if take(UInt8(ascii: ".")) {
                isWhole = false
                try digits()
            }
            if take(UInt8(ascii: "e")) || take(UInt8(ascii: "E")) {
                isWhole = false
                if !take(UInt8(ascii: "+")) { _ = take(UInt8(ascii: "-")) }
                try digits()
            }
            let text = String(decoding: bytes[start..<at], as: UTF8.self)
            if isWhole, let value = Int64(text) { return .int(value) }
            guard let value = Double(text), value.isFinite else { throw failure }
            return .double(value)
        }

        mutating func string() throws -> String {
            at += 1
            var out: [UInt8] = []
            while true {
                let start = at
                while let byte = peek, byte != UInt8(ascii: "\""), byte != UInt8(ascii: "\\"), byte >= 0x20 { at += 1 }
                out += bytes[start..<at]
                guard let byte = peek, byte >= 0x20 else { throw failure }
                at += 1
                if byte == UInt8(ascii: "\"") { return String(decoding: out, as: UTF8.self) }
                try escape(into: &out)
            }
        }

        mutating func escape(into out: inout [UInt8]) throws {
            guard let byte = peek else { throw failure }
            at += 1
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(byte)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "u"):
                let unit = try hexUnit()
                var scalar = Unicode.Scalar(unit)
                if (0xD800...0xDBFF).contains(unit), peek == UInt8(ascii: "\\"), at + 1 < bytes.count, bytes[at + 1] == UInt8(ascii: "u") {
                    let back = at
                    at += 2
                    let low = try hexUnit()
                    if (0xDC00...0xDFFF).contains(low) {
                        scalar = Unicode.Scalar(0x10000 + (UInt32(unit) - 0xD800) << 10 + (UInt32(low) - 0xDC00))
                    } else {
                        at = back
                    }
                }
                out += Array(String(Character(scalar ?? "\u{FFFD}")).utf8)
            default: throw failure
            }
        }

        mutating func hexUnit() throws -> UInt16 {
            guard at + 4 <= bytes.count else { throw failure }
            var unit: UInt16 = 0
            for _ in 0..<4 {
                guard let digit = Character(Unicode.Scalar(bytes[at])).hexDigitValue, bytes[at] < 0x80 else { throw failure }
                unit = unit << 4 | UInt16(digit)
                at += 1
            }
            return unit
        }
    }
}
