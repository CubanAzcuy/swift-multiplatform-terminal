// The grid everything is drawn into: one character, two colours and a style for each cell.

/// A colour as red, green and blue. The terminal gets as much of it as it can show.
public struct Color: Hashable, Sendable {
    public var red: UInt8, green: UInt8, blue: UInt8
    public init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) { self.red = red; self.green = green; self.blue = blue }
    /// 0xRRGGBB.
    public init(_ rgb: UInt32) { self.init(UInt8(rgb >> 16 & 255), UInt8(rgb >> 8 & 255), UInt8(rgb & 255)) }

    public static let black = Color(0x000000), white = Color(0xFFFFFF), gray = Color(0x808080)
    public static let red = Color(0xE5484D), green = Color(0x3FB950), yellow = Color(0xD9A514), blue = Color(0x4C8DFF)
    public static let magenta = Color(0xC678DD), cyan = Color(0x39C5CF)
}

public struct TextStyle: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let bold = TextStyle(rawValue: 1), dim = TextStyle(rawValue: 2), italic = TextStyle(rawValue: 4)
    public static let underline = TextStyle(rawValue: 8), inverse = TextStyle(rawValue: 16)
}

struct Cell: Equatable {
    /// One character with what combines with it. Empty: the right half of a wide character.
    var text = " "
    var foreground: Color?, background: Color?
    var style: TextStyle = []
}

struct Rect: Equatable {
    var x = 0, y = 0, width = 0, height = 0
    var right: Int { x + width }
    var bottom: Int { y + height }
    func intersection(_ o: Rect) -> Rect {
        let l = max(x, o.x), t = max(y, o.y), r = min(right, o.right), b = min(bottom, o.bottom)
        return Rect(x: l, y: t, width: max(0, r - l), height: max(0, b - t))
    }
    func contains(_ column: Int, _ row: Int) -> Bool { column >= x && column < right && row >= y && row < bottom }
}

/// Cells in rows. Whatever is written outside `clip` is left out.
struct Canvas {
    let width: Int, height: Int
    private(set) var cells: [Cell]
    var clip: Rect

    init(width: Int, height: Int) {
        self.width = max(0, width); self.height = max(0, height)
        cells = Array(repeating: Cell(), count: self.width * self.height)
        clip = Rect(x: 0, y: 0, width: self.width, height: self.height)
    }
    subscript(_ column: Int, _ row: Int) -> Cell {
        get { cells[row * width + column] }
        set { cells[row * width + column] = newValue }
    }

    /// Writes `text` from `column` on; returns the column after it. A colour that is nil keeps the cell's own.
    @discardableResult
    mutating func write(_ text: String, _ column: Int, _ row: Int, foreground: Color? = nil, background: Color? = nil, style: TextStyle = []) -> Int {
        var column = column
        for character in text {
            let wide = characterWidth(character)
            if wide == 0 {      // joins the character before it
                if clip.contains(column - 1, row), !self[column - 1, row].text.isEmpty { self[column - 1, row].text.append(character) }
                continue
            }
            defer { column += wide }
            guard clip.contains(column, row), wide == 1 || clip.contains(column + 1, row) else { continue }
            // Half of a wide character must not stay behind.
            if self[column, row].text.isEmpty, column > 0 { self[column - 1, row].text = " " }
            if column + wide < width, self[column + wide, row].text.isEmpty { self[column + wide, row].text = " " }
            var cell = self[column, row]
            cell.text = String(character); cell.style = style
            if let foreground { cell.foreground = foreground }
            if let background { cell.background = background }
            self[column, row] = cell
            if wide == 2 { cell.text = ""; self[column + 1, row] = cell }
        }
        return column
    }

    mutating func fill(_ area: Rect, background: Color) {
        let a = area.intersection(clip)
        for row in a.y..<a.bottom { for column in a.x..<a.right { self[column, row].background = background } }
    }
    /// Empty cells, as before anything was drawn there.
    mutating func clear(_ area: Rect) {
        let a = area.intersection(clip)
        for row in a.y..<a.bottom { for column in a.x..<a.right { self[column, row] = Cell() } }
    }
    mutating func addStyle(_ area: Rect, _ style: TextStyle) {
        let a = area.intersection(clip)
        for row in a.y..<a.bottom { for column in a.x..<a.right { self[column, row].style.formUnion(style) } }
    }

    /// The characters of a row, without the spaces at its end.
    func text(row: Int) -> String {
        var line = (0..<width).map { self[$0, row].text }.joined()
        while line.hasSuffix(" ") { line.removeLast() }
        return line
    }
    /// All rows as plain text.
    var text: String { (0..<height).map { text(row: $0) }.joined(separator: "\n") }
}

/// How many cells a character takes: 0 for what combines with the one before it, 2 for East Asian wide characters and emoji.
/// A small table: terminals do not agree on every emoji sequence.
public func characterWidth(_ character: Character) -> Int {
    guard let first = character.unicodeScalars.first else { return 0 }
    let v = first.value
    if v < 0x20 || (0x7F..<0xA0).contains(v) { return 0 }
    if v < 0x300 { return 1 }
    switch first.properties.generalCategory {
    case .nonspacingMark, .enclosingMark, .format: return 0
    default: break
    }
    if first.properties.isEmojiPresentation || character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
    let wide: [ClosedRange<UInt32>] = [0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
                                       0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
                                       0x1F300...0x1F64F, 0x1F680...0x1F6FF, 0x1F900...0x1F9FF, 0x20000...0x3FFFD]
    return wide.contains { $0.contains(v) } ? 2 : 1
}

/// The cells of a whole text on one line.
public func textWidth(_ text: String) -> Int { text.reduce(0) { $0 + characterWidth($1) } }
