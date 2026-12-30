// A terminal that is not there: content at a size as plain text, a clock moved by hand, keys. For the library's tests and an app's.
import SwiftMultiplatformRuntime

@MainActor
public final class TerminalTest {
    let host: TerminalHost
    private final class Clock { var nanos: Int64 = 0 }
    private let clock = Clock()
    private var last = Canvas(width: 0, height: 0)
    private var settled: [TerminalHost.Settled] = []
    private var ended = false

    /// `interactive: false` is a pipe: no keys, and questions answer themselves. `commands` stands in for real processes.
    public init(columns: Int = 80, rows: Int = 24, fullscreen: Bool = false, interactive: Bool = true, quitOn: Character? = nil,
                commands: CommandRunner? = nil, content: @escaping () -> Void) {
        let clock = clock
        host = TerminalHost(columns: columns, rows: interactive ? rows : unbounded, fullscreen: fullscreen && interactive, interactive: interactive,
                            virtualClock: { clock.nanos }, content: content)
        if let commands { host.terminal.commands = commands }
        if let quitOn { host.quitKeys = [.character(quitOn)] }
        host.onEnd = { [unowned self] in ended = true }
        pump()
    }

    private func pump() {
        for _ in 0..<8 {
            guard let canvas = host.frame() else { break }
            last = canvas
        }
        settled += host.takeLog()
    }

    /// The live area as text, without the spaces at the ends of its rows.
    /// Empty while the screen is lent to another program: the app shows nothing then.
    public var frame: String { pump(); return host.terminal.isScreenLent ? "" : last.text }
    /// True while the app has lent the screen to another program.
    public var isScreenLent: Bool { host.terminal.isScreenLent }
    /// The frame with every cell in inverse video in brackets, to see a cursor or the focus: `bla[d]e`, `blade[ ]`.
    public var frameShowingInverse: String {
        pump()
        return (0..<last.height).map { row in
            var line = (0..<last.width).map { column in
                let cell = last[column, row]
                return cell.style.contains(.inverse) && !cell.text.isEmpty ? "[" + cell.text + "]" : cell.text
            }.joined()
            while line.hasSuffix(" ") { line.removeLast() }
            return line
        }.joined(separator: "\n")
    }
    /// What has settled so far, as it was drawn: the scrollback above the live area.
    public var scrollback: String { pump(); return settled.map(\.canvas.text).joined(separator: "\n") }
    /// What the program prints without a terminal: every settled node as a plain line, then what is on screen.
    public var plainOutput: String { pump(); return settled.map { plainText($0, events: false) }.joined() + (last.height > 0 ? last.text + "\n" : "") }
    /// The same as lines of JSON.
    public var events: [String] { pump(); return settled.map { String(plainText($0, events: true).dropLast()) } }
    /// nil while the program runs.
    public var exitCode: Int32? { pump(); return ended ? host.terminal.exitCode : nil }
    public var terminal: Terminal { host.terminal }

    public func press(_ keys: Key...) { for key in keys { host.send(key); pump() } }
    public func type(_ text: String) { for c in text { host.send(.character(c)); pump() } }
    public func resize(columns: Int, rows: Int) { host.resize(columns: columns, rows: rows); pump() }

    /// Moves the clock on in steps and lets effects run in between.
    /// On the main thread, where the app's own effects run: a composition drawn from another thread while they change its state loses wake-ups.
    @MainActor
    public func advance(_ milliseconds: Int, step: Int = 50) async {
        var left = milliseconds
        repeat {
            let now = min(step, left)
            clock.nanos += Int64(now) * 1_000_000; left -= now
            // An effect that awaits several things in a row needs a turn of the main queue for each: give it plenty.
            for _ in 0..<40 { pump(); await Task.yield() }
        } while left > 0
        pump()
    }
    /// Lets effects that are ready run, without moving the clock.
    @MainActor
    public func idle() async { await advance(0) }

    public func close() { host.dispose() }
}
