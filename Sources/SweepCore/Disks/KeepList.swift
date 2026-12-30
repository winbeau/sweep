import Foundation

/// 用户设置的留在 Mac 的位置，存在 keep.json，相对家目录。它们和里面的东西永远不搬。
public enum KeepList {
    static var file: String { Paths.support + "/keep.json" }

    /// 没有文件是空的；有文件却读不出来返回 nil，这时什么都不能搬
    static func read() -> [String]? {
        guard FileManager.default.fileExists(atPath: file) else { return [] }
        return FileManager.default.contents(atPath: file).flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    }

    public static func load() -> [String] { read() ?? [] }

    /// 返回没加上的原因
    public static func add(_ path: String) -> String? {
        guard path != Paths.home, let rel = MoveGuard.relative(path) else { return "只能选个人文件夹里的文件夹" }
        guard let old = read() else { return "读不出原来的设置" }
        return save(Array(Set(old + [rel])).sorted())
    }

    public static func remove(_ rel: String) -> String? {
        guard let old = read() else { return "读不出原来的设置" }
        return save(old.filter { $0 != rel })
    }

    private static func save(_ all: [String]) -> String? {
        (try? Durable.write(JSONEncoder().encode(all), to: file)) == nil ? "没有保存成功" : nil
    }

    /// 给用户勾选用的：个人文件夹里看得见的，加上 Documents 和 Developer 下面一层，再加上已经设置的
    public struct Choice: Identifiable, Hashable, Sendable {
        public let rel: String
        public let depth: Int
        public var id: String { rel }
        public var name: String { (rel as NSString).lastPathComponent }
        public init(rel: String, depth: Int) { self.rel = rel; self.depth = depth }
    }

    public static func choices() -> [Choice] {
        let hidden: Set<String> = ["Library", "Applications", "Public"], home = Paths.home
        func folders(_ dir: String) -> [String] {
            Links.children(dir).filter { $0.type == DT_DIR && !$0.name.hasPrefix(".") }.map(\.name).filter { name in
                var st = stat()
                return lstat(dir + "/" + name, &st) == 0 && st.st_flags & UInt32(UF_HIDDEN) == 0
            }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        var out: [Choice] = []
        for top in folders(home) where !hidden.contains(top) {
            out.append(Choice(rel: top, depth: 0))
            if ["Documents", "Developer"].contains(top) { out += folders(home + "/" + top).map { Choice(rel: top + "/" + $0, depth: 1) } }
        }
        let known = Set(out.map(\.rel))
        return load().filter { !known.contains($0) }.map { Choice(rel: $0, depth: 0) } + out
    }

    /// 就是它、在它里面、或者包着它：搬外面的文件夹会把里面的一起带走
    static func touches(_ rel: String, _ kept: String) -> Bool {
        rel == kept || rel.hasPrefix(kept + "/") || kept.hasPrefix(rel + "/")
    }
}
