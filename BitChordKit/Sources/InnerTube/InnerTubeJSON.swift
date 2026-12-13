import BitChordCore
import Foundation

// The JSON model Innertube responses are read through (Android: kotlinx.serialization's JsonElement).

/// A parsed JSON value that keeps object keys in document order.
///
/// Order is not cosmetic here. The parser finds renderers by walking the whole response depth-first
/// and takes "the first one" in several places — the page header before the recommendation shelves,
/// the row's own like button before a neighbour's — and kotlinx.serialization's objects iterate in
/// document order. `JSONSerialization` hands back dictionaries in hash order, which would make
/// "first" mean something different on every run. So responses are parsed with ``parse(_:)``.
///
/// Numbers keep their literal text: Kotlin's `JsonPrimitive.content` is the literal, and reading a
/// width, a millisecond offset or a `"true"` flag works the same whichever way YouTube typed it.
public indirect enum InnerTubeJSON: Hashable, Sendable {
    case null
    case bool(Bool)
    /// The number's literal text, exactly as it appeared.
    case number(String)
    case string(String)
    case array([InnerTubeJSON])
    case object(InnerTubeJSONObject)

    /// Parses UTF-8 JSON text.
    public static func parse(_ data: Data) throws -> InnerTubeJSON {
        try data.withUnsafeBytes { raw in
            var reader = JSONReader(bytes: raw.bindMemory(to: UInt8.self))
            return try reader.parseDocument()
        }
    }

    /// Parses JSON text.
    public static func parse(_ text: String) throws -> InnerTubeJSON {
        try parse(Data(text.utf8))
    }

    /// Compact JSON text for this value (request bodies).
    public func serialized() -> Data {
        var out = [UInt8]()
        out.reserveCapacity(256)
        write(into: &out)
        return Data(out)
    }

    // MARK: Accessors

    public var objectValue: InnerTubeJSONObject? {
        if case .object(let object) = self { return object }
        return nil
    }

    public var arrayValue: [InnerTubeJSON]? {
        if case .array(let array) = self { return array }
        return nil
    }

    /// Kotlin's `JsonPrimitive.contentOrNull`: a string's text, a number's literal, `"true"`/`"false"`
    /// for a boolean, nil for null and for arrays and objects.
    public var primitiveContent: String? {
        switch self {
        case .string(let text): return text
        case .number(let literal): return literal
        case .bool(let value): return value ? "true" : "false"
        case .null, .array, .object: return nil
        }
    }

    /// The value under `key`, when this is an object.
    public subscript(key: String) -> InnerTubeJSON? {
        objectValue?[key]
    }
}

/// A JSON object with its keys in document order. A repeated key keeps its first position and its
/// last value, as kotlinx.serialization does.
public struct InnerTubeJSONObject: Hashable, Sendable {
    public private(set) var keys: [String] = []
    public internal(set) var values: [InnerTubeJSON] = []
    var privateUploadOwner: String?
    private var index: [String: Int] = [:]

    public init() {}

    public init(_ pairs: KeyValuePairs<String, InnerTubeJSON>) {
        for (key, value) in pairs { self[key] = value }
    }

    public subscript(key: String) -> InnerTubeJSON? {
        get { index[key].map { values[$0] } }
        set {
            if let position = index[key] {
                if let newValue {
                    values[position] = newValue
                } else {
                    keys.remove(at: position)
                    values.remove(at: position)
                    index = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
                }
            } else if let newValue {
                index[key] = keys.count
                keys.append(key)
                values.append(newValue)
            }
        }
    }

    public var count: Int { keys.count }
    public var isEmpty: Bool { keys.isEmpty }

    /// Key/value pairs in document order.
    public var entries: Zip2Sequence<[String], [InnerTubeJSON]> { zip(keys, values) }

    public static func == (lhs: InnerTubeJSONObject, rhs: InnerTubeJSONObject) -> Bool {
        lhs.keys == rhs.keys && lhs.values == rhs.values
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(keys)
        hasher.combine(values)
    }
}

/// Malformed JSON, with the byte offset it was noticed at.
public struct InnerTubeJSONError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public let offset: Int
    public var description: String { "Invalid JSON at byte \(offset): \(message)" }
}

// MARK: - Literals (tests and request bodies)

extension InnerTubeJSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(String(value)) }
    public init(arrayLiteral elements: InnerTubeJSON...) { self = .array(elements) }
    public init(nilLiteral: ()) { self = .null }
    public init(dictionaryLiteral elements: (String, InnerTubeJSON)...) {
        var object = InnerTubeJSONObject()
        for (key, value) in elements { object[key] = value }
        self = .object(object)
    }
}
