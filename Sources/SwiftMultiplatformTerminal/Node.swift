// The tree the composition builds: every node measures itself in whole cells and draws into the canvas.
import SwiftMultiplatformRuntime

/// No limit: the height of an inline app, or the width of a text that must not wrap.
let unbounded = Int.max / 4

struct Constraints: Equatable {
    var minWidth = 0, maxWidth = unbounded, minHeight = 0, maxHeight = unbounded
    func width(_ w: Int) -> Int { min(max(w, minWidth), max(minWidth, maxWidth)) }
    func height(_ h: Int) -> Int { min(max(h, minHeight), max(minHeight, maxHeight)) }
    func clamp(_ s: Size) -> Size { Size(width: width(s.width), height: height(s.height)) }
    func inset(_ horizontal: Int, _ vertical: Int) -> Constraints {
        func less(_ v: Int, _ by: Int) -> Int { v >= unbounded ? v : max(0, v - by) }
        return Constraints(minWidth: max(0, minWidth - horizontal), maxWidth: less(maxWidth, horizontal), minHeight: max(0, minHeight - vertical), maxHeight: less(maxHeight, vertical))
    }
    /// With nothing asked for at the least.
    var loose: Constraints { Constraints(minWidth: 0, maxWidth: maxWidth, minHeight: 0, maxHeight: maxHeight) }
}

struct Size: Equatable { var width = 0, height = 0 }

/// How a kind of node measures its children and what it draws itself.
class Layout {
    func measure(_ node: Node, _ c: Constraints) -> Size { Size() }
    func draw(_ node: Node, _ canvas: inout Canvas, _ x: Int, _ y: Int) {}
}

final class Node {
    var modifier = Modifier() { didSet { invalidate() } }
    let layout: Layout
    private(set) var children: [Node] = []
    private(set) weak var parent: Node?
    /// The root's: something changed, a frame is wanted.
    var onInvalidate: (() -> Void)?

    /// Where the parent put it, from the parent's content corner, and its size with all that the modifier adds.
    var x = 0, y = 0
    private(set) var size = Size()
    private var sizes: [Size] = []
    /// Where it was drawn last, in the canvas.
    private(set) var drawn = Rect()
    /// Settled and printed: it takes no room and is not drawn again.
    var printed = false
    /// The children that are still live.
    var shown: [Node] { children.contains { $0.printed } ? children.filter { !$0.printed } : children }

    init(_ layout: Layout) { self.layout = layout }

    func invalidate() {
        var top = self
        while let p = top.parent { top = p }
        top.onInvalidate?()
    }
    func insert(_ child: Node, at index: Int) { children.insert(child, at: index); child.parent = self; invalidate() }
    func remove(at index: Int, count: Int) {
        for c in children[index..<(index + count)] { c.parent = nil }
        children.removeSubrange(index..<(index + count)); invalidate()
    }
    func move(from: Int, to: Int, count: Int) {
        let chunk = Array(children[from..<(from + count)])
        children.removeSubrange(from..<(from + count))
        children.insert(contentsOf: chunk, at: from > to ? to : to - count); invalidate()
    }
    func removeAll() { for c in children { c.parent = nil }; children = []; invalidate() }

    @discardableResult func measure(_ c: Constraints) -> Size {
        sizes = Array(repeating: Size(), count: modifier.elements.count)
        size = printed ? Size() : chain(0, c)
        return size
    }
    private func chain(_ i: Int, _ c: Constraints) -> Size {
        guard i < modifier.elements.count else { return c.clamp(layout.measure(self, c)) }
        var s: Size
        switch modifier.elements[i] {
        case let .padding(l, t, r, b):
            let inner = chain(i + 1, c.inset(l + r, t + b))
            s = Size(width: inner.width + l + r, height: inner.height + t + b)
        case .border:
            let inner = chain(i + 1, c.inset(2, 2))
            s = Size(width: inner.width + 2, height: inner.height + 2)
        case let .size(minWidth, maxWidth, minHeight, maxHeight):
            var n = c
            if let maxWidth { n.maxWidth = c.width(maxWidth) }
            if let minWidth { n.minWidth = min(c.width(minWidth), n.maxWidth) }
            if let maxHeight { n.maxHeight = c.height(maxHeight) }
            if let minHeight { n.minHeight = min(c.height(minHeight), n.maxHeight) }
            s = chain(i + 1, n)
        case let .scroll(state, offset):
            var n = c
            n.minHeight = 0; n.maxHeight = unbounded
            let inner = chain(i + 1, n)
            s = Size(width: inner.width, height: c.maxHeight < unbounded ? min(inner.height, c.maxHeight) : inner.height)
            state.measured(content: inner.height, viewport: max(1, c.clamp(s).height), shown: offset)
        case let .fill(width, height):
            var n = c
            if width, c.maxWidth < unbounded { n.minWidth = c.maxWidth }
            if height, c.maxHeight < unbounded { n.minHeight = c.maxHeight }
            s = chain(i + 1, n)
        default: s = chain(i + 1, c)
        }
        s = c.clamp(s)
        sizes[i] = s
        return s
    }

