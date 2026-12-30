import Combine
import Foundation

/// Holds all stickies and settings and persists them (debounced)
/// through Storage. Window management lives in AppController.
final class StickyStore: ObservableObject {
    @Published private(set) var stickies: [Sticky] = []
    @Published private(set) var settings: AppSettings = .default
    /// Set when a corrupt store file was quarantined at launch.
    @Published private(set) var storageWarning: String?
    /// Set when a global shortcut could not be registered.
    @Published var hotKeyWarning: String?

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

    /// Writes immediately; called on quit so nothing is lost.
    func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        storage.save(currentData)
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
            guard let self = self else { return }
            self.storage.save(self.currentData)
        }
        saveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }
}
