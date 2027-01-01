import AppKit
import SwiftUI

/// Renders a model reply as formatted markdown: fenced code blocks (monospaced, with a
/// language label, copy button, light syntax colouring and horizontal scrolling), headings,
/// bullet and numbered lists, quotes, and inline **bold**, *italic*, `code` and links.
/// Safe to use while a reply is still streaming: an unclosed ``` fence renders as code.
struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownParser.blocks(from: text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let language, let code):
                    CodeBlockView(language: language, code: code)
                case .heading(let level, let content):
                    inline(content)
                        .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                        .padding(.top, 4)
                case .bullet(let marker, let content, let indent):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker).foregroundStyle(.secondary).monospacedDigit()
                        inline(content)
                    }
                    .padding(.leading, CGFloat(indent) * 14)
                case .quote(let content):
                    inline(content)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(.tertiary).frame(width: 3)
                        }
                case .rule:
                    Divider()
                case .paragraph(let content):
                    inline(content)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inline(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        var attributed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        // Give `inline code` a monospaced font and a tint so it stands out from prose.
        for run in attributed.runs where run.inlinePresentationIntent?.contains(.code) == true {
            attributed[run.range].font = .system(.body, design: .monospaced)
            attributed[run.range].foregroundColor = .pink
        }
        return Text(attributed)
    }
}

// MARK: - Code block

struct CodeBlockView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(SyntaxHighlighter.highlight(code, language: language))
                    .font(.system(size: 12.5, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(12)
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Parsing

enum MarkdownBlock: Equatable {
    case code(language: String, code: String)
    case heading(level: Int, text: String)
    case bullet(marker: String, text: String, indent: Int)
    case quote(String)
    case rule
    case paragraph(String)
}

enum MarkdownParser {
    static func blocks(from text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var codeLines: [String] = []
        var codeLanguage: String?
        var fence = ""

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll()
            }
        }

        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if let language = codeLanguage {
                if trimmed.hasPrefix(fence) && trimmed.allSatisfy({ $0 == fence.first }) {
                    blocks.append(.code(language: language, code: codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    codeLanguage = nil
                } else {
                    codeLines.append(rawLine)
                }
                continue
            }

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                let marker = trimmed.first!
                fence = String(trimmed.prefix { $0 == marker })
                codeLanguage = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if let heading = headingLevel(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading, text: String(trimmed.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            } else if ["---", "***", "___"].contains(trimmed) {
                flushParagraph()
                blocks.append(.rule)
            } else if trimmed.hasPrefix("> ") {
                flushParagraph()
                blocks.append(.quote(String(trimmed.dropFirst(2))))
            } else if let (marker, content) = listItem(trimmed) {
                flushParagraph()
                let indent = rawLine.prefix { $0 == " " }.count / 2
                blocks.append(.bullet(marker: marker, text: content, indent: indent))
            } else {
                paragraph.append(trimmed)
            }
        }

        flushParagraph()
        if let language = codeLanguage {  // still streaming inside a fence
            blocks.append(.code(language: language, code: codeLines.joined(separator: "\n")))
        }
        return blocks
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func listItem(_ line: String) -> (String, String)? {
        for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
            return ("•", String(line.dropFirst(2)))
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3, line.dropFirst(digits.count).hasPrefix(". ") {
            return ("\(digits).", String(line.dropFirst(digits.count + 2)))
        }
        return nil
    }
}

// MARK: - Syntax colouring

/// Small, language-agnostic highlighter: comments, strings, numbers and common keywords.
/// Good enough for chat replies; swap in a real highlighter (e.g. Tree-sitter) later.
enum SyntaxHighlighter {
    private static let keywords: Set<String> = [
        // shared across C-family, Swift, JS/TS, Python, Go, Rust, shell
        "func", "function", "def", "class", "struct", "enum", "protocol", "interface", "extension",
        "let", "var", "const", "val", "mut", "fn", "impl", "trait", "type", "import", "from", "export",
        "return", "if", "else", "elif", "for", "while", "do", "switch", "case", "default", "break",
        "continue", "in", "of", "try", "catch", "except", "finally", "throw", "throws", "raise",
        "async", "await", "new", "public", "private", "protected", "static", "final", "override",
        "self", "this", "super", "nil", "null", "None", "true", "false", "True", "False", "guard",
        "package", "go", "defer", "with", "as", "is", "not", "and", "or", "lambda", "yield", "pub",
        "use", "mod", "match", "where", "echo", "then", "fi", "done", "select", "insert", "update",
        "delete", "create", "table", "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE", "CREATE",
    ]

    static func highlight(_ code: String, language: String) -> AttributedString {
        let hashComments = ["python", "py", "bash", "sh", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml", "r", "perl"]
            .contains(language.lowercased())
        var result = AttributedString()
        let chars = Array(code)
        var i = 0

        func append(_ s: String, _ color: Color? = nil) {
            var part = AttributedString(s)
            if let color { part.foregroundColor = color }
            result += part
        }

        while i < chars.count {
            let c = chars[i]
            // Line comments: // or #
            if (c == "/" && i + 1 < chars.count && chars[i + 1] == "/") || (c == "#" && hashComments) {
                var j = i
                while j < chars.count && chars[j] != "\n" { j += 1 }
                append(String(chars[i..<j]), .gray)
                i = j
            } else if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {  // block comment
                var j = i + 2
                while j + 1 < chars.count && !(chars[j] == "*" && chars[j + 1] == "/") { j += 1 }
                j = min(j + 2, chars.count)
                append(String(chars[i..<j]), .gray)
                i = j
            } else if c == "\"" || c == "'" || c == "`" {  // strings
                var j = i + 1
                while j < chars.count && chars[j] != c && chars[j] != "\n" {
                    if chars[j] == "\\" { j += 1 }
                    j += 1
                }
                j = min(j + 1, chars.count)
                append(String(chars[i..<j]), .green)
                i = j
            } else if c.isNumber {
                var j = i
                while j < chars.count && (chars[j].isNumber || chars[j] == "." || chars[j] == "_" || chars[j].isHexDigit || chars[j] == "x") { j += 1 }
                append(String(chars[i..<j]), .orange)
                i = j
            } else if c.isLetter || c == "_" {
                var j = i
                while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                let word = String(chars[i..<j])
                if keywords.contains(word) {
                    append(word, .purple)
                } else if j < chars.count && chars[j] == "(" {
                    append(word, .blue)  // function call
                } else if word.first?.isUppercase == true {
                    append(word, .teal)  // type names
                } else {
                    append(word)
                }
                i = j
            } else {
                append(String(c))
                i += 1
            }
        }
        return result
    }
}