    func draw(_ canvas: inout Canvas, _ ox: Int, _ oy: Int, focused: Node?) {
        if printed { return }
        let saved = canvas.clip
        drawn = Rect(x: ox, y: oy, width: size.width, height: size.height)
        canvas.clip = saved.intersection(drawn)
        defer { canvas.clip = saved }
        var x = ox, y = oy
        var scrolled: (state: ScrollState, area: Rect)?
        for (i, e) in modifier.elements.enumerated() where i < sizes.count {
            let area = Rect(x: x, y: y, width: sizes[i].width, height: sizes[i].height)
            switch e {
            case let .background(color): canvas.fill(area, background: color)
            case .opaque: canvas.clear(area)
            case let .scroll(state, _):
                canvas.clip = canvas.clip.intersection(area)
                y -= state.drawnOffset
                scrolled = (state, area)
            case let .padding(l, t, _, _): x += l; y += t
            case let .border(style, color, title):
                let c = style.characters
                if area.width >= 2 && area.height >= 2 {
                    for column in (area.x + 1)..<(area.right - 1) { canvas.write(c[4], column, area.y, foreground: color); canvas.write(c[4], column, area.bottom - 1, foreground: color) }
                    for row in (area.y + 1)..<(area.bottom - 1) { canvas.write(c[5], area.x, row, foreground: color); canvas.write(c[5], area.right - 1, row, foreground: color) }
                    canvas.write(c[0], area.x, area.y, foreground: color); canvas.write(c[1], area.right - 1, area.y, foreground: color)
                    canvas.write(c[2], area.x, area.bottom - 1, foreground: color); canvas.write(c[3], area.right - 1, area.bottom - 1, foreground: color)
                    // The title sits in the top line, cut when the box is narrower than it.
                    if let title, !title.isEmpty, area.width >= 7 {
                        let text = wrapText(title, width: area.width - 6, maxLines: 1, softWrap: false).first ?? ""
                        canvas.write(" " + text + " ", area.x + 2, area.y, foreground: color, style: .bold)
                    }
                }
                x += 1; y += 1
            default: break
            }
        }
        layout.draw(self, &canvas, x, y)
        for child in shown { child.draw(&canvas, x + child.x, y + child.y, focused: focused) }
        if let scrolled, scrolled.area.width > 0, scrolled.area.height > 0 {
            if scrolled.state.drawnOffset > 0 { canvas.write("▲", scrolled.area.right - 1, scrolled.area.y, style: .dim) }
            if scrolled.state.drawnOffset + scrolled.area.height < scrolled.state.content { canvas.write("▼", scrolled.area.right - 1, scrolled.area.bottom - 1, style: .dim) }
        }
        if self === focused, modifier.highlightsFocus { canvas.addStyle(drawn, .inverse) }
    }

    /// Whether the focus was already given to it for appearing.
    var tookFocus = false
    /// The nodes Tab stops at, in the order they were written.
    func focusTargets(into list: inout [Node]) {
        if printed { return }
        if modifier.isFocusTarget { list.append(self) }
        for c in children { c.focusTargets(into: &list) }
    }
    func isUnder(_ root: Node) -> Bool {
        var n: Node? = self
        while let m = n { if m === root { return true }; n = m.parent }
        return false
    }
}

final class NodeApplier: AbstractApplier<Node> {
    override func insertTopDown(index: Int, instance: Node) {}
    override func insertBottomUp(index: Int, instance: Node) { current.insert(instance, at: index) }
    override func remove(index: Int, count: Int) { current.remove(at: index, count: count) }
    override func move(from: Int, to: Int, count: Int) { current.move(from: from, to: to, count: count) }
    override func onClear() { root.removeAll() }
}

// MARK: - Column, Row, Box

public enum Alignment: Sendable { case start, center, end
    func offset(_ room: Int, _ size: Int) -> Int { self == .start ? 0 : self == .center ? max(0, (room - size) / 2) : max(0, room - size) }
}

/// Children one after the other, down or across; those with a weight share what the others leave.
final class LinearLayout: Layout {
    let vertical: Bool
    var spacing = 0, alignment = Alignment.start
    init(vertical: Bool) { self.vertical = vertical }

