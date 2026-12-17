import Charts
import ShiftCore
import SwiftUI

struct AnalyticsView: View {
    private enum Series: String, CaseIterable {
        case quota = "Quota", tokens = "Tokens", lines = "Lines", work = "Work"
    }

    private enum Work: String, CaseIterable {
        case outcomes = "Completed outcomes", checks = "Passed checks", turns = "Completed turns"
        case commits = "Observed commits", edits = "Successful edits"
        case reviews = "Completed reviews", plans = "Completed plans"

        func count(_ value: WorkVolume) -> Int {
            switch self {
            case .outcomes: value.completedOutcomes
            case .checks: value.checksPassed
            case .turns: value.completedTurns
            case .commits: value.commits
            case .edits: value.edits
            case .reviews: value.outcomes[Role.reviewer.rawValue] ?? 0
            case .plans: value.outcomes[Role.planner.rawValue] ?? 0
            }
        }
    }

    private struct Point: Identifiable {
        let account: String
        let date: Date
        let value: Double
        var id: String { account + ":" + String(date.timeIntervalSinceReferenceDate) }
    }

    @ObservedObject var model: Dashboard
    @State private var report: AnalyticsReport?
    @State private var days = 30
    @State private var series = Series.quota
    @State private var work = Work.turns
    @State private var weekly = true
    @State private var tokenComponent = 0
    @State private var removals = false
    @State private var account = ""
    @State private var selectedDate: Date?
    @State private var scan = 0
    @State private var loading = true
    @State private var importing = false
    @State private var error: String?
    @State private var editCosts = false
    @State private var addOutcome = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                heading("Analytics", "Compare subscription spend with usage and recorded outcomes.")
                Spacer()
                Button { editCosts = true } label: { Label("Plan costs", systemImage: "dollarsign.circle") }
                Button { addOutcome = true } label: { Label("Log outcome", systemImage: "plus") }
                    .buttonStyle(DeckPrimaryButton())
            }
            HStack {
                Picker("Period", selection: $days) {
                    ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
                }.pickerStyle(.segmented).frame(width: 270)
                Spacer()
                if importing { ProgressView().controlSize(.small).help("Importing more historical logs") }
                Button {
                    scan += 1
                } label: { Label("Rescan logs", systemImage: "arrow.clockwise") }
                    .disabled(loading || model.demo)
            }
            if model.demo {
                Text("Switch to live data to measure activity on this Mac.").foregroundStyle(muted)
            } else if loading && report == nil {
                ProgressView("Reading provider activity…").controlSize(.small)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            if let report {
                comparison(report.rows)
                if let git = report.gitClaudeCommits, !git.isEmpty { gitCommits(git) }
                trends(report)
                if !report.outcomes.isEmpty { recordedOutcomes(report) }
                coverage(report)
            }
        }
        .task(id: "\(days):\(scan):\(model.demo)") { await monitor() }
        .sheet(isPresented: $editCosts, onDismiss: { scan += 1 }) { AnalyticsCosts(model: model) }
        .sheet(isPresented: $addOutcome, onDismiss: { scan += 1 }) { AnalyticsOutcomeForm(model: model) }
        .onChange(of: series) { _, _ in selectedDate = nil }
        .onChange(of: account) { _, _ in selectedDate = nil }
    }

    private func comparison(_ rows: [AnalyticsReport.Row]) -> some View {
        let sorted = rows.sorted {
            let lhs = efficiency($0) ?? -1
            let rhs = efficiency($1) ?? -1
            return lhs != rhs ? lhs > rhs : $0.account.name < $1.account.name
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Work per $100").font(.headline)
                Spacer()
                Picker("Compare by", selection: $work) {
                    ForEach(Work.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
            }
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 9) {
                    GridRow {
                        Text("Account").frame(minWidth: 145, alignment: .leading)
                        Text("Monthly")
                        Text("Outcomes")
                        Text("Checks")
                        Text("Turns")
                        Text("Session commits").help("Commits confirmed by this account’s session records.")
                        Text("Edits")
                        Text("Per $100")
                    }.font(.caption.weight(.semibold)).foregroundStyle(muted)
                    Divider()
                    ForEach(sorted) { row in
                        GridRow {
                            HStack(spacing: 7) {
                                ProviderGlyph(provider: row.account.provider, size: 23)
                                Text(row.account.name).lineLimit(1).help(row.account.name)
                            }.frame(minWidth: 145, alignment: .leading)
                            Text(row.monthlyUSD?.formatted(.currency(code: "USD").precision(.fractionLength(0...2))) ?? "—")
                            count(row.work.completedOutcomes)
                            count(row.work.checksPassed)
                            count(row.work.completedTurns)
                            count(row.work.commits)
                            count(row.work.edits)
                            Text(efficiency(row)?.formatted(.number.precision(.fractionLength(0...1))) ?? "—")
                                .foregroundStyle(mint).fontWeight(.semibold)
                        }.font(.caption).monospacedDigit()
                        if row.id != sorted.last?.id { Divider().overlay(rule) }
                    }
                }.padding(.vertical, 3)
            }
            Text("Based on the current monthly price prorated across this period. A dash means there was no recorded value for that measure.")
                .font(.caption).foregroundStyle(muted)
        }.padding(16).background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func gitCommits(_ repositories: [GitClaudeRepository]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Claude co-authored commits in Git").font(.headline)
            Text("Git trailers identify Claude. The subscription account is unknown, so these counts are shown separately.")
                .font(.caption).foregroundStyle(muted)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                GridRow {
                    Text("Repository").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Selected period")
                    Text("Last hour")
                }.font(.caption.weight(.semibold)).foregroundStyle(muted)
                Divider()
                ForEach(repositories) { repo in
                    GridRow {
                        Text(URL(fileURLWithPath: repo.path).lastPathComponent)
                            .frame(maxWidth: .infinity, alignment: .leading).help(repo.path)
                        Text(repo.commits.formatted() + (repo.truncated == true ? "+" : ""))
                        Text(repo.lastHour.formatted() + (repo.truncated == true ? "+" : ""))
                    }.font(.caption).monospacedDigit()
                }
            }
        }.padding(16).background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func count(_ value: Int) -> some View {
        Text(value > 0 ? value.formatted() : "—").foregroundStyle(value > 0 ? .primary : muted)
    }

    private func efficiency(_ row: AnalyticsReport.Row) -> Double? {
        let observed = work.count(row.work)
        guard let cost = row.estimatedPeriodUSD, cost > 0, observed > 0 else { return nil }
        return Double(observed) / cost * 100
    }

    private func trends(_ report: AnalyticsReport) -> some View {
        let viewRows = report.rows.filter { account.isEmpty || account == $0.id }
        let chartData = points(viewRows)
        let labels = Array(Set(chartData.map(\.account))).sorted()
        let chartDate = selectedDate.flatMap { date in chartData.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.date }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Trends").font(.headline)
                Spacer()
                Picker("Account", selection: $account) {
                    Text("All accounts").tag("")
                    ForEach(report.rows) { Text($0.account.name).tag($0.id) }
                }.fixedSize()
            }
            HStack {
                Picker("Measurement", selection: $series) {
                    ForEach(Series.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth: 380)
                Spacer()
                switch series {
                case .quota:
                    Picker("Window", selection: $weekly) { Text("Weekly").tag(true); Text("Short window").tag(false) }.fixedSize()
                case .tokens:
                    Picker("Tokens", selection: $tokenComponent) {
                        Text("Total").tag(0); Text("Input").tag(1); Text("Output").tag(2); Text("Cached input").tag(3)
                    }.fixedSize()
                case .lines:
                    Picker("Change", selection: $removals) { Text("Added").tag(false); Text("Removed").tag(true) }.fixedSize()
                case .work:
                    Picker("Activity", selection: $work) {
                        ForEach(Work.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                }
            }
            if chartData.isEmpty {
                Text("No records for this measure in the selected period.")
                    .font(.callout).foregroundStyle(muted).frame(maxWidth: .infinity, minHeight: 160)
            } else {
                Chart {
                    ForEach(chartData) { point in
                        LineMark(x: .value("Date", point.date), y: .value(series.rawValue, point.value))
                            .foregroundStyle(by: .value("Account", point.account))
                        PointMark(x: .value("Date", point.date), y: .value(series.rawValue, point.value))
                            .foregroundStyle(by: .value("Account", point.account))
                            .symbolSize(chartData.count > 90 ? 8 : 20)
                    }
                    if let chartDate { RuleMark(x: .value("Selected date", chartDate)).foregroundStyle(muted.opacity(0.5)) }
                }
                .chartForegroundStyleScale(domain: labels, range: labels.map { label in
                    let index = report.rows.firstIndex { $0.account.name == label } ?? 0
                    return [mint, .orange, .pink, .blue, .purple, .cyan][index % 6]
                })
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { AxisGridLine(); AxisValueLabel() } }
                .chartYScale(domain: 0...max(1, series == .quota ? 100 : chartData.map(\.value).max() ?? 1))
                .chartXSelection(value: $selectedDate)
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(height: 255)
            }
            if let chartDate {
                let values = chartData.filter { $0.date == chartDate }
                Text(chartDate.formatted(.dateTime.month(.abbreviated).day().year()) + " · " + values
                    .map { $0.account + " " + $0.value.formatted(.number.precision(.fractionLength(0...1))) + (series == .quota ? "%" : "") }
                    .joined(separator: " · "))
                    .font(.caption).foregroundStyle(mint)
            }
            Text(trendDescription).font(.caption).foregroundStyle(muted)
        }.padding(16).background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var trendDescription: String {
        switch series {
        case .quota: "Percent used from saved readings. Quota resets can drop the line. Overlapping model windows aren’t added together."
        case .tokens: "Provider-reported tokens. Input includes reported cache reads. Token counts reflect usage, with different accounting across providers."
        case .lines: "Additions and removals reported by successful edit operations. Rewrites can count again, and unreported shell edits are missing."
        case .work: "Counts from available logs and manually completed outcomes. A turn, check, or edit may represent different amounts of work."
        }
    }

    private func points(_ rows: [AnalyticsReport.Row]) -> [Point] {
        rows.flatMap { row -> [Point] in
            if series == .quota {
                let candidates = row.quotas.filter { point in
                    if weekly { return point.weekly }
                    let name = point.name.lowercased()
                    return !point.weekly && (name.contains("hour") || name.contains("session") || name.contains("short"))
                }
                guard let name = candidates.last?.name else { return [] }
                return candidates.filter { $0.name == name }.map { Point(account: row.account.name, date: $0.date, value: $0.used) }
            }
            return row.days.compactMap { day in
                let value: Int?
                switch series {
                case .quota: value = nil
                case .tokens:
                    value = day.work.tokens.map { tokens in
                        [tokens.total, tokens.input, tokens.output, tokens.cachedInput][tokenComponent]
                    }
                case .lines: value = day.work.lines.map { removals ? $0.removed : $0.added }
                case .work:
                    let observed = work.count(day.work)
                    value = observed > 0 ? observed : nil
                }
                return value.map { Point(account: row.account.name, date: day.date, value: Double($0)) }
            }
        }
    }

    private func coverage(_ report: AnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Data coverage").font(.headline)
            Text("Measurements come from local logs on \(model.hostName). Cloud-only history and unreported metrics may be missing. Historical files import while this page is open.")
                .font(.caption).foregroundStyle(muted)
            ForEach(report.rows) { row in
                let tokens = row.work.tokens?.total.formatted() ?? "tokens unavailable"
                let lines = row.work.lines.map { "+\($0.added.formatted()) / −\($0.removed.formatted()) lines" } ?? "lines unavailable"
                let partial = row.filesTruncated + row.filesPending + row.filesDeferred > 0
                HStack {
                    Text(row.account.name).font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(row.work.activeSessions) active · \(tokens)\(row.work.tokens == nil ? "" : " tokens") · \(lines)")
                        .monospacedDigit()
                    if partial {
                        Text("Partial").foregroundStyle(.orange)
                            .help("\(row.filesTruncated) large log tails · \(row.filesDeferred) pending · \(row.filesPending) unreadable")
                    }
                }.font(.caption)
            }
            Text("Last measured \(report.generated.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2).foregroundStyle(muted)
        }.padding(16).background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func recordedOutcomes(_ report: AnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recorded outcomes").font(.headline)
            ForEach(report.outcomes.prefix(8)) { item in
                HStack {
                    Text(item.title).lineLimit(1)
                    Spacer()
                    Text([report.rows.first { $0.id == item.accountID }?.account.name, item.role.rawValue]
                        .compactMap { $0 }.joined(separator: " · "))
                    Text(item.date, format: .dateTime.month(.abbreviated).day())
                }.font(.caption)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func monitor() async {
        guard !model.demo else { loading = false; return }
        let requested = days
        if report?.rangeDays != requested { report = nil }
        var lastDeferred = Int.max
        while !Task.isCancelled {
            loading = true
            error = nil
            do {
                let value: AnalyticsReport = try await model.host.call(.analytics(days: requested))
                guard !Task.isCancelled else { return }
                report = value
                loading = false
                let deferred = value.rows.reduce(0) { $0 + $1.filesDeferred }
                importing = deferred > 0 && deferred < lastDeferred
                lastDeferred = deferred
                try await Task.sleep(for: .seconds(importing ? 2 : 120))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                loading = false
                importing = false
                return
            }
        }
    }
}

private struct AnalyticsCosts: View {
    @ObservedObject var model: Dashboard
    @Environment(\.dismiss) private var dismiss
    @State private var amounts: [String: String]
    @State private var saving = false
    @State private var problem: String?

    init(model: Dashboard) {
        self.model = model
        _amounts = State(initialValue: Dictionary(uniqueKeysWithValues: model.deck.accounts.map {
            ($0.id, model.deck.monthlyPrice(for: $0.id)?.formatted(.number.precision(.fractionLength(0...2))) ?? "")
        }))
    }

    var body: some View {
        SheetFrame(title: "Plan costs", subtitle: "Enter the monthly amount you pay per account in USD.") {
            ForEach(model.deck.accounts) { account in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name)
                        Text(model.deck.subscriptionLabel(for: account)).font(.caption).foregroundStyle(muted)
                    }
                    Spacer()
                    TextField("Monthly USD", text: Binding(get: { amounts[account.id] ?? "" }, set: { amounts[account.id] = $0 }))
                        .textFieldStyle(.roundedBorder).frame(width: 100)
                }
            }
            if let problem { Text(problem).foregroundStyle(.orange).font(.caption) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save costs") { Task { await save() } }.buttonStyle(DeckPrimaryButton()).disabled(saving)
            }
        }.interactiveDismissDisabled(saving)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        do {
            var prices: [String: Double] = [:]
            for (id, input) in amounts where !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let amount = formatter.number(from: input)?.doubleValue, amount.isFinite, (0...100_000).contains(amount) else {
                    throw DeckError("Enter a valid monthly amount for each account.")
                }
                prices[id] = amount
            }
            try await model.write { $0.analyticsMonthlyUSD = prices }
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

private struct AnalyticsOutcomeForm: View {
    @ObservedObject var model: Dashboard
    @Environment(\.dismiss) private var dismiss
    @State private var account = ""
    @State private var role = Role.implementer
    @State private var title = ""
    @State private var date = Date()
    @State private var saving = false
    @State private var problem: String?

    var body: some View {
        SheetFrame(title: "Log a completed outcome", subtitle: "Record a finished change, review, plan, or other deliverable.") {
            TextField("What was delivered?", text: $title).textFieldStyle(.roundedBorder)
            Picker("Account", selection: $account) {
                ForEach(model.deck.accounts) { Text($0.name).tag($0.id) }
            }
            Picker("Role", selection: $role) {
                ForEach(Role.allCases) { Text($0.rawValue).tag($0) }
            }
            DatePicker("Completed on", selection: $date, in: ...Date.now, displayedComponents: .date)
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Save outcome") { Task { await save() } }.buttonStyle(DeckPrimaryButton())
                    .disabled(saving || account.isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.onAppear { account = model.deck.accounts.first(where: \.enabled)?.id ?? "" }
            .interactiveDismissDisabled(saving)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let outcome = MeasuredOutcome(accountID: account, role: role, date: date, title: title.trimmingCharacters(in: .whitespacesAndNewlines))
        do {
            try await model.write { $0.analyticsOutcomes = ($0.analyticsOutcomes ?? []) + [outcome] }
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
