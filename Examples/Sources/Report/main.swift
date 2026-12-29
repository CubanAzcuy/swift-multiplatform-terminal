// A tool that uses Foundation next to the terminal library: Process, FileManager, JSONDecoder, Date and the URLSession types.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftMultiplatformRuntime
import SwiftMultiplatformTerminal

struct Release: Decodable, Hashable {
    var name: String
    var published: Date
    var size: Int
}

struct Entry: Hashable {
    var name: String, bytes: Int, changed: Date
}

/// Foundation's own Process, on a thread of its own so that the main thread stays free. Only `echo`: nothing is changed.
func releasesFromACommand() async throws -> [Release] {
    let json = #"[{"name":"alpha","published":"2026-11-02T08:30:00Z","size":18200},{"name":"beta","published":"2026-12-20T17:05:00Z","size":20480}]"#
    let data: Data = try await withCheckedThrowingContinuation { done in
        DispatchQueue.global().async {
            do {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: "/bin/echo")
                process.arguments = [json]
                process.standardOutput = pipe
                try process.run()
                let out = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                done.resume(returning: out)
            } catch { done.resume(throwing: error) }
        }
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode([Release].self, from: data)
}

func entries(of folder: String) -> [Entry] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    return names.sorted().prefix(5).map { name in
        let attributes = try? FileManager.default.attributesOfItem(atPath: folder + "/" + name)
        return Entry(name: name, bytes: (attributes?[.size] as? NSNumber)?.intValue ?? 0, changed: attributes?[.modificationDate] as? Date ?? Date(timeIntervalSince1970: 0))
    }
}

/// The request a real tool would send. It is only made, never sent: this example does not touch the network.
func request() -> URLRequest {
    var request = URLRequest(url: URL(string: "https://example.invalid/releases.json")!)
    request.timeoutInterval = URLSessionConfiguration.ephemeral.timeoutIntervalForRequest
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    return request
}

func day(_ date: Date) -> String {
    let format = DateFormatter()
    format.dateFormat = "yyyy-MM-dd"
    format.timeZone = TimeZone(identifier: "UTC")
    return format.string(from: date)
}

@Composable
func Report() {
    let releases = remember { mutableStateOf(nil as [Release]?) }
    let problem = remember { mutableStateOf(nil as String?) }
    let terminal = LocalTerminal.current
    LaunchedEffect(0) { _ in
        terminal.beginWork()
        do { releases.value = try await releasesFromACommand() } catch { problem.value = "\(error)" }
        terminal.endWork()
    }
    Column(spacing: 1) {
        if let problem = problem.value { Status(.error, problem) }
        if let releases = releases.value {
            Table(releases, id: \.name) { release in
                Field("RELEASE", .fill) { Text(release.name) }
                Field("PUBLISHED") { Text(day(release.published)) }
                Field("SIZE", alignment: .end) { Text("\(release.size / 1024) KB") }
            }
        } else if problem.value == nil {
            Row(spacing: 1) { Spinner(); Text("asking a command") }
        }
        Table(entries(of: "/etc"), id: \.name) { entry in
            Field("IN /etc", .fill) { Text(entry.name, maxLines: 1, softWrap: false) }
            Field("BYTES", alignment: .end) { Text("\(entry.bytes)") }
        }
        Text("would ask \(request().url!.host!) with a \(Int(request().timeoutInterval)) s limit; \(String(describing: URLSession.self)) is here and is not used", style: .dim)
    }
}

runTerminal { Report() }
