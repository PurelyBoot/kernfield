import Foundation

/// JSON values keep module settings readable without coupling the project model to solvers.
indirect enum ProjectJSONValue: Codable, Equatable, Sendable {
    case object([String: ProjectJSONValue])
    case array([ProjectJSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([ProjectJSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: ProjectJSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

struct ProjectModuleConfiguration: Codable, Equatable, Sendable {
    var version: Int
    var settings: ProjectJSONValue

    init<T: Encodable>(_ value: T) throws {
        version = 1
        settings = try JSONDecoder().decode(ProjectJSONValue.self, from: JSONEncoder().encode(value))
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        guard version == 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unsupported module configuration version \(version)."))
        }
        return try JSONDecoder().decode(type, from: JSONEncoder().encode(settings))
    }
}
