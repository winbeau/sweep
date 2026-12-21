import SweepCore
import SwiftUI

struct WeChatPage: View {
    @Environment(Store.self) private var store
    @State private var purging = false

    var body: some View {
        let plan = store.wechat.flatMap { $0.installed ? $0 : nil }
        let loading = store.wechat == nil && store.wechatAccess == .ready
        Module(maxHeight: plan == nil ? 480 : 412) {
            if let plan { overview(plan) } else if loading { Overview(value: nil, label: "", legend: nil, parts: [(1, AnyShapeStyle(.primary.opacity(0.12)))]) }
        } content: {
            if store.wechatAccess == .blocked { permission }
            if !store.quarantine.isEmpty {
                SectionTitle(title: "隔离区")
                quarantineRow
                if plan != nil { SectionDivider() }
            }
            if loading { LoadingRows() }
            if let plan {
                categories("缓存", WeChatCategory.caches, plan)
                SectionDivider()
                categories("聊天内容", WeChatCategory.content, plan)
                SectionDivider()
                Row(mark: .locked, title: "聊天记录和账号数据", bytes: plan.neverBytes, action: {})
            }
        }
        if let plan { action(plan) } else if loading { LoadingAction(title: "正在统计微信文件", detail: "需要几秒") }
    }

    private func overview(_ plan: WeChatPlan) -> some View {
        let selected = store.wechatSelectedBytes
        return Overview(value: Fmt.bytes(plan.totalBytes), label: "微信占用", legend: selected > 0 ? "已选" : nil,
                        parts: [(selected, AnyShapeStyle(Color.accentColor)),
                                (plan.totalBytes - selected, AnyShapeStyle(.primary.opacity(0.2)))])
            .animation(.snappy(duration: 0.25), value: selected)
    }

    @ViewBuilder
    private func categories(_ title: String, _ list: [WeChatCategory], _ plan: WeChatPlan) -> some View {
        SectionTitle(title: title) {
            if list == WeChatCategory.content { ageMenu }
        }
        ForEach(list) { category in
            let bytes = plan.sizes.bytes(category, store.wechatChoice)
            let on = store.wechatChoice.categories.contains(category)
            if bytes > 0 || on && category.isContent {
                Row(mark: Mark(on), title: category.title, note: category.note, bytes: bytes,
                    push: { store.browse(.wechat(category, category.isContent ? store.wechatChoice.age : .any), title: category.title) }) {
                    store.toggle(category)
                }
            }
        }
        if list == WeChatCategory.content, store.wechatChoice.categories.contains(where: \.isContent) {
            Text("清理后无法在聊天中打开，还原后恢复正常。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, PanelMetrics.inset).padding(.top, 4)
        }
    }

    private var ageMenu: some View {
        @Bindable var store = store
        return Menu {
            Picker("", selection: $store.wechatChoice.age) {
                ForEach(WeChatAge.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            Text(store.wechatChoice.age.title).font(.system(size: 11))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel("时间范围")
    }

    /// 不管清理过几次，只显示一个合计
    private var quarantineRow: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(Fmt.bytes(store.quarantineBytes)).font(.system(size: 13)).monospacedDigit().contentTransition(.numericText())
                Text(purging ? "删除后无法还原" : store.quarantineDays > 0 ? "满 \(store.quarantineDays) 天自动删除" : "不会自动删除")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if purging {
                Button("取消") { purging = false }.buttonStyle(InlineButtonStyle())
                Button("删除") { purging = false; store.purgeWeChat() }.buttonStyle(InlineButtonStyle(destructive: true))
            } else {
                Button("还原") { store.restoreWeChat() }.buttonStyle(InlineButtonStyle())
                Button("删除…") { purging = true }.buttonStyle(InlineButtonStyle())
            }
        }
        .disabled(store.wechatBusy)
        .frame(height: 36)
        .padding(.horizontal, PanelMetrics.inset)
        .help("隔离区和微信在同一块磁盘上，删除后才会释放空间")
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("需要完全磁盘访问权限").font(.system(size: 13, weight: .semibold))
            Text("在系统设置中允许 Sweep，然后重新扫描。").font(.system(size: 11)).foregroundStyle(.secondary)
            Button("打开系统设置") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(InlineButtonStyle()).padding(.top, 6)
        }
        .padding(PanelMetrics.inset)
    }

    @ViewBuilder
    private func action(_ plan: WeChatPlan) -> some View {
        Group {
            if store.wechatBusy {
                ActionRow(title: "正在处理…", detail: "请勿打开微信") {
                    ProgressView().controlSize(.small).frame(width: 46).glassCapsule(height: PanelMetrics.actionHeight)
                }
            } else if !store.wechatMessage.isEmpty {
                ActionRow(title: store.wechatMessage, detail: store.wechatDetail) {
                    Button { store.clearWeChatMessage() } label: { Text("完成").padding(.horizontal, 14) }
                        .buttonStyle(GlassButtonStyle())
                }
            } else if let step = store.quitStep {
                QuitRow(step: step)
            } else {
                let bytes = store.wechatSelectedBytes
                ActionRow(title: bytes > 0 ? Fmt.bytes(bytes) : "未选择项目",
                          detail: bytes > 0 ? "移到隔离区，可还原" : "勾选后可清理") {
                    Button { store.cleanWeChat() } label: { Text("清理").padding(.horizontal, 26) }
                        .buttonStyle(GlassButtonStyle(tint: .accentColor))
                        .disabled(bytes == 0)
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: store.wechatMessage)
        .animation(.snappy(duration: 0.25), value: store.quitStep)
    }
}

/// 微信开着时点了清理或还原：允许之后退出微信，再自动接着做
struct QuitRow: View {
    @Environment(Store.self) private var store
    let step: Store.QuitStep

    var body: some View {
        switch step {
        case .asking:
            ActionRow(title: "需要退出微信", detail: "退出后自动继续") {
                Button { store.cancelQuit() } label: { Text("取消").padding(.horizontal, 14) }
                    .buttonStyle(GlassButtonStyle())
                Button { store.allowQuit() } label: { Text("允许").padding(.horizontal, 14) }
                    .buttonStyle(GlassButtonStyle(tint: .accentColor))
            }
        case .quitting:
            ActionRow(title: "正在退出微信…", detail: "退出后自动继续") {
                ProgressView().controlSize(.small).frame(width: 46).glassCapsule(height: PanelMetrics.actionHeight)
            }
        case .failed:
            ActionRow(title: "微信没有退出", detail: "请手动退出后重试") {
                Button { store.cancelQuit() } label: { Text("完成").padding(.horizontal, 14) }
                    .buttonStyle(GlassButtonStyle())
            }
        }
    }
}
