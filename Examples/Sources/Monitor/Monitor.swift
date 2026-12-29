import SwiftMultiplatformRuntime
import SwiftMultiplatformTerminal
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct VM: Hashable {
    var name: String, state: StatusKind, word: String, cpu: Double, memory: String
}

/// Where the list comes from. The real one would ask a hypervisor; this example never does.
protocol VMSource {
    func list() async -> [VM]
}

/// Five machines whose load moves a little with every reading, and this computer's own load average as a sixth.
final class FakeVMs: VMSource {
    private var reading = 0
    let withThisMachine: Bool
    init(withThisMachine: Bool = true) { self.withThisMachine = withThisMachine }

    func list() async -> [VM] {
        reading += 1
        func wave(_ base: Double, _ swing: Double, _ speed: Int) -> Double { min(1, max(0, base + swing * Double((reading * speed) % 7 - 3) / 3)) }
        var all = [
            VM(name: "nas-01", state: .ok, word: "running", cpu: wave(0.72, 0.2, 1), memory: "6.1G"),
            VM(name: "media-02", state: .ok, word: "running", cpu: wave(0.2, 0.1, 2), memory: "3.4G"),
            VM(name: "build-03", state: reading % 6 < 3 ? .ok : .paused, word: reading % 6 < 3 ? "running" : "paused", cpu: reading % 6 < 3 ? wave(0.9, 0.08, 3) : 0, memory: "1.0G"),
            VM(name: "backup-04", state: .off, word: "stopped", cpu: 0, memory: "-"),
            VM(name: "dns-05", state: reading % 9 == 8 ? .error : .ok, word: reading % 9 == 8 ? "failed" : "running", cpu: wave(0.05, 0.03, 1), memory: "0.2G"),
        ]
        #if !os(Windows)     // Windows has no load average
        if withThisMachine {
            var load = [Double](repeating: 0, count: 3)
            getloadavg(&load, 3)
            let cores = Double(max(1, sysconf(Int32(_SC_NPROCESSORS_ONLN))))
            all.append(VM(name: "this computer", state: .ok, word: "load \((load[0] * 100).rounded() / 100)", cpu: min(1, load[0] / cores), memory: "-"))
        }
        #endif
        return all
    }
}

/// The house pattern: a State, an Action, and `send`. The composable reads `state` and sends actions; it owns no work.
final class MonitorViewModel: ViewModel {
    struct State: Equatable {
        var vms: [VM] = []
        /// CPU readings by name, the newest last.
        var history: [String: [Double]] = [:]
        var paused = false
        var readings = 0
    }
    enum Action { case refresh, togglePause }

    private let store = mutableStateOf(State())
    var state: State { store.value }
    private let source: VMSource

    init(source: VMSource) { self.source = source }

    func send(_ action: Action) async {
        switch action {
        case .togglePause: store.value.paused.toggle()
        case .refresh:
            guard !state.paused else { return }
            let vms = await source.list()
            var next = state
            next.vms = vms; next.readings += 1
            for vm in vms { next.history[vm.name] = Array(((next.history[vm.name] ?? []) + [vm.cpu]).suffix(10)) }
            store.value = next
        }
    }
}

@Composable
func Monitor(source: @escaping () -> VMSource, every milliseconds: Int = 2000) {
    let model = viewModel(MonitorViewModel.self) { MonitorViewModel(source: source()) }
    // The probe is the clock: a reading every two seconds, and nothing in between.
    _ = rememberProbe(every: milliseconds) { await model.send(.refresh) }.latest
    let state = model.state
    Column {
        // A phone's terminal is about 40 columns wide: there the bar, the memory and the history give way to a number.
        let narrow = LocalTerminal.current.columns < 60
        Table(state.vms, id: \.name) { vm in
            Field("VM", .fill) { Text(vm.name, maxLines: 1, softWrap: false) }
            Field("STATE") { Status(vm.state, vm.word) }
            if narrow {
                Field("CPU", alignment: .end) { Text(vm.state == .off ? "-" : "\(Int((vm.cpu * 100).rounded()))%" + (vm.cpu >= 0.9 ? "!!" : vm.cpu >= 0.7 ? "!" : "")) }
            } else {
                Field("CPU", .fixed(17)) { if vm.state == .off { Text("-", style: .dim) } else { Gauge(vm.cpu) } }
                Field("MEM", alignment: .end) { Text(vm.memory) }
                Field("LAST 10", .fixed(10)) { Sparkline(state.history[vm.name] ?? [], width: 10, maximum: 1) }
            }
        }
        Shortcut("p", state.paused ? "resume" : "pause") { Task { @MainActor in await model.send(.togglePause) } }
        Row(spacing: 3) {
            Text(state.paused ? "paused" : narrow ? "reading \(state.readings)" : "reading \(state.readings), every \(milliseconds / 1000) s", style: .dim)
            KeyHints()
        }
    }
}
