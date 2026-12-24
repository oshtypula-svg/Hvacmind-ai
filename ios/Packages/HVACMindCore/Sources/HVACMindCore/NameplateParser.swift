import Foundation

/// One line of on-device text recognition output (Apple Vision), with its confidence 0...1.
public struct RecognizedLine: Sendable, Equatable {
    public var text: String
    public var confidence: Double
    public init(_ text: String, confidence: Double = 1) {
        self.text = text
        self.confidence = confidence
    }
}

/// Pulls labelled values out of nameplate text. It only reports what is printed next to a
/// recognised label (or, for the brand, a known manufacturer name): it never infers values.
/// Every result carries a confidence, and the technician confirms all fields before saving.
public enum NameplateParser {
    /// Brand names to recognise on a plate (names only; no product data).
    public static let knownManufacturers = [
        "Lennox", "Carrier", "Bryant", "Goodman", "Amana", "Trane", "American Standard", "Rheem", "Ruud", "York",
        "Bosch", "Daikin", "Mitsubishi Electric", "LG", "Fujitsu", "AAON", "Laars", "Navien", "Lochinvar",
        "Weil-McLain", "Aprilaire", "Honeywell", "Resideo", "Ecobee", "Copeland", "Emerson", "Payne", "Heil",
        "Tempstar", "Comfortmaker", "Arcoaire", "Coleman", "Luxaire", "Frigidaire", "Gibson", "Maytag", "Nordyne",
        "Ducane", "Armstrong Air", "AirEase", "Concord", "Day & Night", "Keeprite", "Napoleon", "Weather King",
    ]

    struct Rule {
        let key: NameplateFieldKey
        let label: String          // regex for the label
        let value: String          // regex the value must match (anchored at the start of the remaining text)
        let unit: String?
    }

