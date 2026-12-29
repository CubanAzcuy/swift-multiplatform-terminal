import XCTest
import SwiftMultiplatformRuntime
import SwiftMultiplatformTerminal
@testable import Updater
@testable import Monitor

/// Stands in for the shell: by a word of the script, how long it takes, what it prints and how it ends. The time is the test's clock.
struct FakeShell: CommandRunner {
    var failTests = false
    @MainActor func run(_ arguments: [String], onLine: @escaping (OutputLine) -> Void) async -> Int32 {
        let script = arguments.last ?? ""
        if script.contains("fetched") { try? await delay(1000); onLine(OutputLine("fetched 3 packages")); return 0 }
        if script.contains("compiling") {
            for i in 1...40 { try? await delay(50); onLine(OutputLine("compiling module \(i) of 40")) }
            return 0
        }
        if script.contains("tests") {
            try? await delay(1000)
            if failTests { onLine(OutputLine("2 tests failed", isError: true)); return 3 }
            onLine(OutputLine("all tests passed")); return 0
        }
        if script.contains("installed") { try? await delay(1000); onLine(OutputLine("installed")); return 0 }
        if script.contains("services") { try? await delay(500); onLine(OutputLine("services are up")); return 0 }
        return 127
    }
}

/// Three machines that never change, except that every reading adds a quarter to the first one's load.
final class StillVMs: VMSource {
    var readings = 0
    func list() async -> [VM] {
        readings += 1
        return [VM(name: "nas-01", state: .ok, word: "running", cpu: min(1, 0.25 * Double(readings)), memory: "6.1G"),
                VM(name: "media-server-02", state: .paused, word: "paused", cpu: 0, memory: "3.4G"),
                VM(name: "backup-04", state: .off, word: "stopped", cpu: 0, memory: "-")]
    }
}

@MainActor
final class UpdaterTests: XCTestCase {
    private func options(_ arguments: String...) -> ToolOptions {
        guard case let .run(parsed) = updaterOptions.parse(arguments) else { fatalError() }
        return parsed
    }

    func testInATerminalStepsRunAskAndSettle() async {
        let t = TerminalTest(columns: 60, rows: 20, commands: FakeShell()) { [self] in Updater(options()) }
        await t.advance(1500)
        XCTAssertEqual(t.scrollback, "✓ Fetch packages 1.0s")
        // Which three lines the tail shows at this instant can differ by one between runs (a line arrives every 50 ms, on the
        // step the clock is moved by), so the lines are checked by shape and the rest exactly.
        let rows = t.frame.split(separator: "\n").map(String.init)
        XCTAssertEqual(rows.count, 8, t.frame)
        XCTAssertEqual(rows.first, "⠼ Build 0.4s")
        for row in rows[1...3] { XCTAssertTrue(row.hasPrefix("  │ compiling module ") && row.hasSuffix(" of 40"), row) }
        XCTAssertEqual(Array(rows[4...]), ["○ Run tests", "○ Install", "○ Restart services", "██████░░░░░░░░░░░░░░░░░░░░░░░░ 1 of 5"])
        await t.advance(3000)       // fetch 1.0, build 2.0, tests 1.0: asking
        XCTAssertEqual(t.scrollback, "✓ Fetch packages 1.0s\n✓ Build 2.0s\n✓ Run tests 1.0s")
        XCTAssertEqual(t.frame, """
            ? Install and restart the services? [Y/n]
            ○ Install
            ○ Restart services
            ██████████████████░░░░░░░░░░░░ 3 of 5
            """)
        XCTAssertNil(t.exitCode)
        t.press(.character("y"))
        await t.advance(2000)
        XCTAssertEqual(t.scrollback, "✓ Fetch packages 1.0s\n✓ Build 2.0s\n✓ Run tests 1.0s\n✓ Install 1.0s\n✓ Restart services 0.5s")
        XCTAssertEqual(t.frame, "██████████████████████████████ 5 of 5")
        XCTAssertEqual(t.exitCode, 0)
    }

