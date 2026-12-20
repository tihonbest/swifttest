import SwiftUI

/// Lightweight Markdown renderer for AI answers.
/// Supports headings, inline emphasis, lists, quotes, fenced code and tables.
struct NotebookMarkdownView: View {
    let markdown: String

    private var blocks: [MarkdownBlock] {
        NotebookMarkdownParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(blocks) { block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block.kind {
        case .paragraph(let value):
            inlineText(value).font(.system(size: 16)).fixedSize(horizontal: false, vertical: true)
        case .heading(let value, let level):
            inlineText(value)
                .font(.system(size: level == 1 ? 25 : level == 2 ? 21 : 18, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level == 1 ? 8 : 4)
        case .bullet(let value):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text("•").font(.body.weight(.bold)).foregroundColor(Theme.accent)
                inlineText(value).font(.system(size: 16))
            }
            .fixedSize(horizontal: false, vertical: true).padding(.leading, 5)
        case .numbered(let number, let value):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(number).font(.system(size: 15, weight: .semibold)).foregroundColor(Theme.accent)
                inlineText(value).font(.system(size: 16))
            }
            .fixedSize(horizontal: false, vertical: true).padding(.leading, 5)
        case .quote(let value):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Theme.accent).frame(width: 3)
                inlineText(value).font(.system(size: 15)).foregroundColor(Theme.muted)
            }
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
        case .code(let value):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(value).font(.system(size: 13, design: .monospaced)).foregroundColor(Theme.text)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 10))
        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                inlineText(cell)
                                    .font(.system(size: 13, weight: rowIndex == 0 ? .semibold : .regular))
                                    .frame(width: 150, alignment: .leading)
                                    .padding(9).frame(minHeight: 38, alignment: .topLeading)
                                    .background(rowIndex == 0 ? Theme.surface : Color.clear)
                                    .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 0.5) }
                            }
                        }
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5) }
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 0.7))
            }
        case .divider:
            Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 4)
        }
    }

    private func inlineText(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let parsed = try? AttributedString(markdown: source, options: options) {
            return Text(parsed)
        }
        return Text(source)
    }
}

private struct MarkdownBlock: Identifiable {
    enum Kind {
        case paragraph(String), heading(String, Int), bullet(String), numbered(String, String)
        case quote(String), code(String), table([[String]]), divider
    }
    let id: Int
    let kind: Kind
}

private enum NotebookMarkdownParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var result: [MarkdownBlock] = []
        var index = 0
        func add(_ kind: MarkdownBlock.Kind) {
            result.append(MarkdownBlock(id: result.count, kind: kind))
        }

        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.isEmpty { index += 1; continue }

            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let fence = line.hasPrefix("~~~") ? "~~~" : "```"
                index += 1
                var codeLines: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence) { index += 1; break }
                    codeLines.append(lines[index]); index += 1
                }
                add(.code(codeLines.joined(separator: "\n"))); continue
            }

            if index + 1 < lines.count, line.contains("|"), isTableSeparator(lines[index + 1]) {
                var table: [[String]] = [cells(in: line)]
                index += 2
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.isEmpty || !candidate.contains("|") { break }
                    table.append(cells(in: candidate)); index += 1
                }
                add(.table(table)); continue
            }

            if let match = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                let count = line.prefix(while: { $0 == "#" }).count
                add(.heading(String(line.dropFirst(count)).trimmingCharacters(in: .whitespaces), min(count, 3)))
                index += 1; continue
            }
            if line == "---" || line == "***" || line == "___" { add(.divider); index += 1; continue }
            if line.hasPrefix(">") { add(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))); index += 1; continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                add(.bullet(String(line.dropFirst(2)))); index += 1; continue
            }
            if let match = line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                add(.numbered(String(line[match]).trimmingCharacters(in: .whitespaces), String(line[match.upperBound...])))
                index += 1; continue
            }

            var paragraph = [line]
            index += 1
            while index < lines.count {
                let next = lines[index].trimmingCharacters(in: .whitespaces)
                if next.isEmpty || startsBlock(next) { break }
                paragraph.append(next); index += 1
            }
            add(.paragraph(paragraph.joined(separator: " ")))
        }
        return result
    }

    private static func startsBlock(_ line: String) -> Bool {
        line.hasPrefix("#") || line.hasPrefix(">") || line.hasPrefix("- ") ||
        line.hasPrefix("* ") || line.hasPrefix("+ ") || line.hasPrefix("```") ||
        line.hasPrefix("~~~") || line == "---" || line == "***" || line == "___" ||
        line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) != nil
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let values = cells(in: line)
        return !values.isEmpty && values.allSatisfy { value in
            let cleaned = value.replacingOccurrences(of: ":", with: "")
            return cleaned.count >= 3 && cleaned.allSatisfy { $0 == "-" }
        }
    }

    private static func cells(in line: String) -> [String] {
        var value = line.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("|") { value.removeFirst() }
        if value.hasSuffix("|") { value.removeLast() }
        return value.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
