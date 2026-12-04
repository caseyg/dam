import Foundation

/// One block of a markdown document, as a reader draws it. Inline styling
/// stays in the text for the view to apply.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case item(depth: Int, marker: Marker, text: String)
    case quote(String)
    case code(String)
    /// Rows of cells; the first row is the header.
    case table([[String]])
    case rule

    public enum Marker: Equatable, Sendable {
        case bullet
        case number(String)
        case task(done: Bool)
    }

    /// Splits a document into blocks. It covers what notes and READMEs use:
    /// headings, lists, task lists, quotes, fenced code, tables and rules.
    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }

        var index = 0
        // Front matter reads best as it was written.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            blocks.append(.code(lines[1..<end].joined(separator: "\n")))
            index = end + 1
        }
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix(3))
                var code: [String] = []
                while index < lines.count,
                    !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence)
                {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(code.joined(separator: "\n")))
            } else if trimmed.isEmpty {
                flush()
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if isRule(trimmed) {
                flush()
                blocks.append(.rule)
            } else if trimmed.hasPrefix(">") {
                flush()
                var quoted = [unquote(trimmed)]
                while index < lines.count,
                    lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">")
                {
                    quoted.append(unquote(lines[index].trimmingCharacters(in: .whitespaces)))
                    index += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
            } else if let item = item(line) {
                flush()
                blocks.append(item)
            } else if trimmed.contains("|"), index < lines.count, isTableDivider(lines[index]) {
                flush()
                var rows = [cells(trimmed)]
                index += 1
                while index < lines.count, lines[index].contains("|"),
                    !lines[index].trimmingCharacters(in: .whitespaces).isEmpty
                {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                blocks.append(.table(rows))
            } else if paragraph.isEmpty, line.hasPrefix(" ") || line.hasPrefix("\t"),
                case .item(let depth, let marker, let text)? = blocks.last
            {
                // An indented line under a list item carries the item on.
                blocks[blocks.count - 1] = .item(depth: depth, marker: marker, text: text + " " + trimmed)
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func unquote(_ line: String) -> String {
        String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    private static func item(_ line: String) -> MarkdownBlock? {
        var indent = 0
        var rest = Substring(line)
        while let first = rest.first, first == " " || first == "\t" {
            indent += first == "\t" ? 4 : 1
            rest = rest.dropFirst()
        }
        let marker: Marker
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            marker = .bullet
            rest = rest.dropFirst(2)
        } else {
            let digits = rest.prefix { $0.isNumber }
            let after = rest.dropFirst(digits.count)
            guard !digits.isEmpty, digits.count <= 9, let stop = after.first, stop == "." || stop == ")",
                after.dropFirst().first == " "
            else { return nil }
            marker = .number(String(digits))
            rest = after.dropFirst(2)
        }
        var text = rest.trimmingCharacters(in: .whitespaces)
        var kind = marker
        if marker == .bullet {
            for (box, done) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where text.hasPrefix(box) {
                kind = .task(done: done)
                text = String(text.dropFirst(box.count))
            }
        }
        return .item(depth: min(indent / 2, 6), marker: kind, text: text)
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("-") && trimmed.contains("|")
            && trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
