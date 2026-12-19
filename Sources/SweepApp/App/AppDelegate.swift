import AppKit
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.editMenu()
        // 截图时不放图标，免得菜单栏上多出一把扫帚
        if !isPinned { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        if let button = statusItem?.button {
            button.title = ""
            button.image = nil
            button.isBordered = false
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseUp])
            button.setAccessibilityLabel("Sweep 磁盘清理")
            let icon = StatusItemView(frame: button.bounds)
            icon.autoresizingMask = [.width, .height]
            button.addSubview(icon)
        }
        if ProcessInfo.processInfo.environment["SWEEP_OPEN"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.show() }
        }
    }

    /// 菜单本身看不见，但没有它，输入框里的 ⌘V、⌘C 不起作用
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "")
        main.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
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
        p.animationBehavior = .utilityWindow
        p.title = "Sweep"
        p.delegate = self
        p.onCancel = { [weak self] in self?.cancel() }
        p.contentView = content
        return p
    }

    @objc private func toggle() {
        if panel?.isVisible == true { hide(); return }
        // 点图标时面板先因失焦关掉，紧接着的这次点击不该把它又打开
        guard Date().timeIntervalSince(hiddenAt) > 0.25 else { return }
        show()
    }

    private func show() {
        let p = panel ?? makePanel()
        panel = p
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
        else { hide() }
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
