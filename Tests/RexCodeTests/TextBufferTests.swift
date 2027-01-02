import XCTest
@testable import RexCode

final class TextBufferTests: XCTestCase {
    private func at(_ line: Int, _ column: Int) -> TextPosition { TextPosition(line: line, column: column) }
    private func type(_ text: String, into buffer: inout TextBuffer) { for c in text { buffer.insert(String(c)) } }

    func testLineEndsAndIndentationAreKept() {
        XCTAssertEqual(TextBuffer("a\nb\n").lines, ["a", "b", ""])
        XCTAssertEqual(TextBuffer("").lines, [""])
        let windows = TextBuffer("a\r\nb\r\n")
        XCTAssertEqual(windows.lines, ["a", "b", ""])
        XCTAssertEqual(windows.text, "a\r\nb\r\n")
        XCTAssertEqual(TextBuffer("a\r\nb\n").text, "a\r\nb\n", "mixed ends stay as they were")
        XCTAssertEqual(TextBuffer("\tx").indentUnit, "\t")
        XCTAssertEqual(TextBuffer("  x").indentUnit, "    ")
    }

    func testTypingAndUndoByWords() {
        var b = TextBuffer()
        type("one two", into: &b)
        XCTAssertEqual(b.text, "one two")
        b.undo()
        XCTAssertEqual(b.text, "one ")
        b.undo()
        XCTAssertEqual(b.text, "")
        XCTAssertEqual(b.cursor, at(0, 0))
        b.redo()
        b.redo()
        XCTAssertEqual(b.text, "one two")
        XCTAssertEqual(b.cursor, at(0, 7))
        b.undo()
        type("3", into: &b)
        b.redo()
        XCTAssertEqual(b.text, "one 3", "typing forgets what could be redone")
    }

    func testEnterKeepsTheIndentationAndBackspaceJoins() {
        var b = TextBuffer("    foo")
        b.moveToLineEnd()
        b.newline()
        XCTAssertEqual(b.lines, ["    foo", "    "])
        XCTAssertEqual(b.cursor, at(1, 4))
        b.move(to: at(1, 0))
        b.backspace()
        XCTAssertEqual(b.lines, ["    foo    "])
        XCTAssertEqual(b.cursor, at(0, 7))
        b.undo()
        XCTAssertEqual(b.lines, ["    foo", "    "])
        b.move(to: at(0, 7))
        b.deleteForward()
        XCTAssertEqual(b.lines, ["    foo    "])
    }

    func testNothingToDelete() {
        var b = TextBuffer("a")
        b.backspace()
        b.moveToEnd()
        b.deleteForward()
        XCTAssertEqual(b.text, "a")
        XCTAssertFalse(b.isModified)
    }

    func testDeletingASelectionAcrossLines() {
        var b = TextBuffer("one\ntwo\nthree")
        b.move(to: at(0, 2))
        b.move(to: at(2, 3), selecting: true)
        XCTAssertEqual(b.selectedText, "e\ntwo\nthr")
        b.backspace()
        XCTAssertEqual(b.lines, ["onee"])
        XCTAssertEqual(b.cursor, at(0, 2))
        XCTAssertNil(b.selection)
        b.undo()
        XCTAssertEqual(b.lines, ["one", "two", "three"])
        XCTAssertEqual(b.selectedText, "e\ntwo\nthr", "undo brings the selection back")
        b.redo()
        XCTAssertEqual(b.lines, ["onee"])
        b.selectAll()
        b.insert("x\ny")
        XCTAssertEqual(b.lines, ["x", "y"])
        XCTAssertEqual(b.cursor, at(1, 1))
    }

    func testMovingAndSelecting() {
        var b = TextBuffer("abcd\nx\nabcd")
        b.move(to: at(0, 3))
        b.moveVertically(1)
        XCTAssertEqual(b.cursor, at(1, 1))
        b.moveVertically(1)
        XCTAssertEqual(b.cursor, at(2, 3), "the column comes back after a short line")
        b.moveVertically(5)
        XCTAssertEqual(b.cursor, at(2, 4))
        b.move(to: at(1, 0))
        b.moveLeft(selecting: true)
        XCTAssertEqual(b.selectedText, "\n")
        b.moveRight()
        XCTAssertEqual(b.cursor, at(1, 0), "without Shift it goes to that end of the selection")
        XCTAssertNil(b.selection)
    }

    func testModifiedSinceTheLastSave() {
        var b = TextBuffer("a")
        type("b", into: &b)
        XCTAssertTrue(b.isModified)
        b.markSaved()
        type("c", into: &b)
        b.undo()
        XCTAssertFalse(b.isModified, "what is typed after a save is a step of its own")
        b.undo()
        XCTAssertTrue(b.isModified)
        b.redo()
        XCTAssertFalse(b.isModified)
    }

    func testTheFirstChangedLine() {
        var b = TextBuffer("a\nb\nc")
        XCTAssertNil(b.takeChange())
        b.move(to: at(2, 0))
        b.insert("x")
        b.move(to: at(1, 0))
        b.insert("y")
        XCTAssertEqual(b.takeChange(), 1)
        XCTAssertNil(b.takeChange())
    }
}
