import AppKit
import LimitsCore
import SwiftUI

// Explicitly use the property wrapper. A standalone Command Line Tools SDK
// can declare SwiftUI's newer @State macro without shipping its plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

struct SettingsView: View {
    enum Pane { case services, menuBar }

    @Bindable var model: AppModel
    @ViewState var pane = Pane.services

    var body: some View {
        TabView(selection: $pane) {
            AccountsPane(model: model)
                .tabItem { Label("Сервисы", systemImage: "person.crop.circle.badge.checkmark") }
                .tag(Pane.services)
            AppearancePane(model: model, settings: model.settings)
                .tabItem { Label("Строка меню", systemImage: "menubar.rectangle") }
                .tag(Pane.menuBar)
        }
        .disabled(model.isDemo)
        .frame(width: 560, height: 560)
        // Dates and numbers follow the language of the app's own texts.
        .environment(\.locale, Locale(identifier: "ru_RU"))
        .sheet(item: $model.reconnecting) { account in
            if let service = Catalog.service(account.serviceID) {
                ConnectSheet(model: model, service: service, account: account)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
            }
        }
    }
}

// MARK: Services

private struct AccountsPane: View {
    let model: AppModel
    @ViewState private var adding: Service?

    private var removalFailed: Binding<Bool> {
        Binding(get: { model.removalProblem != nil }, set: { if !$0 { model.removalProblem = nil } })
    }

    var body: some View {
        Form {
            if !model.accounts.isEmpty {
                Section("Подключены") {
                    ForEach(model.accounts) { account in
                        if let service = Catalog.service(account.serviceID) { row(account, service) }
                    }
                    .onMove(perform: model.move)
                }
            }
            ForEach(Service.Group.allCases, id: \.self) { group in
                Section(group.title) {
                    ForEach(Catalog.services.filter { $0.group == group }) { service in available(service) }
                }
            }
        }
        .formStyle(.grouped)
        .alert("Не удалось изменить аккаунты", isPresented: removalFailed) {} message: { Text(model.removalProblem ?? "") }
        .sheet(item: $adding) {
            ConnectSheet(model: model, service: $0, account: nil).environment(\.locale, Locale(identifier: "ru_RU"))
        }
    }

