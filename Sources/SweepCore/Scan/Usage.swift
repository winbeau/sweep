import Darwin
import Foundation

/// 此刻哪些东西正在被用。编译到一半、开发服务器开着、程序就是从缓存目录里启动的，这时删都会出错。
/// 只看本用户的进程，看完就丢，不记录也不外传。
public struct Usage: Sendable {
    struct Running: Sendable {
        let name: String
        let cwd: String
        /// 可执行文件和绝对路径形式的参数
        let files: [String]
        var pid: pid_t = 0
    }

    let running: [Running]

    public static func now() -> Usage {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        return Usage(running: pids.prefix(max(0, count)).compactMap { describe($0, &buffer) })
    }

    /// 这一项现在能不能动
    public func isBusy(_ target: CleanupTarget, path: String) -> Bool {
        if let app = target.requiresQuit, Sizing.isRunning(bundleID: app) { return true }
        guard target.tier == .reclaimable || target.tier == .refetch else { return false }
        let inside = path + "/"
        if running.contains(where: { $0.files.contains { $0.hasPrefix(inside) } }) { return true }
        if let tools = Self.cacheTools[target.id], running.contains(where: { tools.contains($0.name) }) { return true }
        guard let kind = target.kind else { return false }
        if kind == .rust, Self.isCargoLocked(path) { return true }
        if kind == .android { return Self.isUsedByEmulator(path) }
        let project = kind.project(of: path)
        return running.contains { kind.isTool($0.name) && Self.works(in: project, $0.cwd) }
    }

    /// 哪个程序停在这个位置里，或者是从里面启动的
    func program(in path: String) -> String? {
        running.first { r in !OpenFiles.isWatcher(r.name) && ([r.cwd] + r.files).contains { $0 == path || $0.hasPrefix(path + "/") } }
            .map { $0.name.isEmpty ? "有程序" : $0.name }
    }

    /// 正在下载、编译的工具会边用边写这些缓存
    private static let cacheTools: [String: Set<String>] = [
        "cargo-registry": ["cargo", "rustc"], "go-build": ["go"],
        "swiftpm-cache": ["swift-build", "swift-test", "swift-run", "swift-package"]
    ]

    /// worktree 是单独的工作目录，在里面编译不算占用主仓库
    private static func works(in project: String, _ cwd: String) -> Bool {
        guard cwd == project || cwd.hasPrefix(project + "/") else { return false }
        return !cwd.dropFirst(project.count).contains("/.claude/worktrees/")
    }

    /// cargo 编译期间会锁住产物目录里的锁文件，从别的目录启动的也能认出来
    static func isCargoLocked(_ profile: String) -> Bool {
        for name in [".cargo-lock", ".cargo-build-lock", ".cargo-artifact-lock"] {
            let fd = open(profile + "/" + name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            if flock(fd, LOCK_SH | LOCK_NB) != 0 { return true }
            flock(fd, LOCK_UN)
        }
        return false
    }

    /// 有虚拟设备是用这份系统镜像建的
    static func isUsedByEmulator(_ image: String) -> Bool {
        let root = Paths.expand("~/.android/avd")
        guard let range = image.range(of: "/system-images/"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return false }
        let wanted = "system-images/" + image[range.upperBound...] + "/"
        return names.contains { name in
            name.hasSuffix(".avd")
                && (try? String(contentsOfFile: root + "/" + name + "/config.ini", encoding: .utf8))?.contains(wanted) == true
        }
    }

    // MARK: 读进程信息

    private static func describe(_ pid: pid_t, _ buffer: inout [UInt8]) -> Running? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }   // 别的用户的进程读不到
        let cwd = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { text($0) }
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        let exe = length > 0 ? String(decoding: path.prefix(Int(length)), as: UTF8.self) : ""
        // 虚拟环境里的 python 是符号链接，真实路径看不出来，要看启动时用的路径
        let files = [exe] + arguments(pid, &buffer).filter { $0.hasPrefix("/") }
        return Running(name: (exe as NSString).lastPathComponent, cwd: cwd, files: files, pid: pid)
    }

    /// 启动路径和前面若干个参数。排在后面的环境变量不读。
    private static func arguments(_ pid: pid_t, _ buffer: inout [UInt8]) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        let parts = buffer[4..<size].split(separator: 0, maxSplits: min(argc, 48) + 1, omittingEmptySubsequences: true)
        return parts.prefix(min(argc, 48) + 1).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func text(_ raw: UnsafeRawBufferPointer) -> String {
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
}
