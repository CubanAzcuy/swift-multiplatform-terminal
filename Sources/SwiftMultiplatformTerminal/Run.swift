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
    /// Plain text on standard output, no keys.
    case plain
}

/// Runs `content` and ends the process with the exit code the app set.
///
/// By default the app is drawn below the prompt and its last frame stays there. With `fullscreen` it takes the whole terminal
/// and leaves nothing behind. Call it from `main.swift`: `runTerminal { App() }`.
public func runTerminal(fullscreen: Bool = false, mode: TerminalMode = .automatic, _ content: @escaping () -> Void) -> Never {
    Task { @MainActor in exit(await terminalApp(fullscreen: fullscreen, mode: mode, content)) }
    dispatchMain()
}

/// The same for a program that has an `async` main of its own. Returns the exit code.
@MainActor
public func terminalApp(fullscreen: Bool = false, mode: TerminalMode = .automatic, _ content: @escaping () -> Void) async -> Int32 {
    let live = mode == .terminal || (mode == .automatic && standardOutputIsTerminal())
    if live, let session = openTerminalSession() {
        return await withCheckedContinuation { LiveRunner(session, fullscreen: fullscreen, content: content, done: $0).start() }
    }
    return await withCheckedContinuation { PlainRunner(content: content, done: $0).start() }
}

/// A real terminal: frames when something changed, at most sixty a second, and nothing at all in between.
final class LiveRunner {
    private let session: TerminalSession, host: TerminalHost, renderer: Renderer
    private var parser = KeyParser()
    private var scheduled = false, repaint = false, lastFrame: UInt64 = 0, last = Canvas(width: 0, height: 0)
    private var done: CheckedContinuation<Int32, Never>?
    /// Kept alive until the end.
    private var keep: LiveRunner?

    init(_ session: TerminalSession, fullscreen: Bool, content: @escaping () -> Void, done: CheckedContinuation<Int32, Never>) {
        self.session = session; self.done = done
        let size = session.size
        renderer = Renderer(depth: .detect(environmentValue), fullscreen: fullscreen) { [session] in session.write($0) }
        host = TerminalHost(columns: size.columns, rows: size.rows, fullscreen: fullscreen, content: content)
    }

    func start() {
        keep = self
        host.onWake = { [unowned self] in schedule() }
        host.onEnd = { [unowned self] in finish() }
        session.start(fullscreen: host.fullscreen) { [unowned self] in handle($0) }
        frame()
    }

    private func handle(_ event: SessionEvent) {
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
        if let canvas = host.frame() { last = canvas }
        let log = host.takeLog()
        renderer.render(last, log: log, repaint: repaint)
        repaint = false
        if host.animates || host.wantsFrame { schedule() }
    }

    private func finish() {
        guard let done else { return }
        frame()
        self.done = nil
        renderer.finish()
        session.stop()
        let code = host.terminal.exitCode
        host.dispose()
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

    init(content: @escaping () -> Void, done: CheckedContinuation<Int32, Never>) {
        self.done = done
        let columns = environmentValue("COLUMNS").flatMap { Int($0) } ?? 80
        host = TerminalHost(columns: columns, rows: unbounded, interactive: false, content: content)
    }

    func start() {
        keep = self
        host.onWake = { [unowned self] in schedule() }
        host.onEnd = { [unowned self] in finish() }
        host.onSnapshot = { [unowned self] in frame(); print(last) }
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
        for entry in host.takeLog() { print(entry) }
        if host.wantsFrame { schedule() }
    }
    private func finish() {
        guard let done else { return }
        frame()
        self.done = nil
        print(last)
        let code = host.terminal.exitCode
        host.dispose()
        done.resume(returning: code)
        keep = nil
    }
}
