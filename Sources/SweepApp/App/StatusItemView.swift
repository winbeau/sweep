import AppKit

/// 自绘的状态栏图标。不用按钮自带的图片，避免系统高亮和图标叠出重影。
final class StatusItemView: NSView {
    private static let icon: NSImage = {
        if let url = Bundle.module.url(forResource: "menubar-broom", withExtension: "png"),
           let image = NSImage(contentsOf: url) { return image }
        return NSImage(systemSymbolName: "internaldrive", accessibilityDescription: "Sweep") ?? NSImage()
    }()

    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.height - 4, 18)
        let r = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        Self.icon.draw(in: r)
        NSColor.labelColor.set()
        r.fill(using: .sourceAtop)
    }

    /// 点击交给下面的状态栏按钮
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
