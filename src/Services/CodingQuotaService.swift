import Foundation

/// 云端编码模型账户里还剩多少钱。
/// 只查厂商公开的余额接口；没有公开接口的厂商不猜、不编。
struct CodingQuota: Equatable {
    /// 已经带币种符号，例如 ¥12.34 / $3.20
    let display: String
    /// 一行补充：赠送 / 充值 / 已用
    let note: String
    let updatedAt: Date
}

enum CodingQuotaError: LocalizedError {
    case unsupported
    case noKey
    case badURL
    case http(Int, String)
    case empty

    var errorDescription: String? {
        switch self {
        case .unsupported: return "这个服务商没有公开余额接口"
        case .noKey: return "还没填 API Key"
        case .badURL: return "接口地址不对"
        case .http(let code, _):
            switch code {
            case 401: return "API Key 无效或已过期"
            case 403: return "这个 Key 没有查询余额的权限"
            case 429: return "查询太频繁，稍后再试"
            default: return "余额接口返回 \(code)"
            }
        case .empty: return "余额接口没有返回可读数字"
        }
    }
}

enum CodingQuotaService {

    static func fetch(_ config: CodingModelConfig) async throws -> CodingQuota {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CodingQuotaError.noKey }
        switch config.presetId {
        case "deepseek": return try await deepSeek(config, key: key)
        case "moonshot": return try await moonshot(config, key: key)
        case "siliconflow": return try await siliconFlow(config, key: key)
        case "openrouter": return try await openRouter(config, key: key)
        default: throw CodingQuotaError.unsupported
        }
    }

    // MARK: - 厂商适配

    private static func deepSeek(_ config: CodingModelConfig, key: String) async throws -> CodingQuota {
        guard let base = URL(string: config.baseURL), let host = base.host else {
            throw CodingQuotaError.badURL
        }
        let url = URL(string: "https://\(host)/user/balance")!
        let json = try await getJSON(url, key: key)
        let infos = json["balance_infos"] as? [[String: Any]] ?? []
        guard let info = infos.first(where: { ($0["currency"] as? String) == "CNY" }) ?? infos.first else {
            throw CodingQuotaError.empty
        }
        let currency = (info["currency"] as? String) ?? "CNY"
        let total = number(info["total_balance"])
        guard let total else { throw CodingQuotaError.empty }
        let granted = number(info["granted_balance"])
        let topped = number(info["topped_up_balance"])
        var parts: [String] = []
        if let granted { parts.append("赠送 \(money(granted, currency))") }
        if let topped { parts.append("充值 \(money(topped, currency))") }
        return CodingQuota(display: money(total, currency),
                           note: parts.isEmpty ? "账户可用余额" : parts.joined(separator: " · "),
                           updatedAt: Date())
    }

    private static func moonshot(_ config: CodingModelConfig, key: String) async throws -> CodingQuota {
        let url = URL(string: "https://api.moonshot.cn/v1/users/me/balance")!
        let json = try await getJSON(url, key: key)
        let data = (json["data"] as? [String: Any]) ?? json
        guard let available = number(data["available_balance"]) else { throw CodingQuotaError.empty }
        let cash = number(data["cash_balance"])
        let voucher = number(data["voucher_balance"])
        var parts: [String] = []
        if let cash { parts.append("现金 \(money(cash, "CNY"))") }
        if let voucher, voucher > 0 { parts.append("代金券 \(money(voucher, "CNY"))") }
        return CodingQuota(display: money(available, "CNY"),
                           note: parts.isEmpty ? "账户可用余额" : parts.joined(separator: " · "),
                           updatedAt: Date())
    }

    private static func siliconFlow(_ config: CodingModelConfig, key: String) async throws -> CodingQuota {
        guard let base = URL(string: config.baseURL), let host = base.host else {
            throw CodingQuotaError.badURL
        }
        let url = URL(string: "https://\(host)/v1/user/info")!
        let json = try await getJSON(url, key: key)
        let data = (json["data"] as? [String: Any]) ?? json
        guard let total = number(data["totalBalance"]) ?? number(data["balance"]) else {
            throw CodingQuotaError.empty
        }
        let charge = number(data["chargeBalance"])
        return CodingQuota(display: money(total, "CNY"),
                           note: charge.map { "充值余额 \(money($0, "CNY"))" } ?? "账户可用余额",
                           updatedAt: Date())
    }

    private static func openRouter(_ config: CodingModelConfig, key: String) async throws -> CodingQuota {
        guard let base = URL(string: config.baseURL), let host = base.host else {
            throw CodingQuotaError.badURL
        }
        let url = URL(string: "https://\(host)/api/v1/credits")!
        let json = try await getJSON(url, key: key)
        let data = (json["data"] as? [String: Any]) ?? json
        guard let credits = number(data["total_credits"]),
              let usage = number(data["total_usage"]) else { throw CodingQuotaError.empty }
        let left = max(0, credits - usage)
        return CodingQuota(display: money(left, "USD"),
                           note: "已用 \(money(usage, "USD")) · 总额 \(money(credits, "USD"))",
                           updatedAt: Date())
    }

    // MARK: - 网络与格式化

    private static func getJSON(_ url: URL, key: String) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw CodingQuotaError.http(code, String(body.prefix(160)))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CodingQuotaError.empty
        }
        return json
    }

    private static func number(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String {
            return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func money(_ value: Double, _ currency: String) -> String {
        let symbol: String
        switch currency.uppercased() {
        case "USD": symbol = "$"
        case "CNY", "RMB": symbol = "¥"
        default: symbol = currency.uppercased() + " "
        }
        return symbol + String(format: "%.2f", value)
    }
}
