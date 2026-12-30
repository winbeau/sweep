import Foundation
import SQLite3

/// 一个文件夹量出来的结果。量一次要把里面的文件全看一遍，所以存进数据库，没变过就不重新量。
struct FolderRecord: Codable, Equatable {
    var bytes: Int64?
    var inode: UInt64 = 0
    var newest: Int64 = 0
    var files = 0
    var documents = 0
    var isPrivate = false
    var samples: [String] = []
    /// 下面几样用到时才查
    var updater: Bool?
    var builds: Bool?
    var compiled: Bool?
    var scripts: Bool?

    var facts: FolderFacts { FolderFacts(newest: newest, files: files, documents: documents, isPrivate: isPrivate, samples: samples) }
}

/// 找「能搬的文件夹」用的索引，存在 folders.sqlite。丢了也没关系，重新量就有。
final class FolderIndex: @unchecked Sendable {
    enum Mode: Sendable {
        /// 问系统哪些动过，只重新量那些
        case changed
        /// 全部重新量。一直开着的大文件变大时系统不一定记，所以每天来一次
        case full
    }

    /// 应用和命令行的磁盘权限不同，量到的数字不能混用
    static var file: String { Paths.support + (ProcessInfo.processInfo.processName == "SweepApp" ? "/folders.sqlite" : "/folders-cli.sqlite") }

    let mode: Mode
    private let lock = NSLock()
    private var records: [String: FolderRecord] = [:]
    private var used = Set<String>()
    private let event: UInt64, volume: String
    /// 这次重新量了几个，测试用
    private(set) var measured = 0

