import AppKit
import Foundation

/// 工具生成的目录属于哪一种。决定怎么认、怎么判断正在用。
public enum ProjectKind: String, Sendable, Codable {
    case rust, swift, node, python, android

    /// 产物目录 → 它所在的项目
    func project(of path: String) -> String {
        if self == .rust, let r = path.range(of: "/target/", options: .backwards) { return String(path[..<r.lowerBound]) }
        return (path as NSString).deletingLastPathComponent
    }

    func isTool(_ name: String) -> Bool {
        switch self {
        case .rust: return name == "cargo" || name == "rustc"
        case .swift: return ["swift-build", "swift-test", "swift-run", "swift-package", "swift-frontend", "swiftc", "xctest"].contains(name)
        case .node: return ["node", "bun", "deno"].contains(name)
        case .python: return name.lowercased().hasPrefix("python")
        case .android: return false
        }
    }

    /// 名字对得上还不够，要有工具留下的证据。扫描时查一次，删除前再查一次。
    func isGenuine(_ path: String) -> Bool {
        func has(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 && st.st_mode & S_IFMT == S_IFREG }
        let project = project(of: path)
        switch self {
        case .rust: return has(project + "/target/.rustc_info.json") || has(project + "/target/CACHEDIR.TAG")
        case .swift: return path.hasSuffix("/.build") && has(project + "/Package.swift")
        case .node: return path.hasSuffix("/node_modules") && has(project + "/package.json")
        case .python: return has(path + "/pyvenv.cfg")
        case .android: return has(path + "/package.xml") || !Projects.subdirectories(path).filter { has(path + "/" + $0 + "/package.xml") }.isEmpty
        }
    }
}

/// 动态发现的目标：各个项目的编译产物和依赖、更新残留、系统镜像、占地方的大文件夹。
public enum Projects {

    /// 走一遍开发目录，各种产物一起找。
    /// 逐层并行列目录，跳过隐藏目录，也不钻进产物里面；.claude 要进，编程助手的 worktree 在里面。
    public static func targets(root: String = "~/Developer", maxDepth: Int = 6) -> [CleanupTarget] {
        var level = [Paths.expand(root)]
        var found: [CleanupTarget] = []
        for _ in 0...maxDepth where !level.isEmpty {
            let current = level
            var next = [[String]](repeating: [], count: current.count)
            next.withUnsafeMutableBufferPointer { out in
                let slots = Slots(out)
                DispatchQueue.concurrentPerform(iterations: current.count) { i in
                    slots.base[i] = subdirectories(current[i])
                }
            }
            level = []
            for (i, names) in next.enumerated() {
                for name in names {
                    let path = current[i] + "/" + name
                    switch name {
                    case "target":
                        let profiles = rustProfiles(path)
                        if profiles.isEmpty { level.append(path) } else { found += profiles }   // 只是重名的普通文件夹，照常往里找
                    case ".build": add(.swift, path)
                    case "node_modules": add(.node, path)
                    case ".venv", "venv": add(.python, path)
                    default: if !name.hasPrefix(".") || name == ".claude" { level.append(path) }
                    }
                }
            }
        }
        func add(_ kind: ProjectKind, _ path: String) {
            guard kind.isGenuine(path) else { return }
            let title = projectName(kind.project(of: path))
            switch kind {
            case .swift:
                found.append(CleanupTarget(id: "swift-build:" + path, title: title, tier: .reclaimable, category: "Swift",
                                           template: path, note: "", group: "Swift 编译产物", kind: .swift))
            case .node:
                found.append(CleanupTarget(id: "node-modules:" + path, title: title, tier: .refetch, category: "Node",
                                           template: path, note: "", group: "node_modules", kind: .node))
            default:
                found.append(CleanupTarget(id: "venv:" + path, title: title, tier: .refetch, category: "Python",
                                           template: path, note: "", group: "Python 虚拟环境", kind: .python))
            }
        }
        return found.sorted { $0.template < $1.template }
    }

    /// 要编译的语言。产物清掉了也算：下次一编译又会频繁读写
    static func isCompiled(_ project: String, _ depth: Int = 2) -> Bool {
        Links.children(project).contains { c in
            if ["Cargo.toml", "Package.swift", "CMakeLists.txt"].contains(c.name) || c.name.hasSuffix(".xcodeproj") { return true }
            return c.type == DT_DIR && depth > 0 && !c.name.hasPrefix(".") && c.name != "node_modules" && isCompiled(project + "/" + c.name, depth - 1)
        }
    }

    /// 项目里有没有编译产物，往里看三层
    static func hasBuildOutput(_ project: String, _ depth: Int = 3) -> Bool {
        subdirectories(project).contains { name in
            let path = project + "/" + name
            if name == "target" { return !rustProfiles(path).isEmpty }
            if name == ".build" { return ProjectKind.swift.isGenuine(path) }
            return depth > 0 && !name.hasPrefix(".") && name != "node_modules" && hasBuildOutput(path, depth - 1)
        }
    }

