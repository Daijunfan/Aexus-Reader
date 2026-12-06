import Foundation

/// Thread-safe shared compiled regex cache so parsers and exporters never
/// recompile ICU regular expressions inside per-chapter or per-card hot loops.
public enum MarginRegexCache {
    private struct Key: Hashable {
        let pattern: String
        let options: UInt
    }

    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [Key: NSRegularExpression] = [:]

        func regex(pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
            let key = Key(pattern: pattern, options: options.rawValue)
            lock.lock()
            if let existing = cache[key] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            lock.lock()
            if cache.count >= 256 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = compiled
            lock.unlock()
            return compiled
        }
    }

    private static let storage = Storage()

    public static func compiled(
        _ pattern: String,
        options: NSRegularExpression.Options = []
    ) -> NSRegularExpression? {
        storage.regex(pattern: pattern, options: options)
    }
}

/// Thread-local reusable Foundation coders and formatters to avoid repeated
/// object graph allocation in hot CLI, database, and export loops.
public enum MarginSharedFormatters {
    private static let iso8601Key = "com.aexus.marginreader.iso8601Formatter"

    public static func iso8601String(from date: Date) -> String {
        let dict = Thread.current.threadDictionary
        let formatter: ISO8601DateFormatter
        if let existing = dict[iso8601Key] as? ISO8601DateFormatter {
            formatter = existing
        } else {
            let created = ISO8601DateFormatter()
            dict[iso8601Key] = created
            formatter = created
        }
        return formatter.string(from: date)
    }

    public static func date(fromISO8601 string: String) -> Date? {
        let dict = Thread.current.threadDictionary
        let formatter: ISO8601DateFormatter
        if let existing = dict[iso8601Key] as? ISO8601DateFormatter {
            formatter = existing
        } else {
            let created = ISO8601DateFormatter()
            dict[iso8601Key] = created
            formatter = created
        }
        return formatter.date(from: string)
    }
}