    init(_ mode: Mode) {
        self.mode = mode
        event = ChangeLog.currentEventID()   // 先记下编号再读，量的时候又变的下次还会重新量
        volume = ChangeLog.volumeID(of: Paths.home) ?? ""
        guard mode != .full, let saved = Self.read(), saved.volume == volume, !volume.isEmpty else { return }
        records = saved.records
        guard mode == .changed else { return }
        let paths = Array(records.keys)
        guard let changes = ChangeLog.changes(paths, since: saved.event, timeout: 5) else { records = [:]; return }
        for i in changes.inside { records[paths[i]] = nil }
        // 家目录这一层时刻都有东西在变。还是原来那个文件夹就不用重新量；单个文件的变动只记在上一层，要重新量
        for i in changes.beside {
            var st = stat()
            let same = lstat(paths[i], &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_ino == records[paths[i]]?.inode
            if !same { records[paths[i]] = nil }
        }
    }

    /// 没有存着的一起量，比一个个量快得多。返回能用的那些
    func measure(_ paths: [String]) -> [String: FolderRecord] {
        let missing = lock.withLock { () -> [String] in
            used.formUnion(paths)
            return paths.filter { records[$0]?.bytes == nil }
        }
        if !missing.isEmpty {
            let facts = FolderFacts.read(missing), sizes = Sizing.bytes(of: missing)
            lock.withLock {
                measured += missing.count
                for (i, path) in missing.enumerated() {
                    var r = records[path] ?? FolderRecord()
                    r.bytes = sizes[i]
                    r.inode = Self.inode(path)
                    (r.newest, r.files, r.documents, r.isPrivate, r.samples) = (facts[i].newest, facts[i].files, facts[i].documents, facts[i].isPrivate, facts[i].samples)
                    records[path] = r
                }
            }
        }
        return lock.withLock { records.filter { $1.bytes != nil && used.contains($0) } }
    }

    /// 要翻内容才知道的事，查过一次就记着
    func fact(_ key: WritableKeyPath<FolderRecord, Bool?>, _ path: String, _ check: (String) -> Bool) -> Bool {
        if let known = lock.withLock({ used.insert(path); return records[path]?[keyPath: key] }) { return known }
        let answer = check(path)
        lock.withLock { records[path, default: FolderRecord(inode: Self.inode(path))][keyPath: key] = answer }
        return answer
    }

    private static func inode(_ path: String) -> UInt64 {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_ino : 0
    }

    /// 只留这次用到的，搬走和删掉的不再占地方
    func save(list: [MoveCandidate] = []) {
        let keep = lock.withLock { records.filter { used.contains($0.key) } }
        try? Self.open { db in
            try SQL.transaction(db) {
                try SQL.run(db, "DELETE FROM folders")
                for (path, r) in keep { try SQL.run(db, "INSERT INTO folders VALUES(?,?)", [.text(path), .text(String(decoding: try JSONEncoder().encode(r), as: UTF8.self))]) }
                try SQL.run(db, "INSERT OR REPLACE INTO state VALUES(1,?,?)", [.text(String(event)), .text(volume)])
                try SQL.run(db, "INSERT OR REPLACE INTO list VALUES(1,?)", [.text(String(decoding: try JSONEncoder().encode(list), as: UTF8.self))])
            }
        }
    }

    /// 上次整理好的整个列表
    static func list() -> [MoveCandidate] {
        guard FileManager.default.fileExists(atPath: file) else { return [] }
        var out: [MoveCandidate] = []
        try? open { db in
            try SQL.query(db, "SELECT list FROM list") { out = try JSONDecoder().decode([MoveCandidate].self, from: Data(SQL.text($0, 0).utf8)) }
        }
        return out
    }

    // MARK: 模型的意见

    /// 问过的一个月内不再问。换了语言要重新问
    static func opinions() -> [String: MoveAdvisor.Opinion] {
        var out: [String: MoveAdvisor.Opinion] = [:]
        try? open { db in
            try SQL.query(db, "SELECT path, kind, reason FROM opinions WHERE english=? AND asked>?",
                          [.int(Language.isEnglish ? 1 : 0), .real(Date().timeIntervalSince1970 - 30 * 86400)]) { s in
                if let kind = MoveAdvisor.Opinion.Kind(rawValue: SQL.text(s, 1)) { out[SQL.text(s, 0)] = .init(kind: kind, reason: SQL.text(s, 2)) }
            }
        }
        return out
    }

    static func save(_ opinions: [String: MoveAdvisor.Opinion]) {
        try? open { db in
            try SQL.transaction(db) {
                for (path, o) in opinions {
                    try SQL.run(db, "INSERT OR REPLACE INTO opinions VALUES(?,?,?,?,?)",
                                [.text(path), .text(o.kind.rawValue), .text(o.reason), .int(Language.isEnglish ? 1 : 0), .real(Date().timeIntervalSince1970)])
                }
            }
        }
    }

    // MARK: 数据库

    private static func read() -> (records: [String: FolderRecord], event: UInt64, volume: String)? {
        guard FileManager.default.fileExists(atPath: file) else { return nil }
        return try? open { db in
            var records: [String: FolderRecord] = [:], event: UInt64 = 0, volume = ""
            try SQL.query(db, "SELECT event, volume FROM state") { event = UInt64(SQL.text($0, 0)) ?? 0; volume = SQL.text($0, 1) }
            try SQL.query(db, "SELECT path, record FROM folders") { records[SQL.text($0, 0)] = try JSONDecoder().decode(FolderRecord.self, from: Data(SQL.text($0, 1).utf8)) }
            guard event > 0 else { throw SQL.problem }
            return (records, event, volume)
        }
    }

    private static func open<T>(_ work: (OpaquePointer) throws -> T) throws -> T {
        try? FileManager.default.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(file, &db) == SQLITE_OK, let db else { throw SQL.problem }
        chmod(file, 0o600)   // 里面有文件名
        sqlite3_busy_timeout(db, 3000)
        do {
            try SQL.run(db, "CREATE TABLE IF NOT EXISTS folders(path TEXT PRIMARY KEY, record TEXT NOT NULL)")
            try SQL.run(db, "CREATE TABLE IF NOT EXISTS state(id INTEGER PRIMARY KEY, event TEXT NOT NULL, volume TEXT NOT NULL)")
            try SQL.run(db, "CREATE TABLE IF NOT EXISTS list(id INTEGER PRIMARY KEY, list TEXT NOT NULL)")
            try SQL.run(db, "CREATE TABLE IF NOT EXISTS opinions(path TEXT PRIMARY KEY, kind TEXT NOT NULL, reason TEXT NOT NULL, english INTEGER NOT NULL, asked REAL NOT NULL)")
        } catch {
            if sqlite3_errcode(db) == SQLITE_NOTADB || sqlite3_errcode(db) == SQLITE_CORRUPT { unlink(file) }   // 坏了就重来，里面没有不能重新量的
            throw error
        }
        return try work(db)
    }
}
