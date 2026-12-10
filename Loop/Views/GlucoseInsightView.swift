//
//  GlucoseInsightView.swift
//  Loop
//
//  The insight tab, rebuilt 28 November 2026: now against the times most like it, the AI's few
//  points, today's meals, the patterns on kindergarten and home days, settings suggestions with
//  the days behind them, how the assessments have gone, and what the family has said about him.
//

import LoopKitUI
import SwiftUI

struct GlucoseInsightView: View {
    @ObservedObject var manager: GlucoseInsightManager
    @ObservedObject private var daySets = DayProfileManager.shared
    /// Off only for looking at made-up numbers.
    var refreshOnAppear = true
    @Environment(\.dismiss) private var dismiss

    private var status: GlucoseInsightStatus { manager.status }
    private var aiEnabled: Bool {
        UserDefaults.standard.aiDoseAdviceSettings.isEnabled && AIChat.shared != nil
    }

    /// The suggestion waiting for a yes before it is turned on.
    @State private var confirming: GlucoseInsightSuggestion?
    @State private var working: GlucoseInsightSuggestion?
    @State private var failures: [GlucoseInsightSuggestion: String] = [:]
    /// What a "not helpful" is about, while the family says why.
    @State private var complaint: InsightComplaint?
    /// The newest reading, as on the home screen (the board's is from its last build).
    @State private var live: InsightBoardLiveGlucose?

    private var assessment: InsightNowAssessment? {
        status.assessment.flatMap { Date().timeIntervalSince($0.date) < .minutes(20) ? $0 : nil }
    }

