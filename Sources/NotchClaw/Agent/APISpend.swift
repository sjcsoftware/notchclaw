import Foundation

/// The stretch of time the spend in the header covers.
enum SpendPeriod: String, CaseIterable, Identifiable {
    case today, week, month
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: return "Today"
        case .week: return "Last 7 days"
        case .month: return "This month"
        }
    }
    /// The dim caption next to the amount.
    var caption: String {
        switch self {
        case .today: return "today"
        case .week: return "7 days"
        case .month: return "this month"
        }
    }

    /// First day of the period, as the gateway's `YYYY-MM-DD`.
    func startDate(now: Date = Date(), calendar: Calendar = .spend) -> String {
        switch self {
        case .today: return calendar.dayKey(now)
        case .week: return calendar.dayKey(calendar.date(byAdding: .day, value: -6, to: now) ?? now)
        case .month: return calendar.dayKey(calendar.dateInterval(of: .month, for: now)?.start ?? now)
        }
    }
}

/// What providers billed by API key cost, per day. OpenClaw works these out from each reply's
/// tokens and the model's list price, so they're estimates, not an invoice.
struct APISpend: Equatable {
    struct Entry: Equatable {
        var date: String
        var provider: String
        var cost: Double
    }

    /// Providers that charge per use. Subscription logins are left out.
    var providers: Set<String>
    var entries: [Entry]
    /// Some replies had no known price, so the real amount is higher.
    var isIncomplete = false

    func total(_ period: SpendPeriod, now: Date = Date(), calendar: Calendar = .spend) -> Double {
        entries(in: period, now: now, calendar: calendar).reduce(0) { $0 + $1.cost }
    }

    /// Cost per provider, most expensive first.
    func byProvider(_ period: SpendPeriod, now: Date = Date(), calendar: Calendar = .spend) -> [(provider: String, cost: Double)] {
        Dictionary(grouping: entries(in: period, now: now, calendar: calendar), by: \.provider)
            .map { ($0.key, $0.value.reduce(0) { $0 + $1.cost }) }
            .filter { $0.cost > 0 }
            .sorted { ($1.cost, $0.provider) < ($0.cost, $1.provider) }
    }

    private func entries(in period: SpendPeriod, now: Date, calendar: Calendar) -> [Entry] {
        let (start, end) = (period.startDate(now: now, calendar: calendar), calendar.dayKey(now))
        return entries.filter { $0.date >= start && $0.date <= end }
    }

    /// `sessions.usage` parameters covering every period, in this Mac's time zone.
    static func requestParams(now: Date = Date(), calendar: Calendar = .spend) -> JSON {
        let minutes = calendar.timeZone.secondsFromGMT(for: now) / 60
        let offset = String(format: "UTC%@%d:%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60)
        let start = SpendPeriod.allCases.map { $0.startDate(now: now, calendar: calendar) }.min()!
        return [
            "agentScope": "all", "limit": 1, "mode": "specific",
            "timeZone": .string(calendar.timeZone.identifier), "utcOffset": .string(offset),
            "startDate": .string(start), "endDate": .string(calendar.dayKey(now)),
        ]
    }

    /// Combines `sessions.usage` with `models.authStatus`. Nil when nothing is billed by API key.
    /// `hasCodexLogin` settles what "openai" means when the gateway can't say how providers are billed.
    static func parse(usage: JSON, auth: JSON?, hasCodexLogin: Bool = false) -> APISpend? {
        guard let aggregates = usage["aggregates"] else { return nil }
        let rows = aggregates["modelDaily"]?.array ?? []
        let entries = rows.compactMap { row -> Entry? in
            guard let date = row["date"]?.text, let provider = row["provider"]?.text?.lowercased(),
                  let cost = row["cost"]?.double
            else { return nil }
            return Entry(date: date, provider: provider, cost: cost)
        }
        let known = auth?["providers"]?.array ?? []
        let providers: Set<String>
        if known.isEmpty {
            // The gateway can't say how providers are billed: go by names that are always logins.
            providers = Set(entries.filter { $0.cost > 0 }.map(\.provider)).filter { !isLogin($0) && !(hasCodexLogin && $0 == "openai") }
        } else {
            providers = Set(known.filter(usesAPIKey).compactMap { $0["provider"]?.text?.lowercased() }).filter { !isLogin($0) }
        }
        guard !providers.isEmpty else { return nil }
        let isIncomplete = (aggregates["byProvider"]?.array ?? []).contains { row in
            row["provider"]?.text.map { providers.contains($0.lowercased()) } == true
                && (row["totals"]?["missingCostEntries"]?.double ?? 0) > 0
        }
        return APISpend(providers: providers, entries: entries.filter { providers.contains($0.provider) }, isIncomplete: isIncomplete)
    }

    /// Provider ids that only exist for subscription logins ("openai-codex", "claude-cli").
    private static func isLogin(_ provider: String) -> Bool {
        provider.contains("codex") || provider.hasSuffix("-cli")
    }

    private static func usesAPIKey(_ provider: JSON) -> Bool {
        let profiles = provider["profiles"]?.array ?? []
        // Newer gateways say which credential they try first; otherwise a login wins over a key.
        if let first = provider["effectiveProfileOrder"]?.array?.first?.string,
           let profile = profiles.first(where: { $0["profileId"]?.string == first }) {
            return profile["type"]?.string == "api_key"
        }
        let types = Set(profiles.compactMap { $0["type"]?.string })
        if types.contains("oauth") || types.contains("token") { return false }
        return types.contains("api_key") || provider["apiKey"]?.isNull == false
    }

    static func format(_ amount: Double) -> String {
        if amount > 0, amount < 0.01 { return "<$0.01" }
        return amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(amount < 1000 ? 2 : 0)))
    }
}

extension Calendar {
    /// Gregorian in the current time zone: the gateway's dates are always Gregorian.
    static var spend: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    func dayKey(_ date: Date) -> String {
        let parts = dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
