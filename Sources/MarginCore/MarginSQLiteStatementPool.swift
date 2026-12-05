import SQLite3

/// One connection's prepared statements. The owning database serializes every
/// operation with its recursive lock; this type never lets an active lease enter
/// the idle cache, including when the same SQL is prepared recursively.
final class MarginSQLiteStatementPool {
    private struct Lease {
        let cacheKey: String?
    }

    // Bound retained SQL as well as entry count. Large dynamic queries still run,
    // but their SQL text is not kept alive after the caller returns its statement.
    private static let maximumCacheableSQLBytes = 16_384
    private let capacity: Int
    private var connection: OpaquePointer?
    private var idle: [String: OpaquePointer] = [:]
    private var idleOrder: [String] = []
    private var leased: [OpaquePointer: Lease] = [:]

    init(capacity: Int = 64) {
        self.capacity = max(0, capacity)
    }

    deinit {
        finalizeAll()
    }

    func prepare(database: OpaquePointer?, sql: String, statement: inout OpaquePointer?) -> Int32 {
        statement = nil
        guard let database else { return SQLITE_MISUSE }
        if let connection {
            guard connection == database else { return SQLITE_MISUSE }
        } else {
            connection = database
        }

        if let cached = idle.removeValue(forKey: sql) {
            if let index = idleOrder.firstIndex(of: sql) {
                idleOrder.remove(at: index)
            }
            leased[cached] = Lease(cacheKey: sql)
            statement = cached
            return SQLITE_OK
        }

        let result = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard result == SQLITE_OK else {
            if let statement { sqlite3_finalize(statement) }
            statement = nil
            return result
        }
        if let statement {
            let canCache = capacity > 0 && sql.utf8.count <= Self.maximumCacheableSQLBytes
            leased[statement] = Lease(cacheKey: canCache ? sql : nil)
        }
        return result
    }

    func release(_ statement: OpaquePointer?) {
        // Ignore pointers that are not currently leased by this pool.
        guard let statement, let lease = leased.removeValue(forKey: statement) else { return }
        let resetResult = sqlite3_reset(statement)
        let bindingsResult = sqlite3_clear_bindings(statement)
        guard resetResult == SQLITE_OK, bindingsResult == SQLITE_OK,
              let sql = lease.cacheKey, idle[sql] == nil else {
            sqlite3_finalize(statement)
            return
        }

        if idle.count >= capacity, !idleOrder.isEmpty {
            let oldestSQL = idleOrder.removeFirst()
            if let oldest = idle.removeValue(forKey: oldestSQL) {
                sqlite3_finalize(oldest)
            }
        }
        guard idle.count < capacity else {
            sqlite3_finalize(statement)
            return
        }
        idle[sql] = statement
        idleOrder.append(sql)
    }

    /// Teardown only: the owner calls this before sqlite3_close_v2, after all
    /// users have finished. Also reclaim any lease stranded by an early return.
    func finalizeAll() {
        for statement in idle.values { sqlite3_finalize(statement) }
        for statement in leased.keys { sqlite3_finalize(statement) }
        idle.removeAll()
        idleOrder.removeAll()
        leased.removeAll()
        connection = nil
    }
}
