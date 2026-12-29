import Foundation

/// What one message became. Everything it held that could not be used is named, so it can be counted.
struct Decoded: Equatable, Sendable {
    var message: Inbound?
    var unknown: [String] = []
    var malformed: [String] = []
}

/// Collects the names of what did not fit while one message is read.
final class Notes {
    var unknown: [String] = []
    var malformed: [String] = []
}

/// Reads one JSON object. A missing or `null` field is absent; a field of the wrong type is noted
/// and then treated as absent. The `need` functions throw instead, which rejects the whole object.
/// `0`, `""`, `false` and `[]` are values like any other.
///
/// Numbers come from outside too. One beyond the ranges here is noted like a wrong type, so that adding
/// a few of them up, or showing one as a whole number, can never overflow.
struct Fields {
    struct Missing: Error {}

    /// Counts, sizes, tokens and places in a text.
    static let wholes: ClosedRange<Int64> = -1_000_000_000_000...1_000_000_000_000
    /// Milliseconds since 1970, up to the year 9999.
    static let dates: ClosedRange<Double> = 0...253_402_300_799_000
    /// Milliseconds that something takes or has left: about three years.
    static let spans: ClosedRange<Double> = -100_000_000_000...100_000_000_000

    let values: [String: JSONValue]
    let path: String
    let notes: Notes

    init(_ values: [String: JSONValue], path: String, notes: Notes) {
        self.values = values
        self.path = path
        self.notes = notes
    }

    func has(_ key: String) -> Bool { values[key] != nil }
    func isNull(_ key: String) -> Bool { values[key] == .null }
    /// Notes the field and gives the error to throw for it.
    func bad(_ key: String) -> Missing {
        note(key)
        return Missing()
    }

    func note(_ key: String) { notes.malformed.append("\(path).\(key)") }

    private func read<Value>(_ key: String, _ convert: (JSONValue) -> Value?) -> Value? {
        guard let value = values[key], value != .null else { return nil }
        guard let result = convert(value) else {
            note(key)
            return nil
        }
        return result
    }

    private func need<Value>(_ key: String, _ convert: (JSONValue) -> Value?) throws -> Value {
        guard let value = values[key].flatMap(convert) else {
            note(key)
            throw Missing()
        }
        return value
    }

    func string(_ key: String) -> String? { read(key, \.string) }
    func bool(_ key: String) -> Bool? { read(key, \.bool) }
    private static func whole(_ value: JSONValue) -> Int? { value.int.flatMap { wholes.contains($0) ? Int(exactly: $0) : nil } }

    func int(_ key: String) -> Int? { read(key, Self.whole) }
    func int64(_ key: String) -> Int64? { read(key, \.int) }
    func double(_ key: String, in range: ClosedRange<Double> = -1e15...1e15) -> Double? {
        read(key) { $0.double.flatMap { range.contains($0) ? $0 : nil } }
    }
    func date(_ key: String) -> Date? { double(key, in: Self.dates).map { Date(timeIntervalSince1970: $0 / 1_000) } }
    /// From milliseconds to seconds.
    func span(_ key: String) -> TimeInterval? { double(key, in: Self.spans).map { $0 / 1_000 } }
    func object(_ key: String) -> Fields? { read(key, \.object).map { Fields($0, path: "\(path).\(key)", notes: notes) } }
    func strings(_ key: String) -> [String]? { read(key) { value in value.array.flatMap { items in
        let strings = items.compactMap(\.string)
        return strings.count == items.count ? strings : nil
    } } }

    /// An ID that is there but empty is as good as none.
    func id(_ key: String) -> String? { string(key).flatMap { $0.isEmpty ? nil : $0 } }

    func needString(_ key: String) throws -> String { try need(key, \.string) }
    func needID(_ key: String) throws -> String { try need(key) { $0.string.flatMap { $0.isEmpty ? nil : $0 } } }
    func needBool(_ key: String) throws -> Bool { try need(key, \.bool) }
    func needInt(_ key: String) throws -> Int { try need(key, Self.whole) }
    func needArray(_ key: String) throws -> [JSONValue] { try need(key, \.array) }
    func needObject(_ key: String) throws -> Fields { Fields(try need(key, \.object), path: "\(path).\(key)", notes: notes) }

    /// Each element on its own: a bad one is noted and left out, the others stay.
    func list<Value>(_ key: String, _ convert: (Fields, Int) throws -> Value) -> [Value]? {
        read(key, \.array).map { elements($0, key, convert) }
    }

    func needList<Value>(_ key: String, _ convert: (Fields, Int) throws -> Value) throws -> [Value] {
        elements(try needArray(key), key, convert)
    }

    private func elements<Value>(_ items: [JSONValue], _ key: String, _ convert: (Fields, Int) throws -> Value) -> [Value] {
        items.enumerated().compactMap { index, item in
            guard let object = item.object else {
                note("\(key)[]")
                return nil
            }
            // The field that broke it has noted itself.
            return try? convert(Fields(object, path: "\(path).\(key)[]", notes: notes), index)
        }
    }
}
