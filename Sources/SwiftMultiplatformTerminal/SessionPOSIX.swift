// macOS and Linux: /dev/tty in raw mode, put back on every way out, and signals as events.
#if !os(Windows)
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// What a signal handler may touch.
nonisolated(unsafe) private var savedSettings = termios()
nonisolated(unsafe) private var activeTerminal: Int32 = -1
nonisolated(unsafe) private var leaveBytes: [UInt8] = []
nonisolated(unsafe) private var signalPipe: Int32 = -1

/// Only write and tcsetattr, which a signal handler may call.
private func restoreTerminal() {
    let fd = activeTerminal
    guard fd >= 0 else { return }
    activeTerminal = -1
    leaveBytes.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
    tcsetattr(fd, TCSAFLUSH, &savedSettings)
}
private func crashed(_ number: Int32) {
    restoreTerminal()
    signal(number, SIG_DFL)
    raise(number)
}
private func signalled(_ number: Int32) {
    var byte = UInt8(truncatingIfNeeded: number)
    _ = write(signalPipe, &byte, 1)
}

/// Calls `handler` on the main queue when one of `signals` arrives.
func watchSignals(_ signals: [Int32], _ handler: @escaping (Int32) -> Void) {
    if signalPipe < 0 {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return }
        signalPipe = ends[1]
        _ = fcntl(signalPipe, F_SETFL, O_NONBLOCK)
        let reader = ends[0]
        DispatchQueue(label: "terminal.signals").async {
            var byte: UInt8 = 0
            while true {
                let n = read(reader, &byte, 1)
                if n == 1 { let number = Int32(byte); DispatchQueue.main.async { signalHandlers[number]?(number) } }
                else if n == 0 || errno != EINTR { return }
            }
        }
    }
    for s in signals { signalHandlers[s] = handler; signal(s, signalled) }
}
nonisolated(unsafe) private var signalHandlers: [Int32: (Int32) -> Void] = [:]

func standardOutputIsTerminal() -> Bool { isatty(STDOUT_FILENO) == 1 }
func environmentValue(_ name: String) -> String? { getenv(name).map { String(cString: $0) } }
func writeStandardOutput(_ text: String) { fputs(text, stdout); fflush(stdout) }
func writeStandardError(_ text: String) { fputs(text, stderr) }
func terminate(_ code: Int32) -> Never { exit(code) }

final class POSIXSession: TerminalSession {
    private let tty: Int32
    private var fullscreen = false

    /// nil when the process has no terminal.
    init?() {
        tty = open("/dev/tty", O_RDWR | O_NOCTTY)
        guard tty >= 0, isatty(tty) == 1 else { return nil }
    }

    var size: (columns: Int, rows: Int) {
        var w = winsize()
        guard ioctl(tty, UInt(TIOCGWINSZ), &w) == 0, w.ws_col > 0, w.ws_row > 0 else { return (80, 24) }
        return (Int(w.ws_col), Int(w.ws_row))
    }

    func start(fullscreen: Bool, onEvent: @escaping (SessionEvent) -> Void) {
        self.fullscreen = fullscreen
        guard tcgetattr(tty, &savedSettings) == 0 else { return }
        var raw = savedSettings
        raw.c_iflag &= ~tcflag_t(BRKINT | ICRNL | IGNBRK | IGNCR | INLCR | ISTRIP | IXON | PARMRK)
        raw.c_oflag &= ~tcflag_t(OPOST)
        raw.c_lflag &= ~tcflag_t(ECHO | ECHONL | ICANON | IEXTEN | ISIG)
        raw.c_cflag &= ~tcflag_t(CSIZE | PARENB)
        raw.c_cflag |= tcflag_t(CS8)
        withUnsafeMutableBytes(of: &raw.c_cc) { $0[Int(VMIN)] = 1; $0[Int(VTIME)] = 0 }
        // Inline, a crash leaves the cursor at the start of a new line.
        leaveBytes = Array((SessionCodes.leave(fullscreen: fullscreen) + (fullscreen ? "" : "\r\n")).utf8)
        activeTerminal = tty
        atexit { restoreTerminal() }
        for s in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] { signal(s, crashed) }
        watchSignals([SIGINT, SIGTERM, SIGHUP]) { onEvent(.terminate($0)) }
        watchSignals([SIGWINCH]) { _ in onEvent(.resize) }
        tcsetattr(tty, TCSAFLUSH, &raw)
        write(SessionCodes.enter(fullscreen: fullscreen))
        let tty = tty
        DispatchQueue(label: "terminal.input").async {
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let n = read(tty, &buffer, buffer.count)
                if n > 0 { let bytes = Array(buffer[0..<n]); DispatchQueue.main.async { onEvent(.input(bytes)) } }
                else if n == 0 || (errno != EINTR && errno != EAGAIN) {      // the terminal is gone
                    DispatchQueue.main.async { onEvent(.terminate(SIGHUP)) }
                    return
                }
            }
        }
    }

    func write(_ text: String) {
        var bytes = Array(text.utf8), sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeMutableBytes { Glibc_or_Darwin_write(tty, $0.baseAddress! + sent, $0.count - sent) }
            if n > 0 { sent += n } else if errno != EINTR && errno != EAGAIN { return }
        }
    }

    func stop() {
        guard activeTerminal >= 0 else { return }
        leaveBytes = Array(SessionCodes.leave(fullscreen: fullscreen).utf8)
        restoreTerminal()
    }
}

/// The C `write`, which the method of the same name hides inside the class.
private func Glibc_or_Darwin_write(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int { write(fd, buffer, count) }

func openTerminalSession() -> TerminalSession? { POSIXSession() }

#if canImport(Darwin)
import CoreFoundation
/// Serves the main queue on the main thread.
func runMainQueueForever() -> Never { while true { CFRunLoopRun() } }
#else
/// libdispatch's descriptor for the main queue, and its own way to run what waits there.
@_silgen_name("_dispatch_get_main_queue_port_4CF") private func mainQueueDescriptor() -> Int32
@_silgen_name("_dispatch_main_queue_callback_4CF") private func drainMainQueue(_ message: UnsafeMutableRawPointer?)
/// Serves the main queue on the main thread: sleeps on the queue's descriptor and runs what was put there.
func runMainQueueForever() -> Never {
    var waiting = pollfd(fd: mainQueueDescriptor(), events: Int16(POLLIN), revents: 0)
    while true {
        if poll(&waiting, 1, -1) > 0 {
            var posted: UInt64 = 0
            _ = read(waiting.fd, &posted, 8)      // unread, it would stay readable and the loop would never rest
            drainMainQueue(nil)
        }
    }
}
#endif
#endif