    func testAFailedStepWaitsForRetryAndThenGoesOn() async {
        var shell = FakeShell(failTests: true)
        let t = TerminalTest(columns: 60, rows: 20, commands: shell) { [self] in Updater(options("--yes")) }
        await t.advance(4500)
        XCTAssertEqual(t.scrollback, "✓ Fetch packages 1.0s\n✓ Build 2.0s\n✗ Run tests 1.0s exit 3\n- Install skipped\n- Restart services skipped")
        XCTAssertEqual(t.frame, "████████████░░░░░░░░░░░░░░░░░░ 2 of 5\nr retry the tests · esc quit")
        XCTAssertNil(t.exitCode, "in a terminal it waits: r runs the tests again")
        shell.failTests = false
        t.terminal.commands = shell
        t.press(.character("r"))
        await t.advance(3000)
        // The failure stays in the scrollback; the second attempt is a row of its own.
        XCTAssertEqual(t.scrollback, """
            ✓ Fetch packages 1.0s
            ✓ Build 2.0s
            ✗ Run tests 1.0s exit 3
            - Install skipped
            - Restart services skipped
            ✓ Run tests 1.0s
            ✓ Install 1.0s
            ✓ Restart services 0.5s
            """)
        XCTAssertEqual(t.frame, "██████████████████████████████ 5 of 5")
        XCTAssertEqual(t.exitCode, 0)
    }

    func testEscapeAfterAFailureEndsWithOne() async {
        let t = TerminalTest(columns: 60, rows: 20, commands: FakeShell(failTests: true)) { [self] in Updater(options()) }
        await t.advance(4500)
        t.press(.escape)
        XCTAssertEqual(t.exitCode, 1)
    }

    func testWithoutATerminal() async {
        let t = TerminalTest(columns: 60, interactive: false, commands: FakeShell()) { [self] in Updater(options("-y")) }
        await t.advance(6000)
        XCTAssertEqual(t.plainOutput, """
            ok Fetch packages 1.0s
            ok Build 2.0s
            ok Run tests 1.0s
            ok Install 1.0s
            ok Restart services 0.5s
            ██████████████████████████████ 5 of 5

            """)
        XCTAssertEqual(t.exitCode, 0)
    }

    func testWithoutATerminalAndWithoutYesItEndsWithTwo() async {
        let t = TerminalTest(columns: 60, interactive: false, commands: FakeShell()) { [self] in Updater(options()) }
        await t.advance(6000)
        XCTAssertTrue(t.plainOutput.hasPrefix("""
            ok Fetch packages 1.0s
            ok Build 2.0s
            ok Run tests 1.0s
            No terminal to ask "Install and restart the services?": pass --yes to answer yes.

            """), t.plainOutput)
        XCTAssertEqual(t.exitCode, 2)
    }

    func testWithoutATerminalAFailureEndsWithOne() async {
        let t = TerminalTest(columns: 60, interactive: false, commands: FakeShell(failTests: true)) { [self] in Updater(options("--yes")) }
        await t.advance(6000)
        XCTAssertEqual(t.plainOutput, """
            ok Fetch packages 1.0s
            ok Build 2.0s
            FAIL Run tests 1.0s exit 3
            skipped Install
            skipped Restart services
            ████████████░░░░░░░░░░░░░░░░░░ 2 of 5

            """)
        XCTAssertEqual(t.exitCode, 1)
    }

    /// A phone's terminal.
    func testFortyColumns() async {
        let t = TerminalTest(columns: 40, rows: 20, commands: FakeShell(failTests: true)) { [self] in Updater(options()) }
        await t.advance(1500)
        let rows = t.frame.split(separator: "\n").map(String.init)
        XCTAssertEqual(rows.count, 8, t.frame)
        XCTAssertTrue(rows.allSatisfy { textWidth($0) <= 40 }, t.frame)
        XCTAssertEqual(rows.last, "██████░░░░░░░░░░░░░░░░░░░░░░░░ 1 of 5")
        await t.advance(3000)
        XCTAssertEqual(t.frame, "████████████░░░░░░░░░░░░░░░░░░ 2 of 5\nr retry the tests · esc quit")
        XCTAssertEqual(t.scrollback, "✓ Fetch packages 1.0s\n✓ Build 2.0s\n✗ Run tests 1.0s exit 3\n- Install skipped\n- Restart services skipped")
        t.close()
        let asking = TerminalTest(columns: 40, rows: 20, commands: FakeShell()) { [self] in Updater(options()) }
        await asking.advance(4500)
        // The question wraps between words.
        XCTAssertEqual(asking.frame, """
            ? Install and restart the services?
              [Y/n]
            ○ Install
            ○ Restart services
            ██████████████████░░░░░░░░░░░░ 3 of 5
            """)
    }

    func testParameters() {
        guard case let .print(help) = updaterOptions.parse(["--help"]) else { return XCTFail() }
        XCTAssertTrue(help.contains("-y, --yes   Install without asking"), help)
        guard case let .usageError(message) = updaterOptions.parse(["--fast"]) else { return XCTFail() }
        XCTAssertEqual(message, "Unknown option --fast")
        XCTAssertTrue(options("-y").has("yes"))
        XCTAssertFalse(options().has("yes"))
    }
}

