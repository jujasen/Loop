//
//  InsightBoardView.swift
//  Loop and LoopFollow (the same file in both)
//
//  The insight board as list sections, for the insight screen in Loop and the insight tab in
//  LoopFollow. Short lines, colours and small pictures instead of paragraphs (Julia, 3 December
//  2026: "kort, veldig oversiktlig, og helst visuelt … absolutt ingen vegg av tekst").
//

import Charts
import SwiftUI

/// How a change is going in this app, while the other app or Loop carries it out.
enum InsightBoardChangeProgress: Equatable {
    case idle
    case working
    case sent
    /// Carried out (for a change the AI chat proposed, which is not on the board).
    case done
    case failed(String)
}

extension InsightBoardSections where Setup == EmptyView, AfterNow == EmptyView {
    init(
        board: InsightBoard,
        activate: ((InsightBoard.Change) -> Void)? = nil,
        undo: ((InsightBoard.Change) -> Void)? = nil,
        decide: ((InsightBoard.Change, InsightBoard.Decision?) -> Void)? = nil,
        progress: @escaping (InsightBoard.Change) -> InsightBoardChangeProgress = { _ in .idle }
    ) {
        self.init(board: board, activate: activate, undo: undo, decide: decide, progress: progress, setup: { EmptyView() }, afterNow: { EmptyView() })
    }
}

/// The insight as list sections, the same in Loop and LoopFollow. Since 6 December 2026 one AI
/// assessment is what everything shows (Julia: "Det må være EN kontekst og EN sannhet"), and no
/// section is a wall of text ("Den skal gi meg et KJAPT overblikk"): now, the changes ready to
/// turn on, the meals day by day, the chat, the high watch and the 14 days at the bottom.
struct InsightBoardSections<Setup: View, AfterNow: View>: View {
    let board: InsightBoard
    /// Turns a board change on; nil where this app can't.
    var activate: ((InsightBoard.Change) -> Void)?
    var undo: ((InsightBoard.Change) -> Void)?
    /// Holds a change back, or marks it as not useful or wrong; nil puts it back.
    var decide: ((InsightBoard.Change, InsightBoard.Decision?) -> Void)?
    var progress: (InsightBoard.Change) -> InsightBoardChangeProgress = { _ in .idle }
    /// Turns on a change the AI proposed (its assessment's or the chat's).
    var activateProposal: ((InsightChatProposal) -> Void)?
    var proposalProgress: (InsightChatProposal) -> InsightBoardChangeProgress = { _ in .idle }
    /// Changes the high watch: "mode:suggest", "followsAI:on".
    var changeWatch: ((String) -> Void)?
    /// Opens the high watch's open suggestion.
    var reviewWatch: (() -> Void)?
    /// Each app's rows about the sets and the kindergarten days, folded under the meals.
    let setup: Setup
    /// The chat, after the meals.
    let afterNow: AfterNow

    init(
        board: InsightBoard,
        activate: ((InsightBoard.Change) -> Void)? = nil,
        undo: ((InsightBoard.Change) -> Void)? = nil,
        decide: ((InsightBoard.Change, InsightBoard.Decision?) -> Void)? = nil,
        progress: @escaping (InsightBoard.Change) -> InsightBoardChangeProgress = { _ in .idle },
        activateProposal: ((InsightChatProposal) -> Void)? = nil,
        proposalProgress: @escaping (InsightChatProposal) -> InsightBoardChangeProgress = { _ in .idle },
        changeWatch: ((String) -> Void)? = nil,
        reviewWatch: (() -> Void)? = nil,
        @ViewBuilder setup: () -> Setup,
        @ViewBuilder afterNow: () -> AfterNow
    ) {
        self.board = board
        self.activate = activate
        self.undo = undo
        self.decide = decide
        self.progress = progress
        self.activateProposal = activateProposal
        self.proposalProgress = proposalProgress
        self.changeWatch = changeWatch
        self.reviewWatch = reviewWatch
        self.setup = setup()
        self.afterNow = afterNow()
    }

    @State private var confirming: InsightBoard.Change?
    @State private var confirmingProposal: InsightChatProposal?
    @State private var markingWrong: InsightBoard.Change?
    @State private var wrongReason = ""
    @State private var showsHeld = false
    @State private var dayIndex = 0
    @State private var expandedMeal: String?
    @State private var showsWhy = false
    @State private var showsSetup = false
    /// What was just chosen here, until the board says the same.
    @State private var watchMode: String?
    @State private var watchFollowsAI: Bool?
    @State private var confirmsAutomatic = false

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    private var ai: InsightBoard.AIAssessment? {
        board.ai.flatMap { $0.isFresh(at: Date()) ? $0 : nil }
    }

