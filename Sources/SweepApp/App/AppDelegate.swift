import AppKit
import SweepCore
import SwiftUI

final class SweepPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }   // Esc
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var panel: SweepPanel?
    private let store = Store()
    private var clickMonitor: Any?
    private var hiddenAt = Date.distantPast
    /// 面板正透明着预热，对用户来说还没打开
    private var warming = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Language.isEnglish = Language.chosen.resolvesToEnglish
        NSApp.mainMenu = Self.editMenu()
        if !Demo.isOn { ExternalMounts.start(); store.disks.start() }
        store.disks.presentPanel = { [weak self] in self?.show() }
        // 截图时不放图标，免得菜单栏上多出一把扫帚
        if !isPinned { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        if let button = statusItem?.button {
            button.title = ""
            button.image = nil
            button.isBordered = false
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel(L("Sweep 磁盘清理"))
            let icon = StatusItemView(frame: button.bounds)
            icon.autoresizingMask = [.width, .height]
            button.addSubview(icon)
        }
        if ProcessInfo.processInfo.environment["SWEEP_OPEN"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.show() }
        } else {
            DispatchQueue.main.async { self.warmUp() }
        }
    }

    /// 菜单本身看不见，但没有它，输入框里的 ⌘V、⌘C 不起作用
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: L("编辑"))
        edit.addItem(withTitle: L("撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "")
        main.addItem(withTitle: L("编辑"), action: nil, keyEquivalent: "").submenu = edit
        return main
    }

    private func makePanel() -> SweepPanel {
        let content = NSHostingView(rootView: PanelView { [weak self] in self?.hide() }.environment(store))
        content.sizingOptions = []
        content.frame = NSRect(origin: .zero, size: PanelMetrics.windowSize)
        let p = SweepPanel(contentRect: content.frame,
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false   // 玻璃自带投影；窗口投影会在圆角外露出方形边
        p.ignoresMouseEvents = false   // 玻璃之间是透明的，不让点击漏到后面的窗口
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.animationBehavior = .none   // 和系统菜单一样，点了就在
        p.title = "Sweep"
        p.delegate = self
        p.onCancel = { [weak self] in self?.cancel() }
        p.contentView = content
        return p
    }

    /// 启动后先把面板搭好、透明地画一遍，第一次点击就不用等
    private func warmUp() {
        guard panel == nil else { return }
        let p = makePanel()
        panel = p
        warming = true
        p.alphaValue = 0
        p.ignoresMouseEvents = true
        p.orderFrontRegardless()
        p.displayIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard warming else { return }   // 这期间已经被点开了
            p.orderOut(nil)
            endWarmUp(p)
        }
    }

    private func endWarmUp(_ p: SweepPanel) {
        warming = false
        p.alphaValue = 1
        p.ignoresMouseEvents = false
    }

    // MARK: 右键菜单

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, key: String = "", to m: NSMenu) -> NSMenuItem {
            let item = m.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }
        _ = add(L("打开 Sweep"), #selector(openPanel), to: menu)
        _ = add(L("设置…"), #selector(openSettings), key: ",", to: menu)
        menu.addItem(.separator())
        let languages = NSMenu()
        for (language, title) in [(Language.chinese, "中文"), (.english, "English"), (.system, L("跟随系统"))] {
            let item = add(title, #selector(pickLanguage), to: languages)
            item.representedObject = language.rawValue
            item.state = store.language == language ? .on : .off
        }
        menu.addItem(withTitle: L("语言"), action: nil, keyEquivalent: "").submenu = languages
        menu.addItem(.separator())
        _ = add(L("退出 Sweep"), #selector(quit), key: "q", to: menu)
        return menu
    }

    @objc private func openPanel() { if panel?.isVisible != true || warming { show() } }

    @objc private func openSettings() {
        openPanel()
        store.browser = nil
        store.showSettings = true   // 打开面板会先回到首页，所以放在后面
    }

    @objc private func pickLanguage(_ item: NSMenuItem) {
        guard let language = (item.representedObject as? String).flatMap(Language.init) else { return }
        store.setLanguage(language)
        NSApplication.shared.mainMenu = Self.editMenu()
        statusItem?.button?.setAccessibilityLabel(L("Sweep 磁盘清理"))
    }

    @objc private func quit() { store.quit() }

    @objc private func toggle() {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp || event.modifierFlags.contains(.control), let button = statusItem?.button {
            hide()
            contextMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button)
            return
        }
        if panel?.isVisible == true, !warming { hide(); return }
        // 点图标时面板先因失焦关掉，紧接着的这次点击不该把它又打开
        guard Date().timeIntervalSince(hiddenAt) > 0.25 else { return }
        show()
    }

    private func show() {
        let p = panel ?? makePanel()
        panel = p
        if warming { endWarmUp(p) }
        store.panelWillShow()

        let window = statusItem?.button?.window
        let screen = (window?.screen ?? NSScreen.main)?.visibleFrame
        let anchor = statusItem?.button.flatMap { b in window?.convertToScreen(b.convert(b.bounds, to: nil)) }
            ?? NSRect(x: screen?.maxX ?? 0, y: screen?.maxY ?? 0, width: 0, height: 0)
        let size = NSSize(width: PanelMetrics.width, height: PanelMetrics.maxHeight)
        var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - size.height - 6)
        if let area = screen {
            origin.x = min(max(origin.x, area.minX + 8), area.maxX - size.width - 8)
            origin.y = max(origin.y, area.minY + 8)
        }
        p.setFrameOrigin(NSPoint(x: origin.x - PanelMetrics.shadowMargin, y: origin.y - PanelMetrics.shadowMargin))
        p.makeKeyAndOrderFront(nil)
        // 先让画面出来，再去读磁盘，免得扫描线程和第一帧抢 CPU
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
            if p.isVisible { store.panelDidShow() }
        }
        #if DEBUG
        DemoShots.run(panel: p, store: store)
        #endif

        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in self?.hide() }
            }
        }
    }

    private func cancel() {
        if store.quitStep == .asking { store.cancelQuit() }
        else if store.cleanState == .confirming { store.cancelClean() }
        else if store.showSettings { store.showSettings = false }
        else if store.browser != nil { store.browser = nil }
        else if store.page == .disks, store.disks.back() {}
        else { hide() }
    }

    /// 正在搬文件时先停下、收拾好再退出
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !Demo.isOn, store.disks.isBusy else { return .terminateNow }
        Task { await store.disks.stop(); NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    private func hide() {
        guard !isPinned else { return }
        if panel?.isVisible == true { hiddenAt = Date() }
        panel?.orderOut(nil)
        if let m = clickMonitor { NSEvent.removeMonitor(m) }
        clickMonitor = nil
    }

    /// 截图时不因失焦关掉
    private let isPinned = ProcessInfo.processInfo.environment["SWEEP_SHOTS"] != nil

    func windowDidResignKey(_ notification: Notification) { hide() }
}
