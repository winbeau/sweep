#if DEBUG
import AppKit
import SweepCore
import SwiftUI

/// SWEEP_DEMO=1 SWEEP_SHOTS=<目录> SWEEP_WALLPAPER=<图片>：把面板的各个状态截成 PNG 然后退出。
/// 玻璃效果要由窗口服务器合成，离屏渲染出不来，所以在自己的壁纸窗口上截自己的窗口，
/// 既不需要录屏权限，也不会拍到桌面上的任何东西。由 scripts/make-shots.sh 调用。
/// 加上 SWEEP_FRAMES=1 则按脚本走一遍操作，连续存帧，用来合成动图。
@MainActor
enum DemoShots {
    static let directory = ProcessInfo.processInfo.environment["SWEEP_SHOTS"]
    private static let margin: CGFloat = 12

    static func run(panel: NSPanel, store: Store) {
        guard let directory else { return }
        let frame = panel.frame.insetBy(dx: -margin, dy: -margin)
        let backdrop = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.level = NSWindow.Level(rawValue: panel.level.rawValue - 1)
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.contentsGravity = .resizeAspectFill
        view.layer?.contents = ProcessInfo.processInfo.environment["SWEEP_WALLPAPER"].flatMap(NSImage.init(contentsOfFile:))
        backdrop.contentView = view
        backdrop.orderFront(nil)
        panel.orderFront(nil)

        let windows = [panel.windowNumber, backdrop.windowNumber]
        if ProcessInfo.processInfo.environment["SWEEP_FRAMES"] == "1" {
            record(panel, windows, store: store, to: directory)
            return
        }
        let states: [(String, () -> Void)] = [
            ("clean", { store.page = .clean }),
            ("confirm", { store.askClean() }),
            ("wechat", { store.cancelClean(); store.page = .wechat; store.wechatChoice = WeChatChoice(categories: [.cache, .thumb, .hd, .video], age: .halfYear) }),
            ("wechat-files", { store.browse(.wechat(.file, .any), title: WeChatCategory.file.title) }),
            ("wechat-quit", { store.demoWeChatRunning = true; store.browser?.selectSuggested(); store.browser?.clean(store) }),
            ("files", { store.cancelQuit(); store.demoWeChatRunning = false; store.browser = nil; store.page = .files; store.documents.selectSuggested() }),
            ("disks", { store.page = .disks }),
            ("disks-choose", { store.disks.choose() }),
            ("disks-confirm", {
                if let one = store.disks.allCandidates.first(where: \.isPrivate), !store.disks.selection.contains(one.id) { store.disks.toggle(one) }
                store.disks.askMove()
            }),
            ("disks-moving", { store.disks.back(); store.disks.demoWork(Demo.moving(0.62)) }),
            ("disks-format", { store.disks.demoWork(nil); store.disks.openFormat(store.disks.disks![1]); store.disks.typedName = "SHARE" }),
            ("disks-refused", { store.disks.openFormat(store.disks.disks![0]) }),
            ("disks-keep", { store.disks.back(); store.disks.openKeep() }),
            ("settings", { store.disks.back(); store.showSettings = true })
        ]
        Task {
            for scheme in ["light", "dark"] {
                NSApp.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
                store.showSettings = false
                for (name, enter) in states {
                    enter()
                    try? await Task.sleep(for: .milliseconds(500))
                    for _ in 0..<10 {   // 失焦的玻璃会褪色；焦点可能被别的 App 抢走，等它稳定激活再截
                        let wasKey = panel.isKeyWindow
                        panel.makeKey()
                        try? await Task.sleep(for: .milliseconds(350))
                        if wasKey && panel.isKeyWindow { break }
                    }
                    capture(windows, to: "\(directory)/\(name)-\(scheme).png")
                }
            }
            NSApp.terminate(nil)
        }
    }

    private static func record(_ panel: NSPanel, _ windows: [Int], store: Store, to directory: String) {
        NSApp.appearance = NSAppearance(named: .aqua)
        let skip = store.items.first { $0.target.id == "xcode-derived" }
        let script: [(Double, () -> Void)] = [
            (1.6, { if let skip { store.toggle(skip) } }),
            (1.0, { if let skip { store.toggle(skip) } }),
            (1.2, { store.askClean() }),
            (1.6, { store.confirmClean() }),
            (4.4, { withAnimation(.snappy(duration: 0.22)) { store.page = .wechat } }),
            (1.2, { store.toggle(WeChatCategory.video) }),
            (1.2, { store.wechatChoice.age = .halfYear }),
            (1.4, { store.cleanWeChat() }),
            (1.8, { store.browse(.wechat(.file, .any), title: WeChatCategory.file.title) }),
            (2.2, { store.browser = nil; store.page = .files }),
            (1.8, { store.documents.selectSuggested() }),
            (1.2, { store.documents.clean(store) }),
            (2.0, { NSApp.terminate(nil) })
        ]
        Task {
            for (delay, step) in script {
                try? await Task.sleep(for: .seconds(delay))
                step()
                panel.makeKey()
            }
        }
        let start = Date()
        var frame = 0
        Timer.scheduledTimer(withTimeInterval: 1 / 15, repeats: true) { _ in
            MainActor.assumeIsolated {
                // 截一帧的耗时不固定，按真实时间编号，合成时速度才对
                let index = Int(Date().timeIntervalSince(start) * 15)
                guard index >= frame else { return }
                frame = index + 1
                if !panel.isKeyWindow { panel.makeKey() }
                capture(windows, to: String(format: "%@/%04d.png", directory, index))
            }
        }
    }

    private typealias CaptureFn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?

    private static func capture(_ windows: [Int], to path: String) {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return }
        let create = unsafeBitCast(symbol, to: CaptureFn.self)
        var ids = windows.map { UnsafeRawPointer(bitPattern: $0) }
        guard let array = CFArrayCreate(nil, &ids, ids.count, nil),
              let image = create(.null, array, 0)?.takeRetainedValue(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { print("截图失败：\(path)"); return }
        try? data.write(to: URL(fileURLWithPath: path))
    }
}
#endif
