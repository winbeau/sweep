import SweepCore
import SwiftUI

enum Mark {
    case on, off, mixed, locked, open, drive

    init(_ selected: Bool?) { self = selected == nil ? .mixed : selected! ? .on : .off }

    var symbol: String {
        switch self {
        case .on: return "checkmark.square.fill"
        case .off: return "square"
        case .mixed: return "minus.square.fill"
        case .locked: return "lock.fill"
        case .open: return "folder"
        case .drive: return "externaldrive"
        }
    }
    var isSelected: Bool { self == .on || self == .mixed }
}

/// 列表的一行，样子和系统菜单里的一致：方形勾选框、悬停时一块圆角底色
struct Row: View {
    @Environment(Store.self) private var store
    let mark: Mark
    let title: String
    var note: String?
    /// 说明前面的几个字，强调时用强调色
    var tag: (text: String, strong: Bool)?
    let bytes: Int64
    var path: String?
    var indent: CGFloat = 0
    var expanded: Binding<Bool>?
    /// 进到下一层看具体文件
    var push: (() -> Void)?
    /// 打开这个文件看看
    var preview: (() -> Void)?
    var help: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: mark.symbol)
                        .font(.system(size: mark == .locked ? 11 : mark == .open || mark == .drive ? 12 : 15))
                        .symbolRenderingMode(mark.isSelected ? .palette : .monochrome)
                        .foregroundStyle(mark.isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary), Color.accentColor)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(.system(size: 13)).truncationMode(.middle)
                        if hasNote { noteText.font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                    .lineLimit(1)
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .accessibilityAddTraits(mark.isSelected ? .isSelected : [])
            .layoutPriority(1)   // 说明文字优先占位，大小那列够宽就行
            if let expanded {
                accessory("chevron.right", expanded.wrappedValue ? L("收起") : L("展开"), turned: expanded.wrappedValue) {
                    withAnimation(.snappy(duration: 0.2)) { expanded.wrappedValue.toggle() }
                }
            }
            if let push { accessory("chevron.right", L("查看文件"), action: push) }
            if let preview { accessory("eye", L("打开"), action: preview).opacity(hovering ? 1 : 0) }
            Button(action: action) {
                Text(L(Fmt.bytes(bytes))).font(.system(size: 13)).monospacedDigit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing).contentShape(Rectangle())
            }
            .frame(minWidth: 76)
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(mark != .locked)
        .padding(.leading, 7 + indent).padding(.trailing, 8)
        .frame(height: hasNote ? Self.tall : 28)
        .background(.primary.opacity(hovering && mark != .locked ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 8)
        .onHover { hovering = $0 }
        .contextMenu {
            if let preview { Button(L("打开"), action: preview) }
            if let path { Button(L("在访达中显示")) { store.reveal(path) } }
        }
        .help(help ?? path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "")
    }

    static let tall: CGFloat = 38
    private var hasNote: Bool { tag != nil || note?.isEmpty == false }

    private var noteText: Text {
        let rest = Text(L(note ?? ""))
        guard let tag else { return rest }
        let head = tag.strong ? Text(L(tag.text)).foregroundStyle(Color.accentColor).fontWeight(.medium) : Text(L(tag.text))
        return note?.isEmpty == false ? Text("\(head)  \(rest)") : head
    }

    private func accessory(_ symbol: String, _ label: String, turned: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbol == "eye" ? 11 : 9, weight: .bold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(turned ? 90 : 0))
                .frame(width: 24).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .help(label).accessibilityLabel(label)
    }
}

/// 按比例分段的细条
struct SegmentBar: View {
    let parts: [(bytes: Int64, style: AnyShapeStyle)]

    var body: some View {
        GeometryReader { geo in
            let shown = parts.filter { $0.bytes > 0 }
            let total = CGFloat(max(1, shown.reduce(0) { $0 + $1.bytes }))
            let room = geo.size.width - CGFloat(max(0, shown.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(shown.indices, id: \.self) { i in
                    Rectangle().fill(shown[i].style).frame(width: max(3, room * CGFloat(shown[i].bytes) / total))
                }
            }
        }
        .frame(height: 6).clipShape(Capsule()).accessibilityHidden(true)
    }
}

/// 还没读到内容时的占位条，缓慢明暗变化
struct Placeholder: View {
    let width: CGFloat
    var height: CGFloat = 11
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let bar = RoundedRectangle(cornerRadius: min(4, height / 2), style: .continuous).fill(.primary.opacity(0.2))
            .frame(width: width, height: height)
        if still { bar } else {
            bar.phaseAnimator([1.0, 0.5]) { view, opacity in view.opacity(opacity) } animation: { _ in .easeInOut(duration: 0.75) }
        }
    }
}

/// 列表的占位，行高和真的一样，内容出来时位置不会跳
struct LoadingRows: View {
    var count = 6
    var height: CGFloat = 28
    private static let widths: [CGFloat] = [118, 92, 136, 104, 84, 126]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                HStack(spacing: 11) {
                    Placeholder(width: 14, height: 14)
                    VStack(alignment: .leading, spacing: 5) {
                        Placeholder(width: Self.widths[i % 6])
                        if height > 30 { Placeholder(width: Self.widths[(i + 2) % 6] * 0.7, height: 8) }
                    }
                    Spacer()
                    Placeholder(width: 46)
                }
                .frame(height: height)
            }
        }
        .padding(.horizontal, PanelMetrics.inset + 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("正在读取"))
    }
}

/// 底部一行在读取时的样子
struct LoadingAction: View {
    let title: String
    let detail: String

    var body: some View {
        ActionRow(title: title, detail: detail) {
            ProgressView().controlSize(.small).frame(width: PanelMetrics.actionHeight).glassCapsule(height: PanelMetrics.actionHeight)
        }
    }
}
