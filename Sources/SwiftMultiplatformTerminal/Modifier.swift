// What a node is given from outside: room around it, a size, colours, a border, keys. The order counts, as in Compose.

public enum BorderStyle: Sendable { case single, rounded, double, heavy
    /// Top left, top right, bottom left, bottom right, horizontal, vertical.
    var characters: [String] {
        switch self {
        case .single: ["┌", "┐", "└", "┘", "─", "│"]
        case .rounded: ["╭", "╮", "╰", "╯", "─", "│"]
        case .double: ["╔", "╗", "╚", "╝", "═", "║"]
        case .heavy: ["┏", "┓", "┗", "┛", "━", "┃"]
        }
    }
}

public struct Modifier {
    enum Element {
        case padding(left: Int, top: Int, right: Int, bottom: Int)
        case size(minWidth: Int?, maxWidth: Int?, minHeight: Int?, maxHeight: Int?)
        case fill(width: Bool, height: Bool)
        case weight(Int)
        case background(Color)
        case border(BorderStyle, Color?, title: String?)
        case focusable(highlight: Bool)
        case clickable(() -> Void)
        case key((KeyEvent) -> Bool)
        case focusChanged((Bool) -> Void)
        case meaning(Meaning)
        case settled(Bool)
        case shortcut(key: Key, label: String, enabled: Bool, action: () -> Void)
        case field(title: String, width: FieldWidth, alignment: Alignment)
        case opaque
        case scroll(ScrollState, offset: Int)
        case back(enabled: Bool, action: () -> Void)
        case autofocus
    }
    var elements: [Element] = []
    public init() {}
    /// Compose's name for the start of a chain.
    public static var empty: Modifier { Modifier() }
    func adding(_ e: Element) -> Modifier { var m = self; m.elements.append(e); return m }
    public func then(_ other: Modifier) -> Modifier { var m = self; m.elements += other.elements; return m }

    /// Cells of room on every side.
    public func padding(_ all: Int) -> Modifier { adding(.padding(left: all, top: all, right: all, bottom: all)) }
    public func padding(horizontal: Int = 0, vertical: Int = 0) -> Modifier { adding(.padding(left: horizontal, top: vertical, right: horizontal, bottom: vertical)) }
    public func padding(left: Int = 0, top: Int = 0, right: Int = 0, bottom: Int = 0) -> Modifier { adding(.padding(left: left, top: top, right: right, bottom: bottom)) }
    public func width(_ columns: Int) -> Modifier { adding(.size(minWidth: columns, maxWidth: columns, minHeight: nil, maxHeight: nil)) }
    public func height(_ rows: Int) -> Modifier { adding(.size(minWidth: nil, maxWidth: nil, minHeight: rows, maxHeight: rows)) }
    public func size(_ columns: Int, _ rows: Int) -> Modifier { adding(.size(minWidth: columns, maxWidth: columns, minHeight: rows, maxHeight: rows)) }
    public func widthIn(min: Int? = nil, max: Int? = nil) -> Modifier { adding(.size(minWidth: min, maxWidth: max, minHeight: nil, maxHeight: nil)) }
    public func heightIn(min: Int? = nil, max: Int? = nil) -> Modifier { adding(.size(minWidth: nil, maxWidth: nil, minHeight: min, maxHeight: max)) }
    /// As wide as there is room. Without a limit (the height of an inline app) it changes nothing.
    public func fillMaxWidth() -> Modifier { adding(.fill(width: true, height: false)) }
    public func fillMaxHeight() -> Modifier { adding(.fill(width: false, height: true)) }
    public func fillMaxSize() -> Modifier { adding(.fill(width: true, height: true)) }
    /// In a Row or Column: a share of the room the others leave.
    public func weight(_ share: Int) -> Modifier { adding(.weight(max(1, share))) }
    /// In a Row: exactly `columns` wide. The same as `width`.
    public func fixed(_ columns: Int) -> Modifier { width(columns) }
    /// In a Row: what the others leave, and the first to shrink when the terminal is narrow. The same as `weight`.
    public func fill(_ share: Int = 1) -> Modifier { weight(share) }
    public func background(_ color: Color) -> Modifier { adding(.background(color)) }
    /// What the node stands for. Piped output and events are made from this, not from the cells.
    public func meaning(_ meaning: Meaning) -> Modifier { adding(.meaning(meaning)) }
    /// Once true, the node is printed one last time above the live area and leaves it: it has become scrollback.
    public func settled(_ done: Bool = true) -> Modifier { adding(.settled(done)) }
    /// A line of box-drawing characters, one cell on every side.
    /// `title` is written into the top line: `╭─ Results ───╮`.
    public func border(_ style: BorderStyle = .single, color: Color? = nil, title: String? = nil) -> Modifier { adding(.border(style, color, title: title)) }
    /// Clears what was drawn under it: for a box that lies over others, as a dialog does.
    public func opaque() -> Modifier { adding(.opaque) }
    /// The content may be taller than the room: it is drawn from `state.offset` down, with `▲` `▼` at the right edge when there is more.
    /// The keys are the caller's to route: `state.handle(key)`.
    public func verticalScroll(_ state: ScrollState) -> Modifier { adding(.scroll(state, offset: state.offset)) }
    /// The focus comes here when this node appears: the field of a dialog that opens over a screen.
    public func focusedWhenShown() -> Modifier { adding(.autofocus) }
    /// Tab stops here, and keys come here first. With `highlight` it is shown in inverse video while it has the focus.
    public func focusable(highlight: Bool = true) -> Modifier { adding(.focusable(highlight: highlight)) }
    /// Focusable, and Enter or Space call `onClick`.
    public func clickable(_ onClick: @escaping () -> Void) -> Modifier { adding(.clickable(onClick)) }
    /// Keys that reach this node: from the focused node up through its parents. Return true when the key was used.
    public func onKeyEvent(_ handler: @escaping (KeyEvent) -> Bool) -> Modifier { adding(.key(handler)) }
    public func onFocusChanged(_ handler: @escaping (Bool) -> Void) -> Modifier { adding(.focusChanged(handler)) }

