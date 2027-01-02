// The text being edited: its lines, the cursor, a selection, and what undo needs. No UI, and nothing from the system.

struct TextPosition: Hashable, Comparable {
    var line = 0
    /// In characters.
    var column = 0
    static func < (a: TextPosition, b: TextPosition) -> Bool { (a.line, a.column) < (b.line, b.column) }
}

struct TextBuffer {
    /// Never empty. A file that ends in a newline has an empty last line.
    private(set) var lines: [String]
    private(set) var cursor = TextPosition()
    /// Where the selection was started; it reaches from here to the cursor.
    private(set) var anchor: TextPosition?
    let lineEnding: String
    /// What the Tab key inserts: a tab when the file indents with tabs, else four spaces.
    let indentUnit: String

    /// The column that Up and Down try to get back to.
    private var goalColumn: Int?

    private enum Kind { case typing, deleting, other }
    /// One step of undo: the lines that were there and the lines that took their place.
    private struct Step {
        var id: Int, kind: Kind, firstLine: Int
        var before: [String], after: [String]
        var cursorBefore: TextPosition, anchorBefore: TextPosition?, cursorAfter: TextPosition
    }
    private var undoSteps: [Step] = [], redoSteps: [Step] = []
    private var nextID = 1, savedID = 0
    /// True while the next keystroke may join the last step.
    private var stepOpen = false
    private var changedFrom: Int?

    init(_ text: String = "") {
        let parts = text.utf8.split(separator: 10, omittingEmptySubsequences: false)
        // Windows line ends only when every line has one: a mixed file keeps its bytes.
        let windows = parts.count > 1 && parts.dropLast().allSatisfy { $0.last == 13 }
        var lines: [String] = []
        lines.reserveCapacity(parts.count)
        for (i, part) in parts.enumerated() {
            lines.append(String(decoding: windows && i < parts.count - 1 ? part.dropLast() : part, as: UTF8.self))
        }
        self.lines = lines
        lineEnding = windows ? "\r\n" : "\n"
        indentUnit = lines.contains { $0.hasPrefix("\t") } ? "\t" : "    "
    }

    var text: String { lines.joined(separator: lineEnding) }
    var isModified: Bool { (undoSteps.last?.id ?? 0) != savedID }
    mutating func markSaved() { savedID = undoSteps.last?.id ?? 0; stepOpen = false }

    /// The first line changed since the last time this was asked, for what is cached by line.
    mutating func takeChange() -> Int? { defer { changedFrom = nil }; return changedFrom }

    // MARK: The cursor and the selection

    /// The selected range, in order. nil when nothing is selected.
    var selection: (start: TextPosition, end: TextPosition)? {
        guard let anchor, anchor != cursor else { return nil }
        return (min(anchor, cursor), max(anchor, cursor))
    }

    var selectedText: String {
        guard let range = selection else { return "" }
        let start = range.start, end = range.end
        if start.line == end.line { return String(lines[start.line].prefix(end.column).dropFirst(start.column)) }
        var parts = [String(lines[start.line].dropFirst(start.column))]
        parts += lines[(start.line + 1)..<end.line]
        parts.append(String(lines[end.line].prefix(end.column)))
        return parts.joined(separator: "\n")
    }

    private func clamped(_ p: TextPosition) -> TextPosition {
        let line = min(max(p.line, 0), lines.count - 1)
        return TextPosition(line: line, column: min(max(p.column, 0), lines[line].count))
    }
    private var documentEnd: TextPosition { TextPosition(line: lines.count - 1, column: lines[lines.count - 1].count) }

    mutating func move(to position: TextPosition, selecting: Bool = false) {
        anchor = selecting ? anchor ?? cursor : nil
        cursor = clamped(position)
        goalColumn = nil
        stepOpen = false
    }
    mutating func moveLeft(selecting: Bool = false) {
        if !selecting, let selection { return move(to: selection.start) }
        var p = cursor
        if p.column > 0 { p.column -= 1 }
        else if p.line > 0 { p = TextPosition(line: p.line - 1, column: lines[p.line - 1].count) }
        move(to: p, selecting: selecting)
    }
    mutating func moveRight(selecting: Bool = false) {
        if !selecting, let selection { return move(to: selection.end) }
        var p = cursor
        if p.column < lines[p.line].count { p.column += 1 }
        else if p.line < lines.count - 1 { p = TextPosition(line: p.line + 1, column: 0) }
        move(to: p, selecting: selecting)
    }
    /// Up when `rows` is negative. Past the first line it goes to the start, past the last to the end.
    mutating func moveVertically(_ rows: Int, selecting: Bool = false) {
        let goal = goalColumn ?? cursor.column
        let line = cursor.line + rows
        let target = line < 0 && cursor.line == 0 ? TextPosition()
            : line >= lines.count && cursor.line == lines.count - 1 ? documentEnd
            : TextPosition(line: min(max(line, 0), lines.count - 1), column: goal)
        move(to: target, selecting: selecting)
        goalColumn = goal
    }
    mutating func moveToLineStart(selecting: Bool = false) { move(to: TextPosition(line: cursor.line, column: 0), selecting: selecting) }
    mutating func moveToLineEnd(selecting: Bool = false) { move(to: TextPosition(line: cursor.line, column: lines[cursor.line].count), selecting: selecting) }
    mutating func moveToStart(selecting: Bool = false) { move(to: TextPosition(), selecting: selecting) }
    mutating func moveToEnd(selecting: Bool = false) { move(to: documentEnd, selecting: selecting) }
    mutating func selectAll() {
        move(to: TextPosition())
        move(to: documentEnd, selecting: true)
    }

