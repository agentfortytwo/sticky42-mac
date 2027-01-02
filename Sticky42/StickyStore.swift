import Combine
import Foundation

/// Holds all stickies and settings and persists them (debounced)
/// through Storage. Window management lives in AppController.
final class StickyStore: ObservableObject {
    @Published private(set) var stickies: [Sticky] = []
    @Published private(set) var settings: AppSettings = .default
    /// Set when a corrupt or newer-format store file was quarantined
    /// at launch.
    @Published var storageWarning: String?
    /// Set when saving failed, or when saving is blocked because the
    /// existing store file must not be overwritten. Shown as a
    /// banner in the overview instead of failing silently.
    @Published var saveWarning: String?
    /// True when the existing store file could neither be read nor
    /// moved aside; nothing is saved this run, so the file and the
    /// data in it stay untouched.
    @Published private(set) var isSavingBlocked = false
    /// Set when a global shortcut could not be registered.
    @Published var hotKeyWarning: String?
    /// Human-readable shortcut state for the overview settings:
    /// which combinations are active, when registration succeeded.
    @Published var hotKeyStatus: String?
    /// Set when registering or unregistering launch-at-login failed,
    /// so the failure is visible instead of only in the log.
    @Published var autostartWarning: String?

    private(set) var hasLaunchedBefore = false

    private let storage: Storage
    /// Clock, injectable so timer tests do not wait or touch the
    /// real notes.
    private let now: () -> Date
    private var saveWorkItem: DispatchWorkItem?
    /// True when there are changes that have not been saved yet.
    /// Quitting only asks about unsaved changes when this is set.
    private(set) var hasUnsavedChanges = false

    init(
        storage: Storage = Storage(),
        now: @escaping () -> Date = Date.init
    ) {
        self.storage = storage
        self.now = now
        var persistAfterQuarantine = false
        var removedExpiredOnLoad = false
        switch storage.load() {
        case .loaded(let data):
            // Self-delete timers survive a restart through the
            // persisted expiry date; one that ran out while
            // Sticky42 was not running deletes its sticky now,
            // before any window opens for it.
            let loadedAt = now()
            stickies = data.stickies.filter {
                !$0.isExpired(at: loadedAt)
            }
            removedExpiredOnLoad =
                stickies.count != data.stickies.count
            settings = data.settings
            hasLaunchedBefore = data.hasLaunchedBefore
        case .freshStart:
            break
        case .quarantinedCorruptFile(let backup):
            // The app has run before and data existed; a corrupt
            // file must not trigger a first launch (welcome sticky,
            // launch-at-login registration).
            hasLaunchedBefore = true
            persistAfterQuarantine = true
            storageWarning =
                "Your previous sticky data could not be read and was "
                + "moved aside as \(backup.lastPathComponent) in the "
                + "Sticky42 data folder, so nothing was overwritten. "
                + "Sticky42 started with an empty list."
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
                + "this version of Sticky42 does not understand yet. "
                + "Your notes stay exactly where they are and Sticky42 "
                + "will not save anything this time, so nothing is "
                + "moved or overwritten. Please update Sticky42 to "
                + "see your stickies again."
        }
        if removedExpiredOnLoad {
            // Persist the deletion right away, so an expired
            // sticky is gone from the file too and cannot come
            // back if Sticky42 quits without any other change.
            hasUnsavedChanges = true
            performSave()
        }
        if persistAfterQuarantine {
            // Write the recovered state (empty list, current
            // settings, hasLaunchedBefore) right away. Without this,
            // quitting without any change would leave no store file
            // behind — the corrupt one was moved aside — and the
            // launch after next would look like a first launch again,
            // with a welcome sticky and launch-at-login registration.
            // The blocked cases above never reach this: saving stays
            // blocked there and the existing file is untouched.
            hasUnsavedChanges = true
            performSave()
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
            guard sticky.text != text else { return }
            sticky.text = text
            // Last-edit time drives the timer's edit grace.
            sticky.modifiedAt = now()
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
        guard stickies.contains(where: { $0.isVisible != isVisible })
        else { return }
        for index in stickies.indices {
            stickies[index].isVisible = isVisible
        }
        scheduleSave()
    }

    func delete(id: UUID) {
        stickies.removeAll { $0.id == id }
        scheduleSave()
    }

    /// Sets (or replaces) the self-delete timer: the sticky is
    /// deleted permanently `duration` from now.
    func setSelfDeleteTimer(id: UUID, duration: TimeInterval) {
        mutate(id: id) { $0.expiresAt = now().addingTimeInterval(duration) }
    }

    /// Switches the self-delete timer off; the sticky stays.
    func clearSelfDeleteTimer(id: UUID) {
        mutate(id: id) { $0.expiresAt = nil }
    }

    /// The earliest pending expiry, for scheduling the check
    /// that deletes stickies when their timer runs out.
    var nextExpiry: Date? {
        stickies.compactMap(\.effectiveExpiresAt).min()
    }

    /// Deletes every sticky whose self-delete timer has run out
    /// and returns their IDs, so the caller can close their
    /// windows. Deletion is permanent; there is no undo, which
    /// is the point of the cleanup timer.
    @discardableResult
    func deleteExpiredStickies(at date: Date? = nil) -> [UUID] {
        let checkAt = date ?? now()
        let expiredIDs = stickies
            .filter { $0.isExpired(at: checkAt) }
            .map(\.id)
        guard !expiredIDs.isEmpty else { return [] }
        let expired = Set(expiredIDs)
        stickies.removeAll { expired.contains($0.id) }
        scheduleSave()
        return expiredIDs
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
    /// Returns false when changes exist but could not be saved
    /// (write failure or blocked saving), so quitting can ask
    /// instead of silently losing them.
    @discardableResult
    func saveNow() -> Bool {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        return performSave()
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
        let before = stickies[index]
        change(&stickies[index])
        // No change, no save: a refused or duplicate hide (and
        // any other no-op update) must not dirty the store.
        guard stickies[index] != before else { return }
        scheduleSave()
    }

    private func scheduleSave() {
        hasUnsavedChanges = true
        saveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.performSave()
        }
        saveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    @discardableResult
    private func performSave() -> Bool {
        guard hasUnsavedChanges else { return true }
        if isSavingBlocked {
            // The warning from launch already explains this; keep it
            // visible instead of overwriting or failing silently.
            return false
        }
        if storage.save(currentData) {
            hasUnsavedChanges = false
            saveWarning = nil
            return true
        } else {
            saveWarning =
                "Your stickies could not be saved. They are still here "
                + "for now, but may be lost when Sticky42 quits. "
                + "Please check that the Sticky42 data folder is "
                + "writable."
            return false
        }
    }
}
