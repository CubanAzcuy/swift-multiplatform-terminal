// Commands an updater or a build wrapper runs: their lines as they come, their exit status at the end.
import Dispatch
import Foundation

public struct OutputLine: Hashable, Sendable {
    public var text: String
    /// From standard error.
    public var isError: Bool
    public init(_ text: String, isError: Bool = false) { self.text = text; self.isError = isError }
}

/// Runs a command. The real one starts a process; a test gives a fake one to `Terminal.commands`.
public protocol CommandRunner {
    /// Calls `onLine` on the main thread for every line, and returns the exit status (128 + the signal when a signal ended it, 127 when it could not start).
    /// On the main thread, like everything that touches state: a fake then runs in step with a test's clock, with no second thread to race it.
    @MainActor func run(_ arguments: [String], onLine: @escaping (OutputLine) -> Void) async -> Int32
}

public extension Terminal {
    /// Runs a program with its arguments: `await terminal.run("git", "pull") { line in ... }`.
    @MainActor @discardableResult func run(_ arguments: String..., onLine: @escaping (OutputLine) -> Void = { _ in }) async -> Int32 {
        await commands.run(arguments, onLine: onLine)
    }
    /// Runs a line of shell.
    @MainActor @discardableResult func shell(_ script: String, onLine: @escaping (OutputLine) -> Void = { _ in }) async -> Int32 {
        #if os(Windows)
        await commands.run(["cmd", "/c", script], onLine: onLine)
        #else
        await commands.run(["/bin/sh", "-c", script], onLine: onLine)
        #endif
    }
}

/// What is running now, so that Ctrl-C can stop it.
enum ChildProcesses {
    nonisolated(unsafe) private static var running: [ObjectIdentifier: Process] = [:]
    private static let lock = NSLock()
    static func add(_ process: Process) { lock.lock(); running[ObjectIdentifier(process)] = process; lock.unlock() }
    static func remove(_ process: Process) { lock.lock(); running[ObjectIdentifier(process)] = nil; lock.unlock() }
    static var count: Int { lock.lock(); defer { lock.unlock() }; return running.count }
    static func terminateAll() {
        lock.lock(); let all = Array(running.values); lock.unlock()
        for process in all where process.isRunning { process.terminate() }
    }
}

/// Runs commands with Foundation's `Process`: one implementation for macOS, Linux and Windows.
/// What it cannot do: the command gets no process group of its own, so stopping it stops the command and not what the command started.
public struct SystemCommandRunner: CommandRunner {
    public init() {}

    /// The file for a command's name: as given when it is a path, else the first match on PATH.
    static func executable(_ name: String) -> URL? {
        #if os(Windows)
        let separator: Character = ";", endings = ["", ".exe", ".cmd", ".bat"]
        #else
        let separator: Character = ":", endings = [""]
        #endif
        if name.contains("/") || name.contains("\\") { return URL(fileURLWithPath: name) }
        // Windows spells the variable `Path`, and has no executable bit to ask for.
        let paths = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
        for folder in paths.split(separator: separator) {
            for ending in endings {
                let path = String(folder) + "/" + name + ending
                #if os(Windows)
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue { return URL(fileURLWithPath: path) }
                #else
                if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
                #endif
            }
        }
        return nil
    }

    @MainActor public func run(_ arguments: [String], onLine: @escaping (OutputLine) -> Void) async -> Int32 {
        guard let name = arguments.first, let file = Self.executable(name) else {
            onLine(OutputLine("\(arguments.first ?? "(nothing)"): command not found", isError: true))
            return 127
        }
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = file
        process.arguments = Array(arguments.dropFirst())
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        // Started from the main thread: a child takes over the signal mask of the thread that starts it, and the threads
        // of Dispatch and of Swift's tasks block SIGTERM, which would make the command impossible to stop.
        var problem: Error?
        do { try process.run() } catch { problem = error }
        if let problem {
            onLine(OutputLine("\(name): \(problem.localizedDescription)", isError: true))
            return 127
        }
        ChildProcesses.add(process)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Int32, Never>) in
                let readers = DispatchGroup()
                for (handle, isError) in [(out.fileHandleForReading, false), (err.fileHandleForReading, true)] {
                    DispatchQueue.global().async(group: readers) {
                        var pending = Data()
                        func send(_ bytes: Data) {
                            var line = bytes
                            if line.last == 13 { line.removeLast() }
                            let text = String(decoding: line, as: UTF8.self)
                            DispatchQueue.main.async { onLine(OutputLine(text, isError: isError)) }
                        }
                        while true {
                            let data = handle.availableData      // waits; empty at the end
                            if data.isEmpty { break }
                            pending.append(data)
                            while let end = pending.firstIndex(of: 10) {
                                send(pending[pending.startIndex..<end])
                                pending = Data(pending[pending.index(after: end)...])
                            }
                        }
                        if !pending.isEmpty { send(pending) }
                    }
                }
                readers.notify(queue: .global()) {
                    process.waitUntilExit()
                    #if os(Windows)
                    let code = process.terminationStatus       // no signals there; Foundation's reason is not to be trusted (seen: exit 3 called a signal)
                    #else
                    let code = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
                    #endif
                    DispatchQueue.main.async { ChildProcesses.remove(process); done.resume(returning: code) }
                }
            }
        } onCancel: { if process.isRunning { process.terminate() } }
    }
}
