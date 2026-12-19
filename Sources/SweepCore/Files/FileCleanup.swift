import Foundation

/// 移走用户逐个勾选的文件。微信的进隔离区，其余的进废纸篓，都能还原；这里没有直接删除。
public enum FileCleanup {
    public struct Result: Sendable {
        public var moved: [FileEntry] = []
        /// 动手前就已经不在了：在别处清理过，或用户自己删了
        public var gone: [FileEntry] = []
        public var failures: [String] = []
        public init(moved: [FileEntry] = []) { self.moved = moved }
        public var bytes: Int64 { moved.reduce(0) { $0 + $1.bytes } }
    }

    /// 测试时换掉，免得动到真的废纸篓
    static var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// - Parameter keepers: 重复文件 → 建议保留的那份。保留的那份不在了或被改过，就不动它的副本。
    public static func move(_ entries: [FileEntry], keepers: [String: FileEntry] = [:]) -> Result {
        var result = Result()
        let chosen = Set(entries.map(\.path))
        let ready = entries.filter { e in
            var st = stat()
            if lstat(e.path, &st) != 0 && errno == ENOENT { result.gone.append(e); return false }
            guard e.isUnchanged() else { result.failures.append("\(e.title)：文件已变化"); return false }
            if let keeper = keepers[e.path], !chosen.contains(keeper.path), !keeper.isUnchanged() {
                result.failures.append("\(e.title)：保留的那份已变化"); return false
            }
            return true
        }

        let wechat = ready.filter(\.isWeChat)
        if !wechat.isEmpty {
            var rels: [String: FileEntry] = [:]
            var categories = Set<WeChatCategory>()
            for e in wechat { if case .wechat(let rel, let category) = e.origin { rels[rel] = e; categories.insert(category) } }
            let r = WeChat.clean(WeChatChoice(categories: categories), only: Set(rels.keys))
            if r.ok {
                result.moved += r.moved.compactMap { rels[$0.rel] }
                let missed = rels.count - r.moved.count
                if missed > 0 { result.failures.append("\(missed) 个微信文件未能移走") }
            } else {
                result.failures.append("请先退出微信")
            }
        }

        let trashed = ready.filter { e in
            guard !e.isWeChat else { return false }
            if let error = Safety.validate(userFile: e) { result.failures.append("\(e.title)：\(error)"); return false }
            do { try trash(URL(fileURLWithPath: e.path)); return true }
            catch { result.failures.append("\(e.title)：\(error.localizedDescription)"); return false }
        }
        result.moved += trashed
        // 还在废纸篓里，没有释放空间
        if !trashed.isEmpty {
            let now = Date().timeIntervalSince1970
            History.append(trashed.map {
                HistoryRecord(ts: now, target: "file", title: $0.name, path: $0.path, bytes: $0.bytes, freed: 0, action: "trash")
            })
        }
        return result
    }
}
