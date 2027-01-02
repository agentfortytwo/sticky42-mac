import AppKit
import SwiftUI
import XCTest
@testable import Sticky42

final class StorageTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testSaveAndLoadRoundTrip() {
        let storage = Storage(directory: directory)
        var data = StoreData.empty
        data.hasLaunchedBefore = true
        data.stickies = [
            Sticky(
                text: "Hello https://example.com",
                color: .blue,
                isPinned: true,
                isVisible: false,
                frame: StickyFrame(x: 10, y: 20, width: 300, height: 200)
            ),
            Sticky(text: "Second"),
        ]
        storage.save(data)

        guard case .loaded(let loaded) = storage.load() else {
            XCTFail("Expected loaded store")
            return
        }
        XCTAssertEqual(loaded.stickies.count, 2)
        XCTAssertEqual(loaded.stickies[0].text, "Hello https://example.com")
        XCTAssertEqual(loaded.stickies[0].color, .blue)
        XCTAssertTrue(loaded.stickies[0].isPinned)
        XCTAssertFalse(loaded.stickies[0].isVisible)
        XCTAssertEqual(loaded.stickies[0].frame?.width, 300)
        XCTAssertTrue(loaded.hasLaunchedBefore)
        XCTAssertEqual(loaded.settings, AppSettings.default)
    }

    func testMissingFileIsFreshStart() {
        let storage = Storage(directory: directory)
        guard case .freshStart = storage.load() else {
            XCTFail("Expected fresh start")
            return
        }
    }

    func testCorruptFileIsQuarantinedNotOverwritten() throws {
        let storage = Storage(directory: directory)
        let garbage = Data("this is not json".utf8)
        try garbage.write(to: storage.fileURL)

        guard case .quarantinedCorruptFile(let backup) = storage.load() else {
            XCTFail("Expected quarantine")
            return
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.fileURL.path))
        XCTAssertEqual(try Data(contentsOf: backup), garbage)

        // Saving after quarantine creates a fresh store file and
        // leaves the backup untouched.
        storage.save(.empty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.fileURL.path))
        XCTAssertEqual(try Data(contentsOf: backup), garbage)
    }
}

final class LinkDetectorTests: XCTestCase {
    func testDetectsHttpsLink() {
        let links = LinkDetector.links(in: "See https://example.com/page now")
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links[0].url.absoluteString, "https://example.com/page")
    }

    func testDetectsWwwLink() {
        let links = LinkDetector.links(in: "Go to www.example.com today")
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links[0].url.absoluteString, "https://www.example.com")
    }

    func testTrailingPunctuationIsNotPartOfLink() {
        let links = LinkDetector.links(in: "Look: https://example.com.")
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links[0].url.absoluteString, "https://example.com")
    }

    func testNoLinkInPlainText() {
        XCTAssertTrue(LinkDetector.links(in: "just some words").isEmpty)
        XCTAssertTrue(LinkDetector.links(in: "").isEmpty)
    }

    func testMultipleLinks() {
        let text = "a https://one.example.com b www.two.example.org c"
        XCTAssertEqual(LinkDetector.links(in: text).count, 2)
    }
}

final class ShortcutTests: XCTestCase {
    func testDefaultsDoNotConflict() {
        XCTAssertEqual(
            ShortcutValidation.validate(
                candidate: .defaultNewSticky,
                other: .defaultFromClipboard
            ),
            .ok
        )
    }

    func testSameShortcutConflicts() {
        XCTAssertEqual(
            ShortcutValidation.validate(
                candidate: .defaultNewSticky,
                other: .defaultNewSticky
            ),
            .conflictsWithOther
        )
    }

    func testMissingModifierIsRejected() {
        let bare = Shortcut(keyCode: Shortcut.keyCodeN, modifiers: 0)
        XCTAssertEqual(
            ShortcutValidation.validate(candidate: bare, other: .defaultFromClipboard),
            .missingModifier
        )
        let shiftOnly = Shortcut(
            keyCode: Shortcut.keyCodeN,
            modifiers: Shortcut.shiftModifier
        )
        XCTAssertEqual(
            ShortcutValidation.validate(candidate: shiftOnly, other: .defaultFromClipboard),
            .missingModifier
        )
    }

    func testDisplayString() {
        XCTAssertEqual(
            Shortcut.defaultNewSticky.displayString(character: "n"),
            "⌃⌥N"
        )
        XCTAssertEqual(
            Shortcut.defaultFromClipboard.displayString(character: "v"),
            "⌃⌥V"
        )
        // Without a layout character the ANSI key name is used.
        XCTAssertEqual(
            Shortcut.defaultNewSticky.displayString(character: nil),
            "⌃⌥N"
        )
    }
}

final class StickyModelTests: XCTestCase {
    func testTitleUsesFirstNonEmptyLine() {
        XCTAssertEqual(Sticky(text: "\n  Hello world  \nmore").title, "Hello world")
        XCTAssertEqual(Sticky(text: "").title, "(empty)")
        XCTAssertEqual(Sticky(text: "   \n").title, "(empty)")
    }

    func testSevenColors() {
        XCTAssertEqual(StickyColor.allCases.count, 7)
    }
}

final class StorageSafetyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        makeWritable(directory)
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeReadOnly(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: url.path
        )
    }

    private func makeWritable(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }

    private func writeStore(version: Int, to storage: Storage) throws -> Data {
        var data = StoreData.empty
        data.version = version
        data.stickies = [Sticky(text: "From the future")]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(data)
        try encoded.write(to: storage.fileURL)
        return encoded
    }

    /// If a corrupt file can neither be read nor moved aside,
    /// saving must stay blocked and the file must stay untouched.
    func testBlockedQuarantineDoesNotOverwrite() throws {
        let storage = Storage(directory: directory)
        let garbage = Data("this is not json".utf8)
        try garbage.write(to: storage.fileURL)
        makeReadOnly(directory)
        defer { makeWritable(directory) }

        guard case .unreadableFileBlocked = storage.load() else {
            XCTFail("Expected blocked load")
            return
        }
        XCTAssertTrue(storage.isSavingBlocked)
        XCTAssertFalse(storage.save(.empty))
        XCTAssertEqual(try Data(contentsOf: storage.fileURL), garbage)
    }

    /// A newer format version stays exactly where it is: going
    /// back to an older Sticky42 must not move the notes aside or
    /// replace them with a fresh empty file. Saving is blocked and
    /// the file is untouched, so updating finds the notes again.
    func testUnsupportedVersionStaysInPlaceAndBlocksSaving() throws {
        let storage = Storage(directory: directory)
        let future = try writeStore(
            version: StoreData.currentVersion + 1,
            to: storage
        )

        guard case .unsupportedVersionBlocked(let version) = storage.load() else {
            XCTFail("Expected blocked unsupported version")
            return
        }
        XCTAssertEqual(version, StoreData.currentVersion + 1)
        XCTAssertTrue(storage.isSavingBlocked)
        XCTAssertFalse(storage.save(.empty))
        XCTAssertEqual(try Data(contentsOf: storage.fileURL), future)
        // No backup was created and nothing was moved.
        let files = try FileManager.default
            .contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files, ["store.json"])
    }

    /// Save failures are reported to the caller, not only logged.
    func testSaveFailureIsReported() throws {
        let fileAsDirectory = directory
            .appendingPathComponent("not-a-directory")
        try Data("x".utf8).write(to: fileAsDirectory)
        let storage = Storage(directory: fileAsDirectory)
        XCTAssertFalse(storage.save(.empty))
    }
}

