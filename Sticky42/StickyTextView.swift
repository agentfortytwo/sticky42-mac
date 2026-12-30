import AppKit
import SwiftUI

/// Plain-text editor for one sticky, backed by NSTextView so links
/// detected by LinkDetector become clickable (Command-click opens
/// them, the standard macOS behaviour in editable text).
struct StickyTextView: NSViewRepresentable {
    @Binding var text: String
    var focusOnAppear: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 14)
        textView.textColor = NSColor(calibratedWhite: 0.12, alpha: 1)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.string = text
        context.coordinator.applyLinkAttributes(to: textView)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = textView

        if focusOnAppear {
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else {
            return
        }
        context.coordinator.text = $text
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            context.coordinator.applyLinkAttributes(to: textView)
            let length = (text as NSString).length
            let location = min(selection.location, length)
            textView.setSelectedRange(NSRange(location: location, length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }
            text.wrappedValue = textView.string
            applyLinkAttributes(to: textView)
        }

        func textView(
            _ textView: NSTextView,
            clickedOnLink link: Any,
            at charIndex: Int
        ) -> Bool {
            if let url = link as? URL {
                NSWorkspace.shared.open(url)
                return true
            }
            if let string = link as? String, let url = URL(string: string) {
                NSWorkspace.shared.open(url)
                return true
            }
            return false
        }

        func applyLinkAttributes(to textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.removeAttribute(.link, range: fullRange)
            storage.removeAttribute(.underlineStyle, range: fullRange)
            storage.addAttribute(
                .font,
                value: NSFont.systemFont(ofSize: 14),
                range: fullRange
            )
            storage.addAttribute(
                .foregroundColor,
                value: NSColor(calibratedWhite: 0.12, alpha: 1),
                range: fullRange
            )
            for link in LinkDetector.links(in: storage.string) {
                storage.addAttribute(.link, value: link.url, range: link.range)
                storage.addAttribute(
                    .underlineStyle,
                    value: NSUnderlineStyle.single.rawValue,
                    range: link.range
                )
                storage.addAttribute(
                    .foregroundColor,
                    value: NSColor.systemBlue,
                    range: link.range
                )
            }
            storage.endEditing()
            textView.typingAttributes = [
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1),
            ]
        }
    }
}
