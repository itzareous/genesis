import AppKit

/// Sums and unit conversions, answered as you type ("12% of 340", "(4+5)*3", "10 km in miles", "72 f to c").
@MainActor
final class BarCalc: BarProvider {
    private weak var bar: BarModel?

    init(bar: BarModel) { self.bar = bar }

    func items(for q: String) -> [BarItem] {
        if let c = Self.convert(q) { return [item(q, value: c.value, shown: c.shown, detail: c.detail)] }
        guard let v = Self.evaluate(q) else { return [] }
        return [item(q, value: v, shown: Self.format(v), detail: q.trimmingCharacters(in: .whitespaces))]
    }

    private func item(_ q: String, value: Double, shown: String, detail: String) -> BarItem {
        let plain = Self.format(value, grouping: false)
        return BarItem(id: "calc", section: "Calculator", title: shown, subtitle: detail, kind: "Copy", icon: .symbol("equal", .orange),
                       actions: [
                           BarAction(title: "Copy Answer", symbol: "doc.on.doc", keepsOpen: true) { [weak self] in barCopy(plain); self?.bar?.flash("Copied \(plain)") },
                           BarAction(title: "Copy with Units", symbol: "doc.on.doc", shortcut: BarShortcut(key: "c", shift: true), keepsOpen: true) { [weak self] in
                               barCopy(shown); self?.bar?.flash("Copied")
                           },
                           BarAction(title: "Ask Genesis", symbol: "sparkles", shortcut: BarShortcut(key: "a", shift: true), section: "Genesis", keepsOpen: true) { [weak self] in
                               self?.bar?.ask(q)
                           },
                       ], score: 100)
    }

