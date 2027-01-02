// Keys, and the bytes a terminal sends for them (the escape codes every terminal knows; no mouse, no Kitty protocol).

public indirect enum Key: Hashable, Sendable {
    case up, down, left, right, tab, backTab, enter, escape, backspace, delete, home, end, pageUp, pageDown
    /// What was typed, Space too.
    case character(Character)
    /// Ctrl with a letter, in lower case: Ctrl-C is `.control("c")`.
    case control(Character)
    /// Shift with an arrow, Home, End, PageUp, PageDown or Delete. Where nothing takes it, it counts as the key alone.
    case shift(Key)
}

public struct KeyEvent: Hashable, Sendable {
    public var key: Key
    public init(_ key: Key) { self.key = key }
    public var character: Character? { if case let .character(c) = key { c } else { nil } }
}

/// Bytes into keys. An Escape byte with nothing after it waits: `flush` says that it was the key.
struct KeyParser {
    private var bytes: [UInt8] = []
    /// An Escape or half a character is waiting for the rest.
    var isWaiting: Bool { !bytes.isEmpty }

    mutating func take(_ new: [UInt8]) -> [Key] { bytes += new; return parse(final: false) }
    mutating func flush() -> [Key] { parse(final: true) }

    private mutating func parse(final: Bool) -> [Key] {
        var out: [Key] = [], i = 0
        loop: while i < bytes.count {
            let b = bytes[i]
            if b >= 0x20 && b != 0x7F {
                let n = b < 0x80 ? 1 : b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
                if i + n > bytes.count { if final { i = bytes.count }; break loop }
                for c in String(decoding: bytes[i..<(i + n)], as: UTF8.self) { out.append(.character(c)) }
                i += n
                continue
            }
            switch b {
            case 0x09: out.append(.tab); i += 1
            case 0x0D, 0x0A: out.append(.enter); i += 1
            case 0x7F, 0x08: out.append(.backspace); i += 1
            case 0x1B:
                guard i + 1 < bytes.count else {
                    if final { out.append(.escape); i += 1 }
                    break loop
                }
                let next = bytes[i + 1]
                if next == 0x5B {          // CSI: parameters, then one final byte
                    var end = i + 2
                    while end < bytes.count && !(0x40...0x7E).contains(bytes[end]) { end += 1 }
                    guard end < bytes.count else { if final { i = bytes.count }; break loop }
                    let parameters = String(decoding: bytes[(i + 2)..<end], as: UTF8.self).split(separator: ";").map { Int($0) ?? 0 }
                    var key: Key?
                    switch bytes[end] {
                    case 0x41: key = .up
                    case 0x42: key = .down
                    case 0x43: key = .right
                    case 0x44: key = .left
                    case 0x48: key = .home
                    case 0x46: key = .end
                    case 0x5A: key = .backTab
                    case 0x7E:
                        switch parameters.first ?? 0 {
                        case 1, 7: key = .home
                        case 4, 8: key = .end
                        case 3: key = .delete
                        case 5: key = .pageUp
                        case 6: key = .pageDown
                        default: break
                        }
                    default: break         // a key or an answer this parser does not know
                    }
                    // The second parameter is one more than the modifiers held; Shift is the first bit.
                    let shift = parameters.count > 1 && parameters[1] > 0 && (parameters[1] - 1) & 1 == 1
                    if let key { out.append(shift && key != .backTab ? .shift(key) : key) }
                    i = end + 1
                } else if next == 0x4F {   // SS3
                    guard i + 2 < bytes.count else { if final { i = bytes.count }; break loop }
                    switch bytes[i + 2] {
                    case 0x41: out.append(.up)
                    case 0x42: out.append(.down)
                    case 0x43: out.append(.right)
                    case 0x44: out.append(.left)
                    case 0x48: out.append(.home)
                    case 0x46: out.append(.end)
                    default: break
                    }
                    i += 3
                } else if next == 0x1B { out.append(.escape); i += 1 }
                else { i += 2 }            // Alt with a key: not handled
            case 0x01...0x1A: out.append(.control(Character(UnicodeScalar(b + 0x60)))); i += 1
            default: i += 1
            }
        }
        bytes.removeFirst(min(i, bytes.count))
        return out
    }
}

public extension Key {
    /// How a footer names the key: `r`, `^F`, `tab`.
    var hint: String {
        switch self {
        case let .character(c): c == " " ? "space" : String(c)
        case let .control(c): "^" + String(c).uppercased()
        case .up: "↑"
        case .down: "↓"
        case .left: "←"
        case .right: "→"
        case .tab: "tab"
        case .backTab: "shift-tab"
        case .enter: "enter"
        case .escape: "esc"
        case .backspace: "backspace"
        case .delete: "del"
        case .home: "home"
        case .end: "end"
        case .pageUp: "pgup"
        case .pageDown: "pgdn"
        case let .shift(key): "shift-" + key.hint
        }
    }
}
