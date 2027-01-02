import AppKit
import SwiftUI

/// Overview window: search and manage all stickies, change the
/// shortcuts and the launch-at-login setting, and see About info.
struct OverviewView: View {
    @ObservedObject var store: StickyStore
    @ObservedObject var controller: AppController

    @State private var searchText = ""
    @State private var hoveredStickyID: UUID?
    @State private var recordingTarget: ShortcutTarget?
    @State private var shortcutMessage: String?

    enum ShortcutTarget {
        case newSticky
        case fromClipboard
    }

    private var filteredStickies: [Sticky] {
        let sorted = store.stickies.sorted { $0.modifiedAt > $1.modifiedAt }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return sorted }
        return sorted.filter {
            $0.text.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection

                if let warning = store.storageWarning {
                    warningBanner(warning) {
                        store.dismissStorageWarning()
                    }
                }
                if let warning = store.saveWarning {
                    if store.isSavingBlocked {
                        // No Dismiss: the cause persists all run.
                        warningBanner(warning)
                    } else {
                        warningBanner(warning) {
                            store.dismissSaveWarning()
                        }
                    }
                }
                if let warning = store.hotKeyWarning {
                    warningBanner(warning) {
                        store.hotKeyWarning = nil
                    }
                }
                if let warning = store.autostartWarning {
                    warningBanner(warning) {
                        store.autostartWarning = nil
                    }
                }

                stickiesSection
                Divider()
                settingsSection
                Divider()
                aboutSection
            }
            .padding(20)
        }
        .frame(minWidth: 460, minHeight: 560)
        .onReceive(
            NotificationCenter.default.publisher(
                for: AppController.overviewWillCloseNotification
            )
        ) { _ in
            cancelRecording()
        }
        // Leaving the overview window (clicking a sticky or another
        // app) ends recording too: otherwise the global shortcuts
        // stay paused and the next key typed into a sticky is
        // swallowed by the recorder.
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSWindow.didResignKeyNotification
            )
        ) { _ in
            cancelRecording()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didResignActiveNotification
            )
        ) { _ in
            cancelRecording()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification
            )
        ) { _ in
            controller.refreshLaunchAtLogin()
        }
        .onAppear {
            controller.refreshLaunchAtLogin()
        }
        .onDisappear {
            cancelRecording()
        }
    }

    /// Ends any in-progress shortcut recording: the recorder button
    /// stops its event monitor when it stops being the recording
    /// target, and the global shortcuts resume.
    private func cancelRecording() {
        guard recordingTarget != nil else { return }
        recordingTarget = nil
        controller.resumeHotKeys()
    }

    // MARK: - Header

    /// App icon and name, so the overview is recognisable as
    /// belonging to Sticky42 at a glance.
    private var headerSection: some View {
        HStack(spacing: 12) {
            appIcon
            Text("Sticky42")
                .font(.title)
                .fontWeight(.semibold)
            Spacer()
        }
    }

    /// The app logo, shown in the header and in About.
    private var appIcon: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: 44, height: 44)
            .cornerRadius(10)
    }

    // MARK: - Stickies

    private var stickiesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Stickies")
                    .font(.title2)
                    .fontWeight(.semibold)
                Spacer()
                Button("New Sticky") { controller.createSticky() }
                Button("Hide All") { controller.setAllVisible(false) }
                Button("Show All") { controller.setAllVisible(true) }
            }

            TextField("Search stickies", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()

            if filteredStickies.isEmpty {
                Text(store.stickies.isEmpty
                    ? "No stickies yet. Press \(shortcutLabel(store.settings.newStickyShortcut)) anywhere to create one."
                    : "No stickies match your search.")
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(filteredStickies) { sticky in
                    stickyRow(sticky)
                }
            }
        }
    }

    /// One sticky in the overview. Clicking the row opens the
    /// sticky (hidden ones become visible, visible ones come to
    /// the front, cursor in the text); the eye and trash buttons
    /// keep their own actions and do not trigger the row. The
    /// overview stays open either way.
    private func stickyRowSubtitle(
        _ sticky: Sticky,
        remaining: String?
    ) -> some View {
        HStack(spacing: 8) {
            Text(sticky.isVisible ? "Visible" : "Hidden")
            if let remaining = remaining {
                Label(remaining, systemImage: "timer")
                    .help(
                        "Self-delete timer: this sticky is "
                            + "deleted in \(remaining)"
                    )
            }
        }
        .font(.caption)
        .foregroundColor(.secondary)
    }

    private func stickyRow(_ sticky: Sticky) -> some View {
        HStack(spacing: 10) {
            Button {
                controller.openSticky(id: sticky.id)
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(Color(
                            red: sticky.color.bodyRGB.red,
                            green: sticky.color.bodyRGB.green,
                            blue: sticky.color.bodyRGB.blue
                        ))
                        .overlay(
                            Circle().stroke(Color.secondary.opacity(0.4))
                        )
                        .frame(width: 14, height: 14)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(sticky.title)
                            .lineLimit(1)
                        // Re-render every 30 seconds so a running
                        // self-delete timer's remaining time stays
                        // current while the overview is open, but
                        // only for rows with a timer; the rest
                        // are static.
                        if sticky.expiresAt != nil {
                            TimelineView(
                                .periodic(from: .now, by: 30)
                            ) { context in
                                stickyRowSubtitle(
                                    sticky,
                                    remaining: sticky
                                        .remainingTimeText(
                                            at: context.date
                                        )
                                )
                            }
                        } else {
                            stickyRowSubtitle(sticky, remaining: nil)
                        }
                    }

                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open sticky")

            Button {
                controller.toggleVisible(id: sticky.id)
            } label: {
                // State icon: open eye = visible, crossed eye =
                // hidden (dimmed). The tooltip names the action.
                Image(systemName: sticky.isVisible ? "eye" : "eye.slash")
                    .opacity(sticky.isVisible ? 1.0 : 0.4)
            }
            .help(sticky.isVisible ? "Hide sticky" : "Show sticky")

            Button {
                controller.requestDelete(id: sticky.id)
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete sticky")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(
                    hoveredStickyID == sticky.id ? 0.06 : 0
                ))
        )
        .onHover { hovering in
            hoveredStickyID = hovering ? sticky.id : nil
            if hovering {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            if hoveredStickyID == sticky.id {
                hoveredStickyID = nil
                NSCursor.arrow.set()
            }
        }
    }

    // MARK: - Settings

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings")
                .font(.title2)
                .fontWeight(.semibold)

            shortcutRow(
                title: "New sticky",
                shortcut: store.settings.newStickyShortcut,
                target: .newSticky
            )
            shortcutRow(
                title: "New sticky from clipboard",
                shortcut: store.settings.fromClipboardShortcut,
                target: .fromClipboard
            )

            Text("To change a shortcut, click it, then press the new "
                + "combination. Esc cancels.")
                .font(.caption)
                .foregroundColor(.secondary)

            if recordingTarget != nil {
                Text("Recording… the current shortcuts are paused "
                    + "until you press a combination or Esc.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if let status = store.hotKeyStatus {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if let message = shortcutMessage {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            Text("Select text in any app, then right-click and choose "
                + "Services → Create Sticky42 Note to turn the selection "
                + "into a sticky.\n\n"
                + "Tip: give that service its own shortcut. Open System "
                + "Settings → Keyboard → Keyboard Shortcuts → Services → "
                + "Text → Create Sticky42 Note, double-click “none”, "
                + "then press a shortcut, for example ⌃⌥S. After that, "
                + "select text anywhere and press your shortcut — the "
                + "sticky appears with no menu and no copying.")
                .font(.caption)
                .foregroundColor(.secondary)

            Toggle(
                "Launch Sticky42 at login",
                isOn: Binding(
                    get: { controller.launchAtLoginEnabled },
                    set: { controller.setLaunchAtLogin($0) }
                )
            )

            Text("All stickies stay locally on this Mac.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    /// Shortcut label in the current keyboard layout, matching
    /// the status menu instead of the ANSI key names.
    private func shortcutLabel(_ shortcut: Shortcut) -> String {
        shortcut.displayString(characterForKeyCode: {
            KeyboardLayout.character(forKeyCode: $0)
        })
    }

    private func shortcutRow(
        title: String,
        shortcut: Shortcut,
        target: ShortcutTarget
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            ShortcutRecorderButton(
                shortcut: shortcut,
                isRecording: recordingTarget == target,
                onStartRecording: {
                    shortcutMessage = nil
                    recordingTarget = target
                    controller.pauseHotKeys()
                },
                onRecord: { candidate, character in
                    recordingTarget = nil
                    controller.resumeHotKeys()
                    applyShortcut(
                        candidate,
                        character: character,
                        target: target
                    )
                },
                onCancel: {
                    recordingTarget = nil
                    controller.resumeHotKeys()
                }
            )
        }
    }

    private func applyShortcut(
        _ candidate: Shortcut,
        character: String?,
        target: ShortcutTarget
    ) {
        var settings = store.settings
        let other = target == .newSticky
            ? settings.fromClipboardShortcut
            : settings.newStickyShortcut
        switch ShortcutValidation.validate(
            candidate: candidate,
            other: other,
            character: character
        ) {
        case .ok:
            if target == .newSticky {
                settings.newStickyShortcut = candidate
            } else {
                settings.fromClipboardShortcut = candidate
            }
            controller.applySettings(settings)
            shortcutMessage = nil
        case .missingModifier:
            shortcutMessage =
                "A shortcut needs Control, Option or Command. Nothing was changed."
        case .conflictsWithOther:
            shortcutMessage =
                "That shortcut is already used for the other action. Nothing was changed."
        case .conflictsWithMenu:
            shortcutMessage =
                "\(candidate.displayString(character: character)) "
                + "is a menu shortcut (Copy, Paste, "
                + "Undo, Quit, Close …). As a global shortcut it would "
                + "block that everywhere, so it cannot be used. "
                + "Nothing was changed."
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                appIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text("About Sticky42")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text(BuildInfo.displayString)
                        .foregroundColor(.secondary)
                }
            }

            Text("Simple sticky notes that stay on your Mac. "
                + "No account, no cloud, no tracking.")
                .foregroundColor(.secondary)

            HStack(spacing: 16) {
                linkButton("agentfortytwo.com", "https://agentfortytwo.com")
                linkButton(
                    "Privacy Policy",
                    "https://github.com/agentfortytwo/sticky42-mac/blob/main/PRIVACY.md"
                )
                linkButton(
                    "Support",
                    "https://github.com/agentfortytwo/sticky42-mac/issues"
                )
            }

            Text("© 2026 AgentFortyTwo. All rights reserved.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func linkButton(_ title: String, _ urlString: String) -> some View {
        Button(title) {
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        }
        .buttonStyle(.link)
    }

    private func warningBanner(
        _ message: String,
        onDismiss: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(message)
                .font(.callout)
            Spacer()
            if let onDismiss = onDismiss {
                Button("Dismiss", action: onDismiss)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
        .cornerRadius(8)
    }
}

/// A button that records the next key combination pressed. The
/// recorded character (in the current keyboard layout) travels
/// with the shortcut, so validation can tell a German Command-Z
/// from Command-Y.
struct ShortcutRecorderButton: View {
    var shortcut: Shortcut
    var isRecording: Bool
    var onStartRecording: () -> Void
    var onRecord: (Shortcut, String?) -> Void
    var onCancel: () -> Void

    @State private var monitor: Any?

    var body: some View {
        Button(isRecording ? "Press shortcut… (Esc cancels)" : shortcut.displayString(characterForKeyCode: { KeyboardLayout.character(forKeyCode: $0) })) {
            if !isRecording {
                onStartRecording()
                startMonitor()
            }
        }
        .frame(minWidth: 170)
        .onChange(of: isRecording) { _, recording in
            // Switching to the other shortcut (or cancelling from
            // outside) must not leave this monitor behind: exactly
            // one recorder monitor exists at a time.
            if !recording {
                stopMonitor()
            }
        }
        .onDisappear { stopMonitor() }
    }

    private func startMonitor() {
        stopMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape
                stopMonitor()
                onCancel()
                return nil
            }
            let flags = event.modifierFlags
            var modifiers: UInt32 = 0
            if flags.contains(.control) { modifiers |= Shortcut.controlModifier }
            if flags.contains(.option) { modifiers |= Shortcut.optionModifier }
            if flags.contains(.shift) { modifiers |= Shortcut.shiftModifier }
            if flags.contains(.command) { modifiers |= Shortcut.commandModifier }
            let candidate = Shortcut(
                keyCode: UInt32(event.keyCode),
                modifiers: modifiers
            )
            stopMonitor()
            onRecord(candidate, event.charactersIgnoringModifiers)
            return nil
        }
    }

    private func stopMonitor() {
        if let monitor = monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
