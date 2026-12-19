import SwiftUI

struct SettingsPage: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                IconButton(symbol: "chevron.left", help: "返回") { store.showSettings = false }
                Text("设置").font(.system(size: 16, weight: .semibold))
            }
            VStack(spacing: 0) {
                line("每天自动扫描", "只看不删，顺手记下大小变化") {
                    DatePicker("", selection: schedule, displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                }
                Divider().padding(.leading, 14).opacity(0.6)
                line("开机时启动", "待在菜单栏，平时不占 CPU") {
                    Toggle("", isOn: Binding(get: { store.launchAtLogin }, set: store.setLaunchAtLogin))
                        .labelsHidden().toggleStyle(.switch)
                }
            }
            .card()
            Spacer()
            HStack {
                Text("Sweep \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版")")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("退出 Sweep") { store.quit() }.quietButton()
            }
        }
        .padding(.horizontal, PanelMetrics.gutter)
        .padding(.bottom, 16)
    }

    private func line(_ title: String, _ note: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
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