    static func format(_ v: Double, grouping: Bool = true) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouping
        f.maximumFractionDigits = abs(v) >= 1 ? 6 : 10
        if abs(v) >= 1e15 || (abs(v) < 1e-6 && v != 0) {
            f.numberStyle = .scientific
            f.maximumFractionDigits = 6
        }
        return f.string(from: v as NSNumber) ?? String(v)
    }

    // MARK: Sums

    /// A sum, or nil if it isn't one (a bare number isn't: nothing to work out).
    static func evaluate(_ input: String) -> Double? {
        var s = input.trimmingCharacters(in: .whitespaces)
        guard s.rangeOfCharacter(from: .decimalDigits) != nil || s.lowercased().contains("pi") else { return nil }
        if s.hasPrefix("=") { s.removeFirst() }
        s = s.replacingOccurrences(of: #"(?<=\d),(?=\d{3}\b)"#, with: "", options: .regularExpression) // 1,200 → 1200
        // "15% of 80"
        if let m = s.firstMatch(of: #/^\s*([\d.]+)\s*%\s+of\s+(.+)$/#), let p = Double(m.1), let base = evaluate(String(m.2)) ?? Double(m.2) {
            return p / 100 * base
        }
        s = s.replacingOccurrences(of: #"(?<=[\d)\s])[xX](?=[\s\d(])"#, with: "*", options: .regularExpression) // 3 x 4
        if s.wholeMatch(of: #/\s*-?[\d.]+\s*/#) != nil { return nil }
        guard s.contains(where: { "+-*/^%()×÷".contains($0) }) || s.firstMatch(of: #/[a-z]{2,}/#) != nil else { return nil }
        var p = Parser(Array(s.lowercased()))
        guard let v = try? p.parse(), v.isFinite else { return nil }
        return v
    }

    /// expr := term (± term)* · term := power ((*|/|mod) power | implicit power)* · power := unary (^ power)?
    /// unary := -unary | postfix · postfix := primary % ? · primary := number | (expr) | name | name(expr)
    private struct Parser {
        struct Bad: Error {}
        let c: [Character]
        var i = 0
        init(_ c: [Character]) { self.c = c }

        mutating func parse() throws -> Double {
            let v = try expr()
            skip()
            guard i == c.count else { throw Bad() }
            return v
        }
        mutating func skip() { while i < c.count, c[i] == " " { i += 1 } }
        mutating func peek() -> Character? { skip(); return i < c.count ? c[i] : nil }

        mutating func expr() throws -> Double {
            var v = try term()
            while let ch = peek(), ch == "+" || ch == "-" || ch == "−" {
                i += 1
                let r = try term()
                v = ch == "+" ? v + r : v - r
            }
            return v
        }
        mutating func term() throws -> Double {
            var v = try power()
            while let ch = peek() {
                if "*×/÷".contains(ch) {
                    i += 1
                    let r = try power()
                    if ch == "/" || ch == "÷" { guard r != 0 else { throw Bad() }; v /= r } else { v *= r }
                } else if ch == "(" || ch.isLetter && !word("mod") {
                    v *= try power() // 2(3+1), 2pi
                } else if word("mod") {
                    i += 3
                    let r = try power()
                    guard r != 0 else { throw Bad() }
                    v = v.truncatingRemainder(dividingBy: r)
                } else { break }
            }
            return v
        }
        mutating func power() throws -> Double {
            let b = try unary()
            if peek() == "^" { i += 1; return pow(b, try power()) }
            if peek() == "*", i + 1 < c.count, c[i + 1] == "*" { i += 2; return pow(b, try power()) }
            return b
        }
        mutating func unary() throws -> Double {
            if let ch = peek(), ch == "-" || ch == "−" { i += 1; return -(try unary()) }
            if peek() == "+" { i += 1; return try unary() }
            var v = try primary()
            if peek() == "%" { i += 1; v /= 100 }
            if peek() == "!" { i += 1; guard v >= 0, v <= 170, v == v.rounded() else { throw Bad() }; v = (1...max(Int(v), 1)).reduce(1.0) { $0 * Double($1) } }
            return v
        }
        mutating func word(_ w: String) -> Bool {
            skip()
            let a = Array(w)
            guard i + a.count <= c.count, Array(c[i..<i + a.count]) == a else { return false }
            return i + a.count == c.count || !c[i + a.count].isLetter
        }
        mutating func primary() throws -> Double {
            guard let ch = peek() else { throw Bad() }
            if ch == "(" {
                i += 1
                let v = try expr()
                guard peek() == ")" else { throw Bad() }
                i += 1
                return v
            }
            if ch.isNumber || ch == "." {
                let start = i
                while i < c.count, c[i].isNumber || c[i] == "." { i += 1 }
                if i < c.count, c[i] == "e", i + 1 < c.count, c[i + 1].isNumber || c[i + 1] == "-" { // 1e6
                    i += 2
                    while i < c.count, c[i].isNumber { i += 1 }
                }
                guard let v = Double(String(c[start..<i])) else { throw Bad() }
                return v
            }
            if ch.isLetter || ch == "π" {
                let start = i
                while i < c.count, c[i].isLetter || c[i] == "π" { i += 1 }
                let name = String(c[start..<i])
                switch name {
                case "pi", "π": return .pi
                case "e": return M_E
                default: break
                }
                let fns: [String: (Double) -> Double] = [
                    "sqrt": { $0.squareRoot() }, "cbrt": cbrt, "abs": abs, "round": { $0.rounded() }, "floor": floor, "ceil": ceil,
                    "ln": log, "log": log10, "log2": log2, "exp": exp,
                    "sin": { sin($0 * .pi / 180) }, "cos": { cos($0 * .pi / 180) }, "tan": { tan($0 * .pi / 180) }, // degrees, like a desk calculator
                    "asin": { asin($0) * 180 / .pi }, "acos": { acos($0) * 180 / .pi }, "atan": { atan($0) * 180 / .pi },
                ]
                guard let f = fns[name] else { throw Bad() }
                return f(try unary())
            }
            throw Bad()
        }
    }

    // MARK: Units

    private static let units: [String: Dimension] = {
        var u: [String: Dimension] = [:]
        func add(_ d: Dimension, _ names: String...) { for n in names { u[n] = d } }
        add(UnitLength.millimeters, "mm", "millimeter", "millimeters", "millimetre", "millimetres")
        add(UnitLength.centimeters, "cm", "centimeter", "centimeters", "centimetre", "centimetres")
        add(UnitLength.meters, "m", "meter", "meters", "metre", "metres")
        add(UnitLength.kilometers, "km", "kilometer", "kilometers", "kilometre", "kilometres")
        add(UnitLength.inches, "in", "inch", "inches", "\"")
        add(UnitLength.feet, "ft", "foot", "feet", "'")
        add(UnitLength.yards, "yd", "yard", "yards")
        add(UnitLength.miles, "mi", "mile", "miles")
        add(UnitMass.milligrams, "mg", "milligram", "milligrams")
        add(UnitMass.grams, "g", "gram", "grams")
        add(UnitMass.kilograms, "kg", "kilo", "kilos", "kilogram", "kilograms")
        add(UnitMass.pounds, "lb", "lbs", "pound", "pounds")
        add(UnitMass.ounces, "oz", "ounce", "ounces")
        add(UnitMass.stones, "st", "stone", "stones")
        add(UnitTemperature.celsius, "c", "°c", "celsius", "centigrade")
        add(UnitTemperature.fahrenheit, "f", "°f", "fahrenheit")
        add(UnitTemperature.kelvin, "k", "kelvin")
        add(UnitVolume.milliliters, "ml", "milliliter", "milliliters", "millilitre", "millilitres")
        add(UnitVolume.liters, "l", "liter", "liters", "litre", "litres")
        add(UnitVolume.gallons, "gal", "gallon", "gallons")
        add(UnitVolume.cups, "cup", "cups")
        add(UnitVolume.fluidOunces, "floz", "fl oz")
        add(UnitVolume.tablespoons, "tbsp", "tablespoon", "tablespoons")
        add(UnitVolume.teaspoons, "tsp", "teaspoon", "teaspoons")
        add(UnitSpeed.kilometersPerHour, "kph", "km/h", "kmh")
        add(UnitSpeed.milesPerHour, "mph")
        add(UnitSpeed.metersPerSecond, "m/s")
        add(UnitSpeed.knots, "knot", "knots", "kn")
        add(UnitDuration.seconds, "s", "sec", "secs", "second", "seconds")
        add(UnitDuration.minutes, "min", "mins", "minute", "minutes")
        add(UnitDuration.hours, "h", "hr", "hrs", "hour", "hours")
        add(UnitInformationStorage.kilobytes, "kb")
        add(UnitInformationStorage.megabytes, "mb")
        add(UnitInformationStorage.gigabytes, "gb")
        add(UnitInformationStorage.terabytes, "tb")
        add(UnitArea.squareMeters, "m2", "sqm", "square meters", "square metres")
        add(UnitArea.squareFeet, "ft2", "sqft", "square feet")
        add(UnitArea.acres, "acre", "acres")
        add(UnitArea.hectares, "ha", "hectare", "hectares")
        return u
    }()

    /// "10 km in miles" → 6.2137 mi.
    static func convert(_ q: String) -> (value: Double, shown: String, detail: String)? {
        let s = q.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        guard let m = s.wholeMatch(of: #/(-?[\d.]+)\s*([a-z°\/"' 2]+?)\s+(?:in|to|as|into)\s+([a-z°\/"' 2]+)/#),
              let n = Double(m.1), let from = units[String(m.2).trimmingCharacters(in: .whitespaces)],
              let to = units[String(m.3).trimmingCharacters(in: .whitespaces)], type(of: from) == type(of: to) else { return nil }
        let v = Measurement(value: n, unit: from).converted(to: to).value
        let f = MeasurementFormatter()
        f.unitOptions = .providedUnit
        f.unitStyle = .medium
        f.numberFormatter.maximumFractionDigits = 4
        return (v, f.string(from: Measurement<Unit>(value: v, unit: to)), f.string(from: Measurement<Unit>(value: n, unit: from)))
    }
}
