import AppKit
import ServiceManagement
import SwiftUI

/// Owns the store, the sticky windows, the overview window, the
/// menu bar item and the global shortcuts.
final class AppController: NSObject, ObservableObject, NSWindowDelegate {
    let store = StickyStore()

    @Published private(set) var launchAtLoginEnabled = false

    private let hotKeyManager = HotKeyManager()
    private var statusItem: NSStatusItem?
    private var stickyWindows: [UUID: NSWindow] = [:]
    private var overviewWindow: NSWindow?
    private var serviceProvider: ServiceProvider?

    // MARK: - Launch

    func applicationDidFinishLaunching() {
        DiagnosticLog.log("Sticky42 launched, \(BuildInfo.displayString)")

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

        syncLaunchAtLogin()

        if !store.hasLaunchedBefore {
            store.markLaunched()
            let welcome = store.addSticky(text: Self.welcomeText)
            showStickyWindow(for: welcome.id, focus: false)
        } else {
            for sticky in store.stickies where sticky.isVisible {
                showStickyWindow(for: sticky.id, focus: false)
            }
        }
    }

    func applicationWillTerminate() {
        store.saveNow()
    }

    private static var welcomeText: String {
        """
        Welcome to Sticky42!

        Press Control-Option-N anywhere to create a new sticky.
        Press Control-Option-V to turn your clipboard into a sticky.
        Select text in any app, right-click, and choose Services, \
        then Create Sticky42 Note.

        The pin keeps a sticky always on top. The X only hides a \
        sticky; the trash can deletes it. Command-click a link to \
        open it.

        Everything stays on this Mac: no account, no cloud, no \
        tracking. Shortcuts and all your stickies are in the \
        overview, behind the Sticky42 icon in the menu bar.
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
            }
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
        if let frame = sticky.frame {
            let rect = NSRect(
                x: frame.x, y: frame.y,
                width: max(frame.width, 200),
                height: max(frame.height, 140)
            )
            let onScreen = NSScreen.screens.contains {
                $0.visibleFrame.intersects(rect)
            }
            if onScreen {
                return rect
            }
        }
        // Cascade new stickies from the center of the main screen.
        let visible = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let offset = CGFloat(store.stickies.count % 8) * 28
        let width = StickyFrame.defaultSize.width
        let height = StickyFrame.defaultSize.height
        return NSRect(
            x: visible.midX - width / 2 + offset,
            y: visible.midY - height / 2 - offset,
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

    func hideSticky(id: UUID) {
        store.updateVisible(id: id, isVisible: false)
        stickyWindows[id]?.orderOut(nil)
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
        store.setAllVisible(isVisible)
        if isVisible {
            for sticky in store.stickies {
                showStickyWindow(for: sticky.id, focus: false)
            }
        } else {
            for window in stickyWindows.values {
                window.orderOut(nil)
            }
        }
    }

    func requestDelete(id: UUID) {
        guard store.sticky(withID: id) != nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete this sticky permanently?"
        alert.informativeText = "This cannot be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = "\u{1b}"

        let delete = { [weak self] in
            guard let self = self else { return }
            self.stickyWindows[id]?.orderOut(nil)
            self.stickyWindows[id] = nil
            self.store.delete(id: id)
        }

        if let window = stickyWindows[id], window.isVisible {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    delete()
                }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                delete()
            }
        }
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
            window.contentView = NSHostingView(rootView: view)
            window.center()
            overviewWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        overviewWindow?.makeKeyAndOrderFront(nil)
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
            button.toolTip = "Sticky42"
        }
        statusItem = item
        rebuildMenu()
    }

    private func rebuildMenu() {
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
        statusItem?.menu = menu
    }

    private func menuItem(
        title: String,
        action: Selector,
        shortcut: Shortcut?
    ) -> NSMenuItem {
        var keyEquivalent = ""
        var modifierMask: NSEvent.ModifierFlags = []
        if let shortcut = shortcut {
            let name = Shortcut.keyName(for: shortcut.keyCode)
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
        rebuildMenu()
    }

    private func registerHotKeys() {
        let failed = hotKeyManager.register(
            newSticky: store.settings.newStickyShortcut,
            fromClipboard: store.settings.fromClipboardShortcut
        )
        if failed.isEmpty {
            store.hotKeyWarning = nil
        } else {
            let names = failed.map { action -> String in
                switch action {
                case .newSticky:
                    return store.settings.newStickyShortcut.displayString
                case .fromClipboard:
                    return store.settings.fromClipboardShortcut.displayString
                }
            }
            store.hotKeyWarning =
                "The shortcut \(names.joined(separator: ", ")) could not be "
                + "registered, probably because another app already uses it. "
                + "You can pick a different one below."
        }
    }

    // MARK: - Launch at login

    private func syncLaunchAtLogin() {
        if store.settings.launchAtLogin,
           SMAppService.mainApp.status != .enabled {
            do {
                try SMAppService.mainApp.register()
            } catch {
                DiagnosticLog.error("Launch-at-login register failed: \(error)")
            }
        }
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            DiagnosticLog.error("Launch-at-login change failed: \(error)")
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
