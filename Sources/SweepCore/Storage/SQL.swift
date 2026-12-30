import Foundation
import SQLite3

/// 用 SQLite 的几步常用操作。出错一律抛出，不悄悄当成空的。
enum SQL {
    static let problem = MoveError("不能读写链接记录")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    enum Value { case text(String), int(Int64), real(Double) }

    static func transaction(_ db: OpaquePointer, _ work: () throws -> Void) throws {
        try run(db, "BEGIN IMMEDIATE")
        do { try work(); try run(db, "COMMIT") } catch { sqlite3_exec(db, "ROLLBACK", nil, nil, nil); throw error }
    }

    static func run(_ db: OpaquePointer, _ sql: String, _ values: [Value] = []) throws { try query(db, sql, values) { _ in } }

    static func query(_ db: OpaquePointer, _ sql: String, _ values: [Value] = [], _ row: (OpaquePointer) throws -> Void) throws {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw problem }
        defer { sqlite3_finalize(s) }
        for (i, v) in values.enumerated() {
            switch v {
            case .text(let t): sqlite3_bind_text(s, Int32(i + 1), t, -1, transient)
            case .int(let n): sqlite3_bind_int64(s, Int32(i + 1), n)
            case .real(let d): sqlite3_bind_double(s, Int32(i + 1), d)
            }
        }
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: try row(s)
            case SQLITE_DONE: return
            default: throw problem
            }
        }
    }

    static func text(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
}