final class StickyStoreSafetyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        makeWritable(directory)
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeReadOnly(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: url.path
        )
    }

    private func makeWritable(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }

    func testStoreBlocksSavingAndWarnsWhenFileUnreadable() throws {
        let storage = Storage(directory: directory)
        let garbage = Data("this is not json".utf8)
        try garbage.write(to: storage.fileURL)
        makeReadOnly(directory)
        defer { makeWritable(directory) }

        let store = StickyStore(storage: storage)
        XCTAssertTrue(store.isSavingBlocked)
        XCTAssertNotNil(store.saveWarning)

        store.addSticky(text: "Must not overwrite")
        store.saveNow()
        XCTAssertEqual(try Data(contentsOf: storage.fileURL), garbage)
    }

    func testStoreSaveWarningOnWriteFailure() {
        let store = StickyStore(storage: Storage(directory: directory))
        makeReadOnly(directory)
        defer { makeWritable(directory) }

        store.addSticky(text: "Cannot be saved")
        store.saveNow()
        XCTAssertFalse(store.isSavingBlocked)
        XCTAssertNotNil(store.saveWarning)
    }
}

final class StickyTextViewTests: XCTestCase {
    /// Regression test for Build 1: the text view had a zero frame
    /// inside the scroll view, so typed text was clipped away.
    func testScrollableTextViewHasNonZeroDocumentSize() {
        let scrollView = StickyTextView.makeScrollableTextView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 280, height: 210)
        scrollView.layoutSubtreeIfNeeded()

        let textView = scrollView.documentView as? NSTextView
        XCTAssertNotNil(textView)
        XCTAssertGreaterThan(textView?.frame.width ?? 0, 0)
        XCTAssertGreaterThan(textView?.frame.height ?? 0, 0)
        XCTAssertTrue(textView?.textContainer?.widthTracksTextView ?? false)
        XCTAssertTrue(textView?.isVerticallyResizable ?? false)
    }

    /// Stickies never autocorrect or suggest completions; the
    /// spell-check underline is the only writing aid left on.
    func testTextViewDisablesAutocorrectAndCompletion() {
        let scrollView = StickyTextView.makeScrollableTextView()
        let textView = scrollView.documentView as? NSTextView

        XCTAssertNotNil(textView)
        XCTAssertFalse(
            textView?.isAutomaticSpellingCorrectionEnabled ?? true
        )
        XCTAssertFalse(
            textView?.isAutomaticTextCompletionEnabled ?? true
        )
        XCTAssertTrue(textView?.isContinuousSpellCheckingEnabled ?? false)
    }
}

final class Build3ReviewTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A corrupt file is not a first launch: no welcome sticky and
    /// no launch-at-login registration may follow from it.
    func testCorruptFileIsNotFirstLaunch() throws {
        let storage = Storage(directory: directory)
        try Data("this is not json".utf8).write(to: storage.fileURL)

        let store = StickyStore(storage: storage)
        XCTAssertTrue(store.hasLaunchedBefore)
        XCTAssertTrue(store.stickies.isEmpty)
        XCTAssertNotNil(store.storageWarning)
    }

    /// A newer-format file blocks saving in the store and warns,
    /// and is not a first launch either.
    func testNewerFormatBlocksStoreSaving() throws {
        let storage = Storage(directory: directory)
        var data = StoreData.empty
        data.version = StoreData.currentVersion + 1
        data.stickies = [Sticky(text: "From the future")]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(data)
        try encoded.write(to: storage.fileURL)

        let store = StickyStore(storage: storage)
        XCTAssertTrue(store.hasLaunchedBefore)
        XCTAssertTrue(store.isSavingBlocked)
        XCTAssertNotNil(store.saveWarning)

        store.addSticky(text: "Must not overwrite")
        XCTAssertFalse(store.saveNow())
        XCTAssertEqual(try Data(contentsOf: storage.fileURL), encoded)
    }

    /// saveNow reports failure only when there are unsaved changes,
    /// so quitting asks exactly when something would be lost.
    func testSaveNowReportsOnlyUnsavedChanges() throws {
        let store = StickyStore(storage: Storage(directory: directory))
        XCTAssertTrue(store.saveNow())

        store.addSticky(text: "Unsaved")
        XCTAssertTrue(store.hasUnsavedChanges)
        XCTAssertTrue(store.saveNow())
        XCTAssertFalse(store.hasUnsavedChanges)
        XCTAssertTrue(store.saveNow())
    }

    /// Menu shortcuts cannot become global shortcuts.
    func testMenuShortcutsAreRejected() {
        let command = Shortcut.commandModifier
        // C, V, X, Z, A, Q, W with Command alone.
        for keyCode: UInt32 in [8, 9, 7, 6, 0, 12, 13] {
            let candidate = Shortcut(keyCode: keyCode, modifiers: command)
            XCTAssertEqual(
                ShortcutValidation.validate(
                    candidate: candidate,
                    other: .defaultNewSticky
                ),
                .conflictsWithMenu,
                "keyCode \(keyCode)"
            )
        }
        // Redo: Command-Shift-Z.
        let redo = Shortcut(
            keyCode: 6,
            modifiers: command | Shortcut.shiftModifier
        )
        XCTAssertEqual(
            ShortcutValidation.validate(candidate: redo, other: .defaultNewSticky),
            .conflictsWithMenu
        )
        // Adding Control makes the same key fine again.
        let controlCommandC = Shortcut(
            keyCode: 8,
            modifiers: command | Shortcut.controlModifier
        )
        XCTAssertEqual(
            ShortcutValidation.validate(
                candidate: controlCommandC,
                other: .defaultNewSticky
            ),
            .ok
        )
    }

    /// Pasting several paragraphs formats all of them, not only
    /// the paragraph at the cursor.
    func testEditedRangeCoversPastedParagraphs() {
        let old = "start"
        let new = "start\nhttps://one.example.com\nmiddle\nwww.two.example.org"
        let range = StickyTextView.Coordinator.editedRange(old: old, new: new)
        let covered = (new as NSString).substring(with: range)
        XCTAssertTrue(covered.contains("https://one.example.com"))
        XCTAssertTrue(covered.contains("www.two.example.org"))
    }

    /// Splitting a link with Return re-formats the front half too,
    /// so no stale link attribute survives on it.
    func testEditedRangeCoversSplitLinkFrontHalf() {
        let old = "https://example.com"
        let new = "https://exam\nple.com"
        let range = StickyTextView.Coordinator.editedRange(old: old, new: new)
        XCTAssertEqual(range.location, 0)
        XCTAssertEqual(range.length, (new as NSString).length)
    }

    /// Applying link attributes over the edited range removes a
    /// stale link from the front half of a split link.
    func testSplitLinkLosesLinkAttribute() {
        let textView = NSTextView(
            frame: NSRect(x: 0, y: 0, width: 280, height: 210)
        )
        let old = "https://example.com"
        let new = "https://exam\nple.com"
        textView.string = new
        let full = NSRange(location: 0, length: (new as NSString).length)
        textView.textStorage?.addAttribute(
            .link,
            value: URL(string: "https://example.com")!,
            range: full
        )

        let coordinator = StickyTextView.Coordinator(text: .constant(new))
        coordinator.applyLinkAttributes(
            to: textView,
            in: StickyTextView.Coordinator.editedRange(old: old, new: new)
        )

        var effective = NSRange()
        let attribute = textView.textStorage?.attribute(
            .link,
            at: 0,
            effectiveRange: &effective
        )
        XCTAssertNil(attribute)
    }
}