    // Order matters: longer/more specific labels first so "MIN CIRCUIT AMPS" isn't read as something else.
    static let rules: [Rule] = [
        Rule(key: .modelNumber, label: #"\b(?:MODEL\s*(?:NUMBER|NO\b\.?|#)?|M/N|MOD\.?\s*NO\b\.?)"#, value: #"[A-Z0-9][A-Z0-9\-/.]{3,30}"#, unit: nil),
        Rule(key: .serialNumber, label: #"\b(?:SERIAL\s*(?:NUMBER|NO\b\.?|#)?|S/N|SER\.?\s*NO\b\.?)"#, value: #"[A-Z0-9][A-Z0-9\-]{3,30}"#, unit: nil),
        Rule(key: .mca, label: #"\b(?:MCA|MIN(?:IMUM|\.)?\s*CIRCUIT\s*AMP(?:ACITY|S|\.)?)"#, value: #"\d{1,3}(?:\.\d{1,2})?"#, unit: "A"),
        Rule(key: .mocp, label: #"\b(?:MOCP|MAX(?:IMUM|\.)?\s*(?:OVERCURRENT\s*PROTECTION|FUSE(?:\s*(?:OR|/)\s*(?:CKT\.?\s*)?(?:BKR|BREAKER))?|BREAKER|FUSE\s*SIZE)(?:\s*SIZE)?)"#, value: #"\d{1,3}"#, unit: "A"),
        Rule(key: .rla, label: #"\bRLA\b"#, value: #"\d{1,3}(?:\.\d{1,2})?"#, unit: "A"),
        Rule(key: .lra, label: #"\bLRA\b"#, value: #"\d{1,4}(?:\.\d{1,2})?"#, unit: "A"),
        Rule(key: .fla, label: #"\bFLA\b"#, value: #"\d{1,3}(?:\.\d{1,2})?"#, unit: "A"),
        Rule(key: .voltage, label: #"\b(?:VOLTS?|VOLTAGE|V\.?A\.?C\.?)\b"#, value: #"\d{2,3}(?:\s*[-/]\s*\d{2,3})?"#, unit: "V"),
        Rule(key: .phase, label: #"\b(?:PH(?:ASE)?|Ø)\b"#, value: #"[13]\b"#, unit: nil),
        Rule(key: .frequencyHz, label: #"\b(?:HZ|HERTZ|CYCLES?)\b"#, value: #"(?:50|60)(?:\s*/\s*(?:50|60))?\b"#, unit: "Hz"),
        Rule(key: .refrigerantCharge, label: #"\b(?:(?:FACTORY\s*)?CHARGE|REFRIG(?:ERANT)?\.?\s*CHARGE)\b"#, value: #"\d{1,3}(?:\.\d{1,2})?\s*(?:LBS?|OZ|KG|G)\b(?:\s*\d{1,2}(?:\.\d)?\s*OZ\b)?"#, unit: nil),
        Rule(key: .refrigerantType, label: #"\b(?:REFRIGERANT|REFRIG\.?)\b(?!\s*CHARGE)"#, value: #"R-?\d{2,4}[A-Z]{0,2}\b"#, unit: nil),
        Rule(key: .heatingCapacity, label: #"\b(?:HEATING\s*)?INPUT(?:\s*BTU/?H)?\b"#, value: #"\d{1,3}(?:,\d{3})+|\d{4,7}"#, unit: "BTU/h"),
        Rule(key: .coolingCapacity, label: #"\b(?:COOLING\s*CAPACITY|NOMINAL\s*CAPACITY)\b"#, value: #"\d{1,3}(?:,\d{3})+|\d{4,7}|\d{1,2}(?:\.\d)?\s*TONS?"#, unit: nil),
        Rule(key: .manufactureDate, label: #"\b(?:MFG\.?\s*DATE|DATE\s*(?:OF\s*)?MANUFACTURE|MFD\.?|MANUFACTURED)\b"#, value: #"\d{1,2}[/-]\d{2,4}(?:[/-]\d{2,4})?|(?:JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC)[A-Z]*\.?\s*\d{4}|\d{4}[/-]\d{1,2}"#, unit: nil),
    ]

    public static func parse(_ lines: [RecognizedLine]) -> Nameplate {
        var out: Nameplate = [:]
        let upper = lines.map { RecognizedLine($0.text.uppercased().replacingOccurrences(of: "  ", with: " "), confidence: $0.confidence) }

        for (i, line) in upper.enumerated() {
            for rule in rules where out[rule.key] == nil {
                guard let labelRange = line.text.range(of: rule.label, options: .regularExpression) else { continue }
                // Value on the same line, after the label and optional ":", "=" or "#".
                var rest = String(line.text[labelRange.upperBound...])
                rest = rest.replacingOccurrences(of: #"^\s*[:=#.]?\s*"#, with: "", options: .regularExpression)
                if let v = leading(rule.value, in: rest) {
                    out[rule.key] = NameplateField(value: tidy(v, key: rule.key), unit: rule.unit, confidence: line.confidence * 0.95, source: .scan)
                } else if rest.trimmingCharacters(in: .whitespaces).isEmpty, i + 1 < upper.count, let v = leading(rule.value, in: upper[i + 1].text) {
                    // Label alone on its line: the value is usually on the next line.
                    out[rule.key] = NameplateField(value: tidy(v, key: rule.key), unit: rule.unit, confidence: min(line.confidence, upper[i + 1].confidence) * 0.75, source: .scan)
                }
            }
        }

        // Refrigerant type is often printed without a label ("R-410A").
        if out[.refrigerantType] == nil {
            for line in upper {
                if let r = line.text.range(of: #"\bR-?(?:22|32|134A|404A|407C|410A|454B|452B|448A|449A|513A|1234YF|290|744)\b"#, options: .regularExpression) {
                    out[.refrigerantType] = NameplateField(value: tidy(String(line.text[r]), key: .refrigerantType), confidence: line.confidence * 0.8, source: .scan)
                    break
                }
            }
        }

        // Manufacturer: a known brand name printed on the plate.
        for line in lines {
            if let brand = knownManufacturers.first(where: { line.text.range(of: "\\b\(NSRegularExpression.escapedPattern(for: $0))\\b", options: [.regularExpression, .caseInsensitive]) != nil }) {
                out[.manufacturer] = NameplateField(value: brand, confidence: line.confidence * 0.9, source: .scan)
                break
            }
        }
        return out
    }

    private static func leading(_ pattern: String, in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let r = trimmed.range(of: "^(?:\(pattern))", options: .regularExpression) else { return nil }
        return String(trimmed[r])
    }

    private static func tidy(_ v: String, key: NameplateFieldKey) -> String {
        var s = v.trimmingCharacters(in: CharacterSet(charactersIn: " .,:;"))
        if key == .refrigerantType, !s.contains("-"), s.hasPrefix("R") { s = "R-" + s.dropFirst() }
        if key == .voltage { s = s.replacingOccurrences(of: " ", with: "") }
        return s
    }
}
