import Combine
import Foundation

/// Holds all stickies and settings and persists them (debounced)
/// through Storage. Window management lives in AppController.
final class StickyStore: ObservableObject {
    @Published private(set) var stickies: [Sticky] = []
    @Published private(set) var settings: AppSettings = .default
    /// Set when a corrupt or newer-format store file was quarantined
    /// at launch.
    @Published private(set) var storageWarning: String?
    /// Set when saving failed, or when saving is blocked because the
    /// existing store file must not be overwritten. Shown as a
    /// banner in the overview instead of failing silently.
    @Published private(set) var saveWarning: String?
    /// True when the existing store file could neither be read nor
    /// moved aside; nothing is saved this run, so the file and the
    /// data in it stay untouched.
    @Published private(set) var isSavingBlocked = false
    /// Set when a global shortcut could not be registered.
    @Published var hotKeyWarning: String?
    /// Human-readable shortcut state for the overview settings:
    /// which combinations are active, when registration succeeded.
    @Published var hotKeyStatus: String?

    private(set) var hasLaunchedBefore = false

    private let storage: Storage
    private var saveWorkItem: DispatchWorkItem?

    init(storage: Storage = Storage()) {
        self.storage = storage
        switch storage.load() {
        case .loaded(let data):
            stickies = data.stickies
            settings = data.settings
            hasLaunchedBefore = data.hasLaunchedBefore
        case .freshStart:
            break
        case .quarantinedCorruptFile(let backup):
            storageWarning =
                "Your previous sticky data could not be read and was "
                + "moved aside as \(backup.lastPathComponent) in the "
                + "Sticky42 data folder, so nothing was overwritten. "
                + "Sticky42 started with an empty list."
        case .quarantinedUnsupportedVersion(let version, let backup):
            storageWarning =
                "Your sticky data uses format version \(version), which "
                + "this version of Sticky42 does not understand yet. "
                + "The file was moved aside as "
                + "\(backup.lastPathComponent) in the Sticky42 data "
                + "folder, so nothing was overwritten. Sticky42 "
                + "started with an empty list."
            // The data exists and the app has run before; do not
            // treat this as a first launch with a welcome sticky.
            hasLaunchedBefore = true
        case .unreadableFileBlocked:
            isSavingBlocked = true
            hasLaunchedBefore = true
            saveWarning =
                "Your previous sticky data could not be read and could "
                + "not be moved aside, so Sticky42 will not save "
                + "anything this time — your existing file stays "
                + "untouched. Quit Sticky42, move store.json in the "
                + "Sticky42 data folder aside by hand, then start "
                + "Sticky42 again."
        case .unsupportedVersionBlocked(let version):
            isSavingBlocked = true
            hasLaunchedBefore = true
            saveWarning =
                "Your sticky data uses format version \(version), which "
                + "this version of Sticky42 does not understand yet, "
                + "and the file could not be moved aside. Sticky42 "
                + "will not save anything this time, so your existing "
                + "file stays untouched. Please update Sticky42."
        }
    }

    func sticky(withID id: UUID) -> Sticky? {
        stickies.first { $0.id == id }
    }

    @discardableResult
    func addSticky(text: String = "", color: StickyColor = .yellow) -> Sticky {
        let sticky = Sticky(text: text, color: color)
        stickies.append(sticky)
        scheduleSave()
        return sticky
    }

    func updateText(id: UUID, text: String) {
        mutate(id: id) { sticky in
            sticky.text = text
            sticky.modifiedAt = Date()
        }
    }

    func updateColor(id: UUID, color: StickyColor) {
        mutate(id: id) { $0.color = color }
    }

    func updatePinned(id: UUID, isPinned: Bool) {
        mutate(id: id) { $0.isPinned = isPinned }
    }

    func updateVisible(id: UUID, isVisible: Bool) {
        mutate(id: id) { $0.isVisible = isVisible }
    }

    func updateFrame(id: UUID, frame: StickyFrame) {
        guard let index = stickies.firstIndex(where: { $0.id == id }),
              stickies[index].frame != frame else {
            return
        }
        stickies[index].frame = frame
        scheduleSave()
    }

    func setAllVisible(_ isVisible: Bool) {
        for index in stickies.indices {
            stickies[index].isVisible = isVisible
        }
        scheduleSave()
    }

    func delete(id: UUID) {
        stickies.removeAll { $0.id == id }
        scheduleSave()
    }

    func updateSettings(_ newSettings: AppSettings) {
        settings = newSettings
        scheduleSave()
    }

    func markLaunched() {
        hasLaunchedBefore = true
        scheduleSave()
    }

    func dismissStorageWarning() {
        storageWarning = nil
    }

    func dismissSaveWarning() {
        // A blocked-save warning stays: dismissing it would hide
        // that nothing is being saved while the cause persists.
        guard !isSavingBlocked else { return }
        saveWarning = nil
    }

    /// Writes immediately; called on quit so nothing is lost.
    func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        performSave()
    }

    private var currentData: StoreData {
        StoreData(
            version: StoreData.currentVersion,
            stickies: stickies,
            settings: settings,
            hasLaunchedBefore: hasLaunchedBefore
        )
    }

    private func mutate(id: UUID, change: (inout Sticky) -> Void) {
        guard let index = stickies.firstIndex(where: { $0.id == id }) else {
            return
        }
        change(&stickies[index])
        scheduleSave()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.performSave()
        }
        saveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    private func performSave() {
        if isSavingBlocked {
            // The warning from launch already explains this; keep it
            // visible instead of overwriting or failing silently.
            return
        }
        if storage.save(currentData) {
            saveWarning = nil
        } else {
            saveWarning =
                "Your stickies could not be saved. They are still here "
                + "for now, but may be lost when Sticky42 quits. "
                + "Please check that the Sticky42 data folder is "
                + "writable."
        }
    }
}
