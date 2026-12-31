import Foundation

/// Loads and saves the single JSON store file inside the app's
/// Application Support folder (the sandbox container when sandboxed).
///
/// A store file that cannot be read is never overwritten: it is
/// moved (or, failing that, copied) aside as a quarantined backup
/// and the caller is told, so the data stays recoverable by hand.
/// If even the quarantine is impossible, saving stays blocked for
/// the whole run and the original file remains untouched. The same
/// applies to a file written by a newer Sticky42 whose format
/// version this build does not understand.
final class Storage {
    enum LoadResult {
        case loaded(StoreData)
        case freshStart
        /// The previous file was unreadable and has been quarantined
        /// at the given URL; the app starts empty and may save.
        case quarantinedCorruptFile(URL)
        /// The previous file was written by a newer format version
        /// and has been quarantined at the given URL; the app starts
        /// empty and may save.
        case quarantinedUnsupportedVersion(version: Int, backup: URL)
        /// The previous file could neither be read nor quarantined.
        /// Saving is blocked so it is not overwritten.
        case unreadableFileBlocked
        /// The previous file uses a newer format version and could
        /// not be quarantined. Saving is blocked so it is not
        /// overwritten.
        case unsupportedVersionBlocked(version: Int)
    }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("store.json") }

    /// True after a blocked load: `save` then refuses to write, so
    /// an unreadable or newer-format file can never be destroyed
    /// by this build, whatever the caller does.
    private(set) var isSavingBlocked = false

    init(directory: URL? = nil) {
        if let directory = directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            self.directory = base.appendingPathComponent(
                "Sticky42",
                isDirectory: true
            )
        }
    }

    func load() -> LoadResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return .freshStart
        }
        do {
            let data = try Data(contentsOf: fileURL)
            // Probe the format version first: a newer file may not
            // even decode with this build's model, and it must be
            // reported (and preserved) as a version problem, not
            // silently treated as corrupt or overwritten.
            if let version = Self.formatVersion(in: data),
               version > StoreData.currentVersion {
                DiagnosticLog.error(
                    "Store file format version \(version) is newer than "
                        + "supported \(StoreData.currentVersion)"
                )
                if let backup = quarantineCorruptFile() {
                    return .quarantinedUnsupportedVersion(
                        version: version,
                        backup: backup
                    )
                }
                isSavingBlocked = true
                return .unsupportedVersionBlocked(version: version)
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let store = try decoder.decode(StoreData.self, from: data)
            return .loaded(store)
        } catch {
            DiagnosticLog.error("Store file unreadable: \(error)")
            if let backup = quarantineCorruptFile() {
                return .quarantinedCorruptFile(backup)
            }
            // Quarantine failed too. Block saving for this run so
            // the original file stays exactly as it is.
            isSavingBlocked = true
            return .unreadableFileBlocked
        }
    }

    /// Reads only the `version` field, tolerating any other shape.
    private static func formatVersion(in data: Data) -> Int? {
        struct VersionProbe: Decodable {
            var version: Int
        }
        return try? JSONDecoder().decode(VersionProbe.self, from: data).version
    }

    /// Moves the unreadable store file aside under a collision-proof
    /// name; if moving fails, copies it instead (the data is then
    /// preserved in the backup even though the original remains).
    /// Returns the backup URL, or nil if both failed.
    private func quarantineCorruptFile() -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let unique = String(UUID().uuidString.prefix(8)).lowercased()
        let backup = directory.appendingPathComponent(
            "store-corrupt-\(stamp)-\(unique).json"
        )
        do {
            try FileManager.default.moveItem(at: fileURL, to: backup)
            DiagnosticLog.log("Quarantined corrupt store to \(backup.lastPathComponent)")
            return backup
        } catch {
            DiagnosticLog.error("Could not move corrupt store aside: \(error)")
        }
        do {
            try FileManager.default.copyItem(at: fileURL, to: backup)
            DiagnosticLog.log("Copied corrupt store to \(backup.lastPathComponent)")
            return backup
        } catch {
            DiagnosticLog.error("Could not copy corrupt store aside: \(error)")
            return nil
        }
    }

    /// Writes the store file atomically. Returns false (and writes
    /// nothing) when saving is blocked or the write fails, so the
    /// caller can tell the user instead of failing silently.
    @discardableResult
    func save(_ store: StoreData) -> Bool {
        guard !isSavingBlocked else {
            DiagnosticLog.error(
                "Save refused: the existing store file must not be overwritten"
            )
            return false
        }
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(store)
            try data.write(to: fileURL, options: [.atomic])
            return true
        } catch {
            DiagnosticLog.error("Could not save store: \(error)")
            return false
        }
    }
}
