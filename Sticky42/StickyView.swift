import SwiftUI

/// The content of one sticky window: a colored header with pin,
/// self-delete timer, trash, menu and hide buttons above the
/// plain-text editor.
struct StickyView: View {
    @ObservedObject var store: StickyStore
    let stickyID: UUID
    var focusOnAppear: Bool
    var onTogglePin: () -> Void
    var onHide: () -> Void
    var onDeleteRequest: () -> Void
    var onColorChange: (StickyColor) -> Void
    /// Sets the self-delete timer to the given duration, or
    /// switches it off when nil.
    var onSetSelfDeleteTimer: (TimeInterval?) -> Void
    var onShowAll: () -> Void
    var onHideAll: () -> Void
    var onShowOverview: () -> Void

    private var sticky: Sticky? {
        store.sticky(withID: stickyID)
    }

    var body: some View {
        if let sticky = sticky {
            VStack(spacing: 0) {
                header(for: sticky)
                StickyTextView(
                    text: Binding(
                        get: { store.sticky(withID: stickyID)?.text ?? "" },
                        set: { store.updateText(id: stickyID, text: $0) }
                    ),
                    focusOnAppear: focusOnAppear
                )
            }
            .background(color(sticky.color.bodyRGB))
        } else {
            Color.clear
        }
    }

    private func header(for sticky: Sticky) -> some View {
        // Tight spacing and a shrinkable remaining-time label
        // keep pin, clock, trash, menu and hide on one line at
        // the 200 pt minimum width.
        HStack(spacing: 6) {
            Button(action: onTogglePin) {
                Image(systemName: sticky.isPinned ? "pin.fill" : "pin")
                    .opacity(sticky.isPinned ? 1.0 : 0.35)
            }
            .fixedSize()
            .help(sticky.isPinned
                ? "Unpin (no longer always on top)"
                : "Pin (always on top)")

            Spacer(minLength: 4)

            timerMenu(for: sticky)

            Button(action: onDeleteRequest) {
                Image(systemName: "trash")
            }
            .fixedSize()
            .help("Delete this sticky")

            Menu {
                ForEach(StickyColor.allCases) { color in
                    Button {
                        onColorChange(color)
                    } label: {
                        if color == sticky.color {
                            Label(color.displayName, systemImage: "checkmark")
                        } else {
                            Text(color.displayName)
                        }
                    }
                }
                Divider()
                Button("Hide Sticky") { onHide() }
                Button("Delete Sticky…") { onDeleteRequest() }
                Divider()
                Button("Show All Stickies") { onShowAll() }
                Button("Hide All Stickies") { onHideAll() }
                Divider()
                Button("Overview…") { onShowOverview() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Sticky options")

            Button(action: onHide) {
                Image(systemName: "xmark")
            }
            .fixedSize()
            .help("Hide this sticky (it is not deleted)")
        }
        .buttonStyle(.plain)
        .foregroundColor(Color(white: 0.2))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(color(sticky.color.headerRGB))
    }

    /// Clock button with the compact remaining time next to it
    /// while a timer runs. The menu sets or changes the timer;
    /// "Timer off" appears only while one is active. When the
    /// timer runs out the sticky is deleted permanently.
    @ViewBuilder
    private func timerMenu(for sticky: Sticky) -> some View {
        // Re-render every 30 seconds so the remaining time stays
        // current without any store change, but only while a
        // timer runs; without one the clock is static.
        if sticky.expiresAt != nil {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                timerMenuContent(
                    for: sticky,
                    remaining: sticky.remainingTimeText(
                        at: context.date
                    )
                )
            }
        } else {
            timerMenuContent(for: sticky, remaining: nil)
        }
    }

    private func timerMenuContent(
        for sticky: Sticky,
        remaining: String?
    ) -> some View {
        Group {
            Menu {
                Section("Delete this sticky in") {
                    ForEach(SelfDeleteTimerOption.allCases) { option in
                        Button(option.displayName) {
                            onSetSelfDeleteTimer(option.duration)
                        }
                    }
                }
                if sticky.expiresAt != nil {
                    Divider()
                    Button("Timer off") {
                        onSetSelfDeleteTimer(nil)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "timer")
                        .opacity(sticky.expiresAt == nil ? 0.35 : 1.0)
                        .fixedSize()
                    if let remaining = remaining {
                        Text(remaining)
                            .font(.caption)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .allowsTightening(true)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .help(remaining.map {
                "Self-delete timer: this sticky is deleted in \($0). "
                    + "Click to change it or switch it off."
            } ?? "Set a self-delete timer: the sticky is deleted "
                + "permanently when the time is up")
        }
    }

    private func color(
        _ rgb: (red: Double, green: Double, blue: Double)
    ) -> Color {
        Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
