# Swift Multiplatform Terminal

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
![State: experimental](https://img.shields.io/badge/state-experimental-orange)

Small terminal tools written like [Swift Multiplatform](https://github.com/CubanAzcuy/swift-multiplatform) screens: an updater with steps, a build
wrapper, a table that refreshes. It draws under the prompt like a script does, and it stays a good script: an exit code, plain text when piped, Ctrl-C
that stops what it started.

> [!WARNING]
> **Vibe coded and highly experimental.** Almost all of this code was written by AI, directed by one person. It is for home lab tooling, not for products.
> Windows code is written and has never been compiled.

```swift
import SwiftMultiplatformRuntime
import SwiftMultiplatformTerminal

runTerminal {
    let fetch = rememberJob("git", "pull")
    let build = rememberJob("swift", "build", after: fetch)
    Column {
        Step("Fetch", fetch) { Tail(fetch, lines: 3) }
        Step("Build", build) { Tail(build, lines: 3) }
        ProgressBar(of: [fetch, build])
    }
}
```

```
✓ Fetch 1.2s
⠼ Build 0.4s
  │ Compiling module 7 of 40
███████████████░░░░░░░░░░░░░░░ 1 of 2
```

- **Work is state.** A `Job` is a command; a `Probe` is a reading taken again and again. The screen is a function of both.
- **Rows settle.** A step that ended is printed once and scrolls away with the terminal; only what is still moving is redrawn.
- **A script first.** The program ends when its work ends. Exit code 0, 1 when a job failed, 2 for a wrong parameter or a question nobody can
  answer, 130 after Ctrl-C, 143 after SIGTERM. Piped to a file it prints plain lines (`ok Build 2.4s`) and no escape codes.
- **It only needs the runtime**: no Skia, no window, no UI library. It uses Foundation for processes.

## From nothing to a running tool

You need Swift 6 on macOS or Linux.

```sh
mkdir updater && cd updater
swift package init --type executable
```

`Package.swift`:

```swift
// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "updater",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/CubanAzcuy/swift-multiplatform-terminal.git", branch: "main"),
        .package(url: "https://github.com/CubanAzcuy/swift-multiplatform.git", branch: "main"),
    ],
    targets: [
        .executableTarget(name: "updater", dependencies: [
            .product(name: "SwiftMultiplatformTerminal", package: "swift-multiplatform-terminal"),
            .product(name: "SwiftMultiplatformRuntime", package: "swift-multiplatform"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
```

Put the code above into `Sources/updater/main.swift`, then:

```sh
swift run updater            # the first build takes a few minutes: it builds swift-syntax for the @Composable macro
swift build -c release       # .build/release/updater is the tool; copy it where your scripts are
```

### Or one file

```sh
Tools/terminal-tool updater.swift --yes
```

keeps one package for all such files in `~/.cache/swift-multiplatform-terminal`, builds a file when it changed and runs it. The very first run builds
the library (about two minutes); after that a new file takes seconds and an unchanged one starts at once. Needs `sh`: not for Windows yet.

## What is in it

| | |
|---|---|
| Layout | `Column`, `Row`, `Box`, `Spacer`, `Text`, `Modifier` (`padding`, `fixed`, `fill`, `border`, `background`, `focusable`, `clickable`) |
| Work | `rememberJob`, `Step`, `Tail`, `ProgressBar`, `Spinner`, `log`, `emit` |
| Live values | `rememberProbe`, `Table` and `Field`, `Gauge`, `Sparkline`, `Status` |
| Questions | `Confirm`, `Select`, `Button`, `Shortcut`, `KeyHints` |
| A whole screen | `TextField`, `SelectableList` with `rememberListState()`, `Panel("Title")`, `Terminal.rows`, `Key.shift` for Shift with the arrows, `Terminal.handlesControlC` for an app with unsaved work; `runTerminal(fullscreen: true)` gives the root every row and column |
| Secrets, dialogs, long text, Back | `TextField(mask: "•")` never draws or settles what is typed; `Dialog("Title") { }` over a screen, with `Modifier.focusedWhenShown()` on its field; `Modifier.verticalScroll(rememberScrollState())`; `BackHandler { }` gets Escape before the program ends, and is something the program waits for |
| The tool | `runTerminal`, `ToolOptions` (flags, options, `--help`, `--plain`, `--no-color`, `--version`), `terminal.exit`, `fail`, `finish(code:)` |
| Another program on the same screen | `terminal.lendScreen()` stops drawing and leaves the screen to a program the app started (a video player, an editor) while keys still come to the app; `terminal.takeBackScreen()`, once that program has ended, sets the screen up again and draws everything at the size it has now; `TerminalTest.isScreenLent` |
| Tests | `TerminalTest`: frames as text, keys, a clock you move by hand, fake commands |

`viewModel { }` from the runtime works: the terminal is the store's owner and clears it at the end.

## A script's manners

- `runTerminal(fullscreen: true)` takes the whole terminal (the alternate screen) and gives it back.
- The screen is drawn on `/dev/tty`. With `runTerminal(mode: .terminal)` a tool draws there even when its output is captured, and `emit("...")`
  writes its result to standard output: `vm=$(pick)`.
- `Confirm("Install?", answeredBy: options.has("yes"), flag: "--yes")` asks in a terminal, is skipped by the flag, and without either ends with code 2
  and says which flag to pass.
- `NO_COLOR` and `--no-color` turn colours off. Gauges and statuses carry `!`, `!!` and words, so nothing is said by colour alone.

## Examples

```sh
cd Examples
swift run Counter            # a button and a number
swift run Updater            # five steps with harmless commands; UPDATER_FAIL=1 makes the tests fail, r tries again
swift run Updater --yes > log.txt
swift run Monitor            # pretend VMs and this computer's load, every two seconds; -f for the whole terminal
vm=$(.build/debug/Pick)      # a list on the terminal, the choice on standard output
swift run Report             # the same with Foundation: Process, FileManager, JSONDecoder
```

## RexCode

A code reader and editor for one file, in this package: line numbers, Swift colours, selection, undo.

```sh
swift run RexCode Package.swift
```

| Key | |
|---|---|
| Arrows, PageUp, PageDown, Home, End | move; with Shift they select |
| Ctrl-T, Ctrl-B | to the start, to the end |
| Ctrl-A | select all |
| Ctrl-Z, Ctrl-Y | undo, redo |
| Ctrl-S | save |
| Ctrl-Q | quit; asks when something is unsaved |

## Test

```sh
swift test
cd Examples && swift test
```

To work on several of these repos at once, put them side by side under their own names and set `SWIFT_MULTIPLATFORM_LOCAL` to that folder. Without it
the neighbours come from GitHub.

## License

[Apache License 2.0](LICENSE). [NOTICE](NOTICE) says what this builds on.
