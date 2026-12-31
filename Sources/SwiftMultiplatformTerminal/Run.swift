// The entry: one call that runs the content until its work is done or the user ends it.
import SwiftMultiplatformRuntime
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import ucrt
#endif

public enum TerminalMode: Sendable {
    /// Live in the terminal when standard output is one; plain text when it is a pipe or a file.
    case automatic
    /// Live on the controlling terminal even when standard output goes elsewhere: the app's own `print` is then free for a result,
    /// as in `choice=$(tool)`.
    case terminal
    /// Plain text on standard output, no keys: what has settled, line by line, and what is on screen at the end.
    case plain
    /// As `plain`, but each settled node as a line of JSON made from its meaning, for another program to read.
    case events
}

/// Runs `content` and ends the process with the exit code the app set.
///
/// By default the app is drawn below the prompt and its last frame stays there. With `fullscreen` it takes the whole terminal
/// and leaves nothing behind. Call it from `main.swift`: `runTerminal { App() }`.
public func runTerminal(fullscreen: Bool = false, mode: TerminalMode = .automatic, quitOn: Character? = nil, _ content: @escaping () -> Void) -> Never {
    Task { @MainActor in exit(await terminalApp(fullscreen: fullscreen, mode: mode, quitOn: quitOn, content)) }
    // Not dispatchMain(): that hands the main queue to another thread, and the runtime delivers state changes on the main thread only.
    runMainQueueForever()
}

/// Runs until the end and returns the exit code. The main queue must be served by the main thread while it runs.
@MainActor
func terminalApp(fullscreen: Bool = false, mode: TerminalMode = .automatic, quitOn: Character? = nil, _ content: @escaping () -> Void) async -> Int32 {
    let mode = ToolFlags.events ? TerminalMode.events : ToolFlags.plain ? .plain : mode
    let live = mode == .terminal || (mode == .automatic && standardOutputIsTerminal())
    let code: Int32
    if live, let session = openTerminalSession() {
        code = await withCheckedContinuation { LiveRunner(session, fullscreen: fullscreen, quitOn: quitOn, content: content, done: $0).start() }
    } else {
        code = await withCheckedContinuation { PlainRunner(events: mode == .events, content: content, done: $0).start() }
    }
    await ExitWork.finish()
    return code
}

/// What the app asked to have done before the process ends (`Terminal.beforeExit`), handed over by the runner as it finishes.
@MainActor
enum ExitWork {
    /// All of it gets this long together: a program that was told to end does end.
    static var limit: Duration = .seconds(8)
    static var pending: [() async -> Void] = []

    /// After the work, whether it was finished or not: the terminal goes back to the user, when that had to wait.
    static var last: (() -> Void)?

    static func finish() async {
        let work = pending
        pending = []
        defer {
            last?()
            last = nil
        }
        guard !work.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in for each in work { await each() } }
            group.addTask { try? await Task.sleep(for: limit) }
            await group.next()
            group.cancelAll()
        }
    }
}

/// A real terminal: frames when something changed, at most sixty a second, and nothing at all in between.
final class LiveRunner {
    private let session: TerminalSession, host: TerminalHost, renderer: Renderer
    private var parser = KeyParser()
    private var scheduled = false, repaint = false, lastFrame: UInt64 = 0, last = Canvas(width: 0, height: 0)
    private var done: CheckedContinuation<Int32, Never>?
    /// Kept alive until the end.
    private var keep: LiveRunner?

    init(_ session: TerminalSession, fullscreen: Bool, quitOn: Character?, content: @escaping () -> Void, done: CheckedContinuation<Int32, Never>) {
        self.session = session; self.done = done
        let size = session.size
        renderer = Renderer(depth: ToolFlags.noColor ? .none : .detect(environmentValue), fullscreen: fullscreen) { [session] in session.write($0) }
        host = TerminalHost(columns: size.columns, rows: size.rows, fullscreen: fullscreen, content: content)
        if let quitOn { host.quitKeys = [.character(quitOn)] }
        host.terminal.emitsToStandardOutput = !standardOutputIsTerminal()
    }

    func start() {
        keep = self
        host.onWake = { [unowned self] in schedule() }
        host.onEnd = { [unowned self] in finish() }
        // Weak: a closed terminal is told twice (the hang-up signal, and the read that ends), and the second comes after the end.
        session.start(fullscreen: host.fullscreen) { [weak self] in self?.handle($0) }
        frame()
    }

