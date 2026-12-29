import SwiftMultiplatformRuntime
import SwiftMultiplatformTerminal

// vm=$(pick): the list is drawn on the terminal, the choice goes to standard output.
let names = ["nas-01", "media-02", "build-03", "backup-04"]

runTerminal(mode: .terminal) {
    let terminal = LocalTerminal.current
    Column {
        Text("Which VM?", style: .bold)
        Select(names) { choice in
            terminal.emit(names[choice])
            terminal.exit(0)
        }
    }
}
