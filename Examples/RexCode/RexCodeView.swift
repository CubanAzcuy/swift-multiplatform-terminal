// The screen: line numbers and text, and a status line at the bottom. Only the lines on screen are looked at.
import SwiftMultiplatformRuntime
import SwiftMultiplatformTerminal

private let selectionStyle: TextStyle = .inverse

private func color(_ kind: TokenKind) -> Color {
    switch kind {
    case .keyword: .magenta
    case .string: .green
    case .comment: .gray
    case .number: .yellow
    case .type: .cyan
    }
}

@Composable
func RexCodeView(_ editor: Editor) {
    let terminal = LocalTerminal.current
    // Counts the keys: the editor is not snapshot state, so this is what asks for a new frame.
    let revision = remember { mutableStateOf(0) }
    _ = revision.value
    Draw(Modifier.fillMaxSize().focusable(highlight: false).onKeyEvent { event in
        editor.handle(event.key)
        terminal.handlesControlC = editor.buffer.isModified
        if editor.wantsQuit { terminal.exit(0) }
        revision.value += 1
        return true
    }, size: { columns, rows in (columns, rows) }) { scope in
        drawText(editor, &scope)
        drawStatus(editor, &scope)
    }
}

private func drawText(_ editor: Editor, _ scope: inout DrawScope) {
    let lines = editor.buffer.lines
    let height = max(0, scope.height - 1)
    let digits = String(lines.count).count
    let gutter = digits + 1
    let width = max(1, scope.width - gutter)
    editor.scroll(width: width, height: height)
    for row in 0..<height where editor.top + row < lines.count {
        let line = editor.top + row
        let number = String(line + 1)
        scope.write(String(repeating: " ", count: digits - number.count) + number, row: row,
                    style: line == editor.buffer.cursor.line ? .bold : .dim)
        drawLine(editor, &scope, line: line, row: row, gutter: gutter, width: width)
    }
}

private func drawLine(_ editor: Editor, _ scope: inout DrawScope, line: Int, row: Int, gutter: Int, width: Int) {
    let cursor = editor.buffer.cursor, selection = editor.buffer.selection
    // With a selection the cursor is underlined too, to tell it from the selected cells.
    let cursorStyle: TextStyle = selection == nil ? .inverse : [.inverse, .underline]
    let tokens = editor.tokens(line: line)
    var token = 0, cell = 0, column = 0

    for character in editor.buffer.lines[line] {
        if cell >= editor.left + width { return }
        let (text, cells) = glyph(character, at: cell)
        while token < tokens.count, tokens[token].range.upperBound <= column { token += 1 }
        let kind = token < tokens.count && tokens[token].range.contains(column) ? tokens[token].kind : nil
        let here = TextPosition(line: line, column: column)
        let selected = selection.map { here >= $0.start && here < $0.end } ?? false
        let style: TextStyle = here == cursor ? cursorStyle : selected ? selectionStyle : []
        let x = cell - editor.left
        if x >= 0, x + cells <= width {
            scope.write(text, column: gutter + x, row: row, color: kind.map(color), style: style)
        } else if x + cells > 0, x < width {
            // Cut by an edge: blanks in place of the half that shows.
            scope.write(String(repeating: " ", count: min(x + cells, width) - max(x, 0)), column: gutter + max(x, 0), row: row, style: style)
        }
        cell += cells
        column += 1
    }

    // The cell after the last character: the cursor, or a selected line end.
    let end = TextPosition(line: line, column: column)
    let selected = selection.map { end >= $0.start && end < $0.end } ?? false
    let x = cell - editor.left
    if (end == cursor || selected), x >= 0, x < width {
        scope.write(" ", column: gutter + x, row: row, style: end == cursor ? cursorStyle : selectionStyle)
    }
}

private func drawStatus(_ editor: Editor, _ scope: inout DrawScope) {
    guard scope.height > 0 else { return }
    let row = scope.height - 1
    if editor.asking {
        scope.write("Unsaved changes. Save? y save · n discard · esc cancel", row: row, color: .yellow, style: .bold)
        return
    }
    var name = "", cells = 0
    for character in editor.name {
        let (text, wide) = glyph(character, at: cells)
        name += text; cells += wide
    }
    let cursor = editor.buffer.cursor
    var status = name + (editor.buffer.isModified ? " ●" : "") + "  \(cursor.line + 1):\(cursor.column + 1)"
    status += "  " + (editor.message.isEmpty ? "^S save  ^Q quit" : editor.message)
    scope.write(status, row: row, style: .dim)
}
