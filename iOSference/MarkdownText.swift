import SwiftUI

/// Shows the Markdown that small models write: headings, lists, code blocks and inline styles.
struct MarkdownText: View {
    enum Block: Equatable {
        case heading(String), paragraph(String), item(marker: String, text: String, level: Int), code(String)
    }

    private let blocks: [Block]

    init(_ source: String) { blocks = Self.parse(source) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text): Text(Self.inline(text)).font(.headline).padding(.top, 4)
                case .paragraph(let text): Text(Self.inline(text))
                case .item(let marker, let text, let level):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).foregroundStyle(.secondary).monospacedDigit()
                        Text(Self.inline(text))
                    }
                    .padding(.leading, CGFloat(level) * 18)
                case .code(let text):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(text).font(.footnote.monospaced()).padding(14)
                    }
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .lineSpacing(3)
    }

    static func parse(_ source: String) -> [Block] {
        var blocks: [Block] = [], paragraph: [String] = [], code: [String]?
        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))); code = nil } else { endParagraph(); code = [] }
            } else if code != nil {
                code?.append(line)
            } else if trimmed.isEmpty || trimmed.wholeMatch(of: /([-*_])\1{2,}/) != nil {
                endParagraph()
            } else if let match = trimmed.wholeMatch(of: /#{1,6}\s+(.+)/) {
                endParagraph()
                blocks.append(.heading(String(match.1)))
            } else if let match = trimmed.wholeMatch(of: /([-*+•]|\d{1,3}[.)])\s+(.+)/) {
                endParagraph()
                let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                let marker = match.1.first?.isNumber == true ? String(match.1) : "•"
                blocks.append(.item(marker: marker, text: String(match.2), level: min(indent / 2, 3)))
            } else {
                paragraph.append(trimmed)
            }
        }
        endParagraph()
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) } // still being written
        return blocks
    }

    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