    private func row(_ account: Account, _ service: Service) -> some View {
        HStack(spacing: 10) {
            Badge(service: service)
            VStack(alignment: .leading, spacing: 2) {
                Text(service.name)
                TextField("Подпись", text: Binding(get: { account.label }, set: { model.rename(account.id, to: $0) }),
                          prompt: Text("Подпись, например «рабочий»"))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if account.manual != nil {
                Button("Изменить") { model.reconnecting = account }
            } else if model.states[account.id]?.error?.wantsSignIn == true {
                Button(service.renewTitle(account)) { model.reconnecting = account }
            }
            Button(role: .destructive) { model.remove(account.id) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Отключить и удалить вход")
                .accessibilityLabel("Отключить \(service.name)")
        }
    }

    private func available(_ service: Service) -> some View {
        HStack(spacing: 10) {
            Badge(service: service)
            Text(service.name)
            Spacer()
            if service.connectors.isEmpty {
                Text("Лимиты недоступны").foregroundStyle(.secondary)
            } else {
                let connected = model.accounts.contains { $0.serviceID == service.id }
                Button(connected ? "Ещё аккаунт" : "Подключить") { adding = service }
            }
        }
    }
}

extension Service {
    /// What the person does when the service no longer lets the app in.
    func renewTitle(_ account: Account) -> String {
        if case .key = connector(account.connectorID)?.kind { return "Заменить ключ" }
        return "Войти"
    }
}

private struct ConnectSheet: View {
    let model: AppModel
    let service: Service
    /// Set when the person signs in again to an account that is already in the list.
    let account: Account?

    @Environment(\.dismiss) private var dismiss
    @ViewState private var choice = ""
    @ViewState private var key = ""
    @ViewState private var problem: String?
    @ViewState private var check: Task<Void, Never>?
    private var isChecking: Bool { check != nil }
    @ViewState private var entry = ManualLimit(remaining: 100, limit: 100, unit: .percent, period: .month,
                                           resetsAt: Date().addingTimeInterval(30 * 86400), enteredAt: Date())

    private var connector: Connector? { service.connector(choice) ?? service.connectors.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Badge(service: service, size: 36)
                Text("Подключить \(service.name)").font(.title3.weight(.semibold))
            }
            if service.connectors.count > 1 {
                Picker("Способ", selection: $choice) {
                    ForEach(service.connectors) { Text($0.title).tag($0.id) }
                }
                .pickerStyle(.radioGroup)
            }
            if let connector { explanation(connector) }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isChecking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Отмена", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if let connector {
                    Button(action: { connect(connector) }) { Text(buttonTitle(connector)) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isChecking || needsKey(connector))
                }
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            choice = account?.connectorID ?? service.connectors.first?.id ?? ""
            if let saved = account?.manual { entry = saved } else { prepareEntry() }
        }
        .onDisappear { check?.cancel() }
        .onChange(of: choice) {
            problem = nil
            if account?.manual == nil { prepareEntry() }
        }
    }

    @ViewBuilder
    private func explanation(_ connector: Connector) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch connector.kind {
            case .web:
                Text("Откроется сайт сервиса, и вы войдёте как обычно. Пароль видит только сайт, а вход хранится на этом Mac.")
                Text("Кнопка «Войти через Google» внутри других приложений часто не срабатывает. Надёжнее войти по почте.")
                    .foregroundStyle(.secondary)
            case .key(let page, let hint):
                Text(hint)
                SecureField("Ключ", text: $key).textFieldStyle(.roundedBorder)
                Link("Где взять ключ", destination: page)
                Text("Ключ хранится в связке ключей этого Mac. Лучше создать отдельный ключ с самыми узкими правами.")
                    .foregroundStyle(.secondary)
            case .program(let name, _):
                Text("Приложение прочитает остаток через вход \(name) на этом Mac и ничего в нём не изменит.")
            case .command(let command):
                CommandSteps(command: command)
            case .claudeStatusLine:
                Text("Приложение добавит свою строку состояния в настройки Claude Code (~/.claude/settings.json). Прежняя строка продолжит работать, а при отключении всё вернётся как было.")
            case .manual(let unit):
                ManualFields(entry: $entry, unit: unit)
            }
            if let caution = connector.caution {
                Text(caution).font(.callout).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func prepareEntry() {
        guard case .manual(let unit) = connector?.kind else { return }
        entry.unit = unit
        entry.limit = unit == .percent ? 100 : 12_000
        entry.remaining = entry.limit
    }

    private func needsKey(_ connector: Connector) -> Bool {
        if case .key = connector.kind { return key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return false
    }

    private func buttonTitle(_ connector: Connector) -> String {
        switch connector.kind {
        case .web: return "Открыть вход"
        case .key, .program, .command, .claudeStatusLine: return "Подключить"
        case .manual: return "Сохранить"
        }
    }

    private func connect(_ connector: Connector) {
        guard !model.isDemo else { return }
        problem = nil
        let id = account?.id ?? UUID()
        if case .web = connector.kind {
            SignInWindow.show(service: service, connector: connector, account: id, model: model) { _ in }
            dismiss()
            return
        }
        if case .manual = connector.kind {
            entry.enteredAt = Date()
            do {
                try model.keepByHand(service: service, connector: connector, entry: entry, id: id)
                dismiss()
            } catch let error as FetchError { problem = error.message }
            catch { problem = error.localizedDescription }
            return
        }
        var secret: String?
        if case .key = connector.kind { secret = key.trimmingCharacters(in: .whitespacesAndNewlines) }
        check = Task {
            defer { check = nil }
            do {
                if case .claudeStatusLine = connector.kind {
                    try await model.connectClaude(service: service, connector: connector, id: id)
                } else {
                    try await model.connect(service: service, connector: connector, secret: secret, id: id)
                }
                dismiss()
            } catch is CancellationError {
                return
            } catch let error as FetchError {
                problem = Self.explain(error, connector)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private static func explain(_ error: FetchError, _ connector: Connector) -> String {
        guard error == .notSignedIn else { return error.message }
        switch connector.kind {
        case .key: return "Сервис не принял ключ. Проверьте, что он скопирован целиком."
        case .program(let name, _): return "Не нашёл входа в \(name) на этом Mac. Откройте \(name), войдите и попробуйте снова."
        case .command(let command): return "\(command.name) установлен, но вход в нём не выполнен. Выполните команду из шага 2."
        case .web, .claudeStatusLine, .manual: return error.message
        }
    }
}

/// What to do in Terminal before the app can ask a service's own program.
private struct CommandSteps: View {
    let command: Command

    var body: some View {
        Text("Остаток сообщит официальная программа сервиса. Приложение не видит вашего входа в неё.")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("1. Установите \(command.name), если его ещё нет:")
                Link("инструкция", destination: command.install)
            }
            Text("2. Войдите в неё командой в Терминале:")
            HStack {
                Text(command.signIn).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button("Скопировать") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command.signIn, forType: .string)
                }
                .controlSize(.small)
            }
            .padding(8)
            .background(.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
            Text("3. Нажмите «Подключить».")
        }
    }
}

private struct ManualFields: View {
    @Binding var entry: ManualLimit
    let unit: LimitsCore.Unit

    var body: some View {
        Text("Сервис не сообщает лимиты другим программам. Впишите остаток, а приложение покажет время до сброса и само начнёт новый период.")
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text(unit == .percent ? "Осталось, %" : "Осталось кредитов")
                TextField("Осталось", value: $entry.remaining, format: .number).labelsHidden()
            }
            if unit != .percent {
                GridRow {
                    Text("Всего за период")
                    TextField("Всего", value: $entry.limit, format: .number).labelsHidden()
                }
            }
            GridRow {
                Text("Период")
                Picker("Период", selection: $entry.period) {
                    ForEach(ManualLimit.Period.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
            GridRow {
                Text("День сброса")
                DatePicker("День сброса", selection: $entry.resetsAt, displayedComponents: .date).labelsHidden()
            }
        }
        .textFieldStyle(.roundedBorder)
    }
}

// MARK: Menu bar

private struct AppearancePane: View {
    let model: AppModel
    @Bindable var settings: AppSettings
    @ViewState private var opensAtLogin = false
    @ViewState private var loginProblem: String?

    var body: some View {
        Form {
            Section("Значок") {
                Picker("Показывать", selection: $settings.menuBarAccount) {
                    Text("Самый маленький остаток").tag(UUID?.none)
                    ForEach(model.accounts) { account in
                        Text(name(account)).tag(UUID?.some(account.id))
                    }
                }
                Toggle("Остаток рядом со значком", isOn: $settings.showsPercent)
            }
            Section("Обновление") {
                Picker("Проверять лимиты", selection: $settings.refreshMinutes) {
                    ForEach([2, 5, 15, 30, 60], id: \.self) { Text("Каждые \($0) мин").tag($0) }
                }
                Toggle("Уведомлять, когда остаётся меньше 10 %", isOn: $settings.notifies)
            }
            Section("Запуск") {
                Toggle("Открывать при входе в систему", isOn: Binding(get: { opensAtLogin }, set: { setOpensAtLogin($0) }))
                if let loginProblem { Text(loginProblem).font(.caption).foregroundStyle(.red) }
                Button("Завершить «Лимиты»") { NSApp.terminate(nil) }
            }
        }
        .formStyle(.grouped)
        .onAppear { opensAtLogin = settings.opensAtLogin }
    }

    private func name(_ account: Account) -> String {
        let service = Catalog.service(account.serviceID)?.name ?? account.serviceID
        return account.label.isEmpty ? service : "\(service) (\(account.label))"
    }

    private func setOpensAtLogin(_ on: Bool) {
        do {
            try settings.setOpensAtLogin(on)
            loginProblem = nil
        } catch {
            loginProblem = "macOS не разрешила: \(error.localizedDescription)"
        }
        opensAtLogin = settings.opensAtLogin
    }
}
