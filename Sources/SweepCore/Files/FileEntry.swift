import Foundation

/// 列表里的一个具体文件
public struct FileEntry: Identifiable, Hashable, Sendable {
    public enum Origin: Hashable, Sendable {
        /// 相对账号目录的路径，以及所属类别
        case wechat(rel: String, category: WeChatCategory)
        /// 在哪个文件夹里，给人看的名字
        case folder(title: String, root: String)
    }

    public let path: String
    public let bytes: Int64
    public let modified: Int64
    public let origin: Origin
    /// 在代码、论文之类的项目目录里。里面的重复文件往往是有意的，不去重，也不建议删
    public let inProject: Bool

    public init(path: String, bytes: Int64, modified: Int64, origin: Origin, inProject: Bool = false) {
        self.path = path; self.bytes = bytes; self.modified = modified; self.origin = origin; self.inProject = inProject
    }

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var ext: String { (name as NSString).pathExtension.lowercased() }
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(modified)) }
    public var isWeChat: Bool { if case .wechat = origin { return true } else { return false } }

    /// 微信的图片和视频用一串哈希当文件名，人和模型都看不出内容
    public var hasReadableName: Bool {
        if case .wechat(_, let category) = origin, category != .file && category != .forward { return false }
        let stem = (name as NSString).deletingPathExtension
        return !(stem.count >= 16 && stem.allSatisfy(\.isHexDigit)) && ext != "dat"
    }

    public var title: String {
        guard !hasReadableName else { return name }
        let day = date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))
        switch origin {
        case .wechat(_, .image), .wechat(_, .hd), .wechat(_, .thumb): return day + "的图片"
        case .wechat(_, .video): return day + "的视频"
        default: return name
        }
    }

    /// 所在位置：「文稿/项目」「微信 2024-03」
    public var location: String {
        switch origin {
        case .wechat(let rel, _):
            let month = rel.split(separator: "/").first { WeChat.dateOK(String($0)) }
            return month.map { "微信 \($0)" } ?? "微信"
        case .folder(let title, let root):
            let dir = (path as NSString).deletingLastPathComponent
            return dir.count > root.count ? title + dir.dropFirst(root.count) : title
        }
    }

    /// 扫描之后没被改过、也没被换成别的东西
    func isUnchanged() -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG
            && Int64(st.st_size) == bytes && Int64(st.st_mtimespec.tv_sec) == modified
    }
}

/// 要列哪里的文件
public enum FileSource: Hashable, Sendable {
    case wechat(WeChatCategory, WeChatAge)
    /// 文稿、桌面、下载、Papers 和微信里的办公文件
    case documents
    case folder(title: String, path: String)
}

public struct FileReport: Sendable {
    public var entries: [FileEntry]
    /// 内容完全相同的文件，每组第一个是建议保留的
    public var duplicates: [[String]]
    /// 没有权限读的文件夹
    public var denied: [String]

    /// 去掉这些文件；剩下不到两份的不再算重复
    public func removing(_ gone: Set<String>) -> FileReport {
        FileReport(entries: entries.filter { !gone.contains($0.path) },
                   duplicates: duplicates.map { $0.filter { !gone.contains($0) } }.filter { $0.count > 1 }, denied: denied)
    }

    public init(entries: [FileEntry], duplicates: [[String]], denied: [String] = []) {
        self.entries = entries; self.duplicates = duplicates; self.denied = denied
    }
}

public enum FileLister {
    public static let officeExtensions: Set<String> = [
        "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "rtf",
        "pages", "key", "numbers", "wps", "et", "dps", "odt", "ods", "odp"
    ]

    /// 用户自己放文件的地方。只在打开「文件」页时才读。
    static var folders: [(title: String, path: String)] {
        [("文稿", "~/Documents"), ("桌面", "~/Desktop"), ("下载", "~/Downloads"), ("Papers", "~/Papers")]
            .map { ($0, Paths.expand($1)) }
    }

    /// 会阻塞，放到后台线程调用
    public static func load(_ source: FileSource, qos: QualityOfService = .userInitiated) -> FileReport {
        var entries: [FileEntry]
        var denied: [String] = []
        switch source {
        case .wechat(let category, let age):
            entries = wechat([category], age: age, qos)
        case .documents:
            let roots = folders
            denied = roots.filter { isDenied($0.path) }.map(\.title) + (WeChat.permissionBlocked() ? ["微信"] : [])
            entries = walk(roots, only: officeExtensions, qos).filter { !$0.inProject }
            entries += wechat([.file, .forward], age: .any, qos).filter { officeExtensions.contains($0.ext) }
        case .folder(let title, let path):
            entries = walk([(title, path)], only: nil, qos)
        }
        entries.sort { ($0.bytes, $1.path) > ($1.bytes, $0.path) }
        return FileReport(entries: entries, duplicates: Duplicates.find(entries), denied: denied)
    }

