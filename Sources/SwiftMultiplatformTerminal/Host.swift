// The composition with its tree, turned into frames of cells: the part that a real terminal and a test share.
import SwiftMultiplatformRuntime
import Dispatch

/// What app code reaches the terminal through: permanent lines, the exit code, commands.
public final class Terminal {
    weak var host: TerminalHost?
    /// The one that runs now, for `log` outside of composition.
    public internal(set) nonisolated(unsafe) static var current: Terminal?

    /// What the process ends with. Until the tool sets one it is its jobs' result: 1 while one of them has failed, else 0.
    public var exitCode: Int32 {
        get { chosenCode ?? (failedJobs > 0 ? 1 : 0) }
        set { chosenCode = newValue }
    }
    private var chosenCode: Int32?
    private let columnStore = mutableStateOf(80)
    private let rowStore = mutableStateOf(24)
    /// The terminal's height, as state like `columns`.
    public internal(set) var rows: Int { get { rowStore.value } set { if rowStore.value != newValue { rowStore.value = newValue } } }
    /// The terminal's width. Reading it in a composable recomposes when the window is resized: a tool can show less in a narrow one.
    public internal(set) var columns: Int { get { columnStore.value } set { if columnStore.value != newValue { columnStore.value = newValue } } }
    var failedJobs = 0
    /// False when the output is a pipe or a file: then there are no keys and nothing is redrawn.
    public internal(set) var isInteractive = true
    /// True: Ctrl-C is first offered to the app's key handlers, and ends the program only when none takes it. For an app with
    /// something to lose, such as unsaved text. A signal from outside ends the program as ever.
    public var handlesControlC = false
    /// Runs commands; a test puts a fake one here.
    public var commands: CommandRunner = SystemCommandRunner()

    /// Ends the program after one last frame, with `code` or the exit code set before.
    public func exit(_ code: Int32? = nil) {
        if let code { exitCode = code }
        host?.end()
    }
    /// One permanent line above the live area: printed once, then it scrolls away with the rest of the terminal.
    public func log(_ text: String, color: Color? = nil, style: TextStyle = []) { host?.log(text, color, style) }
    /// Ends with code 1, after an optional last permanent line.
    public func fail(_ message: String? = nil) {
        if let message { log(message, color: .red) }
        exit(1)
    }
    /// Ends with a code of the tool's own.
    public func finish(code: Int32) { exit(code) }
    /// The tool's result, on standard output: what `x=$(tool)` receives. When standard output is the terminal itself it becomes a permanent line.
    public func emit(_ text: String) {
        if emitsToStandardOutput { writeStandardOutput(text + "\n") } else { log(text) }
    }
    var emitsToStandardOutput = false
    /// Milliseconds since the start. A test moves this clock by hand.
    public var milliseconds: Int { Int((host?.now() ?? 0) / 1_000_000) }
    /// Without a terminal: prints what is on screen now as plain text. With one it does nothing.
    public func printSnapshot() { host?.onSnapshot?() }

    /// Work to finish after the last frame and before the process ends, however it ends (the app's own end, Escape, Ctrl-C, a signal): closing
    /// what the app started, sending a last message. The terminal is the user's again by then. It gets a few seconds.
    public func beforeExit(_ work: @escaping () async -> Void) { exitWork.append(work) }
    var exitWork: [() async -> Void] = []

    /// True while the screen is another program's: see `lendScreen`.
    public private(set) var isScreenLent = false
    /// Leaves the screen to a program the app started, one that draws on the same terminal (a video player, an editor): from the next
    /// frame nothing is drawn. Keys still come to the app, its effects still run, and what it would show keeps up with its state.
    public func lendScreen() {
        guard !isScreenLent else { return }
        isScreenLent = true
        host?.onWake?()
    }
    /// The screen is the app's again: it is set up as at the start and drawn whole, at the size it has now. Call it when the other
    /// program has ended, or it draws over the app.
    public func takeBackScreen() {
        guard isScreenLent else { return }
        isScreenLent = false
        host?.onWake?()
    }

