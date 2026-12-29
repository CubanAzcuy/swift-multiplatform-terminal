// The composition with its tree, turned into frames of cells: the part that a real terminal and a test share.
import SwiftMultiplatformRuntime
import Dispatch

/// What app code reaches the terminal through: permanent lines, the exit code, commands.
public final class Terminal {
    weak var host: TerminalHost?
    /// The one that runs now, for `log` outside of composition.
    public internal(set) nonisolated(unsafe) static var current: Terminal?

    /// What the process ends with, for the shell's `$?`.
    public var exitCode: Int32 = 0
    /// False when the output is a pipe or a file: then there are no keys and nothing is redrawn.
    public internal(set) var isInteractive = true
    /// Runs commands; a test puts a fake one here.
    public var commands: CommandRunner = SystemCommandRunner()

    /// Ends the program after one last frame, with `code` or the exit code set before.
    public func exit(_ code: Int32? = nil) {
        if let code { exitCode = code }
        host?.end()
    }
    /// One permanent line above the live area: printed once, then it scrolls away with the rest of the terminal.
    public func log(_ text: String, color: Color? = nil, style: TextStyle = []) { host?.log { Text(text, color: color, style: style) } }
    /// The same for any content, drawn once at the terminal's width.
    public func log(_ content: @escaping () -> Void) { host?.log(content) }
    /// Milliseconds since the start. A test moves this clock by hand.
    public var milliseconds: Int { Int((host?.now() ?? 0) / 1_000_000) }
    /// Without a terminal: prints what is on screen now as plain text. With one it does nothing.
    public func printSnapshot() { host?.onSnapshot?() }
}

public let LocalTerminal = staticCompositionLocalOf { Terminal.current ?? Terminal() }

/// A permanent line, from anywhere on the main thread.
public func log(_ text: String, color: Color? = nil, style: TextStyle = []) { Terminal.current?.log(text, color: color, style: style) }

final class TerminalHost {
    let terminal = Terminal()
    let root = Node(BoxLayout())
    let recomposer = Recomposer()
    private var composition: Composition!
    private(set) var columns: Int, rows: Int
    let fullscreen: Bool
    private var dirty = true
    private weak var focused: Node?
    /// Permanent lines not yet shown.
    private(set) var pendingLog: [Canvas] = []
    private(set) var ended = false
    /// Once nothing on screen takes keys, the program ends when its effects do.
    private var closing = false
    /// A frame is wanted; the program has ended; a snapshot was asked for.
    var onWake: (() -> Void)?, onEnd: (() -> Void)?, onSnapshot: (() -> Void)?
    var now: () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds) }
    private let started = Int64(DispatchTime.now().uptimeNanoseconds)

    init(columns: Int, rows: Int, fullscreen: Bool = false, interactive: Bool = true, virtualClock: (() -> Int64)? = nil, content: @escaping () -> Void) {
        self.columns = max(1, columns); self.rows = max(1, rows); self.fullscreen = fullscreen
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
        composition.setContent { CompositionLocalProvider(LocalTerminal.provides(terminal), content: content) }
    }

    func resize(columns: Int, rows: Int) {
        self.columns = max(1, columns); self.rows = max(1, rows); dirty = true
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
        guard dirty else { return nil }
        dirty = false
        let canvas = draw(root, columns: columns, maxRows: fullscreen ? rows : max(1, rows - 1), fill: fullscreen)
        if moveFocusIfLost() { dirty = true; onWake?() }
        finishWhenIdle()
        return canvas
    }

    private func draw(_ node: Node, columns: Int, maxRows: Int, fill: Bool) -> Canvas {
        let size = node.measure(fill ? Constraints(minWidth: columns, maxWidth: columns, minHeight: maxRows, maxHeight: maxRows)
                                     : Constraints(minWidth: 0, maxWidth: columns, minHeight: 0, maxHeight: unbounded))
        var canvas = Canvas(width: columns, height: min(size.height, maxRows))
        node.draw(&canvas, 0, 0, focused: focused)
        return canvas
    }

    // MARK: Permanent lines

    func log(_ content: @escaping () -> Void) {
        let top = Node(BoxLayout())
        let once = Composition(rootNode: top, applier: NodeApplier(root: top), recomposer: recomposer)
        let terminal = terminal
        once.setContent { CompositionLocalProvider(LocalTerminal.provides(terminal), content: content) }
        pendingLog.append(draw(top, columns: columns, maxRows: unbounded, fill: false))
        once.dispose()
        onWake?()
    }
    func takeLog() -> [Canvas] { defer { pendingLog = [] }; return pendingLog }

    // MARK: Keys and focus

    private var targets: [Node] { var list: [Node] = []; root.focusTargets(into: &list); return list }
    private var hasKeyTargets: Bool {
        func any(_ n: Node) -> Bool { n.modifier.elements.contains { if case .key = $0 { true } else { false } } || n.modifier.isFocusTarget || n.children.contains(where: any) }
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
        if key == .control("c") { interrupt(); return }
        let event = KeyEvent(key)
        var path: [Node] = []
        if let f = focused { var n: Node? = f; while let m = n { path.append(m); n = m.parent } }
        else {      // nothing has the focus: whoever listens, the innermost first
            func collect(_ n: Node) { for c in n.children { collect(c) }; path.append(n) }
            collect(root)
        }
        var used = false
        search: for node in path {
            for element in node.modifier.elements.reversed() {
                if case let .key(handler) = element, handler(event) { used = true; break search }
                if case let .clickable(action) = element, key == .enter || key == .character(" ") { action(); used = true; break search }
            }
        }
        if !used {
            switch key {
            case .tab, .backTab, .up, .down, .left, .right: _ = moveFocus(key)
            case .escape: end()
            default: break
            }
        }
        Snapshot.sendApplyNotifications()
        onWake?()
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
    /// Nothing on screen takes keys: the program ends when the effects have ended. Without a terminal that is so from the start.
    private func finishWhenIdle() {
        guard !closing, !ended, !terminal.isInteractive || !hasKeyTargets else { return }
        closing = true
        recomposer.close()
        Task { @MainActor [weak self] in
            await self?.recomposer.join()
            self?.end()
        }
    }
    func dispose() { composition.dispose(); recomposer.cancel(); if Terminal.current === terminal { Terminal.current = nil } }
}
