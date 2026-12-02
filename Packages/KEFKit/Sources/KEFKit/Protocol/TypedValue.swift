/// A value as the speaker API carries it: `{"type": T, T: value}`.
///
/// Key order varies between firmware versions, and the integer width of a path
/// can differ from what clients expect, so decoding reads `type` and accessors
/// (`intValue`…) accept any integer width.
enum TypedValue: Equatable, Sendable {
    case bool(Bool)
    case i16(Int)
    case i32(Int)
    case i64(Int)
    case double(Double)
    case string(String)
    /// A named enumeration such as `kefPhysicalSource` or `kefSpeakerStatus`.
    case enumeration(type: String, value: String)
    /// A type this client doesn't interpret (objects such as `player:player/data`).
    case unknown(type: String, payload: JSONValue)

    init(json: JSONValue) throws(KEFError) {
        guard let type = json["type"]?.stringValue else {
            throw .invalidResponse("typed value without a type: \(json.text.prefix(120))")
        }
        let payload = json[type] ?? .null
        switch (type, payload) {
        case ("bool_", .bool(let value)): self = .bool(value)
        case ("i16_", .int(let value)): self = .i16(Int(value))
        case ("i32_", .int(let value)): self = .i32(Int(value))
        case ("i64_", .int(let value)): self = .i64(Int(value))
        case ("double_", .double(let value)): self = .double(value)
        case ("double_", .int(let value)): self = .double(Double(value))
        case ("string_", .string(let value)): self = .string(value)
        case (_, .string(let value)) where !type.hasSuffix("_"): self = .enumeration(type: type, value: value)
        default: self = .unknown(type: type, payload: payload)
        }
    }

    var json: JSONValue {
        let (type, payload): (String, JSONValue) =
            switch self {
            case .bool(let value): ("bool_", .bool(value))
            case .i16(let value): ("i16_", .int(Int64(value)))
            case .i32(let value): ("i32_", .int(Int64(value)))
            case .i64(let value): ("i64_", .int(Int64(value)))
            case .double(let value): ("double_", .double(value))
            case .string(let value): ("string_", .string(value))
            case .enumeration(let type, let value): (type, .string(value))
            case .unknown(let type, let payload): (type, payload)
            }
        return .object([("type", .string(type)), (type, payload)])
    }

    var intValue: Int? {
        switch self {
        case .i16(let value), .i32(let value), .i64(let value): value
        case .double(let value) where value.rounded() == value: Int(value)
        default: nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    /// Text of a `string_` or of an enumeration value.
    var stringValue: String? {
        switch self {
        case .string(let value), .enumeration(_, let value): value
        default: nil
        }
    }

    static func physicalSource(_ value: PhysicalSource) -> TypedValue {
        .enumeration(type: "kefPhysicalSource", value: value.rawValue)
    }
}
