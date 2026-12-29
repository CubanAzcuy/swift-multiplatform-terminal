// The parts small tools are made of: steps, the tail of a command's output, progress, questions, a table of live values.
import SwiftMultiplatformRuntime

@Composable
public func Button(_ label: String, modifier: Modifier = Modifier(), onClick: @escaping () -> Void) {
    Text("[ \(label) ]", modifier: modifier.meaning(Meaning(role: "button", label: label)).clickable(onClick))
}

/// A counter that goes up about ten times a second while it is on screen, and not at all without a terminal.
/// With no spinner and no probe on screen, nothing wakes the program between two keys.
@Composable
func rememberTick() -> Int {
    let terminal = LocalTerminal.current
    let tick = remember { mutableStateOf(0) }
    LaunchedEffect(0) { _ in
        guard terminal.isInteractive else { return }
        while !Task.isCancelled {
            do { try await delay(100) } catch { return }
            tick.value += 1
        }
    }
    return tick.value
}

private let spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

/// Turns while it is shown. Without a terminal it is a plain `*`.
@Composable
public func Spinner(color: Color? = .cyan) {
    let tick = rememberTick()
    Text(LocalTerminal.current.isInteractive ? spinnerFrames[tick % spinnerFrames.count] : "*", color: color)
}

/// 1.2s, 48s, 3m05s.
public func formatDuration(milliseconds: Int) -> String {
    let ms = max(0, milliseconds)
    if ms < 10_000 { return "\(ms / 1000).\(ms % 1000 / 100)s" }
    if ms < 60_000 { return "\(ms / 1000)s" }
    let seconds = ms / 1000 % 60
    return "\(ms / 60_000)m\(seconds < 10 ? "0" : "")\(seconds)s"
}

// MARK: - Steps

/// One step of a tool: waiting, then running with a spinner, the time so far and `detail` under it, then done or failed.
/// When its job ends the row settles: it is printed once with a tick or a cross and its time, and leaves the live area.
@Composable
public func Step(_ title: String, _ job: Job, detail: @escaping () -> Void = {}) {
    let state = job.state
    var word = "waiting", value: String?
    switch state {
    case .waiting: break
    case .running: word = "running"
    case let .done(ms): word = "ok"; value = formatDuration(milliseconds: ms)
    case let .failed(ms, code): word = "FAIL"; value = formatDuration(milliseconds: ms) + " exit \(code)"
    case .skipped: word = "skipped"
    }
    // A step that is run again is a new row: the one that failed stays in the scrollback as it was.
    key(job.attempt) {
        Column(Modifier.meaning(Meaning(role: "step", label: title, value: value, state: word)).settled(state.isFinished)) {
            Row(spacing: 1) {
                switch state {
                case .waiting:
                    Text("○", style: .dim)
                    Text(title, style: .dim, maxLines: 1)
                case let .running(since):
                    Spinner()
                    Text(title, maxLines: 1)
                    RunningTime(since)
                case .done:
                    Text("✓", color: .green)
                    Text(title, maxLines: 1)
                    Text(value ?? "", style: .dim)
                case .failed:
                    Text("✗", color: .red)
                    Text(title, maxLines: 1)
                    Text(value ?? "", color: .red)
                case .skipped:
                    Text("-", style: .dim)
                    Text(title, style: .dim, maxLines: 1)
                    Text("skipped", style: .dim)
                }
            }
            if state.isRunning { Box(Modifier.padding(left: 2)) { detail() } }
        }
    }
}

@Composable
func RunningTime(_ since: Int) {
    _ = rememberTick()
    Text(formatDuration(milliseconds: LocalTerminal.current.milliseconds - since), style: .dim)
}

/// The last lines a job wrote, each on one row.
@Composable
public func Tail(_ job: Job, lines: Int = 5) { Tail(job.lines.map(\.text), lines: lines) }

@Composable
public func Tail(_ all: [String], lines: Int = 5) {
    Column {
        for line in all.suffix(lines) { Text("│ " + line, style: .dim, maxLines: 1, softWrap: false) }
    }
}

