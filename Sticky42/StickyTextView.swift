import AppKit
import SwiftUI

/// Plain-text editor for one sticky, backed by NSTextView so links
/// detected by LinkDetector become clickable (Command-click opens
/// them, the standard macOS behaviour in editable text).
struct StickyTextView: NSViewRepresentable {
    @Binding var text: String
    var focusOnAppear: Bool

    /// The one text colour used everywhere in a sticky: dark on the
    /// pastel sticky colours, independent of the system appearance.
    static let textColor = NSColor(calibratedWhite: 0.12, alpha: 1)
    static let font = NSFont.systemFont(ofSize: 14)

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = Self.makeScrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }
        textView.delegate = context.coordinator
        textView.string = text
        context.coordinator.lastKnownText = text
        context.coordinator.applyLinkAttributes(to: textView)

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
        Self.fitTextViewHeight(textView, in: scrollView)
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            context.coordinator.lastKnownText = text
            context.coordinator.applyLinkAttributes(to: textView)
            let length = (text as NSString).length
            let location = min(selection.location, length)
            textView.setSelectedRange(NSRange(location: location, length: 0))
        }
    }

    /// Builds the scroll view with a correctly sized text view.
    ///
    /// The text view must start with a real frame, track the scroll
    /// view's width and grow vertically with its content. Creating
    /// it with a zero frame (the Build 1 bug) leaves the glyphs
    /// clipped away and clicks landing outside the text view, so
    /// typed text is stored but invisible and an existing sticky
    /// cannot be clicked into.
    static func makeScrollableTextView() -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.contentView = StickyClipView()
        scrollView.contentView.drawsBackground = false

        let contentSize = NSSize(width: 280, height: 210)
        let textView = NSTextView(
            frame: NSRect(origin: .zero, size: contentSize)
        )
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(
            width: contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true

        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = font
        textView.textColor = textColor
        textView.insertionPointColor = textColor
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        // No autocorrect or inline completion suggestions in a
        // sticky: typed text stays exactly as typed, like the
        // Windows version. Spell-check underlines stay on.
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: textColor,
        ]

        scrollView.documentView = textView
        return scrollView
    }

    /// Keeps the text view at least as tall as the visible area, so
    /// the whole sticky body is clickable, not only the lines that
    /// already contain text.
    private static func fitTextViewHeight(
        _ textView: NSTextView,
        in scrollView: NSScrollView
    ) {
        let clipHeight = scrollView.contentView.bounds.height
        guard clipHeight > 0 else { return }
        textView.minSize = NSSize(width: 0, height: clipHeight)
        if textView.frame.height < clipHeight {
            var frame = textView.frame
            frame.size.height = clipHeight
            textView.frame = frame
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        /// Set while a marked-text composition (dead keys, IME) is
        /// active; link formatting then waits until it ends, because
        /// rewriting attributes mid-composition can break it.
        private var formattingPending = false

        /// The text before the current edit. Diffing old against new
        /// finds the actually changed range, which the cursor
        /// position alone cannot: pasting several paragraphs changes
        /// text far from the cursor, and splitting a link with
        /// Return changes the paragraph before the cursor too.
        var lastKnownText = ""

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }
            text.wrappedValue = textView.string
            if textView.hasMarkedText() {
                formattingPending = true
                return
            }
            formattingPending = false
            let range = Self.editedRange(
                old: lastKnownText,
                new: textView.string
            )
            lastKnownText = textView.string
            applyLinkAttributes(to: textView, in: range)
        }

        /// Called when a composition ends without a further text
        /// change; applies the formatting that was held back.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard formattingPending,
                  let textView = notification.object as? NSTextView,
                  !textView.hasMarkedText() else {
                return
            }
            formattingPending = false
            let range = Self.editedRange(
                old: lastKnownText,
                new: textView.string
            )
            lastKnownText = textView.string
            applyLinkAttributes(to: textView, in: range)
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

        /// The paragraphs touched by an edit, found by diffing the
        /// old and new text (common prefix/suffix). The changed
        /// range is widened by one character on each side before
        /// expanding to whole paragraphs, so splitting a link with
        /// Return re-formats the front half as well instead of
        /// leaving a stale link attribute on it, and pasting text
        /// with several paragraphs formats every pasted paragraph,
        /// not only the one at the cursor.
        static func editedRange(old: String, new: String) -> NSRange {
            let oldText = old as NSString
            let newText = new as NSString
            var prefix = 0
            let maxPrefix = min(oldText.length, newText.length)
            while prefix < maxPrefix,
                  oldText.character(at: prefix)
                    == newText.character(at: prefix) {
                prefix += 1
            }
            var suffix = 0
            let maxSuffix = min(
                oldText.length - prefix,
                newText.length - prefix
            )
            while suffix < maxSuffix,
                  oldText.character(at: oldText.length - 1 - suffix)
                    == newText.character(at: newText.length - 1 - suffix) {
                suffix += 1
            }
            let changed = NSRange(
                location: prefix,
                length: newText.length - prefix - suffix
            )
            let widened = NSRange(
                location: max(0, changed.location - 1),
                length: min(
                    newText.length,
                    changed.location + changed.length + 1
                ) - max(0, changed.location - 1)
            )
            guard newText.length > 0 else {
                return NSRange(location: 0, length: 0)
            }
            return newText.paragraphRange(for: widened)
        }

        /// Applies the base font/colour and link attributes. With no
        /// range given the whole text is formatted; otherwise only
        /// that range (clamped to the text) is touched.
        func applyLinkAttributes(
            to textView: NSTextView,
            in range: NSRange? = nil
        ) {
            guard let storage = textView.textStorage else { return }
            let fullRange = NSRange(location: 0, length: storage.length)
            let target = range.map {
                NSIntersectionRange($0, fullRange)
            } ?? fullRange

            storage.beginEditing()
            if target.length > 0 {
                storage.removeAttribute(.link, range: target)
                storage.removeAttribute(.underlineStyle, range: target)
                storage.addAttribute(
                    .font,
                    value: StickyTextView.font,
                    range: target
                )
                storage.addAttribute(
                    .foregroundColor,
                    value: StickyTextView.textColor,
                    range: target
                )
                let substring = (storage.string as NSString)
                    .substring(with: target)
                for link in LinkDetector.links(in: substring) {
                    let linkRange = NSRange(
                        location: target.location + link.range.location,
                        length: link.range.length
                    )
                    storage.addAttribute(.link, value: link.url, range: linkRange)
                    storage.addAttribute(
                        .underlineStyle,
                        value: NSUnderlineStyle.single.rawValue,
                        range: linkRange
                    )
                    storage.addAttribute(
                        .foregroundColor,
                        value: NSColor.systemBlue,
                        range: linkRange
                    )
                }
            }
            storage.endEditing()
            textView.typingAttributes = [
                .font: StickyTextView.font,
                .foregroundColor: StickyTextView.textColor,
            ]
        }
    }
}

/// Clip view for the sticky editor. A click below the text (where
/// the clip view, not the text view, is hit) still focuses the text
/// view and puts the cursor at the end, so the whole sticky body
/// behaves like one text field.
final class StickyClipView: NSClipView {
    override func mouseDown(with event: NSEvent) {
        if let scrollView = superview as? NSScrollView,
           let textView = scrollView.documentView as? NSTextView {
            window?.makeFirstResponder(textView)
            let length = (textView.string as NSString).length
            textView.setSelectedRange(
                NSRange(location: length, length: 0)
            )
        }
        super.mouseDown(with: event)
    }
}
