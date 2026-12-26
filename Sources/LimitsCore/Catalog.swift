import Foundation

/// Every service that the app knows, in the order in which the settings list them.
public enum Catalog {
    public static func service(_ id: String) -> Service? { services.first { $0.id == id } }

    private static func byHand(_ unit: Unit = .percent) -> Connector {
        Connector(id: "manual", title: "Вести вручную", kind: .manual(unit: unit)) { _ in throw FetchError.notSignedIn }
    }

    public static let services: [Service] = [
        // MARK: Subscriptions

        Service(id: "chatgpt", name: "ChatGPT", group: .subscription, monogram: "G", tint: 0x10A37F,
                usagePage: URL(web: "https://chatgpt.com/codex/settings/usage"), connectors: [
            Connector(id: "site", title: "Войти на chatgpt.com",
                      kind: .web(signIn: URL(web: "https://chatgpt.com/auth/login"), origin: URL(web: "https://chatgpt.com/")),
                      caution: "OpenAI не описывает такой доступ для других программ. Официальный способ: через Codex.",
                      fetch: ChatGPT.fetchFromSite),
            Connector(id: "codex", title: "Через Codex на этом Mac", kind: .command(ChatGPT.codex), fetch: ChatGPT.fetchFromCodex),
        ]),
        Service(id: "claude", name: "Claude", group: .subscription, monogram: "C", tint: 0xD97757,
                usagePage: URL(web: "https://claude.ai/settings/usage"), connectors: [
            Connector(id: "claude-code", title: "Через Claude Code на этом Mac", kind: .claudeStatusLine,
                      caution: "Anthropic не разрешает другим программам входить в claude.ai, поэтому лимиты передаёт сам Claude Code.",
                      fetch: Claude.fetch),
            byHand(),
        ]),
        Service(id: "grok", name: "Grok и Grok Build", group: .subscription, monogram: "X", tint: 0x3A3A3C,
                usagePage: URL(web: "https://grok.com/dashboard"), connectors: [
            Connector(id: "grok-cli", title: "Через Grok Build на этом Mac", kind: .command(Grok.command),
                      caution: "У Grok и Grok Build один общий недельный лимит, поэтому карточка одна.", fetch: Grok.fetch),
            byHand(),
        ]),
        Service(id: "gemini", name: "Gemini", group: .subscription, monogram: "Ge", tint: 0x4285F4,
                usagePage: URL(web: "https://gemini.google.com/usage"), connectors: [
            Connector(id: "antigravity", title: "Через Antigravity на этом Mac", kind: .command(Antigravity.command),
                      caution: "Это лимиты Gemini в Antigravity. Лимит чата на gemini.google.com Google считает отдельно.",
                      fetch: Antigravity.fetch),
            byHand(),
        ]),
        Service(id: "muse", name: "Muse", group: .subscription, monogram: "M", tint: 0x0866FF,
                usagePage: URL(web: "https://muse.ai/"), connectors: [
            Connector(id: "site", title: "Войти на muse.ai", kind: .web(signIn: URL(web: "https://muse.ai/"), origin: URL(web: "https://muse.ai/")),
                      caution: "Meta не описывает такой доступ. После обновлений сайта он может перестать работать.", fetch: Muse.fetch),
            Connector(id: "muse-code", title: "Через Muse Code на этом Mac", kind: .command(MuseCode.command), fetch: MuseCode.fetch),
            byHand(),
        ]),
        Service(id: "kimi", name: "Kimi", group: .subscription, monogram: "K", tint: 0x1F5EFF,
                usagePage: URL(web: "https://www.kimi.com/code/console"), connectors: [
            Connector(id: "kimi-ai", title: "Ключ с kimi.ai",
                      kind: .key(page: URL(web: "https://www.kimi.ai/code/console"), hint: "Создайте ключ Kimi Code в консоли kimi.ai и вставьте его сюда."),
                      fetch: { try await Kimi.fetch($0, host: "api.kimi.ai") }),
            Connector(id: "kimi-com", title: "Ключ с kimi.com (Китай)",
                      kind: .key(page: URL(web: "https://www.kimi.com/code/console"), hint: "Создайте ключ Kimi Code в консоли kimi.com и вставьте его сюда."),
                      fetch: { try await Kimi.fetch($0, host: "api.kimi.com") }),
        ]),
        Service(id: "opencode-go", name: "OpenCode Go", group: .subscription, monogram: "O", tint: 0x6E56CF,
                usagePage: URL(web: "https://opencode.ai/console"), connectors: [
            Connector(id: "key", title: "Ключ OpenCode",
                      kind: .key(page: URL(web: "https://opencode.ai/console"), hint: "В консоли OpenCode откройте меню аккаунта, затем API keys. Хватит права «Models only»."),
                      fetch: OpenCodeGo.fetch),
        ]),
        Service(id: "qwen-token-plan", name: "Qwen Token Plan", group: .subscription, monogram: "Q", tint: 0x615CED,
                usagePage: URL(web: "https://home.qwencloud.com/analytics/token-plan"), connectors: [
            Connector(id: "site", title: "Войти на qwencloud.com",
                      kind: .web(signIn: URL(web: "https://home.qwencloud.com/analytics/token-plan"), origin: URL(web: "https://home.qwencloud.com/")),
                      caution: "Qwen Cloud не описывает такой доступ. После обновлений сайта он может перестать работать.",
                      fetch: AlibabaConsole.qwen.fetchTokenPlan),
            Connector(id: "cli", title: "Через QwenCloud CLI на этом Mac", kind: .command(QwenTokenPlan.command), fetch: QwenTokenPlan.fetch),
        ]),
        alibaba(id: "alibaba-token-plan", name: "Alibaba Token Plan", monogram: "A", command: AlibabaPlan.tokenPlan,
                fromCommand: AlibabaPlan.fetchTokenPlan, fromSite: { try await $0.fetchTokenPlan($1) }),
        alibaba(id: "alibaba-coding-plan", name: "Alibaba Coding Plan", monogram: "Ac", command: AlibabaPlan.codingPlan,
                fromCommand: AlibabaPlan.fetchCodingPlan, fromSite: { try await $0.fetchCodingPlan($1) }),
        Service(id: "nous", name: "Nous Research (Hermes)", group: .subscription, monogram: "N", tint: 0x2F6F5E,
                usagePage: URL(web: "https://portal.nousresearch.com/usage"), connectors: [
            Connector(id: "hermes", title: "Через Hermes Agent на этом Mac",
                      kind: .program(name: "Hermes", files: ["~/.hermes/auth.json", "~/.hermes/profiles/*/auth.json", "~/.hermes/shared/nous_auth.json"]),
                      caution: "Правила Nous ограничивают автоматические запросы. Приложение только читает остаток и делает это редко.",
                      fetch: Nous.fetch),
            byHand(),
        ]),
        Service(id: "elevenlabs", name: "ElevenLabs", group: .subscription, monogram: "11", tint: 0x505058,
                usagePage: URL(web: "https://elevenlabs.io/app/subscription"), connectors: [
            Connector(id: "key", title: "Ключ ElevenLabs",
                      kind: .key(page: URL(web: "https://elevenlabs.io/app/developers/api-keys"), hint: "Для ключа нужен только доступ к данным пользователя (User → Access)."),
                      fetch: ElevenLabs.fetch),
        ]),
        Service(id: "hark", name: "Hark", group: .subscription, monogram: "H", tint: 0xB5651D,
                usagePage: URL(web: "https://hark.com/"), connectors: [byHand()]),
        Service(id: "nubobot", name: "NuboBot", group: .subscription, monogram: "Nb", tint: 0x1D8FA3,
                usagePage: URL(web: "https://siteglade.com/NuboBot"), connectors: [byHand(.credits)]),

        // MARK: Balances

        Service(id: "deepseek", name: "DeepSeek", group: .api, monogram: "D", tint: 0x4D6BFE,
                usagePage: URL(web: "https://platform.deepseek.com/usage"), connectors: [
            Connector(id: "key", title: "Ключ DeepSeek",
                      kind: .key(page: URL(web: "https://platform.deepseek.com/api_keys"), hint: "Подойдёт обычный ключ API."), fetch: DeepSeek.fetch),
        ]),
        Service(id: "openrouter", name: "OpenRouter", group: .api, monogram: "OR", tint: 0x6467F2,
                usagePage: URL(web: "https://openrouter.ai/settings/credits"), connectors: [
            Connector(id: "key", title: "Ключ OpenRouter",
                      kind: .key(page: URL(web: "https://openrouter.ai/settings/management-keys"),
                                 hint: "Для баланса нужен ключ управления с правом Billing: Read Only. Обычный ключ покажет только свой лимит и расход."),
                      fetch: OpenRouter.fetch),
        ]),
        Service(id: "xai-api", name: "Grok API (xAI)", group: .api, monogram: "xA", tint: 0x55555A,
                usagePage: URL(web: "https://console.x.ai/"), connectors: [
            Connector(id: "key", title: "Ключ управления xAI",
                      kind: .key(page: URL(web: "https://console.x.ai/team/default/management-keys"),
                                 hint: "Нужен ключ управления (Management Key). Обычный ключ API баланс не видит."), fetch: XAI.fetch),
        ]),
        Service(id: "moonshot-api", name: "Kimi API (Moonshot)", group: .api, monogram: "Mo", tint: 0x16191E,
                usagePage: URL(web: "https://platform.kimi.ai/"), connectors: [
            Connector(id: "global", title: "Ключ с platform.kimi.ai",
                      kind: .key(page: URL(web: "https://platform.kimi.ai/"), hint: "Подойдёт обычный ключ API. Баланс в долларах."),
                      fetch: { try await Moonshot.fetch($0, host: "api.moonshot.ai", currency: "USD") }),
            Connector(id: "china", title: "Ключ с platform.kimi.com (Китай)",
                      kind: .key(page: URL(web: "https://platform.kimi.com/"), hint: "Подойдёт обычный ключ API. Баланс в юанях."),
                      fetch: { try await Moonshot.fetch($0, host: "api.moonshot.cn", currency: "CNY") }),
        ]),
        Service(id: "openai-api", name: "OpenAI API", group: .api, monogram: "OA", tint: 0x0E8A6B,
                usagePage: URL(web: "https://platform.openai.com/settings/organization/billing/overview"), connectors: [
            Connector(id: "key", title: "Ключ администратора OpenAI",
                      kind: .key(page: URL(web: "https://platform.openai.com/settings/organization/admin-keys"),
                                 hint: "Нужен ключ администратора (sk-admin-…). OpenAI отдаёт расход за месяц, но не остаток."), fetch: OpenAIAPI.fetch),
        ]),
        Service(id: "claude-api", name: "Claude API", group: .api, monogram: "Ca", tint: 0xB85C3E,
                usagePage: URL(web: "https://platform.claude.com/settings/billing"), connectors: [
            Connector(id: "key", title: "Ключ администратора Anthropic",
                      kind: .key(page: URL(web: "https://platform.claude.com/keys/admin-keys"),
                                 hint: "Нужен ключ администратора (sk-ant-admin…). Anthropic отдаёт расход за месяц, но не остаток."), fetch: ClaudeAPI.fetch),
        ]),
    ]

