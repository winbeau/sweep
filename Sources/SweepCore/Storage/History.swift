import Foundation

public enum History {
    public static func append(_ records: [HistoryRecord]) {
        guard !records.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: Paths.historyFile) {
            FileManager.default.createFile(atPath: Paths.historyFile, contents: nil)
        }
        guard let h = FileHandle(forWritingAtPath: Paths.historyFile) else { return }
        defer { try? h.close() }
        let lines = records.map { encode($0) + "\n" }.joined()
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(lines.utf8))
    }

    public static func load() -> [HistoryRecord] {
        guard let s = try? String(contentsOfFile: Paths.historyFile, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { decode(String($0)) }
    }

    /// 相隔不到这么久的记录算同一次清理：一次清理会给同一目标写下多条
    /// （多个安装包；旧版本还会给每个微信文件各写一条）。
    static let sameCleanWindow: TimeInterval = 600

    /// 每个 target 的巡回度统计
    public static func treadmillIndex() -> [String: Treadmill] {
        treadmill(load())
    }

    static func treadmill(_ records: [HistoryRecord]) -> [String: Treadmill] {
        var byTarget: [String: [HistoryRecord]] = [:]
        for r in records where r.action == "clean" { byTarget[r.target, default: []].append(r) }
        return byTarget.mapValues { recs in
            let sorted = recs.sorted { $0.ts < $1.ts }
            var starts: [TimeInterval] = []
            var previous = -TimeInterval.infinity
            for r in sorted {
                if r.ts - previous > sameCleanWindow { starts.append(r.ts) }
                previous = r.ts
            }
            let span = (starts.last! - starts.first!) / 86400
            return Treadmill(count: starts.count,
                             totalBytes: sorted.reduce(0) { $0 + $1.freed },
                             lastClean: Date(timeIntervalSince1970: sorted.last!.ts),
                             intervalDays: starts.count > 1 ? span / Double(starts.count - 1) : 0)
        }
    }

    public static func totalFreed(days: Int = 30) -> Int64 {
        let cutoff = Date().timeIntervalSince1970 - Double(days) * 86400
        return load().filter { $0.ts >= cutoff }.reduce(0) { $0 + $1.freed }
    }

    // 极简 JSONL 编解码，避免引入 Codable 的日期成本
    static func encode(_ r: HistoryRecord) -> String {
        let obj: [String: Any] = [
            "ts": r.ts, "target": r.target, "title": r.title,
            "path": r.path, "bytes": r.bytes, "freed": r.freed, "action": r.action
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: d, encoding: .utf8) else { return "" }
        return s
    }

    static func decode(_ s: String) -> HistoryRecord? {
        guard let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ts = o["ts"] as? TimeInterval,
              let target = o["target"] as? String else { return nil }
        return HistoryRecord(
            ts: ts,
            target: target,
            title: o["title"] as? String ?? target,
            path: o["path"] as? String ?? "",
            bytes: o["bytes"] as? Int64 ?? 0,
            freed: o["freed"] as? Int64 ?? 0,
            action: o["action"] as? String ?? "clean")
    }
}
