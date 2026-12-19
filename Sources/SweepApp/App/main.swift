import AppKit
import SweepCore

// 演示模式不读写本机数据，可以和正式的并存
if !Demo.isOn && !SingleInstance.acquire() { exit(0) }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
