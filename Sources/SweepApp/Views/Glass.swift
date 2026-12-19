import AppKit
import SwiftUI

enum PanelMetrics {
    static let width: CGFloat = 340
    static let maxHeight: CGFloat = 600
    /// 窗口比内容大一圈，给玻璃的投影留地方
    static let shadowMargin: CGFloat = 28
    static let windowSize = NSSize(width: width + shadowMargin * 2, height: maxHeight + shadowMargin * 2)

    /// 玻璃块之间的间距
    static let gap: CGFloat = 8
    static let barHeight: CGFloat = 36
    static let actionHeight: CGFloat = 46
    static let corner: CGFloat = 24
    static let inset: CGFloat = 16
}

/// 面板没有底板，由几块分开的玻璃组成，和控制中心一样直接浮在桌面上。
/// 规则：玻璃只用在这一层，玻璃里面的东西只用普通填充，不再叠第二层玻璃。
extension View {
    /// 多块玻璃放进同一个容器，一次合成，靠近时边缘才会正确融合
    @ViewBuilder
    func glassGroup() -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 4) { self }
        } else {
            self
        }
    }

    @ViewBuilder
    func glass(corner: CGFloat = PanelMetrics.corner, veil: Double = 0) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        if #available(macOS 26.0, *) {
            clipShape(shape).glassEffect(.regular.tint(veil > 0 ? Color(nsColor: .windowBackgroundColor).opacity(veil) : nil), in: shape)
        } else {
            clipShape(shape).background(Blur(corner: corner)).shadow(color: .black.opacity(0.2), radius: 12, y: 5)
        }
    }

    /// 列表那块玻璃字多，加一点底色压住壁纸，保证看得清
    func readableGlass() -> some View { glass(veil: 0.28) }

    func glassCapsule(height: CGFloat) -> some View {
        frame(height: height).glass(corner: height / 2)
    }
}

/// 单独浮着的玻璃按钮
struct GlassButtonStyle: ButtonStyle {
    var tint: Color?
    var height = PanelMetrics.actionHeight
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(!enabled ? AnyShapeStyle(.tertiary) : tint == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
            .frame(minWidth: height, minHeight: height, maxHeight: height)
            .contentShape(Capsule())
        if #available(macOS 26.0, *) {
            label.glassEffect(.regular.tint(enabled ? tint : nil).interactive(enabled), in: .capsule)
        } else {
            label.background {
                if let tint, enabled { Capsule().fill(tint) } else { Blur(corner: height / 2) }
            }
            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// 玻璃块里面的小按钮，用填充，不用玻璃
struct InlineButtonStyle: ButtonStyle {
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(destructive ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10).frame(height: 24)
            .background(destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary.opacity(configuration.isPressed ? 0.18 : 0.1)),
                        in: Capsule())
            .contentShape(Capsule())
    }
}

/// macOS 26 之前的替代材质
private struct Blur: NSViewRepresentable {
    let corner: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        let side = corner * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: corner, left: corner, bottom: corner, right: corner)
        mask.resizingMode = .stretch
        v.maskImage = mask
        return v
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
