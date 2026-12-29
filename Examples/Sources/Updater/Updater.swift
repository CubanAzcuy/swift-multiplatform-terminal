import SwiftMultiplatformRuntime
import SwiftMultiplatformTerminal

let updaterOptions = ToolOptions("updater", version: "0.1", summary: "Five steps of a pretend update, with harmless commands.")
    .flag("yes", short: "y", help: "Install without asking")

/// Each step is a job; a job starts when the one before it has succeeded. A step that ends settles into the scrollback.
/// With UPDATER_FAIL set the tests fail, the rest is skipped and the exit code is 1; in a terminal `r` runs them again.
/// UPDATER_FAIL=once fails the first attempt only.
@Composable
func Updater(_ options: ToolOptions) {
    let fetch = rememberJob("/bin/sh", "-c", "sleep 1; echo fetched 3 packages")
    let build = rememberJob("/bin/sh", "-c", "for i in $(seq 1 40); do echo compiling module $i of 40; sleep 0.05; done", after: fetch)
    let test = rememberJob("/bin/sh", "-c", """
        sleep 1
        once="${TMPDIR:-/tmp}/updater-failed-$PPID"
        if [ "$UPDATER_FAIL" = once ] && [ -e "$once" ]; then rm -f "$once"; UPDATER_FAIL=; fi
        if [ -n "$UPDATER_FAIL" ]; then touch "$once"; echo '2 tests failed' >&2; exit 3; fi
        echo all tests passed
        """, after: build)
    let approved = remember { mutableStateOf(nil as Bool?) }
    let install = rememberJob("/bin/sh", "-c", "sleep 1; echo installed", after: test, when: approved.value == true)
    let restart = rememberJob("/bin/sh", "-c", "sleep 0.5; echo services are up", after: install)
    Column {
        Step("Fetch packages", fetch) { Tail(fetch, lines: 3) }
        Step("Build", build) { Tail(build, lines: 3) }
        Step("Run tests", test) { Tail(test, lines: 3) }
        if test.state.succeeded, approved.value == nil {
            Confirm("Install and restart the services?", answeredBy: options.has("yes"), flag: "--yes") { yes in
                approved.value = yes
                if !yes { install.skip() }
            }
        }
        Step("Install", install) { Tail(install, lines: 3) }
        Step("Restart services", restart) { Tail(restart, lines: 3) }
        ProgressBar(of: [fetch, build, test, install, restart], width: 30)
        Shortcut("r", "retry the tests", enabled: test.state.failed) { test.restart() }
        KeyHints()
    }
}
