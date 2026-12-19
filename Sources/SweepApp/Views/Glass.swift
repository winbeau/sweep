import AppKit
import SwiftUI

enum PanelMetrics {
    static let size = NSSize(width: 372, height: 600)
    /// 窗口比面板大一圈，给玻璃的投影留地方
    static let shadowMargin: CGFloat = 28
    static let corner: CGFloat = 26
    static let gutter: CGFloat = 16
}

/// 面板底板：macOS 26 起用系统的 Liquid Glass，更早的系统退回毛玻璃。
/// 整块面板只有这一层大玻璃，里面的内容用普通填充，避免玻璃叠玻璃又糊又费 GPU。
@MainActor
func glassPanel(content: some View) -> NSView {
    let margin = PanelMetrics.shadowMargin
    let panel = glassSurface(content)
    let root = NSView(frame: panel.frame.insetBy(dx: -margin, dy: -margin))
    root.setBoundsOrigin(NSPoint(x: -margin, y: -margin))
    root.addSubview(panel)
    return root
}

@MainActor
private func glassSurface(_ content: some View) -> NSView {
    let host = NSHostingView(rootView: content)
    host.sizingOptions = []
    host.frame = NSRect(origin: .zero, size: PanelMetrics.size)
    if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView(frame: host.frame)
        glass.cornerRadius = PanelMetrics.corner
        glass.contentView = host
        return glass
    }
    let blur = NSVisualEffectView(frame: host.frame)
    blur.material = .popover
    blur.blendingMode = .behindWindow
    blur.state = .active
    blur.wantsLayer = true
    blur.layer?.cornerRadius = PanelMetrics.corner
    blur.layer?.cornerCurve = .continuous
    blur.layer?.masksToBounds = true
    host.autoresizingMask = [.width, .height]
    blur.addSubview(host)
    return blur
}

extension View {
    /// 悬浮在列表之上的控件条
    @ViewBuilder
    func floatingGlass(corner: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.thickMaterial, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.08)))
        }
    }

    /// 主按钮：一屏只有一个
    func primaryButton(_ tint: Color = .accentColor) -> some View {
        buttonStyle(PrimaryButtonStyle(tint: tint))
    }

    @ViewBuilder
    func quietButton() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }

    /// 内容分块：一层很淡的填充，不用玻璃
    func card() -> some View {
        background(Color.gray.opacity(0.11), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct PrimaryButtonStyle: ButtonStyle {
    let tint: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(enabled ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .contentShape(Capsule())
        if #available(macOS 26.0, *) {
            label.glassEffect(enabled ? .regular.tint(tint).interactive() : .regular, in: .capsule)
        } else {
            label.background(enabled ? AnyShapeStyle(tint) : AnyShapeStyle(.quaternary), in: Capsule())
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}
