import XCTest
import Foundation
import SwiftMultiplatformTerminal
@testable import RexCode

@MainActor
final class EditorTests: XCTestCase {
    // setUp and tearDown are not on the main actor in Linux XCTest.
    nonisolated(unsafe) private var folder = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rexcode-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ text: String, _ name: String = "t.swift") throws -> String {
        let path = folder.appendingPathComponent(name).path
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }
    private func read(_ path: String) throws -> String { String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self) }
    private func screen(_ editor: Editor, columns: Int = 40, rows: Int = 6) -> TerminalTest {
        TerminalTest(columns: columns, rows: rows, fullscreen: true) { RexCodeView(editor) }
    }

    func testDrawsNumbersTextCursorAndSelection() throws {
        let t = screen(try Editor(path: file("let a = 1\n// hi\n")))
        XCTAssertEqual(t.frame, "1 let a = 1\n2 // hi\n3\n\n\nt.swift  1:1  ^S save  ^Q quit")
        XCTAssertTrue(t.frameShowingInverse.hasPrefix("1 [l]et a = 1\n"), t.frameShowingInverse)
        t.press(.shift(.right), .shift(.right), .shift(.right))
        XCTAssertTrue(t.frameShowingInverse.hasPrefix("1 [l][e][t][ ]a = 1\n"), t.frameShowingInverse)
    }

    func testOnlyTheLinesOnScreenFollowTheCursor() throws {
        let text = (1...100_000).map { "line \($0)" }.joined(separator: "\n")
        let t = screen(try Editor(path: file(text, "big.txt")), rows: 4)
        XCTAssertEqual(t.frame, "     1 line 1\n     2 line 2\n     3 line 3\nbig.txt  1:1  ^S save  ^Q quit")
        t.press(.control("b"))
        XCTAssertEqual(t.frame, " 99998 line 99998\n 99999 line 99999\n100000 line 100000\nbig.txt  100000:12  ^S save  ^Q quit")
        t.press(.pageUp)
        XCTAssertTrue(t.frame.hasPrefix(" 99995 line 99995\n"), t.frame)
        t.press(.control("t"))
        XCTAssertTrue(t.frame.hasPrefix("     1 line 1\n"), t.frame)
    }

    func testLongLinesTabsAndControlCharacters() throws {
        let t = screen(try Editor(path: file("\ta\u{1B}b\nabcdefghij", "x.txt")), columns: 8, rows: 3)
        XCTAssertTrue(t.frame.hasPrefix("1     a·\n2 abcdef\n"), t.frame)
        t.press(.down, .end)
        XCTAssertTrue(t.frame.hasPrefix("1 ·b\n2 fghij\n"), t.frame)
    }

    func testSaveAndQuit() throws {
        let path = try file("a\r\nb")
        let t = screen(try Editor(path: path))
        t.type("x")
        XCTAssertTrue(t.terminal.handlesControlC)
        t.press(.control("s"))
        XCTAssertEqual(try read(path), "xa\r\nb")
        XCTAssertFalse(t.terminal.handlesControlC)
        XCTAssertTrue(t.frame.hasSuffix("t.swift  1:2  saved"), t.frame)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["t.swift"], "no temporary file is left")
        t.press(.control("q"))
        XCTAssertEqual(t.exitCode, 0)
    }

    func testQuitAsksWhenSomethingIsUnsaved() throws {
        let path = try file("a")
        let t = screen(try Editor(path: path), columns: 60)
        t.type("x")
        t.press(.control("q"))
        XCTAssertTrue(t.frame.hasSuffix("Unsaved changes. Save? y save · n discard · esc cancel"), t.frame)
        t.press(.escape)
        XCTAssertNil(t.exitCode)
        t.press(.control("c"))
        XCTAssertNil(t.exitCode, "Ctrl-C asks too")
        t.press(.character("n"))
        XCTAssertEqual(t.exitCode, 0)
        XCTAssertEqual(try read(path), "a")
    }

    func testAFileChangedByAnotherIsNotOverwrittenAtOnce() throws {
        let path = try file("a")
        let editor = try Editor(path: path)
        editor.handle(.character("x"))
        _ = try file("theirs")
        editor.handle(.control("s"))
        XCTAssertEqual(try read(path), "theirs")
        XCTAssertTrue(editor.buffer.isModified)
        editor.handle(.control("s"))
        XCTAssertEqual(try read(path), "xa")
        XCTAssertFalse(editor.buffer.isModified)
    }

    func testANewFileAndAByteOrderMark() throws {
        let path = folder.appendingPathComponent("new.swift").path
        let editor = try Editor(path: path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        editor.handle(.character("a"))
        editor.handle(.control("s"))
        XCTAssertEqual(try read(path), "a")

        let marked = try file("\u{FEFF}b", "marked.txt")
        var (document, text) = try Document.open(marked)
        XCTAssertEqual(text, "b")
        try document.save("c")
        XCTAssertEqual([UInt8](try Data(contentsOf: URL(fileURLWithPath: marked))), [0xEF, 0xBB, 0xBF, 0x63])
    }

    func testWhatIsNotTextIsNotOpened() throws {
        let path = folder.appendingPathComponent("bin").path
        try Data([0x61, 0xFF, 0x00]).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try Editor(path: path))
        XCTAssertThrowsError(try Editor(path: folder.path))
    }

    #if !os(Windows)
    func testSavingKeepsPermissionsAndLinks() throws {
        let path = try file("a", "run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let link = folder.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        let editor = try Editor(path: link)
        editor.handle(.character("x"))
        editor.handle(.control("s"))
        XCTAssertEqual(try read(path), "xa")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), path)
    }
    #endif
}
