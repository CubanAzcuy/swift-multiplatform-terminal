// A small Swift tokenizer, one line at a time: what a line leaves open (a comment, a long string) is carried to the next.

enum TokenKind: Equatable { case keyword, string, comment, number, type }

struct Token: Equatable {
    var kind: TokenKind
    /// In characters of the line.
    var range: Range<Int>
}

enum LexState: Equatable {
    case code
    /// Block comments nest in Swift.
    case comment(depth: Int)
    /// A `"""` string, with the number of `#` around it.
    case longString(hashes: Int)
}

private let swiftKeywords: Set<String> = [
    "actor", "any", "as", "associatedtype", "async", "await", "borrowing", "break", "case", "catch", "class", "consuming", "continue",
    "convenience", "default", "defer", "deinit", "didSet", "do", "dynamic", "else", "enum", "extension", "fallthrough", "false",
    "fileprivate", "final", "for", "func", "get", "guard", "if", "import", "in", "indirect", "infix", "init", "inout", "internal", "is",
    "isolated", "lazy", "let", "macro", "mutating", "nil", "nonisolated", "nonmutating", "open", "operator", "optional", "override",
    "package", "postfix", "precedencegroup", "prefix", "private", "protocol", "public", "repeat", "required", "rethrows", "return", "self",
    "Self", "sending", "set", "some", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true", "try", "typealias",
    "unowned", "var", "weak", "where", "while", "willSet",
]

struct SwiftLexer {
    private let text: [Character]
    private var at = 0
    private(set) var tokens: [Token] = []
    private(set) var state: LexState

    init(_ line: String, _ state: LexState) {
        text = Array(line)
        self.state = state
        run()
    }

    private func peek(_ offset: Int = 0) -> Character? { at + offset < text.count ? text[at + offset] : nil }
    private func matches(_ word: String, at offset: Int = 0) -> Bool {
        var i = offset
        for c in word { if peek(i) != c { return false }; i += 1 }
        return true
    }
    private func hashes(at offset: Int) -> Int { var n = 0; while peek(offset + n) == "#" { n += 1 }; return n }
    private mutating func add(_ kind: TokenKind, from start: Int) { if at > start { tokens.append(Token(kind: kind, range: start..<at)) } }

    private mutating func run() {
        switch state {
        case .code: break
        case let .comment(depth): comment(depth, from: 0)
        case let .longString(n): longString(n, from: 0)
        }
        while let c = peek() {
            let start = at
            if matches("//") { at = text.count; add(.comment, from: start) }
            else if matches("/*") { at += 2; comment(1, from: start) }
            else if c == "\"" { string(0, from: start) }
            else if c == "#" {
                let n = hashes(at: 0)
                if peek(n) == "\"" { at += n; string(n, from: start) }
                else { at += n; word(); add(.keyword, from: start) }       // #if, #available
            }
            else if c == "@" { at += 1; word(); add(.keyword, from: start) }
            else if c == "`" { at += 1; word(); if peek() == "`" { at += 1 } }
            else if c == "$" { at += 1; word() }
            else if c.isNumber { number(); add(.number, from: start) }
            else if c.isLetter || c == "_" {
                let member = start > 0 && text[start - 1] == "."
                word()
                let name = String(text[start..<at])
                if swiftKeywords.contains(name), !member || name == "self" || name == "init" { add(.keyword, from: start) }
                else if c.isUppercase { add(.type, from: start) }
            }
            else { at += 1 }
        }
    }

    private mutating func word() { while let c = peek(), c.isLetter || c.isNumber || c == "_" { at += 1 } }

    private mutating func number() {
        while let c = peek() {
            if c.isLetter || c.isNumber || c == "_" {
                at += 1
                // The sign of an exponent.
                if c == "e" || c == "E" || c == "p" || c == "P", peek() == "+" || peek() == "-", peek(1)?.isNumber == true { at += 1 }
            } else if c == ".", peek(1)?.isNumber == true { at += 1 }      // not the dots of `1..<5`
            else { return }
        }
    }

    private mutating func comment(_ depth: Int, from start: Int) {
        var depth = depth
        while at < text.count, depth > 0 {
            if matches("*/") { depth -= 1; at += 2 }
            else if matches("/*") { depth += 1; at += 2 }
            else { at += 1 }
        }
        state = depth > 0 ? .comment(depth: depth) : .code
        add(.comment, from: start)
    }

    /// `at` is on the first quote; `n` is the number of `#` before it.
    private mutating func string(_ n: Int, from start: Int) {
        if matches("\"\"\"") { at += 3; longString(n, from: start); return }
        at += 1
        while at < text.count {
            if text[at] == "\\", hashes(at: 1) >= n {
                at += 1 + n
                if peek() == "(" { interpolation() } else { at += 1 }
            } else if text[at] == "\"", hashes(at: 1) >= n { at += 1 + n; break }
            else { at += 1 }
        }
        at = min(at, text.count)
        add(.string, from: start)
    }

    private mutating func longString(_ n: Int, from start: Int) {
        state = .longString(hashes: n)
        while at < text.count {
            if text[at] == "\\", hashes(at: 1) >= n { at += 2 + n }
            else if matches("\"\"\""), hashes(at: 3) >= n { at += 3 + n; state = .code; break }
            else { at += 1 }
        }
        at = min(at, text.count)
        add(.string, from: start)
    }

    /// `\( ... )` inside a string: its brackets and its own strings do not end the outer one.
    private mutating func interpolation() {
        var depth = 0, quoted = false
        while at < text.count {
            let c = text[at]
            at += 1
            if quoted { if c == "\\" { at += 1 } else if c == "\"" { quoted = false } }
            else if c == "\"" { quoted = true }
            else if c == "(" { depth += 1 }
            else if c == ")" { depth -= 1; if depth == 0 { return } }
        }
    }
}

/// The state each line starts in, worked out as far as it was asked for and kept until the text above it changes.
struct Highlighter {
    private var states: [LexState] = [.code]

    /// The tokens of `lines[line]`.
    mutating func tokens(_ lines: [String], line: Int) -> [Token] {
        while states.count <= line {
            let at = states.count - 1
            states.append(SwiftLexer(lines[at], states[at]).state)
        }
        return SwiftLexer(lines[line], states[line]).tokens
    }

    /// Line `line` changed: what starts after it is no longer known.
    mutating func invalidate(from line: Int) {
        if states.count > line + 1 { states.removeSubrange((line + 1)...) }
    }
}
