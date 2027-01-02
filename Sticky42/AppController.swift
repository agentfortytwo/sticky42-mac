import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Remembers which warnings have already been shown as an alert
/// this session, so a dismissed warning does not alert again when
/// it transiently clears and returns — for example when macOS
/// switches the keyboard layout per app and a shortcut warning
/// flaps with it. The trade-off: a warning that genuinely clears
/// and returns later in the same session also stays quiet; it is
/// still shown as a banner in the overview, and it alerts again
/// on the next launch. A different warning always alerts.
struct WarningAlertTracker {
    private(set) var presented: Set<String> = []

    /// Warnings in `current` that have neither been presented this
    /// session nor are already queued, in order, without
    /// duplicates. Clearing a warning does not forget it.
    func freshWarnings(
        current: [String],
        pending: [String]
    ) -> [String] {
        var seen = presented.union(pending)
        var fresh: [String] = []
        for warning in current where !seen.contains(warning) {
            seen.insert(warning)
            fresh.append(warning)
        }
        return fresh
    }

    mutating func markPresented(_ warnings: [String]) {
        presented.formUnion(warnings)
    }
}

/// Owns the store, the sticky windows, the overview window, the
/// menu bar item and the global shortcuts.
final class AppController: NSObject, ObservableObject, NSWindowDelegate {
    let store: StickyStore

    /// The store is injectable so unit tests can run against a
    /// temporary directory instead of the real notes.
    init(store: StickyStore = StickyStore()) {
        self.store = store
        super.init()
    }

    @Published private(set) var launchAtLoginEnabled = false
    /// Bumped when the keyboard layout changes at runtime, so the
    /// overview re-renders its shortcut labels in the new layout.
    @Published private(set) var keyboardLayoutRevision = 0

    private let hotKeyManager = HotKeyManager()
    private var statusItem: NSStatusItem?
    private var stickyWindows: [UUID: NSWindow] = [:]
    private var overviewWindow: NSWindow?
    private var serviceProvider: ServiceProvider?
    private var warningCancellable: AnyCancellable?
    /// Warnings already shown in an alert this session; see
    /// WarningAlertTracker for why clearing does not forget them.
    private var warningTracker = WarningAlertTracker()
    /// Warnings waiting for the alert currently on screen to close,
    /// so a second warning is never lost behind the first.
    private var pendingWarnings: [String] = []
    private var isShowingWarningAlert = false
    private var layoutChangeObserver: NSObjectProtocol?
    /// Fires when the next self-delete timer runs out (checked at
    /// least once a minute, so sleep and clock changes cannot
    /// leave an expired sticky behind for long).
    private var expiryTimer: Timer?
    private var expiryObservers: [NSObjectProtocol] = []
    /// Stickies that currently have a delete-confirmation dialog
    /// on screen. A second delete request for the same sticky
    /// brings that dialog forward instead of stacking another.
    private var openDeleteDialogIDs: Set<UUID> = []

    // MARK: - Launch

    /// Posted when the overview window closes, so an in-progress
    /// shortcut recording is cancelled instead of leaking its
    /// event monitor and leaving the global shortcuts paused.
    static let overviewWillCloseNotification = Notification.Name(
        "Sticky42OverviewWillClose"
    )

    func applicationDidFinishLaunching() {
        DiagnosticLog.log("Sticky42 launched, \(BuildInfo.displayString)")

        installMainMenu()

        serviceProvider = ServiceProvider(controller: self)
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()

        setUpStatusItem()

        hotKeyManager.onAction = { [weak self] action in
            switch action {
            case .newSticky:
                self?.createSticky()
            case .fromClipboard:
                self?.createStickyFromClipboard()
            }
        }
        registerHotKeys()
        observeKeyboardLayoutChanges()

        let isFirstLaunch = !store.hasLaunchedBefore
        syncLaunchAtLogin(isFirstLaunch: isFirstLaunch)

        if isFirstLaunch {
            store.markLaunched()
            let welcome = store.addSticky(text: Self.welcomeText)
            showStickyWindow(for: welcome.id, focus: false)
        } else {
            for sticky in store.stickies where sticky.isVisible {
                showStickyWindow(for: sticky.id, focus: false)
            }
        }

        // Timers that ran out while Sticky42 was not running
        // already deleted their stickies in the store at load;
        // from here the expiry check deletes stickies whose
        // timer runs out while the app is running.
        observeExpiryWakeAndClockChanges()
        scheduleExpiryCheck()

        presentWarningsDirectly()
    }

    // MARK: - Self-delete timers

    /// Sets or changes a sticky's self-delete timer, or switches
    /// it off when `duration` is nil.
    func setSelfDeleteTimer(id: UUID, duration: TimeInterval?) {
        if let duration = duration {
            store.setSelfDeleteTimer(id: id, duration: duration)
        } else {
            store.clearSelfDeleteTimer(id: id)
        }
        scheduleExpiryCheck()
    }

