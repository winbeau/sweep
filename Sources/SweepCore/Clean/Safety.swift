import Foundation

public enum SafetyError: Error, CustomStringConvertible {
    case notInAllowlist
    case protectedPrefix(String)
    case symlinkEscape(String)
    case outsideHome
    case isHomeItself
    case whitelisted(String)

    public var description: String {
        switch self {
        case .notInAllowlist: return "不在允许清理的位置"
        case .protectedPrefix(let p): return "位于受保护的文件夹 \(p)"
        case .symlinkEscape(let p): return "路径包含符号链接 \(p)"
        case .outsideHome: return "不在个人文件夹内"
        case .isHomeItself: return "不能删除个人文件夹"
        case .whitelisted(let p): return "已加入白名单 \(p)"
        }
    }
}

/// 唯一能授权删除的组件：allowlist-only，没有"除了黑名单外全删"的逻辑。
public enum Safety {

    static let protected: [String] = [
        "Documents", "Desktop", "Pictures", "Photos", "Music", "Movies",
        "Library/Keychains", "Library/Mail", "Library/Mobile Documents",
        "Library/Application Support", "Library/Preferences", "Library/LaunchAgents",
        "Library/LaunchDaemons"
    ]
    /// 保护目录里单独放行的，必须一字不差
    static let exceptions: Set<String> = ["Library/Application Support/Claude/vm_bundles"]

    public static func whitelist() -> Set<String> {
        guard let s = try? String(contentsOfFile: Paths.whitelistFile, encoding: .utf8) else { return [] }
        return Set(s.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    public static func validate(path: String, target: CleanupTarget) -> SafetyError? {
        let home = Paths.home
        let expanded = Paths.expand(path)

        guard expanded != home else { return .isHomeItself }
        guard expanded.hasPrefix(home + "/") else { return .outsideHome }
        // 必须正好是注册的目录或在它里面：~/.npm 不能放行 ~/.npmrc
        let allowed = Paths.expand(target.template)
        guard expanded == allowed || expanded.hasPrefix(allowed + "/") else { return .notInAllowlist }
        guard !expanded.split(separator: "/").contains("..") else { return .notInAllowlist }

        // 保护目录：连前缀都拒绝
        let rel = String(expanded.dropFirst(home.count + 1))
        for p in protected where !exceptions.contains(rel) {
            if rel == p || rel.hasPrefix(p + "/") { return .protectedPrefix(p) }
        }

        // 白名单
        let wl = whitelist()
        if wl.contains(expanded) { return .whitelisted(expanded) }

        return symlink(in: expanded)
    }

    /// 用户在列表里逐个勾选的文件，只会移到废纸篓。
    /// 放行的只有「文件」页列出的那几个文件夹，而且必须是里面的文件，不能是文件夹本身。
    static func validate(userFile e: FileEntry) -> SafetyError? {
        guard FileLister.folders.contains(where: { e.path.hasPrefix($0.path + "/") }),
              !e.path.split(separator: "/").contains("..") else { return .notInAllowlist }
        if let kept = whitelist().map(Paths.expand).first(where: { e.path == $0 || e.path.hasPrefix($0 + "/") }) {
            return .whitelisted(kept)
        }
        return symlink(in: e.path)
    }

    /// 不跟随符号链接：逐段检查
    private static func symlink(in path: String) -> SafetyError? {
        var cur = Paths.home
        for comp in path.dropFirst(cur.count + 1).split(separator: "/") {
            cur += "/" + comp
            var st = stat()
            if lstat(cur, &st) == 0, st.st_mode & S_IFMT == S_IFLNK { return .symlinkEscape(cur) }
        }
        return nil
    }
}
