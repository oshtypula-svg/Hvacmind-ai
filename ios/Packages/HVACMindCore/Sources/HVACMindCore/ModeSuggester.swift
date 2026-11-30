import Foundation

/// Deterministic, on-device mode suggestion. Mirrors `suggestMode` in
/// backend/src/prompt/systemPrompt.ts; the backend remains authoritative once connected.
/// The user can always override the suggestion.
public enum ModeSuggester {
    public struct Suggestion: Equatable, Sendable {
        public var mode: AIMode
        public var reason: String
    }

    private static let rules: [(AIMode, String, String)] = [
        (.engineering, "Looks like a calculation.",
         #"\b(calculate|calc|how many (btu|cfm|tons?)|ohm'?s law|superheat|subcool|delta ?t|duct size|static pressure conversion)\b"#),
        (.diagnostic, "Describes a symptom or fault.",
         #"\b(not (working|cooling|heating|igniting)|won'?t|no (heat|cool|cooling)|error|fault|code|flash(ing)?|blink|tripp?ing|short cycl|lockout|diagnos)"#),
        (.research, "Asks for documentation.",
         #"\b(manual|spec(ification)?s?|wiring diagram|bulletin|installation instructions|datasheet|part number)\b"#),
        (.learning, "Learning request.",
         #"\b(quiz|teach me|explain how|learn|study|exam|epa 608|nate)\b"#),
    ]

    public static func suggest(for text: String) -> Suggestion {
        let lower = text.lowercased()
        for (mode, reason, pattern) in rules where lower.range(of: pattern, options: .regularExpression) != nil {
            return Suggestion(mode: mode, reason: reason)
        }
        return Suggestion(mode: .ask, reason: "General question.")
    }
}

/// Derives a short conversation title from the first user message. Deterministic, no AI call.
public enum ConversationTitler {
    public static let maxLength = 48

    public static func title(from text: String) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "New conversation" }
        if collapsed.count <= maxLength { return collapsed }
        let cut = collapsed.prefix(maxLength)
        if let lastSpace = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: lastSpace) > maxLength / 2 {
            return String(cut[..<lastSpace]) + "…"
        }
        return String(cut) + "…"
    }
}