// MARK: - Bars

private func bar(_ modifier: Modifier, _ value: Double, width: Int?, label: String, color: Color?) {
    let cells = textWidth(label)
    Draw(modifier, size: { most, _ in (min(most, (width ?? (most < unbounded ? max(1, most - cells) : 20)) + cells), 1) }) { scope in
        let room = max(0, scope.width - cells), filled = Int((Double(room) * value).rounded())
        scope.write(String(repeating: "█", count: filled), color: color)
        scope.write(String(repeating: "░", count: room - filled), column: filled, style: .dim)
        scope.write(label, column: room)
    }
}
private func percent(_ value: Double) -> String { let p = "\(Int((value * 100).rounded()))"; return String(repeating: " ", count: max(0, 4 - p.count)) + p + "%" }
private func unit(_ v: Double) -> Double { min(max(v.isNaN ? 0 : v, 0), 1) }

/// A bar of `width` cells (all the room when nil) with the percentage after it.
@Composable
public func ProgressBar(_ fraction: Double, modifier: Modifier = Modifier(), width: Int? = nil, color: Color? = .green) {
    let value = unit(fraction)
    bar(modifier.meaning(Meaning(role: "progress", label: "progress", value: "\(Int((value * 100).rounded()))%")), value, width: width, label: percent(value), color: color)
}

/// How many of `jobs` have ended.
@Composable
public func ProgressBar(of jobs: [Job], modifier: Modifier = Modifier(), width: Int? = nil, color: Color? = .green) {
    // Done means done: a step that failed or was skipped does not fill the bar.
    let ended = jobs.filter(\.state.succeeded).count
    bar(modifier.meaning(Meaning(role: "progress", label: "progress", value: "\(ended) of \(jobs.count)")), jobs.isEmpty ? 0 : Double(ended) / Double(jobs.count),
        width: width, label: " \(ended) of \(jobs.count)", color: jobs.contains(where: \.state.failed) ? .red : color)
}

/// A share of something that has a limit: green, yellow from `warnAt` on and red from `critAt` on, with `!` and `!!` after the number
/// so that it reads without colour.
@Composable
public func Gauge(_ fraction: Double, modifier: Modifier = Modifier(), width: Int? = 10, warnAt: Double = 0.7, critAt: Double = 0.9) {
    let value = unit(fraction), level = value >= critAt ? 2 : value >= warnAt ? 1 : 0
    bar(modifier.meaning(Meaning(role: "gauge", label: "gauge", value: "\(Int((value * 100).rounded()))%", state: ["ok", "warning", "critical"][level])), value, width: width,
        label: percent(value) + ["  ", "! ", "!!"][level], color: [Color.green, .yellow, .red][level])
}

/// The last values as a row of small bars, the newest at the right.
public func sparkline(_ values: [Double], width: Int, maximum: Double? = nil) -> String {
    let bars = Array("▁▂▃▄▅▆▇█"), shown = values.suffix(width), top = max(maximum ?? (shown.max() ?? 0), 0.000001)
    return String(repeating: " ", count: max(0, width - shown.count)) + String(shown.map { bars[min(7, max(0, Int(($0 / top * 8).rounded(.down))))] })
}

@Composable
public func Sparkline(_ values: [Double], width: Int = 10, maximum: Double? = nil, color: Color? = nil) {
    Text(sparkline(values, width: width, maximum: maximum), color: color, maxLines: 1, softWrap: false)
}

/// A state with a shape of its own as well as a colour.
public enum StatusKind: String, Hashable, Sendable { case ok, warning, error, paused, off
    public var marker: String { switch self { case .ok: "●"; case .warning: "▲"; case .error: "✕"; case .paused: "◐"; case .off: "○" } }
    public var color: Color? { switch self { case .ok: .green; case .warning: .yellow; case .error: .red; case .paused: .blue; case .off: .gray } }
}

