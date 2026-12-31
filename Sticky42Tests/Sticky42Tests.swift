import AppKit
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
        XCTAssertEqual(Shortcut.defaultNewSticky.displayString, "⌃⌥N")
        XCTAssertEqual(Shortcut.defaultFromClipboard.displayString, "⌃⌥V")
    }
}

final class StickyModelTests: XCTestCase {
    func testTitleUsesFirstNonEmptyLine() {
        XCTAssertEqual(Sticky(text: "\n  Hello world  \nmore").title, "Hello world")
        XCTAssertEqual(Sticky(text: "").title, "Empty sticky")
        XCTAssertEqual(Sticky(text: "   \n").title, "Empty sticky")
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

    /// A newer format version is quarantined, never loaded or
    /// overwritten, and saving a fresh file works afterwards.
    func testUnsupportedVersionIsQuarantined() throws {
        let storage = Storage(directory: directory)
        let future = try writeStore(
            version: StoreData.currentVersion + 1,
            to: storage
        )

        guard case .quarantinedUnsupportedVersion(let version, let backup)
            = storage.load() else {
            XCTFail("Expected quarantined unsupported version")
            return
        }
        XCTAssertEqual(version, StoreData.currentVersion + 1)
        XCTAssertFalse(storage.isSavingBlocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.fileURL.path))
        XCTAssertEqual(try Data(contentsOf: backup), future)
        XCTAssertTrue(storage.save(.empty))
        XCTAssertEqual(try Data(contentsOf: backup), future)
    }

    /// A newer format version that cannot be moved aside blocks
    /// saving, so the newer file survives this older build.
    func testUnsupportedVersionBlockedWhenQuarantineImpossible() throws {
        let storage = Storage(directory: directory)
        let future = try writeStore(
            version: StoreData.currentVersion + 1,
            to: storage
        )
        makeReadOnly(directory)
        defer { makeWritable(directory) }

        guard case .unsupportedVersionBlocked = storage.load() else {
            XCTFail("Expected blocked unsupported version")
            return
        }
        XCTAssertTrue(storage.isSavingBlocked)
        XCTAssertFalse(storage.save(.empty))
        XCTAssertEqual(try Data(contentsOf: storage.fileURL), future)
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
}
