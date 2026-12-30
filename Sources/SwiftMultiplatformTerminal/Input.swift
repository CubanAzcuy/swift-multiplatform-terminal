// What a screen with more than steps needs: a line to type in, a list with a selected row, and a box with a title.
import SwiftMultiplatformRuntime

// MARK: - TextField

/// Where the cursor is and how far the text is moved to the left. Kept by the field, not by the caller.
final class TextFieldCursor {
    let position = mutableStateOf(0)        // in characters
    let focused = mutableStateOf(false)
    var scroll = 0                          // in characters; drawing moves it so that the cursor is on screen
    var last: String?                       // the text this field last showed or sent
}

/// One line of text, in Compose's shape: the caller keeps `value` and gets every change.
///
/// Typing, Backspace, Delete, Left, Right, Home and End work on the text; Enter calls `onSubmit`. Text longer than the field moves sideways
/// under the cursor. With `mask` every character is drawn as that one, for a password or a PIN: what is typed is never on screen, in the
/// scrollback or in the plain output. `onPreviewKey` sees every key first and takes it by returning true: a screen with a list beside the field gives it
/// Up, Down and what else belongs to the list. Keys the field does not use go on to its parents and to `Shortcut`s.
@Composable
public func TextField(_ value: String, onValueChange: @escaping (String) -> Void, modifier: Modifier = Modifier(), placeholder: String = "",
                      mask: Character? = nil, onPreviewKey: ((KeyEvent) -> Bool)? = nil, onSubmit: @escaping () -> Void = {}) {
    let cursor = remember { TextFieldCursor() }
    let count = value.count
    // A text that came from outside (the caller cleared it, or put a title there) has the cursor at its end.
    if cursor.last != value {
        cursor.last = value
        if cursor.position.value != count { cursor.position.value = count }
    }
    let at = min(cursor.position.value, count)
    let focused = cursor.focused.value

    func change(_ text: String, _ position: Int) {
        cursor.last = text
        cursor.position.value = position
        onValueChange(text)
    }
    func onKey(_ event: KeyEvent) -> Bool {
        if let onPreviewKey, onPreviewKey(event) { return true }
        // Several keys can come in one read (a paste, fast typing) before the caller has composed again: go on from what was sent last.
        var characters = Array(cursor.last ?? value)
        let at = min(cursor.position.value, characters.count)
        switch event.key {
        case let .character(c): characters.insert(c, at: at); change(String(characters), at + 1)
        case .backspace: if at > 0 { characters.remove(at: at - 1); change(String(characters), at - 1) }
        case .delete: if at < characters.count { characters.remove(at: at); change(String(characters), at) }
        case .left: cursor.position.value = max(0, at - 1)
        case .right: cursor.position.value = min(characters.count, at + 1)
        case .home, .control("a"): cursor.position.value = 0
        case .end, .control("e"): cursor.position.value = characters.count
        case .control("u"): change("", 0)
        case .enter: onSubmit()
        default: return false
        }
        return true
    }

    Draw(modifier.focusable(highlight: false).onFocusChanged { cursor.focused.value = $0 }.onKeyEvent(onKey),
         size: { most, _ in (most < unbounded ? most : textWidth(value) + 1, 1) }) { scope in
        let characters = mask.map { Array(repeating: $0, count: count) } ?? Array(value)
        if characters.isEmpty, !placeholder.isEmpty {
            scope.write(placeholder, column: focused ? 1 : 0, style: .dim)
            if focused { scope.write(" ", style: .inverse) }
            return
        }
        // Move the text so that the cursor, which takes a cell of its own after the last character, is inside the field.
        let room = max(1, scope.width)
        if at < cursor.scroll { cursor.scroll = at }
        func cells(_ from: Int, _ to: Int) -> Int { characters[from..<to].reduce(0) { $0 + characterWidth($1) } }
        while cursor.scroll < at, cells(cursor.scroll, at) + (at < characters.count ? characterWidth(characters[at]) : 1) > room { cursor.scroll += 1 }
        var column = 0
        for i in cursor.scroll..<characters.count {
            let width = characterWidth(characters[i])
            if column + width > room { break }
            scope.write(String(characters[i]), column: column, style: focused && i == at ? .inverse : [])
            column += width
        }
        if focused, at == characters.count, column < room { scope.write(" ", column: column, style: .inverse) }
    }
}

