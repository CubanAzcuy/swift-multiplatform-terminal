// Work as state: a Job is a command that runs, a Probe is a reading taken again and again. The UI is a function of both.
import SwiftMultiplatformRuntime

public enum JobState: Hashable, Sendable {
    case waiting
    /// `since` is `Terminal.milliseconds` when it began.
    case running(since: Int)
    case done(milliseconds: Int)
    case failed(milliseconds: Int, exitCode: Int32)
    case skipped

    public var isFinished: Bool { switch self { case .done, .failed, .skipped: true; default: false } }
    public var isRunning: Bool { if case .running = self { true } else { false } }
    public var succeeded: Bool { if case .done = self { true } else { false } }
}

/// A command and what became of it. Everything here is snapshot state: reading it in a composable recomposes when it changes.
public final class Job {
    public let arguments: [String]
    private let stateStore = mutableStateOf(JobState.waiting)
    private let lineStore = mutableStateOf([OutputLine]())
    /// The lines kept; older ones are dropped.
    public var keptLines = 500
    private let terminal: Terminal
    private let attemptStore = mutableStateOf(0)
    /// How often it was started again.
    public var attempt: Int { attemptStore.value }
    init(_ arguments: [String], _ terminal: Terminal) { self.arguments = arguments; self.terminal = terminal; terminal.beginWork() }

    public private(set) var state: JobState { get { stateStore.value } set { stateStore.value = newValue } }
    public var lines: [OutputLine] { lineStore.value }
    public var isFinished: Bool { state.isFinished }

    /// It will not run: the program need not wait for it.
    public func skip() {
        guard state == .waiting else { return }
        state = .skipped
        terminal.endWork()
    }
    /// Once more, after it failed or was skipped.
    public func restart() {
        guard isFinished else { return }
        terminal.beginWork()
        lineStore.value = []
        state = .waiting
        attemptStore.value += 1
    }
    func run() async {
        guard state == .waiting else { return }
        let began = terminal.milliseconds
        state = .running(since: began)
        let code = await terminal.commands.run(arguments) { [self] line in
            var all = lineStore.value
            all.append(line)
            if all.count > keptLines { all.removeFirst(all.count - keptLines) }
            lineStore.value = all
        }
        let took = terminal.milliseconds - began
        state = code == 0 ? .done(milliseconds: took) : .failed(milliseconds: took, exitCode: code)
        // The tool's result is its jobs': one that failed makes the exit code say so.
        if code != 0, terminal.exitCode == 0 { terminal.exitCode = 1 }
        terminal.endWork()
    }
}

/// A command that starts when `after` has succeeded and `when` is true. If `after` failed or was skipped, it is skipped too.
/// The program stays alive while a job waits or runs.
public func rememberJob(_ arguments: String..., after: Job? = nil, when: Bool = true, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Job {
    let terminal = LocalTerminal.current
    let job = remember(file: file, line: line, column: column) { Job(arguments, terminal) }
    let before = after?.state
    let ready = when && (before == nil || before!.isFinished)
    LaunchedEffect(ready, job.attempt, file: file, line: line, column: column) { _ in
        guard ready else { return }
        if let before, !before.succeeded { job.skip() } else { await job.run() }
    }
    return job
}

/// Readings of something that changes: the latest, and the last ones for a sparkline.
public final class Probe<Value> {
    private let store = mutableStateOf([Value]())
    public var kept = 60
    public var latest: Value? { store.value.last }
    public var history: [Value] { store.value }
    func add(_ value: Value) {
        var all = store.value
        all.append(value)
        if all.count > kept { all.removeFirst(all.count - kept) }
        store.value = all
    }
}

/// Calls `read` now and then every `milliseconds`. Between two readings the program sleeps.
/// `read` starts on the main thread: do slow things in an async call of their own.
/// Without a terminal it reads once, so the program prints one snapshot and ends; with `repeatWhenPiped` it prints one after every reading.
public func rememberProbe<Value>(every milliseconds: Int, repeatWhenPiped: Bool = false, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
                                 _ read: @escaping () async -> Value) -> Probe<Value> {
    let terminal = LocalTerminal.current
    let probe = remember(file: file, line: line, column: column) { Probe<Value>() }
    LaunchedEffect(milliseconds, file: file, line: line, column: column) { _ in
        terminal.beginWork()
        defer { terminal.endWork() }
        while !Task.isCancelled {
            probe.add(await read())
            if !terminal.isInteractive {
                guard repeatWhenPiped else { return }
                terminal.printSnapshot()
            }
            do { try await delay(milliseconds) } catch { return }
        }
    }
    return probe
}
