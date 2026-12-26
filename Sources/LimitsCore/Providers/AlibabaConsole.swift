import Foundation

/// Token Plan and Coding Plan as the web consoles show them. The three consoles differ
/// only in their addresses and names.
struct AlibabaConsole: Sendable {
    let origin: String
    let gateway: String
    let action: String
    let region: String
    let tokenPlanSite: String
    let codingPlanSite: String
    let codingPlanProduct: String

    static let international = AlibabaConsole(
        origin: "https://modelstudio.console.alibabacloud.com", gateway: "https://bailian-singapore-cs.alibabacloud.com",
        action: "IntlBroadScopeAspnGateway", region: "ap-southeast-1",
        // The missing letter is how the console itself spells it.
        tokenPlanSite: "MODELSTUDIO_ALBABACLOUD", codingPlanSite: "MODELSTUDIO_ALIBABACLOUD",
        codingPlanProduct: "sfm_codingplan_public_intl")

    static let china = AlibabaConsole(
        origin: "https://bailian.console.aliyun.com", gateway: "https://bailian-cs.console.aliyun.com",
        action: "BroadScopeAspnGateway", region: "cn-beijing",
        tokenPlanSite: "BAILIAN_ALIYUN", codingPlanSite: "BAILIAN_ALIYUN", codingPlanProduct: "sfm_codingplan_public_cn")

    static let qwen = AlibabaConsole(
        origin: "https://home.qwencloud.com", gateway: "https://cs-data.qwencloud.com",
        action: "IntlBroadScopeAspnGateway", region: "ap-southeast-1",
        tokenPlanSite: "QWENCLOUD", codingPlanSite: "QWENCLOUD", codingPlanProduct: "")

    func fetchTokenPlan(_ context: FetchContext) async throws -> Snapshot {
        let answer = try await call("zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage", [:], site: tokenPlanSite, context)
        guard let usage = Self.find(answer, where: { $0.keys.contains { $0.hasPrefix("per") && $0.hasSuffix("Percentage") } }) else {
            throw Self.reason(answer, orElse: "На этом аккаунте нет Token Plan")
        }
        return try AlibabaPlan.parseTokenPlan(usage, now: context.now)
    }

    func fetchCodingPlan(_ context: FetchContext) async throws -> Snapshot {
        let request: [String: Any] = ["queryCodingPlanInstanceInfoRequest": ["commodityCode": codingPlanProduct, "onlyLatestOne": true]]
        let answer = try await call("zeldaEasy.broadscope-bailian.codingPlan.queryCodingPlanInstanceInfoV2", request, site: codingPlanSite, context)
        guard let quota = Self.find(answer, where: { $0["per5HourTotalQuota"] != nil || $0["perBillMonthTotalQuota"] != nil }) else {
            throw Self.reason(answer, orElse: "На этом аккаунте нет Coding Plan")
        }
        return try Self.parseCodingPlan(quota, now: context.now)
    }

    static func parseCodingPlan(_ quota: JSON, now: Date) throws -> Snapshot {
        // The site and the command line program send the same figures under different names.
        var fields: [String: JSON] = [:]
        for window in ["per5Hour", "perWeek", "perBillMonth"] {
            fields[window] = .object(["usedQuota": quota["\(window)UsedQuota"], "totalQuota": quota["\(window)TotalQuota"],
                                      "resetTime": quota["\(window)QuotaNextRefreshTime"]])
        }
        return try AlibabaPlan.parseCodingPlan(.object(fields), now: now)
    }

    private func call(_ api: String, _ data: [String: Any], site: String, _ context: FetchContext) async throws -> JSON {
        guard let about = URL(string: "\(origin)/tool/user/info.json"), let host = URL(string: origin)?.host else { throw FetchError.offline }
        let user = try await context.get(about).signedIn().json()
        guard let token = user["data"]["secToken"].string else { throw FetchError.notSignedIn }

        var inner = data
        inner["cornerstoneParam"] = ["feTraceId": UUID().uuidString.lowercased(), "feURL": origin, "protocol": "V2",
                                     "console": "ONE_CONSOLE", "productCode": "p_efm", "domain": host, "consoleSite": site]
        let params = try JSONSerialization.data(withJSONObject: ["Api": api, "V": "1.0", "Data": inner], options: [.sortedKeys, .withoutEscapingSlashes])
        let form = Self.form([("product", "sfm_bailian"), ("action", action), ("region", region), ("language", "en-US"),
                              ("sec_token", token), ("params", String(decoding: params, as: UTF8.self))])
        guard let url = URL(string: "\(gateway)/data/api.json?action=\(action)&product=sfm_bailian&api=\(api)&_v=undefined") else {
            throw FetchError.offline
        }
        let request = HTTPRequest("POST", url, headers: ["Accept": "application/json", "Content-Type": "application/x-www-form-urlencoded"], body: form)
        let answer = try await context.http.send(request).signedIn().json()
        try Self.checkSignIn(answer)
        return answer
    }

    /// The consoles report a missing sign-in with status 200 and a code inside.
    static func checkSignIn(_ answer: JSON) throws {
        let signedOut = ["ConsoleNeedLogin", "BailianGateway.Login.NotLogined", "NO_LOGIN"]
        if codes(in: answer).contains(where: signedOut.contains) { throw FetchError.notSignedIn }
    }

    /// Other problems come with status 200 as well. Without a problem, there is simply no plan.
    static func reason(_ answer: JSON, orElse noPlan: String) -> FetchError {
        let fine = ["", "0", "200", "ok", "success"]
        guard let code = codes(in: answer).first(where: { !fine.contains($0.lowercased()) }) else { return .nothingToShow(noPlan) }
        return .nothingToShow("Сайт ответил ошибкой «\(code.prefix(60))». Попробую позже.")
    }

    private static func codes(in answer: JSON) -> [String] {
        [answer, answer["data"], answer["data"]["DataV2"]["data"]].flatMap { place in
            ["code", "errorCode"].compactMap { place[$0].string }
        }
    }

    /// The figures sit at different depths, and sometimes as text inside the answer.
    static func find(_ json: JSON, depth: Int = 0, where matches: ([String: JSON]) -> Bool) -> JSON? {
        guard depth < 10 else { return nil }
        switch json {
        case .object(let fields):
            if matches(fields) { return json }
            for key in fields.keys.sorted() {
                if let found = find(fields[key] ?? .null, depth: depth + 1, where: matches) { return found }
            }
        case .array(let items):
            for item in items { if let found = find(item, depth: depth + 1, where: matches) { return found } }
        case .string(let text) where text.hasPrefix("{") || text.hasPrefix("["):
            if let inner = try? JSON(data: Data(text.utf8)) { return find(inner, depth: depth + 1, where: matches) }
        default: break
        }
        return nil
    }

    static func form(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = fields.map { name, value in "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
        return Data(pairs.joined(separator: "&").utf8)
    }
}