final class Build4OverviewTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Opening a hidden sticky from the overview makes it visible.
    /// Runs against a temporary store, never the real notes.
    func testOpenStickyMakesHiddenStickyVisible() {
        let store = StickyStore(storage: Storage(directory: directory))
        let controller = AppController(store: store)
        let sticky = store.addSticky(text: "Hidden note")
        store.updateVisible(id: sticky.id, isVisible: false)
        XCTAssertEqual(store.sticky(withID: sticky.id)?.isVisible, false)

        controller.openSticky(id: sticky.id)

        XCTAssertEqual(store.sticky(withID: sticky.id)?.isVisible, true)
        controller.hideSticky(id: sticky.id)
    }

    /// The editor lookup used to focus an already-existing sticky
    /// window finds the text view below the hosting hierarchy.
    func testFindTextViewInHierarchy() {
        let container = NSView(
            frame: NSRect(x: 0, y: 0, width: 280, height: 240)
        )
        let scrollView = StickyTextView.makeScrollableTextView()
        container.addSubview(scrollView)

        let found = AppController.findTextView(in: container)

        XCTAssertNotNil(found)
        XCTAssertTrue(found === scrollView.documentView)
    }
}

final class Build8ReviewTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// After a quarantined corrupt file the recovered state is
    /// persisted immediately: quitting without any change must not
    /// leave the next launch looking like a first launch.
    func testQuarantinePersistsStateImmediately() throws {
        let storage = Storage(directory: directory)
        try Data("this is not json".utf8).write(to: storage.fileURL)

        let store = StickyStore(storage: storage)
        XCTAssertTrue(store.hasLaunchedBefore)
        XCTAssertNotNil(store.storageWarning)
        // Quit without changing anything.
        XCTAssertTrue(store.saveNow())
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: storage.fileURL.path)
        )

        let relaunched = StickyStore(
            storage: Storage(directory: directory)
        )
        XCTAssertTrue(relaunched.hasLaunchedBefore)
        XCTAssertTrue(relaunched.stickies.isEmpty)
        XCTAssertNil(relaunched.storageWarning)
        XCTAssertFalse(relaunched.isSavingBlocked)
    }

    /// The menu-shortcut block follows the character in the current
    /// layout: on German QWERTZ, Command-Z is physical key code 16
    /// and Command-Y is key code 6.
    func testMenuShortcutBlockIsLayoutAware() {
        let command = Shortcut.commandModifier
        let germanZ = Shortcut(keyCode: 16, modifiers: command)
        XCTAssertEqual(
            ShortcutValidation.validate(
                candidate: germanZ,
                other: .defaultNewSticky,
                character: "z"
            ),
            .conflictsWithMenu
        )
        let germanY = Shortcut(keyCode: 6, modifiers: command)
        XCTAssertEqual(
            ShortcutValidation.validate(
                candidate: germanY,
                other: .defaultNewSticky,
                character: "y"
            ),
            .ok
        )
        // Redo on QWERTZ: Command-Shift-Z, key code 16.
        let germanRedo = Shortcut(
            keyCode: 16,
            modifiers: command | Shortcut.shiftModifier
        )
        XCTAssertEqual(
            ShortcutValidation.validate(
                candidate: germanRedo,
                other: .defaultNewSticky,
                character: "Z"
            ),
            .conflictsWithMenu
        )
        let germanShiftY = Shortcut(
            keyCode: 6,
            modifiers: command | Shortcut.shiftModifier
        )
        XCTAssertEqual(
            ShortcutValidation.validate(
                candidate: germanShiftY,
                other: .defaultNewSticky,
                character: "Y"
            ),
            .ok
        )
        // The label follows the layout character too.
        XCTAssertEqual(germanZ.displayString(character: "z"), "⌘Z")
    }

    /// A stored reserved combination is found before registering,
    /// using the layout character for each key code.
    func testStoredReservedShortcutIsDetected() {
        var settings = AppSettings.default
        settings.newStickyShortcut = Shortcut(
            keyCode: 16,
            modifiers: Shortcut.commandModifier
        )
        let characters: [UInt32: String] = [16: "z", 9: "v"]
        let reserved = ShortcutValidation.reservedMenuShortcuts(
            in: settings,
            characterForKeyCode: { characters[$0] }
        )
        XCTAssertEqual(reserved, [settings.newStickyShortcut])
    }

    /// Simultaneous warnings batch into one alert; presented or
    /// already queued warnings are not repeated or lost.
    func testFreshWarningsBatching() {
        XCTAssertEqual(
            AppController.freshWarnings(
                current: ["Storage", "Shortcut"],
                presented: [],
                pending: []
            ),
            ["Storage", "Shortcut"]
        )
        XCTAssertEqual(
            AppController.freshWarnings(
                current: ["Storage", "Shortcut"],
                presented: ["Storage"],
                pending: []
            ),
            ["Shortcut"]
        )
        XCTAssertEqual(
            AppController.freshWarnings(
                current: ["Storage", "Shortcut", "Storage"],
                presented: [],
                pending: ["Shortcut"]
            ),
            ["Storage"]
        )
        XCTAssertEqual(
            AppController.freshWarnings(
                current: [],
                presented: ["Storage"],
                pending: []
            ),
            []
        )
    }

    /// A double-click on the menu-bar icon creates one sticky.
    func testDoubleClickCreatesOneSticky() {
        XCTAssertEqual(
            AppController.statusItemAction(
                event: Self.mouseEvent(type: .leftMouseUp, clickCount: 1)
            ),
            .createSticky
        )
        XCTAssertEqual(
            AppController.statusItemAction(
                event: Self.mouseEvent(type: .leftMouseUp, clickCount: 2)
            ),
            .ignore
        )
    }

    static func mouseEvent(
        type: NSEvent.EventType,
        clickCount: Int = 1,
        modifierFlags: NSEvent.ModifierFlags = []
    ) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 0
        )
    }

    /// Hide All skips a sticky with an open delete confirmation.
    func testHideAllSkipsSheetSticky() {
        let plain = Sticky(text: "Plain")
        let deleting = Sticky(text: "Deleting")
        let ids = AppController.stickyIDsToHide(
            stickies: [plain, deleting],
            sheetStickyIDs: [deleting.id]
        )
        XCTAssertEqual(ids, [plain.id])
    }
}