    private static func alibaba(id: String, name: String, monogram: String, command: Command,
                                fromCommand: @escaping @Sendable (FetchContext) async throws -> Snapshot,
                                fromSite: @escaping @Sendable (AlibabaConsole, FetchContext) async throws -> Snapshot) -> Service {
        let caution = "Alibaba не описывает такой доступ. После обновлений сайта он может перестать работать."
        let global = URL(web: "https://modelstudio.console.alibabacloud.com/")
        let china = URL(web: "https://bailian.console.aliyun.com/")
        return Service(id: id, name: name, group: .subscription, monogram: monogram, tint: 0xFF6A00,
                       usagePage: URL(web: "https://modelstudio.console.alibabacloud.com/ap-southeast-1/subscription/token-plan"), connectors: [
            Connector(id: "global", title: "Войти на alibabacloud.com", kind: .web(signIn: global, origin: global), caution: caution,
                      fetch: { try await fromSite(.international, $0) }),
            Connector(id: "china", title: "Войти на aliyun.com (Китай)", kind: .web(signIn: china, origin: china), caution: caution,
                      fetch: { try await fromSite(.china, $0) }),
            Connector(id: "cli", title: "Через Bailian CLI на этом Mac", kind: .command(command), fetch: fromCommand),
        ])
    }
}
