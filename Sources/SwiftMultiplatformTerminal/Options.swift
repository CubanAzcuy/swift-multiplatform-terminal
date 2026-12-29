// What a tool is started with: flags, options with a value, and plain arguments, with the help text made from the same list.
// A plain description in place of property wrappers: Swift cannot list a struct's wrapped properties without Mirror tricks,
// and a list reads the same and is a third of the code.

/// What every tool takes without declaring it.
enum ToolFlags {
    nonisolated(unsafe) static var plain = false, events = false, noColor = false
}

public struct ToolOptions {
    public enum Kind { case flag(short: Character?), option(placeholder: String), argument }
    public struct Parameter { var name: String, kind: Kind, help: String }

    public let name: String, version: String, summary: String
    private(set) var parameters: [Parameter] = []
    private var flags: Set<String> = [], values: [String: String] = [:], positionals: [String] = []

    public init(_ name: String, version: String = "0.1", summary: String = "") { self.name = name; self.version = version; self.summary = summary }

    /// `--yes`, or `-y` with `short`.
    public func flag(_ name: String, short: Character? = nil, help: String = "") -> ToolOptions { adding(Parameter(name: name, kind: .flag(short: short), help: help)) }
    /// `--only build` or `--only=build`.
    public func option(_ name: String, placeholder: String = "value", help: String = "") -> ToolOptions { adding(Parameter(name: name, kind: .option(placeholder: placeholder), help: help)) }
    /// A plain argument, by its place.
    public func argument(_ name: String, help: String = "") -> ToolOptions { adding(Parameter(name: name, kind: .argument, help: help)) }
    private func adding(_ p: Parameter) -> ToolOptions { var o = self; o.parameters.append(p); return o }

    public func has(_ flag: String) -> Bool { flags.contains(flag) }
    public subscript(_ name: String) -> String? {
        if let v = values[name] { return v }
        let places = parameters.filter { if case .argument = $0.kind { true } else { false } }.map(\.name)
        guard let at = places.firstIndex(of: name), at < positionals.count else { return nil }
        return positionals[at]
    }

    public var help: String {
        var usage = "Usage: \(name) [options]", lines: [(String, String)] = []
        for p in parameters {
            switch p.kind {
            case let .flag(short): lines.append(((short.map { "-\($0), " } ?? "") + "--\(p.name)", p.help))
            case let .option(placeholder): lines.append(("--\(p.name) <\(placeholder)>", p.help))
            case .argument: usage += " [\(p.name)]"; lines.append((p.name, p.help))
            }
        }
        lines += [("--plain", "Plain text, as when piped"), ("--events", "One line of JSON for every step"), ("--no-color", "No colours"),
                  ("--version", "Print the version"), ("-h, --help", "Print this")]
        let wide = lines.map(\.0.count).max() ?? 0
        return ([summary.isEmpty ? nil : summary, usage, ""].compactMap { $0 } + lines.map { "  " + $0.0 + String(repeating: " ", count: wide - $0.0.count + 2) + $0.1 }).joined(separator: "\n")
    }

    public enum Outcome { case run(ToolOptions), print(String), usageError(String) }

    /// Reads the arguments (without the program's name). Help and the version are text to print; anything unknown is a usage error.
    public func parse(_ arguments: [String]) -> Outcome {
        var out = self, i = 0, onlyPlaces = false
        ToolFlags.plain = false; ToolFlags.events = false; ToolFlags.noColor = false
        while i < arguments.count {
            let a = arguments[i]; i += 1
            if onlyPlaces || !a.hasPrefix("-") || a == "-" { out.positionals.append(a); continue }
            if a == "--" { onlyPlaces = true; continue }
            switch a {
            case "--help", "-h": return .print(help)
            case "--version": return .print("\(name) \(version)")
            case "--plain": ToolFlags.plain = true; continue
            case "--events": ToolFlags.events = true; continue
            case "--no-color": ToolFlags.noColor = true; continue
            default: break
            }
            let long = a.hasPrefix("--"), body = String(a.dropFirst(long ? 2 : 1))
            let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let p = parameters.first(where: { p in
                if case let .flag(short) = p.kind, !long { return short.map(String.init) == parts[0] }
                if case .argument = p.kind { return false }
                return long && p.name == parts[0]
            }) else { return .usageError("Unknown option \(a)") }
            switch p.kind {
            case .flag: out.flags.insert(p.name)
            case .option:
                if parts.count == 2 { out.values[p.name] = parts[1] }
                else if i < arguments.count { out.values[p.name] = arguments[i]; i += 1 }
                else { return .usageError("--\(p.name) needs a value") }
            case .argument: break
            }
        }
        let places = parameters.filter { if case .argument = $0.kind { true } else { false } }.count
        if out.positionals.count > places { return .usageError("Unexpected argument \(out.positionals[places])") }
        return .run(out)
    }
}

/// Reads the process's arguments before anything is drawn: help and the version are printed, a wrong parameter prints the usage
/// and ends with code 2, and otherwise `content` runs with what was given.
public func runTerminal(_ options: ToolOptions, fullscreen: Bool = false, mode: TerminalMode = .automatic, quitOn: Character? = nil,
                        _ content: @escaping (ToolOptions) -> Void) -> Never {
    switch options.parse(Array(CommandLine.arguments.dropFirst())) {
    case let .print(text): writeStandardOutput(text + "\n"); terminate(0)
    case let .usageError(message): writeStandardError(message + "\n\n" + options.help + "\n"); terminate(2)
    case let .run(parsed): runTerminal(fullscreen: fullscreen, mode: mode, quitOn: quitOn) { content(parsed) }
    }
}
