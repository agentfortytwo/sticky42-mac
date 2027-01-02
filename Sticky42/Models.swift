import Foundation

/// The seven muted sticky colors, matching the Windows app.
enum StickyColor: String, Codable, CaseIterable, Identifiable {
    case yellow
    case green
    case blue
    case pink
    case purple
    case peach
    case gray

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .blue: return "Blue"
        case .pink: return "Pink"
        case .purple: return "Purple"
        case .peach: return "Peach"
        case .gray: return "Gray"
        }
    }

    /// Body color as sRGB components (0...1).
    var bodyRGB: (red: Double, green: Double, blue: Double) {
        switch self {
        case .yellow: return (0.99, 0.95, 0.72)
        case .green: return (0.82, 0.93, 0.76)
        case .blue: return (0.78, 0.88, 0.97)
        case .pink: return (0.98, 0.84, 0.88)
        case .purple: return (0.88, 0.82, 0.96)
        case .peach: return (0.99, 0.87, 0.72)
        case .gray: return (0.90, 0.90, 0.90)
        }
    }

    /// Header color: a darker shade of the body color.
    var headerRGB: (red: Double, green: Double, blue: Double) {
        let body = bodyRGB
        let factor = 0.82
        return (body.red * factor, body.green * factor, body.blue * factor)
    }
}

struct StickyFrame: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let defaultSize = (width: 280.0, height: 240.0)
}

/// The choices in a sticky's self-delete timer menu. A timer is
/// a cleanup aid: when it runs out the sticky is deleted for
/// good, not hidden.
enum SelfDeleteTimerOption: String, CaseIterable, Identifiable {
    case tenMinutes
    case thirtyMinutes
    case oneHour
    case oneDay
    case oneWeek

    var id: String { rawValue }

    var duration: TimeInterval {
        switch self {
        case .tenMinutes: return 10 * 60
        case .thirtyMinutes: return 30 * 60
        case .oneHour: return 60 * 60
        case .oneDay: return 24 * 60 * 60
        case .oneWeek: return 7 * 24 * 60 * 60
        }
    }

    var displayName: String {
        switch self {
        case .tenMinutes: return "10 minutes"
        case .thirtyMinutes: return "30 minutes"
        case .oneHour: return "1 hour"
        case .oneDay: return "1 day"
        case .oneWeek: return "1 week"
        }
    }
}

struct Sticky: Codable, Identifiable, Equatable {
    var id: UUID
    var text: String
    var color: StickyColor
    var isPinned: Bool
    var isVisible: Bool
    var frame: StickyFrame?
    var createdAt: Date
    var modifiedAt: Date
    /// When the self-delete timer runs out and this sticky is
    /// deleted permanently; nil means no timer. Optional, so
    /// store files from before timers existed (format version 1)
    /// still decode.
    var expiresAt: Date?

    init(
        id: UUID = UUID(),
        text: String = "",
        color: StickyColor = .yellow,
        isPinned: Bool = false,
        isVisible: Bool = true,
        frame: StickyFrame? = nil,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.text = text
        self.color = color
        self.isPinned = isPinned
        self.isVisible = isVisible
        self.frame = frame
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.expiresAt = expiresAt
    }

    /// Edit grace for the self-delete timer: a sticky edited
    /// shortly before (or even just after) its expiry is not
    /// deleted under the user's cursor, but two minutes after
    /// the last edit.
    static let editGraceInterval: TimeInterval = 2 * 60

    /// When the timer effectively deletes this sticky: the set
    /// expiry, postponed to two minutes after the last edit
    /// when that edit was close to the expiry. Editing long
    /// before the expiry changes nothing, because the grace
    /// moment then lies before the expiry itself. Nil without
    /// a timer.
    var effectiveExpiresAt: Date? {
        guard let expiresAt = expiresAt else { return nil }
        return max(
            expiresAt,
            modifiedAt.addingTimeInterval(Self.editGraceInterval)
        )
    }

    /// True when a self-delete timer is set and has run out,
    /// including the edit grace above.
    func isExpired(at now: Date) -> Bool {
        guard let effectiveExpiresAt = effectiveExpiresAt else {
            return false
        }
        return effectiveExpiresAt <= now
    }

    /// Compact remaining time for the header and the overview,
    /// such as "24 min", "2 h" or "3 d"; nil without a timer.
    /// Rounded up, so a fresh 10-minute timer reads "10 min"
    /// and the last minute still reads "1 min".
    func remainingTimeText(at now: Date) -> String? {
        // Based on the effective expiry, so the label stays
        // honest while the edit grace postpones deletion.
        guard let effectiveExpiresAt = effectiveExpiresAt else {
            return nil
        }
        return Self.remainingTimeText(
            seconds: effectiveExpiresAt.timeIntervalSince(now)
        )
    }

    static func remainingTimeText(seconds: TimeInterval) -> String {
        if seconds < 60 * 60 {
            return "\(max(1, Int(ceil(seconds / 60)))) min"
        }
        if seconds < 24 * 60 * 60 {
            return "\(Int(ceil(seconds / (60 * 60)))) h"
        }
        return "\(Int(ceil(seconds / (24 * 60 * 60)))) d"
    }

    /// First non-empty line, used as the title in the overview.
    var title: String {
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(80))
            }
        }
        return "Empty sticky"
    }
}