    override func measure(_ node: Node, _ c: Constraints) -> Size {
        let children = node.shown
        let mainMax = vertical ? c.maxHeight : c.maxWidth, crossMax = vertical ? c.maxWidth : c.maxHeight
        func limits(_ main: Int) -> Constraints {
            vertical ? Constraints(minWidth: 0, maxWidth: crossMax, minHeight: 0, maxHeight: main) : Constraints(minWidth: 0, maxWidth: main, minHeight: 0, maxHeight: crossMax)
        }
        func main(_ s: Size) -> Int { vertical ? s.height : s.width }
        func cross(_ s: Size) -> Int { vertical ? s.width : s.height }
        var used = spacing * max(0, children.count - 1), widest = 0, shares = 0
        for child in children {
            if let w = child.modifier.weight, mainMax < unbounded { shares += w; continue }
            let s = child.measure(limits(mainMax < unbounded ? max(0, mainMax - used) : unbounded))
            used += main(s); widest = max(widest, cross(s))
        }
        if shares > 0 {
            var left = max(0, mainMax - used), sharesLeft = shares
            for child in children {
                guard let w = child.modifier.weight else { continue }
                let room = sharesLeft > 0 ? left * w / sharesLeft : 0
                var limit = limits(room)
                if vertical { limit.minHeight = room } else { limit.minWidth = room }
                let s = child.measure(limit)
                left -= room; sharesLeft -= w; used += main(s); widest = max(widest, cross(s))
            }
        }
        let size = c.clamp(vertical ? Size(width: widest, height: used) : Size(width: used, height: widest))
        var at = 0
        for child in children {
            let across = alignment.offset(cross(size), cross(child.size))
            child.x = vertical ? across : at; child.y = vertical ? at : across
            at += main(child.size) + spacing
        }
        return size
    }
}

/// Children on top of each other.
final class BoxLayout: Layout {
    var horizontal = Alignment.start, vertical = Alignment.start
    override func measure(_ node: Node, _ c: Constraints) -> Size {
        var size = Size()
        for child in node.shown { let s = child.measure(c.loose); size = Size(width: max(size.width, s.width), height: max(size.height, s.height)) }
        size = c.clamp(size)
        for child in node.shown { child.x = horizontal.offset(size.width, child.size.width); child.y = vertical.offset(size.height, child.size.height) }
        return size
    }
}

public func Column(_ modifier: Modifier = Modifier(), spacing: Int = 0, alignment: Alignment = .start, content: () -> Void) {
    ComposeNode(factory: { Node(LinearLayout(vertical: true)) }, update: {
        $0.set(modifier) { node, value in node.modifier = value }
        $0.set(spacing) { node, value in (node.layout as! LinearLayout).spacing = value; node.invalidate() }
        $0.set(alignment) { node, value in (node.layout as! LinearLayout).alignment = value; node.invalidate() }
    }, content: content)
}

public func Row(_ modifier: Modifier = Modifier(), spacing: Int = 0, alignment: Alignment = .start, content: () -> Void) {
    ComposeNode(factory: { Node(LinearLayout(vertical: false)) }, update: {
        $0.set(modifier) { node, value in node.modifier = value }
        $0.set(spacing) { node, value in (node.layout as! LinearLayout).spacing = value; node.invalidate() }
        $0.set(alignment) { node, value in (node.layout as! LinearLayout).alignment = value; node.invalidate() }
    }, content: content)
}

public func Box(_ modifier: Modifier = Modifier(), horizontal: Alignment = .start, vertical: Alignment = .start, content: () -> Void = {}) {
    ComposeNode(factory: { Node(BoxLayout()) }, update: {
        $0.set(modifier) { node, value in node.modifier = value }
        $0.set(horizontal) { node, value in (node.layout as! BoxLayout).horizontal = value; node.invalidate() }
        $0.set(vertical) { node, value in (node.layout as! BoxLayout).vertical = value; node.invalidate() }
    }, content: content)
}

/// Empty room: give it a size or a weight.
public func Spacer(_ modifier: Modifier = Modifier()) { Box(modifier) }

// MARK: - Text

public enum TextOverflow: Sendable { case clip, ellipsis }