@Composable
public func Status(_ kind: StatusKind, _ label: String) {
    Text(kind.marker + " " + label, modifier: Modifier.meaning(Meaning(role: "status", label: label, state: kind.rawValue)), color: kind.color, maxLines: 1, softWrap: false)
}

// MARK: - Questions

/// A yes or no question. `y`, `n`, or Enter for the default.
/// `answeredBy` is the parameter that answers it (`--yes`): when true nothing is asked. Without a terminal and without it, the tool
/// ends with code 2 and names `flag` if one is given, and otherwise takes the default. It never waits for a key that cannot come.
@Composable
public func Confirm(_ question: String, defaultAnswer: Bool = true, answeredBy: Bool = false, flag: String? = nil, onAnswer: @escaping (Bool) -> Void) {
    let terminal = LocalTerminal.current
    LaunchedEffect(0) { _ in
        if answeredBy { onAnswer(true) }
        else if !terminal.isInteractive {
            if let flag { terminal.log("No terminal to ask \"\(question)\": pass \(flag) to answer yes."); terminal.finish(code: 2) } else { onAnswer(defaultAnswer) }
        }
    }
    if !answeredBy, terminal.isInteractive {
        Row(Modifier.focusable(highlight: false).onKeyEvent { event in
            switch event.key {
            case .character("y"), .character("Y"): onAnswer(true)
            case .character("n"), .character("N"): onAnswer(false)
            case .enter: onAnswer(defaultAnswer)
            default: return false
            }
            return true
        }, spacing: 1) {
            Text("?", color: .cyan, style: .bold)
            // One text, so that a narrow terminal wraps it between words and the hint stays whole.
            Text(question + (defaultAnswer ? " [Y/n]" : " [y/N]"))
        }
    }
}

/// A key that does something while this is on screen and `enabled`. The focused node and its parents get keys first,
/// so typing into a prompt never sets one off.
public func Shortcut(_ key: Character, _ label: String, enabled: Bool = true, action: @escaping () -> Void) {
    Shortcut(Key.character(key), label, enabled: enabled, action: action)
}
/// The same for a key that is not a letter: `Shortcut(.control("f"), "favourite") { }`. Such a key also works while a text field has the focus.
public func Shortcut(_ key: Key, _ label: String, enabled: Bool = true, action: @escaping () -> Void) {
    Box(Modifier().adding(.shortcut(key: key, label: label, enabled: enabled, action: action)))
}

/// The footer, written from the shortcuts that are declared: `r retry · q quit`.
public func KeyHints() {
    func hints() -> String { Terminal.current?.host?.keyHints ?? "" }
    // No keys, no row.
    Draw(size: { most, _ in hints().isEmpty ? (0, 0) : (min(most, textWidth(hints())), 1) }) { scope in scope.write(hints(), style: .dim) }
}

/// One of a short list: arrows move, Enter chooses. Without a terminal it chooses `initial` at once.
@Composable
public func Select(_ items: [String], initial: Int = 0, onChoose: @escaping (Int) -> Void) {
    let terminal = LocalTerminal.current
    let at = remember { mutableStateOf(min(max(initial, 0), max(items.count - 1, 0))) }
    LaunchedEffect(0) { _ in if !terminal.isInteractive { onChoose(at.value) } }
    Column(Modifier.focusable(highlight: false).onKeyEvent { event in
        switch event.key {
        case .up, .character("k"): at.value = max(0, at.value - 1)
        case .down, .character("j"): at.value = min(items.count - 1, at.value + 1)
        case .home: at.value = 0
        case .end: at.value = max(0, items.count - 1)
        case .enter, .character(" "): onChoose(at.value)
        default: return false
        }
        return true
    }) {
        for (i, item) in items.enumerated() {
            if i == at.value { Text("❯ " + item, color: .cyan, style: .bold, maxLines: 1) }
            else { Text("  " + item, maxLines: 1) }
        }
    }
}

// MARK: - Table

