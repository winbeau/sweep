import Foundation

/// 清理页每一行下面的说明：删掉之后会怎样。只发名称、大小和次数。
public enum GroupNotes {
    public static func fetch(_ groups: [ScanGroup]) async -> [String: String] {
        let rows = groups.filter { $0.tier.selectable }.prefix(16)
        guard !rows.isEmpty else { return [:] }
        let system = """
        你给 macOS 磁盘清理工具写列表说明。输入是 JSON 数组，每项有名称和大小。
        用不超过 14 个字说明删除后的实际影响，例如“下次编译会慢一些”“安装包时重新下载”。
        不写“可以放心删除”这类空话，不确定就留空字符串。
        只输出 JSON 对象，键是原名称，值是说明。
        """
        let user = AIAgent.json(rows.map { ["name": $0.title, "size": Fmt.bytes($0.bytes)] })
        guard let text = await AI.complete(system: system + Language.instruction, user: user) else { return [:] }
        return parse(text, names: Set(rows.map(\.title)))
    }

    static func parse(_ text: String, names: Set<String>) -> [String: String] {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let obj = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any] else { return [:] }
        return obj.compactMapValues { $0 as? String }
            .filter { names.contains($0.key) && !$0.value.isEmpty }
            .mapValues { String($0.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(Language.limit(20))) }
    }
}
