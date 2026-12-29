// Windows: the console in virtual terminal mode, so that the same escape codes go out and come in.
// Compiled on Windows 11 (ARM64, Swift 6.4.4) and run there through ssh's pseudo-console: keys, redrawing and the exit code work.
// Not seen in a console window on the desktop, and the change of size is not tried.
#if os(Windows)
import Dispatch
import WinSDK
import ucrt

/// The C library's `stdout` and `stderr`, which are macros there and so have no name in Swift.
private var stdout: UnsafeMutablePointer<FILE>? { __acrt_iob_func(1) }
private var stderr: UnsafeMutablePointer<FILE>? { __acrt_iob_func(2) }

func standardOutputIsTerminal() -> Bool { _isatty(_fileno(stdout)) != 0 }
func environmentValue(_ name: String) -> String? { getenv(name).map { String(cString: $0) } }
func writeStandardOutput(_ text: String) { fputs(text, stdout); fflush(stdout) }
func writeStandardError(_ text: String) { fputs(text, stderr) }
func terminate(_ code: Int32) -> Never { exit(code) }

/// Ctrl-C reaches the program as a key while the console is raw; outside of that, Windows ends the process itself.
func watchSignals(_ signals: [Int32], _ handler: @escaping (Int32) -> Void) {}

final class WindowsSession: TerminalSession {
    private let input: HANDLE, output: HANDLE
    private var savedInput: DWORD = 0, savedOutput: DWORD = 0, savedInputPage: UINT = 0, savedOutputPage: UINT = 0
    private var fullscreen = false, started = false
    private var sizeTimer: DispatchSourceTimer?

    /// nil when there is no console.
    init?() {
        guard let i = CreateFileW("CONIN$".wide, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil),
              let o = CreateFileW("CONOUT$".wide, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil),
              i != INVALID_HANDLE_VALUE, o != INVALID_HANDLE_VALUE else { return nil }
        input = i; output = o
        guard GetConsoleMode(input, &savedInput), GetConsoleMode(output, &savedOutput) else { return nil }
    }

    var size: (columns: Int, rows: Int) {
        var info = CONSOLE_SCREEN_BUFFER_INFO()
        guard GetConsoleScreenBufferInfo(output, &info) else { return (80, 24) }
        return (Int(info.srWindow.Right - info.srWindow.Left) + 1, Int(info.srWindow.Bottom - info.srWindow.Top) + 1)
    }

    func start(fullscreen: Bool, onEvent: @escaping (SessionEvent) -> Void) {
        self.fullscreen = fullscreen; started = true
        savedInputPage = GetConsoleCP(); savedOutputPage = GetConsoleOutputCP()
        SetConsoleCP(UINT(CP_UTF8)); SetConsoleOutputCP(UINT(CP_UTF8))
        // No line editing, no echo, Ctrl-C as a key, and keys as escape codes.
        let raw = (savedInput & ~DWORD(ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT)) | DWORD(ENABLE_VIRTUAL_TERMINAL_INPUT)
        SetConsoleMode(input, raw)
        SetConsoleMode(output, savedOutput | DWORD(ENABLE_PROCESSED_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING | DISABLE_NEWLINE_AUTO_RETURN))
        write(SessionCodes.enter(fullscreen: fullscreen))
        let input = input
        DispatchQueue(label: "terminal.input").async {
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                var got: DWORD = 0
                guard ReadFile(input, &buffer, DWORD(buffer.count), &got, nil), got > 0 else {
                    DispatchQueue.main.async { onEvent(.terminate(1)) }
                    return
                }
                let bytes = Array(buffer[0..<Int(got)])
                DispatchQueue.main.async { onEvent(.input(bytes)) }
            }
        }
        // A change of size is not among the bytes: look four times a second.
        var last = size
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = self.size
            if now != last { last = now; onEvent(.resize) }
        }
        timer.resume()
        sizeTimer = timer
    }

    func write(_ text: String) {
        var bytes = Array(text.utf8), sent = 0
        while sent < bytes.count {
            var done: DWORD = 0
            let ok = bytes.withUnsafeMutableBytes { WriteFile(output, $0.baseAddress! + sent, DWORD($0.count - sent), &done, nil) }
            guard ok, done > 0 else { return }
            sent += Int(done)
        }
    }

    func stop() {
        guard started else { return }
        started = false
        sizeTimer?.cancel()
        write(SessionCodes.leave(fullscreen: fullscreen))
        SetConsoleMode(input, savedInput); SetConsoleMode(output, savedOutput)
        SetConsoleCP(savedInputPage); SetConsoleOutputCP(savedOutputPage)
    }
}

private extension String { var wide: [WCHAR] { Array(utf16) + [0] } }

func openTerminalSession() -> TerminalSession? { WindowsSession() }

/// libdispatch's handle for the main queue, and its own way to run what waits there.
@_silgen_name("_dispatch_get_main_queue_handle_4CF") private func mainQueueHandle() -> HANDLE?
@_silgen_name("_dispatch_main_queue_callback_4CF") private func drainMainQueue(_ message: UnsafeMutableRawPointer?)
func runMainQueueForever() -> Never {
    let handle = mainQueueHandle()
    while true {
        if WaitForSingleObject(handle, INFINITE) == WAIT_OBJECT_0 { drainMainQueue(nil) }
    }
}
#endif
