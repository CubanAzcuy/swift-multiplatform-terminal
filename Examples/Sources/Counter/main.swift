import SwiftMultiplatformRuntime
import SwiftMultiplatformTerminal

@Composable
func Counter() {
    let count = remember { mutableStateOf(0) }
    Column(Modifier.padding(1), spacing: 1) {
        Text("Counter", style: .bold)
        Text("Count: \(count.value)")
        Row(spacing: 2) {
            Button("Increment") { count.value += 1 }
            Button("Reset") { count.value = 0 }
        }
        Text("Tab moves, Enter presses, Escape ends.", style: .dim)
    }
}

runTerminal { Counter() }