final class Build9ReviewTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Right click and Control-click open the menu; a non-mouse
    /// activation (VoiceOver press, key event as current event)
    /// creates a sticky without reading clickCount, which would
    /// throw on a non-mouse event.
    func testStatusItemActionDecision() {
        XCTAssertEqual(
            AppController.statusItemAction(
                event: Build8ReviewTests.mouseEvent(type: .rightMouseUp)
            ),
            .showMenu
        )
        XCTAssertEqual(
            AppController.statusItemAction(
                event: Build8ReviewTests.mouseEvent(
                    type: .leftMouseUp,
                    modifierFlags: .control
                )
            ),
            .showMenu
        )
        let keyEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        )
        XCTAssertEqual(
            AppController.statusItemAction(event: keyEvent),
            .createSticky
        )
        XCTAssertEqual(
            AppController.statusItemAction(event: nil),
            .createSticky
        )
    }

    /// Hiding a sticky with an open delete-confirmation sheet is
    /// refused on the central hide path (eye, X, menu, Cmd-W):
    /// the window and its sheet stay visible and the store keeps
    /// the sticky marked visible.
    func testHideStickyWithSheetStaysVisible() {
        let store = StickyStore(storage: Storage(directory: directory))
        let controller = AppController(store: store)
        let sticky = store.addSticky(text: "Deleting")
        controller.openSticky(id: sticky.id)
        let window = NSApp.windows.first {
            $0.identifier?.rawValue == sticky.id.uuidString
        }
        XCTAssertNotNil(window)
        guard let window = window else { return }

        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.beginSheet(sheet) { _ in }
        XCTAssertNotNil(window.attachedSheet)

        controller.hideSticky(id: sticky.id)

        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(store.sticky(withID: sticky.id)?.isVisible, true)

        window.endSheet(sheet)
        controller.hideSticky(id: sticky.id)
        XCTAssertEqual(store.sticky(withID: sticky.id)?.isVisible, false)
    }

    /// Shortcut labels follow the layout character: German
    /// Command-Z (key code 16) displays as Z, not ANSI Y.
    func testShortcutLabelUsesLayoutCharacter() {
        let germanZ = Shortcut(
            keyCode: 16,
            modifiers: Shortcut.commandModifier
        )
        let characters: [UInt32: String] = [16: "z", 6: "y"]
        XCTAssertEqual(
            germanZ.displayString(
                characterForKeyCode: { characters[$0] }
            ),
            "⌘Z"
        )
        let germanY = Shortcut(
            keyCode: 6,
            modifiers: Shortcut.commandModifier
        )
        XCTAssertEqual(
            germanY.displayString(
                characterForKeyCode: { characters[$0] }
            ),
            "⌘Y"
        )
    }

    /// Quit dialog: Cancel is the first button and carries
    /// Return. Return, keypad Enter and Escape cancel via the
    /// key monitor; Quit Anyway has no key equivalent.
    func testQuitAlertCancelIsSafeDefault() {
        let alert = NSAlert()
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        AppController.configureQuitAlert(alert)

        // Cancel is the first button and carries Return, matching
        // AppKit's default-button behaviour instead of fighting it.
        XCTAssertEqual(alert.buttons[0].title, "Cancel")
        XCTAssertEqual(alert.buttons[0].keyEquivalent, "\r")
        XCTAssertEqual(alert.buttons[1].title, "Quit Anyway")
        // Return, keypad Enter and Escape all cancel; other keys
        // do not end the dialog.
        XCTAssertTrue(AppController.quitAlertCancels(keyCode: 36))
        XCTAssertTrue(AppController.quitAlertCancels(keyCode: 76))
        XCTAssertTrue(AppController.quitAlertCancels(keyCode: 53))
        XCTAssertFalse(AppController.quitAlertCancels(keyCode: 0))
    }
}


final class Build10ServiceTests: XCTestCase {
    /// The Services entry must be declared so macOS shows
    /// "Create Sticky42 Note" without the user enabling it first:
    /// both pasteboard type spellings and an empty required
    /// context, with message and port matching the provider.
    func testServiceDeclarationIsComplete() {
        let services = Bundle.main.object(
            forInfoDictionaryKey: "NSServices"
        ) as? [[String: Any]]
        XCTAssertEqual(services?.count, 1)
        guard let service = services?.first else { return }

        XCTAssertEqual(
            service["NSMessage"] as? String,
            "createStickyFromService"
        )
        XCTAssertEqual(service["NSPortName"] as? String, "Sticky42")
        let sendTypes = service["NSSendTypes"] as? [String] ?? []
        XCTAssertTrue(sendTypes.contains("NSStringPboardType"))
        XCTAssertTrue(sendTypes.contains("public.utf8-plain-text"))
        let context = service["NSRequiredContext"] as? [String: Any]
        XCTAssertNotNil(context)
        XCTAssertEqual(context?.count, 0)
        let menuItem = service["NSMenuItem"] as? [String: String]
        XCTAssertEqual(menuItem?["default"], "Create Sticky42 Note")
    }
}