/// Columns that line up: `fixed(n)` cells wide, as wide as their widest content (`fit`), or sharing what is left (`fill`).
/// When the terminal is narrow the `fill` columns give way first, then the widest `fit` one.
final class TableLayout: Layout {
    var spacing = 2
    private var widths: [Int] = [], titles: [(String, Alignment)] = []

    override func measure(_ node: Node, _ c: Constraints) -> Size {
        let cells = node.shown
        guard let first = cells.first?.modifier.field else { widths = []; titles = []; return Size() }
        // A row ends where the first column's title comes again.
        let count = cells.dropFirst().firstIndex { $0.modifier.field?.title == first.title } ?? cells.count
        let fields = cells.prefix(count).map { $0.modifier.field ?? ("", .fit, .start) }
        titles = fields.map { ($0.title, $0.alignment) }
        widths = fields.enumerated().map { i, f -> Int in
            if case let .fixed(n) = f.width { return n }
            var widest = textWidth(f.title)
            for at in stride(from: i, to: cells.count, by: count) { widest = max(widest, cells[at].measure(Constraints()).width) }
            return widest
        }
        if c.maxWidth < unbounded {
            let fills = fields.indices.filter { fields[$0].width == .fill }
            let room = c.maxWidth - spacing * max(0, count - 1)
            if !fills.isEmpty {
                // What is left over, but not less than a few cells of its content: after that the widest column gives way.
                let least = fills.map { min(widths[$0], 6) }
                let rest = max(least.reduce(0, +), room - fields.indices.filter { !fills.contains($0) }.reduce(0) { $0 + widths[$1] })
                for (k, i) in fills.enumerated() { widths[i] = max(least[k], rest / fills.count + (k < rest % fills.count ? 1 : 0)) }
            }
            while widths.reduce(0, +) > room {
                guard let widest = fields.indices.filter({ if case .fixed = fields[$0].width { false } else { widths[$0] > 1 } }).max(by: { widths[$0] < widths[$1] }) else { break }
                widths[widest] -= 1
            }
        }
        var y = 1, i = 0
        while i < cells.count {
            var x = 0, tall = 1
            for column in 0..<count where i + column < cells.count {
                let cell = cells[i + column], w = widths[column]
                let s = cell.measure(Constraints(minWidth: w, maxWidth: w, minHeight: 0, maxHeight: unbounded))
                cell.x = x; cell.y = y
                x += w + spacing; tall = max(tall, s.height)
            }
            y += tall; i += count
        }
        return Size(width: widths.reduce(0, +) + spacing * max(0, count - 1), height: y)
    }

    override func draw(_ node: Node, _ canvas: inout Canvas, _ x: Int, _ y: Int) {
        var at = x
        for (i, title) in titles.enumerated() where i < widths.count {
            let text = wrapText(title.0, width: max(1, widths[i]), maxLines: 1, softWrap: false).first ?? ""
            if widths[i] > 0 { canvas.write(text, at + title.1.offset(widths[i], textWidth(text)), y, style: [.bold, .dim]) }
            at += widths[i] + spacing
        }
    }
}

/// A header and a row for each item. `row` names the columns with `Field`; each row is kept by its `id`.
public func Table<Item, ID: Hashable>(_ items: [Item], id: KeyPath<Item, ID>, modifier: Modifier = Modifier(), spacing: Int = 2, row: (Item) -> Void) {
    ComposeNode(factory: { Node(TableLayout()) }, update: {
        $0.set(modifier.meaning(Meaning(role: "table", label: "table", value: "\(items.count) rows"))) { node, value in node.modifier = value }
        $0.set(spacing) { node, value in (node.layout as! TableLayout).spacing = value; node.invalidate() }
    }) {
        for item in items { key(AnyHashable(item[keyPath: id])) { row(item) } }
    }
}

/// One cell of a table's row, under the column `title`. What does not fit is cut off, text with an ellipsis.
public func Field(_ title: String, _ width: FieldWidth = .fit, alignment: Alignment = .start, content: () -> Void) {
    Box(Modifier().adding(.field(title: title, width: width, alignment: alignment)), horizontal: alignment, content: content)
}
