import SweepCore
import SwiftUI

struct SettingsPage: View {
    @Environment(Store.self) private var store
    @State private var draft = AIConfig()
    @State private var hint: String?
    @FocusState private var focus: Field?

    var body: some View {
        TitleBar(title: L("设置")) { store.showSettings = false }
        VStack(spacing: 0) {
            line(L("每天自动扫描"), L("只扫描，不删除")) {
                DatePicker("", selection: schedule, displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
            }
            divider
            line(L("自动清空隔离区"), store.quarantineDays > 0 ? L("满 \(store.quarantineDays) 天后永久删除") : L("只能在微信页手动删除")) {
                Picker("", selection: Binding(get: { store.quarantineDays }, set: store.setQuarantineDays)) {
                    ForEach(Array(Set([7, 30, 90, store.quarantineDays])).filter { $0 > 0 }.sorted(), id: \.self) { Text(L("\($0) 天")).tag($0) }
                    Text(L("从不")).tag(0)
                }
                .labelsHidden().fixedSize().accessibilityLabel(L("自动清空隔离区"))
            }
            divider
            line(L("留在 Mac 的文件夹"), store.disks.keepProblem.isEmpty ? (store.disks.kept.isEmpty ? L("没有设置") : L("已选 \(store.disks.kept.count) 个，不会搬到硬盘"))
                : store.disks.keepProblem) {
                Button(L("选择…")) { store.disks.openKeep() }.buttonStyle(InlineButtonStyle())
            }
            divider
            line(L("自动搬到硬盘"), L("每次后台扫描后，把建议搬的搬走并留链接")) {
                Toggle("", isOn: Binding(get: { store.disks.autoMove }, set: store.disks.setAutoMove))
                    .labelsHidden().toggleStyle(.switch)
            }
            divider
            line(L("登录时打开"), nil) {
                Toggle("", isOn: Binding(get: { store.launchAtLogin }, set: store.setLaunchAtLogin))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
        .padding(.vertical, 6)
        .readableGlass()
        model
        ActionRow(title: "Sweep", detail: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L("开发版")) {
            Button { store.quit() } label: { Text(L("退出")).padding(.horizontal, 20) }
                .buttonStyle(GlassButtonStyle())
                .help(L("退出 Sweep（⌘Q）"))
        }
    }

    // MARK: 模型

    private enum Field { case address, key }

    private var model: some View {
        VStack(spacing: 0) {
            field(L("接口地址")) {
                TextField("", text: $draft.baseURL, prompt: Text(AIConfig.defaultBase)).focused($focus, equals: .address)
            }
            field(L("密钥")) {
                SecureField("", text: $draft.apiKey, prompt: Text(L("本机模型可不填"))).focused($focus, equals: .key)
            }
            field(L("模型")) {
                ComboBox(text: $draft.model, items: store.models, placeholder: AIConfig.defaultModel) { store.saveModel(draft) }
            }
            HStack {
                Text(hint ?? (draft.cleaned != store.config ? L("尚未保存") : store.modelStatus.isEmpty ? L("用来细化文件建议") : L(store.modelStatus)))
                    .font(.system(size: 11)).foregroundStyle(hint == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    .lineLimit(1).help(L(store.modelStatus))
                Spacer()
                if store.connecting { ProgressView().controlSize(.small) }
                Button(L("保存"), action: save).buttonStyle(InlineButtonStyle()).help(L("保存并获取模型列表"))
            }
            .padding(.horizontal, PanelMetrics.inset).frame(height: 40)
            divider
            line(L("发送文件名"), L("连同大小和日期，发送到 \(draft.host)")) {
                Toggle("", isOn: Binding(get: { store.sharesNames == true }, set: store.setSharesNames))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
        .textFieldStyle(.roundedBorder).font(.system(size: 13))
        .onSubmit(save)
        .onChange(of: draft) { hint = nil }
        .onAppear {
            draft = store.config
            if draft.isUsable, store.models.isEmpty { store.fetchModels() }   // 打开就把模型列表备好
        }
        .onDisappear { store.saveModel(draft) }
        .padding(.vertical, 6)
        .readableGlass()
    }

    /// 缺什么就说缺什么，不把按钮变灰
    private func save() {
        guard draft.isUsable else { hint = L("请先填写密钥"); focus = .key; return }
        draft = draft.cleaned
        store.saveAndFetchModels(draft)
    }

    private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 60, alignment: .leading)
            content()
        }
        .padding(.horizontal, PanelMetrics.inset).frame(height: 36)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private var divider: some View { Divider().padding(.horizontal, PanelMetrics.inset) }

    private func line(_ title: String, _ note: String?, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13))
                if let note { Text(L(note)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            control()
        }
        .padding(.horizontal, PanelMetrics.inset).frame(height: 46)
    }

    private var schedule: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: store.scheduleHour, minute: store.scheduleMinute,
                                      second: 0, of: .now) ?? .now
            },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                store.setSchedule(hour: c.hour ?? 5, minute: c.minute ?? 0)
            })
    }
}

/// 系统的组合框：能从下拉列表里选，也能直接输入，输入时自动补全
private struct ComboBox: NSViewRepresentable {
    @Binding var text: String
    let items: [String]
    let placeholder: String
    let commit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSComboBox {
        let box = NSComboBox()
        box.completes = true
        box.numberOfVisibleItems = 10
        box.placeholderString = placeholder
        box.delegate = context.coordinator
        box.target = context.coordinator
        box.action = #selector(Coordinator.entered)
        box.setContentHuggingPriority(.defaultLow, for: .horizontal)
        box.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        box.setAccessibilityLabel(L("模型"))
        return box
    }

    func updateNSView(_ box: NSComboBox, context: Context) {
        context.coordinator.parent = self
        // 还没连接时也给一个能选的，免得下拉是空的
        let list = items.isEmpty ? Array(Set([placeholder, text])).filter { !$0.isEmpty }.sorted() : items
        if box.objectValues as? [String] != list {
            box.removeAllItems()
            box.addItems(withObjectValues: list)
        }
        if box.stringValue != text { box.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSComboBoxDelegate {
        var parent: ComboBox
        init(_ parent: ComboBox) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            if let box = note.object as? NSComboBox { parent.text = box.stringValue }
        }
        func comboBoxSelectionDidChange(_ note: Notification) {
            guard let box = note.object as? NSComboBox, let name = box.objectValueOfSelectedItem as? String else { return }
            parent.text = name
            parent.commit()
        }
        @objc func entered(_ box: NSComboBox) { parent.text = box.stringValue; parent.commit() }
    }
}
