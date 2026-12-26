import LimitsCore
import SwiftUI

extension Level {
    /// Color appears only when something runs low, as it does on the battery icon.
    var color: Color {
        switch self {
        case .empty, .low: return .red
        case .medium: return .orange
        case .high: return .primary.opacity(0.75)
        }
    }
}

extension Color {
    /// The second voice of the panel. The system's secondary gray is too faint on glass over a dark or bright desktop.
    static let quiet = Color.primary.opacity(0.75)

    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct DashboardView: View {
    let model: AppModel
    let space: PanelSpace
    /// Cards that are open from the start.
    var opened: Set<UUID> = []
    var openSettings: () -> Void
    var contentChanged: () -> Void = {}

    /// A long list scrolls instead of running off the screen.
    private static let maxListHeight: CGFloat = 620

    @ViewState private var expanded: Set<UUID> = []
    @ViewState private var listHeight: CGFloat = 0
    @ViewState private var headerHeight: CGFloat = 62

    var body: some View {
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            if model.accounts.isEmpty {
                welcome
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(Service.Group.allCases, id: \.self) { group in
                            section(group)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, listHeight > room ? 28 : 16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                // With a mouse the scroll bar would stand in the panel all the time. The fading edge shows that there is more.
                .scrollIndicators(.never)
                .frame(height: min(listHeight, room))
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: listHeight > room ? 40 : 0)
                    }
                }
            }
        }
        .frame(width: PanelController.width)
        .onAppear { expanded.formUnion(opened) }
        .onChange(of: listHeight) { contentChanged() }
        .onChange(of: space.height) { contentChanged() }
        .onChange(of: model.accounts.isEmpty) { contentChanged() }
    }

    /// The height that is left for the list.
    private var room: CGFloat { min(Self.maxListHeight, space.height - headerHeight) }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Осталось").font(.title3.weight(.semibold))
                Text(summary).font(.caption).foregroundStyle(Color.quiet).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { Task { await model.refresh(byHand: true) } } label: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.pulse, isActive: model.isRefreshing)
            }
            .disabled(model.isRefreshing)
            .help("Обновить сейчас")
            .accessibilityLabel("Обновить сейчас")
            .keyboardShortcut("r")
            Button(action: openSettings) { Image(systemName: "gearshape") }
                .help("Настройки и сервисы")
                .accessibilityLabel("Настройки и сервисы")
                .keyboardShortcut(",")
        }
        .buttonStyle(RoundButtonStyle())
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var summary: String {
        if let headline = model.headline, case .limit(let window) = headline.value {
            return "Меньше всего: \(headline.service.name), \(window.title.lowercasedFirst)"
        }
        if model.accounts.isEmpty { return "Сервисы ещё не подключены" }
        let hasFigures = model.states.values.contains { $0.snapshot != nil }
        return hasFigures ? "На счетах сервисов" : "Лимиты появятся после обновления"
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Войдите в сервисы, которыми пользуетесь, и здесь появятся остатки их лимитов.")
                .foregroundStyle(Color.quiet)
                .fixedSize(horizontal: false, vertical: true)
            Button("Подключить сервис", action: openSettings)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.bottom, 20)
    }

    // MARK: Accounts

    @ViewBuilder
    private func section(_ group: Service.Group) -> some View {
        let rows = model.accounts.compactMap { account in
            Catalog.service(account.serviceID).flatMap { $0.group == group ? (account, $0) : nil }
        }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(group.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.quiet)
                    .padding(.leading, 4)
                ForEach(rows, id: \.0.id) { account, service in
                    AccountCard(service: service, account: account, state: model.states[account.id] ?? AccountState(),
                                now: model.now, isExpanded: expanded.contains(account.id)) {
                        withAnimation(.snappy(duration: 0.2)) { expanded.formSymmetricDifference([account.id]) }
                    } reconnect: {
                        model.reconnecting = account
                        openSettings()
                    }
                }
            }
        }
    }
}

struct AccountCard: View {
    let service: Service
    let account: Account
    let state: AccountState
    let now: Date
    let isExpanded: Bool
    let toggle: () -> Void
    let reconnect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var snapshot: Snapshot? { state.snapshot?.current(at: now) }

    /// The main windows are always in view. The per-model ones open with a click.
    private var windows: [LimitWindow] {
        let all = snapshot?.windows ?? []
        return isExpanded || all.count <= 3 ? all : Array(all.prefix(3))
    }

