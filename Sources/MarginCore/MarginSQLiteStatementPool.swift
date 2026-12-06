import SQLite3

/// One connection's prepared statements with O(1) LRU eviction.
/// The owning database serializes every operation with its recursive lock;
/// this type never lets an active lease enter the idle cache, including when
/// the same SQL is prepared recursively.
final class MarginSQLiteStatementPool {
    private struct Lease {
        let cacheKey: String?
    }

    private final class LRUNode {
        let sql: String
        let statement: OpaquePointer
        var prev: LRUNode?
        var next: LRUNode?

        init(sql: String, statement: OpaquePointer) {
            self.sql = sql
            self.statement = statement
        }
    }

    // Bound retained SQL as well as entry count. Large dynamic queries still run,
    // but their SQL text is not kept alive after the caller returns its statement.
    private static let maximumCacheableSQLBytes = 16_384
    private let capacity: Int
    private var connection: OpaquePointer?
    private var idleBySQL: [String: LRUNode] = [:]
    private var lruHead: LRUNode? // oldest
    private var lruTail: LRUNode? // newest
    private var leased: [OpaquePointer: Lease] = [:]

    init(capacity: Int = 192) {
        self.capacity = max(0, capacity)
        if self.capacity > 0 {
            idleBySQL.reserveCapacity(self.capacity)
        }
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

        if let node = idleBySQL.removeValue(forKey: sql) {
            unlink(node)
            leased[node.statement] = Lease(cacheKey: sql)
            statement = node.statement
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
        guard let statement, let lease = leased.removeValue(forKey: statement) else { return }
        let resetResult = sqlite3_reset(statement)
        let bindingsResult = sqlite3_clear_bindings(statement)
        guard resetResult == SQLITE_OK, bindingsResult == SQLITE_OK,
              let sql = lease.cacheKey, idleBySQL[sql] == nil else {
            sqlite3_finalize(statement)
            return
        }

        if idleBySQL.count >= capacity, let oldest = lruHead {
            unlink(oldest)
            idleBySQL.removeValue(forKey: oldest.sql)
            sqlite3_finalize(oldest.statement)
        }
        guard idleBySQL.count < capacity else {
            sqlite3_finalize(statement)
            return
        }
        let node = LRUNode(sql: sql, statement: statement)
        appendTail(node)
        idleBySQL[sql] = node
    }

    /// Teardown only: the owner calls this before sqlite3_close_v2, after all
    /// users have finished. Also reclaim any lease stranded by an early return.
    func finalizeAll() {
        var cursor = lruHead
        while let node = cursor {
            cursor = node.next
            node.prev = nil
            node.next = nil
            sqlite3_finalize(node.statement)
        }
        lruHead = nil
        lruTail = nil
        idleBySQL.removeAll(keepingCapacity: false)
        for statement in leased.keys { sqlite3_finalize(statement) }
        leased.removeAll(keepingCapacity: false)
        connection = nil
    }

    private func unlink(_ node: LRUNode) {
        let p = node.prev
        let n = node.next
        if let p { p.next = n } else { lruHead = n }
        if let n { n.prev = p } else { lruTail = p }
        node.prev = nil
        node.next = nil
    }

    private func appendTail(_ node: LRUNode) {
        node.prev = lruTail
        node.next = nil
        if let tail = lruTail {
            tail.next = node
        } else {
            lruHead = node
        }
        lruTail = node
    }
}
