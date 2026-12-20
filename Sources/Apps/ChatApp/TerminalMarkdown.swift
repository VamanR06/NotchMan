import Foundation

/// Turns what Claude Code drew in the terminal back into Markdown, for the reply in progress (read off the screen
/// until the finished reply reaches the session file).
///
/// Claude Code renders a Markdown table one of two ways, and both read back exactly:
/// - boxed: `┌─┬─┐`, then each row as `│ cell │ cell │` lines (a long cell wraps onto more lines of the same row),
///   `├─┼─┤` between rows (and under the header), `└─┴─┘` at the end;
/// - stacked, when the box won't fit the terminal: each row as `Header: value` lines (wrapped values continue on
///   lines indented by two spaces), rows separated by a line of `─`.
/// Everything else passes through unchanged.
enum TerminalMarkdown {
    static func unrender(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var out: [String] = []
        var index = 0
        while index < lines.count {
            if let (table, next) = boxedTable(lines, from: index) ?? stackedTable(lines, from: index) {
                if let last = out.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { out.append("") }
                out.append(contentsOf: table)
                if next < lines.count, !lines[next].trimmingCharacters(in: .whitespaces).isEmpty { out.append("") }
                index = next
            } else {
                out.append(lines[index])
                index += 1
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: - Boxed

    private static func boxedTable(_ lines: [String], from start: Int) -> ([String], Int)? {
        guard lines[start].trimmingCharacters(in: .whitespaces).hasPrefix("┌") else { return nil }
        var rows: [[String]] = []
        var current: [[String]] = []   // the wrapped lines of the row being read, as cells
        var index = start + 1
        func finishRow() {
            guard let width = current.map(\.count).max(), width > 0 else { return }
            rows.append((0..<width).map { column in
                current.compactMap { column < $0.count ? $0[column] : nil }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            })
            current = []
        }
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("└") {
                index += 1
                break
            }
            if line.hasPrefix("├") {
                finishRow()
            } else if line.hasPrefix("│") {
                var cells = line.components(separatedBy: "│").map { $0.trimmingCharacters(in: .whitespaces) }
                cells.removeFirst()
                if cells.last?.isEmpty == true { cells.removeLast() }
                current.append(cells)
            } else {
                // Not part of the box (the reply is still coming in): end the table here.
                break
            }
            index += 1
        }
        finishRow()
        guard let header = rows.first else { return nil }
        return (markdownTable(header: header, rows: Array(rows.dropFirst())), index)
    }

    // MARK: - Stacked

    private static func isSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= 8 && trimmed.allSatisfy { $0 == "─" }
    }

    /// `Name: value` (the name has no colon and isn't long).
    private static func field(_ line: String) -> (key: String, value: String)? {
        guard !line.hasPrefix(" "), let colon = line.range(of: ": ") else { return nil }
        let key = String(line[..<colon.lowerBound])
        guard !key.isEmpty, key.count <= 40, !key.contains(":"), !key.hasPrefix("-"), !key.hasPrefix("*") else { return nil }
        return (key, String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces))
    }

    private static func stackedTable(_ lines: [String], from start: Int) -> ([String], Int)? {
        guard field(lines[start]) != nil else { return nil }
        var groups: [[(key: String, value: String)]] = [[]]
        var index = start
        while index < lines.count {
            let line = lines[index]
            if isSeparator(line) {
                // A separator only continues the table when another row follows it.
                guard index + 1 < lines.count, field(lines[index + 1]) != nil else { break }
                groups.append([])
            } else if let field = field(line) {
                groups[groups.count - 1].append(field)
            } else if line.hasPrefix("  "), !line.trimmingCharacters(in: .whitespaces).isEmpty,
                      !groups[groups.count - 1].isEmpty {
                groups[groups.count - 1][groups[groups.count - 1].count - 1].value += " "
                    + line.trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
            index += 1
        }
        // At least two rows, and every row names the same columns in the same order (empty cells are left out).
        guard groups.count >= 2, let first = groups.first, !first.isEmpty else { return nil }
        var header: [String] = []
        for group in groups {
            for (key, _) in group where !header.contains(key) { header.append(key) }
        }
        guard groups.allSatisfy({ group in
            let keys = group.map(\.key)
            return keys == header.filter(keys.contains)
        }) else { return nil }
        let rows = groups.map { group in header.map { key in group.first { $0.key == key }?.value ?? "" } }
        return (markdownTable(header: header, rows: rows), index)
    }

    // MARK: -

    private static func markdownTable(header: [String], rows: [[String]]) -> [String] {
        let width = max(header.count, rows.map(\.count).max() ?? 0)
        func line(_ cells: [String]) -> String {
            let padded = cells + Array(repeating: "", count: max(0, width - cells.count))
            return "| " + padded.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        return [line(header), "|" + Array(repeating: " --- |", count: width).joined()] + rows.map(line)
    }
}