    /// Deletes stickies whose timer has run out (after the
    /// edit grace in the model), closes their windows and
    /// persists the deletion immediately. Permanent, with no
    /// undo: the timer is a cleanup aid.
    func checkExpiredStickies() {
        let removedIDs = store.deleteExpiredStickies()
        for id in removedIDs {
            closeStickyWindow(id: id)
        }
        if !removedIDs.isEmpty {
            store.saveNow()
        }
        scheduleExpiryCheck()
    }

    /// Arms the expiry check for the earliest pending timer,
    /// at most a minute out so a sleeping Mac or a changed
    /// system clock is picked up promptly after waking.
    private func scheduleExpiryCheck() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard let nextExpiry = store.nextExpiry else { return }
        let interval = min(
            max(nextExpiry.timeIntervalSinceNow, 0.1),
            60
        )
        expiryTimer = Timer.scheduledTimer(
            withTimeInterval: interval,
            repeats: false
        ) { [weak self] _ in
            self?.checkExpiredStickies()
        }
    }

    /// Waking from sleep and system-clock changes can make a
    /// timer overdue without the scheduled check having fired.
    private func observeExpiryWakeAndClockChanges() {
        let wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.checkExpiredStickies()
        }
        let clock = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.checkExpiredStickies()
        }
        expiryObservers = [wake, clock]
    }

    /// Warnings must not hide in the overview, which the user may
    /// never open: every new storage/save/shortcut/autostart warning
    /// is also shown as an alert, once per distinct message.
    /// Warnings that arrive together share one alert as a list, and
    /// one that arrives while an alert is on screen waits in a
    /// queue instead of being hidden behind it.
    private func presentWarningsDirectly() {
        warningCancellable = Publishers.CombineLatest4(
            store.$storageWarning,
            store.$saveWarning,
            store.$hotKeyWarning,
            store.$autostartWarning
        )
        .map { storage, save, hotKey, autostart in
            [storage, save, hotKey, autostart].compactMap { $0 }
        }
        .sink { [weak self] warnings in
            guard let self = self else { return }
            let fresh = self.warningTracker.freshWarnings(
                current: warnings,
                pending: self.pendingWarnings
            )
            guard !fresh.isEmpty else { return }
            self.pendingWarnings.append(contentsOf: fresh)
            self.presentPendingWarnings()
        }
    }

    /// Warnings in `current` that have neither been presented nor
    /// are already queued, in order, without duplicates.
    static func freshWarnings(
        current: [String],
        presented: Set<String>,
        pending: [String]
    ) -> [String] {
        WarningAlertTracker(presented: presented).freshWarnings(
            current: current,
            pending: pending
        )
    }

    private func presentPendingWarnings() {
        guard !isShowingWarningAlert, !pendingWarnings.isEmpty else {
            return
        }
        isShowingWarningAlert = true
        let batch = pendingWarnings
        pendingWarnings = []
        warningTracker.markPresented(batch)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.showWarningAlert(batch)
            self.isShowingWarningAlert = false
            // Anything that arrived while this alert was on screen
            // is presented next, combined the same way.
            self.presentPendingWarnings()
        }
    }

    private func showWarningAlert(_ warnings: [String]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Sticky42"
        alert.informativeText = warnings.count == 1
            ? warnings[0]
            : warnings.map { "• \($0)" }.joined(separator: "\n\n")
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Overview")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn {
            showOverview()
        }
    }

    /// Quitting with changes that cannot be saved asks first
    /// instead of silently losing them.
    func applicationShouldTerminate() -> NSApplication.TerminateReply {
        if store.saveNow() {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Your changes could not be saved"
        alert.informativeText = store.isSavingBlocked
            ? "Saving is blocked to protect your existing sticky "
                + "data, so changes from this run would be lost. "
                + "Quit anyway?"
            : "Sticky42 could not write its data file, so your "
                + "latest changes would be lost. Quit anyway?"
        // Cancel first: AppKit gives the first button Return and
        // the default-button look, which is exactly the safe
        // default here. Fighting that order (Quit Anyway first)
        // is what the first Build 9 CI runs caught — AppKit kept
        // resetting Return onto the first button.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        Self.configureQuitAlert(alert)
        NSApp.activate(ignoringOtherApps: true)
        // Belt and braces: whatever AppKit does to the buttons'
        // key equivalents while laying out the alert, Return and
        // Escape end this dialog as Cancel. Quitting despite
        // unsaved changes takes a deliberate click on Quit Anyway.
        let keyMonitor = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown
        ) { event in
            guard Self.quitAlertCancels(keyCode: event.keyCode) else {
                return event
            }
            NSApp.stopModal(withCode: .alertFirstButtonReturn)
            return nil
        }
        let response = alert.runModal()
        if let keyMonitor = keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        return response == .alertSecondButtonReturn
            ? .terminateNow
            : .terminateCancel
    }

    func applicationWillTerminate() {
        store.saveNow()
    }

    /// Cancel is the safe default in the quit dialog and is the
    /// first button, so AppKit's own Return/default-button
    /// behaviour points at Cancel instead of being fought. The
    /// key monitor in applicationShouldTerminate additionally
    /// ends the dialog as Cancel on Return, keypad Enter and
    /// Escape, whatever key equivalents AppKit assigns while
    /// laying out. Quitting despite unsaved changes must be a
    /// deliberate click on Quit Anyway.
    static func configureQuitAlert(_ alert: NSAlert) {
        _ = alert.window
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[0].keyEquivalentModifierMask = []
        alert.window.defaultButtonCell =
            alert.buttons[0].cell as? NSButtonCell
    }

    /// Return, keypad Enter and Escape cancel the quit dialog.
    static func quitAlertCancels(keyCode: UInt16) -> Bool {
        keyCode == 36 || keyCode == 76 || keyCode == 53
    }

    static var welcomeText: String {
        """
        Welcome to Sticky42!

        • Control-Option-N creates a new sticky anytime.
        • Control-Option-V creates a sticky from the clipboard.
        • Select text in any app, right-click, and choose \
        Services, then Create Sticky42 Note.
        • Just type text and links – Command-click a link \
        to open it.
        • The pin keeps a sticky always on top. The X only \
        hides a sticky; deleting happens via the trash can or menu.
        • The clock in the header sets a self-delete timer \
        for tidy-up notes: when the time is up, the sticky is \
        deleted permanently.
        • Everything else stays saved until you delete it, \
        locally on this Mac: no account, no cloud, no tracking.
        • Click the Sticky42 icon in the menu bar for a new \
        sticky, right-click it for the menu and the overview.
        """
    }

    // MARK: - Creating stickies

    @objc func createSticky() {
        let sticky = store.addSticky()
        showStickyWindow(for: sticky.id, focus: true)
    }

    @objc func createStickyFromClipboard() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        let sticky = store.addSticky(text: text)
        showStickyWindow(for: sticky.id, focus: true)
    }

    func createStickyFromSelection(_ text: String) {
        let sticky = store.addSticky(text: text)
        showStickyWindow(for: sticky.id, focus: true)
    }

    // MARK: - Sticky windows

    private func showStickyWindow(for id: UUID, focus: Bool) {
        guard let sticky = store.sticky(withID: id) else { return }
        let window = stickyWindows[id] ?? makeStickyWindow(for: sticky, focus: focus)
        applyWindowLevel(window, isPinned: sticky.isPinned)
        if focus {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            focusTextView(in: window)
        } else {
            window.orderFrontRegardless()
        }
    }

    private func makeStickyWindow(for sticky: Sticky, focus: Bool) -> NSWindow {
        let frame = restoredFrame(for: sticky)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier(sticky.id.uuidString)
        window.title = "Sticky42"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.minSize = NSSize(width: 200, height: 140)
        window.delegate = self
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }

        let id = sticky.id
        let view = StickyView(
            store: store,
            stickyID: id,
            focusOnAppear: focus,
            onTogglePin: { [weak self] in self?.togglePin(id: id) },
            onHide: { [weak self] in self?.hideSticky(id: id) },
            onDeleteRequest: { [weak self] in self?.requestDelete(id: id) },
            onColorChange: { [weak self] color in
                self?.store.updateColor(id: id, color: color)
            },
            onSetSelfDeleteTimer: { [weak self] duration in
                self?.setSelfDeleteTimer(id: id, duration: duration)
            },
            onShowAll: { [weak self] in self?.setAllVisible(true) },
            onHideAll: { [weak self] in self?.setAllVisible(false) },
            onShowOverview: { [weak self] in self?.showOverview() }
        )
        let hostingView = NSHostingView(rootView: view)
        hostingView.wantsLayer = true
        hostingView.layer?.cornerRadius = 8
        hostingView.layer?.masksToBounds = true
        window.contentView = hostingView

        stickyWindows[id] = window
        return window
    }

    private func restoredFrame(for sticky: Sticky) -> NSRect {
        Self.restoredFrame(
            savedFrame: sticky.frame,
            visibleFrames: NSScreen.screens.map(\.visibleFrame),
            mainVisibleFrame: NSScreen.main?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900),
            cascadeIndex: store.stickies.count
        )
    }

    /// The frame a sticky window opens with: the saved frame,
    /// clamped to the minimum size, when it still intersects a
    /// screen; otherwise a default-size frame cascading from the
    /// center of the main screen, so a sticky saved on a
    /// disconnected display does not open off-screen.
    static func restoredFrame(
        savedFrame: StickyFrame?,
        visibleFrames: [NSRect],
        mainVisibleFrame: NSRect,
        cascadeIndex: Int
    ) -> NSRect {
        if let frame = savedFrame {
            let rect = NSRect(
                x: frame.x, y: frame.y,
                width: max(frame.width, 200),
                height: max(frame.height, 140)
            )
            if visibleFrames.contains(where: {
                $0.intersects(rect)
            }) {
                return rect
            }
        }
        let offset = CGFloat(cascadeIndex % 8) * 28
        let width = StickyFrame.defaultSize.width
        let height = StickyFrame.defaultSize.height
        return NSRect(
            x: mainVisibleFrame.midX - width / 2 + offset,
            y: mainVisibleFrame.midY - height / 2 - offset,
            width: width,
            height: height
        )
    }

    private func applyWindowLevel(_ window: NSWindow, isPinned: Bool) {
        if isPinned {
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            window.level = .normal
            window.collectionBehavior = [.managed]
        }
    }

    func togglePin(id: UUID) {
        guard let sticky = store.sticky(withID: id) else { return }
        let pinned = !sticky.isPinned
        store.updatePinned(id: id, isPinned: pinned)
        if let window = stickyWindows[id] {
            applyWindowLevel(window, isPinned: pinned)
            if pinned {
                window.orderFrontRegardless()
            }
        }
    }

    /// Hides a sticky, unless its window has an open
    /// delete-confirmation sheet: hiding the window would hide
    /// the question with it. Every hide path goes through here
    /// (eye toggle, X button, Hide Sticky menu item, Command-W
    /// and Hide All), so the sheet check lives here and not per
    /// caller. The sticky stays marked visible, matching the
    /// screen, and its window comes to the front so the question
    /// is seen.
    func hideSticky(id: UUID) {
        if let window = stickyWindows[id],
           window.attachedSheet != nil {
            store.updateVisible(id: id, isVisible: true)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        store.updateVisible(id: id, isVisible: false)
        stickyWindows[id]?.orderOut(nil)
    }

    /// Opens a sticky from the overview: a hidden sticky becomes
    /// visible, a visible one comes to the front, and either way
    /// the window becomes key with the cursor in the text. The
    /// overview window stays open, so several stickies can be
    /// opened in a row.
    func openSticky(id: UUID) {
        guard let sticky = store.sticky(withID: id) else { return }
        if !sticky.isVisible {
            store.updateVisible(id: id, isVisible: true)
        }
        showStickyWindow(for: id, focus: true)
    }

    /// Puts keyboard focus into the sticky's text view, also for a
    /// window that already existed (focusOnAppear only covers
    /// newly created windows). Deferred one run-loop turn so a
    /// just-created SwiftUI hosting view has built its hierarchy.
    private func focusTextView(in window: NSWindow) {
        DispatchQueue.main.async { [weak window] in
            guard let window = window,
                  let contentView = window.contentView,
                  let textView = Self.findTextView(in: contentView)
            else { return }
            window.makeFirstResponder(textView)
            let length = (textView.string as NSString).length
            textView.setSelectedRange(
                NSRange(location: length, length: 0)
            )
        }
    }

    /// Finds the editor text view anywhere below a view.
    static func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView {
            return textView
        }
        for subview in view.subviews {
            if let textView = findTextView(in: subview) {
                return textView
            }
        }
        return nil
    }

    func toggleVisible(id: UUID) {
        guard let sticky = store.sticky(withID: id) else { return }
        if sticky.isVisible {
            hideSticky(id: id)
        } else {
            store.updateVisible(id: id, isVisible: true)
            showStickyWindow(for: id, focus: true)
        }
    }

    func setAllVisible(_ isVisible: Bool) {
        if isVisible {
            store.setAllVisible(true)
            for sticky in store.stickies {
                showStickyWindow(for: sticky.id, focus: false)
            }
        } else {
            // A sticky with an open delete-confirmation sheet stays
            // visible with its sheet: hiding the window would hide
            // the question with it. It also stays marked visible in
            // the store, so the saved state matches the screen.
            let sheetStickyIDs = Set(
                stickyWindows.compactMap { id, window in
                    window.attachedSheet == nil ? nil : id
                }
            )
            // The sheet sticky is skipped here so Hide All does
            // not pull it to the front; every other sticky goes
            // through the central hideSticky path, which rechecks
            // the sheet and keeps store and screen consistent.
            for id in Self.stickyIDsToHide(
                stickies: store.stickies,
                sheetStickyIDs: sheetStickyIDs
            ) {
                hideSticky(id: id)
            }
        }
    }

    /// Stickies Hide All may hide: all except those with an open
    /// delete-confirmation sheet.
    static func stickyIDsToHide(
        stickies: [Sticky],
        sheetStickyIDs: Set<UUID>
    ) -> [UUID] {
        stickies.map(\.id).filter { !sheetStickyIDs.contains($0) }
    }

    /// Closes a sticky window for good (manual delete and
    /// timer expiry share this path): an attached sheet is
    /// ended first, so no dialog is left hanging on an
    /// invisible window, and the window is closed rather than
    /// only ordered out. The delegate is detached first,
    /// because windowShouldClose would otherwise turn the
    /// close back into a hide.
    func closeStickyWindow(id: UUID) {
        openDeleteDialogIDs.remove(id)
        guard let window = stickyWindows[id] else { return }
        stickyWindows[id] = nil
        if let sheet = window.attachedSheet {
            window.endSheet(sheet, returnCode: .cancel)
        }
        window.delegate = nil
        window.close()
    }

    /// True while this sticky already has a delete-confirmation
    /// dialog on screen.
    func isDeleteConfirmationOpen(for id: UUID) -> Bool {
        openDeleteDialogIDs.contains(id)
    }

    /// Cancel is the first button of the delete dialog, so
    /// Enter cancels; deleting needs a deliberate click on
    /// Delete, matching the Windows app and the quit dialog.
    static func configureDeleteAlert(_ alert: NSAlert) {
        alert.alertStyle = .warning
        alert.messageText = "Delete this sticky permanently?"
        alert.informativeText = "This cannot be undone."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete")
        _ = alert.window
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[0].keyEquivalentModifierMask = []
        alert.buttons[1].keyEquivalent = ""
        alert.window.defaultButtonCell =
            alert.buttons[0].cell as? NSButtonCell
    }

    /// Return, keypad Enter and Escape cancel the delete
    /// dialog, but only when the key event belongs to that
    /// dialog's window. A Return typed in another sticky or
    /// another alert is left alone.
    static func handleDeleteAlertKeyDown(
        _ event: NSEvent,
        dialogWindow: NSWindow?,
        cancel: () -> Void
    ) -> NSEvent? {
        guard quitAlertCancels(keyCode: event.keyCode),
              let dialogWindow = dialogWindow,
              eventBelongs(to: dialogWindow, event: event)
        else {
            return event
        }
        cancel()
        return nil
    }

    /// Whether a key event was delivered to `dialogWindow`.
    /// Real events carry `event.window`; synthetic events used
    /// in tests may only carry the window number.
    static func eventBelongs(
        to dialogWindow: NSWindow,
        event: NSEvent
    ) -> Bool {
        if let eventWindow = event.window {
            return eventWindow === dialogWindow
        }
        return dialogWindow.windowNumber != 0
            && event.windowNumber == dialogWindow.windowNumber
    }

    func requestDelete(id: UUID) {
        guard store.sticky(withID: id) != nil else { return }
        if openDeleteDialogIDs.contains(id) {
            bringDeleteDialogToFront(id: id)
            return
        }

        let alert = NSAlert()
        Self.configureDeleteAlert(alert)

        let delete = { [weak self] in
            guard let self = self else { return }
            self.closeStickyWindow(id: id)
            // Deleting the sticky removes its timer with it.
            self.store.delete(id: id)
            self.scheduleExpiryCheck()
        }

        // Return, keypad Enter and Escape cancel, whatever key
        // equivalents AppKit assigns while laying out the alert.
        // The monitor only consumes keys aimed at this dialog.
        var keyMonitor: Any?
        let removeMonitor = {
            if let keyMonitor = keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
            keyMonitor = nil
        }
        let finishDialog = { [weak self] in
            removeMonitor()
            self?.openDeleteDialogIDs.remove(id)
        }

        openDeleteDialogIDs.insert(id)

        if let window = stickyWindows[id], window.isVisible {
            keyMonitor = NSEvent.addLocalMonitorForEvents(
                matching: .keyDown
            ) { [weak window] event in
                Self.handleDeleteAlertKeyDown(
                    event,
                    dialogWindow: window?.attachedSheet
                ) {
                    guard let window = window,
                          let sheet = window.attachedSheet else {
                        return
                    }
                    window.endSheet(
                        sheet,
                        returnCode: .alertFirstButtonReturn
                    )
                }
            }
            alert.beginSheetModal(for: window) { response in
                finishDialog()
                if response == .alertSecondButtonReturn {
                    delete()
                }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            let dialogWindow = alert.window
            keyMonitor = NSEvent.addLocalMonitorForEvents(
                matching: .keyDown
            ) { [weak dialogWindow] event in
                Self.handleDeleteAlertKeyDown(
                    event,
                    dialogWindow: dialogWindow
                ) {
                    NSApp.stopModal(withCode: .alertFirstButtonReturn)
                }
            }
            let response = alert.runModal()
            finishDialog()
            if response == .alertSecondButtonReturn {
                delete()
            }
        }
    }

    /// A second delete request for a sticky that already has a
    /// confirmation dialog brings that dialog forward instead
    /// of opening another one.
    private func bringDeleteDialogToFront(id: UUID) {
        NSApp.activate(ignoringOtherApps: true)
        if let window = stickyWindows[id], window.isVisible {
            window.makeKeyAndOrderFront(nil)
            window.attachedSheet?.makeKeyAndOrderFront(nil)
            return
        }
        NSApp.modalWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing a sticky window hides it; deletion is explicit.
        if let id = stickyID(for: sender) {
            hideSticky(id: id)
            return false
        }
        return true
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking away from the overview ends shortcut recording,
        // so the global shortcuts resume and no key typed into a
        // sticky is swallowed by the recorder.
        guard let window = notification.object as? NSWindow,
              window === overviewWindow else {
            return
        }
        NotificationCenter.default.post(
            name: Self.overviewWillCloseNotification,
            object: nil
        )
        resumeHotKeys()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === overviewWindow else {
            return
        }
        NotificationCenter.default.post(
            name: Self.overviewWillCloseNotification,
            object: nil
        )
        resumeHotKeys()
    }

    func windowDidMove(_ notification: Notification) {
        saveFrame(from: notification)
    }

    func windowDidResize(_ notification: Notification) {
        saveFrame(from: notification)
    }

    private func stickyID(for window: NSWindow) -> UUID? {
        guard let raw = window.identifier?.rawValue else { return nil }
        return UUID(uuidString: raw)
    }

    private func saveFrame(from notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = stickyID(for: window) else {
            return
        }
        let frame = window.frame
        store.updateFrame(
            id: id,
            frame: StickyFrame(
                x: frame.origin.x,
                y: frame.origin.y,
                width: frame.size.width,
                height: frame.size.height
            )
        )
    }

    // MARK: - Overview

    @objc func showOverview() {
        refreshLaunchAtLogin()
        if overviewWindow == nil {
            let view = OverviewView(store: store, controller: self)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 540, height: 660),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Sticky42 Overview"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: view)
            window.center()
            overviewWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        overviewWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Main menu

    /// A menu-bar app still needs a main menu: without an Edit menu
    /// AppKit has nowhere to route Command-C/V/X/Z/A, so those
    /// shortcuts do nothing in the stickies. Edit and Window items
    /// have no target, so the first responder (the text view, the
    /// key window) handles them.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenu = NSMenu(title: "Sticky42")
        let about = NSMenuItem(
            title: "About Sticky42",
            action: #selector(showOverview),
            keyEquivalent: ""
        )
        about.target = self
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(
            title: "Quit Sticky42",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        ))
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(
            title: "Undo",
            action: NSSelectorFromString("undo:"),
            keyEquivalent: "z"
        ))
        editMenu.addItem(NSMenuItem(
            title: "Redo",
            action: NSSelectorFromString("redo:"),
            keyEquivalent: "Z"
        ))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(
            title: "Cut",
            action: NSSelectorFromString("cut:"),
            keyEquivalent: "x"
        ))
        editMenu.addItem(NSMenuItem(
            title: "Copy",
            action: NSSelectorFromString("copy:"),
            keyEquivalent: "c"
        ))
        editMenu.addItem(NSMenuItem(
            title: "Paste",
            action: NSSelectorFromString("paste:"),
            keyEquivalent: "v"
        ))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(
            title: "Select All",
            action: NSSelectorFromString("selectAll:"),
            keyEquivalent: "a"
        ))
        let editItem = NSMenuItem()
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(
            title: "Close",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        ))
        let windowItem = NSMenuItem()
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(
            withLength: NSStatusItem.squareLength
        )
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "note.text",
                accessibilityDescription: "Sticky42"
            )
            button.toolTip =
                "Sticky42 — click for a new sticky, "
                + "right-click for the menu"
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        // No menu is assigned here on purpose: an assigned menu
        // would intercept left clicks too. The menu is built fresh
        // and popped up on right click instead, so its shortcut
        // labels always match the current settings.
    }

    /// What a status-item activation does.
    enum StatusItemAction: Equatable {
        case createSticky
        case showMenu
        case ignore
    }

    /// Left click creates a sticky, like the Windows version;
    /// right click and Control-click open the menu. A double-click
    /// creates only one sticky: the second click of the pair is
    /// ignored instead of leaving a second empty note behind.
    @objc private func statusItemClicked() {
        switch Self.statusItemAction(event: NSApp.currentEvent) {
        case .createSticky:
            createSticky()
        case .showMenu:
            showStatusMenu()
        case .ignore:
            break
        }
    }

    /// Decides from the activating event. `clickCount` is only
    /// valid on mouse events and reading it on any other event
    /// throws, so it is read for leftMouseUp only. A non-mouse
    /// activation (VoiceOver or another accessibility press, where
    /// the current event is something else entirely) creates a
    /// sticky, like a left click.
    static func statusItemAction(event: NSEvent?) -> StatusItemAction {
        guard let event = event else {
            return .createSticky
        }
        switch event.type {
        case .rightMouseUp:
            return .showMenu
        case .leftMouseUp:
            if event.modifierFlags.contains(.control) {
                return .showMenu
            }
            return event.clickCount < 2 ? .createSticky : .ignore
        default:
            return .createSticky
        }
    }

    private func showStatusMenu() {
        guard let statusItem = statusItem else { return }
        statusItem.menu = makeStatusMenu()
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(menuItem(
            title: "New Sticky",
            action: #selector(createSticky),
            shortcut: store.settings.newStickyShortcut
        ))
        menu.addItem(menuItem(
            title: "New Sticky from Clipboard",
            action: #selector(createStickyFromClipboard),
            shortcut: store.settings.fromClipboardShortcut
        ))
        menu.addItem(.separator())
        menu.addItem(menuItem(
            title: "Overview…",
            action: #selector(showOverview),
            shortcut: nil
        ))
        menu.addItem(menuItem(
            title: "Hide All Stickies",
            action: #selector(hideAll),
            shortcut: nil
        ))
        menu.addItem(menuItem(
            title: "Show All Stickies",
            action: #selector(showAll),
            shortcut: nil
        ))
        menu.addItem(.separator())
        menu.addItem(menuItem(
            title: "About Sticky42",
            action: #selector(showOverview),
            shortcut: nil
        ))
        let quit = NSMenuItem(
            title: "Quit Sticky42",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quit)
        return menu
    }

    private func menuItem(
        title: String,
        action: Selector,
        shortcut: Shortcut?
    ) -> NSMenuItem {
        var keyEquivalent = ""
        var modifierMask: NSEvent.ModifierFlags = []
        if let shortcut = shortcut {
            // The character in the current layout, so the menu
            // label matches the physical key on QWERTZ too.
            let name = KeyboardLayout.character(
                forKeyCode: shortcut.keyCode
            ) ?? Shortcut.keyName(for: shortcut.keyCode)
            if name.count == 1 {
                keyEquivalent = name.lowercased()
            }
            if shortcut.modifiers & Shortcut.controlModifier != 0 {
                modifierMask.insert(.control)
            }
            if shortcut.modifiers & Shortcut.optionModifier != 0 {
                modifierMask.insert(.option)
            }
            if shortcut.modifiers & Shortcut.shiftModifier != 0 {
                modifierMask.insert(.shift)
            }
            if shortcut.modifiers & Shortcut.commandModifier != 0 {
                modifierMask.insert(.command)
            }
        }
        let item = NSMenuItem(
            title: title,
            action: action,
            keyEquivalent: keyEquivalent
        )
        item.keyEquivalentModifierMask = modifierMask
        item.target = self
        return item
    }

    @objc private func hideAll() {
        setAllVisible(false)
    }

    @objc private func showAll() {
        setAllVisible(true)
    }

    // MARK: - Settings

    func applySettings(_ settings: AppSettings) {
        store.updateSettings(settings)
        registerHotKeys()
        // The status menu is rebuilt when it pops up, so changed
        // shortcut labels show up without extra work here.
    }

    private func registerHotKeys() {
        // Stored shortcuts are validated before registering: a
        // reserved menu combination (saved before the check existed
        // or under another keyboard layout) is never registered,
        // and the user is told to pick a different one.
        let plan = Self.hotKeyRegistrationPlan(
            settings: store.settings,
            reserved: reservedStoredShortcuts()
        )
        let failed = hotKeyManager.register(
            newSticky: plan.newSticky,
            fromClipboard: plan.fromClipboard
        )
        updateHotKeyState(failed: failed)
    }

    /// Which shortcuts may be registered: a reserved menu
    /// combination is dropped (nil) instead of registered, the
    /// other shortcut still registers.
    static func hotKeyRegistrationPlan(
        settings: AppSettings,
        reserved: [Shortcut]
    ) -> (newSticky: Shortcut?, fromClipboard: Shortcut?) {
        (
            newSticky: reserved.contains(settings.newStickyShortcut)
                ? nil
                : settings.newStickyShortcut,
            fromClipboard: reserved.contains(
                settings.fromClipboardShortcut
            )
                ? nil
                : settings.fromClipboardShortcut
        )
    }

    private func reservedStoredShortcuts() -> [Shortcut] {
        ShortcutValidation.reservedMenuShortcuts(
            in: store.settings,
            characterForKeyCode: {
                KeyboardLayout.character(forKeyCode: $0)
            }
        )
    }

    private func shortcutDisplayName(_ shortcut: Shortcut) -> String {
        shortcut.displayString(
            character: KeyboardLayout.character(
                forKeyCode: shortcut.keyCode
            )
        )
    }

    /// Pauses the global shortcuts while a new combination is being
    /// recorded, so the recorder receives the key press.
    func pauseHotKeys() {
        hotKeyManager.pause()
    }

    /// Resumes the global shortcuts after recording ends, however it
    /// ends (recorded, cancelled, target switched, overview closed).
    /// Goes through registerHotKeys so the stored combinations are
    /// revalidated against the current layout first — the layout
    /// may have changed while recording was paused.
    func resumeHotKeys() {
        guard hotKeyManager.isPaused else { return }
        registerHotKeys()
    }

    /// A keyboard-layout switch at runtime can turn a stored
    /// shortcut into a reserved menu combination (or free one):
    /// revalidate and re-register, and bump the revision so the
    /// overview labels follow the new layout. While recording is
    /// paused the revalidation happens on resume instead, so the
    /// recorder keeps receiving key presses.
    private func observeKeyboardLayoutChanges() {
        layoutChangeObserver = DistributedNotificationCenter.default()
            .addObserver(
                forName: KeyboardLayout
                    .selectedInputSourceChangedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self = self else { return }
                self.keyboardLayoutRevision += 1
                if !self.hotKeyManager.isPaused {
                    self.registerHotKeys()
                }
            }
    }

    deinit {
        expiryTimer?.invalidate()
        for observer in expiryObservers {
            NSWorkspace.shared.notificationCenter
                .removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        if let layoutChangeObserver = layoutChangeObserver {
            DistributedNotificationCenter.default()
                .removeObserver(layoutChangeObserver)
        }
    }

    private func updateHotKeyState(failed: [HotKeyManager.Action]) {
        let state = Self.hotKeyState(
            settings: store.settings,
            reserved: reservedStoredShortcuts(),
            failed: failed,
            displayName: { shortcutDisplayName($0) }
        )
        store.hotKeyWarning = state.warning
        store.hotKeyStatus = state.status
    }

    /// The visible shortcut state after a registration attempt:
    /// a warning naming reserved and failed combinations, or the
    /// active-shortcuts status when everything registered.
    static func hotKeyState(
        settings: AppSettings,
        reserved: [Shortcut],
        failed: [HotKeyManager.Action],
        displayName: (Shortcut) -> String
    ) -> (warning: String?, status: String?) {
        var warnings: [String] = []
        if !reserved.isEmpty {
            let names = reserved.map(displayName)
            warnings.append(
                "The shortcut \(names.joined(separator: ", ")) is a "
                + "menu shortcut (Copy, Paste, Undo, Quit, Close …), "
                + "so it was not registered as a global shortcut. "
                + "Please pick a different shortcut below."
            )
        }
        if !failed.isEmpty {
            let names = failed.map { action -> String in
                switch action {
                case .newSticky:
                    return displayName(settings.newStickyShortcut)
                case .fromClipboard:
                    return displayName(settings.fromClipboardShortcut)
                }
            }
            warnings.append(
                "The shortcut \(names.joined(separator: ", ")) could not be "
                + "registered, probably because another app already uses it. "
                + "You can pick a different one below."
            )
        }
        let warning = warnings.isEmpty
            ? nil
            : warnings.joined(separator: "\n\n")
        let status = failed.isEmpty && reserved.isEmpty
            ? "Shortcuts active: "
                + "\(displayName(settings.newStickyShortcut)) "
                + "for a new sticky, "
                + "\(displayName(settings.fromClipboardShortcut)) "
                + "for a sticky from the clipboard."
            : nil
        return (warning: warning, status: status)
    }

    // MARK: - Launch at login

    /// Registers launch-at-login only on the very first launch.
    /// Afterwards the SMAppService status is the truth and the
    /// toggle reflects it, so switching Sticky42 off in System
    /// Settings is respected instead of being undone on next launch.
    /// Launch-at-login is registered only on the very first
    /// launch, and only when the setting wants it and the system
    /// does not already have it. Later launches never register
    /// again, so switching Sticky42 off in System Settings is
    /// respected instead of undone.
    static func shouldRegisterLaunchAtLogin(
        isFirstLaunch: Bool,
        settingEnabled: Bool,
        systemEnabled: Bool
    ) -> Bool {
        isFirstLaunch && settingEnabled && !systemEnabled
    }

    private func syncLaunchAtLogin(isFirstLaunch: Bool) {
        if Self.shouldRegisterLaunchAtLogin(
            isFirstLaunch: isFirstLaunch,
            settingEnabled: store.settings.launchAtLogin,
            systemEnabled: SMAppService.mainApp.status == .enabled
        ) {
            do {
                try SMAppService.mainApp.register()
                store.autostartWarning = nil
            } catch {
                DiagnosticLog.error("Launch-at-login register failed: \(error)")
                store.autostartWarning =
                    "Sticky42 could not switch on launch at login. "
                    + "You can try again with the switch below, or "
                    + "allow it in System Settings → General → "
                    + "Login Items."
            }
        }
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    /// Re-reads the real launch-at-login state from the system, so
    /// the toggle never shows a stale value after the user changed
    /// it in System Settings while Sticky42 was running.
    func refreshLaunchAtLogin() {
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            store.autostartWarning = nil
        } catch {
            DiagnosticLog.error("Launch-at-login change failed: \(error)")
            store.autostartWarning = enabled
                ? "Sticky42 could not switch on launch at login. "
                    + "You can allow it in System Settings → "
                    + "General → Login Items."
                : "Sticky42 could not switch off launch at login. "
                    + "You can switch it off in System Settings → "
                    + "General → Login Items."
        }
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
        var settings = store.settings
        settings.launchAtLogin = launchAtLoginEnabled
        store.updateSettings(settings)
    }
}

/// Receives the "Create Sticky42 Note" macOS Service, which hands
/// over the current selection from any app. No Accessibility
/// permission is involved and the clipboard is left untouched.
final class ServiceProvider: NSObject {
    private weak var controller: AppController?

    init(controller: AppController) {
        self.controller = controller
    }

    @objc func createStickyFromService(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pasteboard.string(forType: .string),
              !text.isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.controller?.createStickyFromSelection(text)
        }
    }
}
