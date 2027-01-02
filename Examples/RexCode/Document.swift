// A file on disk: read whole, and saved through a temporary file next to it that then takes its name.
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct DocumentError: Error, Equatable {
    var message: String
    /// The file on disk is not what was read or last saved.
    var changedOnDisk = false
}

private let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

struct Document {
    let path: String
    private var marked = false
    /// What the file held when it was read or last saved; nil when there was none.
    private var onDisk: [UInt8]?

    /// The document and its text. A path where nothing is yet is an empty new file.
    static func open(_ path: String) throws -> (Document, String) {
        var document = Document(path: path)
        var bytes = try read(path)
        document.onDisk = bytes
        if bytes?.starts(with: byteOrderMark) == true { document.marked = true; bytes?.removeFirst(3) }
        let content = bytes ?? []
        let text = String(decoding: content, as: UTF8.self)
        // Text only: what cannot be written back as it was must not be opened.
        guard !content.contains(0), text.utf8.elementsEqual(content) else { throw DocumentError(message: "\(path): not a UTF-8 text file") }
        return (document, text)
    }

    private static func read(_ path: String) throws -> [UInt8]? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return nil }
        if isFolder.boolValue { throw DocumentError(message: "\(path): is a folder") }
        do { return [UInt8](try Data(contentsOf: URL(fileURLWithPath: path))) }
        catch { throw DocumentError(message: "\(path): \(error.localizedDescription)") }
    }

    /// Writes `text`. Unless `force`, a file that somebody else changed meanwhile is left alone.
    mutating func save(_ text: String, force: Bool = false) throws {
        if !force, try Self.read(path) != onDisk { throw DocumentError(message: "changed on disk", changedOnDisk: true) }
        let bytes = (marked ? byteOrderMark : []) + Array(text.utf8)
        try replaceFile(path, with: bytes)
        onDisk = bytes
    }
}

#if os(Windows)
private func replaceFile(_ path: String, with bytes: [UInt8]) throws {
    // Foundation's atomic write is a temporary file and a rename that replaces.
    do { try Data(bytes).write(to: URL(fileURLWithPath: path), options: .atomic) }
    catch { throw DocumentError(message: error.localizedDescription) }
}
#else
private func systemError(_ what: String) -> DocumentError { DocumentError(message: "\(what): \(String(cString: strerror(errno)))") }

/// The file a link points to, so that saving changes that file and the link stays a link.
private func resolved(_ path: String) -> String {
    guard let full = realpath(path, nil) else { return path }
    defer { free(full) }
    return String(cString: full)
}

private func replaceFile(_ path: String, with bytes: [UInt8]) throws {
    let target = resolved(path)
    let exists = FileManager.default.fileExists(atPath: target)
    // A rename would replace a file that is protected against writing.
    if exists, !FileManager.default.isWritableFile(atPath: target) { throw DocumentError(message: "the file is read-only") }
    let mode = (try? FileManager.default.attributesOfItem(atPath: target))?[.posixPermissions] as? NSNumber
    let temporary = "\(target).rexcode-\(getpid()).tmp"
    // Private until it has the old file's permissions; a new file gets what the umask leaves.
    let file = open(temporary, O_WRONLY | O_CREAT | O_EXCL, mode_t(exists ? 0o600 : 0o666))
    guard file >= 0 else { throw systemError("cannot write next to the file") }
    var failure: DocumentError?
    var sent = 0
    while sent < bytes.count, failure == nil {
        let n = bytes.withUnsafeBytes { write(file, $0.baseAddress! + sent, $0.count - sent) }
        if n > 0 { sent += n } else if errno != EINTR { failure = systemError("write") }
    }
    if failure == nil, let mode, fchmod(file, mode_t(mode.uint16Value)) != 0 { failure = systemError("permissions") }
    if failure == nil, fsync(file) != 0 { failure = systemError("write") }
    if close(file) != 0, failure == nil { failure = systemError("write") }
    if failure == nil, rename(temporary, target) != 0 { failure = systemError("rename") }
    if let failure { unlink(temporary); throw failure }
}
#endif