    /// Work that keeps the program running: jobs and probes count themselves. The program ends when there is none left
    /// and nothing on screen takes keys.
    public private(set) var work = 0
    public func beginWork() { work += 1 }
    public func endWork() { work = max(0, work - 1); host?.onWake?() }
    /// Counts `body` as work, for an effect of the app's own.
    public func work<T>(_ body: () async -> T) async -> T { beginWork(); defer { endWork() }; return await body() }
}

public let LocalTerminal = staticCompositionLocalOf { Terminal.current ?? Terminal() }

/// The tool's result on standard output, from anywhere on the main thread.
public func emit(_ text: String) { Terminal.current?.emit(text) }

/// A permanent line, from anywhere on the main thread.
public func log(_ text: String, color: Color? = nil, style: TextStyle = []) { Terminal.current?.log(text, color: color, style: style) }

final class TerminalHost: ViewModelStoreOwner {
    let terminal = Terminal()
    /// `viewModel { }` anywhere in the content keeps its model here, until the program ends.
    let viewModelStore = ViewModelStore()
    let root = Node(BoxLayout())
    let recomposer = Recomposer()
    private var composition: Composition!
    private(set) var columns: Int, rows: Int
    let fullscreen: Bool
    private var dirty = true
    private weak var focused: Node?
    /// Permanent lines not yet shown.
    private(set) var pendingLog: [Settled] = []
    /// `line` is a permanent line as it was given: a file gets it whole, whatever the width.
    struct Settled { var canvas: Canvas; var meaning: Meaning?; var line: String? }
    /// Keys that end the program when nobody used them.
    var quitKeys: Set<Key> = []
    private var idleFrames = 0
    private(set) var ended = false
    /// A frame is wanted; the program has ended; a snapshot was asked for.
    var onWake: (() -> Void)?, onEnd: (() -> Void)?, onSnapshot: (() -> Void)?
    var now: () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds) }
    private let started = Int64(DispatchTime.now().uptimeNanoseconds)

    init(columns: Int, rows: Int, fullscreen: Bool = false, interactive: Bool = true, virtualClock: (() -> Int64)? = nil, content: @escaping () -> Void) {
        self.columns = max(1, columns); self.rows = max(1, rows); self.fullscreen = fullscreen
        terminal.columns = self.columns; terminal.rows = self.rows
        terminal.host = self; terminal.isInteractive = interactive
        Terminal.current = terminal
        if let virtualClock {
            now = virtualClock
            recomposer.frameClock.isVirtual = true
            recomposer.frameClock.virtualNanos = virtualClock
        } else {
            let started = started
            now = { Int64(DispatchTime.now().uptimeNanoseconds) - started }
        }
        root.onInvalidate = { [weak self] in self?.dirty = true; self?.onWake?() }
        recomposer.onFrameRequested = { [weak self] in self?.onWake?() }
        composition = Composition(rootNode: root, applier: NodeApplier(root: root), recomposer: recomposer)
        let terminal = terminal
        composition.setContent { CompositionLocalProvider(LocalTerminal.provides(terminal), LocalViewModelStoreOwner.provides(self), content: content) }
    }

    func resize(columns: Int, rows: Int) {
        self.columns = max(1, columns); self.rows = max(1, rows); dirty = true
        terminal.columns = self.columns; terminal.rows = self.rows
        onWake?()
    }

    /// True when a frame would do something: state changed, an animation waits, or the tree changed.
    var wantsFrame: Bool { dirty || recomposer.hasPendingWork || recomposer.frameClock.hasAwaiters || !pendingLog.isEmpty }
    var animates: Bool { recomposer.frameClock.hasAwaiters }

    /// Composes what changed and draws it. nil when nothing changed since the last frame.
    func frame() -> Canvas? {
        Snapshot.sendApplyNotifications()
        recomposer.frameClock.sendFrame(now())
        if recomposer.performRecompose() { dirty = true }
        endWhenIdle()
        guard dirty else { return nil }
        dirty = false
        if !fullscreen { settle(root) }
        let canvas = draw(root, columns: columns, maxRows: fullscreen ? rows : max(1, rows - 1), fill: fullscreen)
        if moveFocusIfLost() { dirty = true; onWake?() }
        return canvas
    }

    private func draw(_ node: Node, columns: Int, maxRows: Int, fill: Bool) -> Canvas {
        let size = node.measure(fill ? Constraints(minWidth: columns, maxWidth: columns, minHeight: maxRows, maxHeight: maxRows)
                                     : Constraints(minWidth: 0, maxWidth: columns, minHeight: 0, maxHeight: unbounded))
        var canvas = Canvas(width: columns, height: min(size.height, maxRows))
        node.draw(&canvas, 0, 0, focused: focused)
        return canvas
    }

    // MARK: Settling

    /// A node that has settled is drawn one last time, on its own, and from then on it is scrollback: it leaves the live area.
    private func settle(_ node: Node) {
        for child in node.children where !child.printed {
            if child.modifier.settles {
                pendingLog.append(Settled(canvas: draw(child, columns: columns, maxRows: unbounded, fill: false), meaning: child.modifier.meaning))
                child.printed = true
            } else { settle(child) }
        }
    }
    func log(_ text: String, _ color: Color?, _ style: TextStyle) {
        let lines = wrapText(text, width: columns, overflow: .clip)
        var canvas = Canvas(width: columns, height: lines.count)
        for (i, line) in lines.enumerated() { canvas.write(line, 0, i, foreground: color, style: style) }
        pendingLog.append(Settled(canvas: canvas, meaning: nil, line: text))
        onWake?()
    }
    func takeLog() -> [Settled] { defer { pendingLog = [] }; return pendingLog }

    // MARK: Keys and focus

    /// The shortcuts declared on screen, in the order they were written.
    var shortcuts: [(key: Key, label: String, enabled: Bool, action: () -> Void)] {
        var found: [(key: Key, label: String, enabled: Bool, action: () -> Void)] = []
        func walk(_ n: Node) { if n.printed { return }; if let s = n.modifier.shortcut { found.append(s) }; for c in n.children { walk(c) } }
        walk(root)
        return found
    }
    /// What the footer says: every shortcut that can be used now, then the keys that end the program.
    var keyHints: String {
        guard terminal.isInteractive else { return "" }      // nobody to press them
        var parts = shortcuts.filter(\.enabled).map { "\($0.key.hint) \($0.label)" }
        for case let .character(c) in quitKeys.sorted(by: { "\($0)" < "\($1)" }) { parts.append("\(c) quit") }
        if !parts.isEmpty, !parts.contains(where: { $0.hasSuffix(" quit") }) { parts.append(backHandlers.contains(where: \.enabled) ? "esc back" : "esc quit") }
        return parts.joined(separator: " · ")
    }
    private var backHandlers: [(enabled: Bool, action: () -> Void)] {
        var found: [(enabled: Bool, action: () -> Void)] = []
        func walk(_ n: Node) { if n.printed { return }; if let b = n.modifier.back { found.append(b) }; for c in n.children { walk(c) } }
        walk(root)
        return found
    }
    private var targets: [Node] { var list: [Node] = []; root.focusTargets(into: &list); return list }
    private var hasKeyTargets: Bool {
        if !quitKeys.isEmpty { return true }
        func any(_ n: Node) -> Bool { !n.printed && (n.modifier.elements.contains { if case .key = $0 { true } else { false } } || n.modifier.isFocusTarget || n.modifier.shortcut?.enabled == true || n.modifier.back?.enabled == true || n.children.contains(where: any)) }
        return any(root)
    }
    private func focus(_ node: Node?) {
        guard node !== focused else { return }
        let old = focused
        focused = node; dirty = true
        for (n, on) in [(old, false), (node, true)] { for case let .focusChanged(f) in n?.modifier.elements ?? [] { f(on) } }
    }
    /// The focus goes to the first node that takes it when nothing has it, or what had it is gone.
    private func moveFocusIfLost() -> Bool {
        // A node that asks for the focus gets it once, when it appears.
        if let wants = targets.last(where: { $0.modifier.wantsFocus && !$0.tookFocus }) {
            for node in targets where node.modifier.wantsFocus { node.tookFocus = true }
            if wants !== focused { focus(wants); return true }
        }
        if let f = focused, f.isUnder(root), f.modifier.isFocusTarget { return false }
        let first = targets.first
        if first == nil && focused == nil { return false }
        focus(first)
        return true
    }
    private func moveFocus(_ key: Key) -> Bool {
        let list = targets
        guard !list.isEmpty else { return false }
        guard let f = focused, let at = list.firstIndex(where: { $0 === f }) else { focus(list[0]); return true }
        switch key {
        case .tab: focus(list[(at + 1) % list.count]); return true
        case .backTab: focus(list[(at + list.count - 1) % list.count]); return true
        default:
            // The nearest one that lies in the arrow's direction.
            let from = f.drawn
            func middle(_ r: Rect) -> (Int, Int) { (r.x * 2 + r.width, r.y * 2 + r.height) }
            let (fx, fy) = middle(from)
            var best: (Node, Int)?
            for n in list where n !== f {
                let (x, y) = middle(n.drawn), dx = x - fx, dy = (y - fy) * 2      // a row is about two columns tall
                let ahead = key == .down ? dy > 0 && n.drawn.y >= from.bottom : key == .up ? dy < 0 && n.drawn.bottom <= from.y
                    : key == .right ? dx > 0 && n.drawn.x >= from.right : dx < 0 && n.drawn.right <= from.x
                guard ahead else { continue }
                let distance = key == .up || key == .down ? abs(dy) + abs(dx) * 2 : abs(dx) + abs(dy) * 2
                if best == nil || distance < best!.1 { best = (n, distance) }
            }
            guard let best else { return false }
            focus(best.0); return true
        }
    }

    /// A key from the terminal: to the focused node and up through its parents, then to the focus, then Escape ends the program.
    func send(_ key: Key) {
        guard !ended else { return }
        if key == .control("c"), !terminal.handlesControlC { interrupt(); return }
        if !offer(key) {
            // Shift with a key that nobody takes is the key alone.
            var plain = key
            if case let .shift(inner) = key { plain = inner }
            if plain == key || !offer(plain) {
                switch plain {
                case .tab, .backTab, .up, .down, .left, .right: _ = moveFocus(plain)
                case .escape: end()
                case .control("c"): interrupt(); return
                default: if quitKeys.contains(plain) { end() }
                }
            }
        }
        Snapshot.sendApplyNotifications()
        onWake?()
    }

    /// True when a key handler, a Back handler or a shortcut took the key.
    private func offer(_ key: Key) -> Bool {
        let event = KeyEvent(key)
        var path: [Node] = []
        if let f = focused { var n: Node? = f; while let m = n { path.append(m); n = m.parent } }
        else {      // nothing has the focus: whoever listens, the innermost first
            func collect(_ n: Node) { for c in n.children { collect(c) }; path.append(n) }
            collect(root)
        }
        for node in path {
            for element in node.modifier.elements.reversed() {
                if case let .key(handler) = element, handler(event) { return true }
                if case let .clickable(action) = element, key == .enter || key == .character(" ") { action(); return true }
            }
        }
        // Escape is Back where the app says so: the handler written last, which is the screen or dialog on top.
        if key == .escape, let back = backHandlers.last(where: \.enabled) { back.action(); return true }
        if let hit = shortcuts.first(where: { $0.key == key && $0.enabled }) { hit.action(); return true }
        return false
    }

    // MARK: The end

    /// Ctrl-C or a signal: what the app started is stopped first.
    func interrupt(code: Int32 = 130) {
        ChildProcesses.terminateAll()
        terminal.exitCode = code
        end()
    }
    func end() {
        guard !ended else { return }
        ended = true
        dirty = true
        onEnd?()
    }
    /// No work left and nothing on screen that takes keys (without a terminal nothing does): the program is done.
    /// Two frames in a row must say so, which gives a job that was waiting for another the time to begin.
    private func endWhenIdle() {
        guard !ended else { return }
        if terminal.work == 0, !recomposer.hasPendingWork, !terminal.isInteractive || !hasKeyTargets {
            idleFrames += 1
            if idleFrames >= 2 { end() } else { onWake?() }
        } else { idleFrames = 0 }
    }
    func dispose() { viewModelStore.clear(); composition.dispose(); recomposer.cancel(); if Terminal.current === terminal { Terminal.current = nil } }
}