// MARK: - A list with a selected row

/// Which row of a list is selected and which is the first one shown. Both are state: a composable that reads them is up to date.
public final class ListState {
    private let selectedStore = mutableStateOf(0)
    private let firstStore = mutableStateOf(0)
    private let viewportStore = mutableStateOf(1)

    public init() {}
    public var selected: Int { get { selectedStore.value } set { if selectedStore.value != newValue { selectedStore.value = max(0, newValue) } } }
    /// The first row on screen. The list moves it so that the selected row stays visible.
    public internal(set) var first: Int { get { firstStore.value } set { if firstStore.value != newValue { firstStore.value = max(0, newValue) } } }
    /// How many rows fit, known after the first layout.
    public internal(set) var viewport: Int { get { viewportStore.value } set { if viewportStore.value != newValue { viewportStore.value = max(1, newValue) } } }

    /// Up, Down, PageUp, PageDown, Home and End move the selection among `count` rows. True when the key was one of them.
    @discardableResult public func handle(_ key: Key, count: Int) -> Bool {
        let last = max(0, count - 1), now = min(selected, last)
        switch key {
        case .up: selected = max(0, now - 1)
        case .down: selected = min(last, now + 1)
        case .pageUp: selected = max(0, now - viewport)
        case .pageDown: selected = min(last, now + viewport)
        case .home: selected = 0
        case .end: selected = last
        default: return false
        }
        return true
    }

    /// The rows to compose for `count` items: the window that holds the selected one, moved as little as possible.
    func window(_ count: Int) -> Range<Int> {
        let selected = min(self.selected, max(0, count - 1))
        var first = min(self.first, max(0, count - viewport))
        if selected < first { first = selected }
        if selected >= first + viewport { first = selected - viewport + 1 }
        return first..<min(count, first + viewport)
    }
}

