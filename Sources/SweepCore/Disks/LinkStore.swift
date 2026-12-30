import Foundation
import SQLite3

/// 软链接的数据库：哪个位置搬去了哪块盘的哪里，以及每次搬动、搬回的经过。
/// 原件删掉之后，只有靠它才知道东西在哪，所以每次写入都要等硬盘确认；读不出来时一律报错，不当成空的。
enum LinkStore {
    static var file: String { Paths.support + "/links.sqlite" }
    /// 以前的记录，第一次打开时导进来
    static var oldFile: String { Paths.support + "/moved.json" }

    private static let problem = SQL.problem

    struct Event: Equatable, Sendable { let date: Date; let home: String; let action: String; let bytes: Int64 }

    static func read() throws -> [MovedItem] {
        guard FileManager.default.fileExists(atPath: file) || FileManager.default.fileExists(atPath: oldFile) else { return [] }
        return try open { try items($0) }
    }

    /// 读、改、写在同一个事务里，应用和命令行同时改也不会互相盖掉
    static func update(_ change: (inout [MovedItem]) -> Void) throws {
        try open { db in
            try SQL.transaction(db) {
                let old = try items(db)
                var new = old
                change(&new)
                try write(db, from: old, to: new)
            }
        }
    }

    static func events(_ count: Int = 100) -> [Event] {
        (try? open { db in
            var out: [Event] = []
            try SQL.query(db, "SELECT ts, home, action, bytes FROM events ORDER BY id DESC LIMIT \(count)") { s in
                out.append(Event(date: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(s, 0)), home: SQL.text(s, 1), action: SQL.text(s, 2), bytes: sqlite3_column_int64(s, 3)))
            }
            return out
        }) ?? []
    }

    // MARK: 数据库

    private static func open<T>(_ work: (OpaquePointer) throws -> T) throws -> T {
        try? FileManager.default.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(file, &db) == SQLITE_OK, let db else { throw problem }
        chmod(file, 0o600)
        sqlite3_busy_timeout(db, 5000)
        // 普通的 fsync 在 macOS 上只到硬盘缓存，fullfsync 才等它真正写下去
        try SQL.run(db, "PRAGMA journal_mode=DELETE"); try SQL.run(db, "PRAGMA synchronous=FULL"); try SQL.run(db, "PRAGMA fullfsync=1")
        if try version(db) == 0 { try create(db) }
        return try work(db)
    }

    private static func version(_ db: OpaquePointer) throws -> Int32 {
        var v: Int32 = 0
        try SQL.query(db, "PRAGMA user_version") { v = sqlite3_column_int($0, 0) }
        return v
    }

    private static func create(_ db: OpaquePointer) throws {
        try SQL.transaction(db) {
            guard try version(db) == 0 else { return }   // 等锁的时候别的进程已经建好了
            try SQL.run(db, """
            CREATE TABLE links(home TEXT PRIMARY KEY, volume TEXT NOT NULL, volume_name TEXT NOT NULL, inside TEXT NOT NULL, bytes INTEGER NOT NULL, moved REAL NOT NULL)
            """)
            try SQL.run(db, "CREATE TABLE events(id INTEGER PRIMARY KEY, ts REAL NOT NULL, home TEXT NOT NULL, action TEXT NOT NULL, bytes INTEGER NOT NULL)")
            if let data = FileManager.default.contents(atPath: oldFile) {
                try write(db, from: [], to: JSONDecoder().decode([MovedItem].self, from: data), action: "导入")
            }
            try SQL.run(db, "PRAGMA user_version=1")
        }
        rename(oldFile, oldFile + ".old")
    }

    private static func items(_ db: OpaquePointer) throws -> [MovedItem] {
        var out: [MovedItem] = []
        try SQL.query(db, "SELECT home, volume, volume_name, inside, bytes, moved FROM links ORDER BY home") { s in
            out.append(MovedItem(home: SQL.text(s, 0), volume: SQL.text(s, 1), volumeName: SQL.text(s, 2), inside: SQL.text(s, 3), bytes: sqlite3_column_int64(s, 4),
                                 date: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(s, 5))))
        }
        return out
    }

    private static func write(_ db: OpaquePointer, from old: [MovedItem], to new: [MovedItem], action: String = "搬走") throws {
        let before = Dictionary(old.map { ($0.home, $0) }, uniquingKeysWith: { $1 }), after = Dictionary(new.map { ($0.home, $0) }, uniquingKeysWith: { $1 })
        for (home, item) in before where after[home] == nil {
            try SQL.run(db, "DELETE FROM links WHERE home=?", [.text(home)])
            try log(db, item, "去掉")
        }
        for (home, item) in after where before[home] != item {
            try SQL.run(db, "INSERT OR REPLACE INTO links VALUES(?,?,?,?,?,?)",
                    [.text(home), .text(item.volume), .text(item.volumeName), .text(item.inside), .int(item.bytes), .real(item.date.timeIntervalSinceReferenceDate)])
            try log(db, item, action)
        }
    }

    private static func log(_ db: OpaquePointer, _ item: MovedItem, _ action: String) throws {
        try SQL.run(db, "INSERT INTO events(ts, home, action, bytes) VALUES(?,?,?,?)",
                [.real(Date().timeIntervalSinceReferenceDate), .text(item.home), .text(action), .int(item.bytes)])
    }
}
