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

struct Sticky: Codable, Identifiable, Equatable {
    var id: UUID
    var text: String
    var color: StickyColor
    var isPinned: Bool
    var isVisible: Bool
    var frame: StickyFrame?
    var createdAt: Date
    var modifiedAt: Date

    init(
        id: UUID = UUID(),
        text: String = "",
        color: StickyColor = .yellow,
        isPinned: Bool = false,
        isVisible: Bool = true,
        frame: StickyFrame? = nil,
        createdAt: Date = Date(),
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.color = color
        self.isPinned = isPinned
        self.isVisible = isVisible
        self.frame = frame
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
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

    /// Human-readable form such as "⌃⌥N".
    var displayString: String {
        var result = ""
        if modifiers & Self.controlModifier != 0 { result += "⌃" }
        if modifiers & Self.optionModifier != 0 { result += "⌥" }
        if modifiers & Self.shiftModifier != 0 { result += "⇧" }
        if modifiers & Self.commandModifier != 0 { result += "⌘" }
        result += Self.keyName(for: keyCode)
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
    static func isReservedMenuShortcut(_ shortcut: Shortcut) -> Bool {
        // ANSI virtual key codes: A, C, Q, V, W, X, Z.
        let menuKeyCodes: Set<UInt32> = [0, 8, 12, 9, 13, 7, 6]
        guard menuKeyCodes.contains(shortcut.keyCode) else {
            return false
        }
        if shortcut.modifiers == Shortcut.commandModifier {
            return true
        }
        // Redo is Command-Shift-Z.
        return shortcut.keyCode == 6
            && shortcut.modifiers
                == Shortcut.commandModifier | Shortcut.shiftModifier
    }

    /// Validates a candidate shortcut against the other configured one.
    static func validate(candidate: Shortcut, other: Shortcut) -> Result {
        if !candidate.hasRequiredModifier {
            return .missingModifier
        }
        if isReservedMenuShortcut(candidate) {
            return .conflictsWithMenu
        }
        if candidate == other {
            return .conflictsWithOther
        }
        return .ok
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

    static let currentVersion = 1

    static let empty = StoreData(
        version: currentVersion,
        stickies: [],
        settings: .default,
        hasLaunchedBefore: false
    )
}