    private var hiddenCount: Int { (snapshot?.windows.count ?? 0) - windows.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            title
            if !windows.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(windows) { WindowRow(window: $0, now: now) }
                }
                if hiddenCount > 0 {
                    Text("Ещё \(hiddenCount)").font(.caption).foregroundStyle(Color.quiet)
                }
            }
            if let error = state.error { problem(error) }
            if isExpanded { details }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Lighter than the glass in the light look and darker in the dark one, so the text stands out over any desktop.
        .background(colorScheme == .dark ? Color.black.opacity(0.2) : Color.white.opacity(0.25), in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
        .contentShape(.rect(cornerRadius: 16, style: .continuous))
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(isExpanded ? "Свернуть" : "Показать подробности")
        .accessibilityAction(.default, toggle)
    }

    private var title: some View {
        HStack(spacing: 9) {
            Badge(service: service)
            VStack(alignment: .leading, spacing: 0) {
                Text(service.name).font(.body.weight(.medium)).lineLimit(1)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Color.quiet).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if let balance = snapshot?.balances.first {
                Text(Format.amount(balance.amount, balance.unit))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            } else if windows.isEmpty, let figure = snapshot?.figures.first {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Format.amount(figure.amount, figure.unit)).font(.title3.weight(.semibold)).monospacedDigit()
                    Text(figure.title).font(.caption).foregroundStyle(Color.quiet)
                }
            } else if state.isLoading && state.snapshot == nil {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var subtitle: String? {
        let parts = [account.label.isEmpty ? nil : account.label, snapshot?.plan].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func problem(_ error: FetchError) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(error.message(for: service.connector(account.connectorID))).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if error.wantsSignIn {
                Button(action: reconnect) { Text(service.renewTitle(account)).underline() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.primary)
            }
        }
        .font(.caption)
        .foregroundStyle(Color.quiet)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array((snapshot?.balances ?? []).dropFirst())) { fact($0.title, Format.amount($0.amount, $0.unit)) }
            ForEach(snapshot?.figures ?? []) { fact($0.title, Format.amount($0.amount, $0.unit)) }
            if let note = snapshot?.note {
                Text(note).font(.caption).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            }
            if let fetchedAt = state.snapshot?.fetchedAt { fact("Обновлено", Format.age(of: fetchedAt, now: now)) }
            if let page = service.usagePage {
                Link(destination: page) { Text("Открыть на сайте").underline() }
                    .font(.caption)
                    .foregroundStyle(Color.primary)
            }
        }
        .padding(.top, 2)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Color.quiet)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.caption)
    }
}

/// One limit: its name, a bar of what is left, the share, and the time until the reset.
/// Only the bar takes a color: red figures are hard to read on glass.
/// The columns have fixed widths, so the bars line up from card to card.
struct WindowRow: View {
    let window: LimitWindow
    let now: Date

    var body: some View {
        HStack(spacing: 10) {
            Text(window.title)
                .font(.callout)
                .foregroundStyle(Color.quiet)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(width: 88, alignment: .leading)
            if window.isOutdated {
                Text("обновился, новых данных ещё нет")
                    .font(.caption)
                    .foregroundStyle(Color.quiet)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                RemainingBar(fraction: window.remainingFraction, color: window.level.color)
                Text(Format.percent(window.remainingFraction))
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
                Text(window.resetsAt.map { Format.countdown(to: $0, now: now) } ?? "")
                    .font(.caption)
                    .foregroundStyle(Color.quiet)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: 62, alignment: .trailing)
            }
        }
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var spoken: String {
        if window.isOutdated { return "\(window.title): обновился, новых данных ещё нет" }
        return "\(window.title): осталось \(Format.percent(window.remainingFraction)). \(Format.reset(window.resetsAt, now: now) ?? "")"
    }

    private var help: String {
        if window.isOutdated { return "Время сброса прошло. Остаток появится, когда сервис ответит." }
        var lines: [String] = []
        if let used = window.used, let limit = window.limit {
            lines.append("Осталось \(Format.amount(max(limit - used, 0), window.unit)) из \(Format.amount(limit, window.unit))")
        }
        if let reset = Format.reset(window.resetsAt, now: now) { lines.append(reset.uppercasedFirst) }
        return lines.joined(separator: "\n")
    }
}

struct RemainingBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.12))
                if fraction > 0 {
                    Capsule().fill(color).frame(width: max(space.size.width * fraction, 6))
                }
            }
        }
        .frame(height: 6)
    }
}

struct Badge: View {
    let service: Service
    var size: CGFloat = 28

    var body: some View {
        Text(service.monogram)
            .font(.system(size: size * 0.43, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: service.tint).gradient, in: .rect(cornerRadius: size * 0.29, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct RoundButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .frame(width: 28, height: 28)
            .background(.primary.opacity(configuration.isPressed ? 0.16 : 0.08), in: .circle)
            .contentShape(.circle)
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
    var uppercasedFirst: String { prefix(1).uppercased() + dropFirst() }
}