    // The same at the start of a chain, so that `Modifier.padding(1)` reads as in Compose.
    public static func padding(_ all: Int) -> Modifier { empty.padding(all) }
    public static func padding(horizontal: Int = 0, vertical: Int = 0) -> Modifier { empty.padding(horizontal: horizontal, vertical: vertical) }
    public static func padding(left: Int = 0, top: Int = 0, right: Int = 0, bottom: Int = 0) -> Modifier { empty.padding(left: left, top: top, right: right, bottom: bottom) }
    public static func width(_ columns: Int) -> Modifier { empty.width(columns) }
    public static func height(_ rows: Int) -> Modifier { empty.height(rows) }
    public static func size(_ columns: Int, _ rows: Int) -> Modifier { empty.size(columns, rows) }
    public static func fillMaxWidth() -> Modifier { empty.fillMaxWidth() }
    public static func fillMaxHeight() -> Modifier { empty.fillMaxHeight() }
    public static func fillMaxSize() -> Modifier { empty.fillMaxSize() }
    public static func weight(_ share: Int) -> Modifier { empty.weight(share) }
    public static func background(_ color: Color) -> Modifier { empty.background(color) }
    public static func border(_ style: BorderStyle = .single, color: Color? = nil, title: String? = nil) -> Modifier { empty.border(style, color: color, title: title) }
    public static func focusable(highlight: Bool = true) -> Modifier { empty.focusable(highlight: highlight) }
    public static func clickable(_ onClick: @escaping () -> Void) -> Modifier { empty.clickable(onClick) }
    public static func onKeyEvent(_ handler: @escaping (KeyEvent) -> Bool) -> Modifier { empty.onKeyEvent(handler) }

    public static func opaque() -> Modifier { empty.opaque() }
    public static func verticalScroll(_ state: ScrollState) -> Modifier { empty.verticalScroll(state) }
    public static func focusedWhenShown() -> Modifier { empty.focusedWhenShown() }
    public static func fixed(_ columns: Int) -> Modifier { empty.width(columns) }
    public static func fill(_ share: Int = 1) -> Modifier { empty.weight(share) }
    public static func meaning(_ meaning: Meaning) -> Modifier { empty.meaning(meaning) }
    public static func settled(_ done: Bool = true) -> Modifier { empty.settled(done) }

    var meaning: Meaning? { for case let .meaning(m) in elements { return m }; return nil }
    var settles: Bool { for case let .settled(done) in elements where done { return true }; return false }
    var field: (title: String, width: FieldWidth, alignment: Alignment)? { for case let .field(t, w, a) in elements { return (t, w, a) }; return nil }
    var shortcut: (key: Key, label: String, enabled: Bool, action: () -> Void)? { for case let .shortcut(k, l, e, a) in elements { return (k, l, e, a) }; return nil }
    var back: (enabled: Bool, action: () -> Void)? { for case let .back(e, a) in elements { return (e, a) }; return nil }
    var wantsFocus: Bool { elements.contains { if case .autofocus = $0 { true } else { false } } }
    var weight: Int? { for case let .weight(w) in elements { return w }; return nil }
    var isFocusTarget: Bool { elements.contains { if case .focusable = $0 { true } else if case .clickable = $0 { true } else { false } } }
    var highlightsFocus: Bool {
        for e in elements { if case let .focusable(h) = e { return h }; if case .clickable = e { return true } }
        return false
    }
}

/// What a node stands for, as Compose's semantics: a step that is done, a gauge at 78 %.
public struct Meaning: Hashable, Sendable {
    public var role: String, label: String, value: String?, state: String?
    public init(role: String, label: String, value: String? = nil, state: String? = nil) { self.role = role; self.label = label; self.value = value; self.state = state }
    /// `ok Pull images 12.4s`
    public var plainLine: String { [state, label, value].compactMap { $0 }.joined(separator: " ") }
    /// `{"role":"step","label":"Pull images","state":"ok","value":"12.4s"}`
    public var json: String {
        func quoted(_ s: String) -> String {
            var out = "\""
            for u in s.unicodeScalars {
                switch u {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                default: if u.value < 0x20 { out += "\\u00" + (u.value < 16 ? "0" : "") + String(u.value, radix: 16) } else { out.unicodeScalars.append(u) }
                }
            }
            return out + "\""
        }
        let pairs: [(String, String?)] = [("role", role), ("label", label), ("state", state), ("value", value)]
        return "{" + pairs.compactMap { name, v in v.map { quoted(name) + ":" + quoted($0) } }.joined(separator: ",") + "}"
    }
}

/// How wide a column of a Table is.
public enum FieldWidth: Hashable, Sendable { case fixed(Int), fit, fill }
