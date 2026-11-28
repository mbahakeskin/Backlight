import Foundation

// What the address field works out from the words, as a launcher's calculator does (yab's Calculator): a sum
// ("3*17+4", "2^10", "(12,5 + 7) / 3"), a percentage ("%18 of 2500", "2500 * 18%"), and a measure in another unit
// ("5 km in mi", "100 f to c", "3 kg to lb"). Worked out on this Mac; nothing typed goes anywhere. No currencies: they
// would need rates fetched from somewhere. Its row comes under the search row, and Return copies the answer.
enum Calculator {
    static func answer(_ typed: String) -> (question: String, answer: String)? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2, text.count <= 120 else { return nil }
        if let converted = convert(text) { return converted }
        if let value = evaluate(text) { return (text, format(value)) }
        return nil
    }

    // MARK: sums

    private static func evaluate(_ text: String) -> Double? {
        var expression = text.lowercased()
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "x", with: "*")
        // "%18 of 2500", "18% of 2500"
        if let match = expression.firstMatch(of: /^\s*%?\s*([\d.,]+)\s*%?\s*(of|'?(?:i|ı)n)\s+([\d.,]+)\s*$/) {
            guard expression.contains("%"), let a = number(String(match.1)), let b = number(String(match.3)) else { return nil }
            return a / 100 * b
        }
        // Only numbers, operators and brackets: anything else is words, for the search.
        guard expression.allSatisfy({ "0123456789.,+-*/^()% ".contains($0) }),
              expression.contains(where: { "+-*/^%".contains($0) }),
              expression.contains(where: \.isNumber) else { return nil }
        // A comma is a decimal point unless it sits between groups of three ("1,000").
        expression = expression.replacing(/(\d),(\d{3})(?!\d)/) { "\($0.1)\($0.2)" }.replacingOccurrences(of: ",", with: ".")
        expression = expression.replacingOccurrences(of: " ", with: "")
        var parser = Parser(Array(expression))
        return parser.run()
    }

    /// A small recursive-descent parser: + - * / ^ ( ) and a trailing % on a number. No exceptions, no Objective-C.
    private struct Parser {
        let chars: [Character]
        var at = 0
        init(_ chars: [Character]) { self.chars = chars }

        mutating func run() -> Double? {
            guard let value = sum(), at == chars.count, value.isFinite else { return nil }
            return value
        }
        mutating func sum() -> Double? {
            guard var value = product() else { return nil }
            while at < chars.count, chars[at] == "+" || chars[at] == "-" {
                let op = chars[at]; at += 1
                guard let next = product() else { return nil }
                value = op == "+" ? value + next : value - next
            }
            return value
        }
        mutating func product() -> Double? {
            guard var value = power() else { return nil }
            while at < chars.count, chars[at] == "*" || chars[at] == "/" {
                let op = chars[at]; at += 1
                guard let next = power() else { return nil }
                value = op == "*" ? value * next : value / next
            }
            return value
        }
        mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if at < chars.count, chars[at] == "^" {
                at += 1
                guard let exponent = power() else { return nil }
                return pow(base, exponent)
            }
            return base
        }
        mutating func unary() -> Double? {
            if at < chars.count, chars[at] == "-" { at += 1; return unary().map { -$0 } }
            if at < chars.count, chars[at] == "+" { at += 1; return unary() }
            return atom()
        }
        mutating func atom() -> Double? {
            guard at < chars.count else { return nil }
            var value: Double
            if chars[at] == "(" {
                at += 1
                guard let inner = sum(), at < chars.count, chars[at] == ")" else { return nil }
                at += 1
                value = inner
            } else {
                let start = at
                while at < chars.count, chars[at].isNumber || chars[at] == "." { at += 1 }
                guard at > start, let number = Double(String(chars[start..<at])) else { return nil }
                value = number
            }
            if at < chars.count, chars[at] == "%" { at += 1; value /= 100 }
            return value
        }
    }

    // MARK: units

    private static let units: [String: Dimension] = [
        "mm": UnitLength.millimeters, "cm": UnitLength.centimeters, "m": UnitLength.meters, "km": UnitLength.kilometers,
        "in": UnitLength.inches, "inch": UnitLength.inches, "inches": UnitLength.inches, "ft": UnitLength.feet, "feet": UnitLength.feet,
        "foot": UnitLength.feet, "yd": UnitLength.yards, "mi": UnitLength.miles, "mile": UnitLength.miles, "miles": UnitLength.miles,
        "nmi": UnitLength.nauticalMiles,
        "mg": UnitMass.milligrams, "g": UnitMass.grams, "kg": UnitMass.kilograms, "t": UnitMass.metricTons, "ton": UnitMass.metricTons,
        "lb": UnitMass.pounds, "lbs": UnitMass.pounds, "pound": UnitMass.pounds, "pounds": UnitMass.pounds, "oz": UnitMass.ounces,
        "c": UnitTemperature.celsius, "°c": UnitTemperature.celsius, "celsius": UnitTemperature.celsius,
        "f": UnitTemperature.fahrenheit, "°f": UnitTemperature.fahrenheit, "fahrenheit": UnitTemperature.fahrenheit,
        "k": UnitTemperature.kelvin, "kelvin": UnitTemperature.kelvin,
        "ml": UnitVolume.milliliters, "l": UnitVolume.liters, "lt": UnitVolume.liters, "gal": UnitVolume.gallons,
        "floz": UnitVolume.fluidOunces, "cup": UnitVolume.cups, "cups": UnitVolume.cups,
        "kmh": UnitSpeed.kilometersPerHour, "km/h": UnitSpeed.kilometersPerHour, "mph": UnitSpeed.milesPerHour,
        "m/s": UnitSpeed.metersPerSecond, "kn": UnitSpeed.knots, "knots": UnitSpeed.knots,
        "b": UnitInformationStorage.bytes, "kb": UnitInformationStorage.kilobytes, "mb": UnitInformationStorage.megabytes,
        "gb": UnitInformationStorage.gigabytes, "tb": UnitInformationStorage.terabytes,
        "s": UnitDuration.seconds, "sec": UnitDuration.seconds, "min": UnitDuration.minutes, "h": UnitDuration.hours, "hr": UnitDuration.hours,
        "m2": UnitArea.squareMeters, "km2": UnitArea.squareKilometers, "ha": UnitArea.hectares, "acre": UnitArea.acres, "ft2": UnitArea.squareFeet,
    ]

    private static func convert(_ text: String) -> (String, String)? {
        guard let match = text.lowercased().firstMatch(of: /^\s*(-?[\d.,]+)\s*([a-z°\/0-9]+)\s+(?:in|to|=|->|>|kaç|ka[cç]a|olarak)\s+([a-z°\/0-9]+)\s*\??\s*$/),
              let value = number(String(match.1)), let from = units[String(match.2)], let to = units[String(match.3)],
              type(of: from) == type(of: to) else { return nil }
        let result = Measurement(value: value, unit: from).converted(to: to).value
        return (text, "\(format(result)) \(match.3)")
    }

    // MARK: numbers

    private static func number(_ text: String) -> Double? {
        let plain = text.replacing(/(\d),(\d{3})(?!\d)/) { "\($0.1)\($0.2)" }.replacingOccurrences(of: ",", with: ".")
        return Double(plain)
    }

    static func format(_ value: Double) -> String {
        if value.rounded() == value, abs(value) < 1e15 { return String(Int64(value)) }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 6
        formatter.usesGroupingSeparator = false
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
