import Foundation

/// 模型接口配置。来源优先级：环境变量 > ~/.config/sweep/ai.json
public struct AIConfig: Sendable, Equatable {
    public static let defaultBase = "https://api.deepseek.com"
    public static let defaultModel = "deepseek-chat"

    public var baseURL: String
    public var model: String
    public var apiKey: String

    public init(baseURL: String = AIConfig.defaultBase, model: String = AIConfig.defaultModel, apiKey: String = "") {
        self.baseURL = baseURL; self.model = model; self.apiKey = apiKey
    }

    /// 本机跑的模型（Ollama、LM Studio）不需要密钥
    public var isUsable: Bool { !apiKey.isEmpty || isLocal }
    private var isLocal: Bool { ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) }
    public var host: String { URL(string: normalizedBase)?.host ?? baseURL }

    /// 去掉粘贴时带进来的空格和换行
    public var cleaned: AIConfig {
        AIConfig(baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                 model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                 apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 容忍多余的空格、斜杠，以及直接粘贴的完整接口地址
    var normalizedBase: String {
        var s = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = Self.defaultBase }
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        for tail in ["/chat/completions", "/models"] where s.hasSuffix(tail) { s.removeLast(tail.count) }
        return s
    }

    func request(_ path: String, timeout: TimeInterval) -> URLRequest? {
        guard let url = URL(string: normalizedBase + "/" + path), url.host != nil else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        return req
    }

    public static func load() -> AIConfig? { stored().flatMap { $0.isUsable ? $0 : nil } }

    /// 不管填没填完整都返回，给设置页用
    public static func stored() -> AIConfig? {
        let env = ProcessInfo.processInfo.environment
        if let key = env["SWEEP_AI_KEY"] ?? env["DEEPSEEK_API_KEY"], !key.isEmpty {
            return AIConfig(baseURL: env["SWEEP_AI_BASE"] ?? defaultBase, model: env["SWEEP_AI_MODEL"] ?? defaultModel, apiKey: key)
        }
        guard let obj = readFile() else { return nil }
        return AIConfig(baseURL: obj["base_url"] as? String ?? defaultBase,
                        model: obj["model"] as? String ?? defaultModel,
                        apiKey: obj["api_key"] as? String ?? "")
    }

    private static func readFile() -> [String: Any]? {
        FileManager.default.contents(atPath: AI.configPath)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// 写回配置文件，保留里面其他字段。只有本人可读。
    @discardableResult
    public func save() -> Bool {
        var obj = Self.readFile() ?? [:]
        obj["base_url"] = normalizedBase
        obj["model"] = model.trimmingCharacters(in: .whitespacesAndNewlines)
        obj["api_key"] = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return false }
        let path = AI.configPath
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: path, contents: out, attributes: [.posixPermissions: 0o600]) else { return false }
        // 文件已经存在时上面的权限不生效，再设一次
        return (try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)) != nil
    }

    @discardableResult
    public static func saveModel(_ model: String) -> Bool {
        guard var config = stored() else { return false }
        config.model = model
        return config.save()
    }
}

public enum AI {
    public static var configured: Bool { AIConfig.load() != nil }
    public static var configPath: String { Paths.home + "/.config/sweep/ai.json" }

    /// OpenAI 兼容的 chat/completions 调用。
    public static func complete(system: String, user: String, maxTokens: Int = 900) async -> String? {
        guard let cfg = AIConfig.load() else { return nil }
        guard var req = cfg.request("chat/completions", timeout: 60) else { return nil }
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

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
            s += "\n微信：总 \(Fmt.bytes(w.totalBytes))；缓存 \(Fmt.bytes(w.suggestedBytes))"
            s += "（\(w.suggestedFiles) 个文件）；聊天内容（可自选） \(Fmt.bytes(w.windowBytes))；不可清理 \(Fmt.bytes(w.neverBytes))\n"
            s += "微信分类：" + w.kinds.prefix(8).map { "\($0.name) \(Fmt.bytes($0.bytes))" }.joined(separator: "、") + "\n"
        }
        return s
    }
}

/// 查询接口的模型列表（OpenAI 兼容的 GET /models），也用来检查地址和密钥对不对。
public enum AIModels {
    public enum Answer: Sendable {
        case models([String])
        case failed(String)
    }

    public static func fetch(_ config: AIConfig) async -> Answer {
        guard let req = config.request("models", timeout: 20) else { return .failed("接口地址不正确") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req), let http = resp as? HTTPURLResponse
        else { return .failed("无法连接 \(config.host)") }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: return .failed("密钥无效")
        case 404: return .failed("接口没有模型列表，请手动填写模型")
        default: return .failed("接口返回错误 \(http.statusCode)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["data"] as? [[String: Any]] else { return .failed("接口地址不正确") }
        return .models(Set(arr.compactMap { $0["id"] as? String }).sorted())
    }

    public static func list() async -> [String] {
        guard let cfg = AIConfig.load(), case .models(let list) = await fetch(cfg) else { return [] }
        return list
    }
}
