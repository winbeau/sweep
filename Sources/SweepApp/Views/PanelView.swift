import SweepCore
import SwiftUI

struct PanelView: View {
    @Environment(Store.self) private var store

    var body: some View {
        Group {
            if store.showSettings {
                SettingsPage()
            } else {
                VStack(spacing: 12) {
                    Header()
                    Tabs()
                    switch store.page {
                    case .clean: CleanPage()
                    case .wechat: WeChatPage()
                    case .advice: AdvicePage()
                    }
                }
            }
        }
        .padding(.top, 16)
        .frame(width: PanelMetrics.size.width, height: PanelMetrics.size.height, alignment: .top)
        .background { Shortcuts() }
        .environment(\.locale, .panel)
    }
}

/// 一句话说清现在要不要管它，再给数字
private struct Header: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(headline).font(.system(size: 20, weight: .semibold))
                Spacer()
                HStack(spacing: 2) {
                    ScanButton()
                    IconButton(symbol: "gearshape", help: "设置（⌘,）") { store.showSettings = true }
                }
            }
            VStack(spacing: 6) {
                bar
                HStack(spacing: 5) {
                    Text("还剩 \(Fmt.bytes(store.freeBytes))，共 \(Fmt.bytes(store.totalBytes))")
                    Spacer()
                    if store.easyBytes > 0 {
                        Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                        Text("能清 \(Fmt.bytes(store.easyBytes))")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.horizontal, PanelMetrics.gutter)
    }

    private var bar: some View {
            CapacityBar(used: store.totalBytes - store.freeBytes, easy: store.easyBytes,
                        total: store.totalBytes, critical: store.health == .critical)
    }

    private var headline: String {
        if store.totalBytes == 0 { return "正在看磁盘…" }
        switch store.health {
        case .good: return "空间够用"
        case .tight: return store.easyBytes >= 1_000_000_000 ? "有点紧，可以清一清" : "有点紧，挑挑大件"
        case .critical: return "快满了，该清了"
        }
    }
}

private struct ScanButton: View {
    @Environment(Store.self) private var store

    var body: some View {
        if store.scanning {
            ProgressView().controlSize(.small).frame(width: 28, height: 28).help("正在扫描")
        } else {
            IconButton(symbol: "arrow.clockwise", help: scanHelp) { store.rescan() }
        }
    }

    private var scanHelp: String {
        guard let date = store.lastScan else { return "重新扫描（⌘R）" }
        return "重新扫描（⌘R）。上次：" + date.relativeText
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background(.primary.opacity(hovering ? 0.08 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 已用 ▇ 其中现在能清的 ▇ 空闲
private struct CapacityBar: View {
    let used: Int64
    let easy: Int64
    let total: Int64
    let critical: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let unit = total > 0 ? w / CGFloat(total) : 0
            let easyWidth = min(CGFloat(easy), CGFloat(used)) * unit
            HStack(spacing: easyWidth > 0 ? 2 : 0) {
                Rectangle().fill(critical ? Color.red.opacity(0.8) : Color.gray.opacity(0.75))
                    .frame(width: max(0, CGFloat(used) * unit - easyWidth))
                if easyWidth > 0 { Rectangle().fill(Color.accentColor).frame(width: max(3, easyWidth)) }
                Rectangle().fill(Color.gray.opacity(0.25))
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel("磁盘已用 \(Fmt.bytes(used))，其中 \(Fmt.bytes(easy)) 现在就能清")
    }
}

private struct Tabs: View {
    @Environment(Store.self) private var store
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            tab("清理", .clean)
            if store.wechatAccess != .missing || !store.quarantine.isEmpty { tab("微信", .wechat) }
            tab("建议", .advice, count: store.insights.count)
        }
        .padding(3)
        .background(Color.gray.opacity(0.18), in: Capsule())
        .padding(.horizontal, PanelMetrics.gutter)
    }

    private func tab(_ title: String, _ page: Store.Page, count: Int = 0) -> some View {
        let selected = store.page == page
        return Button {
            withAnimation(.snappy(duration: 0.22)) { store.page = page }
        } label: {
            HStack(spacing: 4) {
                Text(title).fontWeight(selected ? .semibold : .regular)
                if count > 0 { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
            }
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, minHeight: 26)
            .background {
                if selected {
                    TabThumb().matchedGeometryEffect(id: "thumb", in: space)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TabThumb: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Capsule().fill(.white.opacity(scheme == .dark ? 0.22 : 0.9))
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
    }
}

extension Locale {
    /// 界面是中文的，日期时间也跟着用中文格式
    static let panel = Locale(identifier: "zh_CN")
}

extension Date {
    var relativeText: String { formatted(.relative(presentation: .named).locale(.panel)) }
}

/// 没有菜单栏菜单，快捷键挂在看不见的按钮上
private struct Shortcuts: View {
    @Environment(Store.self) private var store

    var body: some View {
        Group {
            Button("") { store.rescan() }.keyboardShortcut("r")
            Button("") { store.showSettings.toggle() }.keyboardShortcut(",")
            Button("") { store.quit() }.keyboardShortcut("q")
            Button("") { store.page = .clean }.keyboardShortcut("1")
            Button("") { store.page = .advice }.keyboardShortcut("3")
            if store.wechatAccess != .missing {
                Button("") { store.page = .wechat }.keyboardShortcut("2")
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}
