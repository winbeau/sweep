import SweepCore
import SwiftUI

/// 具体文件的列表，每个文件一条建议。微信类别、Papers 和「文件」页共用。
struct FileListPage: View {
    @Environment(Store.self) private var store
    @Bindable var browser: FileBrowser

    var body: some View {
        Module(maxHeight: 394, contentHeight: contentHeight) {
            overview
            if browser.report != nil { filterBar }
        } content: {
            if asksToShare { shareQuestion.frame(height: Self.questionHeight) }
            if let denied = browser.report?.denied, !denied.isEmpty {
                Text(L("没有权限读取\(denied.joined(separator: "、"))")).font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, PanelMetrics.inset).frame(height: 24)
            }
            if browser.report == nil {
                LoadingRows(count: Self.loadingRows, height: Row.tall)
            } else if browser.rows.isEmpty {
                Text(L("没有文件"))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            ForEach(browser.rows) { FileRow(browser: browser, entry: $0) }
        }
        .task(id: "\(browser.title)\(store.fileEpoch)") { browser.loadIfNeeded(store) }
        action
    }

    private static let questionHeight: CGFloat = 84

    private static let loadingRows = 6

    private var contentHeight: CGFloat {
        if browser.report == nil { return CGFloat(Self.loadingRows) * Row.tall }
        return CGFloat(browser.rows.count) * Row.tall + (browser.rows.isEmpty ? 80 : 0) + (asksToShare ? Self.questionHeight : 0)
            + (browser.report?.denied.isEmpty == false ? 24 : 0)
    }

    private var overview: some View {
        let rest = browser.totalBytes - browser.suggestedBytes
        return Overview(value: browser.report == nil ? nil : Fmt.bytes(browser.totalBytes),
                        label: browser.report.map { L("\($0.entries.count) 个文件") } ?? "",
                        legend: browser.suggestedBytes > 0 ? L("建议删除 \(Fmt.bytes(browser.suggestedBytes))") : nil,
                        parts: [(browser.suggestedBytes, AnyShapeStyle(Color.accentColor)), (max(rest, 1), AnyShapeStyle(.primary.opacity(0.2)))])
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            Menu(L(browser.filter.title)) {
                Picker("", selection: $browser.filter) {
                    ForEach(FileBrowser.Filter.allCases, id: \.self) { Text(L($0.title)).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
            .fixedSize().accessibilityLabel(L("显示哪些文件"))
            Spacer()
            if browser.loading || browser.refining || browser.sorting {
                ProgressView().controlSize(.mini).help(L("正在更新"))
            }
            if browser.filter != .duplicates {
                Menu(L(browser.order.title)) {
                    Picker("", selection: $browser.order) {
                        ForEach(FileBrowser.Order.allCases, id: \.self) { Text(L($0.title)).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                .fixedSize().accessibilityLabel(L("排序"))
            }
        }
        .menuStyle(.borderlessButton).font(.system(size: 11))
        .frame(height: 24).padding(.horizontal, PanelMetrics.inset)
    }

    /// 文件名属于个人信息，第一次用到时问一次
    private var asksToShare: Bool { store.modelReady && store.sharesNames == nil && browser.hasReadableNames }

    private var shareQuestion: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("按文件名给出更具体的建议？")).font(.system(size: 13, weight: .medium))
            Text(L("文件名、大小和日期会发送到 \(store.config.host)")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            HStack {
                Button(L("允许")) { store.setSharesNames(true); browser.refine(store) }.buttonStyle(InlineButtonStyle())
                Button(L("不允许")) { store.setSharesNames(false) }.buttonStyle(InlineButtonStyle())
            }
        }
        .padding(.horizontal, PanelMetrics.inset)
    }

    @ViewBuilder
    private var action: some View {
        let count = browser.selection.count
        Group {
            if browser.report == nil {
                LoadingAction(title: L("正在读取文件"), detail: L("读完后给出建议"))
            } else if browser.busy {
                ActionRow(title: L("正在移走 \(browser.moving) 个文件"), detail: L("请稍候")) {
                    ProgressView().controlSize(.small).frame(width: 46).glassCapsule(height: PanelMetrics.actionHeight)
                }
            } else if !browser.message.isEmpty {
                ActionRow(title: browser.message, detail: browser.detail) {
                    Button { browser.clearMessage() } label: { Text(L("完成")).padding(.horizontal, 14) }
                        .buttonStyle(GlassButtonStyle())
                }
                .help(browser.detail)
            } else if let step = store.quitStep {
                QuitRow(step: step)
            } else if count > 0 {
                ActionRow(title: Fmt.bytes(browser.selectedBytes),
                          detail: L("\(count) 个文件，移到\(browser.isWeChat ? "隔离区" : "废纸篓")")) {
                    Button { browser.clean(store) } label: { Text(L("清理")).padding(.horizontal, 26) }
                        .buttonStyle(GlassButtonStyle(tint: .accentColor))
                }
            } else if browser.offersSuggestions {
                ActionRow(title: L("建议删除 \(browser.suggested.count) 个文件"), detail: L("共 \(Fmt.bytes(browser.suggestedBytes))")) {
                    Button { browser.selectSuggested() } label: { Text(L("选中")).padding(.horizontal, 20) }
                        .buttonStyle(GlassButtonStyle())
                }
            } else {
                ActionRow(title: L("未选择文件"), detail: L("勾选后可清理")) {
                    Button {} label: { Text(L("清理")).padding(.horizontal, 26) }
                        .buttonStyle(GlassButtonStyle(tint: .accentColor)).disabled(true)
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: browser.message)
        .animation(.snappy(duration: 0.25), value: store.quitStep)
    }
}

private struct FileRow: View {
    @Environment(Store.self) private var store
    let browser: FileBrowser
    let entry: FileEntry

    var body: some View {
        let advice = browser.advice[entry.path]
        let grouped = browser.filter == .duplicates
        // 重复文件挨在一起看，写清各自在哪更有用
        let place = entry.location.split(separator: "/", maxSplits: 1).map(String.init)   // 只有最前面那段是我们起的名字
        let location = ([L(place.first ?? "")] + place.dropFirst()).joined(separator: "/")
        let note = grouped ? location : advice?.reason
        Row(mark: Mark(browser.selection.contains(entry.path)), title: entry.title, note: note,
            tag: advice.map { (grouped && $0.verdict == .keep ? L("保留") : $0.label, $0.verdict == .remove) },
            bytes: entry.bytes, path: entry.path, indent: grouped && browser.keepers[entry.path] != nil ? 14 : 0,
            preview: { store.open(entry.path) },
            help: "\(location)\n\(entry.name)\n\(entry.date.formatted(.dateTime.year().month().day().locale(.panel)))"
                + (advice.map { "\n" + L($0.reason) } ?? "")) { browser.toggle(entry) }
    }
}
