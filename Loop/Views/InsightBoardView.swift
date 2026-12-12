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

/// The newest reading as the app's home screen shows it, so the insight never shows another number
/// (Julia, 7 December 2026: "BS verdi i ai innsikt viser ikke samme som på hjemskjermen").
struct InsightBoardLiveGlucose: Equatable {
    var mmol: Double
    var date: Date
    /// An SF Symbol for the trend, as on the home screen; nil to work it out from the board.
    var arrow: String?

    /// The arrow for a CGM trend as Nightscout and Dexcom name it ("FortyFiveUp").
    static func arrow(trend: String?) -> String? {
        switch trend {
        case "DoubleUp", "SingleUp", "TripleUp": return "arrow.up"
        case "FortyFiveUp": return "arrow.up.right"
        case "Flat": return "arrow.right"
        case "FortyFiveDown": return "arrow.down.right"
        case "SingleDown", "DoubleDown", "TripleDown": return "arrow.down"
        default: return nil
        }
    }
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
    /// Each app's way to the rest of the high watch's settings, as a row under its switches.
    var watchMore: AnyView?
    /// Has the settings gone through again now; nil where this app can't ask.
    var reviewAgain: (() -> Void)?
    /// The newest reading in this app, shown in place of the board's when it is newer.
    var live: InsightBoardLiveGlucose?
    /// This app is fetching the board again (LoopFollow) or Loop is working it out.
    var fetching = false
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
        watchMore: AnyView? = nil,
        reviewAgain: (() -> Void)? = nil,
        live: InsightBoardLiveGlucose? = nil,
        fetching: Bool = false,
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
        self.watchMore = watchMore
        self.reviewAgain = reviewAgain
        self.live = live
        self.fetching = fetching
        self.setup = setup()
        self.afterNow = afterNow()
    }

    /// The change whose explanation sheet is open, where it is also turned on.
    @State private var detail: String?
    @State private var markingWrong: InsightBoard.Change?
    @State private var wrongReason = ""
    @State private var showsHeld = false
    @State private var showsRejected = false
    @State private var showsFineSettings = false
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
        board.freshAssessment(at: Date())
    }

    private var review: InsightBoard.Review? {
        board.review.flatMap { $0.isFresh(at: Date()) ? $0 : nil }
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

    /// The number to show: this app's newest reading when it is at least as new as the board's.
    private func shownGlucose(_ now: InsightBoard.Now?) -> (mmol: Double, date: Date, arrow: String)? {
        let fresh = live.flatMap { Date().timeIntervalSince($0.date) < 20 * 60 ? $0 : nil }
        if let fresh, now.map({ fresh.date >= $0.date.addingTimeInterval(-60) }) ?? true {
            return (fresh.mmol, fresh.date, fresh.arrow ?? Self.arrow(now?.change15))
        }
        return now.map { ($0.mmol, $0.date, Self.arrow($0.change15)) }
    }

    /// When the glucose was read and the AI assessed, and whether a new one is on its way.
    private func updatedRow(glucose: Date?) -> some View {
        let assessing = board.assessingSince.map { Date().timeIntervalSince($0) < 6 * 60 } ?? false
        var parts: [String] = []
        if let glucose {
            parts.append(String(format: Self.text("Glucose %@"), Self.clock(glucose)))
        }
        if let ai {
            let minutes = Int(Date().timeIntervalSince(ai.createdAt) / 60)
            parts.append(minutes >= 2
                         ? String(format: Self.text("assessed %1$@ (%2$d min ago)"), Self.clock(ai.createdAt), minutes)
                         : String(format: Self.text("assessed %@"), Self.clock(ai.createdAt)))
        } else {
            parts.append(String(format: Self.text("updated %@"), Self.clock(board.computedAt)))
        }
        return HStack(spacing: 6) {
            Image(systemName: "clock")
            Text(parts.joined(separator: " · "))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            if assessing || fetching {
                ProgressView()
                    .controlSize(.mini)
                Text(assessing ? Self.text("New assessment coming…") : Self.text("Fetching…"))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var nowSection: some View {
        let now = board.now.flatMap { Date().timeIntervalSince($0.date) < 20 * 60 ? $0 : nil }
        let glucose = shownGlucose(now)
        if ai != nil || now != nil || glucose != nil {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    updatedRow(glucose: glucose?.date)
                    // The number, where it is heading, and the hours behind.
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if let glucose {
                            Text(InsightBoardFormat.mmol(glucose.mmol))
                                .font(.system(size: 40, weight: .bold).monospacedDigit())
                                .foregroundStyle(Self.glucoseColor(glucose.mmol))
                            Image(systemName: glucose.arrow)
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
                        // What is special about now goes before the hours behind (Julia,
                        // 9 December 2026: "skjønner nåværende situasjon").
                        if let special = ai.special {
                            Label(special, systemImage: "sparkles")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else if !ai.trend.isEmpty {
                            Text(ai.trend)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if let now {
                        Text(now.span?.headline ?? now.headline)
                            .font(.headline)
                    }
                    if let meal = board.mealNow, meal.isUnusual, Date().timeIntervalSince(meal.date) < InsightBoard.MealNow.shownFor {
                        InsightBoardMealNowView(meal: meal)
                    }
                    if let steps = ai?.ahead, !steps.isEmpty {
                        InsightBoardAheadView(steps: steps)
                    }
                    adviceBox(now)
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
                Text(Self.text("Now"))
            }
        }
    }

    /// The one thing to do: the AI's assessment, the high watch's open suggestion, or that the
    /// watch waits for the AI. Never two of them side by side.
    private func adviceBox(_ now: InsightBoard.Now?) -> some View {
        func units(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
        let watchLine = board.highWatch.flatMap { watch -> String? in
            guard watch.mode != "off", let latest = watch.latest, let at = watch.latestAt, Date().timeIntervalSince(at) < 15 * 60 else { return nil }
            return String(format: Self.text("High watch: %@"), latest)
        }
        switch board.nowAdvice(at: Date()) {
        case let .correct(given, aiUnits):
            var detail = [ai?.actionDetail ?? ""]
            if let aiUnits, aiUnits > given {
                detail.append(String(format: Self.text("The AI said %@ U. The high watch keeps to its own limits."), units(aiUnits)))
            }
            return actionBox(title: String(format: Self.text("Suggested: correct with %@ U"), units(given)), detail: detail.filter { !$0.isEmpty }.joined(separator: " "), tone: .watch)
        case let .correctByWatch(given, followsAI):
            let detail = followsAI
                ? Self.text("The AI did not answer, so the high watch goes by its own limits.")
                : Self.text("From the high watch's own limits. «Use the AI's assessment» is off.")
            return actionBox(title: String(format: Self.text("Suggested: correct with %@ U"), units(given)), detail: detail, tone: .watch)
        case .askingAI:
            return actionBox(title: Self.text("Waiting for a new assessment"), detail: [Self.text("The high watch would correct and asks the AI first."), watchLine].compactMap { $0 }.joined(separator: " "), tone: .watch)
        case let .noFreshAssessment(last):
            return actionBox(title: String(format: Self.text("No fresh assessment (the last is from %@)"), Self.clock(last)), detail: [Self.text("The high watch asks the AI before it suggests a correction."), watchLine].compactMap { $0 }.joined(separator: " "), tone: .neutral)
        case .assessment:
            // The AI would correct and the watch has not suggested it: say what holds it back.
            let held = (ai?.correctionUnits ?? 0) >= 0.1 ? watchLine : nil
            return actionBox(title: ai?.action ?? "", detail: [ai?.actionDetail, held].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "), tone: ai.map(Self.tone) ?? .neutral)
        case .own:
            return actionBox(title: now?.action ?? "", detail: nil, tone: now?.actionTone ?? .neutral)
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
        if let review {
            return review.proposals.map { Ready(change: $0.asChange, proposal: $0, title: $0.labelWithoutSet, set: InsightBoardSetTag(proposal: $0, board: board)) }
        }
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
        if let review {
            reviewSection(review)
        } else {
            plainReadySection
        }
    }

    // MARK: Patterns and suggestions

    /// The review: each pattern with the days behind it drawn, the change it leads to, and what
    /// was considered and dropped (Julia, 9 December 2026: "skjønner forslag og hvor de har komt
    /// fra, visuelt fremfor tekst").
    @ViewBuilder
    private func reviewSection(_ review: InsightBoard.Review) -> some View {
        let held = ready.filter { $0.change.decision?.isActive(at: Date()) == true }
        let shown = review.findings.filter { $0.proposal?.decision?.isActive(at: Date()) != true }
        Section {
            if !review.summary.isEmpty {
                Text(review.summary)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(shown) { finding in
                findingCard(finding)
            }
            if let settings = review.settings, !settings.isEmpty {
                settingVerdicts(settings)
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
            if !review.rejected.isEmpty {
                DisclosureGroup(isExpanded: $showsRejected) {
                    ForEach(review.rejected) { rejected in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(rejected.rule)
                                .font(.footnote.weight(.semibold))
                                .strikethrough()
                            Text(rejected.why)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let picture = rejected.picture {
                                InsightBoardPictureView(picture: picture)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } label: {
                    Text(String(format: Self.text("Considered and dropped: %d"), review.rejected.count))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            reviewedRow(review)
        } header: {
            Text(Self.text("Patterns and Suggestions"))
        } footer: {
            Text(Self.text("Change one thing at a time and give it three days."))
        }
    }

    private func findingCard(_ finding: InsightBoard.Finding) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(finding.title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                InsightBoardPill(text: Self.confidenceText(finding.confidence), color: finding.confidence == .sure ? .green : finding.confidence == .likely ? .blue : .gray)
            }
            if let picture = finding.picture {
                InsightBoardPictureView(picture: picture)
            }
            Text(finding.pattern)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            if !finding.cause.isEmpty {
                Label(finding.cause, systemImage: "arrow.turn.down.right")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let todo = finding.todo, !todo.isEmpty {
                Label {
                    Text(todo)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
                .font(.footnote.weight(.semibold))
            }
            if let proposal = finding.proposal {
                readyRow(Ready(change: proposal.asChange, proposal: proposal, title: proposal.labelWithoutSet, set: InsightBoardSetTag(proposal: proposal, board: board)), finding: finding)
                    .padding(10)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.vertical, 4)
    }

    /// Every main setting with the doctor's word on it: what to change and what to watch first,
    /// what fits folded under them.
    @ViewBuilder
    private func settingVerdicts(_ settings: [InsightBoard.SettingVerdict]) -> some View {
        let order: [InsightBoard.SettingVerdict.Verdict] = [.change, .watch]
        let open = settings.filter { $0.verdict != .ok }.sorted { (order.firstIndex(of: $0.verdict) ?? 2) < (order.firstIndex(of: $1.verdict) ?? 2) }
        let fine = settings.filter { $0.verdict == .ok }
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.text("The Settings One by One"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(open) { setting in
                settingVerdictRow(setting)
            }
            if !fine.isEmpty {
                DisclosureGroup(isExpanded: $showsFineSettings) {
                    ForEach(fine) { setting in
                        settingVerdictRow(setting)
                    }
                } label: {
                    Label(String(format: Self.text("Fits as it is: %d"), fine.count), systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func settingVerdictRow(_ setting: InsightBoard.SettingVerdict) -> some View {
        let (symbol, color, word): (String, Color, String) = {
            switch setting.verdict {
            case .change: return ("pencil.circle.fill", .orange, Self.text("Change"))
            case .watch: return ("eye.circle.fill", .blue, Self.text("Keep an eye on"))
            case .ok: return ("checkmark.circle.fill", .green, Self.text("Fits"))
            }
        }()
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(setting.name)
                        .font(.footnote.weight(.semibold))
                    Text(setting.value)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(word)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(color)
                }
                if !setting.note.isEmpty {
                    Text(setting.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func confidenceText(_ confidence: InsightBoard.Finding.Confidence) -> String {
        switch confidence {
        case .sure: return text("Sure")
        case .likely: return text("Likely")
        case .unsure: return text("Unsure")
        }
    }

    /// When the settings were last gone through, whether a new review is on its way, why the
    /// latest try gave none, and the button that asks for one.
    private func reviewedRow(_ review: InsightBoard.Review?) -> some View {
        let status = board.reviewStatus
        // Loop says when it started. A thorough answer takes up to a quarter of an hour when Loop
        // runs in the background; after two hours it is not coming.
        let since = board.reviewingSince ?? (status?.state == InsightBoard.ReviewStatus.working ? status?.date : nil)
        let reviewing = since.map { Date().timeIntervalSince($0) < 2 * 3600 } ?? false
        let asked = !reviewing && status?.state == InsightBoard.ReviewStatus.asked
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if reviewing || asked {
                    ProgressView()
                        .controlSize(.mini)
                    Text(reviewing ? Self.text("Going through the settings…") : Self.text("Sent to Loop…"))
                } else if let review {
                    Image(systemName: "stethoscope")
                    Text(Calendar.current.isDateInToday(review.createdAt)
                         ? String(format: Self.text("Reviewed today %@"), Self.clock(review.createdAt))
                         : String(format: Self.text("Reviewed %@"), review.createdAt.formatted(.dateTime.day().month(.abbreviated).hour().minute())))
                }
                Spacer(minLength: 4)
                if !reviewing, !asked, let reviewAgain {
                    Button(review == nil ? Self.text("Review the Settings") : Self.text("Review Again"), action: reviewAgain)
                        .buttonStyle(.borderless)
                }
            }
            if reviewing, let since {
                Text(String(format: Self.text("Started at %@. The answer usually comes within a quarter of an hour; you don't have to wait here."), Self.clock(since)))
                    .fixedSize(horizontal: false, vertical: true)
            } else if asked {
                Text(Self.text("Loop picks it up at its next run, within about 5 minutes."))
                    .fixedSize(horizontal: false, vertical: true)
            } else if let status, let problem = Self.reviewProblem(status, review: review) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// Why there is no newer review than the one shown, in a sentence; nil when there is nothing to say.
    static func reviewProblem(_ status: InsightBoard.ReviewStatus, review: InsightBoard.Review?) -> String? {
        guard status.date > (review?.createdAt ?? .distantPast) else { return nil }
        let time = clock(status.date)
        switch status.state {
        case InsightBoard.ReviewStatus.failed:
            if let detail = status.detail, !detail.isEmpty {
                return String(format: text("The review at %1$@ failed: %2$@ Loop tries again by itself."), time, detail.hasSuffix(".") ? detail : detail + ".")
            }
            return String(format: text("The review at %@ failed. Loop tries again by itself."), time)
        case InsightBoard.ReviewStatus.limit:
            return text("No more reviews by hand today. Loop still goes through the settings by itself, four times a day.")
        case InsightBoard.ReviewStatus.noAnswer:
            return String(format: text("Loop has not answered what was sent at %@. It may be without network, or need the newest version."), time)
        case InsightBoard.ReviewStatus.working:
            return String(format: text("The review that started at %@ never came back. Try again."), time)
        default:
            return nil
        }
    }

    @ViewBuilder
    private var plainReadySection: some View {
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
            if board.reviewingSince != nil || reviewAgain != nil {
                reviewedRow(nil)
            }
        } header: {
            Text(open.isEmpty ? Self.text("Ready to Change") : String(format: Self.text("Ready to Change · %d"), open.count))
        } footer: {
            Text(Self.text("Change one thing at a time and give it three days."))
        }
    }

    private func canActivate(_ item: Ready) -> Bool {
        (item.proposal != nil && activateProposal != nil) || (item.proposal == nil && activate != nil)
    }

    private func turnOn(_ item: Ready) {
        if let proposal = item.proposal { activateProposal?(proposal) } else { activate?(item.change) }
    }

    private func readyRow(_ item: Ready, finding: InsightBoard.Finding? = nil) -> some View {
        let state = item.proposal.map(proposalProgress) ?? progress(item.change)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    if let set = item.set {
                        InsightBoardSetBadge(tag: set, today: board.sets?.today)
                    }
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                // Why it is proposed, in everyday words (Julia, 7 December 2026).
                Button {
                    detail = item.id
                } label: {
                    Image(systemName: "info.circle")
                        .font(.title3)
                        .frame(minWidth: 36, minHeight: 32)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Self.text("Why this suggestion?"))
            }
            // In a finding the pattern above is the reason.
            if finding == nil, !item.change.reason.isEmpty {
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
                    if canActivate(item) {
                        // Turning on goes through the explanation, which has the button. An alert
                        // on the section never came up in LoopFollow, so nothing happened
                        // (Julia, 7 December 2026: "Aktiver knappen … fungerer ikke, ingenting skjer").
                        Button {
                            detail = item.id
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
        // On the row itself, which is a real view in the list.
        .sheet(isPresented: Binding(get: { detail == item.id }, set: { if !$0 { detail = nil } })) {
            InsightBoardChangeDetail(
                title: item.title,
                set: item.set,
                today: board.sets?.today,
                explanation: InsightBoardExplanation(item.proposal, change: item.change, set: item.set),
                finding: finding,
                canTurnOn: canActivate(item) && state == .idle,
                turnOn: {
                    detail = nil
                    turnOn(item)
                },
                close: { detail = nil }
            )
        }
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
            if let watchMore {
                watchMore
            }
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
                Text(verbatim: "\((board.rangeLow ?? 3.9).formatted(.number.precision(.fractionLength(1))))–\((board.rangeHigh ?? 10).formatted(.number.precision(.fractionLength(1))))")
                    .foregroundStyle(.secondary)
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
        // With one set there is no set to name: a change is for every day.
        guard board.splitByDayKind else { return nil }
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
/// What probably comes, step by step: "19–21 may go low › 22–02 rises again".
struct InsightBoardAheadView: View {
    let steps: [InsightBoard.AIAssessment.Step]

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 16)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(step.when)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: Self.symbol(step.tone))
                            .font(.caption.weight(.bold))
                        Text(step.what)
                            .font(.caption.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Self.color(step.tone))
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.color(step.tone).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func symbol(_ tone: InsightBoard.AIAssessment.Step.Tone) -> String {
        switch tone {
        case .low: return "arrow.down.right"
        case .high: return "arrow.up.right"
        case .steady: return "arrow.right"
        }
    }

    static func color(_ tone: InsightBoard.AIAssessment.Step.Tone) -> Color {
        switch tone {
        case .low: return .red
        case .high: return .orange
        case .steady: return .green
        }
    }
}

/// The meal he is in against the usual at that time of day: two bars, with the usual as a tick.
struct InsightBoardMealNowView: View {
    let meal: InsightBoard.MealNow

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: Self.text("%@ against the usual"), meal.name.isEmpty ? Self.text("This meal") : meal.name))
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            row(Self.text("Carbs"), meal.carbs, meal.usualCarbs, unit: "g", digits: 0, color: .orange)
            row(Self.text("Insulin"), meal.units, meal.usualUnits, unit: Self.text("U"), digits: 2, color: .blue)
        }
    }

    private func row(_ title: String, _ value: Double, _ usual: Double, unit: String, digits: Int, color: Color) -> some View {
        let top = max(value, usual, 0.01)
        func shown(_ number: Double) -> String { "\(number.formatted(.number.precision(.fractionLength(0...digits)))) \(unit)" }
        return HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .frame(width: 50, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(color.opacity(0.8))
                        .frame(width: max(4, geometry.size.width * value / top))
                    Rectangle().fill(Color.primary)
                        .frame(width: 2, height: 14)
                        .offset(x: max(0, geometry.size.width * usual / top - 1))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 10)
            Text(String(format: Self.text("%1$@ · usual %2$@"), shown(value), shown(usual)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

/// The days behind a finding: glucose over the hours it is about, one line per night or day,
/// with the days the pattern shows on drawn strong; or the high watch's doses, suggested
/// against given.
struct InsightBoardPictureView: View {
    let picture: InsightBoard.Picture

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    private struct Dot: Identifiable {
        var id: Int
        var series: String
        var marked: Bool
        var hour: Double
        var mmol: Double
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if picture.kind == .doses {
                doses
            } else {
                lines
            }
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
    }

    private var caption: String {
        switch picture.kind {
        case .doses:
            return Self.text("Grey: suggested · blue: given · red: low afterwards")
        case .nights:
            return picture.marked > 0
                ? String(format: Self.text("Highlighted: %1$d of %2$d nights"), picture.marked, picture.lines.count)
                : String(format: Self.text("The last %d nights"), picture.lines.count)
        case .days:
            return picture.marked > 0
                ? String(format: Self.text("Highlighted: %1$d of %2$d days"), picture.marked, picture.lines.count)
                : String(format: Self.text("The last %d days"), picture.lines.count)
        }
    }

    private var lines: some View {
        let anyMarked = picture.marked > 0
        // The marked ones last, so they are drawn on top.
        let ordered = picture.lines.filter { !$0.marked } + picture.lines.filter(\.marked)
        var dots: [Dot] = []
        for line in ordered {
            for (index, value) in line.values.enumerated() {
                guard let value else { continue }
                dots.append(Dot(id: dots.count, series: line.label, marked: line.marked, hour: Double(picture.fromHour) + Double(index) / 2, mmol: value))
            }
        }
        let top = min(20, max(13, (dots.map(\.mmol).max() ?? 12) + 1))
        let span = picture.toHour - picture.fromHour
        let ticks = Array(stride(from: picture.fromHour, through: picture.toHour, by: span <= 4 ? 1 : span <= 8 ? 2 : 3))
        return Chart {
            RectangleMark(xStart: .value("from", Double(picture.fromHour)), xEnd: .value("to", Double(picture.toHour)), yStart: .value("low", 3.9), yEnd: .value("high", 10))
                .foregroundStyle(Color.green.opacity(0.1))
            ForEach(dots) { dot in
                LineMark(x: .value("hour", dot.hour), y: .value("mmol", min(dot.mmol, top)), series: .value("day", dot.series))
                    .foregroundStyle(dot.marked ? Color.orange : anyMarked ? Color.secondary.opacity(0.3) : Color.blue.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: dot.marked ? 2 : 1))
                    .interpolationMethod(.monotone)
            }
        }
        .chartXScale(domain: Double(picture.fromHour) ... Double(picture.toHour))
        .chartYScale(domain: 2 ... top)
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                AxisGridLine()
                AxisValueLabel {
                    Text(String(format: "%02d", (value.as(Int.self) ?? 0) % 24))
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [4, 10]) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .chartLegend(.hidden)
        .frame(height: 110)
    }

    private struct Bar: Identifiable {
        var id: Int
        var suggested: Double
        var given: Double?
        var lowAfter: Bool
    }

    private var doses: some View {
        let bars = picture.doses.enumerated().map { Bar(id: $0.offset, suggested: $0.element.suggested, given: $0.element.given, lowAfter: $0.element.lowAfter) }
        let top = max(0.5, (bars.map { max($0.suggested, $0.given ?? 0) }.max() ?? 0.5) * 1.15)
        return Chart {
            ForEach(bars.filter { $0.given != nil }) { bar in
                RuleMark(x: .value("dose", bar.id), yStart: .value("suggested", bar.suggested), yEnd: .value("given", bar.given ?? bar.suggested))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            ForEach(bars) { bar in
                PointMark(x: .value("dose", bar.id), y: .value("units", bar.suggested))
                    .symbolSize(30)
                    .foregroundStyle(Color.gray)
            }
            ForEach(bars.filter { $0.given != nil }) { bar in
                PointMark(x: .value("dose", bar.id), y: .value("units", bar.given ?? 0))
                    .symbolSize(55)
                    .foregroundStyle(bar.lowAfter ? Color.red : Color.blue)
            }
        }
        .chartXScale(domain: -0.5 ... Double(max(1, bars.count)) - 0.5)
        .chartYScale(domain: 0 ... top)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .frame(height: 100)
    }
}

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
    /// Checks a proposal against the settings as they are now, and gives it back (corrected to
    /// the value in use) or nil when it can't be carried out. Only Loop can; LoopFollow sends
    /// what the AI wrote, and Loop checks it when it is turned on.
    typealias Check = (InsightChatProposal) async -> InsightChatProposal?

    @Published private(set) var messages: [InsightChatMessage]
    @Published private(set) var isAsking = false
    @Published var error: String?

    private let storageKey: String
    private let defaults: UserDefaults
    private let ask: Ask
    private let check: Check?

    init(storageKey: String = "insightChatMessages", defaults: UserDefaults = .standard, check: Check? = nil, ask: @escaping Ask) {
        self.storageKey = storageKey
        self.defaults = defaults
        self.check = check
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
        let split = board.splitByDayKind
        Task {
            do {
                let answer = try await ask(system, turns)
                if var message = InsightChat.message(fromJSON: answer, now: Date(), splitByDayKind: split) {
                    if let check {
                        var checked: [InsightChatProposal] = []
                        for proposal in message.proposals {
                            if let fine = await check(proposal) { checked.append(fine) }
                        }
                        message.proposals = checked
                    }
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
        let set = InsightBoardSetTag(proposal: proposal, board: board)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    if let set {
                        InsightBoardSetBadge(tag: set, today: board.sets?.today)
                    }
                    Text(proposal.labelWithoutSet)
                        .font(.subheadline.weight(.semibold))
                }
                Spacer(minLength: 4)
                Button {
                    confirming = proposal
                } label: {
                    Image(systemName: "info.circle")
                        .font(.body)
                        .frame(minWidth: 32, minHeight: 28)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Self.text("Why this suggestion?"))
            }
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
        // The explanation, with «Turn On», on the card itself: an alert on the section never came up.
        .sheet(isPresented: Binding(get: { confirming?.id == proposal.id }, set: { if !$0 { confirming = nil } })) {
            InsightBoardChangeDetail(
                title: proposal.labelWithoutSet,
                set: set,
                today: board.sets?.today,
                explanation: InsightBoardExplanation(proposal, change: proposal.asChange, set: set),
                canTurnOn: activate != nil && (state == .idle || { if case .failed = state { return true } else { return false } }()),
                turnOn: {
                    confirming = nil
                    activate?(proposal)
                },
                close: { confirming = nil }
            )
        }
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

// MARK: - Why a change is proposed

/// Why a change is proposed and what it does, in everyday words behind the ⓘ (Julia, 7 December
/// 2026: "på en mer utfyllende måte (men praktisk, ikke veldig medisinsk eller tal-dominert)").
/// The AI writes its own words for its proposals; the board's own changes get them from here.
struct InsightBoardExplanation: Equatable {
    /// Why, as it shows in everyday life.
    var why: String
    /// What the change does in practice.
    var effect: String?
    /// What to look for in the next days.
    var watch: String?
    /// The short line with the numbers behind it.
    var seen: String?

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    init(_ proposal: InsightChatProposal?, change: InsightBoard.Change, set: InsightBoardSetTag?) {
        var setting: InsightChatProposal.Setting?
        var from: Double?
        var to: Double?
        var hours: (start: Int, end: Int)?
        if let proposal {
            setting = proposal.setting
            from = proposal.from
            to = proposal.to
            if proposal.setting.isSchedule { hours = (proposal.startHour, proposal.endHour) }
        } else {
            (setting, from, to, hours) = Self.parse(change.id)
        }
        let reason = change.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let setting, let from, let to else {
            why = proposal?.explanation ?? reason
            return
        }
        let more = Self.givesMore(setting, from: from, to: to)
        var when: [String] = []
        if let hours {
            when.append(hours.start == 0 && hours.end == 24
                        ? Self.text("all day")
                        : String(format: Self.text("between %1$d and %2$d"), hours.start, hours.end % 24 == 0 ? 24 : hours.end))
        }
        switch set {
        case .kindergarten: when.append(Self.text("on kindergarten days"))
        case .home: when.append(Self.text("on home days"))
        default: break
        }
        let place = when.joined(separator: " ")
        if let written = proposal?.explanation, !written.isEmpty {
            why = written
            watch = nil
        } else {
            why = Self.why(setting, more: more)
            watch = Self.watch(setting, more: more)
        }
        effect = Self.effect(setting, more: more, place: place)
        seen = reason.isEmpty ? nil : reason
    }

    /// The setting, values and hours in a board change's id: "carb_ratio|kindergarten|10-13|22.000>19.000",
    /// "correction-range|7,8-10>7,5-10", "safety-limit|70>75" or "high-watch|0,25>0,2".
    static func parse(_ id: String) -> (InsightChatProposal.Setting?, Double?, Double?, (start: Int, end: Int)?) {
        let parts = id.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let values = parts.last else { return (nil, nil, nil, nil) }
        let sides = values.split(separator: ">").map { side -> Double? in
            let first = side.split(separator: "-").first.map(String.init) ?? String(side)
            return Double(first.replacingOccurrences(of: ",", with: "."))
        }
        let from = sides.first ?? nil
        let to = sides.count > 1 ? sides[1] : nil
        switch parts[0] {
        case "correction-range": return (.correctionRange, from, to, nil)
        case "safety-limit": return (.suspendThreshold, from, to, nil)
        case "high-watch": return (.highWatchDose, from, to, nil)
        default:
            guard parts.count == 4, let setting = InsightChatProposal.Setting(rawValue: parts[0]) else { return (nil, nil, nil, nil) }
            let span = parts[2].split(separator: "-").compactMap { Int($0) }
            return (setting, from, to, span.count == 2 ? (span[0], span[1]) : nil)
        }
    }

    /// Whether the change means more insulin, or the watch stepping in sooner.
    static func givesMore(_ setting: InsightChatProposal.Setting, from: Double, to: Double) -> Bool {
        switch setting {
        case .carbRatio, .insulinSensitivity, .correctionRange, .suspendThreshold, .highWatchHigh, .highWatchRising:
            return to < from
        case .basalRate, .highWatchDose, .highWatchMaximumIOB, .highWatchMaximumPerEvening, .highWatchAllDay:
            return to > from
        }
    }

    static func effect(_ setting: InsightChatProposal.Setting, more: Bool, place: String) -> String {
        switch setting {
        case .carbRatio:
            return String(format: more ? text("Loop gives a little more insulin for food %@.") : text("Loop gives a little less insulin for food %@."), place)
        case .insulinSensitivity:
            return String(format: more ? text("Loop brings a high glucose down a little more firmly %@.") : text("Loop brings a high glucose down a little more gently %@."), place)
        case .basalRate:
            return String(format: more ? text("A little more background insulin %@, also when he does not eat.") : text("A little less background insulin %@."), place)
        case .correctionRange:
            return more ? text("Loop aims a little lower all day and corrects a little sooner.") : text("Loop aims a little higher all day and holds back a little more.")
        case .suspendThreshold:
            return more ? text("Loop lets insulin run a little longer while glucose comes down.") : text("Loop stops insulin a little sooner while glucose comes down.")
        case .highWatchDose:
            return more ? text("Each time the high watch corrects, it gives a little more.") : text("Each time the high watch corrects, it gives a little less.")
        case .highWatchHigh, .highWatchRising:
            return more ? text("The high watch steps in at a lower glucose.") : text("The high watch waits until glucose is higher.")
        case .highWatchMaximumIOB, .highWatchMaximumPerEvening:
            return more ? text("The high watch may give a little more before it stops.") : text("The high watch stops a little sooner.")
        case .highWatchAllDay:
            return more ? text("The high watch also suggests corrections outside the evening. It only gives by itself in the evening.") : text("The high watch only works in the evening.")
        }
    }

    static func why(_ setting: InsightChatProposal.Setting, more: Bool) -> String {
        switch setting {
        case .carbRatio:
            return more ? text("Meals at this time often end high, and he stays high for a good while after.") : text("Meals at this time end low more often than high.")
        case .insulinSensitivity:
            return more ? text("When he is high at this time, he comes down more slowly than the insulin should manage.") : text("Corrections at this time have taken him lower than meant.")
        case .basalRate:
            return more ? text("Glucose creeps up at this time, also without food.") : text("Glucose drifts down at this time without food.")
        case .correctionRange:
            return more ? text("He spends much of the day in the upper part of the range and is seldom low.") : text("He has been low more often than he should.")
        case .suspendThreshold:
            return more ? text("Loop often holds insulin back when he is not near low, and he goes high after.") : text("He has gone low after Loop kept giving insulin on the way down.")
        case .highWatchDose:
            return more ? text("Its corrections have been too small to bring him down, so you have had to give more yourselves.") : text("He has gone low after some of its corrections.")
        case .highWatchHigh, .highWatchRising:
            return more ? text("He often stays high a good while before the high watch reacts.") : text("Its suggestions often come when he would have come down by himself.")
        case .highWatchMaximumIOB, .highWatchMaximumPerEvening:
            return more ? text("It has reached its limit on evenings when he was still high.") : text("He has gone low on evenings when it gave a lot.")
        case .highWatchAllDay:
            return more ? text("He often stays high for a long time outside the evening.") : text("Its suggestions during the day are seldom needed.")
        }
    }

    static func watch(_ setting: InsightChatProposal.Setting, more: Bool) -> String {
        switch setting {
        case .carbRatio:
            return more ? text("Lower peaks after these meals, and no lows two to three hours later.") : text("Fewer lows after these meals, without higher peaks.")
        case .insulinSensitivity:
            return more ? text("Highs come down sooner, without him going low after.") : text("Fewer lows after corrections, while highs still come down.")
        case .basalRate:
            return more ? text("A flatter curve at this time.") : text("Fewer drops and lows at this time.")
        case .correctionRange:
            return more ? text("A slightly lower average, without more lows.") : text("Fewer lows.")
        case .suspendThreshold:
            return more ? text("Fewer highs after Loop has paused, without more lows.") : text("Fewer lows.")
        case .highWatchDose:
            return more ? text("Highs come down after its corrections without you giving more.") : text("No lows in the hours after its corrections.")
        case .highWatchHigh, .highWatchRising:
            return more ? text("Shorter stretches high.") : text("Fewer suggestions you do not need.")
        case .highWatchMaximumIOB, .highWatchMaximumPerEvening:
            return more ? text("Fewer evenings when you have to give more yourselves.") : text("Fewer lows late in the evening.")
        case .highWatchAllDay:
            return more ? text("Shorter highs during the day. Its suggestions come as a notification.") : text("Fewer notifications during the day.")
        }
    }
}

/// The sheet behind the ⓘ and «Turn On»: why, what it changes, what to look for, then the button.
struct InsightBoardChangeDetail: View {
    let title: String
    let set: InsightBoardSetTag?
    let today: String?
    let explanation: InsightBoardExplanation
    /// The finding it comes from, with the days behind it.
    var finding: InsightBoard.Finding? = nil
    let canTurnOn: Bool
    var turnOn: () -> Void
    var close: () -> Void

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        if let set {
                            InsightBoardSetBadge(tag: set, today: today)
                        }
                        Text(title)
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
                if let finding {
                    Section(Self.text("The Days Behind It")) {
                        if let picture = finding.picture {
                            InsightBoardPictureView(picture: picture)
                        }
                        Text(finding.pattern)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section(Self.text("Why")) {
                    Text(explanation.why)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let effect = explanation.effect {
                    Section(Self.text("What Changes")) {
                        Text(effect)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let watch = finding?.expect ?? explanation.watch {
                    Section(Self.text("Look For")) {
                        Text(watch)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let wrong = finding?.watchFor {
                    Section(Self.text("It Was Wrong If")) {
                        Text(wrong)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let seen = explanation.seen {
                    Section(Self.text("In Numbers")) {
                        Text(seen)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if canTurnOn {
                    VStack(spacing: 6) {
                        Button(action: turnOn) {
                            Text(Self.text("Turn On"))
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        Text(Self.text("Loop changes only this. You can undo it in Change History."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                    .background(.bar)
                }
            }
            .navigationTitle(Self.text("About the Suggestion"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Self.text("Close"), action: close)
                }
            }
        }
        .presentationDetents([.large])
    }
}
