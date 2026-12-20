import Foundation

/// What a pocket calculator does: numbers, the four operations, powers, percent, brackets, a few
/// constants and functions. Written by hand on purpose: the expression evaluators that ship with
/// macOS will run whatever selector they are handed, and this one is fed straight from a text field.
public enum Calculator {
    /// The value of an expression, or nil if `text` is not one. A bare number is not an
    /// expression: typing "40" asks for no sum.
    public static func evaluate(_ text: String) -> Double? {
        var parser = Parser(text)
        guard let value = try? parser.expression(), parser.isAtEnd, parser.isCalculation, value.isFinite else { return nil }
        return value
    }

    /// A result as text.
    /// - Parameter isGrouped: True for reading (digit groups, the user's decimal mark), false for
    ///   pasting somewhere else (plain digits and a point).
    public static func format(_ value: Double, isGrouped: Bool) -> String {
        // Past these, a row of digits says less than a power of ten.
        if value != 0, abs(value) >= 1e15 || abs(value) < 1e-9 { return String(format: "%.10g", value) }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = isGrouped ? .current : Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = isGrouped
        // Twelve digits hide the last-bit noise of binary fractions: 0.1 + 0.2 reads 0.3.
        formatter.usesSignificantDigits = true
        formatter.maximumSignificantDigits = 12
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

/// A recursive descent over the characters, one method per level of precedence.
private struct Parser {
    private struct Malformed: Error {}

    private static let constants: [String: Double] = ["pi": .pi, "π": .pi, "e": M_E, "tau": 2 * .pi]
    private static let functions: [String: (count: ClosedRange<Int>, apply: @Sendable ([Double]) -> Double)] = [
        "sqrt": (1...1, { $0[0].squareRoot() }), "cbrt": (1...1, { cbrt($0[0]) }), "abs": (1...1, { abs($0[0]) }),
        "round": (1...1, { $0[0].rounded() }), "floor": (1...1, { $0[0].rounded(.down) }), "ceil": (1...1, { $0[0].rounded(.up) }),
        "ln": (1...1, { log($0[0]) }), "log": (1...1, { log10($0[0]) }), "log2": (1...1, { log2($0[0]) }), "exp": (1...1, { exp($0[0]) }),
        "sin": (1...1, { sin($0[0]) }), "cos": (1...1, { cos($0[0]) }), "tan": (1...1, { tan($0[0]) }),
        "asin": (1...1, { asin($0[0]) }), "acos": (1...1, { acos($0[0]) }), "atan": (1...1, { atan($0[0]) }),
        "min": (1...16, { $0.min() ?? .nan }), "max": (1...16, { $0.max() ?? .nan }),
    ]

    private let characters: [Character]
    private var index = 0
    /// Inside the brackets of a function a comma separates arguments; elsewhere it may be a decimal mark.
    private var functionDepth = 0
    /// Set by anything that makes the text more than a bare number.
    private(set) var isCalculation = false

    init(_ text: String) {
        characters = Array(text.trimmingCharacters(in: .whitespaces))
    }

    var isAtEnd: Bool { index == characters.count }

    private var next: Character? { index < characters.count ? characters[index] : nil }

    private mutating func skipSpaces() {
        while next == " " { index += 1 }
    }

    /// Takes the character if it is one of `candidates`.
    private mutating func take(_ candidates: String) -> Character? {
        skipSpaces()
        guard let next, candidates.contains(next) else { return nil }
        index += 1
        return next
    }

    /// Sums. A percentage on the right of a sum is a share of what stands on the left, as on a
    /// calculator: 200 + 10 % is 220.
    mutating func expression() throws -> Double {
        var value = try term().value
        while let sign = take("+-−") {
            isCalculation = true
            let right = try term()
            let amount = right.isPercentage ? value * right.value : right.value
            value = sign == "+" ? value + amount : value - amount
        }
        return value
    }

    /// Products, including the silent one in "2(3+4)" and "2 pi".
    private mutating func term() throws -> (value: Double, isPercentage: Bool) {
        var (value, isPercentage) = try signed()
        while true {
            skipSpaces()
            if take("*×·") != nil {
                // Two stars are a power in many languages.
                if next == "*" {
                    index += 1
                    value = pow(value, try signed().value)
                } else {
                    value *= try signed().value
                }
            } else if take("/÷:") != nil {
                value /= try signed().value
            } else if word("mod") {
                value = value.truncatingRemainder(dividingBy: try signed().value)
            } else if let next, next == "(" || next.isLetter {
                value *= try signed().value
            } else {
                return (value, isPercentage)
            }
            isCalculation = true
            isPercentage = false
        }
    }

    /// A sign binds less tightly than a power: −2² is −4.
    private mutating func signed() throws -> (value: Double, isPercentage: Bool) {
        if let sign = take("+-−") {
            let operand = try signed()
            return (sign == "+" ? operand.value : -operand.value, operand.isPercentage)
        }
        return try power()
    }

    private mutating func power() throws -> (value: Double, isPercentage: Bool) {
        var (value, isPercentage) = try postfix()
        if take("^") != nil {
            isCalculation = true
            // Right to left: 2^3^2 is 2^9.
            value = pow(value, try signed().value)
            isPercentage = false
        }
        return (value, isPercentage)
    }

    private mutating func postfix() throws -> (value: Double, isPercentage: Bool) {
        var value = try primary(), isPercentage = false
        while let mark = take("%!") {
            isCalculation = true
            if mark == "%" {
                value /= 100
                isPercentage = true
            } else {
                // Factorials exist for whole numbers, and overflow past 170.
                guard value >= 0, value <= 170, value == value.rounded() else { throw Malformed() }
                value = value < 2 ? 1 : (2...Int(value)).reduce(1.0) { $0 * Double($1) }
                isPercentage = false
            }
        }
        return (value, isPercentage)
    }

    private mutating func primary() throws -> Double {
        skipSpaces()
        guard let next else { throw Malformed() }
        if next == "(" {
            index += 1
            isCalculation = true
            // Brackets open a level of their own, where a comma is a decimal mark again.
            let outer = functionDepth
            functionDepth = 0
            defer { functionDepth = outer }
            let value = try expression()
            guard take(")") != nil else { throw Malformed() }
            return value
        }
        if next.isNumber || next == "." { return try number() }
        if next.isLetter { return try named() }
        throw Malformed()
    }

    /// A constant, or a function with its arguments.
    private mutating func named() throws -> Double {
        let start = index
        while let next, next.isLetter || (next.isNumber && index > start) { index += 1 }
        let name = String(characters[start..<index]).lowercased()
        isCalculation = true
        if let function = Self.functions[name] {
            guard take("(") != nil else { throw Malformed() }
            functionDepth += 1
            defer { functionDepth -= 1 }
            var arguments = [try expression()]
            while take(",;") != nil { arguments.append(try expression()) }
            guard take(")") != nil, function.count.contains(arguments.count) else { throw Malformed() }
            return function.apply(arguments)
        }
        guard let constant = Self.constants[name] else { throw Malformed() }
        return constant
    }

    private mutating func number() throws -> Double {
        // 0x and 0b: whole numbers the way programmers write them.
        if next == "0", index + 1 < characters.count, let radix = ["x": 16, "b": 2][String(characters[index + 1]).lowercased()] {
            index += 2
            let start = index
            while let next, next.isHexDigit { index += 1 }
            guard let value = UInt64(String(characters[start..<index]), radix: radix) else { throw Malformed() }
            isCalculation = true
            return Double(value)
        }
        var text = digits(allowingGroups: true)
        // A point always starts the fraction. A comma does so outside of function arguments,
        // where it is the decimal mark of half the world.
        if let mark = next, mark == "." || (mark == "," && functionDepth == 0), index + 1 < characters.count, characters[index + 1].isNumber {
            index += 1
            text += "." + digits(allowingGroups: false)
        } else if next == ".", !text.isEmpty {
            index += 1
        }
        // An exponent only if digits follow; otherwise the e is Euler's number waiting to be multiplied.
        if next == "e" || next == "E" {
            var ahead = index + 1
            if ahead < characters.count, "+-".contains(characters[ahead]) { ahead += 1 }
            if ahead < characters.count, characters[ahead].isNumber {
                text += "e" + String(characters[(index + 1)..<ahead])
                index = ahead
                text += digits(allowingGroups: false)
            }
        }
        guard let value = Double(text) else { throw Malformed() }
        return value
    }

    /// A run of digits. Between two digits an apostrophe or an underscore groups thousands.
    private mutating func digits(allowingGroups: Bool) -> String {
        var text = ""
        while let next {
            if next.isASCII, next.isNumber {
                text.append(next)
            } else if allowingGroups, "'’_".contains(next), !text.isEmpty, index + 1 < characters.count, characters[index + 1].isNumber {
                // Skipped: 1'000 is 1000.
            } else {
                break
            }
            index += 1
        }
        return text
    }

    /// Takes a word that stands for an operator.
    private mutating func word(_ word: String) -> Bool {
        let end = index + word.count
        guard end <= characters.count, String(characters[index..<end]).lowercased() == word,
              end == characters.count || !characters[end].isLetter else { return false }
        index = end
        return true
    }
}
