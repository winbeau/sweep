import AppKit
import Darwin

/// 让占着某些文件夹的应用退出，搬完再打开。
/// 先正常请它退出，给它存东西的时间；没反应再强制结束。只动本用户的进程，不动系统的和自己。
public enum AppQuit {
    public struct Target: Hashable, Sendable {
        public let pid: pid_t
        /// 显示用，应用取应用名，命令行程序取程序名
        public let name: String
        /// 属于哪个应用，命令行程序是 nil
        public let bundle: String?
        public init(pid: pid_t, name: String, bundle: String?) { self.pid = pid; self.name = name; self.bundle = bundle }
    }

    /// 要让这些位置空出来，得退出谁
    public static func targets(_ paths: [String]) -> [Target] {
        targets(paths, usage: .now(), files: OpenFiles.read(.live))
    }

    static func targets(_ paths: [String], usage: Usage, files: OpenFiles?) -> [Target] {
        func inside(_ p: String) -> Bool { paths.contains { p == $0 || p.hasPrefix($0 + "/") } }
        let owners = paths.compactMap(MoveGuard.relative)
        var pids = Set((files?.entries ?? []).filter { inside($0.path) && !OpenFiles.isWatcher($0.command) }.map(\.pid))
        for r in usage.running {
            if ([r.cwd] + r.files).contains(where: inside) || owners.contains(where: { AppData.matches($0, r) }), !OpenFiles.isWatcher(r.name) { pids.insert(r.pid) }
        }
        let own = getpid()
        return usage.running.filter { pids.contains($0.pid) && $0.pid > 1 && $0.pid != own }.compactMap { r in
            guard let program = r.files.first, !program.isEmpty, !isSystem(program) else { return nil }
            let bundle = outerApp(program)
            return Target(pid: r.pid, name: bundle.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") } ?? r.name, bundle: bundle)
        }
    }

    /// 显示用的名字：同一个应用的主程序和命令行只差大小写，说一次就够
    public static func names(_ all: [Target]) -> [String] {
        var seen = Set<String>()
        return all.sorted { ($0.name.lowercased(), $0.name) < ($1.name.lowercased(), $1.name) }.map(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    /// /Applications/A.app/Contents/…/Helper.app/… → /Applications/A.app
    /// 只认装在「应用程序」里的：Homebrew 的 Python 外面也套着一层 .app，但它跑的是用户的脚本和服务，关了没法替用户重新打开
    static func outerApp(_ program: String) -> String? {
        guard ["/Applications/", Paths.home + "/Applications/"].contains(where: program.hasPrefix), let r = program.range(of: ".app/") else { return nil }
        return String(program[..<r.lowerBound]) + ".app"
    }

    /// 系统组件不能关。终端里的 shell 不算，它只是停在那个文件夹里
    static func isSystem(_ program: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { program.hasPrefix($0) }
    }

    /// 返回还没退出的名字，空的表示都退了
    /// - Parameter patience: 正常退出等几秒
    public static func quit(_ paths: [String], patience: Double = 8) -> [String] {
        var bundles = Set<String>()
        // 主程序会把子进程重新拉起来，所以每一轮都先关应用，再收拾剩下的，再看一遍
        for round in 0..<3 {
            let now = targets(paths)
            if now.isEmpty { return [] }
            bundles.formUnion(now.compactMap(\.bundle))
            let apps = NSWorkspace.shared.runningApplications.filter { a in a.bundleURL.map { bundles.contains($0.path) } ?? false }
            if round == 0 { apps.forEach { $0.terminate() } } else { apps.forEach { $0.forceTerminate() } }
            wait(round == 0 ? patience : 3) { apps.allSatisfy(\.isTerminated) }
            apps.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
            wait(3) { apps.allSatisfy(\.isTerminated) }

            let rest = targets(paths).filter { !isShell($0) }
            rest.forEach { kill($0.pid, SIGTERM) }
            wait(2) { rest.allSatisfy { !isAlive($0.pid) } }
            rest.filter { isAlive($0.pid) }.forEach { kill($0.pid, SIGKILL) }
            wait(1) { rest.allSatisfy { !isAlive($0.pid) } }
        }
        return Array(Set(targets(paths).map(\.name))).sorted()
    }

    /// 停在这个文件夹里的终端。交互式 shell 不理会 SIGTERM，关掉又会丢掉用户的窗口，留给用户自己退出
    private static func isShell(_ t: Target) -> Bool { t.bundle == nil && ["zsh", "bash", "sh", "fish", "login", "tmux"].contains(t.name) }

    /// 搬完把应用打开，放在后台，不抢焦点
    @MainActor
    public static func reopen(_ bundles: [String]) {
        for b in Set(bundles) where FileManager.default.fileExists(atPath: b) {
            let how = NSWorkspace.OpenConfiguration()
            how.activates = false
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: b), configuration: how)
        }
    }

    private static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    private static func wait(_ seconds: Double, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { usleep(100_000) }
    }
}
