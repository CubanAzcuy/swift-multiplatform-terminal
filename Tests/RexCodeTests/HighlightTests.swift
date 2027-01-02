import XCTest
@testable import RexCode

final class HighlightTests: XCTestCase {
    private func lex(_ line: String, _ state: LexState = .code) -> [Token] { SwiftLexer(line, state).tokens }
    private func token(_ kind: TokenKind, _ range: Range<Int>) -> Token { Token(kind: kind, range: range) }

    func testKeywordsTypesNumbersAndComments() {
        XCTAssertEqual(lex("let x = Foo(1.5) // n"), [token(.keyword, 0..<3), token(.type, 8..<11), token(.number, 12..<15), token(.comment, 17..<21)])
        XCTAssertEqual(lex("a.default"), [], "a member is not a keyword")
        XCTAssertEqual(lex("@main #if"), [token(.keyword, 0..<5), token(.keyword, 6..<9)])
    }

    func testStrings() {
        XCTAssertEqual(lex("\"a \\(f(\"b\")) c\" + 1..<5"), [token(.string, 0..<15), token(.number, 18..<19), token(.number, 22..<23)])
        XCTAssertEqual(lex("#\"a \"b\" c\"# let"), [token(.string, 0..<11), token(.keyword, 12..<15)])
        XCTAssertEqual(lex("\"open"), [token(.string, 0..<5)])
    }

    func testWhatALineLeavesOpen() {
        let first = SwiftLexer("x /* a /* b", .code)
        XCTAssertEqual(first.tokens, [token(.comment, 2..<11)])
        XCTAssertEqual(first.state, .comment(depth: 2))
        let second = SwiftLexer("*/ c */ let", first.state)
        XCTAssertEqual(second.tokens, [token(.comment, 0..<7), token(.keyword, 8..<11)])
        XCTAssertEqual(second.state, .code)

        let open = SwiftLexer("let s = \"\"\"", .code)
        XCTAssertEqual(open.state, .longString(hashes: 0))
        let close = SwiftLexer("\"\"\" + 2", open.state)
        XCTAssertEqual(close.tokens, [token(.string, 0..<3), token(.number, 6..<7)])
        XCTAssertEqual(close.state, .code)
    }

    func testAChangeAboveColoursWhatFollowsAgain() {
        var h = Highlighter()
        var lines = ["/*", "let", "*/ let"]
        XCTAssertEqual(h.tokens(lines, line: 2), [token(.comment, 0..<2), token(.keyword, 3..<6)])
        XCTAssertEqual(h.tokens(lines, line: 1), [token(.comment, 0..<3)])
        lines[0] = ""
        h.invalidate(from: 0)
        XCTAssertEqual(h.tokens(lines, line: 1), [token(.keyword, 0..<3)])
    }
}
