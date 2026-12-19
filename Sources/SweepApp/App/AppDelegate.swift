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
    private var statusItem: NSStatusItem!
    private var panel: SweepPanel?
    private let store = Store()
    private var clickMonitor: Any?
    private var hiddenAt = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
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

    private func makePanel() -> SweepPanel {
        let content = glassPanel(content: PanelView().environment(store))
        let p = SweepPanel(contentRect: NSRect(origin: .zero, size: content.frame.size),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false   // 玻璃自带投影；窗口投影会在圆角外露出方形边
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
        guard let button = statusItem.button, let window = button.window else { return }
        let p = panel ?? makePanel()
        panel = p
        store.panelWillShow()

        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let size = PanelMetrics.size
        var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - size.height - 6)
        if let area = (window.screen ?? NSScreen.main)?.visibleFrame {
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
        if store.cleanState == .confirming { store.cancelClean() }
        else if store.showSettings { store.showSettings = false }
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
