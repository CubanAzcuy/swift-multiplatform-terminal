import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformTerminal

@MainActor
final class LayoutTests: XCTestCase {
    func testColumnRowAndPadding() {
        let t = TerminalTest(columns: 20, rows: 10) {
            Column(Modifier.padding(left: 2, top: 1)) {
                Text("Title")
                Row(spacing: 1) { Text("a"); Text("b"); Text("c") }
            }
        }
        XCTAssertEqual(t.frame, "\n  Title\n  a b c")
    }

    func testFillGivesWayFirstAndTruncates() {
        func row(_ columns: Int) -> String {
            TerminalTest(columns: columns, rows: 5) {
                Row(spacing: 1) {
                    Text("Migrate the database now", modifier: .fill(), maxLines: 1, softWrap: false)
                    Text("● running")
                    Text("12.4s", modifier: .fixed(6))
                }
            }.frame
        }
        XCTAssertEqual(row(48), "Migrate the database now        ● running 12.4s")
        XCTAssertEqual(row(30), "Migrate the…  ● running 12.4s")
    }

    func testBorderTakesOneCellAndClips() {
        let t = TerminalTest(columns: 12, rows: 6) {
            Box(Modifier.width(8).border()) { Text("abcdefghij", softWrap: false, overflow: .clip) }
        }
        XCTAssertEqual(t.frame, "┌──────┐\n│abcdef│\n└──────┘")
    }

    func testTextWrapsAtSpacesAndEndsInAnEllipsis() {
        XCTAssertEqual(wrapText("the quick brown fox", width: 10), ["the quick", "brown fox"])
        XCTAssertEqual(wrapText("the quick brown fox jumps", width: 10, maxLines: 2), ["the quick", "brown fox…"])
        XCTAssertEqual(wrapText("abcdefghijkl", width: 5), ["abcde", "fghij", "kl"])
        XCTAssertEqual(wrapText("one\n\ntwo", width: 10), ["one", "", "two"])
        XCTAssertEqual(wrapText("a long line", width: 6, softWrap: false), ["a lon…"])
    }

    func testCharacterWidths() {
        XCTAssertEqual(characterWidth("a"), 1)
        XCTAssertEqual(characterWidth("é"), 1)
        XCTAssertEqual(characterWidth("e\u{301}"), 1)          // e with a combining accent: one character, one cell
        XCTAssertEqual(characterWidth("\u{301}"), 0)
        XCTAssertEqual(characterWidth("日"), 2)
        XCTAssertEqual(characterWidth("한"), 2)
        XCTAssertEqual(characterWidth("🎬"), 2)
        XCTAssertEqual(characterWidth("👨‍👩‍👧"), 2)
        XCTAssertEqual(textWidth("日本語 ok"), 9)
    }

    func testWideCharactersLineUp() {
        let t = TerminalTest(columns: 20, rows: 6) {
            Column {
                Row { Text("日本語", modifier: .fixed(8)); Text("|") }
                Row { Text("abc", modifier: .fixed(8)); Text("|") }
                Row { Text("🎬 x", modifier: .fixed(8)); Text("|") }
            }
        }
        XCTAssertEqual(t.frame, "日本語  |\nabc     |\n🎬 x    |")
        // A wide character holds two cells; the second is its continuation.
        var canvas = Canvas(width: 10, height: 1)
        canvas.write("日本", 0, 0)
        XCTAssertEqual([canvas[0, 0].text, canvas[1, 0].text, canvas[2, 0].text, canvas[3, 0].text, canvas[4, 0].text], ["日", "", "本", "", " "])
    }

    func testWideCharacterIsNotCutInHalf() {
        XCTAssertEqual(wrapText("日本語日本語", width: 5, softWrap: false), ["日本…"])
        let t = TerminalTest(columns: 5, rows: 3) { Text("日本語", softWrap: false, overflow: .clip) }
        XCTAssertEqual(t.frame, "日本")
    }

    func testWeightsShareTheRow() {
        let t = TerminalTest(columns: 20, rows: 3) {
            Row { Text("ab", modifier: .weight(1)); Text("cd", modifier: .weight(1)); Text("|") }
        }
        XCTAssertEqual(t.frame, "ab       cd        |")
    }

    func testFullscreenFillsTheTerminal() {
        let t = TerminalTest(columns: 10, rows: 4, fullscreen: true) {
            Column(Modifier.fillMaxSize()) { Text("top"); Spacer(.weight(1)); Text("bottom") }
        }
        XCTAssertEqual(t.frame, "top\n\n\nbottom")
    }
}
