// Commands an updater or a build wrapper runs: their lines as they come, their exit status at the end.
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct OutputLine: Hashable, Sendable {
    public var text: String
    /// From standard error.
    public var isError: Bool
    public init(_ text: String, isError: Bool = false) { self.text = text; self.isError = isError }
}

/// Runs a command. The real one starts a process; a test gives a fake one to `Terminal.commands`.
public protocol CommandRunner {
    /// Calls `onLine` on the main thread for every line, and returns the exit status (128 + the signal when a signal ended it, 127 when it could not start).
    func run(_ arguments: [String], onLine: @escaping (OutputLine) -> Void) async -> Int32
}

public extension Terminal {
    /// Runs a program with its arguments: `await terminal.run("git", "pull") { line in ... }`.
    @discardableResult func run(_ arguments: String..., onLine: @escaping (OutputLine) -> Void = { _ in }) async -> Int32 {
        await commands.run(arguments, onLine: onLine)
    }
    /// Runs a line of shell.
    @discardableResult func shell(_ script: String, onLine: @escaping (OutputLine) -> Void = { _ in }) async -> Int32 {
        #if os(Windows)
        await commands.run(["cmd", "/c", script], onLine: onLine)
        #else
        await commands.run(["/bin/sh", "-c", script], onLine: onLine)
        #endif
    }
}

/// The processes that run now, so that Ctrl-C can stop them.
enum ChildProcesses {
    nonisolated(unsafe) private static var running: Set<Int32> = []
    private static let lock = DispatchSemaphore(value: 1)
    static func add(_ pid: Int32) { lock.wait(); running.insert(pid); lock.signal() }
    static func remove(_ pid: Int32) { lock.wait(); running.remove(pid); lock.signal() }
    static var count: Int { lock.wait(); defer { lock.signal() }; return running.count }
    /// Each one is the head of a process group of its own: the signal goes to the whole group.
    static func terminateAll() {
        lock.wait(); let all = running; lock.signal()
        #if !os(Windows)
        for pid in all { kill(-pid, SIGTERM) }
        #endif
    }
}

#if canImport(Darwin)
/// The C `environ`, which Swift cannot name on Apple's systems.
@_silgen_name("_NSGetEnviron") private func processEnvironment() -> UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>
#endif

public struct SystemCommandRunner: CommandRunner {
    public init() {}

    #if os(Windows)
    // Not written yet: CreateProcessW with pipes for the output, a job object in place of the process group.
    public func run(_ arguments: [String], onLine: @escaping (OutputLine) -> Void) async -> Int32 {
        onLine(OutputLine("Running commands is not written for Windows yet.", isError: true))
        return 127
    }
    #else
    public func run(_ arguments: [String], onLine: @escaping (OutputLine) -> Void) async -> Int32 {
        guard !arguments.isEmpty else { return 127 }
        var out: [Int32] = [0, 0], err: [Int32] = [0, 0]
        guard pipe(&out) == 0 else { return 127 }
        guard pipe(&err) == 0 else { close(out[0]); close(out[1]); return 127 }
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t? = nil
        var attributes: posix_spawnattr_t? = nil
        let environment = processEnvironment().pointee
        #else
        var actions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        let environment = environ
        #endif
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)
        for fd in out + err { posix_spawn_file_actions_addclose(&actions, fd) }
        // A process group of its own: one signal stops the command and what it started.
        posix_spawnattr_init(&attributes)
        // And no signal blocked or ignored: a child takes over the mask of the thread that starts it, and the threads of
        // Dispatch block nearly every signal, so without this the command could not be stopped with SIGTERM.
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none); sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attributes, 0)
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        var pid: pid_t = 0
        let failed = posix_spawnp(&pid, arguments[0], &actions, &attributes, &argv, environment)
        for a in argv { free(a) }
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attributes)
        close(out[1]); close(err[1])
        guard failed == 0 else {
            close(out[0]); close(err[0])
            onLine(OutputLine("\(arguments[0]): \(String(cString: strerror(failed)))", isError: true))
            return 127
        }
        ChildProcesses.add(pid)
        let child = pid, outRead = out[0], errRead = err[0]
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Int32, Never>) in
                DispatchQueue.global().async {
                    var fds = [pollfd(fd: outRead, events: Int16(POLLIN), revents: 0), pollfd(fd: errRead, events: Int16(POLLIN), revents: 0)]
                    var pending: [[UInt8]] = [[], []], open = [true, true]
                    var buffer = [UInt8](repeating: 0, count: 8192)
                    func lines(_ which: Int, final: Bool) -> [OutputLine] {
                        var found: [OutputLine] = []
                        while let end = pending[which].firstIndex(of: 10) {
                            var line = Array(pending[which][..<end])
                            if line.last == 13 { line.removeLast() }
                            found.append(OutputLine(String(decoding: line, as: UTF8.self), isError: which == 1))
                            pending[which].removeSubrange(...end)
                        }
                        if final, !pending[which].isEmpty { found.append(OutputLine(String(decoding: pending[which], as: UTF8.self), isError: which == 1)); pending[which] = [] }
                        return found
                    }
                    while open[0] || open[1] {
                        for i in 0..<2 { fds[i].fd = open[i] ? (i == 0 ? outRead : errRead) : -1; fds[i].revents = 0 }
                        if poll(&fds, 2, -1) < 0 { if errno == EINTR { continue }; break }
                        var found: [OutputLine] = []
                        for i in 0..<2 where open[i] && fds[i].revents != 0 {
                            let n = read(fds[i].fd, &buffer, buffer.count)
                            if n > 0 { pending[i] += buffer[0..<n]; found += lines(i, final: false) }
                            else if n == 0 || errno != EINTR { open[i] = false; found += lines(i, final: true) }
                        }
                        if !found.isEmpty { DispatchQueue.main.async { for line in found { onLine(line) } } }
                    }
                    close(outRead); close(errRead)
                    var status: Int32 = 0
                    while waitpid(child, &status, 0) < 0 && errno == EINTR {}
                    let code = status & 0x7F == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
                    DispatchQueue.main.async { ChildProcesses.remove(child); done.resume(returning: code) }
                }
            }
        } onCancel: { kill(-child, SIGTERM) }
    }
    #endif
}
