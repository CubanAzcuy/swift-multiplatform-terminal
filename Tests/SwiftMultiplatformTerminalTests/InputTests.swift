import XCTest
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformTerminal

@MainActor
final class InputTests: XCTestCase {
    /// A field whose text the test keeps, as a caller does.
    private func field(_ start: String = "", columns: Int = 20, submitted: @escaping (String) -> Void = { _ in },
                       preview: ((KeyEvent) -> Bool)? = nil) -> (TerminalTest, MutableState<String>) {
        let text = mutableStateOf(start)
        let t = TerminalTest(columns: columns, rows: 4) {
            TextField(text.value, onValueChange: { text.value = $0 }, placeholder: "type", onPreviewKey: preview, onSubmit: { submitted(text.value) })
        }
        return (t, text)
    }

    func testTypingAndTheCursor() {
        var sent: [String] = []
        let (t, text) = field { sent.append($0) }
        XCTAssertEqual(t.frameShowingInverse, "[ ]type")
        t.type("blade")
        XCTAssertEqual(text.value, "blade")
        XCTAssertEqual(t.frameShowingInverse, "blade[ ]")
        t.press(.left, .left)
        XCTAssertEqual(t.frameShowingInverse, "bla[d]e")
        t.type("X")
        XCTAssertEqual(t.frameShowingInverse, "blaX[d]e")
        t.press(.backspace)
        XCTAssertEqual(t.frameShowingInverse, "bla[d]e")
        t.press(.delete)
        XCTAssertEqual(t.frameShowingInverse, "bla[e]")
        t.press(.home)
        XCTAssertEqual(t.frameShowingInverse, "[b]lae")
        t.press(.backspace)       // nothing before the start
        XCTAssertEqual(text.value, "blae")
        t.press(.end, .delete)    // nothing after the end
        XCTAssertEqual(t.frameShowingInverse, "blae[ ]")
        t.press(.enter)
        XCTAssertEqual(sent, ["blae"])
        XCTAssertNil(t.exitCode, "Enter and letters stay in the field")
    }

    func testKeysThatComeTogetherAreAllTyped() {
        let (t, text) = field()
        // A paste: no frame between the keys.
        for key in "blade runner".map(Key.character) + [.left, .backspace] { t.host.send(key) }
        XCTAssertEqual(text.value, "blade runnr")
        XCTAssertEqual(t.frameShowingInverse, "blade runn[r]")
    }

    func testTextSetFromOutsideHasTheCursorAtItsEnd() {
        let (t, text) = field("abc")
        XCTAssertEqual(t.frameShowingInverse, "abc[ ]")
        t.press(.home)
        text.value = "Blade Runner"
        XCTAssertEqual(t.frameShowingInverse, "Blade Runner[ ]")
        text.value = ""
        XCTAssertEqual(t.frameShowingInverse, "[ ]type")
    }

    func testLongTextMovesSideways() {
        let (t, _) = field(columns: 8)
        t.type("abcdefghijkl")
        XCTAssertEqual(t.frameShowingInverse, "fghijkl[ ]")
        t.press(.home)
        XCTAssertEqual(t.frameShowingInverse, "[a]bcdefgh")
        for _ in 0..<9 { t.press(.right) }
        XCTAssertEqual(t.frameShowingInverse, "cdefghi[j]")
    }

    func testWideCharacters() {
        let (t, text) = field(columns: 10)
        t.type("日本語ab")
        XCTAssertEqual(t.frameShowingInverse, "日本語ab[ ]")
        t.press(.left, .left, .left)
        XCTAssertEqual(t.frameShowingInverse, "日本[語]ab")
        t.press(.backspace)
        XCTAssertEqual(text.value, "日語ab")
        XCTAssertEqual(t.frameShowingInverse, "日[語]ab")
        t.type("映画の名前")       // ten more cells than the field has: it moves sideways and never shows half a character
        XCTAssertEqual(text.value, "日映画の名前語ab")
        XCTAssertTrue(textWidth(t.frame) <= 10, t.frame)
        XCTAssertTrue(t.frameShowingInverse.contains("[語]"), t.frameShowingInverse)
    }