final class Build11CleanupTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A dismissed warning does not alert again when it flaps:
    /// per-app keyboard-layout switching clears the shortcut
    /// warning and restores it, and the second appearance must
    /// stay quiet. A different warning still alerts.
    func testDismissedWarningDoesNotRealertOnLayoutFlap() {
        var tracker = WarningAlertTracker()
        let warning = "The shortcut ⌘Z is a menu shortcut …"

        let first = tracker.freshWarnings(
            current: [warning],
            pending: []
        )
        XCTAssertEqual(first, [warning])
        tracker.markPresented(first)

        // Layout switches away: the warning clears.
        XCTAssertEqual(
            tracker.freshWarnings(current: [], pending: []),
            []
        )
        // Layout switches back: the same warning returns and must
        // not alert again this session.
        XCTAssertEqual(
            tracker.freshWarnings(current: [warning], pending: []),
            []
        )
        // A genuinely different warning still alerts.
        XCTAssertEqual(
            tracker.freshWarnings(
                current: [warning, "Storage warning"],
                pending: []
            ),
            ["Storage warning"]
        )
    }

    /// A saved frame on a connected screen is restored as-is,
    /// clamped to the minimum window size.
    func testRestoredFrameKeepsSavedFrameOnScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = AppController.restoredFrame(
            savedFrame: StickyFrame(
                x: 100, y: 200, width: 320, height: 260
            ),
            visibleFrames: [screen],
            mainVisibleFrame: screen,
            cascadeIndex: 0
        )
        XCTAssertEqual(
            frame,
            NSRect(x: 100, y: 200, width: 320, height: 260)
        )

        let clamped = AppController.restoredFrame(
            savedFrame: StickyFrame(
                x: 100, y: 200, width: 120, height: 90
            ),
            visibleFrames: [screen],
            mainVisibleFrame: screen,
            cascadeIndex: 0
        )
        XCTAssertEqual(clamped.width, 200)
        XCTAssertEqual(clamped.height, 140)
    }

    /// A saved frame on a disconnected display (or no saved
    /// frame) opens at default size cascading from the center of
    /// the main screen instead of off-screen.
    func testRestoredFrameCascadesWhenSavedFrameOffScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let offScreen = AppController.restoredFrame(
            savedFrame: StickyFrame(
                x: 5000, y: 5000, width: 320, height: 260
            ),
            visibleFrames: [screen],
            mainVisibleFrame: screen,
            cascadeIndex: 0
        )
        XCTAssertEqual(
            offScreen,
            NSRect(
                x: 720 - StickyFrame.defaultSize.width / 2,
                y: 450 - StickyFrame.defaultSize.height / 2,
                width: StickyFrame.defaultSize.width,
                height: StickyFrame.defaultSize.height
            )
        )

        let cascaded = AppController.restoredFrame(
            savedFrame: nil,
            visibleFrames: [screen],
            mainVisibleFrame: screen,
            cascadeIndex: 9
        )
        // The cascade wraps every eight stickies.
        XCTAssertEqual(cascaded.origin.x, offScreen.origin.x + 28)
        XCTAssertEqual(cascaded.origin.y, offScreen.origin.y - 28)
    }

    /// Moving/resizing a sticky persists its frame: after saving,
    /// a fresh store on the same directory loads the same frame.
    func testWindowFramePersistsAcrossStoreReload() {
        let store = StickyStore(storage: Storage(directory: directory))
        let sticky = store.addSticky(text: "Framed")
        let frame = StickyFrame(x: 123, y: 456, width: 340, height: 280)
        store.updateFrame(id: sticky.id, frame: frame)
        XCTAssertTrue(store.saveNow())

        let reloaded = StickyStore(
            storage: Storage(directory: directory)
        )
        XCTAssertEqual(
            reloaded.sticky(withID: sticky.id)?.frame,
            frame
        )
    }

    /// Launch-at-login registers only on the first launch; later
    /// launches respect the system status instead of undoing a
    /// switch-off in System Settings.
    func testLaunchAtLoginRegistrationDecision() {
        XCTAssertTrue(
            AppController.shouldRegisterLaunchAtLogin(
                isFirstLaunch: true,
                settingEnabled: true,
                systemEnabled: false
            )
        )
        // Not the first launch: never register again, even when
        // the setting is on and the system has it off.
        XCTAssertFalse(
            AppController.shouldRegisterLaunchAtLogin(
                isFirstLaunch: false,
                settingEnabled: true,
                systemEnabled: false
            )
        )
        // Setting off: nothing to register.
        XCTAssertFalse(
            AppController.shouldRegisterLaunchAtLogin(
                isFirstLaunch: true,
                settingEnabled: false,
                systemEnabled: false
            )
        )
        // Already enabled in the system: nothing to do.
        XCTAssertFalse(
            AppController.shouldRegisterLaunchAtLogin(
                isFirstLaunch: true,
                settingEnabled: true,
                systemEnabled: true
            )
        )
    }

    /// A reserved stored shortcut is dropped from the
    /// registration plan; the other shortcut still registers.
    func testReservedShortcutIsNotRegistered() {
        var settings = AppSettings.default
        settings.newStickyShortcut = Shortcut(
            keyCode: 16,
            modifiers: Shortcut.commandModifier
        )
        let plan = AppController.hotKeyRegistrationPlan(
            settings: settings,
            reserved: [settings.newStickyShortcut]
        )
        XCTAssertNil(plan.newSticky)
        XCTAssertEqual(
            plan.fromClipboard,
            settings.fromClipboardShortcut
        )

        let cleanPlan = AppController.hotKeyRegistrationPlan(
            settings: settings,
            reserved: []
        )
        XCTAssertEqual(cleanPlan.newSticky, settings.newStickyShortcut)
        XCTAssertEqual(
            cleanPlan.fromClipboard,
            settings.fromClipboardShortcut
        )
    }

    /// Registration outcomes become visible state: failure and
    /// reserved combinations warn and clear the status, success
    /// reports the active shortcuts.
    func testHotKeyStateWarningAndStatus() {
        let settings = AppSettings.default
        let name: (Shortcut) -> String = {
            $0.displayString(character: nil)
        }

        let failed = AppController.hotKeyState(
            settings: settings,
            reserved: [],
            failed: [.newSticky],
            displayName: name
        )
        XCTAssertNotNil(failed.warning)
        XCTAssertTrue(
            failed.warning?.contains("could not be registered") ?? false
        )
        XCTAssertNil(failed.status)

        let reserved = AppController.hotKeyState(
            settings: settings,
            reserved: [settings.fromClipboardShortcut],
            failed: [],
            displayName: name
        )
        XCTAssertTrue(
            reserved.warning?.contains("menu shortcut") ?? false
        )
        XCTAssertNil(reserved.status)

        let active = AppController.hotKeyState(
            settings: settings,
            reserved: [],
            failed: [],
            displayName: name
        )
        XCTAssertNil(active.warning)
        XCTAssertEqual(
            active.status,
            "Shortcuts active: ⌃⌥N for a new sticky, "
                + "⌃⌥V for a sticky from the clipboard."
        )
    }
}


final class Build14SelfDeleteTimerTests: XCTestCase {
    private var directory: URL!
    /// Fixed clock: timer tests never wait and never touch the
    /// real notes.
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore(now: @escaping () -> Date) -> StickyStore {
        StickyStore(storage: Storage(directory: directory), now: now)
    }

    func testTimerOptionsAndLabels() {
        XCTAssertEqual(
            SelfDeleteTimerOption.allCases.map(\.displayName),
            ["10 minutes", "30 minutes", "1 hour", "1 day", "1 week"]
        )
        XCTAssertEqual(
            SelfDeleteTimerOption.allCases.map(\.duration),
            [600, 1800, 3600, 86400, 604800]
        )
    }