    /// target/{debug,release}，以及交叉编译的 target/<平台>/{debug,release}
    private static func rustProfiles(_ target: String) -> [CleanupTarget] {
        guard ProjectKind.rust.isGenuine(target + "/debug") else { return [] }
        let platforms = subdirectories(target).filter { !["debug", "release"].contains($0) && !$0.hasPrefix(".") }.sorted()
        return ([target] + platforms.map { target + "/" + $0 }).flatMap { dir in
            ["debug", "release"].compactMap { profile in
                let path = dir + "/" + profile
                guard isDirectory(path) else { return nil }
                let name = projectName(ProjectKind.rust.project(of: path))
                return CleanupTarget(
                    id: "rust-\(profile):" + path, title: profile == "debug" ? name : name + " · release",
                    tier: .reclaimable, category: "Rust", template: path, note: "",
                    hint: profile == "debug" ? "在 Cargo 的 dev profile 中设置 incremental = false 可减小体积" : nil,
                    group: "Rust 编译产物", kind: .rust)
            }
        }
    }

    /// 应用下载好还没清掉的更新包。应用开着时可能正等着安装，所以要先退出。
    static func updateTargets(root: String = "~/Library/Caches") -> [CleanupTarget] {
        let dir = Paths.expand(root), suffix = ".ShipIt"
        return subdirectories(dir).filter { $0.hasSuffix(suffix) }.sorted().map { name in
            let app = String(name.dropLast(suffix.count))
            return CleanupTarget(id: "app-update:" + name, title: appName(app), tier: .reclaimable, category: "应用",
                                 template: dir + "/" + name, note: "", requiresQuit: app, group: "应用更新残留")
        }
    }

    private static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Android SDK 里的系统镜像，一个版本一条
    static func androidImages(root: String = "~/Library/Android/sdk/system-images") -> [CleanupTarget] {
        let dir = Paths.expand(root)
        return subdirectories(dir).sorted().flatMap { api in
            subdirectories(dir + "/" + api).sorted().map { (api, $0) }
        }.compactMap { api, variant in
            let path = "\(dir)/\(api)/\(variant)"
            guard ProjectKind.android.isGenuine(path) else { return nil }
            return CleanupTarget(id: "android-image:" + path, title: "\(api) · \(variant)", tier: .refetch, category: "开发工具",
                                 template: path, note: "", group: "Android 系统镜像", kind: .android)
        }
    }

    /// 占地方但说不准能不能删的，只显示。目录太多，量完只留大的。
    static let bigFolder: Int64 = 1_000_000_000
    /// 系统放通讯录、通话记录、备份这些的地方。没授权时一碰就会弹窗，所以连看都不看。
    static func isSystemPrivate(_ name: String) -> Bool {
        name.hasPrefix("com.apple.") || systemPrivate.contains(name)
    }
    private static let systemPrivate: Set<String> = [
        "AddressBook", "CallHistoryDB", "CallHistoryTransactions", "Calendars", "CloudDocs", "CloudKit", "FaceTime",
        "FamilyCircle", "familycircled", "FileProvider", "HomeKit", "iCloud", "Knowledge", "MobileSync", "Suggestions"
    ]

    static func folders(besides known: [CleanupTarget]) -> [CleanupTarget] {
        let taken = known.map { Paths.expand($0.template) }
        let roots = ["~", "~/.cache", "~/.local/share", "~/Library/Application Support", "~/Library/Caches"]
        let skipped = Set(roots.map(Paths.expand) + ["~/.local"].map(Paths.expand))
        return roots.flatMap { root -> [CleanupTarget] in
            let dir = Paths.expand(root), top = root == "~"
            return subdirectories(dir).sorted().compactMap { name in
                let path = dir + "/" + name
                guard !top || name.hasPrefix("."), !isSystemPrivate(name), !skipped.contains(path),
                      !taken.contains(where: { $0 == path || top && $0.hasPrefix(path + "/") }) else { return nil }
                return CleanupTarget(id: "folder:" + path, title: top ? "~/" + name : name, tier: .resident, category: "常驻",
                                     template: path, note: top ? "" : root, group: "大文件夹")
            }
        }
    }

    // MARK: 工具

    /// 用项目名称呼：…/myapp/src-tauri → myapp/src-tauri，worktree 带上仓库名
    static func projectName(_ project: String) -> String {
        let parts = project.split(separator: "/").map(String.init)
        guard let last = parts.last else { return project }
        if let w = parts.lastIndex(of: "worktrees"), w >= 2, parts[w - 1] == ".claude", w + 1 < parts.count {
            let inner = parts[(w + 2)...].last.map { "/" + $0 } ?? ""
            return parts[w - 2] + " · " + parts[w + 1].prefix(12) + inner
        }
        let generic: Set<String> = ["src-tauri", "rust", "core", "backend", "native", "crates",
                                    "frontend", "web", "app", "server", "client", "ui", "site"]
        return generic.contains(last) && parts.count > 1 && parts[parts.count - 2] != "Developer" ? parts[parts.count - 2] + "/" + last : last
    }

    static func subdirectories(_ dir: String) -> [String] {
        guard let d = opendir(dir) else { return [] }
        defer { closedir(d) }
        var out: [String] = []
        while let e = readdir(d) {
            guard e.pointee.d_type == UInt8(DT_DIR) else { continue }
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { out.append(name) }
        }
        return out
    }

    private static func isDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }
}

/// concurrentPerform 的每个下标各写各的格子
private struct Slots: @unchecked Sendable {
    let base: UnsafeMutableBufferPointer<[String]>
    init(_ base: UnsafeMutableBufferPointer<[String]>) { self.base = base }
}