    private static func wechat(_ categories: Set<WeChatCategory>, age: WeChatAge, _ qos: QualityOfService) -> [FileEntry] {
        WeChat.scan(choice: WeChatChoice(categories: categories, age: age), qos: qos).eligible.compactMap { e in
            WeChatCategory.of(e.kind).map {
                FileEntry(path: e.path, bytes: e.bytes, modified: e.modified, origin: .wechat(rel: e.rel, category: $0))
            }
        }
    }

    private static func walk(_ roots: [(title: String, path: String)], only: Set<String>?, _ qos: QualityOfService) -> [FileEntry] {
        let found = TreeWalker.walk(roots: roots.map(\.path), qos: qos) { FileVisitor(roots: roots, only: only) }.flatMap(\.entries)
        var projects = ProjectFinder()
        return found.map { e in
            guard case .folder(_, let root) = e.origin,
                  projects.contains((e.path as NSString).deletingLastPathComponent, root: root) else { return e }
            return FileEntry(path: e.path, bytes: e.bytes, modified: e.modified, origin: e.origin, inProject: true)
        }
    }

    private static func isDenied(_ path: String) -> Bool {
        guard let dir = opendir(path) else { return errno == EPERM || errno == EACCES }
        closedir(dir)
        return false
    }
}

/// 自己或上层目录里有这些标记的，算一个项目。每个目录只查一次。
private struct ProjectFinder {
    private static let marks: Set<String> = [
        ".git", ".hg", ".svn", "package.json", "pyproject.toml", "requirements.txt", "setup.py", "Cargo.toml", "go.mod",
        "Package.swift", "Makefile", "CMakeLists.txt", "pom.xml", "build.gradle"
    ]
    private var known: [String: Bool] = [:]

    mutating func contains(_ dir: String, root: String) -> Bool {
        guard dir.count > root.count else { return false }   // 根文件夹本身不算，否则整个文件夹都会被跳过
        if let answer = known[dir] { return answer }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        let answer = names.contains { Self.marks.contains($0) || $0.hasSuffix(".tex") || $0.hasSuffix(".xcodeproj") }
            || contains((dir as NSString).deletingLastPathComponent, root: root)
        known[dir] = answer
        return answer
    }
}

private struct FileVisitor: TreeVisitor {
    let roots: [(title: String, path: String)]
    let only: Set<String>?
    private(set) var entries: [FileEntry] = []
    private var files: [(name: String, bytes: Int64, modified: Int64)] = []

    init(roots: [(title: String, path: String)], only: Set<String>?) { self.roots = roots; self.only = only }

    mutating func file(root: Int, entry: RawEntry) {
        // allocated 为 0：只在 iCloud 里、没下载到本机的文件，读它会触发下载
        guard entry.isRegular, entry.length > 0, entry.allocated > 0, entry.name.first != 46 /* . */ else { return }
        let name = entry.nameString
        if let only, !only.contains((name as NSString).pathExtension.lowercased()) { return }
        files.append((name, entry.length, entry.modified))
    }

    mutating func endDirectory(root: Int, path: String) {
        defer { files.removeAll(keepingCapacity: true) }
        let (title, base) = roots[root]
        guard !files.isEmpty, !Self.isInternal(path.dropFirst(base.count)) else { return }
        for f in files {
            entries.append(FileEntry(path: path + "/" + f.name, bytes: f.bytes, modified: f.modified,
                                     origin: .folder(title: title, root: base)))
        }
    }

    private static let packages = [".app", ".bundle", ".framework", ".photoslibrary", ".xcodeproj", ".pages", ".key", ".numbers"]

    /// 隐藏目录、依赖目录和应用包内部的文件不是用户自己放的，删了会弄坏东西
    private static func isInternal(_ rel: Substring) -> Bool {
        rel.split(separator: "/").contains { part in
            part.first == "." || part == "node_modules" || part == "site-packages" || packages.contains { part.hasSuffix($0) }
        }
    }
}