    func testPreviewTakesKeysAndShortcutsStillWork() {
        var arrows: [Key] = [], starred = 0
        let text = mutableStateOf("")
        let t = TerminalTest(columns: 40, rows: 4) {
            Column {
                TextField(text.value, onValueChange: { text.value = $0 }, onPreviewKey: { event in
                    guard [.up, .down, .home].contains(event.key) else { return false }
                    arrows.append(event.key); return true
                })
                Shortcut(.control("f"), "favourite") { starred += 1 }
                Shortcut("r", "retry") { XCTFail("a letter belongs to the field") }
                KeyHints()
            }
        }
        t.type("rr")
        t.press(.up, .down, .home, .end, .control("f"))
        XCTAssertEqual(text.value, "rr")
        XCTAssertEqual(arrows, [.up, .down, .home])
        XCTAssertEqual(starred, 1)
        XCTAssertEqual(t.frame, "rr\n^F favourite · r retry · esc quit")
    }

    func testListSelectionAndScrolling() {
        let names = (1...12).map { "movie \($0)" }
        let list = ListState()
        let t = TerminalTest(columns: 16, rows: 5, fullscreen: true) {
            SelectableList(names, id: \.self, state: list, modifier: Modifier.fillMaxSize().onKeyEvent { list.handle($0.key, count: names.count) }.focusable(highlight: false)) { name, isSelected in
                Text(name, style: isSelected ? .bold : [], maxLines: 1)
            }
        }
        XCTAssertEqual(t.frame, "❯ movie 1\n  movie 2\n  movie 3\n  movie 4\n  movie 5      ▼")
        t.press(.down, .down)
        XCTAssertEqual(list.selected, 2)
        XCTAssertEqual(t.frame, "  movie 1\n  movie 2\n❯ movie 3\n  movie 4\n  movie 5      ▼")
        t.press(.down, .down, .down)      // past the last row shown: the list follows
        XCTAssertEqual(t.frame, "  movie 2      ▲\n  movie 3\n  movie 4\n  movie 5\n❯ movie 6      ▼")
        t.press(.pageDown)
        XCTAssertEqual(t.frame, "  movie 7      ▲\n  movie 8\n  movie 9\n  movie 10\n❯ movie 11     ▼")
        t.press(.end)
        XCTAssertEqual(t.frame, "  movie 8      ▲\n  movie 9\n  movie 10\n  movie 11\n❯ movie 12")
        t.press(.up)
        XCTAssertEqual(t.frame, "  movie 8      ▲\n  movie 9\n  movie 10\n❯ movie 11\n  movie 12")
        t.press(.home)
        XCTAssertEqual(t.frame, "❯ movie 1\n  movie 2\n  movie 3\n  movie 4\n  movie 5      ▼")
        t.press(.up)
        XCTAssertEqual(list.selected, 0)
        // A taller terminal shows more rows at once.
        t.resize(columns: 16, rows: 8)
        XCTAssertEqual(t.frame.split(separator: "\n").count, 8)
        XCTAssertTrue(t.frame.hasSuffix("  movie 8      ▼"), t.frame)
    }

    func testOnlyVisibleRowsAreComposed() {
        var composed = 0
        let list = ListState()
        let t = TerminalTest(columns: 20, rows: 6, fullscreen: true) {
            SelectableList(Array(0..<10_000), id: \.self, state: list, modifier: .fillMaxSize()) { number, _ in
                composed += 1
                Text("row \(number)")
            }
        }
        _ = t.frame
        XCTAssertLessThanOrEqual(composed, 12, "one pass before the height is known, one after")
        list.selected = 9_999
        XCTAssertTrue(t.frame.hasSuffix("❯ row 9999"), t.frame)
    }