    var body: some View {
        NavigationView {
            List {
                if let board = manager.board {
                    // Since 3 December 2026: the same board as in LoopFollow. Since 4 December
                    // in groups: now and the AI's points; the settings with the sets and the
                    // kindergarten days; how it has gone; about him; about the insight.
                    InsightBoardSections(
                        board: board,
                        activate: { manager.activateBoardChange($0) },
                        undo: { manager.undoBoardChange($0) },
                        decide: { manager.decide($0, $1) },
                        progress: { manager.boardProgress[$0.id] ?? .idle },
                        activateProposal: { manager.activateChatProposal($0) },
                        proposalProgress: { manager.chatProgress[$0.id] ?? .idle },
                        changeWatch: { manager.changeWatch($0) },
                        reviewWatch: EveningWatchManager.shared.state.open.map { open in { EveningWatchManager.requestReview(open.id) } },
                        watchMore: AnyView(NavigationLink {
                            EveningWatchSettingsList()
                        } label: {
                            Text("All the High Watch's Settings", comment: "Insight: opens the high watch's settings screen")
                        }),
                        reviewAgain: manager.chatAvailable ? { manager.reviewIfDue(manual: true) } : nil,
                        live: live,
                        fetching: manager.isUpdating,
                        setup: { DaySetSetup(manager: daySets, insight: manager) },
                        afterNow: {
                            // Talk to the AI about now, a pattern or a wish (since 6 December 2026).
                            if manager.chatAvailable {
                                InsightChatSection(
                                    model: manager.chat,
                                    board: board,
                                    activate: { manager.activateChatProposal($0) },
                                    progress: { manager.chatProgress[$0.id] ?? .idle },
                                    remember: { manager.rememberFromChat($0) }
                                )
                            }
                        }
                    )
                    Section {
                        aboutContent
                    } header: {
                        Text("About Him", comment: "Insight: header of what the family has told the insight")
                    }
                } else {
                    nowSection
                    todaySection
                    if daySets.isEnabled {
                        DayProfilesSection(manager: daySets)
                    }
                    Section {
                        DisclosureGroup {
                            aboutContent
                        } label: {
                            Text("About Him", comment: "Insight: header of what the family has told the insight")
                        }
                    }
                    if !daySets.isEnabled {
                        DayProfilesSection(manager: daySets)
                    }
                }
                updateSection
            }
            .insetGroupedListStyle()
            .navigationTitle(Text("Insight", comment: "Title of the glucose insight screen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Button closing the glucose insight screen")) {
                        dismiss()
                    }
                }
            }
            .refreshable {
                await manager.refresh()
            }
            .onAppear {
                if refreshOnAppear {
                    manager.updateIfDue(force: true)
                }
            }
            .task {
                // The reading the home screen shows, again every minute while the screen is open.
                while !Task.isCancelled {
                    if let now = await LoopNow.current(), let mmol = now.glucoseMmol, let ago = now.glucoseMinutesAgo {
                        live = InsightBoardLiveGlucose(
                            mmol: mmol,
                            date: now.date.addingTimeInterval(-TimeInterval(ago * 60)),
                            arrow: now.change15MinMmol.map { InsightBoardSections<EmptyView, EmptyView>.arrow($0) }
                        )
                    }
                    try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                }
            }
            .sheet(item: $complaint) { complaint in
                InsightComplaintSheet(complaint: complaint) { comment in
                    switch complaint {
                    case .now: manager.rateNow(helpful: false, comment: comment)
                    case .text: manager.rateText(helpful: false, comment: comment)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: Now

    @ViewBuilder
    private var nowSection: some View {
        Section {
            if let assessment {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text(InsightNowText.title(assessment)).font(.headline)
                    } icon: {
                        Image(systemName: Self.symbol(assessment.kind)).foregroundColor(Self.color(assessment.kind))
                    }
                    Text(InsightNowText.situation(assessment))
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.secondary)
                    if assessment.without != nil || assessment.with != nil {
                        OutcomeComparison(assessment: assessment)
                    } else if let detail = InsightNowText.detail(assessment) {
                        Text(detail).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                    if let loop = InsightNowText.loop(assessment) {
                        Text(loop).font(.subheadline.weight(.medium))
                    }
                    FeedbackButtons(feedback: assessment.feedback, onHelpful: { manager.rateNow(helpful: true, comment: nil) }, onNotHelpful: { complaint = .now })
                }
                .padding(.vertical, 4)
            } else {
                Text("Worked out after each loop, from the times most like now in the last four weeks.", comment: "Insight now: shown before the first assessment")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("Now", comment: "Header of the situation now in the glucose insight")
        } footer: {
            if assessment?.without != nil {
                Text("Times like now: glucose within 1.5, the same direction, about as much insulin on board, the same time of day ±3 h, no meal right after. Loop's recommendation is what to go by.", comment: "Insight now: what the comparison is built on")
            }
        }
    }

    static func symbol(_ kind: InsightNowAssessment.Kind) -> String {
        switch kind {
        case .low: return "arrow.down.circle.fill"
        case .inRange: return "checkmark.circle.fill"
        case .correctionHelps: return "arrow.up.circle.fill"
        case .comesDown: return "arrow.down.right.circle.fill"
        case .mixed: return "arrow.left.arrow.right.circle.fill"
        case .tooFew: return "questionmark.circle.fill"
        }
    }

    static func color(_ kind: InsightNowAssessment.Kind) -> Color {
        switch kind {
        case .low: return .red
        case .inRange: return .green
        case .correctionHelps: return .orange
        case .comesDown: return .green
        case .mixed, .tooFew: return .secondary
        }
    }

    // MARK: The AI's points

    private func textSection(_ text: InsightAIText) -> some View {
        Section {
            if !text.headline.isEmpty {
                Text(text.headline)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(text.highlights, id: \.self) { highlight in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: Self.symbol(highlight.tone))
                        .foregroundColor(Self.color(highlight.tone))
                    VStack(alignment: .leading, spacing: 2) {
                        if !highlight.title.isEmpty {
                            Text(highlight.title).font(.subheadline.weight(.semibold))
                        }
                        Text(highlight.detail)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)
            }
            FeedbackButtons(feedback: text.feedback, onHelpful: { manager.rateText(helpful: true, comment: nil) }, onNotHelpful: { complaint = .text })
        } header: {
            Text("Most Important", comment: "Insight: header of the AI's points")
        } footer: {
            Text(String(format: NSLocalizedString("Written by AI %@ from the numbers below and what you have told it.", comment: "Insight: when the AI's points were written (1: day and time)"),
                        text.createdAt.formatted(.dateTime.weekday(.abbreviated).hour().minute())))
        }
    }

    static func symbol(_ tone: InsightAIText.Highlight.Tone) -> String {
        switch tone {
        case .good: return "checkmark.circle.fill"
        case .watch: return "eye.circle.fill"
        case .problem: return "exclamationmark.circle.fill"
        }
    }

    static func color(_ tone: InsightAIText.Highlight.Tone) -> Color {
        switch tone {
        case .good: return .green
        case .watch: return .orange
        case .problem: return .red
        }
    }

    // MARK: Today

    @ViewBuilder
    private var todaySection: some View {
        let today = status.today.flatMap { Calendar.current.isDateInToday($0.computedAt) ? $0 : nil }
        let meals = (status.analysis?.todayMeals ?? []).filter { Calendar.current.isDateInToday($0.date) }
        Section {
            if let today, let period = today.period {
                PeriodRow(period: period, hoursAboveTen: today.hoursAboveTen)
            }
            ForEach(meals, id: \.date) { meal in
                EpisodeRow(meal: meal)
            }
            if today == nil && meals.isEmpty {
                Text("No numbers yet. They are read from Nightscout.", comment: "Shown when the glucose insight has no data yet")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } header: {
            if let kind = status.analysis?.todayKind {
                Text(kind == .kindergarten ? String(localized: "Today · Kindergarten Day", comment: "Insight: header of today on a kindergarten day") : String(localized: "Today · Home Day", comment: "Insight: header of today on a home day"))
            } else {
                Text("Today", comment: "Header of today's section in the glucose insight")
            }
        }
    }

    // MARK: Patterns

    @ViewBuilder
    private func patternSections(_ analysis: InsightAnalysisReport) -> some View {
        // A part of the day seen on only a day or two says nothing yet.
        let kindergarten = analysis.slots.filter { $0.dayKind == .kindergarten && $0.days >= 3 }
        let home = analysis.slots.filter { $0.dayKind == .home && $0.days >= 3 }
        if !kindergarten.isEmpty {
            Section {
                ForEach(kindergarten) { SlotRow(slot: $0) }
            } header: {
                Text(String(format: NSLocalizedString("Kindergarten Days: %1$d of the last %2$d", comment: "Insight: header of the meal patterns on kindergarten days (1: kindergarten days)(2: days looked at)"), analysis.kindergartenDays, analysis.days))
            } footer: {
                Text("Each meal is followed until the next one starts. The dots are the last days, oldest first: glucose then, green under 10, orange over 10, red over 13.", comment: "Insight: how the meal patterns are read")
            }
        }
        if !home.isEmpty {
            Section {
                ForEach(home) { SlotRow(slot: $0) }
                if let nights = analysis.nights {
                    LabeledValue(
                        label: String(localized: "Nights without food", comment: "Insight: nights without carbs"),
                        value: String(format: NSLocalizedString("rose %1$d · fell %2$d · low %3$d of %4$d", comment: "Insight: nights that rose, fell and went low (1: rose)(2: fell)(3: low)(4: nights)"), nights.rising, nights.falling, nights.lowNights, nights.nights)
                    )
                }
            } header: {
                Text(String(format: NSLocalizedString("Home Days: %1$d of the last %2$d", comment: "Insight: header of the meal patterns on home days (1: home days)(2: days looked at)"), analysis.homeDays, analysis.days))
            }
        }
        Section {
            if let days = status.longTerm?.recentDays, days.count >= 3 {
                RecentDaysRow(days: days)
            }
            if let weeks = status.longTerm?.weeks, weeks.count >= 2 {
                LabeledValue(
                    label: String(localized: "Last 4 weeks", comment: "Glucose insight: time in range week by week"),
                    value: weeks.map { "\($0.period.timeInRangePercent)" }.joined(separator: " → ") + " %"
                )
            }
            let timing = analysis.bolusTiming
            if timing.entries > 0 {
                LabeledValue(
                    label: String(localized: "Bolus as the food was entered", comment: "Insight: share of carb entries with a bolus at the entry"),
                    value: "\(timing.withBolusAtEntry) / \(timing.entries)"
                )
            }
        } header: {
            Text("Days and Weeks", comment: "Insight: header of time in range day by day and week by week")
        }
    }

    // MARK: Suggested settings

    private func suggestionsSection(_ suggestions: [GlucoseInsightSuggestion]) -> some View {
        Section {
            ForEach(suggestions, id: \.self) { suggestion in
                SuggestionRow(
                    suggestion: suggestion,
                    setLabel: setLabel(suggestion),
                    isDone: suggestion.state == .done,
                    activation: manager.activation(for: suggestion),
                    canActivate: manager.preview(suggestion) != nil,
                    isWorking: working == suggestion,
                    failure: failures[suggestion],
                    activate: { confirming = suggestion },
                    undo: { activation in run(suggestion) { try await manager.undo(activation) } }
                )
            }
        } header: {
            Text("Suggested Settings", comment: "Header of the suggested therapy settings changes in the glucose insight")
        } footer: {
            Text("Found in the patterns above, not by the AI: a meal over 10 at the next meal on at least half of five or more days without lows, or nights that keep rising or falling. After a change, only the days after it count.", comment: "Insight: how settings suggestions are found")
        }
        .alert(
            Text("Activate Suggestion?", comment: "Title of the confirmation before an insight suggestion changes a setting"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming
        ) { suggestion in
            Button(String(localized: "Activate", comment: "Button turning on an insight suggestion")) {
                run(suggestion) { try await manager.activate(suggestion) }
            }
            Button(String(localized: "Cancel", comment: "Button cancelling turning on an insight suggestion"), role: .cancel) {}
        } message: { suggestion in
            Text(confirmationText(suggestion))
        }
    }

    /// Which set a suggestion is for, when Loop keeps two.
    private func setLabel(_ suggestion: GlucoseInsightSuggestion) -> String? {
        guard daySets.isEnabled else { return nil }
        return suggestion.dayKind?.setName ?? String(localized: "Both sets", comment: "Glucose insight: a suggestion for the evening or night, which both sets share")
    }

    private func run(_ suggestion: GlucoseInsightSuggestion, _ action: @escaping () async throws -> Void) {
        working = suggestion
        failures[suggestion] = nil
        Task {
            do {
                try await action()
            } catch {
                failures[suggestion] = error.localizedDescription
            }
            working = nil
        }
    }

    private func confirmationText(_ suggestion: GlucoseInsightSuggestion) -> String {
        let changes = manager.preview(suggestion) ?? []
        let lines = changes.map { change in
            "\(clock(change.start))–\(clock(change.end)):  \(SuggestionRow.value(change.from, suggestion.setting)) → \(SuggestionRow.value(change.to, suggestion.setting)) \(SuggestionRow.unit(suggestion.setting))"
        }
        var intro = String(format: NSLocalizedString("%@ in Loop's settings changes like this:", comment: "Glucose insight: the confirmation before turning on a suggestion, followed by the changes (1: setting name)"), SuggestionRow.title(suggestion.setting))
        var outro = String(localized: "Loop uses it from the next loop. You can undo it here as long as no one has changed the setting since.", comment: "Glucose insight: after the changes in the confirmation before turning on a suggestion")
        if daySets.isEnabled {
            if let set = suggestion.dayKind {
                intro = String(format: NSLocalizedString("%1$@ in the %2$@ set changes like this:", comment: "Glucose insight: the confirmation before turning on a suggestion for one of the two sets (1: setting name, 2: set name)"), SuggestionRow.title(suggestion.setting), set.setName)
                if set != daySets.state.active {
                    outro = String(localized: "Loop uses it the next time this set is in use. You can undo it here as long as no one has changed the setting since.", comment: "Glucose insight: after the changes when the suggestion is for the set not in use")
                }
            } else {
                intro = String(format: NSLocalizedString("%@ in both sets changes like this:", comment: "Glucose insight: the confirmation before turning on a suggestion for the evening or night, which both sets share (1: setting name)"), SuggestionRow.title(suggestion.setting))
            }
        }
        return ([intro, ""] + lines + ["", outro]).joined(separator: "\n")
    }

    // MARK: How it has gone

    @ViewBuilder
    private var accuracyContent: some View {
        if let accuracy = status.accuracy, !accuracy.lines.isEmpty || accuracy.helpful + accuracy.notHelpful > 0 {
                Text("Each assessment is checked three hours later against what happened.", comment: "Insight accuracy: how assessments are checked, short")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(accuracy.lines, id: \.kind) { line in
                    LabeledValue(
                        label: InsightNowText.kindName(line.kind),
                        value: String(format: NSLocalizedString("%1$d · right %2$d · wrong %3$d", comment: "Insight accuracy: assessments of a kind, right and wrong (1: count)(2: right)(3: wrong)"), line.count, line.right, line.wrong)
                    )
                }
                if accuracy.helpful + accuracy.notHelpful > 0 {
                    LabeledValue(
                        label: String(localized: "Your rating", comment: "Insight accuracy: the family's thumbs up and down"),
                        value: "👍 \(accuracy.helpful) · 👎 \(accuracy.notHelpful)"
                    )
                }
                NavigationLink {
                    AssessmentLogView(assessments: manager.assessments)
                } label: {
                    Text("All Assessments", comment: "Insight: link to the assessments of now with what followed")
                }
        } else {
            Text("Nothing checked yet.", comment: "Insight accuracy: no assessments yet")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: About him

    @ViewBuilder
    private var aboutContent: some View {
            ForEach(manager.profile.proposed) { note in
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text(note.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "sparkles").foregroundColor(.purple)
                    }
                    HStack {
                        Button {
                            manager.acceptLearned(note)
                        } label: {
                            Text("That's Right", comment: "Insight: accept a fact the AI has learned").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.green)
                        Button {
                            manager.dismissLearned(note)
                        } label: {
                            Text("Not Right", comment: "Insight: dismiss a fact the AI has learned").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 4)
            }
            NavigationLink {
                InsightProfileView(manager: manager, part: .notes)
            } label: {
                LabeledValue(
                    label: String(localized: "What It Knows About Him", comment: "Insight: link to the family's facts and kindergarten days"),
                    value: "\(manager.profile.notes.count)"
                )
            }
    }

    // MARK: Updating

    private var updateSection: some View {
        Section {
            DisclosureGroup {
                accuracyContent
            } label: {
                Text("How the Assessments Have Gone", comment: "Insight: folded section of how the assessments of now have gone")
            }
            Button {
                manager.updateIfDue(force: true, manual: true)
            } label: {
                HStack {
                    Text("Update Now", comment: "Button updating the glucose insight")
                    Spacer()
                    if manager.isUpdating {
                        ProgressView()
                    }
                }
            }
            .disabled(manager.isUpdating)
        } header: {
            Text("About the Insight", comment: "Insight: header of how the assessments have gone and updating")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let updated = status.dataUpdatedAt {
                    Text(String(format: NSLocalizedString("Numbers from Nightscout %@.", comment: "Glucose insight: when the numbers were read (1: time)"), updated.formatted(date: .omitted, time: .shortened)))
                }
                if let error = status.lastError {
                    Text(error).foregroundColor(.red)
                }
                switch manager.sharing {
                case let .shared(date):
                    Text(String(format: NSLocalizedString("Shared with LoopFollow %@.", comment: "Glucose insight: when it was last put in Nightscout for LoopFollow (1: time)"), date.formatted(date: .omitted, time: .shortened)))
                case let .failed(error, date):
                    Text(String(format: NSLocalizedString("Couldn't share with LoopFollow %1$@: %2$@", comment: "Glucose insight: putting it in Nightscout for LoopFollow failed (1: time)(2: error)"), date.formatted(date: .omitted, time: .shortened), error))
                        .foregroundColor(.red)
                case nil:
                    EmptyView()
                }
                if aiEnabled {
                    let usage = UserDefaults.standard.aiUsage(on: Date())
                    Text(String(format: NSLocalizedString("AI today: %1$@ calls, about $%2$@ (about %3$@ kr).", comment: "Glucose insight: AI use today (1: calls)(2: dollars)(3: kroner)"),
                                "\(usage.byTier.values.reduce(0) { $0 + $1.calls })",
                                usage.dollars.formatted(.number.precision(.fractionLength(2))),
                                (usage.dollars * 10.5).formatted(.number.precision(.fractionLength(0)))))
                } else {
                    Text("Turn on AI Dose Advice in settings to have the AI write what the numbers mean.", comment: "Glucose insight: AI is off")
                }
            }
        }
    }
}

// MARK: - Rows

private func mmol(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(1)))
}

private func clock(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    return String(format: "%02d:%02d", minutes / 60, minutes % 60)
}

private func endColor(_ value: Double?) -> Color {
    guard let value else { return Color.secondary.opacity(0.25) }
    if value < 3.9 { return .red }
    if value > 13 { return .red.opacity(0.75) }
    if value > 10 { return .orange }
    return .green
}

enum InsightComplaint: String, Identifiable {
    case now
    case text

    var id: String { rawValue }
}

/// Thumbs up and down, and what was said.
private struct FeedbackButtons: View {
    let feedback: InsightNowAssessment.Feedback?
    let onHelpful: () -> Void
    let onNotHelpful: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            if let feedback {
                Label {
                    Text(feedback.helpful ? String(localized: "You found this helpful", comment: "Insight feedback given: helpful") : String(localized: "You found this wrong", comment: "Insight feedback given: not helpful"))
                } icon: {
                    Image(systemName: feedback.helpful ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                }
                .font(.footnote)
                .foregroundColor(.secondary)
                if let comment = feedback.comment {
                    Text(verbatim: "«\(comment)»").font(.footnote).foregroundColor(.secondary).lineLimit(2)
                }
            } else {
                Button(action: onHelpful) {
                    Label { Text("Helpful", comment: "Insight feedback button") } icon: { Image(systemName: "hand.thumbsup") }
                }
                Button(action: onNotHelpful) {
                    Label { Text("Wrong", comment: "Insight feedback button: the assessment or text was wrong") } icon: { Image(systemName: "hand.thumbsdown") }
                }
            }
            Spacer()
        }
        .font(.footnote)
        .buttonStyle(.borderless)
    }
}

/// What followed the times like now, without and with a correction, side by side.
private struct OutcomeComparison: View {
    let assessment: InsightNowAssessment

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            column(
                title: String(localized: "Without more insulin", comment: "Insight now: column for similar times without a correction"),
                group: assessment.without
            )
            column(
                title: String(localized: "With a correction", comment: "Insight now: column for similar times with a correction"),
                // One time says nothing.
                group: assessment.with.flatMap { $0.count >= 2 ? $0 : nil }
            )
        }
    }

