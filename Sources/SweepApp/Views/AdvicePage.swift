import SweepCore
import SwiftUI

struct AdvicePage: View {
    @Environment(Store.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if store.insights.isEmpty {
                    Text("暂时没有特别要提醒的。").font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 18)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.insights) { insight in
                            if insight.id != store.insights.first?.id { Divider().padding(.leading, 42).opacity(0.6) }
                            InsightRow(insight: insight)
                        }
                    }
                    .card()
                }
                AICard()
            }
            .padding(.horizontal, PanelMetrics.gutter)
            .padding(.bottom, 16)
        }
        .scrollIndicators(.never)
    }
}

private struct InsightRow: View {
    let insight: Insight

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(color).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(insight.title).font(.system(size: 13))
                Text(insight.detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
    }

    private var symbol: String {
        switch insight.kind {
        case .lowDisk: return "exclamationmark.triangle.fill"
        case .resident: return "shippingbox.fill"
        case .treadmill: return "arrow.triangle.2.circlepath"
        case .rust: return "hammer.fill"
        }
    }
    private var color: Color {
        switch insight.kind {
        case .lowDisk: return .red
        case .resident: return .accentColor
        case .treadmill, .rust: return .orange
        }
    }
}

private struct AICard: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("让 AI 看看").font(.system(size: 13, weight: .semibold))
                Spacer()
                if store.aiConfigured { modelMenu }
            }
            if store.aiConfigured {
                if store.aiText.isEmpty {
                    Text("它会自己查各项大小和清理记录，排出先清什么。只给建议，不会动文件；项目名和文件名也不会发出去。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(answer).font(.system(size: 12)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if store.aiRunning {
                        ProgressView().controlSize(.small)
                        Text("正在查数据…").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(store.aiText.isEmpty ? "给我建议" : "再问一次") { store.askAI() }
                        .primaryButton()
                        .disabled(store.aiRunning)
                }
            } else {
                Text("还没配置。把接口地址、模型和密钥写进这个文件，任何兼容 OpenAI 的服务都行：")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("~/.config/sweep/ai.json").font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            }
        }
        .padding(14).card()
        .task(id: store.aiConfigured) { if store.models.isEmpty { store.loadModels() } }
    }

    private var answer: AttributedString {
        (try? AttributedString(markdown: store.aiText,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(store.aiText)
    }

    private var modelMenu: some View {
        Menu(store.selectedModel.isEmpty ? "选模型" : store.selectedModel) {
            ForEach(store.models, id: \.self) { model in
                Button { store.setModel(model) } label: {
                    if model == store.selectedModel { Label(model, systemImage: "checkmark") } else { Text(model) }
                }
            }
            Divider()
            Button("刷新列表") { store.loadModels() }
        }
        .menuStyle(.borderlessButton)
        .font(.system(size: 12))
        .fixedSize()
    }
}