@MainActor
final class MonitorTests: XCTestCase {
    func testFrameAndAfterTheClockMoves() async {
        let t = TerminalTest(columns: 70, rows: 12, quitOn: "q") { Monitor(source: { StillVMs() }) }
        await t.idle()
        XCTAssertEqual(t.frame, """
            VM                      STATE      CPU                 MEM  LAST 10
            nas-01                  ● running  ███░░░░░░░  25%    6.1G           ▃
            media-server-02         ◐ paused   ░░░░░░░░░░   0%    3.4G           ▁
            backup-04               ○ stopped  -                     -           ▁
            reading 1, every 2 s   p pause · q quit
            """)
        await t.advance(2000)
        XCTAssertEqual(t.frame, """
            VM                      STATE      CPU                 MEM  LAST 10
            nas-01                  ● running  █████░░░░░  50%    6.1G          ▃▅
            media-server-02         ◐ paused   ░░░░░░░░░░   0%    3.4G          ▁▁
            backup-04               ○ stopped  -                     -          ▁▁
            reading 2, every 2 s   p pause · q quit
            """)
        t.press(.character("p"))
        await t.advance(4000)
        XCTAssertTrue(t.frame.hasSuffix("▃▅\nmedia-server-02         ◐ paused   ░░░░░░░░░░   0%    3.4G          ▁▁\nbackup-04               ○ stopped  -                     -          ▁▁\npaused   p resume · q quit"), t.frame)
        XCTAssertNil(t.exitCode)
        t.press(.character("q"))
        XCTAssertEqual(t.exitCode, 0)
    }

    func testNarrow() async {
        // The column that fills gives way first: the name is cut, the rest is whole.
        let t = TerminalTest(columns: 62, rows: 12, quitOn: "q") { Monitor(source: { StillVMs() }) }
        await t.idle()
        XCTAssertEqual(t.frame, """
            VM              STATE      CPU                 MEM  LAST 10
            nas-01          ● running  ███░░░░░░░  25%    6.1G           ▃
            media-server-…  ◐ paused   ░░░░░░░░░░   0%    3.4G           ▁
            backup-04       ○ stopped  -                     -           ▁
            reading 1, every 2 s   p pause · q quit
            """)
    }

    /// A phone's terminal: the bar, the memory and the history give way to a number.
    func testFortyColumns() async {
        let t = TerminalTest(columns: 40, rows: 12, quitOn: "q") { Monitor(source: { StillVMs() }) }
        await t.idle()
        await t.advance(6000)
        XCTAssertEqual(t.frame, """
            VM                     STATE         CPU
            nas-01                 ● running  100%!!
            media-server-02        ◐ paused       0%
            backup-04              ○ stopped       -
            reading 4   p pause · q quit
            """)
        // Turned on its side, the phone shows the whole table again.
        t.resize(columns: 70, rows: 12)
        XCTAssertEqual(t.frame, """
            VM                      STATE      CPU                 MEM  LAST 10
            nas-01                  ● running  ██████████ 100%!!  6.1G        ▃▅▇█
            media-server-02         ◐ paused   ░░░░░░░░░░   0%    3.4G        ▁▁▁▁
            backup-04               ○ stopped  -                     -        ▁▁▁▁
            reading 4, every 2 s   p pause · q quit
            """)
    }

    func testWithoutATerminalItPrintsOneSnapshotAndEnds() async {
        let t = TerminalTest(columns: 70, interactive: false) { Monitor(source: { StillVMs() }) }
        await t.advance(100)
        XCTAssertEqual(t.plainOutput, """
            VM                      STATE      CPU                 MEM  LAST 10
            nas-01                  ● running  ███░░░░░░░  25%    6.1G           ▃
            media-server-02         ◐ paused   ░░░░░░░░░░   0%    3.4G           ▁
            backup-04               ○ stopped  -                     -           ▁
            reading 1, every 2 s

            """)
        XCTAssertEqual(t.exitCode, 0)
    }

    /// The view model alone: no terminal, no composition.
    func testTheViewModelWithoutATerminal() async {
        let model = MonitorViewModel(source: StillVMs())
        XCTAssertEqual(model.state, .init())
        await model.send(.refresh)
        await model.send(.refresh)
        XCTAssertEqual(model.state.readings, 2)
        XCTAssertEqual(model.state.vms.map(\.name), ["nas-01", "media-server-02", "backup-04"])
        XCTAssertEqual(model.state.history["nas-01"], [0.25, 0.5])
        await model.send(.togglePause)
        await model.send(.refresh)
        XCTAssertEqual(model.state.readings, 2, "paused: a refresh reads nothing")
        await model.send(.togglePause)
        await model.send(.refresh)
        XCTAssertEqual(model.state.history["nas-01"], [0.25, 0.5, 0.75])
    }
}
