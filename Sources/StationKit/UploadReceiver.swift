// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamCore

public enum UploadError: Error, Equatable, LocalizedError {
    case unknownFile(String)
    case alreadyOpen(String)
    case unexpectedOffset(expected: Int64, got: Int64)
    case tooLarge(String)
    case sizeMismatch(String)
    case checksumMismatch(String)
    case unsafePath(PathSafetyError)

    public var errorDescription: String? {
        switch self {
        case .unknownFile(let n): L("Unbekannte Datei \(n)")
        case .alreadyOpen(let n): L("Datei \(n) wird bereits übertragen")
        case .unexpectedOffset(let e, let g): L("Übertragung lückenhaft (erwartet \(e), erhalten \(g))")
        case .tooLarge(let n): L("Datei \(n) größer als angekündigt")
        case .sizeMismatch(let n): L("Datei \(n) unvollständig")
        case .checksumMismatch(let n): L("Prüfsumme von \(n) falsch")
        case .unsafePath(let e): e.localizedDescription
        }
    }
}

/// Schreibt eingehende Dateien stückweise in einen Ordner und prüft Größe, Reihenfolge
/// und Prüfsumme. Kennt kein Netzwerk — dadurch vollständig testbar.
public final class UploadReceiver {
    /// Obergrenze je Datei; ein HEIC mit Tiefendaten liegt bei wenigen MB.
    public static let maxFileBytes: Int64 = 512 * 1024 * 1024

    private struct Open {
        let info: FileInfo
        let url: URL
        let handle: FileHandle
        var written: Int64
        var checksum: StreamingChecksum
    }

    private let directory: URL
    private var open: [String: Open] = [:]
    public private(set) var completed: [String] = []

    public init(directory: URL) {
        self.directory = directory
    }

    public func begin(_ info: FileInfo) throws {
        guard open[info.name] == nil else { throw UploadError.alreadyOpen(info.name) }
        guard info.size >= 0, info.size <= Self.maxFileBytes else { throw UploadError.tooLarge(info.name) }
        let url: URL
        do { url = try PathSafety.resolve(info.name, under: directory) }
        catch let e as PathSafetyError { throw UploadError.unsafePath(e) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        open[info.name] = Open(info: info, url: url, handle: try FileHandle(forWritingTo: url),
                               written: 0, checksum: StreamingChecksum())
    }

    public func chunk(name: String, offset: Int64, data: Data) throws {
        guard var file = open[name] else { throw UploadError.unknownFile(name) }
        guard offset == file.written else {
            abort(name)
            throw UploadError.unexpectedOffset(expected: file.written, got: offset)
        }
        guard file.written + Int64(data.count) <= file.info.size else {
            abort(name)
            throw UploadError.tooLarge(name)
        }
        try file.handle.write(contentsOf: data)
        file.written += Int64(data.count)
        file.checksum.update(data)
        open[name] = file
    }

    /// Schließt die Datei ab. Bei Fehlern wird die Teildatei entfernt.
    public func end(name: String) throws {
        guard let file = open.removeValue(forKey: name) else { throw UploadError.unknownFile(name) }
        try file.handle.close()
        guard file.written == file.info.size else {
            try? FileManager.default.removeItem(at: file.url)
            throw UploadError.sizeMismatch(name)
        }
        guard file.checksum.finalize() == file.info.sha256 else {
            try? FileManager.default.removeItem(at: file.url)
            throw UploadError.checksumMismatch(name)
        }
        completed.append(name)
    }

    /// Bricht eine Datei ab und entfernt die Teildatei.
    public func abort(_ name: String) {
        guard let file = open.removeValue(forKey: name) else { return }
        try? file.handle.close()
        try? FileManager.default.removeItem(at: file.url)
    }

    public func abortAll() {
        for name in Array(open.keys) { abort(name) }
    }
}
