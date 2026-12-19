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
        case .notInAllowlist: return "不在 allowlist 内"
        case .protectedPrefix(let p): return "命中保护目录 \(p)"
        case .symlinkEscape(let p): return "路径包含符号链接 \(p)"
        case .outsideHome: return "不在家目录内"
        case .isHomeItself: return "不能删家目录本身"
        case .whitelisted(let p): return "在白名单内 \(p)"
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
        for p in protected {
            if rel == p || rel.hasPrefix(p + "/") { return .protectedPrefix(p) }
        }

        // 白名单
        let wl = whitelist()
        if wl.contains(expanded) { return .whitelisted(expanded) }

        // 不跟随符号链接：逐段检查
        var cur = home
        for comp in expanded.dropFirst(home.count + 1).split(separator: "/") {
            cur += "/" + comp
            if let v = try? URL(fileURLWithPath: cur).resourceValues(forKeys: [.isSymbolicLinkKey]),
               v.isSymbolicLink == true {
                return .symlinkEscape(cur)
            }
        }
        return nil
    }
}
