import XCTest
import Foundation
import SwiftMultiplatformRuntime
@testable import SwiftMultiplatformTerminal

/// Commands that take the time and say the lines a test gives them, on the test's clock.
struct FakeCommands: CommandRunner {
    /// By the command's last argument: milliseconds, lines, exit code.
    var scripts: [String: (ms: Int, lines: [String], code: Int32)]
    @MainActor func run(_ arguments: [String], onLine: @escaping (OutputLine) -> Void) async -> Int32 {
        guard let script = scripts[arguments.last ?? ""] else { return 127 }
        let each = script.ms / max(1, script.lines.count)
        for line in script.lines { try? await delay(each); onLine(OutputLine(line)) }
        if script.lines.isEmpty { try? await delay(script.ms) }
        return script.code
    }
}

@Composable
private func Counter() {
    let count = remember { mutableStateOf(0) }
    Column {
        Text("Counter", style: .bold)
        Text("Count: \(count.value)")
        Row(spacing: 2) {
            Button("Increment") { count.value += 1 }
            Button("Reset") { count.value = 0 }
        }
    }
}

@Composable
private func Deploy() {
    let build = rememberJob("build"), test = rememberJob("test", after: build), ship = rememberJob("ship", after: test)
    Column {
        Step("Build", build) { Tail(build, lines: 2) }
        Step("Test", test)
        Step("Ship", ship)
        ProgressBar(of: [build, test, ship], width: 10)
    }
}

@MainActor
final class ToolTests: XCTestCase {
    func testCounterFirstFrame() {
        let t = TerminalTest(columns: 40, rows: 10) { Counter() }
        XCTAssertEqual(t.frame, "Counter\nCount: 0\n[ Increment ]  [ Reset ]")
        XCTAssertNil(t.exitCode)        // buttons take keys: it waits
    }

    func testEnterActivatesTheFocusedButtonAndTabMovesOn() {
        let t = TerminalTest(columns: 40, rows: 10) { Counter() }
        t.press(.enter, .enter, .character(" "))
        XCTAssertEqual(t.frame, "Counter\nCount: 3\n[ Increment ]  [ Reset ]")
        t.press(.tab, .enter)
        XCTAssertEqual(t.frame, "Counter\nCount: 0\n[ Increment ]  [ Reset ]")
        t.press(.backTab, .enter)
        XCTAssertTrue(t.frame.contains("Count: 1"))
        t.press(.right, .enter)
        XCTAssertTrue(t.frame.contains("Count: 0"))
        t.press(.escape)
        XCTAssertEqual(t.exitCode, 0)
    }

    func testCtrlCEndsWith130() {
        let t = TerminalTest { Counter() }
        t.press(.control("c"))
        XCTAssertEqual(t.exitCode, 130)
    }

    func testNothingToWaitForEnds() {
        let t = TerminalTest(columns: 20, rows: 5) { Text("done") }
        XCTAssertEqual(t.exitCode, 0)
        XCTAssertEqual(t.frame, "done")
    }

    func testStepsRunSettleAndLeaveTheLiveArea() async {
        let commands = FakeCommands(scripts: ["build": (1000, ["compiling a", "compiling b", "compiling c", "linking"], 0), "test": (500, [], 0), "ship": (200, [], 0)])
        let t = TerminalTest(columns: 40, rows: 12, commands: commands) { Deploy() }
        await t.advance(800)
        XCTAssertEqual(t.frame, "⠧ Build 0.7s\n  │ compiling b\n  │ compiling c\n○ Test\n○ Ship\n░░░░░░░░░░ 0 of 3")
        XCTAssertEqual(t.scrollback, "")
        await t.advance(400)
        XCTAssertEqual(t.scrollback, "✓ Build 1.0s")
        XCTAssertTrue(t.frame.hasPrefix("⠙ Test 0.1s\n○ Ship\n███░░░░░░░ 1 of 3"), t.frame)
        await t.advance(1000)
        XCTAssertEqual(t.scrollback, "✓ Build 1.0s\n✓ Test 0.5s\n✓ Ship 0.2s")
        XCTAssertEqual(t.frame, "██████████ 3 of 3")
        XCTAssertEqual(t.exitCode, 0)
    }