/// A global shortcut: a virtual key code plus Carbon modifier flags.
/// Stored as plain numbers so the model layer needs no Carbon import.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier mask (controlKey, optionKey, shiftKey, cmdKey).
    var modifiers: UInt32

    // Carbon modifier values (from Carbon.HIToolbox.Events).
    static let controlModifier: UInt32 = 0x1000
    static let optionModifier: UInt32 = 0x0800
    static let shiftModifier: UInt32 = 0x0200
    static let commandModifier: UInt32 = 0x0100

    // Virtual key codes for the defaults (ANSI layout).
    static let keyCodeN: UInt32 = 45
    static let keyCodeV: UInt32 = 9

    static let defaultNewSticky = Shortcut(
        keyCode: keyCodeN,
        modifiers: controlModifier | optionModifier
    )
    static let defaultFromClipboard = Shortcut(
        keyCode: keyCodeV,
        modifiers: controlModifier | optionModifier
    )

    var hasRequiredModifier: Bool {
        modifiers & (Self.controlModifier | Self.optionModifier | Self.commandModifier) != 0
    }

    /// Display form with the character from a layout lookup, so
    /// labels follow the current keyboard layout instead of the
    /// ANSI table (German Y/Z are not swapped).
    func displayString(
        characterForKeyCode: (UInt32) -> String?
    ) -> String {
        displayString(character: characterForKeyCode(keyCode))
    }

    /// Human-readable form such as "⌃⌥N" for the character the key
    /// produces in the current keyboard layout; without a known
    /// character the ANSI key name is the fallback.
    func displayString(character: String?) -> String {
        var result = ""
        if modifiers & Self.controlModifier != 0 { result += "⌃" }
        if modifiers & Self.optionModifier != 0 { result += "⌥" }
        if modifiers & Self.shiftModifier != 0 { result += "⇧" }
        if modifiers & Self.commandModifier != 0 { result += "⌘" }
        if let character = character, character.count == 1 {
            result += character.uppercased()
        } else {
            result += Self.keyName(for: keyCode)
        }
        return result
    }

    static func keyName(for keyCode: UInt32) -> String {
        if let name = keyNames[keyCode] {
            return name
        }
        return "Key \(keyCode)"
    }

    /// ANSI virtual key codes for the keys a shortcut realistically uses.
    private static let keyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L",
        38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "N", 46: "M", 47: ".", 49: "Space", 50: "`",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
}

enum ShortcutValidation {
    enum Result: Equatable {
        case ok
        case missingModifier
        case conflictsWithOther
        case conflictsWithMenu
    }

    /// Combinations the main menu already uses (Command-C/V/X/Z/A,
    /// Command-Shift-Z for Redo, Command-Q, Command-W). Registering
    /// one of them as a global shortcut would capture it system-wide
    /// and break Copy/Paste/Undo/Quit/Close everywhere, so they are
    /// rejected as global shortcuts. Adding Control or Option makes
    /// a combination fine again.
    ///
    /// The check runs on the character the key produces in the
    /// current keyboard layout, not on fixed ANSI key codes: on a
    /// German QWERTZ layout Command-Z is physical key code 16 and
    /// Command-Y is key code 6, so an ANSI table would let the real
    /// Undo shortcut through and reject Command-Y instead. When no
    /// character is known, the ANSI key name is the fallback.
    static func isReservedMenuShortcut(
        _ shortcut: Shortcut,
        character: String? = nil
    ) -> Bool {
        let key: String
        if let character = character, character.count == 1 {
            key = character.lowercased()
        } else {
            let name = Shortcut.keyName(for: shortcut.keyCode)
            guard name.count == 1 else { return false }
            key = name.lowercased()
        }
        if shortcut.modifiers == Shortcut.commandModifier {
            return ["c", "v", "x", "z", "a", "q", "w"].contains(key)
        }
        // Redo is Command-Shift-Z.
        return key == "z"
            && shortcut.modifiers
                == Shortcut.commandModifier | Shortcut.shiftModifier
    }

    /// Validates a candidate shortcut against the other configured
    /// one. `character` is the character the candidate key produces
    /// in the current layout, when known (recorder event or layout
    /// lookup); it drives the menu-shortcut check above.
    static func validate(
        candidate: Shortcut,
        other: Shortcut,
        character: String? = nil
    ) -> Result {
        if !candidate.hasRequiredModifier {
            return .missingModifier
        }
        if isReservedMenuShortcut(candidate, character: character) {
            return .conflictsWithMenu
        }
        if candidate == other {
            return .conflictsWithOther
        }
        return .ok
    }

    /// The configured shortcuts that are reserved menu combinations
    /// in the current layout. Stored shortcuts are checked with this
    /// before registering, so a combination saved before the check
    /// existed (or under another layout) is never registered.
    static func reservedMenuShortcuts(
        in settings: AppSettings,
        characterForKeyCode: (UInt32) -> String?
    ) -> [Shortcut] {
        [settings.newStickyShortcut, settings.fromClipboardShortcut]
            .filter {
                isReservedMenuShortcut(
                    $0,
                    character: characterForKeyCode($0.keyCode)
                )
            }
    }
}

struct AppSettings: Codable, Equatable {
    var newStickyShortcut: Shortcut
    var fromClipboardShortcut: Shortcut
    var launchAtLogin: Bool

    static let `default` = AppSettings(
        newStickyShortcut: .defaultNewSticky,
        fromClipboardShortcut: .defaultFromClipboard,
        launchAtLogin: true
    )
}

/// Everything Sticky42 persists, in one JSON file.
struct StoreData: Codable, Equatable {
    var version: Int
    var stickies: [Sticky]
    var settings: AppSettings
    var hasLaunchedBefore: Bool

    /// Version 2 adds the optional `expiresAt` self-delete timer
    /// to each sticky. The field itself would decode in older
    /// builds too, but they would ignore it and keep (and re-save)
    /// stickies whose timer ran out — so the version bump makes
    /// an older Sticky42 block saving and leave the file
    /// untouched instead of silently dropping timers.
    static let currentVersion = 2

    static let empty = StoreData(
        version: currentVersion,
        stickies: [],
        settings: .default,
        hasLaunchedBefore: false
    )
}