    func testRemainingTimeText() {
        XCTAssertEqual(Sticky.remainingTimeText(seconds: 10 * 60), "10 min")
        XCTAssertEqual(Sticky.remainingTimeText(seconds: 24 * 60), "24 min")
        XCTAssertEqual(Sticky.remainingTimeText(seconds: 30), "1 min")
        XCTAssertEqual(Sticky.remainingTimeText(seconds: 60 * 60), "1 h")
        XCTAssertEqual(Sticky.remainingTimeText(seconds: 2 * 60 * 60), "2 h")
        XCTAssertEqual(Sticky.remainingTimeText(seconds: 23.5 * 60 * 60), "24 h")
        XCTAssertEqual(Sticky.remainingTimeText(seconds: 0), "1 min")
        XCTAssertEqual(Sticky.remainingTimeText(seconds: 24 * 60 * 60), "1 d")
        XCTAssertEqual(
            Sticky.remainingTimeText(seconds: 3 * 24 * 60 * 60),
            "3 d"
        )
        XCTAssertEqual(
            Sticky.remainingTimeText(seconds: 7 * 24 * 60 * 60),
            "7 d"
        )
        XCTAssertNil(Sticky(text: "No timer").remainingTimeText(at: start))
    }

    /// Setting a timer persists the expiry date in the store
    /// file, so it survives a restart.
    func testSetTimerPersistsAcrossReload() {
        let store = makeStore(now: { self.start })
        let sticky = store.addSticky(text: "Temporary")
        store.setSelfDeleteTimer(id: sticky.id, duration: 30 * 60)
        XCTAssertEqual(
            store.sticky(withID: sticky.id)?.expiresAt,
            start.addingTimeInterval(30 * 60)
        )
        XCTAssertEqual(
            store.nextExpiry,
            start.addingTimeInterval(30 * 60)
        )
        XCTAssertTrue(store.saveNow())

        let reloaded = makeStore(now: { self.start })
        XCTAssertEqual(
            reloaded.sticky(withID: sticky.id)?.expiresAt,
            start.addingTimeInterval(30 * 60)
        )
        XCTAssertEqual(
            reloaded.sticky(withID: sticky.id)?
                .remainingTimeText(at: start),
            "30 min"
        )
    }

    /// When the timer runs out while the app is running, only
    /// the expired sticky is deleted.
    func testExpiryDeletesOnlyExpiredStickies() {
        var current = start
        let store = makeStore(now: { current })
        let expiring = store.addSticky(text: "Expiring")
        let staying = store.addSticky(text: "Staying")
        let noTimer = store.addSticky(text: "No timer")
        store.setSelfDeleteTimer(id: expiring.id, duration: 10 * 60)
        store.setSelfDeleteTimer(id: staying.id, duration: 60 * 60)

        current = start.addingTimeInterval(10 * 60)
        let removed = store.deleteExpiredStickies()
        XCTAssertEqual(removed, [expiring.id])
        XCTAssertNil(store.sticky(withID: expiring.id))
        XCTAssertNotNil(store.sticky(withID: staying.id))
        XCTAssertNotNil(store.sticky(withID: noTimer.id))

        // A second check at the same time removes nothing more.
        XCTAssertEqual(store.deleteExpiredStickies(), [])
    }

    /// A timer that ran out while Sticky42 was not running
    /// deletes its sticky at load, and the deletion is written
    /// back immediately.
    func testExpiredOnLoadIsDeletedAndPersisted() throws {
        var data = StoreData.empty
        data.hasLaunchedBefore = true
        data.stickies = [
            Sticky(
                text: "Expired while away",
                expiresAt: start.addingTimeInterval(-60)
            ),
            Sticky(
                text: "Still running",
                expiresAt: start.addingTimeInterval(60 * 60)
            ),
            Sticky(text: "No timer"),
        ]
        let storage = Storage(directory: directory)
        XCTAssertTrue(storage.save(data))

        let store = makeStore(now: { self.start })
        XCTAssertEqual(
            store.stickies.map(\.text),
            ["Still running", "No timer"]
        )

        // Quit without any other change: the expired sticky must
        // stay gone from the file.
        XCTAssertTrue(store.saveNow())
        let reloaded = makeStore(now: { self.start })
        XCTAssertEqual(
            reloaded.stickies.map(\.text),
            ["Still running", "No timer"]
        )
    }

    /// The timer can be changed and switched off any time; after
    /// switching off, the old expiry deletes nothing.
    func testChangeAndCancelTimer() {
        var current = start
        let store = makeStore(now: { current })
        let sticky = store.addSticky(text: "Changeable")
        store.setSelfDeleteTimer(id: sticky.id, duration: 10 * 60)
        store.setSelfDeleteTimer(id: sticky.id, duration: 24 * 60 * 60)
        XCTAssertEqual(
            store.sticky(withID: sticky.id)?.expiresAt,
            start.addingTimeInterval(24 * 60 * 60)
        )

        store.clearSelfDeleteTimer(id: sticky.id)
        XCTAssertNil(store.sticky(withID: sticky.id)?.expiresAt)
        XCTAssertNil(store.nextExpiry)

        current = start.addingTimeInterval(8 * 24 * 60 * 60)
        XCTAssertEqual(store.deleteExpiredStickies(), [])
        XCTAssertNotNil(store.sticky(withID: sticky.id))
    }

    /// Deleting a sticky by hand removes its timer with it.
    func testManualDeleteRemovesTimer() {
        let store = makeStore(now: { self.start })
        let sticky = store.addSticky(text: "Delete me")
        store.setSelfDeleteTimer(id: sticky.id, duration: 10 * 60)
        XCTAssertNotNil(store.nextExpiry)

        store.delete(id: sticky.id)
        XCTAssertNil(store.nextExpiry)
        XCTAssertTrue(store.stickies.isEmpty)
    }

    /// Format version 2: a version 1 file (no `expiresAt` field)
    /// still loads, and new saves write version 2 so an older
    /// Sticky42 blocks saving instead of dropping timers.
    func testVersion1FileLoadsAndVersion2IsWritten() throws {
        XCTAssertEqual(StoreData.currentVersion, 2)
        var data = StoreData.empty
        data.version = 1
        data.hasLaunchedBefore = true
        data.stickies = [Sticky(text: "From version 1")]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(data)
        XCTAssertFalse(
            String(decoding: encoded, as: UTF8.self)
                .contains("expiresAt")
        )
        let storage = Storage(directory: directory)
        try encoded.write(to: storage.fileURL)

        let store = makeStore(now: { self.start })
        XCTAssertEqual(store.stickies.map(\.text), ["From version 1"])
        XCTAssertNil(store.stickies.first?.expiresAt)

        store.addSticky(text: "New")
        XCTAssertTrue(store.saveNow())
        guard case .loaded(let loaded) =
            Storage(directory: directory).load() else {
            XCTFail("Expected loaded store")
            return
        }
        XCTAssertEqual(loaded.version, 2)
    }

