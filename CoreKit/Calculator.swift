import Foundation

public struct CalculationResult: Equatable, Sendable {
    public let expression: String
    public let value: Double
    public let formatted: String
    public let copyText: String

    public init(expression: String, value: Double, formatted: String, copyText: String) {
        self.expression = expression
        self.value = value
        self.formatted = formatted
        self.copyText = copyText
    }
}

/// Pure Swift recursive-descent arithmetic evaluator (no `NSExpression` / ObjC exceptions).
///
/// Supported operators:
/// - Binary: `+`, `-`, `*` (`×`, `＊`), `/` (`÷`, `／`), `^` (right-associative power), `%` (modulo when followed by a number or `(`)
/// - Unary: `+`, `-`
/// - Postfix: `%`
///   - When the direct right-hand operand of `+` or `-` is a literal number with postfix `%` (including `(50%) + 10%`),
///     it applies relative percentage change: `a + b% = a * (1 + b / 100)` (`100 + 10% = 110`),
///     `a - b% = a * (1 - b / 100)` (`200 - 15% = 170`).
///   - Standalone, inside `*`/`/`, or wrapped in parentheses, postfix `%` divides by `100` (`50% = 0.5`, `200 * 15% = 30`, `100 + (10%) = 100.1`).
/// - Grouping: `(` `)`
/// - Optional thousands commas in operands, full-width digits/operators/parentheses, and optional single trailing `=` / `＝`.
///
/// Guardrails:
/// - Requires at least 1 binary operator with 2 operands, OR 1 postfix `%` with 1 operand.
/// - Compact date/code strings (no spaces, digits with `-` or `/` only) are rejected as `nil` when they have 3+ hyphen
///   segments (`2026-12-05`), any leading-zero multi-digit segment (`11-05`, `11/05`), or any segment with length >= 4 (`2024-11`, `2024/11/05`);
///   spaced inputs such as `2024 - 11` and ordinary arithmetic like `12-5`, `10-3`, `100/4` evaluate normally.
/// - Division/modulo by zero, overflow, NaN/Inf, or nesting deeper than 64 levels return `nil`.
public enum Calculator {
    private static let trimCharacterSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}"))
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxDepth = 64

    public static func evaluate(_ raw: String) -> CalculationResult? {
        let trimmed = raw.trimmingCharacters(in: trimCharacterSet)
        guard !trimmed.isEmpty else { return nil }

        let displayExpr: String
        if trimmed.hasSuffix("=") || trimmed.hasSuffix("＝") {
            displayExpr = String(trimmed.dropLast()).trimmingCharacters(in: trimCharacterSet)
        } else {
            displayExpr = trimmed
        }
        guard !displayExpr.isEmpty else { return nil }

        guard let norm = normalizeToASCII(displayExpr) else { return nil }
        guard !looksLikeDateOrCode(norm) else { return nil }
        guard let tokens = tokenize(norm), !tokens.isEmpty else { return nil }

        var parser = Parser(tokens: tokens)
        guard let value = parser.parse(), value.isFinite else { return nil }

        let formattedPair = format(value)
        return CalculationResult(
            expression: displayExpr,
            value: (value == 0) ? 0.0 : value,
            formatted: formattedPair.formatted,
            copyText: formattedPair.copyText
        )
    }

    private static func normalizeToASCII(_ input: String) -> String? {
        var out = String()
        out.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39: // '0'...'9'
                out.unicodeScalars.append(scalar)
            case 0xFF10...0xFF19: // '０'...'９'
                if let ascii = UnicodeScalar(scalar.value - 0xFF10 + 0x30) {
                    out.unicodeScalars.append(ascii)
                }
            case 0x2B, 0xFF0B: // '+', '＋'
                out.append("+")
            case 0x2D, 0xFF0D, 0x2212: // '-', '－', '−'
                out.append("-")
            case 0x2A, 0xFF0A, 0x00D7: // '*', '＊', '×'
                out.append("*")
            case 0x2F, 0xFF0F, 0x00F7: // '/', '／', '÷'
                out.append("/")
            case 0x25, 0xFF05: // '%', '％'
                out.append("%")
            case 0x5E, 0xFF3E: // '^', '＾'
                out.append("^")
            case 0x28, 0xFF08: // '(', '（'
                out.append("(")
            case 0x29, 0xFF09: // ')', '）'
                out.append(")")
            case 0x2E, 0xFF0E: // '.', '．'
                out.append(".")
            case 0x2C, 0xFF0C: // ',', '，'
                out.append(",")
            case 0x20, 0x09, 0x0A, 0x0D, 0x3000: // whitespace
                out.append(" ")
            default:
                return nil
            }
        }
        return out
    }

    /// Reject compact date/code strings (e.g. `2026-12-05`, `2024/11/05`, `2024-11`, `11-05`, `11/05`)
    /// while allowing `-5-3`, `10--3`, `12-5`, `10-3`, `100/4`, and spaced `2024 - 11` / `10 - 3`.
    private static func looksLikeDateOrCode(_ norm: String) -> Bool {
        let compact = norm.trimmingCharacters(in: .whitespaces)
        guard !compact.contains(" "),
              compact.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "-" || $0 == "/") }) else {
            return false
        }
        let segments = compact.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "/" })
        guard segments.count >= 2 && segments.allSatisfy({ !$0.isEmpty }) else {
            return false
        }
        if segments.count >= 3 && !compact.contains("/") {
            return true
        }
        return segments.contains { seg in
            (seg.count >= 2 && seg.first == "0") || seg.count >= 4
        }
    }

    private enum Token: Equatable {
        case number(Double)
        case plus
        case minus
        case star
        case slash
        case percent
        case caret
        case lparen
        case rparen
    }

    private static func tokenize(_ input: String) -> [Token]? {
        let chars = Array(input)
        var tokens: [Token] = []
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == " " {
                i += 1
                continue
            }
            if isASCIIDigit(ch) || (ch == "." && i + 1 < chars.count && isASCIIDigit(chars[i + 1])) {
                let start = i
                var dotCount = 0
                while i < chars.count {
                    let c = chars[i]
                    if isASCIIDigit(c) {
                        i += 1
                    } else if c == "," {
                        if dotCount > 0 { return nil }
                        i += 1
                    } else if c == "." {
                        dotCount += 1
                        if dotCount > 1 { return nil }
                        i += 1
                    } else {
                        break
                    }
                }
                let rawNum = String(chars[start..<i])
                guard let parsed = parseNumberLiteral(rawNum) else { return nil }
                tokens.append(.number(parsed))
                continue
            }

            switch ch {
            case "+": tokens.append(.plus)
            case "-": tokens.append(.minus)
            case "*": tokens.append(.star)
            case "/": tokens.append(.slash)
            case "%": tokens.append(.percent)
            case "^": tokens.append(.caret)
            case "(": tokens.append(.lparen)
            case ")": tokens.append(.rparen)
            default: return nil
            }
            i += 1
        }
        return tokens
    }

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        ch >= "0" && ch <= "9"
    }

    private static func parseNumberLiteral(_ raw: String) -> Double? {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let intPart = String(parts[0])
        let fracPart = parts.count == 2 ? String(parts[1]) : nil

        if let fracPart, fracPart.contains(",") { return nil }

        let cleanInt: String
        if intPart.contains(",") {
            let groups = intPart.split(separator: ",", omittingEmptySubsequences: false)
            guard let first = groups.first,
                  (1...3).contains(first.count),
                  first.allSatisfy(isASCIIDigit),
                  groups.dropFirst().allSatisfy({ $0.count == 3 && $0.allSatisfy(isASCIIDigit) }) else {
                return nil
            }
            cleanInt = groups.joined()
        } else {
            cleanInt = intPart
        }

        let clean = fracPart.map { "\(cleanInt).\($0)" } ?? cleanInt
        guard !clean.isEmpty, clean != ".", let value = Double(clean), value.isFinite else {
            return nil
        }
        return value
    }

    private struct Parser {
        private struct Term {
            let value: Double
            let isPercent: Bool
        }

        let tokens: [Token]
        var index = 0
        var operandCount = 0
        var binaryOperatorCount = 0
        var postfixPercentCount = 0

        mutating func parse() -> Double? {
            guard let value = parseAddSub(depth: 0),
                  index == tokens.count,
                  value.isFinite else {
                return nil
            }
            let isExpression = (binaryOperatorCount >= 1 && operandCount >= 2)
                || (postfixPercentCount >= 1 && operandCount >= 1)
            return isExpression ? value : nil
        }

        private func peek(offset: Int = 0) -> Token? {
            let target = index + offset
            return tokens.indices.contains(target) ? tokens[target] : nil
        }

        private mutating func parseAddSub(depth: Int) -> Double? {
            guard depth <= Calculator.maxDepth, let first = parseMulDiv(depth: depth) else { return nil }
            var lhs = first.value
            while let op = peek(), op == .plus || op == .minus {
                index += 1
                binaryOperatorCount += 1
                guard let rhs = parseMulDiv(depth: depth) else { return nil }
                var res: Double
                let scale: Double
                if rhs.isPercent {
                    let factor = (op == .plus) ? (1.0 + rhs.value) : (1.0 - rhs.value)
                    res = lhs * factor
                    scale = abs(lhs)
                } else {
                    res = (op == .plus) ? (lhs + rhs.value) : (lhs - rhs.value)
                    scale = max(abs(lhs), abs(rhs.value))
                }
                guard res.isFinite else { return nil }
                // Clean up IEEE-754 cancellation dust such as 0.1 + 0.2 - 0.3 -> 0.
                if res != 0, scale > 0, abs(res) < scale * 1e-14 {
                    res = 0
                }
                lhs = res
            }
            return lhs
        }

        private mutating func parseMulDiv(depth: Int) -> Term? {
            guard depth <= Calculator.maxDepth, var lhs = parseUnary(depth: depth) else { return nil }
            while let op = peek(), op == .star || op == .slash || op == .percent {
                index += 1
                binaryOperatorCount += 1
                guard let rhs = parseUnary(depth: depth) else { return nil }
                let res: Double
                switch op {
                case .star:
                    res = lhs.value * rhs.value
                case .slash:
                    guard rhs.value != 0 else { return nil }
                    res = lhs.value / rhs.value
                case .percent:
                    guard rhs.value != 0 else { return nil }
                    res = lhs.value.truncatingRemainder(dividingBy: rhs.value)
                default:
                    return nil
                }
                guard res.isFinite else { return nil }
                lhs = Term(value: res, isPercent: false)
            }
            return lhs
        }

        private mutating func parseUnary(depth: Int) -> Term? {
            guard depth <= Calculator.maxDepth else { return nil }
            if peek() == .plus {
                index += 1
                guard let v = parseUnary(depth: depth + 1) else { return nil }
                return Term(value: v.value, isPercent: false)
            }
            if peek() == .minus {
                index += 1
                guard let v = parseUnary(depth: depth + 1) else { return nil }
                return Term(value: -v.value, isPercent: false)
            }
            return parsePower(depth: depth)
        }

        private mutating func parsePower(depth: Int) -> Term? {
            guard depth <= Calculator.maxDepth, let base = parsePostfix(depth: depth) else { return nil }
            if peek() == .caret {
                index += 1
                binaryOperatorCount += 1
                guard let exp = parseUnary(depth: depth + 1) else { return nil }
                let res = pow(base.value, exp.value)
                guard res.isFinite else { return nil }
                return Term(value: res, isPercent: false)
            }
            return base
        }

        private mutating func parsePostfix(depth: Int) -> Term? {
            guard depth <= Calculator.maxDepth, let primary = parsePrimary(depth: depth) else { return nil }
            var val = primary.value
            var localPercentCount = 0
            while peek() == .percent {
                // If '%' is immediately followed by a number or '(', treat it as binary modulo in parseMulDiv.
                if let next = peek(offset: 1) {
                    switch next {
                    case .number, .lparen:
                        return Term(value: val, isPercent: primary.isLiteralNumber && localPercentCount == 1)
                    default:
                        break
                    }
                }
                index += 1
                postfixPercentCount += 1
                localPercentCount += 1
                val /= 100.0
                guard val.isFinite else { return nil }
            }
            return Term(value: val, isPercent: primary.isLiteralNumber && localPercentCount == 1)
        }

        private mutating func parsePrimary(depth: Int) -> (value: Double, isLiteralNumber: Bool)? {
            guard depth <= Calculator.maxDepth, let tok = peek() else { return nil }
            switch tok {
            case .number(let v):
                index += 1
                operandCount += 1
                return (v, true)
            case .lparen:
                index += 1
                guard let inner = parseAddSub(depth: depth + 1), peek() == .rparen else { return nil }
                index += 1
                return (inner, false)
            default:
                return nil
            }
        }
    }

    private static func format(_ rawValue: Double) -> (formatted: String, copyText: String) {
        let value = (rawValue == 0) ? 0.0 : rawValue
        if value == 0 {
            return ("0", "0")
        }

        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-10 {
            let sci = formatScientific(value)
            return (sci, sci)
        }

        let fixed = String(format: "%.10f", locale: posixLocale, value)
        let parts = fixed.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        var intPart = String(parts[0])
        var fracPart = parts.count == 2 ? String(parts[1]) : ""
        while fracPart.last == "0" {
            fracPart.removeLast()
        }

        if (intPart == "-0" || intPart == "0") && fracPart.isEmpty {
            return ("0", "0")
        }

        let isNegative = intPart.hasPrefix("-")
        let unsignedDigits = isNegative ? String(intPart.dropFirst()) : intPart
        if isNegative && unsignedDigits == "0" && fracPart.isEmpty {
            intPart = "0"
        }

        let sign = isNegative ? "-" : ""
        let grouped = insertThousandsSeparators(unsignedDigits)
        let suffix = fracPart.isEmpty ? "" : ".\(fracPart)"
        return ("\(sign)\(grouped)\(suffix)", "\(sign)\(unsignedDigits)\(suffix)")
    }

    private static func formatScientific(_ value: Double) -> String {
        let raw = String(format: "%.10e", locale: posixLocale, value)
        let parts = raw.split(separator: "e", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return raw }

        var mantissa = String(parts[0])
        if mantissa.contains(".") {
            while mantissa.last == "0" { mantissa.removeLast() }
            if mantissa.last == "." { mantissa.removeLast() }
        }

        let expRaw = String(parts[1])
        let expInt = Int(expRaw) ?? 0
        return "\(mantissa)e\(expInt)"
    }

    private static func insertThousandsSeparators(_ digits: String) -> String {
        guard digits.count > 3 else { return digits }
        var out = String()
        out.reserveCapacity(digits.count + (digits.count - 1) / 3)
        let total = digits.count
        for (idx, ch) in digits.enumerated() {
            if idx > 0 && (total - idx) % 3 == 0 {
                out.append(",")
            }
            out.append(ch)
        }
        return out
    }
}
