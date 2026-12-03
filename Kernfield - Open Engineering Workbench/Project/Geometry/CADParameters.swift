import Foundation

/// A named user parameter (Fusion "Change Parameters"): a number or a formula
/// such as `Spannweite/2`, used by sketch dimensions and feature values.
struct CADParameter: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var expression: String
    var unit: String = "mm"
    var comment: String = ""
}

/// Arithmetic expressions over parameters: + − × ÷, ^, parentheses, unary
/// minus, constants `pi`/`e` and the functions sin, cos, tan (degrees), asin,
/// acos, atan (degrees), sqrt, abs, min, max, round, floor, ceil.
enum CADExpression {
    enum Failure: LocalizedError, Equatable {
        case syntax(String)
        case unknownName(String)
        case cycle(String)
        case notFinite

        var errorDescription: String? {
            switch self {
            case .syntax(let text): return L("Invalid formula: \(text)")
            case .unknownName(let name): return L("Unknown parameter: \(name)")
            case .cycle(let name): return L("Parameter \(name) refers to itself.")
            case .notFinite: return L("The formula does not give a finite number.")
            }
        }
    }

    static func evaluate(_ text: String, variables: [String: Double]) throws -> Double {
        var parser = Parser(text: text, variables: variables)
        let value = try parser.parse()
        guard value.isFinite else { throw Failure.notFinite }
        return value
    }

    /// Parameter names an expression refers to.
    static func references(in text: String) -> Set<String> {
        var names: Set<String> = []
        var current = ""
        for character in text + " " {
            if character.isLetter || character == "_" || (!current.isEmpty && character.isNumber) {
                current.append(character)
            } else {
                if !current.isEmpty, !functions.contains(current.lowercased()), !["pi", "e"].contains(current.lowercased()) { names.insert(current) }
                current = ""
            }
        }
        return names
    }

    private static let functions: Set<String> = ["sin", "cos", "tan", "asin", "acos", "atan", "sqrt", "abs", "min", "max", "round", "floor", "ceil"]

    private struct Parser {
        let characters: [Character]
        let variables: [String: Double]
        var index = 0

