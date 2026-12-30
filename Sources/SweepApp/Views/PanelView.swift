import SweepCore
import SwiftUI

struct PanelView: View {
    @Environment(Store.self) private var store
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: PanelMetrics.gap) {
            if store.showSettings {
                SettingsPage()
            } else if let browser = store.browser {
                TitleBar(title: browser.title) { store.browser = nil }
                FileListPage(browser: browser)
            } else if store.page == .disks, let screen = store.disks.screen {
                TitleBar(title: screen.title) { store.disks.back() }
                switch screen {
                case .choose: MovePage()
                case .format: FormatPage()
                case .keep: KeepPage()
                }
            } else {
                TopBar()
                switch store.page {
                case .clean: CleanPage()
                case .wechat: WeChatPage()
                case .files: FileListPage(browser: store.documents)
                case .disks: DisksPage()
                }
            }
        }
        .glassGroup()
        .frame(width: PanelMetrics.width)
        .contentShape(Rectangle())   // 点在玻璃之间的缝里不算点到外面
        .onTapGesture {}
        .padding(PanelMetrics.shadowMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: dismiss) }
        .background { Shortcuts() }
        .environment(\.locale, .panel)
        .id(store.language)   // 换语言时整个重画
    }
}

private struct TopBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: PanelMetrics.gap) {
            Tabs()
            Button { store.rescan() } label: {
                if store.scanning { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(GlassButtonStyle(height: PanelMetrics.barHeight))
            .disabled(store.scanning)
            .help(scanHelp).accessibilityLabel(L("重新扫描"))
            Button { store.showSettings = true } label: { Image(systemName: "gearshape") }
                .buttonStyle(GlassButtonStyle(height: PanelMetrics.barHeight))
                .help(L("设置（⌘,）")).accessibilityLabel(L("设置"))
        }
    }

    private var scanHelp: String {
        guard let date = store.lastScan else { return L("重新扫描（⌘R）") }
        return L("重新扫描（⌘R）\n上次扫描：") + date.relativeText
    }
}

/// 标签页按 macOS 26 分段控件的规格画：外框和选中块是同心胶囊，选中块是亮的。
/// 系统的 NSSegmentedControl 放在浮动玻璃上仍是旧式方角，所以只借用它的辅助功能。
private struct Tabs: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Namespace private var space
    private static let inset: CGFloat = 4

    private var tabs: [(title: String, page: Store.Page)] {
        let wechat = store.wechatAccess != .missing || !store.quarantine.isEmpty
        return [(L("清理"), .clean)] + (wechat ? [(L("微信"), .wechat)] : []) + [(L("文件"), .files)]
            + (store.disks.isRelevant ? [(L("硬盘"), .disks)] : [])
    }

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 0) {
            ForEach(tabs, id: \.page) { tab in
                let selected = store.page == tab.page
                Button {
                    withAnimation(.snappy(duration: 0.25)) { store.page = tab.page }
                } label: {
                    Text(tab.title)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if selected {
                                Capsule().fill(.white.opacity(scheme == .dark ? 0.24 : 0.82))
                                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "thumb", in: space)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(Self.inset)
        .glassCapsule(height: PanelMetrics.barHeight)
        .accessibilityRepresentation {
            Picker(L("页面"), selection: $store.page) {
                ForEach(tabs, id: \.page) { Text($0.title).tag($0.page) }
            }
            .pickerStyle(.segmented)
        }
    }
}

/// 进到下一层时代替标签页：返回按钮加标题
struct TitleBar: View {
    let title: String
    let back: () -> Void

    var body: some View {
        HStack(spacing: PanelMetrics.gap) {
            Button(action: back) { Image(systemName: "chevron.left") }
                .buttonStyle(GlassButtonStyle(height: PanelMetrics.barHeight))
                .help(L("返回")).accessibilityLabel(L("返回"))
            Text(L(title)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .glassCapsule(height: PanelMetrics.barHeight)
        }
    }
}

/// 主体那块玻璃：上面固定一段概况，下面是列表。高度跟着内容走，超过上限才滚动。
struct Module<Header: View, Content: View>: View {
    let maxHeight: CGFloat
    /// 行数很多时给出内容总高度，只创建看得见的行；不给则量出实际高度
    var contentHeight: CGFloat?
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content
    @State private var height: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                if contentHeight != nil {
                    LazyVStack(alignment: .leading, spacing: 0) { content }.padding(.vertical, 8)
                } else {
                    VStack(alignment: .leading, spacing: 0) { content }
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight.map { $0 + 16 } ?? height ?? maxHeight, maxHeight))
            .mask {   // 滚动内容在上下边缘淡出
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
                }
            }
        }
        .readableGlass()
    }
}

/// 大数字、说明、分段条，右边一句话说明蓝色那段是什么。还不知道数字时 value 给 nil，显示占位
struct Overview: View {
    let value: String?
    let label: String
    var color: Color = .primary
    let legend: String?
    let parts: [(bytes: Int64, style: AnyShapeStyle)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(value.map(L) ?? " ").font(.system(size: 24, weight: .semibold)).foregroundStyle(color)
                    .overlay(alignment: .leading) { if value == nil { Placeholder(width: 104, height: 20) } }
                HStack(spacing: 5) {
                    Text(value == nil ? " " : L(label)).foregroundStyle(.secondary)
                        .overlay(alignment: .leading) { if value == nil { Placeholder(width: 72, height: 9) } }
                    Spacer()
                    if let legend {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                        Text(L(legend)).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11))
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
            SegmentBar(parts: parts)
        }
        .padding(.horizontal, PanelMetrics.inset).padding(.top, 12).padding(.bottom, 4)
    }
}

struct SectionTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            Text(L(title)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Spacer()
            trailing
        }
        .frame(height: 22)
        .padding(.horizontal, PanelMetrics.inset)
        .accessibilityAddTraits(.isHeader)
    }
}
extension SectionTitle where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

struct SectionDivider: View {
    var body: some View {
        Divider().padding(.horizontal, PanelMetrics.inset).padding(.vertical, 6)
    }
}

/// 底部一行：左边是信息胶囊，右边是单独浮着的按钮
struct ActionRow<Buttons: View>: View {
    var symbol: String?
    var symbolColor: Color = .secondary
    let title: String
    let detail: String
    var progress: Double?
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: PanelMetrics.gap) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(symbolColor) }
                VStack(alignment: .leading, spacing: progress == nil ? 0 : 5) {
                    Text(L(title)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    if let progress { ProgressView(value: progress).controlSize(.small) }
                    else { Text(L(detail)).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .glassCapsule(height: PanelMetrics.actionHeight)
            buttons
        }
    }
}

extension Locale {
    /// 界面是中文的，日期时间也跟着用中文格式
    static var panel: Locale { SweepCore.Language.locale }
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
            Button("") { store.browser = nil; store.page = .clean }.keyboardShortcut("1")
            Button("") { store.browser = nil; store.page = .files }.keyboardShortcut("3")
            if store.wechatAccess != .missing {
                Button("") { store.browser = nil; store.page = .wechat }.keyboardShortcut("2")
            }
            if store.disks.isRelevant {
                Button("") { store.browser = nil; store.page = .disks }.keyboardShortcut("4")
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}
