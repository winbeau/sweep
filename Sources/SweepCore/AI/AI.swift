import Foundation

/// AI 调用配置。来源优先级：环境变量 > ~/.config/sweep/ai.json
public struct AIConfig: Sendable {
    public let baseURL: String
    public let model: String
    public let apiKey: String

    public static func load() -> AIConfig? {
        let env = ProcessInfo.processInfo.environment
        if let key = env["SWEEP_AI_KEY"] ?? env["DEEPSEEK_API_KEY"], !key.isEmpty {
            return AIConfig(
                baseURL: env["SWEEP_AI_BASE"] ?? "https://api.deepseek.com",
                model: env["SWEEP_AI_MODEL"] ?? "deepseek-chat",
                apiKey: key)
        }
        let path = Paths.home + "/.config/sweep/ai.json"
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = obj["api_key"] as? String, !key.isEmpty else { return nil }
        return AIConfig(
            baseURL: obj["base_url"] as? String ?? "https://api.deepseek.com",
            model: obj["model"] as? String ?? "deepseek-chat",
            apiKey: key)
    }
}

public enum AI {
    public static var configured: Bool { AIConfig.load() != nil }
    public static var configPath: String { Paths.home + "/.config/sweep/ai.json" }

    /// OpenAI 兼容的 chat/completions 调用。
    public static func complete(system: String, user: String, maxTokens: Int = 900) async -> String? {
        guard let cfg = AIConfig.load() else { return nil }
        let base = cfg.baseURL.hasSuffix("/") ? cfg.baseURL : cfg.baseURL + "/"
        guard let url = URL(string: base + "chat/completions") else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(cfg.apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 60

        let body: [String: Any] = [
            "model": cfg.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ],
            "temperature": 0.2,
            "max_tokens": maxTokens,
            "stream": false
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = payload

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let msg = choices.first?["message"] as? [String: Any],
                  let text = msg["content"] as? String else { return nil }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    public static func cleanupAdvice(context: String) async -> String? {
        let system = """
        你是 macOS 磁盘清理顾问。只能依据用户提供的扫描数据给建议。
        数据里没有的东西不要编造，不确定就直说不确定。
        输出中文，分点，每行一条，格式：能省多少 → 做什么 → 风险。
        只给建议，不要给破坏性命令。
        """
        return await complete(system: system, user: context)
    }
}

/// 把扫描结果压成一段可交给模型的上下文（只有聚合数字，没有个人数据内容）。
public enum AIContext {
    public static func build(items: [ScanItem], wechat: WeChatPlan?, free: Int64, total: Int64) -> String {
        var s = "磁盘：可用 \(Fmt.bytes(free)) / 总计 \(Fmt.bytes(total))\n"
        s += "\n可清理候选（按大小降序）：\n"
        for g in ScanGroup.build(items).prefix(12) {
            let count = g.items.compactMap(\.treadmill?.count).max() ?? 0
            let tm = count > 0 ? " 已清\(count)次" : ""
            s += "- \(g.title)：\(Fmt.bytes(g.bytes)) [\(g.tier.title)]\(tm)\n"
        }
        if let w = wechat, w.installed {
            s += "\n微信专清：总 \(Fmt.bytes(w.totalBytes))；低风险可清 \(Fmt.bytes(w.suggestedBytes))"
            s += "（\(w.suggestedFiles) 个文件）；需窗口 \(Fmt.bytes(w.windowBytes))；永不清 \(Fmt.bytes(w.neverBytes))\n"
            s += "微信分类：" + w.kinds.prefix(8).map { "\($0.name) \(Fmt.bytes($0.bytes))" }.joined(separator: "、") + "\n"
        }
        return s
    }
}


/// 查询三方 API 的模型列表（OpenAI 兼容的 GET /models）。
public enum AIModels {
    public static func list() async -> [String] {
        guard let cfg = AIConfig.load() else { return [] }
        let base = cfg.baseURL.hasSuffix("/") ? cfg.baseURL : cfg.baseURL + "/"
        guard let url = URL(string: base + "models") else { return [] }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(cfg.apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 30
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["data"] as? [[String: Any]] else { return [] }
        let ids = arr.compactMap { $0["id"] as? String }
        return Array(Set(ids)).sorted()
    }
}

extension AIConfig {
    /// 把选中的模型写回 ~/.config/sweep/ai.json
    @discardableResult
    public static func saveModel(_ model: String) -> Bool {
        let path = AI.configPath
        var obj: [String: Any] = [:]
        if let data = FileManager.default.contents(atPath: path),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj = o
        } else {
            guard let cur = AIConfig.load() else { return false }
            obj = ["base_url": cur.baseURL, "api_key": cur.apiKey, "model": cur.model]
        }
        obj["model"] = model
        guard let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) else { return false }
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: out,
                                       attributes: [.posixPermissions: 0o600])
        return true
    }
}
