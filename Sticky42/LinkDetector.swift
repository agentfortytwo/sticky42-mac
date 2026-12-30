import Foundation

/// Finds links in plain sticky text so they can be made clickable.
/// Deliberately simple: http(s) URLs and www. addresses, the same
/// scope as the Windows app.
enum LinkDetector {
    struct Link: Equatable {
        var range: NSRange
        var url: URL
    }

    private static let pattern =
        #"(?i)\b(?:https?://|www\.)[^\s<>()\[\]{}"']+"#

    private static let regex: NSRegularExpression? =
        try? NSRegularExpression(pattern: pattern)

    /// Trailing characters that belong to the sentence, not the link.
    private static let trailingPunctuation: Set<Character> =
        [".", ",", ";", ":", "!", "?", ")", "]", "}", "'", "\""]

    static func links(in text: String) -> [Link] {
        guard let regex = regex, !text.isEmpty else { return [] }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var result: [Link] = []
        for match in regex.matches(in: text, range: fullRange) {
            var range = match.range
            var candidate = nsText.substring(with: range)
            while let last = candidate.last,
                  trailingPunctuation.contains(last),
                  candidate.count > 1 {
                candidate.removeLast()
                range.length -= 1
            }
            let urlString = candidate.lowercased().hasPrefix("www.")
                ? "https://" + candidate
                : candidate
            guard let url = URL(string: urlString),
                  let host = url.host, host.contains(".") else {
                continue
            }
            result.append(Link(range: range, url: url))
        }
        return result
    }
}
