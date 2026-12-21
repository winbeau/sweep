import AppKit
import Darwin
import SweepCore

/// 保证同一时间只有一个 Sweep。LaunchAgent、双击打开、不同位置的副本都算。
enum SingleInstance {
    /// 0.1 的锁在临时目录，和现在的不是同一个文件，两个版本互相看不见，所以要单独处理
    private static var legacyLock: String { NSTemporaryDirectory() + "com.sweep.menubar.lock" }

    /// false 表示已经有同版本在运行，自己该退出
    static func acquire() -> Bool {
        // 换了家目录的是测试，不和正在用的那个抢，更不能把它当旧版关掉
        if ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil { return true }
        mkdir(Paths.support, 0o755)
        guard lock(Paths.support + "/app.lock") else { return false }
        LoginItem.migrate()
        if !lock(legacyLock) {
            retireLegacy()
            _ = lock(legacyLock)   // 占住它，旧版再被拉起时会自己退出
        }
        return true
    }

    /// 拿到就一直不关，进程结束时系统自动释放
    private static func lock(_ path: String) -> Bool {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return true }   // 锁文件建不了时不拦着用
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
        close(fd)
        return false
    }

    /// 停掉 0.1。它的自启任务会在退出后立刻重启，要先从 launchd 里撤掉。
    private static func retireLegacy() {
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] != LoginItem.label {
            LoginItem.launchctl("remove", LoginItem.label)
        }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: LoginItem.label)
            .filter { $0.processIdentifier != getpid() }
        others.forEach { $0.terminate() }
        for _ in 0..<30 where others.contains(where: { kill($0.processIdentifier, 0) == 0 }) { usleep(100_000) }
    }
}
