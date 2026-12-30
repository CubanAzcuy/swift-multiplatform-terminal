// Cells into escape codes: as many colours as the terminal has, only the rows that changed, and permanent lines above the live area.

enum ColorDepth: Equatable {
    case none, ansi16, ansi256, trueColor

    /// NO_COLOR wins; then COLORTERM and TERM say how many colours there are.
    static func detect(_ environment: (String) -> String?) -> ColorDepth {
        if let no = environment("NO_COLOR"), !no.isEmpty { return .none }
        let term = environment("TERM") ?? "", colorTerm = environment("COLORTERM") ?? ""
        if term == "dumb" { return .none }
        if colorTerm.contains("truecolor") || colorTerm.contains("24bit") || term.contains("truecolor") || term.contains("direct") { return .trueColor }
        if environment("WT_SESSION") != nil { return .trueColor }       // Windows Terminal
        if term.contains("256") { return .ansi256 }
        return .ansi16
    }

    /// The parameters of the escape code that sets `color`, for the text or behind it.
    func code(_ color: Color, background: Bool) -> String? {
        let r = Int(color.red), g = Int(color.green), b = Int(color.blue)
        switch self {
        case .none: return nil
        case .trueColor: return "\(background ? 48 : 38);2;\(r);\(g);\(b)"
        case .ansi256:
            // Greys have a ramp of their own; the rest is a cube of six steps a side.
            if abs(r - g) < 10 && abs(g - b) < 10 && r > 8 && r < 238 { return "\(background ? 48 : 38);5;\(232 + (r - 8) * 24 / 230)" }
            func step(_ v: Int) -> Int { v < 48 ? 0 : v < 115 ? 1 : (v - 35) / 40 }
            return "\(background ? 48 : 38);5;\(16 + 36 * step(r) + 6 * step(g) + step(b))"
        case .ansi16:
            let table: [(Int, Int, Int)] = [(0, 0, 0), (205, 49, 49), (13, 188, 121), (229, 229, 16), (36, 114, 200), (188, 63, 188), (17, 168, 205), (229, 229, 229),
                                            (102, 102, 102), (241, 76, 76), (35, 209, 139), (245, 245, 67), (59, 142, 234), (214, 112, 214), (41, 184, 219), (255, 255, 255)]
            var best = 0, least = Int.max
            for (i, c) in table.enumerated() {
                let d = (c.0 - r) * (c.0 - r) + (c.1 - g) * (c.1 - g) + (c.2 - b) * (c.2 - b)
                if d < least { least = d; best = i }
            }
            return String((best < 8 ? 30 + best : 82 + best) + (background ? 10 : 0))
        }
    }
}

let escape = "\u{1B}"

/// One row with its colours. Only what differs from the cell before is said, and blank cells at the end are left out.
func serialize(_ canvas: Canvas, row: Int, depth: ColorDepth) -> String {
    var last = canvas.width
    while last > 0, canvas[last - 1, row] == Cell() { last -= 1 }
    var out = "", before = Cell()
    for column in 0..<last {
        let cell = canvas[column, row]
        if cell.text.isEmpty { continue }
        if cell.foreground != before.foreground || cell.background != before.background || cell.style != before.style {
            var codes = ["0"]
            if cell.style.contains(.bold) { codes.append("1") }
            if cell.style.contains(.dim) { codes.append("2") }
            if cell.style.contains(.italic) { codes.append("3") }
            if cell.style.contains(.underline) { codes.append("4") }
            if cell.style.contains(.inverse) { codes.append("7") }
            if let c = cell.foreground.flatMap({ depth.code($0, background: false) }) { codes.append(c) }
            if let c = cell.background.flatMap({ depth.code($0, background: true) }) { codes.append(c) }
            out += "\(escape)[" + codes.joined(separator: ";") + "m"
            before = cell
        }
        out += cell.text
    }
    if before.foreground != nil || before.background != nil || before.style != [] { out += "\(escape)[0m" }
    return out
}

/// Draws frames under the prompt: the cursor goes back up to the top of the live area and the rows that changed are written again.
/// Permanent lines are written where the live area began, and the live area after them.
final class Renderer {
    let depth: ColorDepth, fullscreen: Bool
    private let write: (String) -> Void
    private var shown: [String] = [], cursorRow = 0, hasFrame = false, columns = 0

    init(depth: ColorDepth, fullscreen: Bool, write: @escaping (String) -> Void) { self.depth = depth; self.fullscreen = fullscreen; self.write = write }

    private func move(to row: Int) -> String {
        defer { cursorRow = row }
        return row < cursorRow ? "\(escape)[\(cursorRow - row)A" : row > cursorRow ? "\(escape)[\(row - cursorRow)B" : ""
    }

    func render(_ canvas: Canvas, log: [Canvas] = [], repaint: Bool = false) {
        let rows = (0..<canvas.height).map { serialize(canvas, row: $0, depth: depth) }
        var out = ""
        if repaint || !log.isEmpty || rows.count != shown.count || !hasFrame || canvas.width != columns {
            if hasFrame { out += "\r" + move(to: 0) + "\(escape)[J" }
            if !fullscreen { for entry in log { for row in 0..<entry.height { out += serialize(entry, row: row, depth: depth) + "\r\n" } } }
            out += rows.joined(separator: "\r\n")
            cursorRow = max(0, rows.count - 1)
        } else {
            for (i, row) in rows.enumerated() where row != shown[i] {
                // A row that reaches the last column leaves nothing to erase, and erasing there would take its last character.
                out += move(to: i) + "\r" + row + (textWidth(canvas.text(row: i)) < canvas.width ? "\(escape)[K" : "")
            }
            if out.isEmpty { return }
        }
        shown = rows; hasFrame = true; columns = canvas.width
        write("\(escape)[?2026h" + out + "\(escape)[?2026l")
    }

    private(set) var isLent = false
    /// The screen goes to another program: nothing half-said is left open, and what is shown is no longer known.
    func lend() {
        guard !isLent else { return }
        isLent = true
        write("\(escape)[?2026l\(escape)[0m")
    }
    /// The screen is ours again: set up as at the start (the other program may have left the alternate screen and shown the cursor),
    /// emptied, and the next frame is drawn whole.
    func takeBack() {
        guard isLent else { return }
        isLent = false
        write(SessionCodes.enter(fullscreen: fullscreen) + "\(escape)[0m" + (fullscreen ? "\(escape)[2J\(escape)[H" : "\r\(escape)[J"))
        shown = []; hasFrame = false; cursorRow = 0
    }

    /// The cursor under the last frame, which stays where it is.
    func finish() {
        guard hasFrame else { return }
        write(move(to: max(0, shown.count - 1)) + (shown.isEmpty || fullscreen ? "" : "\r\n"))
    }
}