    // MARK: Editing

    /// Puts `text` where the selection is, or at the cursor. Its lines are split at "\n".
    mutating func insert(_ text: String) {
        let range = selection ?? (cursor, cursor)
        // One character typed on its own joins the word before it in one step of undo.
        var kind = text.count == 1 && text != "\n" && selection == nil ? Kind.typing : .other
        // A new word after a space starts a new step.
        if kind == .typing, text != " ", lines[cursor.line].prefix(cursor.column).last == " " { stepOpen = false }
        if text.isEmpty { kind = .other }
        replace(range.0, range.1, with: text, kind: kind)
    }

    /// A new line with the indentation of the one the cursor leaves.
    mutating func newline() {
        let start = selection?.start ?? cursor
        let indent = lines[start.line].prefix(start.column).prefix { $0 == " " || $0 == "\t" }
        insert("\n" + String(indent))
    }

    mutating func insertIndent() { insert(indentUnit) }

    mutating func backspace() {
        if let range = selection { return replace(range.start, range.end, with: "", kind: .other) }
        var start = cursor
        if start.column > 0 { start.column -= 1 }
        else if start.line > 0 { start = TextPosition(line: start.line - 1, column: lines[start.line - 1].count) }
        else { return }
        replace(start, cursor, with: "", kind: start.line == cursor.line ? .deleting : .other)
    }

    mutating func deleteForward() {
        if let range = selection { return replace(range.start, range.end, with: "", kind: .other) }
        var end = cursor
        if end.column < lines[end.line].count { end.column += 1 }
        else if end.line < lines.count - 1 { end = TextPosition(line: end.line + 1, column: 0) }
        else { return }
        replace(cursor, end, with: "", kind: end.line == cursor.line ? .deleting : .other)
    }

    private mutating func replace(_ start: TextPosition, _ end: TextPosition, with text: String, kind: Kind) {
        if start == end && text.isEmpty { return }
        var pieces = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if pieces.isEmpty { pieces = [""] }
        pieces[0] = String(lines[start.line].prefix(start.column)) + pieces[0]
        // Counted before the rest of the line is put back: a mark that combines can make two characters one.
        let column = pieces[pieces.count - 1].count
        pieces[pieces.count - 1] += String(lines[end.line].dropFirst(end.column))
        let before = Array(lines[start.line...end.line])
        let cursorBefore = cursor, anchorBefore = anchor
        lines.replaceSubrange(start.line...end.line, with: pieces)
        let line = start.line + pieces.count - 1
        cursor = TextPosition(line: line, column: min(column, lines[line].count))
        anchor = nil
        goalColumn = nil
        changed(start.line)
        redoSteps = []

        if stepOpen, kind != .other, var last = undoSteps.last, last.kind == kind, last.id != savedID, last.cursorAfter == cursorBefore,
           last.firstLine == start.line, last.after.count == 1, before.count == 1, pieces.count == 1 {
            last.id = nextID
            last.after = pieces
            last.cursorAfter = cursor
            undoSteps[undoSteps.count - 1] = last
        } else {
            undoSteps.append(Step(id: nextID, kind: kind, firstLine: start.line, before: before, after: pieces,
                                  cursorBefore: cursorBefore, anchorBefore: anchorBefore, cursorAfter: cursor))
        }
        nextID += 1
        stepOpen = true
    }

    private mutating func changed(_ line: Int) { changedFrom = min(changedFrom ?? line, line) }

    // MARK: Undo

    mutating func undo() {
        guard let step = undoSteps.popLast() else { return }
        lines.replaceSubrange(step.firstLine..<(step.firstLine + step.after.count), with: step.before)
        cursor = step.cursorBefore
        anchor = step.anchorBefore
        goalColumn = nil
        stepOpen = false
        changed(step.firstLine)
        redoSteps.append(step)
    }

    mutating func redo() {
        guard let step = redoSteps.popLast() else { return }
        lines.replaceSubrange(step.firstLine..<(step.firstLine + step.before.count), with: step.after)
        cursor = step.cursorAfter
        anchor = nil
        goalColumn = nil
        stepOpen = false
        changed(step.firstLine)
        undoSteps.append(step)
    }
}
