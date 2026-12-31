import SwiftUI

/// The content of one sticky window: a colored header with pin,
/// trash, menu and hide buttons above the plain-text editor.
struct StickyView: View {
    @ObservedObject var store: StickyStore
    let stickyID: UUID
    var focusOnAppear: Bool
    var onTogglePin: () -> Void
    var onHide: () -> Void
    var onDeleteRequest: () -> Void
    var onColorChange: (StickyColor) -> Void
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
        HStack(spacing: 10) {
            Button(action: onTogglePin) {
                Image(systemName: sticky.isPinned ? "pin.fill" : "pin")
                    .opacity(sticky.isPinned ? 1.0 : 0.35)
            }
            .help(sticky.isPinned
                ? "Unpin (no longer always on top)"
                : "Pin (always on top)")

            Spacer()

            Button(action: onDeleteRequest) {
                Image(systemName: "trash")
            }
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
            .help("Hide this sticky (it is not deleted)")
        }
        .buttonStyle(.plain)
        .foregroundColor(Color(white: 0.2))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(color(sticky.color.headerRGB))
    }

    private func color(
        _ rgb: (red: Double, green: Double, blue: Double)
    ) -> Color {
        Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