    /// The controller's expiry check closes the expired
    /// sticky's window and deletes the sticky permanently.
    func testControllerExpiryCheckClosesWindow() {
        let store = makeStore(now: { self.start })
        let controller = AppController(store: store)
        let sticky = store.addSticky(text: "Window closes")
        controller.openSticky(id: sticky.id)
        let window = NSApp.windows.first {
            $0.identifier?.rawValue == sticky.id.uuidString
        }
        XCTAssertNotNil(window)
        XCTAssertTrue(window?.isVisible ?? false)

        // Already overdue, as after waking from sleep.
        controller.setSelfDeleteTimer(id: sticky.id, duration: -60)
        controller.checkExpiredStickies()

        XCTAssertNil(store.sticky(withID: sticky.id))
        XCTAssertFalse(window?.isVisible ?? true)
    }

    /// Edit grace: editing shortly before expiry postpones
    /// deletion until two minutes after the last edit; editing
    /// long before expiry changes nothing.
    func testEditGracePostponesExpiry() {
        let editedEarly = Sticky(
            text: "Early",
            modifiedAt: start,
            expiresAt: start.addingTimeInterval(10 * 60)
        )
        XCTAssertEqual(
            editedEarly.effectiveExpiresAt,
            start.addingTimeInterval(10 * 60)
        )
        XCTAssertTrue(
            editedEarly.isExpired(
                at: start.addingTimeInterval(10 * 60)
            )
        )

        let editedLate = Sticky(
            text: "Late",
            modifiedAt: start.addingTimeInterval(9 * 60),
            expiresAt: start.addingTimeInterval(10 * 60)
        )
        XCTAssertEqual(
            editedLate.effectiveExpiresAt,
            start.addingTimeInterval(11 * 60)
        )
        XCTAssertFalse(
            editedLate.isExpired(
                at: start.addingTimeInterval(10 * 60)
            )
        )
        XCTAssertTrue(
            editedLate.isExpired(
                at: start.addingTimeInterval(11 * 60)
            )
        )
        // The remaining label stays honest during the grace.
        XCTAssertEqual(
            editedLate.remainingTimeText(
                at: start.addingTimeInterval(10 * 60)
            ),
            "1 min"
        )
        XCTAssertNil(Sticky(text: "No timer").effectiveExpiresAt)
    }

    /// Typing near expiry keeps the sticky alive through the
    /// store's expiry check until the grace has passed.
    func testTypingNearExpiryPostponesDeletion() {
        var current = start
        let store = makeStore(now: { current })
        let sticky = store.addSticky(text: "Almost gone")
        store.setSelfDeleteTimer(id: sticky.id, duration: 10 * 60)

        current = start.addingTimeInterval(9 * 60)
        store.updateText(id: sticky.id, text: "Almost gone!")
        XCTAssertEqual(
            store.nextExpiry,
            start.addingTimeInterval(11 * 60)
        )

        current = start.addingTimeInterval(10 * 60)
        XCTAssertEqual(store.deleteExpiredStickies(), [])
        XCTAssertNotNil(store.sticky(withID: sticky.id))

        current = start.addingTimeInterval(11 * 60)
        XCTAssertEqual(store.deleteExpiredStickies(), [sticky.id])
    }

    /// A refused or duplicate hide does not dirty the store:
    /// unchanged values are not saved again.
    func testUnchangedUpdateDoesNotSave() {
        let store = makeStore(now: { self.start })
        let sticky = store.addSticky(text: "Steady")
        XCTAssertTrue(store.saveNow())
        XCTAssertFalse(store.hasUnsavedChanges)

        store.updateVisible(id: sticky.id, isVisible: true)
        XCTAssertFalse(store.hasUnsavedChanges)

        store.updateVisible(id: sticky.id, isVisible: false)
        XCTAssertTrue(store.hasUnsavedChanges)
        XCTAssertTrue(store.saveNow())

        store.updateVisible(id: sticky.id, isVisible: false)
        store.setAllVisible(false)
        XCTAssertFalse(store.hasUnsavedChanges)
    }

    /// Cancel is the delete dialog's first, Return-triggered
    /// button; Delete has no key equivalent and needs a click.
    func testDeleteAlertCancelIsSafeDefault() {
        let alert = NSAlert()
        AppController.configureDeleteAlert(alert)
        XCTAssertEqual(
            alert.buttons.map(\.title),
            ["Cancel", "Delete"]
        )
        XCTAssertEqual(alert.buttons[0].keyEquivalent, "\r")
        XCTAssertEqual(alert.buttons[1].keyEquivalent, "")
    }

    /// Timer expiry with an open delete-confirmation sheet
    /// ends the sheet and closes the window instead of leaving
    /// the dialog hanging on an invisible window.
    func testExpiryWithOpenSheetClosesWindowAndSheet() {
        let store = makeStore(now: { self.start })
        let controller = AppController(store: store)
        let sticky = store.addSticky(text: "Sheet open")
        controller.openSticky(id: sticky.id)
        let window = NSApp.windows.first {
            $0.identifier?.rawValue == sticky.id.uuidString
        }
        XCTAssertNotNil(window)
        guard let window = window else { return }

        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.beginSheet(sheet) { _ in }
        XCTAssertNotNil(window.attachedSheet)

        controller.setSelfDeleteTimer(id: sticky.id, duration: -60)
        controller.checkExpiredStickies()

        XCTAssertNil(store.sticky(withID: sticky.id))
        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(window.isVisible)
    }
}


