import Foundation

/// 让模型自己查询本机数据：OpenAI 兼容的 function calling 循环。
public enum AIAgent {

    public struct Tool {
        let name: String
        let description: String
        let parameters: [String: Any]
        let handler: ([String: Any]) -> String
    }

    /// 工具集：都是只读查询，没有删除工具。
    static func makeTools(items: [ScanItem], wechat: WeChatPlan) -> [Tool] {
        var ts: [Tool] = []

        ts.append(Tool(
            name: "list_cleanup_targets",
            description: "列出本机的清理候选目标：名称、大小、档位、历史清理次数。可按档位过滤。",
            parameters: [
                "type": "object",
                "properties": [
                    "tier": ["type": "string", "enum": ["reclaimable", "oneTime", "resident"],
                             "description": "档位，可省略"]
                ],
                "required": []
            ],
            handler: { args in
                let tier = args["tier"] as? String
                // 按组汇总：项目名、安装包文件名不发给模型
                let rows = ScanGroup.build(items).filter { tier == nil || $0.tier.rawValue == tier }
                let arr: [[String: Any]] = rows.map { g in
                    ["name": g.title, "bytes": g.bytes, "tier": g.tier.title, "count": g.items.count,
                     "category": g.items[0].target.category, "note": g.note,
                     "cleanCount": g.items.compactMap(\.treadmill?.count).max() ?? 0]
                }
                return AIAgent.json(arr)
            }))

        ts.append(Tool(
            name: "get_wechat_plan",
            description: "微信专清的三档数据：总占用、低风险可清、需窗口、永不清，以及各分类大小。",
            parameters: ["type": "object", "properties": [:], "required": []],
            handler: { _ in
                let o: [String: Any] = [
                    "installed": wechat.installed,
                    "totalBytes": wechat.totalBytes,
                    "suggestedBytes": wechat.suggestedBytes,
                    "suggestedFiles": wechat.suggestedFiles,
                    "windowBytes": wechat.windowBytes,
                    "neverBytes": wechat.neverBytes,
                    "kinds": wechat.kinds.map { ["kind": $0.name, "bytes": $0.bytes] }
                ]
                return AIAgent.json(o)
            }))

        ts.append(Tool(
            name: "get_wechat_top_kinds",
            description: "微信占用最大的几个分类（kind）及字节数。",
            parameters: [
                "type": "object",
                "properties": ["limit": ["type": "integer", "description": "返回多少个分类，默认 8"]],
                "required": []
            ],
            handler: { args in
                let limit = (args["limit"] as? Int) ?? 8
                let arr = wechat.kinds.prefix(limit).map { ["kind": $0.name, "bytes": $0.bytes] }
                return AIAgent.json(Array(arr))
            }))

        ts.append(Tool(
            name: "get_clean_history",
            description: "过去清理过的项目及其重复次数（判断哪些是'清了还会回来'的跑步机）。",
            parameters: ["type": "object", "properties": [:], "required": []],
            handler: { _ in
                AIAgent.json(AIAgent.historyRows(History.load()))
            }))

        ts.append(Tool(
            name: "get_disk_status",
            description: "当前磁盘可用/总容量，以及可用占比。",
            parameters: ["type": "object", "properties": [:], "required": []],
            handler: { _ in
                let free = Sizing.freeBytes()
                let total = Sizing.totalBytes()
                let ratio = total > 0 ? Double(free) / Double(total) : 0
                return AIAgent.json([
                    "freeBytes": free, "totalBytes": total,
                    "freeRatio": ratio, "lowDisk": ratio < 0.10
                ])
            }))

        return ts
    }

    /// 目标 id 里带着路径的（各个 Rust 项目）只留前缀，合并成一条，路径和项目名不发给模型
    static func historyRows(_ records: [HistoryRecord]) -> [[String: Any]] {
        let anonymous = records.map { r in
            let id = r.target.hasPrefix("wechat:") ? r.target : String(r.target.prefix { $0 != ":" })
            return HistoryRecord(ts: r.ts, target: id, title: "", path: "",
                                 bytes: r.bytes, freed: r.freed, action: r.action)
        }
        return History.treadmill(anonymous).map { id, t in
            ["target": id, "count": t.count, "totalBytes": t.totalBytes, "intervalDays": t.intervalDays]
        }
    }

    static func json(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "[]" }
        return s
    }

    // MARK: 主循环

    public static func run(prompt: String, items: [ScanItem], wechat: WeChatPlan) async -> String? {
        guard let cfg = AIConfig.load() else { return nil }
        let tools = makeTools(items: items, wechat: wechat)
        let base = cfg.baseURL.hasSuffix("/") ? cfg.baseURL : cfg.baseURL + "/"
        guard let url = URL(string: base + "chat/completions") else { return nil }

        let system = """
        你是 macOS 磁盘清理顾问。你有工具可以查询本机磁盘占用和清理候选。
        回答问题前先用工具取数，不要凭猜；数据里没有的东西不要编造。
        输出中文、分点，说明能省多少、做什么、风险；只给建议，不要给破坏性命令。
        """

        var messages: [[String: Any]] = [
            ["role": "system", "content": system],
            ["role": "user", "content": prompt]
        ]

        let toolDefs: [[String: Any]] = tools.map { t in
            ["type": "function",
             "function": ["name": t.name, "description": t.description, "parameters": t.parameters]]
        }

        for _ in 0..<6 {
            var body: [String: Any] = [
                "model": cfg.model,
                "messages": messages,
                "tools": toolDefs,
                "tool_choice": "auto",
                "temperature": 0.2
            ]
            body["stream"] = false

            guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(cfg.apiKey)", forHTTPHeaderField: "Authorization")
            req.timeoutInterval = 90
            req.httpBody = payload

            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any] else {
                return nil
            }

            // 有工具调用就执行，回填后再问
            if let calls = message["tool_calls"] as? [[String: Any]], !calls.isEmpty {
                messages.append(message)
                for call in calls {
                    let fn = call["function"] as? [String: Any] ?? [:]
                    let name = fn["name"] as? String ?? ""
                    let argStr = fn["arguments"] as? String ?? "{}"
                    let args = (try? JSONSerialization.jsonObject(with: Data(argStr.utf8))) as? [String: Any] ?? [:]
                    let output = tools.first(where: { $0.name == name })?.handler(args) ?? "{}"
                    messages.append([
                        "role": "tool",
                        "tool_call_id": call["id"] as? String ?? "",
                        "content": output
                    ])
                }
                continue
            }

            if let text = message["content"] as? String {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return nil
        }
        return "（超过工具调用轮数上限，可能是查询陷入循环）"
    }
}
