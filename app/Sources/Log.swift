#if DEBUG
import os
#endif

/// Unified-logging facade for the audio path.
///
/// Debug builds publish lifecycle and level events under
/// `subsystem == "com.coelho22.boss-audio"`. Release builds compile every call
/// to nothing, so the shipping app carries no logging overhead.
enum Log {
    static let subsystem = "com.coelho22.boss-audio"

    #if DEBUG
    private static let logger = Logger(subsystem: subsystem, category: "audio")

    static func debug(_ message: @escaping @autoclosure () -> String) {
        logger.debug("\(message(), privacy: .public)")
    }

    static func info(_ message: @escaping @autoclosure () -> String) {
        logger.info("\(message(), privacy: .public)")
    }

    static func notice(_ message: @escaping @autoclosure () -> String) {
        logger.notice("\(message(), privacy: .public)")
    }

    static func error(_ message: @escaping @autoclosure () -> String) {
        logger.error("\(message(), privacy: .public)")
    }
    #else
    static func debug(_ message: @escaping @autoclosure () -> String) {}
    static func info(_ message: @escaping @autoclosure () -> String) {}
    static func notice(_ message: @escaping @autoclosure () -> String) {}
    static func error(_ message: @escaping @autoclosure () -> String) {}
    #endif
}
