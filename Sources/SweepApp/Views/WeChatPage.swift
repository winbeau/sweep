import SweepCore
import SwiftUI

struct WeChatPage: View {
    @Environment(Store.self) private var store
    @State private var showKinds = false
    @State private var purging: QuarantineBatch?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if store.wechatAccess == .blocked { permission }
                if let plan = store.wechat, plan.installed { overview(plan) }
                ForEach(store.quarantine) { batch in quarantineCard(batch) }
                if let plan = store.wechat, plan.installed { kinds(plan) }
            }
            .padding(.horizontal, PanelMetrics.gutter)
            .padding(.bottom, 16)
        }
        .scrollIndicators(.never)
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("还看不到微信的数据", systemImage: "lock.shield").font(.system(size: 13, weight: .semibold))
            Text("在「完全磁盘访问权限」里打开 Sweep，再重新扫描就行。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Button("打开系统设置") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            }
            .quietButton()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).card()
    }

    private func overview(_ plan: WeChatPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("微信一共占 \(Fmt.bytes(plan.totalBytes))").font(.system(size: 13, weight: .semibold))
            SplitBar(parts: [(plan.suggestedBytes, .accentColor), (plan.windowBytes, .orange), (plan.neverBytes, .gray)])
            VStack(spacing: 8) {
                legend(.accentColor, "可以清", "原图还在的缩略图、缓存和临时文件", plan.suggestedBytes)
                legend(.orange, "在微信里挑着删", "聊天图片、视频、朋友圈", plan.windowBytes)
                legend(.gray, "不碰", "聊天记录和收到的文件", plan.neverBytes)
            }
            Divider()
            if store.wechatRunning {
                HStack {
                    Text("微信开着的时候不能清").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("退出微信") { store.quitWeChat() }.quietButton().controlSize(.large)
                }
            } else {
                HStack {
                    Text("先移到隔离区，\n不合适可以还原").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    if store.wechatBusy { ProgressView().controlSize(.small) }
                    Button("移走 \(Fmt.bytes(plan.suggestedBytes))") { store.cleanWeChat() }
                        .primaryButton()
                        .disabled(plan.suggestedBytes == 0 || store.wechatBusy)
                }
            }
            if !store.wechatMessage.isEmpty {
                Text(store.wechatMessage).font(.system(size: 12, weight: .medium))
            }
        }
        .padding(14).card()
    }

    private func legend(_ color: Color, _ title: String, _ note: String, _ bytes: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Fmt.bytes(bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
        }
    }

    private func quarantineCard(_ batch: QuarantineBatch) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("隔离区里还有 \(Fmt.bytes(batch.bytes))").font(.system(size: 13, weight: .semibold))
            Text("\(batch.date.relativeText)移进来的。微信用着没问题就彻底删掉，这时空间才真正腾出来。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if purging == batch {
                    Text("删了找不回来").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") { purging = nil }.quietButton()
                    Button("彻底删除") { purging = nil; store.purgeWeChat(batch) }.quietButton().tint(.red)
                } else {
                    Spacer()
                    Button("还原") { store.restoreWeChat(batch) }.quietButton()
                    Button("彻底删除…") { purging = batch }.quietButton()
                }
            }
            .disabled(store.wechatBusy)
        }
        .padding(14).card()
    }

    private func kinds(_ plan: WeChatPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy(duration: 0.2)) { showKinds.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("都是些什么").font(.system(size: 13, weight: .semibold))
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary).rotationEffect(.degrees(showKinds ? 90 : 0))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showKinds {
                ForEach(plan.kinds) { kind in
                    HStack {
                        Text(kind.title)
                        Spacer()
                        Text(Fmt.bytes(kind.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12))
                }
            }
        }
        .padding(14).card()
    }
}

private struct SplitBar: View {
    let parts: [(Int64, Color)]

    var body: some View {
        GeometryReader { geo in
            let shown = parts.filter { $0.0 > 0 }
            let total = CGFloat(max(1, shown.reduce(0) { $0 + $1.0 }))
            let room = geo.size.width - CGFloat(max(0, shown.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(shown.indices, id: \.self) { i in
                    Rectangle().fill(shown[i].1).frame(width: max(3, room * CGFloat(shown[i].0) / total))
                }
            }
        }
        .frame(height: 8).clipShape(Capsule()).accessibilityHidden(true)
    }
}
