import AppKit
import Darwin
import SweepCore

// 单实例锁：避免 LaunchAgent 和 LaunchServices 各起一个。演示模式可以和正式的并存。
if !Demo.isOn {
    mkdir(Paths.support, 0o755)
    let fd = open(Paths.support + "/app.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    if fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) != 0 { exit(0) }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
