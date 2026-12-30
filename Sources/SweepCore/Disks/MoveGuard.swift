import Foundation

/// 哪些东西不能搬。判断的标准：搬前搬后只有存储位置和占用变了，用起来一样；做不到的就留在 Mac。
/// 拔掉硬盘后，应用要能启动，命令行要能用，密钥和系统数据不能离开电脑。
public struct MoveGuard: Sendable {
    /// 自启任务里写到的内容
    let launchStrings: [String]
    /// 用户设置的留在 Mac 的位置；nil 是设置读不出来
    let kept: [String]?
    /// 找候选时换成带记忆的，真正动手前总是重新查
    var hasUpdater: @Sendable (String) -> Bool = { AppData.hasUpdater($0) }

    public static func load() -> MoveGuard { MoveGuard(launchStrings: launchItems(), kept: KeepList.read()) }

    public enum Refusal: Hashable, Sendable {
        /// 留在电脑上更好用
        case stay(String)
        /// 搬了会出问题
        case blocked(String)

        public var reason: String { switch self { case .stay(let r), .blocked(let r): return r } }
    }

    private static let systemFolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Public", "Library", "Applications", "Sites", ".Trash"
    ]
    private static let secrets = [".ssh", ".gnupg", ".aws", ".kube", ".password-store", ".netrc"]
    private static let tools = [
        ".nvm", ".rustup", ".cargo", ".local/bin", ".pyenv", ".rbenv", ".asdf", ".volta", ".bun", ".deno", ".sdkman", ".oh-my-zsh",
        ".local/share/mise", ".local/share/fnm", ".config", ".docker", "homebrew", ".homebrew", ".linuxbrew", "bin"
    ]
    /// uv 和 pnpm 装依赖时从这里克隆或硬链接，不另占空间；只在同一个卷里才行，换了盘就变成完整复制，反而更占 Mac
    private static let stores = [
        ".cache/uv", ".local/share/uv", "Library/Caches/uv", ".local/share/pnpm", ".cache/pnpm", "Library/pnpm", "Library/Caches/pnpm", ".pnpm-store"
    ]
    static let sharesSpace = "和项目共用空间，搬走反而更占"
    /// 应用启动时要读自己的文件夹。里面占地方的子文件夹可以单独搬
    private static let appFolders: Set<String> = [".vscode", ".cursor", ".claude", ".codex", ".gemini", ".cache", ".android"]
    /// 单独搬走、原位置留链接，用起来没有区别的。都在真实的电脑上搬过、用过
    static let verified: [String: String] = [
        ".claude/projects": "以前的会话，打开时才读", ".codex/sessions": "以前的会话，打开时才读",
        ".gemini/antigravity/conversations": "以前的对话，打开时才读", ".gemini/antigravity/brain": "以前的对话，打开时才读",
        ".gemini/antigravity-cli/conversations": "以前的对话，打开时才读", ".gemini/antigravity-cli/brain": "以前的对话，打开时才读",
        "library/application support/claude/vm_bundles": "虚拟机镜像，启动时读一次"
    ]
    private static func isVerified(_ low: String) -> Bool { verified.keys.contains { low == $0 || low.hasPrefix($0 + "/") } }
    /// 一打开就在不停读写，放慢一点的盘上感觉得出来
    private static let browsers = ["google", "chromium", "firefox", "microsoft edge", "bravesoftware", "arc", "vivaldi", "com.operasoftware.opera"]
    /// Library 里可以搬的，都是开发工具自己的数据，跟着链接走没有问题
    private static let library = [
        "Library/Developer/Xcode/Archives", "Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport",
        "Library/Android/sdk", "Library/Caches/ms-playwright"
    ]

    /// 相对家目录的路径；不在家目录里、或写法不规范的返回 nil
    static func relative(_ path: String) -> String? {
        let home = Paths.home
        guard path.hasPrefix(home + "/"), !path.contains("\0") else { return nil }
        let rel = String(path.dropFirst(home.count + 1))
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        return parts.contains { $0.isEmpty || $0 == "." || $0 == ".." } ? nil : rel
    }

    /// 不能搬的原因；nil 表示可以
    public func refusal(_ path: String) -> String? { check(path)?.reason }

    public func check(_ path: String) -> Refusal? {
        if let rel = Self.relative(path) {
            let low = rel.lowercased()
            guard let kept else { return .blocked("读不出留在 Mac 的设置") }
            if kept.contains(where: { KeepList.touches(low, $0.lowercased()) }) { return .stay(Self.keptReason) }
            if low.split(separator: "/").contains(".pnpm-store") || Self.stores.contains(where: { KeepList.touches(low, $0.lowercased()) && !$0.lowercased().hasPrefix(low + "/") }) {
                return .stay(Self.sharesSpace)
            }
            if Self.tools.contains(where: { KeepList.touches(low, $0) }) { return .stay(Self.toolReason) }
        }
        if let reason = blocked(path) { return .blocked(reason) }
        guard let rel = Self.relative(path) else { return nil }
        let low = rel.lowercased()
        if Self.isVerified(low) || Self.library.contains(where: { low == $0.lowercased() || low.hasPrefix($0.lowercased() + "/") }) { return nil }
        let parts = low.split(separator: "/").map(String.init)
        if parts.starts(with: ["library", "application support"]) {
            guard parts.count > 2 else { return .blocked("系统文件夹不能整个搬") }
            if parts[2] == "sweep" || Projects.isSystemPrivate(rel.split(separator: "/").map(String.init)[2]) { return .blocked("系统的数据") }
            if Self.browsers.contains(parts[2]) { return .stay("浏览器一直在读写") }
        } else if parts.first == "library" { return .stay("应用的数据要留在电脑上") }
        // 文稿、下载里以应用命名的文件夹，多半是那个应用自己建的
        if parts.count == 2, ["documents", "downloads", "movies", "music", "pictures"].contains(parts[0]), AppData.isSandboxedApp(rel.split(separator: "/").map(String.init)[1]) {
            return .blocked("沙盒应用读不到外置硬盘")
        }
        return AppData.owner(rel) != nil && hasUpdater(path) ? .stay(Self.updaterReason) : nil
    }

    static let keptReason = "设置为留在 Mac", toolReason = "命令行随时要用", updaterReason = "应用更新要用"

    /// 整个不能搬，但里面的子文件夹可以一个个看
    func canSplit(_ path: String) -> Bool {
        guard let rel = Self.relative(path), FileKind.of(path) == .directory else { return false }
        let low = rel.lowercased(), parts = low.split(separator: "/")
        if ["desktop", "documents", "downloads", "pictures", "movies", "music", ".local", ".local/share"].contains(low) || Self.appFolders.contains(low) { return true }
        if let kept, kept.contains(where: { $0.lowercased().hasPrefix(low + "/") }) { return true }
        // 应用数据拆到应用下面一层；浏览器和系统的不拆
        if parts.count == 3, low.hasPrefix("library/application support/") {
            return !Self.browsers.contains(String(parts[2])) && parts[2] != "sweep" && !Projects.isSystemPrivate(String(rel.split(separator: "/")[2]))
        }
        return Self.verified.keys.contains { $0.hasPrefix(low + "/") }
    }

    private func blocked(_ path: String) -> String? {
        if path == Paths.home { return "不能搬个人文件夹本身" }
        guard let rel = Self.relative(path) else { return "只能搬个人文件夹里的内容" }
        // 磁盘默认不分大小写，~/library 和 ~/Library 是同一个
        let low = rel.lowercased()
        if low.hasPrefix("library/containers") || low.hasPrefix("library/group containers") { return "沙盒应用读不到外置硬盘" }
        if low.hasPrefix("library/keychains") { return "钥匙串不能搬" }
        if Self.systemFolders.contains(where: { $0.lowercased() == low }) { return "系统文件夹不能整个搬" }
        if low.hasPrefix(".trash/") { return "在废纸篓里" }
        if Self.secrets.contains(where: { KeepList.touches(low, $0) }) { return "密钥要留在电脑上" }
        if Self.appFolders.contains(low) { return "应用启动时要读，可以搬里面的子文件夹" }
        if let refusal = Self.byName(low) { return refusal }

        guard let kind = FileKind.of(path) else { return "已经不在了" }
        if kind == .link { return "已经是链接" }
        if Links.parentLink(path) != nil { return "上层文件夹是链接" }
        if kind == .other { return "不是文件或文件夹" }
        if kind == .file, rel.hasPrefix("."), !rel.contains("/") { return "配置文件要留在电脑上" }

        var here = stat(), home = stat()
        guard lstat(path, &here) == 0, stat(Paths.home, &home) == 0, here.st_dev == home.st_dev else { return "这里是另一块盘" }
        if (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true { return "在 iCloud 云盘里" }
        if isUsedByLaunchItem(path) { return "自启任务要用" }
        return nil
    }

    private static func byName(_ rel: String) -> String? {
        for part in rel.split(separator: "/") {
            if part.hasSuffix(".photoslibrary") || part.hasSuffix(".musiclibrary") || part.hasSuffix(".tvlibrary") { return "图库要在应用里换位置" }
            if part.hasSuffix(".app") { return "应用要留在电脑上" }
        }
        return rel.hasPrefix("applications/") ? "应用要留在电脑上" : nil
    }

    // MARK: 自启任务

    func isUsedByLaunchItem(_ path: String) -> Bool {
        let short = "~" + path.dropFirst(Paths.home.count)
        return launchStrings.contains { s in
            [path, short, "$HOME" + short.dropFirst()].contains { Self.mentions(s, $0) }
        }
    }

    /// 参数里可能是整条命令，所以找路径出现在哪，后面紧跟着别的字的不算
    static func mentions(_ text: String, _ path: String) -> Bool {
        var rest = text[...]
        while let r = rest.range(of: path, options: .caseInsensitive) {
            guard r.upperBound < text.endIndex else { return true }
            if "/ '\";:&|)\n\t".contains(text[r.upperBound]) { return true }
            rest = text[r.upperBound...]
        }
        return false
    }

    static func launchItems() -> [String] {
        [Paths.home + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"].flatMap { dir in
            Links.children(dir).filter { $0.name.hasSuffix(".plist") }.flatMap { file -> [String] in
                guard let data = FileManager.default.contents(atPath: dir + "/" + file.name),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [] }
                return strings(plist)
            }
        }
    }

    private static func strings(_ value: Any) -> [String] {
        switch value {
        case let s as String: return [s]
        case let a as [Any]: return a.flatMap(strings)
        case let d as [String: Any]: return d.flatMap { [$0.key] + strings($0.value) }
        default: return []
        }
    }
}
