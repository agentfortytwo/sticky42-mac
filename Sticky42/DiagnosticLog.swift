import Foundation
import os

/// Internal diagnostics only. Nothing here is user-visible in a
/// release build; in Debug builds messages also go to the console.
enum DiagnosticLog {
    private static let logger = Logger(
        subsystem: "com.agentfortytwo.Sticky42",
        category: "app"
    )

    static func log(_ message: String) {
        logger.log("\(message, privacy: .public)")
        #if DEBUG
        print("[Sticky42] \(message)")
        #endif
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        #if DEBUG
        print("[Sticky42] ERROR: \(message)")
        #endif
    }
}