/// Breaks `text` into lines of at most `width` cells, at spaces where it can. What does not fit in `maxLines` is cut, with an ellipsis if asked.
func wrapText(_ text: String, width: Int, maxLines: Int = unbounded, softWrap: Bool = true, overflow: TextOverflow = .ellipsis) -> [String] {
    let width = max(1, width)
    var lines: [String] = [], cut = false
    func fit(_ line: String) -> String {      // one line, cut to the width
        guard textWidth(line) > width else { return line }
        var out = "", cells = 0
        let room = overflow == .ellipsis ? width - 1 : width
        for ch in line { let w = characterWidth(ch); if cells + w > room { break }; out.append(ch); cells += w }
        while overflow == .ellipsis && out.hasSuffix(" ") { out.removeLast() }
        return overflow == .ellipsis ? out + "…" : out
    }
    for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
        if !softWrap || width >= unbounded { lines.append(fit(String(paragraph))); continue }
        var line = "", cells = 0, lastSpace: String.Index?
        for ch in paragraph {
            let w = characterWidth(ch)
            if cells + w > width && ch != " " && cells > 0 {
                if let space = lastSpace {
                    let rest = String(line[line.index(after: space)...])
                    lines.append(String(line[..<space])); line = rest; cells = textWidth(rest)
                } else { lines.append(line); line = ""; cells = 0 }
                lastSpace = nil
                if cells + w > width { lines.append(line); line = ""; cells = 0 }
            }
            if ch == " " {
                // A space where the line is full ends it: the next word begins the next line.
                if cells >= width { lines.append(line); line = ""; cells = 0; lastSpace = nil; continue }
                lastSpace = line.endIndex
            }
            line.append(ch); cells += w
        }
        lines.append(line)
    }
    if lines.count > max(1, maxLines) { lines.removeLast(lines.count - max(1, maxLines)); cut = true }
    if cut, overflow == .ellipsis, var last = lines.last {
        while textWidth(last) > width - 1, !last.isEmpty { last.removeLast() }
        while last.hasSuffix(" ") { last.removeLast() }
        lines[lines.count - 1] = last + "…"
    }
    return lines
}

final class TextLayout: Layout {
    var text = "", color: Color?, style: TextStyle = [], maxLines = unbounded, softWrap = true, overflow = TextOverflow.ellipsis
    private var lines: [String] = []
    override func measure(_ node: Node, _ c: Constraints) -> Size {
        lines = wrapText(text, width: c.maxWidth, maxLines: min(maxLines, max(1, c.maxHeight)), softWrap: softWrap, overflow: overflow)
        return Size(width: lines.map(textWidth).max() ?? 0, height: lines.count)
    }
    override func draw(_ node: Node, _ canvas: inout Canvas, _ x: Int, _ y: Int) {
        for (i, line) in lines.enumerated() { canvas.write(line, x, y + i, foreground: color, style: style) }
    }
}

/// Text in whole cells. It wraps at spaces to the width it is given; what does not fit ends in an ellipsis.
public func Text(_ text: String, modifier: Modifier = Modifier(), color: Color? = nil, style: TextStyle = [], maxLines: Int = .max,
                 softWrap: Bool = true, overflow: TextOverflow = .ellipsis) {
    ComposeNode(factory: { Node(TextLayout()) }, update: {
        $0.set(modifier) { node, value in node.modifier = value }
        $0.set([text, "\(String(describing: color))", "\(style.rawValue)", "\(maxLines)", "\(softWrap)", "\(overflow)"]) { node, _ in
            let l = node.layout as! TextLayout
            l.text = text; l.color = color; l.style = style; l.maxLines = min(maxLines, unbounded); l.softWrap = softWrap; l.overflow = overflow
            node.invalidate()
        }
    })
}

/// A leaf that draws itself: `measure` gets the most columns and rows there are, `draw` a canvas to write into.
final class DrawLayout: Layout {
    var measurer: (Int, Int) -> (Int, Int) = { _, _ in (0, 0) }
    var drawer: (inout DrawScope) -> Void = { _ in }
    override func measure(_ node: Node, _ c: Constraints) -> Size { let s = measurer(c.maxWidth, c.maxHeight); return Size(width: s.0, height: s.1) }
    override func draw(_ node: Node, _ canvas: inout Canvas, _ x: Int, _ y: Int) {
        var scope = DrawScope(canvas: canvas, x: x, y: y, width: node.size.width, height: node.size.height)
        drawer(&scope)
        canvas = scope.canvas
    }
}

/// What a `Draw` block writes into: its own cells, counted from its top left.
public struct DrawScope {
    var canvas: Canvas
    let x: Int, y: Int
    public let width: Int, height: Int
    public mutating func write(_ text: String, column: Int = 0, row: Int = 0, color: Color? = nil, background: Color? = nil, style: TextStyle = []) {
        canvas.write(text, x + column, y + row, foreground: color, background: background, style: style)
    }
}

/// A node that draws its own cells. `size` is given the most columns and rows there are (very large when there is no limit).
public func Draw(_ modifier: Modifier = Modifier(), size: @escaping (_ maxColumns: Int, _ maxRows: Int) -> (Int, Int), draw: @escaping (inout DrawScope) -> Void) {
    ComposeNode(factory: { Node(DrawLayout()) }, update: {
        $0.set(modifier) { node, value in node.modifier = value }
        $0.reconcile { node in let l = node.layout as! DrawLayout; l.measurer = size; l.drawer = draw; node.invalidate() }
    })
}