final class Build18ReviewTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() -> StickyStore {
        StickyStore(storage: Storage(directory: directory))
    }

    private func stickyWindow(for id: UUID) -> NSWindow? {
        NSApp.windows.first {
            $0.identifier?.rawValue == id.uuidString
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(
                mode: .default,
                before: Date().addingTimeInterval(0.02)
            )
        }
    }

    private func keyEvent(
        keyCode: UInt16,
        characters: String,
        window: NSWindow
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        return window
    }

    /// A Return aimed at another window is not consumed and
    /// does not cancel the delete dialog. The old app-wide
    /// monitor failed this: it only looked at the key code.
    func testDeleteAlertIgnoresReturnInAnotherWindow() {
        let dialog = makeWindow()
        let other = makeWindow()
        defer {
            dialog.close()
            other.close()
        }

        var cancelled = false
        let foreignReturn = keyEvent(
            keyCode: 36,
            characters: "\r",
            window: other
        )
        let passedThrough = AppController.handleDeleteAlertKeyDown(
            foreignReturn,
            dialogWindow: dialog
        ) {
            cancelled = true
        }
        XCTAssertNotNil(
            passedThrough,
            "Return in another window must reach that window"
        )
        XCTAssertFalse(cancelled)

        let foreignEscape = keyEvent(
            keyCode: 53,
            characters: "\u{1b}",
            window: other
        )
        XCTAssertNotNil(
            AppController.handleDeleteAlertKeyDown(
                foreignEscape,
                dialogWindow: dialog
            ) {
                cancelled = true
            }
        )
        XCTAssertFalse(cancelled)
    }

    /// Return and Escape on the delete dialog itself still
    /// cancel, including keypad Enter.
    func testDeleteAlertCancelsOnItsOwnReturnAndEscape() {
        let dialog = makeWindow()
        defer { dialog.close() }

        for (keyCode, characters) in [
            (UInt16(36), "\r"),
            (UInt16(76), "\r"),
            (UInt16(53), "\u{1b}"),
        ] {
            var cancelled = false
            let event = keyEvent(
                keyCode: keyCode,
                characters: characters,
                window: dialog
            )
            let result = AppController.handleDeleteAlertKeyDown(
                event,
                dialogWindow: dialog
            ) {
                cancelled = true
            }
            XCTAssertNil(result)
            XCTAssertTrue(cancelled)
        }

        var cancelled = false
        let otherKey = keyEvent(
            keyCode: 0,
            characters: "a",
            window: dialog
        )
        XCTAssertNotNil(
            AppController.handleDeleteAlertKeyDown(
                otherKey,
                dialogWindow: dialog
            ) {
                cancelled = true
            }
        )
        XCTAssertFalse(cancelled)
    }

    /// With a delete sheet open, a Return posted to another
    /// sticky must not dismiss the sheet. The old monitor
    /// swallowed that Return and closed the dialog.
    func testOpenDeleteSheetIgnoresReturnInAnotherSticky() {
        let store = makeStore()
        let controller = AppController(store: store)
        let deleting = store.addSticky(text: "Keep me")
        let other = store.addSticky(text: "Typing")
        controller.openSticky(id: deleting.id)
        controller.openSticky(id: other.id)

        guard let deletingWindow = stickyWindow(for: deleting.id),
              let otherWindow = stickyWindow(for: other.id) else {
            XCTFail("Expected both sticky windows")
            return
        }

        controller.requestDelete(id: deleting.id)
        waitUntil { deletingWindow.attachedSheet != nil }
        XCTAssertNotNil(deletingWindow.attachedSheet)
        XCTAssertTrue(
            controller.isDeleteConfirmationOpen(for: deleting.id)
        )

        otherWindow.makeKeyAndOrderFront(nil)
        let foreignReturn = keyEvent(
            keyCode: 36,
            characters: "\r",
            window: otherWindow
        )
        NSApp.sendEvent(foreignReturn)
        waitUntil(timeout: 0.3) { false }

        XCTAssertNotNil(
            deletingWindow.attachedSheet,
            "Return in another sticky must not close the delete sheet"
        )
        XCTAssertNotNil(store.sticky(withID: deleting.id))

        if let sheet = deletingWindow.attachedSheet {
            let dialogReturn = keyEvent(
                keyCode: 36,
                characters: "\r",
                window: sheet
            )
            NSApp.sendEvent(dialogReturn)
            waitUntil { deletingWindow.attachedSheet == nil }
        }
        XCTAssertNil(deletingWindow.attachedSheet)
        XCTAssertNotNil(
            store.sticky(withID: deleting.id),
            "Return on the dialog cancels instead of deleting"
        )
        XCTAssertFalse(
            controller.isDeleteConfirmationOpen(for: deleting.id)
        )

        controller.closeStickyWindow(id: deleting.id)
        controller.closeStickyWindow(id: other.id)
    }

    /// Asking to delete the same sticky twice, from the note
    /// and again as the overview would, leaves one dialog.
    func testSecondDeleteRequestKeepsOneDialog() {
        let store = makeStore()
        let controller = AppController(store: store)
        let sticky = store.addSticky(text: "Delete once")
        controller.openSticky(id: sticky.id)
        guard let window = stickyWindow(for: sticky.id) else {
            XCTFail("Expected sticky window")
            return
        }

        controller.requestDelete(id: sticky.id)
        waitUntil { window.attachedSheet != nil }
        let firstSheet = window.attachedSheet
        XCTAssertNotNil(firstSheet)
        XCTAssertTrue(
            controller.isDeleteConfirmationOpen(for: sticky.id)
        )

        controller.requestDelete(id: sticky.id)
        waitUntil(timeout: 0.3) { false }

        XCTAssertTrue(
            controller.isDeleteConfirmationOpen(for: sticky.id)
        )
        XCTAssertTrue(window.attachedSheet === firstSheet)
        let sheets = NSApp.windows.filter(\.isSheet)
        XCTAssertEqual(
            sheets.count,
            1,
            "A second delete request must not stack another dialog"
        )

        if let sheet = window.attachedSheet {
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            waitUntil {
                window.attachedSheet == nil
                    && !controller.isDeleteConfirmationOpen(
                        for: sticky.id
                    )
            }
        }
        XCTAssertNotNil(store.sticky(withID: sticky.id))
        controller.closeStickyWindow(id: sticky.id)
    }

    /// The welcome sticky must say that a timer deletes the
    /// note permanently, so "everything stays saved" is not
    /// read as covering timer expiry.
    func testWelcomeTextSaysTimerDeletesPermanently() {
        let text = AppController.welcomeText
        XCTAssertTrue(
            text.localizedCaseInsensitiveContains("self-delete timer")
        )
        XCTAssertTrue(
            text.localizedCaseInsensitiveContains("deleted permanently")
        )
        XCTAssertTrue(
            text.localizedCaseInsensitiveContains(
                "Everything else stays saved until you delete it"
            )
        )
    }

    /// At the 200 pt minimum width the header still fits when
    /// the clock shows a remaining-time label.
    func testHeaderFitsMinimumWidthWithTimerLabel() {
        let store = makeStore()
        let sticky = store.addSticky(text: "Narrow")
        store.setSelfDeleteTimer(id: sticky.id, duration: 59 * 60)
        XCTAssertEqual(
            store.sticky(withID: sticky.id)?
                .remainingTimeText(at: Date()),
            "59 min"
        )

        let view = StickyView(
            store: store,
            stickyID: sticky.id,
            focusOnAppear: false,
            onTogglePin: {},
            onHide: {},
            onDeleteRequest: {},
            onColorChange: { _ in },
            onSetSelfDeleteTimer: { _ in },
            onShowAll: {},
            onHideAll: {},
            onShowOverview: {}
        )
        .frame(width: 200, height: 140)

        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 140)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setContentSize(NSSize(width: 200, height: 140))
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        XCTAssertEqual(hosting.bounds.width, 200, accuracy: 0.5)
        XCTAssertLessThanOrEqual(
            hosting.fittingSize.width,
            200.5,
            "Header with remaining-time label must fit 200 pt"
        )
        window.close()
    }
}