    func testAShortListAndAnEmptyOne() {
        let list = ListState()
        let items = mutableStateOf(["a", "b"])
        let t = TerminalTest(columns: 12, rows: 6, fullscreen: true) {
            SelectableList(items.value, id: \.self, state: list, modifier: .fillMaxSize()) { name, _ in Text(name) }
        }
        XCTAssertEqual(t.frame.trimmingCharacters(in: .newlines), "❯ a\n  b")
        list.selected = 1
        items.value = ["a"]             // the selected row is gone: the last one is selected
        XCTAssertEqual(t.frame.trimmingCharacters(in: .newlines), "❯ a")
        items.value = []
        XCTAssertEqual(t.frame.trimmingCharacters(in: .whitespacesAndNewlines), "")
    }

    func testPanelsSplitTheScreenAndFollowItsSize() {
        let t = TerminalTest(columns: 40, rows: 8, fullscreen: true) {
            Column(Modifier.fillMaxSize()) {
                Row(Modifier.weight(1).fillMaxWidth()) {
                    Panel("Results", modifier: Modifier.weight(1).fillMaxHeight()) { Text("left") }
                    Panel("Details of a movie", modifier: Modifier.weight(2).fillMaxHeight()) { Text("right") }
                }
                Panel("Search", modifier: Modifier.fillMaxWidth()) { Text("bar") }
            }
        }
        XCTAssertEqual(t.frame, """
            ╭─ Results ─╮╭─ Details of a movie ────╮
            │left       ││right                    │
            │           ││                         │
            │           ││                         │
            ╰───────────╯╰─────────────────────────╯
            ╭─ Search ─────────────────────────────╮
            │bar                                   │
            ╰──────────────────────────────────────╯
            """)
        // A smaller terminal: the same split, and a title that does not fit is cut.
        t.resize(columns: 24, rows: 6)
        XCTAssertEqual(t.frame, """
            ╭─ R… ─╮╭─ Details o… ─╮
            │left  ││right         │
            ╰──────╯╰──────────────╯
            ╭─ Search ─────────────╮
            │bar                   │
            ╰──────────────────────╯
            """)
    }
}

@MainActor
final class DialogTests: XCTestCase {
    func testAScreenWithOnlyBackWaitsForIt() async {
        let left = mutableStateOf(false)
        let t = TerminalTest(columns: 20, rows: 3) {
            Text(left.value ? "left" : "nothing to press but Escape")
            BackHandler(enabled: !left.value) { left.value = true }
        }
        await t.advance(500)
        XCTAssertNil(t.exitCode, "a Back to press is something to wait for")
        t.press(.escape)
        XCTAssertEqual(t.frame, "left")
    }

    func testMaskedFieldNeverShowsWhatIsTyped() {
        let text = mutableStateOf("")
        let t = TerminalTest(columns: 20, rows: 4) {
            TextField(text.value, onValueChange: { text.value = $0 }, mask: "•")
        }
        t.type("s3cret")
        XCTAssertEqual(text.value, "s3cret")
        XCTAssertEqual(t.frameShowingInverse, "••••••[ ]")
        t.press(.left, .backspace)
        XCTAssertEqual(text.value, "s3crt")
        XCTAssertEqual(t.frameShowingInverse, "••••[•]")
        XCTAssertFalse((t.frame + t.scrollback + t.plainOutput + t.events.joined()).contains("s3c"))
    }

    func testDialogLiesOverTheScreenAndTakesTheFocus() {
        let asking = mutableStateOf(false), below = mutableStateOf(""), pin = mutableStateOf("")
        let t = TerminalTest(columns: 30, rows: 7, fullscreen: true) {
            Box(Modifier.fillMaxSize()) {
                Column(Modifier.fillMaxSize()) {
                    for row in 0..<6 { key(row) { Text(String(repeating: "x", count: 30)) } }
                    TextField(below.value, onValueChange: { below.value = $0 })
                }
                if asking.value {
                    Dialog("PIN", modifier: Modifier.width(12)) {
                        TextField(pin.value, onValueChange: { pin.value = $0 }, modifier: Modifier.focusedWhenShown().fillMaxWidth(), mask: "*")
                    }
                    BackHandler { asking.value = false }
                }
            }
        }
        t.type("a")
        XCTAssertEqual(below.value, "a")
        asking.value = true
        XCTAssertTrue(t.frame.contains("PIN"))      // the focus moves with the frame that shows the dialog
        t.type("12")
        XCTAssertEqual(pin.value, "12")
        XCTAssertEqual(below.value, "a", "typing goes to the dialog")
        XCTAssertEqual(t.frame, """
            xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
            xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
            xxxxxxxxx╔═ PIN ════╗xxxxxxxxx
            xxxxxxxxx║ **       ║xxxxxxxxx
            xxxxxxxxx╚══════════╝xxxxxxxxx
            xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
            a
            """)
        t.press(.escape)          // Back closes the dialog; the program goes on and the focus returns
        XCTAssertNil(t.exitCode)
        XCTAssertFalse(t.frame.contains("PIN"))
        t.type("b")
        XCTAssertEqual(below.value, "ab")
        t.press(.escape)          // no Back handler left: Escape ends the program
        XCTAssertEqual(t.exitCode, 0)
    }

