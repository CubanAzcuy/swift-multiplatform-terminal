// The one place the rest of the library meets the operating system's terminal. One file for each system implements it.

enum SessionEvent {
    case input([UInt8])
    case resize
    /// A signal asks the program to end.
    case terminate(Int32)
}

protocol TerminalSession: AnyObject {
    var size: (columns: Int, rows: Int) { get }
    /// Keys one by one without echo, the cursor hidden, and with `fullscreen` the alternate screen. Events come on the main queue.
    func start(fullscreen: Bool, onEvent: @escaping (SessionEvent) -> Void)
    func write(_ text: String)
    /// Everything as it was. Safe to call twice.
    func stop()
}

enum SessionCodes {
    static func enter(fullscreen: Bool) -> String { (fullscreen ? "\u{1B}[?1049h\u{1B}[H" : "") + "\u{1B}[?25l" }
    /// Ends synchronized output and the colours, and shows the cursor again.
    static func leave(fullscreen: Bool) -> String { "\u{1B}[?2026l\u{1B}[0m\u{1B}[?25h" + (fullscreen ? "\u{1B}[?1049l" : "") }
}