public func rememberListState(file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> ListState {
    remember(file: file, line: line, column: column) { ListState() }
}

/// Rows of one line each, as many as fit, with `❯` before the selected one and `▲` `▼` at the right edge when there is more above or below.
final class ListLayout: Layout {
    var state: ListState?
    var count = 0, first = 0, selected = 0
    private var scrolls = false

    override func measure(_ node: Node, _ c: Constraints) -> Size {
        let rows = c.maxHeight < unbounded ? max(1, c.maxHeight) : max(1, count)
        // What fits is only known here. It is state, so the list is composed again with the right rows when it changed.
        if let state, state.viewport != rows { state.viewport = rows }
        scrolls = count > rows
        let width = max(0, c.maxWidth - 2 - (scrolls ? 1 : 0))
        var y = 0, widest = 0
        for child in node.shown {
            let size = child.measure(Constraints(minWidth: 0, maxWidth: width, minHeight: 0, maxHeight: 1))
            child.x = 2; child.y = y
            if y >= rows { child.y = unbounded }      // composed for a taller list than there is now: off screen until the next frame
            y += 1; widest = max(widest, size.width)
        }
        return Size(width: c.maxWidth < unbounded ? c.maxWidth : widest + 3, height: min(rows, max(1, y)))
    }

    override func draw(_ node: Node, _ canvas: inout Canvas, _ x: Int, _ y: Int) {
        let row = selected - first
        if count > 0, row >= 0, row < node.size.height { canvas.write("❯", x, y + row, foreground: .cyan, style: .bold) }
        guard scrolls, node.size.width > 0 else { return }
        if first > 0 { canvas.write("▲", x + node.size.width - 1, y, style: .dim) }
        if first + node.size.height < count { canvas.write("▼", x + node.size.width - 1, y + node.size.height - 1, style: .dim) }
    }
}

/// A list that keeps one row selected and scrolls to keep it on screen. Only the rows that fit are composed, so a long list costs no more than a
/// short one. Rows are one line high. The keys are the caller's to route: `state.handle(key, count:)`.
///
///     let list = rememberListState()
///     SelectableList(movies, id: \.id, state: list, modifier: .weight(1)) { movie, isSelected in Text(movie.title, maxLines: 1) }
@Composable
public func SelectableList<Item, ID: Hashable>(_ items: [Item], id: KeyPath<Item, ID>, state: ListState, modifier: Modifier = Modifier(),
                                               row: @escaping (Item, Bool) -> Void) {
    let window = state.window(items.count)
    let selected = min(state.selected, max(0, items.count - 1))
    // The window that was shown is where the next one starts from.
    SideEffect { state.first = window.lowerBound }
    ComposeNode(factory: { Node(ListLayout()) }, update: {
        $0.set(modifier) { node, value in node.modifier = value }
        $0.reconcile { node in
            let layout = node.layout as! ListLayout
            layout.state = state; layout.count = items.count; layout.first = window.lowerBound; layout.selected = selected
            node.invalidate()
        }
    }, content: {
        for index in window {
            key(items[index][keyPath: id]) { Box { row(items[index], index == selected) } }
        }
    })
}

// MARK: - Panel

/// A box with a line around it and a title in the line. Give it a weight or a width to place it beside another:
///
///     Row(Modifier.fillMaxSize()) {
///         Panel("Results", modifier: .weight(1).fillMaxHeight()) { ... }
///         Panel("Details", modifier: .weight(2).fillMaxHeight()) { ... }
///     }
@Composable
public func Panel(_ title: String? = nil, modifier: Modifier = Modifier(), style: BorderStyle = .rounded, color: Color? = nil, content: @escaping () -> Void) {
    Box(modifier.border(style, color: color, title: title), content: content)
}

// MARK: - Scrolling, dialogs, Back

/// How far a scrolled content is moved up. `offset` is state: a composable that reads it is up to date.
public final class ScrollState {
    private let offsetStore = mutableStateOf(0)
    /// The content's height and the room it has, known after a layout.
    public private(set) var content = 0, viewport = 1
    var drawnOffset = 0

    public init() {}
    public var offset: Int { get { offsetStore.value } set { let next = max(0, newValue); if offsetStore.value != next { offsetStore.value = next } } }
    public var canScroll: Bool { content > viewport }

    func measured(content: Int, viewport: Int, shown: Int) {
        self.content = content; self.viewport = viewport
        drawnOffset = min(shown, max(0, content - viewport))
    }

    /// PageUp and PageDown move by a page, Home and End to the ends; with `arrows` Up and Down move by a line. True when the key was used.
    @discardableResult public func handle(_ key: Key, arrows: Bool = false) -> Bool {
        let last = max(0, content - viewport), now = min(offset, last)
        switch key {
        case .pageUp: offset = max(0, now - max(1, viewport - 1))
        case .pageDown: offset = min(last, now + max(1, viewport - 1))
        case .home: offset = 0
        case .end: offset = last
        case .up where arrows: offset = max(0, now - 1)
        case .down where arrows: offset = min(last, now + 1)
        default: return false
        }
        return true
    }
}

public func rememberScrollState(file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> ScrollState {
    remember(file: file, line: line, column: column) { ScrollState() }
}

/// Escape calls `onBack` instead of ending the program, while this is on screen and `enabled`. Of several, the one written last is asked:
/// the screen or the dialog on top. Compose's name.
public func BackHandler(enabled: Bool = true, onBack: @escaping () -> Void) {
    Box(Modifier().adding(.back(enabled: enabled, action: onBack)))
}

/// A box over the middle of whatever is drawn before it in the same `Box`. What is under it stays on screen around it.
/// Give a text field in it `Modifier.focusedWhenShown()` so that typing goes there.
///
///     Box(Modifier.fillMaxSize()) {
///         Screen()
///         if asking { Dialog("Enter the PIN") { TextField(pin, onValueChange: { pin = $0 }, modifier: .focusedWhenShown(), mask: "•") } }
///     }
@Composable
public func Dialog(_ title: String? = nil, modifier: Modifier = Modifier(), style: BorderStyle = .double, color: Color? = nil, content: @escaping () -> Void) {
    Box(Modifier.fillMaxSize(), horizontal: .center, vertical: .center) {
        Box(modifier.opaque().border(style, color: color, title: title).padding(horizontal: 1), content: content)
    }
}