    func testLongTextScrolls() {
        let scroll = ScrollState()
        let t = TerminalTest(columns: 12, rows: 4, fullscreen: true) {
            Column(Modifier.fillMaxSize().verticalScroll(scroll).onKeyEvent { scroll.handle($0.key, arrows: true) }.focusable(highlight: false)) {
                for row in 1...9 { key(row) { Text("line \(row)") } }
            }
        }
        XCTAssertEqual(t.frame, "line 1\nline 2\nline 3\nline 4     ▼")
        XCTAssertTrue(scroll.canScroll)
        t.press(.down)
        XCTAssertEqual(t.frame, "line 2     ▲\nline 3\nline 4\nline 5     ▼")
        t.press(.pageDown)
        XCTAssertEqual(t.frame, "line 5     ▲\nline 6\nline 7\nline 8     ▼")
        t.press(.pageDown, .pageDown)
        XCTAssertEqual(t.frame, "line 6     ▲\nline 7\nline 8\nline 9")
        t.press(.home)
        XCTAssertEqual(t.frame, "line 1\nline 2\nline 3\nline 4     ▼")
        t.resize(columns: 12, rows: 10)
        XCTAssertFalse(t.frame.contains("▼"))
        XCTAssertFalse(scroll.canScroll)
    }

    func testShiftedKeysFromEscapeCodes() {
        var p = KeyParser()
        XCTAssertEqual(p.take(Array("\u{1B}[1;2A\u{1B}[1;2B\u{1B}[1;2C\u{1B}[1;6D\u{1B}[1;2H\u{1B}[1;2F\u{1B}[5;2~\u{1B}[6;2~\u{1B}[3;2~".utf8)),
                       [.shift(.up), .shift(.down), .shift(.right), .shift(.left), .shift(.home), .shift(.end), .shift(.pageUp), .shift(.pageDown), .shift(.delete)])
        XCTAssertEqual(p.take(Array("\u{1B}[1;5A".utf8)), [.up], "Ctrl alone is not Shift")
        XCTAssertEqual(Key.shift(.up).hint, "shift-↑")
    }

    func testShiftWithAKeyNobodyTakesIsTheKeyAlone() {
        var got: [Key] = []
        let t = TerminalTest(columns: 10, rows: 3) {
            Box(Modifier.focusable(highlight: false).onKeyEvent { event in
                guard event.key == .up || event.key == .shift(.down) else { return false }
                got.append(event.key); return true
            }) { Text("x") }
        }
        t.press(.shift(.up), .shift(.down))
        XCTAssertEqual(got, [.up, .shift(.down)])
    }

    func testControlCGoesToTheAppThatAsksForIt() {
        var took = true, got = 0
        let t = TerminalTest(columns: 10, rows: 3) {
            Box(Modifier.focusable(highlight: false).onKeyEvent { event in
                guard event.key == .control("c"), took else { return false }
                got += 1; return true
            }) { Text("x") }
        }
        t.terminal.handlesControlC = true
        t.press(.control("c"))
        XCTAssertEqual(got, 1)
        XCTAssertNil(t.exitCode)
        took = false
        t.press(.control("c"))
        XCTAssertEqual(t.exitCode, 130, "nobody took it: it ends the program")
    }
}
