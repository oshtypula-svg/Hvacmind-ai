import Foundation

/// Minimal block-level Markdown parser for chat rendering.
/// Inline styling (bold, italic, code, links) is left to `AttributedString(markdown:)` in the UI.
/// Supports: headings, paragraphs, bullet/numbered lists, fenced code, tables, block quotes,
/// display formulas (`$$ … $$`), and horizontal rules. Tolerates incomplete input while streaming.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bulletList([String])
    case numberedList(start: Int, items: [String])
    case code(language: String?, code: String)
    case table(header: [String], rows: [[String]])
    case quote(String)
    case formula(String)
    case rule
}

public enum MarkdownParser {
    public static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var i = 0
        var paragraph: [String] = []

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // Fenced code (an unterminated fence during streaming runs to end of text).
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i])
                    i += 1
                }
                i += 1 // skip closing fence (no-op past end)
                blocks.append(.code(language: lang.isEmpty ? nil : lang, code: body.joined(separator: "\n")))
                continue
            }

            // Display formula: $$ … $$ (single or multi-line)
            if trimmed.hasPrefix("$$") {
                flushParagraph()
                var content = String(trimmed.dropFirst(2))
                if content.hasSuffix("$$"), content.count >= 2 {
                    content = String(content.dropLast(2))
                    blocks.append(.formula(content.trimmingCharacters(in: .whitespaces)))
                    i += 1
                    continue
                }
                var body: [String] = content.isEmpty ? [] : [content]
                i += 1
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    i += 1
                    if l.hasSuffix("$$") {
                        let last = String(l.dropLast(2))
                        if !last.isEmpty { body.append(last) }
                        break
                    }
                    body.append(l)
                }
                blocks.append(.formula(body.joined(separator: "\n").trimmingCharacters(in: .whitespaces)))
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                i += 1
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            // Table: header row, then separator row of dashes.
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushParagraph()
                let header = splitRow(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let r = lines[i].trimmingCharacters(in: .whitespaces)
                    guard r.hasPrefix("|") else { break }
                    var cells = splitRow(r)
                    if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
                    rows.append(Array(cells.prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var body: [String] = []
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    guard l.hasPrefix(">") else { break }
                    body.append(String(l.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(body.joined(separator: "\n")))
                continue
            }

            if bulletContent(trimmed) != nil {
                flushParagraph()
                var items: [String] = []
                while i < lines.count, let item = bulletContent(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append(item)
                    i += 1
                }
                blocks.append(.bulletList(items))
                continue
            }

            if let first = numberedContent(trimmed) {
                flushParagraph()
                var items: [String] = []
                while i < lines.count, let next = numberedContent(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append(next.1)
                    i += 1
                }
                blocks.append(.numberedList(start: first.0, items: items))
                continue
            }

            paragraph.append(trimmed)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    static func parseHeading(_ line: String) -> MarkdownBlock? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        return .heading(level: level, text: rest.trimmingCharacters(in: .whitespaces))
    }

    static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("|"), t.contains("-") else { return false }
        return t.allSatisfy { "|-: ".contains($0) }
    }

    static func splitRow(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func bulletContent(_ line: String) -> String? {
        for marker in ["- ", "* ", "• "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count))
        }
        return nil
    }

    static func numberedContent(_ line: String) -> (Int, String)? {
        var digits = ""
        var idx = line.startIndex
        while idx < line.endIndex, line[idx].isASCII, line[idx].isNumber {
            digits.append(line[idx])
            idx = line.index(after: idx)
        }
        guard !digits.isEmpty, digits.count <= 3, idx < line.endIndex,
              line[idx] == "." || line[idx] == ")" else { return nil }
        let after = line.index(after: idx)
        guard after < line.endIndex, line[after] == " " else { return nil }
        return (Int(digits) ?? 1, String(line[line.index(after: after)...]))
    }
}
