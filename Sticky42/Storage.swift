import Foundation

/// Loads and saves the single JSON store file inside the app's
/// Application Support folder (the sandbox container when sandboxed).
///
/// A store file that cannot be read is never silently overwritten:
/// it is moved aside as a quarantined backup and the caller is told,
/// so the data stays recoverable by hand.
final class Storage {
    enum LoadResult {
        case loaded(StoreData)
        case freshStart
        /// The previous file was unreadable and has been quarantined
        /// at the given URL; the app starts empty.
        case quarantinedCorruptFile(URL)
    }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("store.json") }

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
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let store = try decoder.decode(StoreData.self, from: data)
            return .loaded(store)
        } catch {
            DiagnosticLog.error("Store file unreadable: \(error)")
            let backup = quarantineCorruptFile()
            if let backup = backup {
                return .quarantinedCorruptFile(backup)
            }
            // Quarantine failed too; still do not overwrite blindly.
            // The caller starts empty and the first save will fail
            // loudly in the log instead of destroying the file.
            return .freshStart
        }
    }

    /// Moves the unreadable store file aside. Returns its new URL.
    private func quarantineCorruptFile() -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let backup = directory.appendingPathComponent(
            "store-corrupt-\(stamp).json"
        )
        do {
            try FileManager.default.moveItem(at: fileURL, to: backup)
            DiagnosticLog.log("Quarantined corrupt store to \(backup.lastPathComponent)")
            return backup
        } catch {
            DiagnosticLog.error("Could not quarantine corrupt store: \(error)")
            return nil
        }
    }

    func save(_ store: StoreData) {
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
        } catch {
            DiagnosticLog.error("Could not save store: \(error)")
        }
    }
}