    private func handle(_ event: SessionEvent) {
        // Ended, with only the last work to wait for: nothing listens any more.
        guard done != nil else { return }
        switch event {
        case let .input(bytes):
            for key in parser.take(bytes) { host.send(key) }
            // A lone Escape byte is the key when nothing follows it soon.
            if parser.isWaiting {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30)) { [weak self] in
                    guard let self else { return }
                    for key in self.parser.flush() { self.host.send(key) }
                }
            }
        case .resize:
            let size = session.size
            repaint = true
            host.resize(columns: size.columns, rows: size.rows)
        case let .terminate(signal): host.interrupt(code: 128 + signal)
        }
    }

    private func schedule() {
        guard !scheduled, done != nil else { return }
        scheduled = true
        let now = DispatchTime.now().uptimeNanoseconds, due = lastFrame + 16_000_000
        DispatchQueue.main.asyncAfter(deadline: .now() + .nanoseconds(Int(due > now ? due - now : 0))) { [weak self] in
            self?.scheduled = false
            self?.frame()
        }
    }

    private func frame() {
        guard done != nil else { return }
        lastFrame = DispatchTime.now().uptimeNanoseconds
        let canvas = host.frame()
        // The program can end inside that frame (its work was done): the last frame is drawn by then, and nothing may follow it.
        guard done != nil else { return }
        if let canvas { last = canvas }
        // Lent to another program: the app goes on, and nothing of it is written. Permanent lines wait.
        if host.terminal.isScreenLent {
            renderer.lend()
        } else {
            renderer.takeBack()
            let log = host.takeLog()
            renderer.render(last, log: log.map(\.canvas), repaint: repaint)
            repaint = false
        }
        if host.animates || host.wantsFrame { schedule() }
    }

    private func finish() {
        guard let done else { return }
        frame()
        self.done = nil
        // Lent to another program that still draws: the terminal is given back to the user only when the app's last work, which
        // closes that program, is done. Else its last frames would land on the user's own screen.
        let lent = host.terminal.isScreenLent
        if !lent {
            renderer.finish()
            session.stop()
        }
        let code = host.terminal.exitCode
        // After the composition is gone: what its effects asked for as they left is part of the work.
        let exitWork = host.terminal.exitWork
        host.dispose()
        let session = session
        MainActor.assumeIsolated {
            ExitWork.pending = exitWork
            ExitWork.last = lent ? { session.stop() } : nil
        }
        done.resume(returning: code)
        keep = nil
    }
}

/// No terminal: every permanent line once as it comes, and what is on screen at the end. No escape codes, no keys.
final class PlainRunner {
    private let host: TerminalHost
    private var scheduled = false, last = Canvas(width: 0, height: 0)
    private var done: CheckedContinuation<Int32, Never>?
    private var keep: PlainRunner?
    private let events: Bool

    init(events: Bool, content: @escaping () -> Void, done: CheckedContinuation<Int32, Never>) {
        self.done = done; self.events = events
        let columns = environmentValue("COLUMNS").flatMap { Int($0) } ?? 80
        host = TerminalHost(columns: columns, rows: unbounded, interactive: false, content: content)
        host.terminal.emitsToStandardOutput = true
    }

    func start() {
        keep = self
        host.onWake = { [unowned self] in schedule() }
        host.onEnd = { [unowned self] in finish() }
        host.onSnapshot = { [unowned self] in frame(); if !events { print(last) } }
        watchSignals([2, 15]) { [weak self] in self?.host.interrupt(code: 128 + $0) }
        frame()
    }
    private func print(_ canvas: Canvas) { if canvas.height > 0 { writeStandardOutput(canvas.text + "\n") } }
    private func schedule() {
        guard !scheduled, done != nil else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in self?.scheduled = false; self?.frame() }
    }
    private func frame() {
        guard done != nil else { return }
        if let canvas = host.frame() { last = canvas }
        for entry in host.takeLog() { writeStandardOutput(plainText(entry, events: events)) }
        if host.wantsFrame { schedule() }
    }
    private func finish() {
        guard let done else { return }
        frame()
        self.done = nil
        if !events { print(last) }
        let code = host.terminal.exitCode
        // After the composition is gone: what its effects asked for as they left is part of the work.
        let exitWork = host.terminal.exitWork
        host.dispose()
        MainActor.assumeIsolated { ExitWork.pending = exitWork }
        done.resume(returning: code)
        keep = nil
    }
}

/// A settled node without a terminal: its meaning as a line, or as JSON; what has no meaning, as the text it would have shown.
func plainText(_ entry: TerminalHost.Settled, events: Bool) -> String {
    if events { return (entry.meaning ?? Meaning(role: "log", label: entry.line ?? entry.canvas.text)).json + "\n" }
    if let meaning = entry.meaning { return meaning.plainLine + "\n" }
    if let line = entry.line { return line + "\n" }
    return entry.canvas.height > 0 ? entry.canvas.text + "\n" : ""
}
