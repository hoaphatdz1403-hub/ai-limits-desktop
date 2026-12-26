import Foundation

/// The prepaid API of xAI, read with a management key.
enum XAI {
    static func fetch(_ context: FetchContext) async throws -> Snapshot {
        let key = try context.requireSecret()
        let about = try await read("https://management-api.x.ai/auth/management-keys/validation", key, context)
        guard let team = about["scope"].string == "SCOPE_TEAM" ? about["scopeId"].string : about["teamId"].string,
              team.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            throw FetchError.forbidden("Ключ относится ко всей организации. Создайте ключ управления для команды.")
        }
        let billing = "https://management-api.x.ai/v1/billing/teams/\(team)"
        let balance = try await read("\(billing)/prepaid/balance", key, context)
        // Spending reaches the balance only when the month closes. The invoice preview has the rest.
        let preview = try? await read("\(billing)/postpaid/invoice/preview", key, context)
        return try parse(balance: balance, preview: preview, now: context.now)
    }

    private static func read(_ address: String, _ key: String, _ context: FetchContext) async throws -> JSON {
        guard let url = URL(string: address) else { throw FetchError.offline }
        let response = try await context.get(url, bearer: key)
        if response.status == 403 { throw FetchError.forbidden("Нужен ключ управления xAI с доступом к оплате, а не обычный ключ API") }
        return try response.checked().json()
    }

    static func parse(balance: JSON, preview: JSON?, now: Date) throws -> Snapshot {
        // The ledger counts purchases as negative cents.
        guard let ledger = balance["total"]["val"].double else { throw FetchError.badFormat("нет баланса") }
        var cents = -ledger
        var note: String? = "Расход этого месяца xAI учтёт позже."
        if let invoice = preview?["coreInvoice"], let due = invoice["amountAfterVat"].double {
            cents -= due - (invoice["prepaidCreditsUsed"]["val"].double ?? 0)
            note = nil
        }
        return Snapshot(balances: [Balance(id: "prepaid", title: "Баланс", amount: cents / 100, unit: .money("USD"))],
                        note: note, fetchedAt: now)
    }
}
