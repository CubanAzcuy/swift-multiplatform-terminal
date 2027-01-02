// rexcode file: read and edit one text file in the terminal.
import Foundation
import SwiftMultiplatformTerminal

let options = ToolOptions("rexcode", summary: "Read and edit a text file.").argument("file", help: "The file to open")

switch options.parse(Array(CommandLine.arguments.dropFirst())) {
case let .print(text):
    print(text)
case let .usageError(message):
    FileHandle.standardError.write(Data((message + "\n\n" + options.help + "\n").utf8))
    exit(2)
case let .run(parsed):
    guard let path = parsed["file"] else {
        FileHandle.standardError.write(Data((options.help + "\n").utf8))
        exit(2)
    }
    do {
        let editor = try Editor(path: path)
        // On the terminal itself even when the output is captured: an editor has nothing to print.
        runTerminal(fullscreen: true, mode: .terminal) {
            let terminal = LocalTerminal.current
            if terminal.isInteractive { RexCodeView(editor) }
            // Not `fail`: this runs while the program is still being put together, and it ends by itself.
            else { terminal.exitCode = 1; terminal.log("rexcode needs a terminal") }
        }
    } catch {
        FileHandle.standardError.write(Data((((error as? DocumentError)?.message ?? "\(error)") + "\n").utf8))
        exit(1)
    }
}
