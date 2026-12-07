import Foundation

/// Tolerant JSON decoding. Helm promises that fields may be added and none named will change
/// meaning, so every model reads by string key, defaults what is missing or mistyped, and keeps
/// unknown enum values as plain strings. Only an item's identity (a slug, a name, an id) is
/// required: an item without one is dropped from its list, never the whole list.
struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

typealias JSONObject = KeyedDecodingContainer<AnyKey>

extension Decoder {
    func object() throws -> JSONObject { try container(keyedBy: AnyKey.self) }
}

extension KeyedDecodingContainer where K == AnyKey {
    /// A field the item cannot exist without. Throws, so a lossy list skips the item.
    func required<T: Decodable>(_ key: String, _ type: T.Type = T.self) throws -> T {
        try decode(T.self, forKey: AnyKey(key))
    }

    /// Nil when missing, null or of another type.
    func optional<T: Decodable>(_ key: String, _ type: T.Type = T.self) -> T? {
        (try? decodeIfPresent(T.self, forKey: AnyKey(key))) ?? nil
    }

    func value<T: Decodable>(_ key: String, default fallback: T) -> T {
        optional(key, T.self) ?? fallback
    }

    /// A list where a bad item is skipped rather than failing the list.
    func list<T: Decodable>(_ key: String, _ type: T.Type = T.self) -> [T] {
        optional(key, LossyArray<T>.self)?.elements ?? []
    }

    /// A string to string map; values of other types are dropped.
    func stringMap(_ key: String) -> [String: String]? {
        guard let nested = try? nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey(key)) else { return nil }
        var out: [String: String] = [:]
        for k in nested.allKeys {
            if let s = try? nested.decode(String.self, forKey: k) { out[k.stringValue] = s }
            else if let n = try? nested.decode(Double.self, forKey: k) { out[k.stringValue] = n.formatted() }
        }
        return out
    }

    func intMap(_ key: String) -> [String: Int] {
        guard let nested = try? nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey(key)) else { return [:] }
        var out: [String: Int] = [:]
        for k in nested.allKeys {
            if let n = try? nested.decode(Int.self, forKey: k) { out[k.stringValue] = n }
        }
        return out
    }
}

struct LossyArray<T: Decodable>: Decodable {
    var elements: [T]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var out: [T] = []
        while !container.isAtEnd {
            if let item = try? container.decode(T.self) {
                out.append(item)
            } else {
                _ = try? container.decode(Skip.self)
            }
        }
        elements = out
    }

    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

/// A JSON body for a write. Only what the writes need: strings, booleans and null.
enum JSONValue: Encodable, Equatable {
    case string(String)
    case bool(Bool)
    case null

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        }
    }

    static func optional(_ s: String?) -> JSONValue {
        s.map(JSONValue.string) ?? .null
    }
}
