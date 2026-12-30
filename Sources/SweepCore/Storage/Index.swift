import Foundation
import SQLite3

/// 本机索引：每次扫描存一份快照（整体 + 各项 + 微信分类），用于趋势/增量比较。
/// 数据库在 ~/Library/Application Support/Sweep/index.sqlite。
public enum SweepIndex {
    public static var dbPath: String { Paths.support + "/index.sqlite" }

    private static func open(home: String = Paths.home) -> OpaquePointer? {
        let fm = FileManager.default, folder = Paths.support(in: home)
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(folder + "/index.sqlite", &db) == SQLITE_OK else { sqlite3_close(db); return nil }
        sqlite3_busy_timeout(db, 3000)   // 撞上别的读写就等，不然这次写入会被丢掉
        let ddl = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS snapshots(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts INTEGER NOT NULL,
            free_bytes INTEGER,
            total_bytes INTEGER
        );
        CREATE TABLE IF NOT EXISTS item_sizes(
            snapshot_id INTEGER NOT NULL,
            item TEXT NOT NULL,
            bytes INTEGER NOT NULL,
            tier TEXT
        );
        CREATE TABLE IF NOT EXISTS wechat_kinds(
            snapshot_id INTEGER NOT NULL,
            kind TEXT NOT NULL,
            bytes INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_item ON item_sizes(item);
        """
        sqlite3_exec(db, ddl, nil, nil, nil)
        return db
    }

    private static func exec(_ db: OpaquePointer?, _ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    /// 写入一份快照。默认 30 分钟内已有快照则跳过（增量）。
    @discardableResult
    public static func record(items: [ScanItem], wechat: WeChatPlan?, free: Int64, total: Int64,
                              minInterval: TimeInterval = 1800, home: String = Paths.home) -> Int64 {
        guard let db = open(home: home) else { return 0 }
        defer { sqlite3_close(db) }

        if minInterval > 0, let last = lastSnapshotTS(db) {
            if Date().timeIntervalSince1970 - Double(last) < minInterval { return last }
        }

        let now = Int64(Date().timeIntervalSince1970)
        exec(db, "BEGIN IMMEDIATE;")
        exec(db, "INSERT INTO snapshots(ts,free_bytes,total_bytes) VALUES(\(now),\(free),\(total));")
        let sid = sqlite3_last_insert_rowid(db)
        insert(db, "INSERT INTO item_sizes(snapshot_id,item,bytes,tier) VALUES(?,?,?,?)", sid,
               ScanGroup.build(items).map { ($0.title, $0.bytes, $0.tier.rawValue) })
        if let w = wechat, w.installed {
            insert(db, "INSERT INTO wechat_kinds(snapshot_id,kind,bytes) VALUES(?,?,?)", sid,
                   w.kinds.map { ($0.name, $0.bytes, nil) })
        }
        exec(db, "COMMIT;")
        return sid
    }

    /// 一条预编译语句反复绑定
    private static func insert(_ db: OpaquePointer?, _ sql: String, _ sid: Int64,
                               _ rows: [(name: String, bytes: Int64, tier: String?)]) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            sqlite3_bind_int64(stmt, 1, sid)
            sqlite3_bind_text(stmt, 2, row.name, -1, transient)
            sqlite3_bind_int64(stmt, 3, row.bytes)
            if let tier = row.tier { sqlite3_bind_text(stmt, 4, tier, -1, transient) }
            sqlite3_step(stmt)
            sqlite3_reset(stmt)
        }
    }

    private static func lastSnapshotTS(_ db: OpaquePointer?) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT ts FROM snapshots ORDER BY id DESC LIMIT 1", -1, &stmt, nil) == SQLITE_OK
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW { return sqlite3_column_int64(stmt, 0) }
        return nil
    }

    public struct Snapshot: Sendable {
        public let id: Int64
        public let ts: Int64
        public let free: Int64
        public let total: Int64
    }

    public static func recentSnapshots(_ limit: Int = 20) -> [Snapshot] {
        guard let db = open() else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id,ts,free_bytes,total_bytes FROM snapshots ORDER BY id DESC LIMIT \(limit)", -1, &stmt, nil) == SQLITE_OK
        else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [Snapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(Snapshot(id: sqlite3_column_int64(stmt, 0),
                                ts: sqlite3_column_int64(stmt, 1),
                                free: sqlite3_column_int64(stmt, 2),
                                total: sqlite3_column_int64(stmt, 3)))
        }
        return out
    }

    /// 最近两次快照之间各项的变化（字节）。
    public static func delta() -> [(item: String, prev: Int64, now: Int64)] {
        let snaps = recentSnapshots(2)
        guard snaps.count == 2 else { return [] }
        let cur = snaps[0].id, prev = snaps[1].id
        guard let db = open() else { return [] }
        defer { sqlite3_close(db) }

        func map(_ sid: Int64) -> [String: Int64] {
            var stmt: OpaquePointer?
            var m: [String: Int64] = [:]
            guard sqlite3_prepare_v2(db, "SELECT item,bytes FROM item_sizes WHERE snapshot_id=\(sid)", -1, &stmt, nil) == SQLITE_OK
            else { return m }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let name = String(cString: sqlite3_column_text(stmt, 0))
                m[name] = sqlite3_column_int64(stmt, 1)
            }
            return m
        }
        let a = map(prev), b = map(cur)
        return Set(a.keys).union(b.keys).map { ($0, a[$0] ?? 0, b[$0] ?? 0) }
            .sorted { abs($1.2 - $1.1) > abs($0.2 - $0.1) }
    }

    /// 微信最近两次快照中各分类的变化。
    public static func wechatDelta() -> [(kind: String, prev: Int64, now: Int64)] {
        let snaps = recentSnapshots(2)
        guard snaps.count == 2 else { return [] }
        guard let db = open() else { return [] }
        defer { sqlite3_close(db) }
        func map(_ sid: Int64) -> [String: Int64] {
            var stmt: OpaquePointer?
            var m: [String: Int64] = [:]
            guard sqlite3_prepare_v2(db, "SELECT kind,bytes FROM wechat_kinds WHERE snapshot_id=\(sid)", -1, &stmt, nil) == SQLITE_OK
            else { return m }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let name = String(cString: sqlite3_column_text(stmt, 0))
                m[name] = sqlite3_column_int64(stmt, 1)
            }
            return m
        }
        let a = map(snaps[1].id), b = map(snaps[0].id)
        return Set(a.keys).union(b.keys).map { ($0, a[$0] ?? 0, b[$0] ?? 0) }
            .sorted { abs($1.2 - $1.1) > abs($0.2 - $0.1) }
    }
}
