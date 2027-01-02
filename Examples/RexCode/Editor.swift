// What the keys do, and what of the text is on screen. No drawing here.
import SwiftMultiplatformTerminal

final class Editor {
    var buffer: TextBuffer
    private var document: Document
    let name: String
    let colored: Bool
    private var highlighter = Highlighter()

    /// The first line and the first cell on screen.
    private(set) var top = 0, left = 0
    /// How many lines of text fit, known once drawn.
    private var page = 1

    /// A line for the status bar, gone with the next key.
    private(set) var message = ""
    /// Ctrl-Q with unsaved changes: waiting for the answer.
    private(set) var asking = false
    /// The last save found the file changed by somebody else: the next one overwrites it.
    private var overwrite = false
    private(set) var wantsQuit = false

    init(path: String) throws {
        let (document, text) = try Document.open(path)
        self.document = document
        buffer = TextBuffer(text)
        name = String(path.split { $0 == "/" || $0 == "\\" }.last ?? Substring(path))
        colored = name.hasSuffix(".swift")
    }

    func tokens(line: Int) -> [Token] {
        if let changed = buffer.takeChange() { highlighter.invalidate(from: changed) }
        return colored ? highlighter.tokens(buffer.lines, line: line) : []
    }

    // MARK: Keys

    /// Every key is the editor's: one that means nothing here does nothing, and none of them ends the program by itself.
    func handle(_ key: Key) {
        message = ""
        if asking { return answer(key) }
        if key != .control("s") { overwrite = false }
        var selecting = false, plain = key
        if case let .shift(inner) = key { selecting = true; plain = inner }
        switch plain {
        case let .character(c): buffer.insert(String(c))
        case .enter: buffer.newline()
        case .tab: buffer.insertIndent()
        case .backspace: buffer.backspace()
        case .delete: buffer.deleteForward()
        case .left: buffer.moveLeft(selecting: selecting)
        case .right: buffer.moveRight(selecting: selecting)
        case .up: buffer.moveVertically(-1, selecting: selecting)
        case .down: buffer.moveVertically(1, selecting: selecting)
        case .pageUp: turnPage(-page, selecting)
        case .pageDown: turnPage(page, selecting)
        case .home: buffer.moveToLineStart(selecting: selecting)
        case .end: buffer.moveToLineEnd(selecting: selecting)
        case .control("t"): buffer.moveToStart()
        case .control("b"): buffer.moveToEnd()
        case .control("a"): buffer.selectAll()
        case .control("z"): buffer.undo()
        case .control("y"): buffer.redo()
        case .control("s"): save()
        case .control("q"), .control("c"):
            if buffer.isModified { asking = true } else { wantsQuit = true }
        case .escape: buffer.move(to: buffer.cursor)      // lets go of the selection
        case .backTab, .control, .shift: break
        }
    }

    private func answer(_ key: Key) {
        switch key {
        case .character("y"), .character("Y"):
            asking = false
            if save() { wantsQuit = true }
        case .character("n"), .character("N"): wantsQuit = true
        case .escape: asking = false
        default: break
        }
    }

    @discardableResult private func save() -> Bool {
        do {
            try document.save(buffer.text, force: overwrite)
            buffer.markSaved()
            overwrite = false
            message = "saved"
            return true
        } catch let error as DocumentError {
            overwrite = error.changedOnDisk
            message = error.changedOnDisk ? "changed on disk: ^S again to overwrite" : "not saved: " + error.message
        } catch {
            message = "not saved: \(error)"
        }
        return false
    }

    private func turnPage(_ rows: Int, _ selecting: Bool) {
        top = min(max(0, top + rows), max(0, buffer.lines.count - 1))
        buffer.moveVertically(rows, selecting: selecting)
    }

    // MARK: Scrolling

    /// Moves the window of `width` cells and `height` lines as little as it takes to show the cursor.
    func scroll(width: Int, height: Int) {
        page = max(1, height)
        let line = buffer.cursor.line
        if line < top { top = line }
        if line >= top + page { top = line - page + 1 }
        top = min(top, buffer.lines.count - 1)
        var cell = 0, wide = 1
        for (i, character) in buffer.lines[line].enumerated() {
            let (_, cells) = glyph(character, at: cell)
            if i == buffer.cursor.column { wide = cells; break }
            cell += cells
        }
        if cell < left { left = cell }
        if cell + wide > left + width { left = max(0, cell + wide - width) }
    }
}

/// What is drawn for a character that begins in cell `cell` of its line, and how many cells it takes. A tab reaches the next
/// fourth cell; a control character is a dot, so that a file can never send the terminal a command.
func glyph(_ character: Character, at cell: Int) -> (String, Int) {
    if character == "\t" { let n = 4 - cell % 4; return (String(repeating: " ", count: n), n) }
    let width = characterWidth(character)
    return width == 0 ? ("·", 1) : (String(character), width)
}