        init(text: String, variables: [String: Double]) {
            characters = Array(text.replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-"))
            self.variables = variables
        }

        mutating func parse() throws -> Double {
            let value = try sum()
            skipSpaces()
            guard index == characters.count else { throw Failure.syntax(String(characters)) }
            return value
        }

        private mutating func skipSpaces() { while index < characters.count, characters[index].isWhitespace { index += 1 } }
        private mutating func peek() -> Character? { skipSpaces(); return index < characters.count ? characters[index] : nil }

        private mutating func sum() throws -> Double {
            var value = try product()
            while let c = peek(), c == "+" || c == "-" {
                index += 1
                let rhs = try product()
                value = c == "+" ? value + rhs : value - rhs
            }
            return value
        }

        private mutating func product() throws -> Double {
            var value = try power()
            while let c = peek(), c == "*" || c == "/" {
                index += 1
                let rhs = try power()
                value = c == "*" ? value * rhs : value / rhs
            }
            return value
        }

        private mutating func power() throws -> Double {
            let base = try unary()
            if peek() == "^" {
                index += 1
                return pow(base, try power())
            }
            return base
        }

        private mutating func unary() throws -> Double {
            if peek() == "-" { index += 1; return -(try unary()) }
            if peek() == "+" { index += 1; return try unary() }
            return try primary()
        }

        private mutating func primary() throws -> Double {
            guard let c = peek() else { throw Failure.syntax(String(characters)) }
            if c == "(" {
                index += 1
                let value = try sum()
                guard peek() == ")" else { throw Failure.syntax(String(characters)) }
                index += 1
                return value
            }
            if c.isNumber || c == "." {
                var text = ""
                while index < characters.count, characters[index].isNumber || characters[index] == "." || ((characters[index] == "e" || characters[index] == "E") && index + 1 < characters.count && (characters[index + 1].isNumber || characters[index + 1] == "-")) {
                    text.append(characters[index])
                    if characters[index] == "e" || characters[index] == "E" { index += 1; text.append(characters[index]) }
                    index += 1
                }
                guard let value = Double(text) else { throw Failure.syntax(text) }
                return value
            }
            if c.isLetter || c == "_" {
                var name = ""
                while index < characters.count, characters[index].isLetter || characters[index].isNumber || characters[index] == "_" {
                    name.append(characters[index]); index += 1
                }
                if peek() == "(" {
                    index += 1
                    var arguments = [try sum()]
                    while peek() == ";" { index += 1; arguments.append(try sum()) }
                    guard peek() == ")" else { throw Failure.syntax(String(characters)) }
                    index += 1
                    return try apply(name.lowercased(), arguments)
                }
                switch name.lowercased() {
                case "pi": return .pi
                case "e" where variables[name] == nil: return M_E
                default:
                    guard let value = variables[name] else { throw Failure.unknownName(name) }
                    return value
                }
            }
            throw Failure.syntax(String(characters))
        }

        private func apply(_ function: String, _ a: [Double]) throws -> Double {
            let degrees = Double.pi / 180
            switch (function, a.count) {
            case ("sin", 1): return sin(a[0] * degrees)
            case ("cos", 1): return cos(a[0] * degrees)
            case ("tan", 1): return tan(a[0] * degrees)
            case ("asin", 1): return asin(a[0]) / degrees
            case ("acos", 1): return acos(a[0]) / degrees
            case ("atan", 1): return atan(a[0]) / degrees
            case ("sqrt", 1): return sqrt(a[0])
            case ("abs", 1): return abs(a[0])
            case ("round", 1): return a[0].rounded()
            case ("floor", 1): return floor(a[0])
            case ("ceil", 1): return ceil(a[0])
            case ("min", _) where !a.isEmpty: return a.min()!
            case ("max", _) where !a.isEmpty: return a.max()!
            default: throw Failure.syntax(function)
            }
        }
    }
}

/// Applies the parameter table to the document: every parameter, feature value
/// and sketch dimension that holds a formula gets its current number, then the
/// sketch relations are solved again so dependent geometry follows.
enum CADParameterResolver {
    /// Values of all parameters, in dependency order.
    static func values(of parameters: [CADParameter]) throws -> [String: Double] {
        let byName = Dictionary(parameters.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var values: [String: Double] = [:]
        var visiting: Set<String> = []
        func resolve(_ name: String) throws -> Double {
            if let value = values[name] { return value }
            guard let parameter = byName[name] else { throw CADExpression.Failure.unknownName(name) }
            guard visiting.insert(name).inserted else { throw CADExpression.Failure.cycle(name) }
            var known: [String: Double] = [:]
            for reference in CADExpression.references(in: parameter.expression) where byName[reference] != nil {
                known[reference] = try resolve(reference)
            }
            let value = try CADExpression.evaluate(parameter.expression, variables: known)
            visiting.remove(name)
            values[name] = value
            return value
        }
        for parameter in parameters { _ = try resolve(parameter.name) }
        return values
    }

    /// Returns true when a value changed.
    @discardableResult
    static func apply(_ document: inout CADPartDocument) throws -> Bool {
        let hasFormulas = document.features.contains { !($0.expressions ?? [:]).isEmpty } || document.relations.contains { $0.expression != nil }
        guard hasFormulas else { return false }
        let variables = try values(of: document.parameters)
        var changed = false
        for index in document.features.indices {
            for (key, expression) in document.features[index].expressions ?? [:] {
                let value = try CADExpression.evaluate(expression, variables: variables)
                if document.features[index].parameters[key] != value {
                    document.features[index].parameters[key] = value
                    changed = true
                }
            }
        }
        var relationChanged = false
        for index in document.relations.indices {
            guard let expression = document.relations[index].expression else { continue }
            let value = try CADExpression.evaluate(expression, variables: variables)
            if document.relations[index].value != value {
                document.relations[index].value = value
                relationChanged = true
            }
        }
        if (changed || relationChanged) && !document.relations.isEmpty { try CADSketchRelations.solve(&document) }
        return changed || relationChanged
    }
}
