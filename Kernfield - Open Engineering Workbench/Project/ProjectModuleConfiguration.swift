import Foundation

/// JSON values keep module settings readable without coupling the project model to solvers.
indirect enum ProjectJSONValue: Codable, Equatable, Sendable {
    case object([String: ProjectJSONValue])
    case array([ProjectJSONValue])
    /// Lists of plain numbers, such as the triangles of picked faces, in one piece:
    /// a project holds millions of them.
    case numbers([Double])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        if var list = try? decoder.unkeyedContainer() {
            self = try Self.list(from: &list)
            return
        }
        // Every failed attempt builds an error, so the most frequent kinds come first.
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else { self = .object(try c.decode([String: ProjectJSONValue].self)) }
    }

    private static func list(from container: inout UnkeyedDecodingContainer) throws -> ProjectJSONValue {
        var numbers: [Double] = []
        numbers.reserveCapacity(container.count ?? 0)
        while !container.isAtEnd, let number = try? container.decode(Double.self) { numbers.append(number) }
        if container.isAtEnd { return numbers.isEmpty ? .array([]) : .numbers(numbers) }
        var values: [ProjectJSONValue] = numbers.map { .number($0) }
        while !container.isAtEnd { values.append(try container.decode(ProjectJSONValue.self)) }
        return .array(values)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .numbers(let v): try c.encode(v)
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

/// Remembers the encoded form of settings. Views ask for it on every redraw, and
/// settings with picked faces hold tens of thousands of triangle numbers.
final class ModuleConfigurationCache {
    private var entries: [String: (value: Any, configuration: ProjectModuleConfiguration)] = [:]

    func configuration<T: Encodable & Equatable>(_ key: String, of value: T) throws -> ProjectModuleConfiguration {
        if let entry = entries[key], let known = entry.value as? T, known == value { return entry.configuration }
        let configuration = try ProjectModuleConfiguration(value)
        entries[key] = (value, configuration)
        return configuration
    }
}
