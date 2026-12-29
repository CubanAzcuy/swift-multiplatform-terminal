import SwiftMultiplatformTerminal

let monitorOptions = ToolOptions("monitor", summary: "A table of pretend VMs that refreshes every two seconds.")
    .flag("fullscreen", short: "f", help: "Take the whole terminal")
if case let .run(options) = monitorOptions.parse(Array(CommandLine.arguments.dropFirst())) {
    runTerminal(fullscreen: options.has("fullscreen"), quitOn: "q") { Monitor(source: { FakeVMs() }) }
}
runTerminal(monitorOptions) { _ in }     // prints the help, the version or the usage error