    var body: some View {
        Group {
            nowSection
            readySection
            mealsSection
            afterNow
            if let watch = board.highWatch {
                watchSection(watch)
            }
            setupSection
            if let range = board.dayRange, range.contains(where: { $0 != nil }) {
                rangeSection(range)
            }
        }
        .alert(item: $confirming) { change in
            let item = ready.first { $0.change.id == change.id }
            return Alert(
                title: Text(item?.title ?? change.label),
                message: Text([item?.set?.text, change.reason].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")),
                primaryButton: .default(Text(Self.text("Turn On"))) { activate?(change) },
                secondaryButton: .cancel()
            )
        }
        .alert(Self.text("Wrong Assessment"), isPresented: Binding(get: { markingWrong != nil }, set: { if !$0 { markingWrong = nil } })) {
            TextField(Self.text("What is wrong? (optional)"), text: $wrongReason)
            Button(Self.text("Mark as Wrong")) {
                if let change = markingWrong {
                    let reason = wrongReason.trimmingCharacters(in: .whitespacesAndNewlines)
                    decide?(change, InsightBoard.Decision(kind: .wrong, date: Date(), until: nil, comment: reason.isEmpty ? nil : reason))
                }
                markingWrong = nil
                wrongReason = ""
            }
            Button(Self.text("Cancel"), role: .cancel) {
                markingWrong = nil
                wrongReason = ""
            }
        } message: {
            Text(Self.text("It is hidden for two weeks, and the AI is told what you write so it does not suggest the same again."))
        }
    }

    // MARK: Now

    @ViewBuilder
    private var nowSection: some View {
        let now = board.now.flatMap { Date().timeIntervalSince($0.date) < 20 * 60 ? $0 : nil }
        if ai != nil || now != nil {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    // The number, where it is heading, and the hours behind.
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if let now {
                            Text(InsightBoardFormat.mmol(now.mmol))
                                .font(.system(size: 40, weight: .bold).monospacedDigit())
                                .foregroundStyle(Self.glucoseColor(now.mmol))
                            Image(systemName: Self.arrow(now.change15))
                                .font(.title2.weight(.semibold))
                        }
                        if let outlook = ai?.outlookMmol {
                            Text(String(format: Self.text("in 2 h about %@"), InsightBoardFormat.mmol(outlook)))
                                .foregroundStyle(.secondary)
                        } else if let outlook = now?.outlook {
                            Text(outlook).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let ai {
                            InsightBoardPill(text: Self.statusText(ai.status), color: Self.statusColor(ai.status))
                        }
                    }
                    if let now, now.past.count >= 3 {
                        InsightBoardTrendChart(now: now)
                            .frame(height: 64)
                    }
                    if let ai {
                        Text(ai.headline)
                            .font(.headline)
                        Text(ai.trend)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if let now {
                        Text(now.span?.headline ?? now.headline)
                            .font(.headline)
                    }
                    actionBox(title: ai?.action ?? now?.action ?? "", detail: ai?.actionDetail, tone: ai.map(Self.tone) ?? now?.actionTone ?? .neutral)
                    if let watch = board.highWatch, let units = watch.openUnits, let reviewWatch {
                        Button(action: reviewWatch) {
                            Label(String(format: Self.text("The high watch suggests %@ U · Review"), units.formatted(.number.precision(.fractionLength(0...2)))), systemImage: watch.openFromAI == true ? "sparkles" : "chart.line.uptrend.xyaxis")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if let ai, !ai.why.isEmpty {
                        DisclosureGroup(isExpanded: $showsWhy) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(ai.why, id: \.self) { reason in
                                    Label(reason, systemImage: "circle.fill")
                                        .labelStyle(InsightBoardBulletStyle())
                                        .font(.subheadline)
                                }
                            }
                            .padding(.top, 4)
                        } label: {
                            Text(Self.text("Why?"))
                                .font(.subheadline)
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                if let ai {
                    Text(String(format: Self.text("Now · assessed %@"), ai.createdAt.formatted(date: .omitted, time: .shortened)))
                } else {
                    Text(Self.text("Now"))
                }
            }
        }
    }

    private func actionBox(title: String, detail: String?, tone: InsightBoard.Tone) -> some View {
        let color = InsightBoardColor.tone(tone == .neutral ? .good : tone)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    static func tone(_ ai: InsightBoard.AIAssessment) -> InsightBoard.Tone {
        switch ai.status {
        case .good: return .good
        case .watch: return .watch
        case .act: return .bad
        }
    }

    static func statusText(_ status: InsightBoard.AIAssessment.Status) -> String {
        switch status {
        case .good: return text("Fine")
        case .watch: return text("Keep an eye")
        case .act: return text("Do something")
        }
    }

    static func statusColor(_ status: InsightBoard.AIAssessment.Status) -> Color {
        switch status {
        case .good: return .green
        case .watch: return .orange
        case .act: return .red
        }
    }

    static func glucoseColor(_ mmol: Double) -> Color {
        mmol < 3.9 ? .red : mmol > 10 ? .orange : .green
    }

    static func arrow(_ change15: Double?) -> String {
        let change = change15 ?? 0
        if change >= 1 { return "arrow.up" }
        if change >= 0.4 { return "arrow.up.right" }
        if change <= -1 { return "arrow.down" }
        if change <= -0.4 { return "arrow.down.right" }
        return "arrow.right"
    }

    // MARK: Ready to change

    /// One row per change ready to turn on: the AI's, or the board's own without an assessment.
    private struct Ready: Identifiable {
        var id: String { change.id }
        var change: InsightBoard.Change
        var proposal: InsightChatProposal?
        /// Which setting and the values: "Carb ratio 11–14: 20 → 17".
        var title: String
        /// Which set it changes, when Loop has two.
        var set: InsightBoardSetTag?
    }

    private var ready: [Ready] {
        if let ai {
            return ai.proposals.map { Ready(change: $0.asChange, proposal: $0, title: $0.labelWithoutSet, set: InsightBoardSetTag(proposal: $0, board: board)) }
        }
        return board.settings.compactMap { check in
            guard let change = check.change, change.state == .open else { return nil }
            return Ready(change: change, proposal: nil, title: "\(check.title): \(change.label)", set: InsightBoardSetTag(changeID: change.id, board: board))
        }
    }

    @ViewBuilder
    private var readySection: some View {
        let all = ready
        let held = all.filter { $0.change.decision?.isActive(at: Date()) == true }
        let open = all.filter { $0.change.decision?.isActive(at: Date()) != true }
        Section {
            if open.isEmpty {
                Label(Self.text("Nothing to change now."), systemImage: "checkmark.seal")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(open) { item in
                readyRow(item)
            }
            if !held.isEmpty {
                DisclosureGroup(isExpanded: $showsHeld) {
                    ForEach(held) { item in
                        if let decision = item.change.decision {
                            decisionRow(item.change, decision)
                        }
                    }
                } label: {
                    Text(String(format: Self.text("Held back or rejected: %d"), held.count))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(open.isEmpty ? Self.text("Ready to Change") : String(format: Self.text("Ready to Change · %d"), open.count))
        } footer: {
            Text(Self.text("Change one thing at a time and give it three days."))
        }
        .alert(item: $confirmingProposal) { proposal in
            Alert(
                title: Text(proposal.labelWithoutSet),
                message: Text([InsightBoardSetTag(proposal: proposal, board: board)?.text, proposal.why].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")),
                primaryButton: .default(Text(Self.text("Turn On"))) { activateProposal?(proposal) },
                secondaryButton: .cancel()
            )
        }
    }

    private func readyRow(_ item: Ready) -> some View {
        let state = item.proposal.map(proposalProgress) ?? progress(item.change)
        return VStack(alignment: .leading, spacing: 6) {
            if let set = item.set {
                InsightBoardSetBadge(tag: set, today: board.sets?.today)
            }
            Text(item.title)
                .font(.subheadline.weight(.semibold))
            if !item.change.reason.isEmpty {
                Text(item.change.reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                switch state {
                case .working:
                    ProgressView()
                    Text(Self.text("Turning on…")).font(.caption)
                case .sent:
                    Label(Self.text("Sent to Loop"), systemImage: "paperplane.fill").font(.caption).foregroundStyle(.secondary)
                case .done:
                    Label(Self.text("Turned on"), systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                case let .failed(message):
                    Text(message).font(.caption).foregroundStyle(.red)
                case .idle:
                    if (item.proposal != nil && activateProposal != nil) || (item.proposal == nil && activate != nil) {
                        Button {
                            if let proposal = item.proposal { confirmingProposal = proposal } else { confirming = item.change }
                        } label: {
                            Text(Self.text("Turn On"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.accentColor)
                    }
                }
                Spacer(minLength: 0)
                if decide != nil, state == .idle {
                    decisionMenu(item.change)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// Not now, not useful or wrong, instead of turning it on.
    private func decisionMenu(_ change: InsightBoard.Change) -> some View {
        Menu {
            Section(Self.text("Hold Back")) {
                ForEach([3, 7, 14], id: \.self) { days in
                    Button {
                        decide?(change, InsightBoard.Decision(kind: .held, date: Date(), until: Date().addingTimeInterval(TimeInterval(days) * 24 * 3600), comment: nil))
                    } label: {
                        Label(String(format: Self.text("Wait %d days"), days), systemImage: "pause.circle")
                    }
                }
            }
            Button {
                decide?(change, InsightBoard.Decision(kind: .notUseful, date: Date(), until: nil, comment: nil))
            } label: {
                Label(Self.text("Not Useful"), systemImage: "hand.thumbsdown")
            }
            Button(role: .destructive) {
                wrongReason = ""
                markingWrong = change
            } label: {
                Label(Self.text("Wrong Assessment…"), systemImage: "xmark.octagon")
            }
        } label: {
            Label(Self.text("Hold back or reject"), systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(minWidth: 40, minHeight: 36)
        }
        .accessibilityLabel(Self.text("Hold back or reject"))
    }

    private func decisionRow(_ change: InsightBoard.Change, _ decision: InsightBoard.Decision) -> some View {
        HStack(spacing: 8) {
            Image(systemName: decision.kind == .held ? "pause.circle.fill" : decision.kind == .wrong ? "xmark.octagon.fill" : "hand.thumbsdown.fill")
                .foregroundStyle(.secondary)
            Text(Self.decisionText(change, decision))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if decide != nil {
                Button(Self.text("Show Again")) { decide?(change, nil) }
                    .font(.caption)
                    .buttonStyle(.borderless)
            }
        }
    }

    static func decisionText(_ change: InsightBoard.Change, _ decision: InsightBoard.Decision) -> String {
        switch decision.kind {
        case .held:
            let until = (decision.until ?? decision.date.addingTimeInterval(3 * 24 * 3600)).formatted(.dateTime.day().month(.abbreviated))
            return String(format: text("%1$@ held back until %2$@"), change.label, until)
        case .notUseful:
            return String(format: text("%@ marked as not useful"), change.label)
        case .wrong:
            return String(format: text("%@ marked as a wrong assessment"), change.label)
        }
    }

    // MARK: Meals, day by day

    @ViewBuilder
    private var mealsSection: some View {
        let days = board.meals
        if !days.isEmpty {
            let index = min(dayIndex, days.count - 1)
            let day = days[index]
            Section {
                HStack {
                    Button {
                        dayIndex = min(index + 1, days.count - 1)
                        expandedMeal = nil
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 36, height: 30)
                    }
                    .buttonStyle(.borderless)
                    .disabled(index >= days.count - 1)
                    Spacer()
                    Text(day.title)
                        .font(.headline)
                    Spacer()
                    Button {
                        dayIndex = max(index - 1, 0)
                        expandedMeal = nil
                    } label: {
                        Image(systemName: "chevron.right").frame(width: 36, height: 30)
                    }
                    .buttonStyle(.borderless)
                    .disabled(index == 0)
                }
                if index == 0, let line = ai?.day {
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if day.meals.isEmpty {
                    Text(Self.text("No meals."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(day.meals) { meal in
                    mealRow(meal, today: index == 0)
                }
            } header: {
                Text(Self.text("Meals"))
            }
        }
    }

    private func mealRow(_ meal: InsightBoard.Meal, today: Bool) -> some View {
        let time = Self.clock(meal.date)
        let verdict = today ? ai?.meals.first { $0.time == time } : nil
        let grams = (meal.amounts.components(separatedBy: " · ").first ?? meal.amounts)
            .replacingOccurrences(of: " karbo", with: "").replacingOccurrences(of: " carbs", with: "")
        let expanded = expandedMeal == meal.id
        return Button {
            expandedMeal = expanded ? nil : meal.id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(time).monospacedDigit().foregroundStyle(.secondary)
                    (Text(meal.name) + Text(verbatim: " · " + grams).foregroundColor(.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Group {
                        if let verdict {
                            Text(Self.verdictText(verdict.verdict))
                                .foregroundStyle(Self.verdictColor(verdict.verdict))
                        } else {
                            Text(Self.outcomeText(meal.outcome))
                                .foregroundStyle(InsightBoardColor.outcome(meal.outcome))
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                }
                .font(.subheadline)
                if expanded {
                    Text([verdict?.note, meal.course].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    static func clock(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    static func verdictText(_ verdict: InsightBoard.AIAssessment.Verdict) -> String {
        switch verdict {
        case .good: return text("Good")
        case .tooLittle: return text("Too little insulin")
        case .tooMuch: return text("Too much insulin")
        case .both: return text("Low, then high")
        case .ongoing: return text("Ongoing")
        }
    }

    static func verdictColor(_ verdict: InsightBoard.AIAssessment.Verdict) -> Color {
        switch verdict {
        case .good: return .green
        case .tooLittle: return .orange
        case .tooMuch: return .red
        case .both: return .purple
        case .ongoing: return .gray
        }
    }

    static func outcomeText(_ outcome: InsightBoard.Meal.Outcome) -> String {
        switch outcome {
        case .hit: return text("Good")
        case .tooLittle: return text("Too little insulin")
        case .tooMuch: return text("Too much insulin")
        case .both: return text("Low, then high")
        case .ongoing: return text("Ongoing")
        }
    }

    // MARK: The high watch

    private func watchSection(_ watch: InsightBoard.HighWatch) -> some View {
        let mode = watchMode ?? watch.mode
        let follows = watchFollowsAI ?? watch.followsAI
        return Section {
            Picker(selection: Binding(get: { mode }, set: { new in
                if new == "automatic" {
                    confirmsAutomatic = true
                } else {
                    watchMode = new
                    changeWatch?("mode:" + new)
                }
            })) {
                Text(Self.text("Off")).tag("off")
                Text(Self.text("Suggest")).tag("suggest")
                Text(Self.text("Gives itself")).tag("automatic")
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .disabled(changeWatch == nil)
            Toggle(isOn: Binding(get: { follows }, set: { new in
                watchFollowsAI = new
                changeWatch?("followsAI:" + (new ? "on" : "off"))
            })) {
                Label(Self.text("Use the AI's assessment"), systemImage: "sparkles")
            }
            .disabled(changeWatch == nil)
        } header: {
            Text(Self.text("📈 High Watch"))
        } footer: {
            Text(follows
                 ? Self.text("When the AI says a correction is needed, the high watch suggests it, or gives it itself in «Gives itself». Its limits always hold.")
                 : Self.text("The high watch uses its own rules."))
        }
        .alert(Self.text("Let the high watch give by itself?"), isPresented: $confirmsAutomatic) {
            Button(Self.text("Gives itself")) {
                watchMode = "automatic"
                changeWatch?("mode:automatic")
            }
            Button(Self.text("Cancel"), role: .cancel) {}
        } message: {
            Text(Self.text("It gives the correction without asking, within its limits: at most 0.8 U a dose and its limits for active insulin and per evening."))
        }
        .onChange(of: watch) { _, _ in
            watchMode = nil
            watchFollowsAI = nil
        }
    }

    // MARK: Sets

    @ViewBuilder
    private var setupSection: some View {
        if board.splitByDayKind || !(setup is EmptyView) {
            Section {
                DisclosureGroup(isExpanded: $showsSetup) {
                    setup
                    if let table = board.sets {
                        InsightBoardSetTableView(table: table, tab: table.today ?? "🏫")
                        InsightBoardSetTableView(table: table, tab: "both")
                    }
                } label: {
                    Text(Self.text("Sets and Kindergarten Days"))
                }
            }
        }
    }

    // MARK: 14 days

    private func rangeSection(_ range: [Int?]) -> some View {
        let values = range.compactMap { $0 }
        let average = values.isEmpty ? 0 : values.reduce(0, +) / values.count
        return Section {
            HStack(spacing: 3) {
                ForEach(Array(range.enumerated()), id: \.offset) { _, value in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Self.rangeColor(value))
                        .frame(height: 26)
                        .overlay {
                            if let value {
                                Text(verbatim: "\(value)")
                                    .font(.system(size: 9).monospacedDigit())
                                    .foregroundStyle(.primary.opacity(0.8))
                                    .minimumScaleFactor(0.6)
                            }
                        }
                }
            }
            .padding(.vertical, 2)
        } header: {
            HStack {
                Text(Self.text("14 Days in Range"))
                Spacer()
                Text(String(format: Self.text("average %d %%"), average))
            }
        }
    }

    static func rangeColor(_ value: Int?) -> Color {
        guard let value else { return Color.gray.opacity(0.15) }
        if value >= 70 { return Color.green.opacity(0.45) }
        if value >= 50 { return Color.orange.opacity(0.45) }
        return Color.red.opacity(0.45)
    }
}

/// A small bullet before a short line.
/// Which of Loop's two sets a change is for, said in words so it is never a guess.
enum InsightBoardSetTag: Equatable {
    case kindergarten
    case home
    case both

    /// The AI's or the chat's proposal. Only basal, carb ratio and ISF differ between the sets;
    /// the correction range and the safety limit are one for every day, so both sets. The high
    /// watch is not in a set at all.
    init?(proposal: InsightChatProposal, board: InsightBoard) {
        switch proposal.setting {
        case .carbRatio, .insulinSensitivity, .basalRate: self.init(raw: proposal.set, board: board)
        case .correctionRange, .suspendThreshold: self.init(raw: "both", board: board)
        default: return nil
        }
    }

    /// A change on the board: "carbRatio|kindergarten|11-14|20.000>17.000", or
    /// "correction-range|…" and "safety-limit|…", which are the same every day.
    init?(changeID: String, board: InsightBoard) {
        let parts = changeID.split(separator: "|", omittingEmptySubsequences: false)
        if parts.count == 4 {
            self.init(raw: String(parts[1]), board: board)
        } else if let first = parts.first, first == "correction-range" || first == "safety-limit" {
            self.init(raw: "both", board: board)
        } else {
            return nil
        }
    }

    private init?(raw: String, board: InsightBoard) {
        switch raw {
        case "kindergarten": self = .kindergarten
        case "home": self = .home
        case "both" where board.sets != nil: self = .both
        default: return nil
        }
    }

    var symbol: String {
        switch self {
        case .kindergarten: return "🏫"
        case .home: return "🏠"
        case .both: return "🏫🏠"
        }
    }

    var text: String {
        switch self {
        case .kindergarten: return String(localized: "🏫 Kindergarten days", table: "InsightBoard")
        case .home: return String(localized: "🏠 Home days", table: "InsightBoard")
        case .both: return String(localized: "🏫🏠 Both sets", table: "InsightBoard")
        }
    }

    var color: Color {
        switch self {
        case .kindergarten: return .blue
        case .home: return .orange
        case .both: return .purple
        }
    }
}

/// A small tag over a change: "🏫 Kindergarten days · today".
struct InsightBoardSetBadge: View {
    let tag: InsightBoardSetTag
    /// "🏫" or "🏠", the set in use today.
    let today: String?

    var body: some View {
        let isToday = tag != .both && today == tag.symbol
        Text(isToday ? String(format: String(localized: "%@ · today", table: "InsightBoard"), tag.text) : tag.text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tag.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tag.color.opacity(0.14), in: Capsule())
    }
}

struct InsightBoardBulletStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon
                .font(.system(size: 5))
                .foregroundStyle(.secondary)
            configuration.title
        }
    }
}

/// The last three hours and Loop's line on, small, with dots for food and doses.
struct InsightBoardTrendChart: View {
    let now: InsightBoard.Now

    var body: some View {
        let values = now.past.map(\.mmol) + now.forecast.map(\.mmol)
        let top = max(12, (values.max() ?? 10) + 1)
        Chart {
            RectangleMark(xStart: .value("from", -180), xEnd: .value("to", 120), yStart: .value("low", 3.9), yEnd: .value("high", 10))
                .foregroundStyle(Color.green.opacity(0.1))
            ForEach(Array(now.past.enumerated()), id: \.offset) { _, point in
                LineMark(x: .value("minutes", point.minutes), y: .value("mmol", point.mmol), series: .value("line", "past"))
                    .foregroundStyle(InsightBoardSectionsColor.line(point.mmol))
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            ForEach(Array(now.forecast.filter { $0.minutes <= 120 }.enumerated()), id: \.offset) { _, point in
                LineMark(x: .value("minutes", point.minutes), y: .value("mmol", point.mmol), series: .value("line", "forecast"))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            }
            ForEach(Array(now.markers.enumerated()), id: \.offset) { _, marker in
                PointMark(x: .value("minutes", marker.minutes), y: .value("mmol", 1.5))
                    .symbolSize(28)
                    .foregroundStyle(marker.kind == .carbs ? Color.orange : Color.blue)
            }
        }
        .chartXScale(domain: -180 ... 120)
        .chartYScale(domain: 0 ... top)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [4, 10]) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
    }
}

enum InsightBoardSectionsColor {
    static func line(_ mmol: Double) -> Color {
        mmol < 3.9 ? .red : mmol > 10 ? .orange : .blue
    }
}

// MARK: - Pieces

enum InsightBoardFormat {
    static func mmol(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }
}

enum InsightBoardColor {
    static func tone(_ tone: InsightBoard.Tone) -> Color {
        switch tone {
        case .good: return .green
        case .watch: return .orange
        case .bad: return .red
        case .low: return .blue
        case .neutral: return .gray
        }
    }

    static func status(_ status: InsightBoard.Check.Status) -> Color {
        switch status {
        case .fits: return .green
        case .tooWeak, .tooStrong: return .red
        case .varies: return .orange
        case .new, .tip: return .blue
        case .off, .unknown: return .gray
        }
    }

    static func outcome(_ outcome: InsightBoard.Meal.Outcome) -> Color {
        switch outcome {
        case .hit: return .green
        case .tooLittle: return .orange
        case .tooMuch: return .red
        case .both: return .purple
        case .ongoing: return .gray
        }
    }
}

struct InsightBoardPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

struct InsightBoardChip: View {
    let driver: InsightBoard.Driver

    var body: some View {
        HStack(spacing: 4) {
            if driver.symbolIsSystem {
                Image(systemName: driver.symbol)
            } else {
                Text(driver.symbol)
            }
            Text(driver.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(driver.tone == .neutral ? Color.primary : InsightBoardColor.tone(driver.tone))
        .background((driver.tone == .neutral ? Color.gray : InsightBoardColor.tone(driver.tone)).opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// One reason, as a whole sentence with its symbol.
struct InsightBoardReasonRow: View {
    let symbol: String
    let symbolIsSystem: Bool
    let text: String
    let tone: InsightBoard.Tone

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if symbolIsSystem {
                    Image(systemName: symbol)
                } else {
                    Text(symbol)
                }
            }
            .font(.subheadline)
            .foregroundStyle(tone == .neutral ? Color.secondary : InsightBoardColor.tone(tone))
            .frame(width: 20)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Tabs as buttons, each with how many settings in it want a look.
struct InsightBoardTabs: View {
    let tabs: [(id: String, title: String, count: Int)]
    let selected: String
    var select: (String) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.id) { tab in
                let isSelected = tab.id == selected
                Button {
                    select(tab.id)
                } label: {
                    HStack(spacing: 4) {
                        Text(tab.title)
                            .font(.footnote.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if tab.count > 0 {
                            Text("\(tab.count)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange, in: Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(.systemBackground))
                                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(.tertiarySystemFill)))
    }
}

/// Both sets side by side, with what a suggestion would make each value. The chosen set's column
/// stands out; "both" shows the evening and night, the same in each set.
struct InsightBoardSetTableView: View {
    let table: InsightBoard.SetTable
    let tab: String

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    var body: some View {
        let shared = tab == "both"
        let rows = table.rows.filter { $0.shared == shared }
        let settings = rows.reduce(into: [String]()) { names, row in
            if !names.contains(row.setting) { names.append(row.setting) }
        }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(shared ? Self.text("17–06, the same in both") : Self.text("06–17"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !shared {
                        column(Text(verbatim: "🏫 ") + Text(Self.text("Kindergarten")), selected: tab == "🏫")
                        column(Text(verbatim: "🏠 ") + Text(Self.text("Home")), selected: tab == "🏠")
                    }
                }
                .font(.caption2)
                ForEach(settings, id: \.self) { setting in
                    let group = rows.filter { $0.setting == setting }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(setting) (\(group.first?.unit ?? ""))")
                            .font(.footnote.weight(.semibold))
                        ForEach(group) { row in
                            HStack {
                                Text(row.hours)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if shared {
                                    value(row.kindergarten, row.kindergartenProposed, selected: true)
                                } else {
                                    value(row.kindergarten, row.kindergartenProposed, selected: tab == "🏫")
                                    value(row.home, row.homeProposed, selected: tab == "🏠")
                                }
                            }
                            .font(.footnote.monospacedDigit())
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func column(_ title: Text, selected: Bool) -> some View {
        title
            .fontWeight(selected ? .semibold : .regular)
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 104, alignment: .trailing)
    }

    private func value(_ now: String, _ proposed: String?, selected: Bool) -> some View {
        HStack(spacing: 3) {
            Text(now)
                .foregroundStyle(selected ? Color.primary : Color.secondary)
            if let proposed {
                Text(verbatim: "→ \(proposed)")
                    .fontWeight(.semibold)
                    .foregroundStyle(selected ? Color.orange : Color.orange.opacity(0.6))
            }
        }
        .fontWeight(selected ? .semibold : .regular)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .frame(width: 104, alignment: .trailing)
    }
}

/// Insulin on board against what the food on board needs, as two bars (boards from an older Loop).
struct InsightBoardBalanceView: View {
    let balance: InsightBoard.Balance

    var body: some View {
        let top = max(balance.insulinUnits, balance.carbsNeedUnits, 0.1)
        VStack(alignment: .leading, spacing: 3) {
            bar(String(localized: "Insulin on board", table: "InsightBoard"), balance.insulinUnits, top, .blue)
            bar(String(localized: "The food needs", table: "InsightBoard"), balance.carbsNeedUnits, top, .orange)
            Text(balance.text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(InsightBoardColor.tone(balance.tone))
        }
    }

    private func bar(_ title: String, _ value: Double, _ top: Double, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            GeometryReader { geometry in
                Capsule()
                    .fill(color.opacity(0.75))
                    .frame(width: max(2, geometry.size.width * value / top))
            }
            .frame(height: 8)
            Text(value.formatted(.number.precision(.fractionLength(0...2))) + " " + String(localized: "U", table: "InsightBoard"))
                .font(.caption2.monospacedDigit())
                .frame(width: 44, alignment: .trailing)
        }
    }
}

/// Three hours back, three on: the readings, Loop's forecast dashed, the range in green and where
/// the times most like now were two hours later.
struct InsightBoardNowChart: View {
    let now: InsightBoard.Now

    var body: some View {
        let values = now.past.map(\.mmol) + now.forecast.map(\.mmol) + [now.similar?.high ?? 0]
        let top = max(12, (values.max() ?? 10) + 1)
        Chart {
            RectangleMark(xStart: .value("from", -180), xEnd: .value("to", 180), yStart: .value("low", 3.9), yEnd: .value("high", 10))
                .foregroundStyle(Color.green.opacity(0.1))
            if let band = now.similar {
                RectangleMark(xStart: .value("from", band.minutes - 12), xEnd: .value("to", band.minutes + 12), yStart: .value("low", band.low), yEnd: .value("high", band.high))
                    .foregroundStyle(Color.orange.opacity(0.3))
                    .cornerRadius(3)
            }
            ForEach(Array(now.past.enumerated()), id: \.offset) { _, point in
                LineMark(x: .value("minutes", point.minutes), y: .value("mmol", point.mmol), series: .value("line", "past"))
                    .foregroundStyle(Color.blue)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            ForEach(Array(now.forecast.enumerated()), id: \.offset) { _, point in
                LineMark(x: .value("minutes", point.minutes), y: .value("mmol", point.mmol), series: .value("line", "forecast"))
                    .foregroundStyle(Color.blue.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 4]))
            }
            ForEach(Array(now.markers.enumerated()), id: \.offset) { _, marker in
                PointMark(x: .value("minutes", marker.minutes), y: .value("mmol", marker.kind == .carbs ? 1.2 : 2.6))
                    .symbolSize(0)
                    .annotation(position: .overlay) {
                        Text(marker.label)
                            .font(.system(size: 9))
                            .foregroundStyle(marker.kind == .carbs ? Color.primary : Color.blue)
                    }
            }
            RuleMark(x: .value("now", 0))
                .foregroundStyle(Color.secondary.opacity(0.4))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
        }
        .chartXScale(domain: -180 ... 180)
        .chartYScale(domain: 0 ... top)
        .chartXAxis {
            AxisMarks(values: [-180, -120, -60, 0, 60, 120, 180]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let minutes = value.as(Int.self) {
                        Text(minutes == 0 ? String(localized: "now", table: "InsightBoard") : String(format: String(localized: "%@%d h", table: "InsightBoard"), minutes > 0 ? "+" : "", minutes / 60))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [4, 10, top >= 15 ? 15 : top]) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
    }
}

/// The rows of days: one square per day, coloured by how Loop's forecast missed.
struct InsightBoardDaysGrid: View {
    let days: InsightBoard.Days

    var body: some View {
        let count = max(days.dates.count, 1)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(days.rows) { row in
                HStack(spacing: 4) {
                    Text(row.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .leading)
                    GeometryReader { geometry in
                        let width = (geometry.size.width - CGFloat(count - 1) * 3) / CGFloat(count)
                        HStack(spacing: 3) {
                            ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                                ZStack {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(cell.miss == nil && cell.percent == nil ? Color.gray.opacity(0.15) : InsightBoardColor.tone(cell.tone).opacity(strength(cell)))
                                    if let percent = cell.percent {
                                        Text("\(percent)")
                                            .font(.system(size: 8, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(.white)
                                            .minimumScaleFactor(0.6)
                                    }
                                }
                                .frame(width: max(4, width), height: 16)
                            }
                        }
                    }
                    .frame(height: 16)
                }
            }
            // Pods and setting changes under their day.
            HStack(spacing: 4) {
                Color.clear.frame(width: 52, height: 1)
                GeometryReader { geometry in
                    let width = (geometry.size.width - CGFloat(count - 1) * 3) / CGFloat(count)
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(days.markers.enumerated()), id: \.offset) { _, marker in
                            Text(marker.symbol)
                                .font(.system(size: 10))
                                .frame(width: max(4, width))
                                .offset(x: CGFloat(marker.day) * (width + 3))
                                .accessibilityLabel(marker.text)
                        }
                    }
                }
                .frame(height: 12)
            }
            HStack(spacing: 4) {
                Color.clear.frame(width: 52, height: 1)
                if let first = days.dates.first, let last = days.dates.last {
                    Text(first.formatted(.dateTime.day().month(.abbreviated)))
                    Spacer()
                    Text(last.formatted(.dateTime.day().month(.abbreviated)))
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if !days.markers.isEmpty {
                Text(days.markers.suffix(4).map { "\($0.symbol) \(days.dates.indices.contains($0.day) ? days.dates[$0.day].formatted(.dateTime.day().month(.abbreviated)) : ""): \($0.text)" }.joined(separator: "   "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func strength(_ cell: InsightBoard.Cell) -> Double {
        if let miss = cell.miss { return min(1, 0.45 + abs(miss) / 4) }
        return 0.85
    }
}

struct InsightBoardSparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geometry in
            let low = min(values.min() ?? 4, 3.9)
            let high = max(values.max() ?? 10, 10)
            let span = max(high - low, 1)
            ZStack {
                // The range, faintly.
                Path { path in
                    let top = geometry.size.height * (1 - CGFloat((10 - low) / span))
                    let bottom = geometry.size.height * (1 - CGFloat((3.9 - low) / span))
                    path.addRect(CGRect(x: 0, y: top, width: geometry.size.width, height: bottom - top))
                }
                .fill(Color.green.opacity(0.12))
                Path { path in
                    for (index, value) in values.enumerated() {
                        let x = values.count > 1 ? geometry.size.width * CGFloat(index) / CGFloat(values.count - 1) : 0
                        let y = geometry.size.height * (1 - CGFloat((value - low) / span))
                        if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                .stroke(Color.blue, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
    }
}

/// Lays chips out in lines, wrapping as needed.
struct InsightBoardFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var line: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += line + spacing
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: width.isFinite ? width : x, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var line: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += line + spacing
                line = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: - The AI chat

/// The conversation with the AI, kept on this phone. `ask` sends the system text and the turns
/// to the model and returns its JSON answer; each app has its own way to reach the model.
@MainActor
final class InsightChatModel: ObservableObject {
    typealias Ask = (_ system: String, _ turns: [(role: String, content: String)]) async throws -> String

    @Published private(set) var messages: [InsightChatMessage]
    @Published private(set) var isAsking = false
    @Published var error: String?

    private let storageKey: String
    private let defaults: UserDefaults
    private let ask: Ask

    init(storageKey: String = "insightChatMessages", defaults: UserDefaults = .standard, ask: @escaping Ask) {
        self.storageKey = storageKey
        self.defaults = defaults
        self.ask = ask
        messages = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode([InsightChatMessage].self, from: $0) } ?? []
    }

    func send(_ text: String, board: InsightBoard) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAsking else { return }
        let now = Date()
        messages.append(InsightChatMessage(role: .user, text: trimmed, date: now))
        save()
        error = nil
        isAsking = true
        let system = InsightChat.system(board: board, now: now)
        let turns = InsightChat.turns(messages)
        Task {
            do {
                let answer = try await ask(system, turns)
                if let message = InsightChat.message(fromJSON: answer, now: Date()) {
                    messages.append(message)
                    save()
                } else {
                    error = String(localized: "The AI's answer couldn't be read. Try again.", table: "InsightBoard")
                }
            } catch {
                self.error = error.localizedDescription
            }
            isAsking = false
        }
    }

    func clear() {
        messages = []
        error = nil
        save()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(Array(messages.suffix(40))), forKey: storageKey)
    }
}

/// A section for the insight list: ask the AI about now, a pattern or a wish, and turn on what it
/// proposes. Nothing changes until someone taps «Turn On» and confirms.
struct InsightChatSection: View {
    @ObservedObject var model: InsightChatModel
    let board: InsightBoard
    /// Turns a proposal on; nil where this app can't.
    var activate: ((InsightChatProposal) -> Void)?
    var progress: (InsightChatProposal) -> InsightBoardChangeProgress = { _ in .idle }
    /// Keeps a fact for the insight; nil where this app can't.
    var remember: ((String) -> Void)?

    @State private var draft = ""
    @State private var confirming: InsightChatProposal?
    @State private var remembered: Set<String> = []
    @FocusState private var isTyping: Bool

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    private var examples: [String] {
        [
            Self.text("He is at 8–9 too often. I want him nearer 6."),
            Self.text("Why has he been high for so long?"),
            Self.text("Go through all the settings: what should we change first?"),
        ]
    }

    var body: some View {
        Section {
            if model.messages.isEmpty {
                Text(Self.text("Ask about now, a pattern or what you want to change. The AI sees every setting, the high watch and the last weeks."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ForEach(examples, id: \.self) { example in
                    Button {
                        model.send(example, board: board)
                    } label: {
                        Label(example, systemImage: "text.bubble")
                            .font(.subheadline)
                    }
                    .disabled(model.isAsking)
                }
            }
            ForEach(model.messages.suffix(10)) { message in
                bubble(message)
            }
            if model.isAsking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(Self.text("Thinking…"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = model.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(Self.text("Write to the AI…"), text: $draft, axis: .vertical)
                    .lineLimit(1 ... 6)
                    .focused($isTyping)
                    .submitLabel(.send)
                    .onSubmit(send)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.borderless)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isAsking)
                .accessibilityLabel(Self.text("Send"))
            }
            if !model.messages.isEmpty {
                Button(Self.text("New Conversation"), role: .destructive) {
                    model.clear()
                    remembered = []
                }
                .font(.footnote)
                .disabled(model.isAsking)
            }
        } header: {
            Label(Self.text("Ask the AI"), systemImage: "sparkles")
        } footer: {
            Text(Self.text("The AI can be wrong. A proposed change is checked by Loop against the setting now and Loop's limits, and nothing changes until you tap «Turn On»."))
        }
        .alert(item: $confirming) { proposal in
            Alert(
                title: Text(proposal.labelWithoutSet),
                message: Text([InsightBoardSetTag(proposal: proposal, board: board)?.text, proposal.why].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")),
                primaryButton: .default(Text(Self.text("Turn On"))) { activate?(proposal) },
                secondaryButton: .cancel()
            )
        }
    }

    private func send() {
        let text = draft
        draft = ""
        isTyping = false
        model.send(text, board: board)
    }

    @ViewBuilder
    private func bubble(_ message: InsightChatMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.subheadline)
                    .padding(10)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(message.text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.purple)
                }
                ForEach(message.proposals) { proposal in
                    proposalRow(proposal)
                }
                ForEach(message.remember, id: \.self) { fact in
                    rememberRow(fact)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func proposalRow(_ proposal: InsightChatProposal) -> some View {
        let state = progress(proposal)
        VStack(alignment: .leading, spacing: 4) {
            if let set = InsightBoardSetTag(proposal: proposal, board: board) {
                InsightBoardSetBadge(tag: set, today: board.sets?.today)
            }
            Text(proposal.labelWithoutSet)
                .font(.subheadline.weight(.semibold))
            if !proposal.why.isEmpty {
                Text(proposal.why)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch state {
            case .working:
                HStack(spacing: 6) {
                    ProgressView()
                    Text(Self.text("Turning on…")).font(.caption)
                }
            case .sent:
                Label(Self.text("Sent to Loop"), systemImage: "paperplane.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case let .failed(message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                if activate != nil {
                    Button(Self.text("Try Again")) { confirming = proposal }
                        .font(.caption)
                        .buttonStyle(.borderless)
                }
            case .done:
                Label(Self.text("Turned on"), systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            case .idle:
                if activate != nil {
                    Button {
                        confirming = proposal
                    } label: {
                        Text(Self.text("Turn On"))
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.accentColor)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.purple.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func rememberRow(_ fact: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "bookmark")
                .foregroundStyle(.secondary)
            Text(fact)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if remembered.contains(fact) {
                Image(systemName: "checkmark")
                    .foregroundStyle(.green)
                    .accessibilityLabel(Self.text("Remembered"))
            } else if let remember {
                Button(Self.text("Remember")) {
                    remember(fact)
                    remembered.insert(fact)
                }
                .font(.caption)
                .buttonStyle(.borderless)
            }
        }
    }
}