    private func column(title: String, group: InsightOutcomeGroup?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundColor(.secondary)
            if let group {
                Text(String(format: NSLocalizedString("%1$@ after 2 h", comment: "Insight now: median glucose two hours on (1: glucose)"), mmol(group.median2h)))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundColor(endColor(group.median2h))
                Text(String(format: NSLocalizedString("over 10: %1$d of %2$d", comment: "Insight now: times over 10 two hours on (1: times)(2: of)"), group.over10, group.count))
                    .font(.caption.monospacedDigit())
                Text(String(format: NSLocalizedString("under 4: %1$d of %2$d", comment: "Insight now: times under 4 within three hours (1: times)(2: of)"), group.under4, group.count))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(group.under4 > 0 ? .red : .primary)
                if let units = group.medianUnits {
                    Text(String(format: NSLocalizedString("median %@ U given", comment: "Insight now: median correction given (1: units)"), InsightNowText.units(units)))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                Text("Too few times", comment: "Insight now: fewer than two similar times in this column")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A meal today: when, what, how much, and how glucose went until the next meal.
private struct EpisodeRow: View {
    let meal: InsightMealEpisode

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(meal.date.formatted(date: .omitted, time: .shortened)).font(.subheadline.monospacedDigit())
                Text(meal.slotName).font(.subheadline.weight(.semibold))
                Spacer()
                Text(verbatim: "\(Int(meal.carbsGrams)) g · \(InsightNowText.units(meal.bolusUnits)) E")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            if !meal.foods.isEmpty {
                Text(meal.foods.joined(separator: " + ")).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            curve.font(.footnote.monospacedDigit())
        }
        .padding(.vertical, 1)
    }

    private var curve: Text {
        var text = Text(verbatim: meal.startMmol.map(mmol) ?? "–")
        if let peak = meal.peakMmol {
            text = text + Text(verbatim: "  ↑ \(mmol(peak))").foregroundColor(.secondary)
        }
        if meal.end <= Date() {
            let label = meal.endIsNextMeal ? String(localized: "at next meal", comment: "Insight: glucose when the next meal started") : String(localized: "after 3 h", comment: "Insight: glucose three hours after a meal")
            text = text + Text(verbatim: "  →  ") + Text(verbatim: "\(meal.endMmol.map(mmol) ?? "–") ").foregroundColor(endColor(meal.endMmol)).bold() + Text(verbatim: label).foregroundColor(.secondary)
        } else {
            text = text + Text(verbatim: "  · ") + Text("still going", comment: "Glucose insight: a meal less than four hours ago").foregroundColor(.secondary)
        }
        if meal.wentLow, let lowest = meal.lowestMmol {
            text = text + Text(verbatim: "  ⚠︎ \(mmol(lowest))").foregroundColor(.red)
        }
        return text
    }
}

/// A meal over the last weeks: how often it ends high or goes low, with a dot per day.
private struct SlotRow: View {
    let slot: InsightSlotSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(slot.slotName).font(.subheadline.weight(.semibold))
                Text(slot.timeLabel).font(.subheadline.monospacedDigit()).foregroundColor(.secondary)
                Spacer()
                HStack(spacing: 3) {
                    ForEach(Array(slot.recentEnds.enumerated()), id: \.offset) { _, end in
                        Circle().fill(endColor(end)).frame(width: 9, height: 9)
                    }
                }
            }
            summary
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    private var summary: Text {
        let endsAt = slot.endsAtNextMeal ? String(localized: "at the next meal", comment: "Insight: a meal pattern, glucose when the next meal starts") : String(localized: "after 3 h", comment: "Insight: glucose three hours after a meal")
        var text = Text(String(format: NSLocalizedString("Over 10 %1$@ %2$d of %3$d days", comment: "Insight: a meal pattern (1: at the next meal or after 3 h)(2: days)(3: of days)"), endsAt, slot.endHighDays, slot.days))
            .foregroundColor(slot.endHighDays * 2 >= slot.days && slot.days >= InsightAnalysis.minimumSlotDays ? .orange : .primary)
        if let end = slot.medianEndMmol {
            text = text + Text(verbatim: " (\(mmol(end)))").foregroundColor(.secondary)
        }
        text = text + Text(verbatim: " · ") + Text(String(format: NSLocalizedString("low %d", comment: "Insight: days a meal was followed by a low (1: days)"), slot.lowDays))
            .foregroundColor(slot.lowDays > 0 ? .red : .secondary)
        // Small snacks with a sliver of insulin give numbers like 50 g/U that mean nothing.
        if let given = slot.medianGramsPerUnit, given <= 40 {
            let ratio = { (value: Double) in value.formatted(.number.precision(.fractionLength(0...1))) }
            let line = slot.settingGramsPerUnit.map {
                String(format: NSLocalizedString("given %1$@ g/U, set %2$@", comment: "Insight: carbs per unit actually given for a meal, and the carb ratio in Loop (1: given)(2: setting)"), ratio(given), ratio($0))
            } ?? String(format: NSLocalizedString("given %@ g/U", comment: "Insight: carbs per unit actually given for a meal (1: g/U)"), ratio(given))
            text = text + Text(verbatim: " · ") + Text(line).foregroundColor(.secondary)
        }
        return text
    }
}

/// The assessments of now, newest first, with what followed and what was said.
private struct AssessmentLogView: View {
    let assessments: [InsightNowAssessment]

    var body: some View {
        List {
            ForEach(assessments.reversed()) { assessment in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(assessment.date.formatted(.dateTime.weekday(.abbreviated).hour().minute())).font(.subheadline.monospacedDigit())
                        Text(InsightNowText.title(assessment)).font(.subheadline.weight(.semibold))
                        Spacer()
                        if let outcome = assessment.outcome {
                            Text(InsightNowText.verdict(outcome.verdict))
                                .font(.caption.weight(.semibold))
                                .foregroundColor(outcome.verdict == .right ? .green : outcome.verdict == .wrong ? .red : .secondary)
                        }
                    }
                    Text(InsightNowText.situation(assessment)).font(.caption.monospacedDigit()).foregroundColor(.secondary)
                    if let outcome = assessment.outcome {
                        Text(String(format: NSLocalizedString("Then: %1$@ after 2 h, lowest %2$@ · %3$@ U given · %4$@ g eaten", comment: "Insight: what followed an assessment (1: glucose after 2 h)(2: lowest)(3: correction)(4: carbs)"),
                                    outcome.after2h.map(mmol) ?? "–", outcome.lowest3h.map(mmol) ?? "–", InsightNowText.units(outcome.correctionUnits), outcome.carbsGrams.formatted(.number.precision(.fractionLength(0)))))
                            .font(.caption.monospacedDigit())
                    }
                    if let feedback = assessment.feedback {
                        Text(verbatim: (feedback.helpful ? "👍" : "👎") + (feedback.comment.map { " «\($0)»" } ?? ""))
                            .font(.caption)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .insetGroupedListStyle()
        .navigationTitle(Text("All Assessments", comment: "Insight: link to the assessments of now with what followed"))
    }
}

/// Why something was wrong, in the family's words, for the AI to take into account.
private struct InsightComplaintSheet: View {
    let complaint: InsightComplaint
    let save: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var comment = ""

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField(String(localized: "For example: he was at a birthday party", comment: "Insight feedback: placeholder for why it was wrong"), text: $comment, axis: .vertical)
                        .lineLimit(3...6)
                } header: {
                    Text("What Was Wrong?", comment: "Insight feedback: header of the comment")
                } footer: {
                    Text("Optional. It is kept with the assessment and given to the AI next time.", comment: "Insight feedback: what happens to the comment")
                }
            }
            .navigationTitle(Text("Wrong", comment: "Insight feedback button: the assessment or text was wrong"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Cancel button")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save", comment: "Insight feedback: save the comment")) {
                        save(comment.isEmpty ? nil : comment)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Kindergarten days and meal times, and the facts the insight takes as given.
struct InsightProfileView: View {
    @ObservedObject var manager: GlucoseInsightManager
    /// Kindergarten days are opened from the settings, the facts from About Him.
    var part: Part = .all

    enum Part {
        case all, kindergarten, notes
    }
    @State private var profile = InsightProfile()
    @State private var loaded = false
    @State private var newNote = ""
    @FocusState private var noteFocused: Bool

    private static let weekdays: [(day: Int, name: String)] = {
        let symbols = Calendar.current.shortWeekdaySymbols
        // Monday first.
        return [2, 3, 4, 5, 6, 7, 1].map { ($0, symbols[$0 - 1]) }
    }()

    var body: some View {
        List {
            if part != .notes {
            Section {
                HStack(spacing: 6) {
                    ForEach(Self.weekdays, id: \.day) { weekday in
                        let isOn = profile.kindergartenWeekdays.contains(weekday.day)
                        Button {
                            if isOn {
                                profile.kindergartenWeekdays.removeAll { $0 == weekday.day }
                            } else {
                                profile.kindergartenWeekdays.append(weekday.day)
                            }
                        } label: {
                            Text(weekday.name.prefix(2).capitalized)
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background(isOn ? Color.accentColor.opacity(0.2) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                                .foregroundColor(isOn ? .accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                ForEach($profile.kindergartenMeals) { $meal in
                    HStack {
                        TextField(String(localized: "Meal", comment: "Insight profile: name of a kindergarten meal"), text: $meal.name)
                        DatePicker("", selection: Binding(
                            get: { Calendar.current.date(bySettingHour: meal.minuteOfDay / 60, minute: meal.minuteOfDay % 60, second: 0, of: Date()) ?? Date() },
                            set: { meal.minuteOfDay = InsightAnalysis.minuteOfDay($0, calendar: .current) }
                        ), displayedComponents: .hourAndMinute)
                        .labelsHidden()
                    }
                }
                .onDelete { profile.kindergartenMeals.remove(atOffsets: $0) }
                Button {
                    profile.kindergartenMeals.append(InsightProfile.MealSlot(id: "kg-" + UUID().uuidString.prefix(8), name: String(localized: "Meal", comment: "Insight profile: name of a kindergarten meal"), minuteOfDay: 12 * 60))
                } label: {
                    Text("Add Meal", comment: "Insight profile: add a kindergarten meal")
                }
            } header: {
                Text("Kindergarten", comment: "Insight profile: header of kindergarten days and meals")
            } footer: {
                Text("A day counts as a kindergarten day when it is one of these days and he eats at two or more of these times (±45 min). Other days are home days.", comment: "Insight profile: how kindergarten days are found")
            }
            }

            if part != .kindergarten {
            Section {
                ForEach(profile.notes) { note in
                    Label {
                        Text(note.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: note.source == .learned ? "sparkles" : "person.fill").foregroundColor(note.source == .learned ? .purple : .secondary)
                    }
                }
                .onDelete {
                    profile.notes.remove(atOffsets: $0)
                    manager.updateProfile(profile)
                }
                HStack {
                    TextField(String(localized: "Something it should know", comment: "Insight profile: placeholder for a new fact"), text: $newNote, axis: .vertical)
                        .focused($noteFocused)
                    // In the row itself, where it can't be missed: the button above the keyboard
                    // does not always come up on iOS 26.
                    if noteFocused {
                        Button(String(localized: "Done", comment: "Insight profile: closes the keyboard")) {
                            noteFocused = false
                        }
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                    }
                    Button {
                        // Kept at once, and the keyboard goes away, so it is plain that it was saved.
                        profile.notes.append(InsightProfile.Note(text: newNote.trimmingCharacters(in: .whitespacesAndNewlines), source: .family, date: Date()))
                        newNote = ""
                        noteFocused = false
                        manager.updateProfile(profile)
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .disabled(newNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("What It Knows About Him", comment: "Insight: link to the family's facts and kindergarten days")
            } footer: {
                Text("The AI takes these as given and never says anything against them. ✨ are things it noticed that you said were right. Swipe to remove.", comment: "Insight profile: what the facts are used for")
            }
            }
        }
        .insetGroupedListStyle()
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(String(localized: "Done", comment: "Insight profile: closes the keyboard")) {
                    noteFocused = false
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
        .navigationTitle(part == .kindergarten
                         ? Text("Kindergarten Days", comment: "Insight profile: title when only kindergarten days and meals are shown")
                         : Text("About Him", comment: "Insight: header of what the family has told the insight"))
        .onAppear {
            if !loaded {
                profile = manager.profile
                loaded = true
            }
        }
        .onDisappear {
            if profile != manager.profile {
                manager.updateProfile(profile)
            }
        }
    }
}

private struct SuggestionRow: View {
    let suggestion: GlucoseInsightSuggestion
    /// The set it is for, when Loop keeps two.
    var setLabel: String? = nil
    /// The setting already has the proposed value (changed by hand, or from LoopFollow).
    var isDone = false
    let activation: GlucoseInsightActivation?
    let canActivate: Bool
    let isWorking: Bool
    let failure: String?
    let activate: () -> Void
    let undo: (GlucoseInsightActivation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let setLabel {
                Text(verbatim: setLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "\(Self.title(suggestion.setting)) \(String(format: "%02d", suggestion.startHour))–\(String(format: "%02d", suggestion.endHour))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(verbatim: "\(Self.value(suggestion.current, suggestion.setting)) → \(Self.value(suggestion.proposed, suggestion.setting)) \(Self.unit(suggestion.setting))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(suggestion.givesMoreInsulin ? .orange : .blue)
            }
            Text(suggestion.reason)
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            controls
            if let failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var controls: some View {
        if isWorking {
            HStack(spacing: 8) {
                ProgressView()
                Text("Saving…", comment: "Glucose insight: a suggestion is being turned on or undone").font(.footnote).foregroundColor(.secondary)
            }
        } else if let activation {
            HStack {
                Label {
                    Text(String(format: NSLocalizedString("Active since %@", comment: "Glucose insight: a suggestion that was turned on (1: date and time)"),
                                activation.date.formatted(.dateTime.weekday(.abbreviated).hour().minute())))
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                }
                .font(.footnote)
                Spacer()
                Button(String(localized: "Undo", comment: "Button undoing a turned-on insight suggestion")) {
                    undo(activation)
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
            }
        } else if isDone {
            Label {
                Text(String(format: NSLocalizedString("Already done: it is %@ now", comment: "Glucose insight: a suggestion whose setting already has the proposed value (1: value with unit)"),
                            "\(Self.value(suggestion.proposed, suggestion.setting)) \(Self.unit(suggestion.setting))"))
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
            }
            .font(.footnote)
        } else if canActivate {
            Button(action: activate) {
                Label {
                    Text("Activate", comment: "Button turning on an insight suggestion")
                } icon: {
                    Image(systemName: "wand.and.stars").foregroundColor(.purple)
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.purple)
        } else {
            Text("The setting is no longer what the suggestion was made from.", comment: "Glucose insight: a suggestion that can't be turned on because the setting has changed")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    static func title(_ setting: GlucoseInsightSuggestion.Setting) -> String {
        switch setting {
        case .carbRatio: return String(localized: "Carb ratio", comment: "Glucose insight suggestion: carb ratio")
        case .insulinSensitivity: return String(localized: "Insulin sensitivity", comment: "Glucose insight suggestion: insulin sensitivity")
        case .basalRate: return String(localized: "Basal rate", comment: "Glucose insight suggestion: basal rate")
        }
    }

    static func unit(_ setting: GlucoseInsightSuggestion.Setting) -> String {
        switch setting {
        case .carbRatio: return "g/E"
        case .insulinSensitivity: return "mmol/L/E"
        case .basalRate: return "E/t"
        }
    }

    static func value(_ number: Double, _ setting: GlucoseInsightSuggestion.Setting) -> String {
        // Sensitivity kept in mg/dL reads as 2.775 mmol/L; it is shown as the insight shows it.
        number.formatted(.number.precision(.fractionLength(setting == .insulinSensitivity ? 0...1 : 0...2)))
    }
}

private struct LabeledValue: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundColor(.secondary).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

private struct PeriodRow: View {
    let period: GlucoseInsightPeriod
    let hoursAboveTen: Double

    var body: some View {
        HStack {
            stat("\(period.timeInRangePercent) %", String(localized: "in range", comment: "Glucose insight: time in range label"))
            stat(mmol(period.meanMmol), String(localized: "mean", comment: "Glucose insight: mean glucose label"))
            stat("\(period.lowEpisodes)", String(localized: "lows", comment: "Glucose insight: low episodes label"))
            stat(hoursAboveTen.formatted(.number.precision(.fractionLength(1))) + " t", String(localized: "over 10", comment: "Glucose insight: hours above 10 mmol/L label"))
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline)
            Text(label).font(.caption).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Time in range day by day, the last two weeks: one bar a day, newest on the right.
private struct RecentDaysRow: View {
    let days: [GlucoseInsightDay]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Last 14 days", comment: "Glucose insight: time in range day by day")
                Spacer()
                if let first = days.first, let last = days.last {
                    Text(verbatim: "\(first.timeInRangePercent) → \(last.timeInRangePercent) %")
                        .foregroundColor(.secondary)
                }
            }
            .font(.subheadline)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(days, id: \.date) { day in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Self.color(day))
                        .frame(height: max(4, CGFloat(day.timeInRangePercent) * 0.4))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(verbatim: "\(day.date.formatted(.dateTime.weekday(.abbreviated).day())): \(day.timeInRangePercent) %"))
                }
            }
            .frame(height: 40, alignment: .bottom)
        }
    }

    static func color(_ day: GlucoseInsightDay) -> Color {
        if day.lowEpisodes > 0 && day.timeInRangePercent < 70 { return .red.opacity(0.7) }
        if day.timeInRangePercent >= 70 { return .green.opacity(0.7) }
        if day.timeInRangePercent >= 50 { return .orange.opacity(0.7) }
        return .red.opacity(0.7)
    }
}