    func testAFailedStepSkipsTheRestAndSetsTheExitCode() async {
        let commands = FakeCommands(scripts: ["build": (100, [], 0), "test": (300, ["1 test failed"], 3), "ship": (200, [], 0)])
        let t = TerminalTest(columns: 40, rows: 12, commands: commands) { Deploy() }
        await t.advance(1000)
        XCTAssertEqual(t.scrollback, "✓ Build 0.1s\n✗ Test 0.3s exit 3\n- Ship skipped")
        XCTAssertEqual(t.exitCode, 1)
    }

    func testWithoutATerminalItPrintsWhatSettledAsPlainLines() async {
        let commands = FakeCommands(scripts: ["build": (100, ["x"], 0), "test": (300, [], 3), "ship": (200, [], 0)])
        let t = TerminalTest(columns: 60, interactive: false, commands: commands) { Deploy() }
        await t.advance(1000)
        XCTAssertEqual(t.plainOutput, "ok Build 0.1s\nFAIL Test 0.3s exit 3\nskipped Ship\n███░░░░░░░ 1 of 3\n")
        XCTAssertEqual(t.events, [#"{"role":"step","label":"Build","state":"ok","value":"0.1s"}"#, #"{"role":"step","label":"Test","state":"FAIL","value":"0.3s exit 3"}"#,
                                  #"{"role":"step","label":"Ship","state":"skipped"}"#])
        XCTAssertEqual(t.exitCode, 1)
    }

    /// The real runner with a real command: its lines, in order, and its exit status.
    func testARealCommand() async {
        #if os(Windows)
        let command = ["cmd", "/c", "echo one& echo two 1>&2& exit 3"]
        #else
        let command = ["/bin/sh", "-c", "echo one; echo two >&2; exit 3"]
        #endif
        var lines: [OutputLine] = []
        let code = await SystemCommandRunner().run(command) { lines.append($0) }
        XCTAssertEqual(code, 3)
        XCTAssertEqual(lines.filter { !$0.isError }.map { $0.text.trimmingCharacters(in: .whitespaces) }, ["one"])
        XCTAssertEqual(lines.filter(\.isError).map { $0.text.trimmingCharacters(in: .whitespaces) }, ["two"])
        let missing = await SystemCommandRunner().run(["no-such-command-here"]) { _ in }
        XCTAssertEqual(missing, 127)
    }

    func testConfirmAndSelect() {
        var answer: Bool?, choice: Int?
        let t = TerminalTest(columns: 40, rows: 10) {
            Column {
                if answer == nil { Confirm("Deploy to production?", defaultAnswer: false) { answer = $0 } }
                Select(["staging", "production", "local"]) { choice = $0 }
            }
        }
        XCTAssertEqual(t.frame, "? Deploy to production? [y/N]\n❯ staging\n  production\n  local")
        t.press(.character("y"))
        XCTAssertEqual(answer, true)
        t.press(.tab, .down, .down, .down, .up, .enter)
        XCTAssertEqual(choice, 1)
    }

    func testQuestionsAnswerThemselvesWithoutATerminal() async {
        var answer: Bool?, choice: Int?
        let t = TerminalTest(interactive: false) {
            Column { Confirm("Go on?", defaultAnswer: false) { answer = $0 }; Select(["a", "b"], initial: 1) { choice = $0 } }
        }
        await t.idle()
        XCTAssertEqual(answer, false)
        XCTAssertEqual(choice, 1)
        XCTAssertEqual(t.exitCode, 0)
    }

    func testTableGaugeAndSparkline() {
        struct VM { var name: String, state: StatusKind, cpu: Double, history: [Double] }
        let vms = [VM(name: "nas-01", state: .ok, cpu: 0.78, history: [1, 2, 4, 8, 6, 8]), VM(name: "media-server-02", state: .paused, cpu: 0.95, history: [1, 1, 1])]
        func table(_ columns: Int) -> String {
            TerminalTest(columns: columns, rows: 10, quitOn: "q") {
                Table(vms, id: \.name) { vm in
                    Field("VM", .fill) { Text(vm.name, maxLines: 1, softWrap: false) }
                    Field("STATE") { Status(vm.state, vm.state == .ok ? "running" : "paused") }
                    Field("CPU", .fixed(17)) { Gauge(vm.cpu) }
                    Field("LAST", .fixed(6), alignment: .end) { Sparkline(vm.history, width: 6, maximum: 8) }
                }
            }.frame
        }
        XCTAssertEqual(table(60), """
            VM                      STATE      CPU                  LAST
            nas-01                  ● running  ████████░░  78%!   ▂▃▅█▇█
            media-server-02         ◐ paused   ██████████  95%!!     ▂▂▂
            """)
        // Narrow: the column that fills gives way first, and its text ends in an ellipsis.
        XCTAssertEqual(table(44), """
            VM      STATE      CPU                  LAST
            nas-01  ● running  ████████░░  78%!   ▂▃▅█▇█
            media…  ◐ paused   ██████████  95%!!     ▂▂▂
            """)
    }

    func testResizeLaysOutAgain() {
        let t = TerminalTest(columns: 30, rows: 5) { Text("one two three four five six seven") }
        XCTAssertEqual(t.frame, "one two three four five six\nseven")
        t.resize(columns: 12, rows: 5)
        XCTAssertEqual(t.frame, "one two\nthree four\nfive six\nseven")
    }

    func testKeysFromEscapeCodes() {
        var p = KeyParser()
        XCTAssertEqual(p.take(Array("a\u{1B}[A\u{1B}[B\u{1B}[Z\t\r\u{7F}\u{1B}[5~\u{1B}OH\u{03}é".utf8)),
                       [.character("a"), .up, .down, .backTab, .tab, .enter, .backspace, .pageUp, .home, .control("c"), .character("é")])
        XCTAssertEqual(p.take([0x1B]), [])                    // Escape, or the start of something
        XCTAssertTrue(p.isWaiting)
        XCTAssertEqual(p.flush(), [.escape])
        XCTAssertEqual(p.take(Array("\u{1B}[".utf8)), [])
        XCTAssertEqual(p.take(Array("C".utf8)), [.right])     // a code that came in two parts
        XCTAssertEqual(p.take(Array("\u{1B}[200~x\u{1B}[1;5Q".utf8)), [.character("x")])     // unknown codes are passed over
        XCTAssertEqual(p.take([0xE6, 0x97]), [])              // half of 日
        XCTAssertEqual(p.take([0xA5]), [.character("日")])
    }

    func testColoursByWhatTheTerminalHas() {
        func depth(_ e: [String: String]) -> ColorDepth { .detect { e[$0] } }
        XCTAssertEqual(depth(["TERM": "xterm-256color", "COLORTERM": "truecolor"]), .trueColor)
        XCTAssertEqual(depth(["TERM": "xterm-256color"]), .ansi256)
        XCTAssertEqual(depth(["TERM": "xterm"]), .ansi16)
        XCTAssertEqual(depth(["TERM": "xterm-256color", "NO_COLOR": "1"]), ColorDepth.none)
        XCTAssertEqual(depth(["TERM": "dumb"]), ColorDepth.none)
        XCTAssertEqual(ColorDepth.trueColor.code(Color(1, 2, 3), background: false), "38;2;1;2;3")
        XCTAssertEqual(ColorDepth.ansi256.code(Color(255, 0, 0), background: true), "48;5;196")
        XCTAssertEqual(ColorDepth.ansi16.code(Color(250, 60, 60), background: false), "91")
        XCTAssertNil(ColorDepth.none.code(.red, background: false))
    }

    func testOnlyChangedRowsAreWrittenAndSettledRowsGoAbove() {
        var written: [String] = []
        let r = Renderer(depth: .none, fullscreen: false) { written.append($0.replacingOccurrences(of: "\u{1B}", with: "^")) }
        func canvas(_ rows: [String]) -> Canvas { var c = Canvas(width: 10, height: rows.count); for (i, s) in rows.enumerated() { c.write(s, 0, i) }; return c }
        r.render(canvas(["one", "two", "three"]))
        XCTAssertEqual(written.removeFirst(), "^[?2026hone\r\ntwo\r\nthree^[?2026l")
        r.render(canvas(["one", "TWO", "three"]))
        XCTAssertEqual(written.removeFirst(), "^[?2026h^[1A\rTWO^[K^[?2026l")        // up one row from the last, that row only
        r.render(canvas(["one", "TWO", "three"]))
        XCTAssertTrue(written.isEmpty)                                                  // nothing changed, nothing written
        r.render(canvas(["TWO", "three"]), log: [canvas(["✓ one"])])
        XCTAssertEqual(written.removeFirst(), "^[?2026h\r^[1A^[J✓ one\r\nTWO\r\nthree^[?2026l")
        r.finish()
        XCTAssertEqual(written.removeFirst(), "\r\n")
    }

    @MainActor
    func testAScreenLentToAnotherProgramTakesKeysAndDrawsNothingUntilTakenBack() async {
        let t = TerminalTest(columns: 30, rows: 4, fullscreen: true) {
            let terminal = LocalTerminal.current
            let presses = remember { mutableStateOf(0) }
            Column {
                Text("pressed \(presses.value) · \(terminal.columns) wide")
                Shortcut("l", "lend") { terminal.lendScreen() }
                Shortcut("b", "back") { terminal.takeBackScreen() }
                Shortcut("x", "count") { presses.value += 1 }
            }
        }
        XCTAssertTrue(t.frame.hasPrefix("pressed 0 · 30 wide"), t.frame)
        t.press(.character("l"))
        await t.idle()
        XCTAssertTrue(t.isScreenLent)
        XCTAssertEqual(t.frame, "", "nothing of the app is on screen")
        // Keys still come, and the window can change size meanwhile.
        t.press(.character("x"), .character("x"))
        t.resize(columns: 44, rows: 6)
        await t.idle()
        XCTAssertEqual(t.frame, "")
        XCTAssertNil(t.exitCode)
        t.press(.character("b"))
        await t.idle()
        XCTAssertFalse(t.isScreenLent)
        XCTAssertTrue(t.frame.hasPrefix("pressed 2 · 44 wide"), "as the app is now, at the size it has now: " + t.frame)
    }

    func testTakingTheScreenBackSetsItUpAgainAndDrawsEverything() {
        var written: [String] = []
        let r = Renderer(depth: .none, fullscreen: true) { written.append($0.replacingOccurrences(of: "\u{1B}", with: "^")) }
        func canvas(_ rows: [String]) -> Canvas { var c = Canvas(width: 10, height: rows.count); for (i, s) in rows.enumerated() { c.write(s, 0, i) }; return c }
        r.render(canvas(["one", "two"]))
        written = []
        r.takeBack()
        XCTAssertTrue(written.isEmpty, "it was not lent")
        r.lend()
        r.lend()
        XCTAssertEqual(written, ["^[?2026l^[0m"])
        written = []
        r.takeBack()
        // The alternate screen again, the cursor hidden, empty; then the same frame whole, though no row of it changed.
        XCTAssertEqual(written.removeFirst(), "^[?1049h^[H^[?25l^[0m^[2J^[H")
        r.render(canvas(["one", "two"]))
        XCTAssertEqual(written.removeFirst(), "^[?2026hone\r\ntwo^[?2026l")
    }

    @MainActor
    func testWorkBeforeExitIsFinishedHoweverTheProgramEnds() async {
        var steps: [String] = []
        let code = await terminalApp(mode: .plain) {
            let terminal = LocalTerminal.current
            DisposableEffect(0) { { steps.append("screen gone") } }
            LaunchedEffect(0) { _ in
                terminal.beforeExit {
                    try? await Task.sleep(for: .milliseconds(30))
                    steps.append("work done")
                }
                terminal.finish(code: 3)
            }
        }
        XCTAssertEqual(code, 3)
        XCTAssertEqual(steps, ["screen gone", "work done"])
    }
}
