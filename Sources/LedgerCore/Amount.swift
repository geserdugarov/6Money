/// An exact base-10 number of any length.
///
/// Held as decimal digits and a scale, so sums, differences, and products are always exact and
/// never trap, however many digits they need. Text is the only way in and out, so a value never
/// passes through binary floating point. Only `divided(by:scale:)` and `rounded(toScale:)`
/// round, and only to the scale they are given.
public struct Amount: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The coefficient's decimal digits, least significant first, with no leading zeros.
    /// Empty for zero.
    private var digits: [UInt8]
    /// How many of the digits follow the decimal point. The last fraction digit is never zero,
    /// so equal values always share one representation.
    private var scale: Int
    private var negative: Bool

    public static let zero = Amount(digits: [], scale: 0, negative: false)
    public static let one = Amount(1)

    /// The most integer and fraction digits accepted from a file or the keypad. Values the
    /// ledger derives from them, such as a balance or a converted amount, can be longer.
    public static let maxIntegerDigits = 15
    public static let maxFractionDigits = 19

    private init(digits: [UInt8], scale: Int, negative: Bool) {
        self.digits = digits
        self.scale = scale
        self.negative = negative
    }

    /// Builds a value from a coefficient that may carry leading zeros or trailing fraction zeros.
    private init(normalizing coefficient: [UInt8], scale: Int, negative: Bool) {
        var digits = coefficient
        while digits.last == 0 {
            digits.removeLast()
        }
        guard !digits.isEmpty else {
            self = .zero
            return
        }
        let trailingZeros = min(scale, digits.prefix { $0 == 0 }.count)
        digits.removeFirst(trailingZeros)
        self.init(digits: digits, scale: scale - trailingZeros, negative: negative)
    }

    public init(_ integer: Int) {
        var remaining = integer.magnitude
        var digits: [UInt8] = []
        while remaining > 0 {
            digits.append(UInt8(remaining % 10))
            remaining /= 10
        }
        self.init(digits: digits, scale: 0, negative: integer < 0)
    }

    /// Accepts `-?[0-9]+(\.[0-9]+)?` and nothing else.
    public init?(text: String) {
        var bytes = Array(text.utf8)[...]
        var negative = false
        if bytes.first == UInt8(ascii: "-") {
            negative = true
            bytes = bytes.dropFirst()
        }
        let parts = bytes.split(separator: UInt8(ascii: "."), maxSplits: 1, omittingEmptySubsequences: false)
        let isDigit: (UInt8) -> Bool = { $0 >= 0x30 && $0 <= 0x39 }
        guard let integerPart = parts.first, !integerPart.isEmpty, integerPart.allSatisfy(isDigit) else {
            return nil
        }
        var fraction: ArraySlice<UInt8> = []
        if parts.count == 2 {
            fraction = parts[1]
            guard !fraction.isEmpty, fraction.allSatisfy(isDigit) else { return nil }
        }
        var digits: [UInt8] = []
        digits.reserveCapacity(integerPart.count + fraction.count)
        for byte in fraction.reversed() {
            digits.append(byte - 0x30)
        }
        for byte in integerPart.reversed() {
            digits.append(byte - 0x30)
        }
        self.init(normalizing: digits, scale: fraction.count, negative: negative)
    }

    /// Parses an amount field of the legacy export: unsigned, and within the bounds accepted
    /// from a file.
    public init?(legacyCSV text: String) {
        guard !text.hasPrefix("-"), let amount = Amount(text: text), amount.isWithinInputBounds else {
            return nil
        }
        self = amount
    }

    /// Plain base ten with no exponent, no leading plus, and no redundant zeros. Zero is `0`.
    public var text: String {
        guard !digits.isEmpty else { return "0" }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count + scale + 3)
        if negative {
            bytes.append(UInt8(ascii: "-"))
        }
        let integerCount = digits.count - scale
        if integerCount > 0 {
            for digit in digits[scale...].reversed() {
                bytes.append(digit + 0x30)
            }
        } else {
            bytes.append(0x30)
        }
        if scale > 0 {
            bytes.append(UInt8(ascii: "."))
            for _ in 0..<max(0, -integerCount) {
                bytes.append(0x30)
            }
            for digit in digits[..<min(scale, digits.count)].reversed() {
                bytes.append(digit + 0x30)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public var description: String { text }

    public var isZero: Bool { digits.isEmpty }
    public var isNegative: Bool { negative }
    public var isPositive: Bool { !negative && !digits.isEmpty }
    public var negated: Amount {
        digits.isEmpty ? self : Amount(digits: digits, scale: scale, negative: !negative)
    }
    public var magnitude: Amount { negative ? negated : self }

    /// A binary approximation for drawing proportions. Never use it for money arithmetic.
    /// It is always finite: a value too large for a `Double` reads as the largest one.
    public var approximateValue: Double {
        let value = Double(text) ?? 0
        if value.isFinite { return value }
        return negative ? -Double.greatestFiniteMagnitude : Double.greatestFiniteMagnitude
    }

    /// Digits before and after the decimal point in the canonical text.
    public var digitCounts: (integer: Int, fraction: Int) {
        (max(digits.count - scale, 1), scale)
    }

    /// True when the value fits the bounds accepted from a file or the keypad.
    public var isWithinInputBounds: Bool {
        let counts = digitCounts
        return counts.integer <= Amount.maxIntegerDigits && counts.fraction <= Amount.maxFractionDigits
    }

    public static func + (lhs: Amount, rhs: Amount) -> Amount {
        if lhs.digits.isEmpty { return rhs }
        if rhs.digits.isEmpty { return lhs }
        let scale = max(lhs.scale, rhs.scale)
        let a = lhs.coefficient(atScale: scale), b = rhs.coefficient(atScale: scale)
        if lhs.negative == rhs.negative {
            return Amount(normalizing: sum(a, b), scale: scale, negative: lhs.negative)
        }
        switch compare(a, b) {
        case 0: return .zero
        case 1: return Amount(normalizing: difference(a, b), scale: scale, negative: lhs.negative)
        default: return Amount(normalizing: difference(b, a), scale: scale, negative: rhs.negative)
        }
    }

    public static func - (lhs: Amount, rhs: Amount) -> Amount {
        lhs + rhs.negated
    }

    public static func += (lhs: inout Amount, rhs: Amount) {
        lhs = lhs + rhs
    }

    public static func -= (lhs: inout Amount, rhs: Amount) {
        lhs = lhs - rhs
    }

    /// The exact product.
    public func multiplied(by other: Amount) -> Amount {
        guard !digits.isEmpty, !other.digits.isEmpty else { return .zero }
        var cells = [Int](repeating: 0, count: digits.count + other.digits.count)
        for (i, a) in digits.enumerated() where a != 0 {
            for (j, b) in other.digits.enumerated() {
                cells[i + j] += Int(a) * Int(b)
            }
        }
        var product: [UInt8] = []
        product.reserveCapacity(cells.count + 1)
        var carry = 0
        for cell in cells {
            let total = cell + carry
            product.append(UInt8(total % 10))
            carry = total / 10
        }
        while carry > 0 {
            product.append(UInt8(carry % 10))
            carry /= 10
        }
        return Amount(normalizing: product, scale: scale + other.scale, negative: negative != other.negative)
    }

    /// The quotient, rounded half away from zero to `scale` fraction digits. Nil when the
    /// divisor is zero.
    public func divided(by other: Amount, scale target: Int) -> Amount? {
        guard !other.digits.isEmpty else { return nil }
        guard !digits.isEmpty else { return .zero }
        let target = max(target, 0)
        // self ÷ other is (digits ÷ other.digits) × 10^(other.scale − scale), so the quotient's
        // coefficient at the target scale is digits × 10^shift ÷ other.digits.
        let shift = target + other.scale - scale
        let numerator = shift > 0 ? [UInt8](repeating: 0, count: shift) + digits : digits
        let denominator = shift < 0 ? [UInt8](repeating: 0, count: -shift) + other.digits : other.digits

        // Long division from the most significant digit down.
        var quotient = [UInt8](repeating: 0, count: numerator.count)
        var remainder: [UInt8] = []
        for index in stride(from: numerator.count - 1, through: 0, by: -1) {
            remainder.insert(numerator[index], at: 0)
            var count: UInt8 = 0
            while Amount.compare(remainder, denominator) >= 0 {
                remainder = Amount.difference(remainder, denominator)
                count += 1
            }
            while remainder.last == 0 {
                remainder.removeLast()
            }
            quotient[index] = count
        }
        if Amount.compare(Amount.sum(remainder, remainder), denominator) >= 0 {
            quotient = Amount.sum(quotient, [1])
        }
        return Amount(normalizing: quotient, scale: target, negative: negative != other.negative)
    }

    /// Rounds half away from zero to `scale` fraction digits.
    public func rounded(toScale target: Int) -> Amount {
        let target = max(target, 0)
        guard scale > target else { return self }
        let dropped = scale - target
        var kept = dropped < digits.count ? Array(digits[dropped...]) : []
        if dropped <= digits.count, digits[dropped - 1] >= 5 {
            kept = Amount.sum(kept, [1])
        }
        return Amount(normalizing: kept, scale: target, negative: negative)
    }

    public static func < (lhs: Amount, rhs: Amount) -> Bool {
        if lhs.negative != rhs.negative { return lhs.negative }
        let scale = max(lhs.scale, rhs.scale)
        let order = compare(lhs.coefficient(atScale: scale), rhs.coefficient(atScale: scale))
        return lhs.negative ? order > 0 : order < 0
    }

    // MARK: - Coefficients

    /// The coefficient written at a scale no smaller than the value's own.
    private func coefficient(atScale target: Int) -> [UInt8] {
        target > scale ? [UInt8](repeating: 0, count: target - scale) + digits : digits
    }

    private static func sum(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        let count = max(a.count, b.count)
        var result: [UInt8] = []
        result.reserveCapacity(count + 1)
        var carry: UInt8 = 0
        for index in 0..<count {
            let total = (index < a.count ? a[index] : 0) + (index < b.count ? b[index] : 0) + carry
            result.append(total % 10)
            carry = total / 10
        }
        if carry > 0 {
            result.append(carry)
        }
        return result
    }

    /// `a − b`, for `a` no smaller than `b`.
    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(a.count)
        var borrow: UInt8 = 0
        for index in 0..<a.count {
            let subtrahend = (index < b.count ? b[index] : 0) + borrow
            if a[index] >= subtrahend {
                result.append(a[index] - subtrahend)
                borrow = 0
            } else {
                result.append(a[index] + 10 - subtrahend)
                borrow = 1
            }
        }
        return result
    }

    /// Orders two coefficients, which may carry leading zeros: −1, 0, or 1.
    private static func compare(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var aCount = a.count, bCount = b.count
        while aCount > 0, a[aCount - 1] == 0 {
            aCount -= 1
        }
        while bCount > 0, b[bCount - 1] == 0 {
            bCount -= 1
        }
        if aCount != bCount { return aCount < bCount ? -1 : 1 }
        var index = aCount
        while index > 0 {
            index -= 1
            if a[index] != b[index] { return a[index] < b[index] ? -1 : 1 }
        }
        return 0
    }
}

/// An amount in a named currency.
public struct Money: Sendable, Hashable {
    public var amount: Amount
    public var currency: String

    public init(amount: Amount, currency: String) {
        self.amount = amount
        self.currency = currency
    }
}
