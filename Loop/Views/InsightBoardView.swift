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

struct InsightBoardSections<Setup: View, AfterNow: View>: View {
    let board: InsightBoard
    /// Turns a change on; nil where this app can't.
    var activate: ((InsightBoard.Change) -> Void)?
    var undo: ((InsightBoard.Change) -> Void)?
    /// Holds a change back, or marks it as not useful or wrong; nil puts it back (Julia,
    /// 6 December 2026: "må kunne holdes inne og markeres som ikke nyttig/feil vurdering").
    var decide: ((InsightBoard.Change, InsightBoard.Decision?) -> Void)?
    var progress: (InsightBoard.Change) -> InsightBoardChangeProgress = { _ in .idle }
    /// Each app's own rows at the top of the settings: which set Loop uses and the
    /// kindergarten days, so everything about the sets is in one place (Julia, 4 December 2026).
    let setup: Setup
    /// Right under Now, such as the AI's points.
    let afterNow: AfterNow

    init(
        board: InsightBoard,
        activate: ((InsightBoard.Change) -> Void)? = nil,
        undo: ((InsightBoard.Change) -> Void)? = nil,
        decide: ((InsightBoard.Change, InsightBoard.Decision?) -> Void)? = nil,
        progress: @escaping (InsightBoard.Change) -> InsightBoardChangeProgress = { _ in .idle },
        @ViewBuilder setup: () -> Setup,
        @ViewBuilder afterNow: () -> AfterNow
    ) {
        self.board = board
        self.activate = activate
        self.undo = undo
        self.decide = decide
        self.progress = progress
        self.setup = setup()
        self.afterNow = afterNow()
    }

    @State private var confirming: InsightBoard.Change?
    /// The change being marked as a wrong assessment, while the reason is typed.
    @State private var markingWrong: InsightBoard.Change?
    @State private var wrongReason = ""
    @State private var showsFitting = false
    /// The settings tab chosen; nil for the set of today.
    @State private var setTab: String?

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    var body: some View {
        Group {
            // Grouped: now, the settings with everything about the sets, then how it has gone.
            if let now = board.now, Date().timeIntervalSince(now.date) < 20 * 60 {
                nowSection(now)
            }
            afterNow
            settingsSection
            if let days = board.days {
                daysSection(days)
            }
            ForEach(board.meals) { day in
                mealSection(day)
            }
        }
        .alert(item: $confirming) { change in
            Alert(
                title: Text(change.label),
                message: Text(change.reason),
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

    private func nowSection(_ now: InsightBoard.Now) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(now.headline)
                        .font(.headline)
                    Spacer()
                    Text(InsightBoardFormat.mmol(now.mmol))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(InsightBoardColor.tone(now.tone))
                }
                if let outlook = now.outlook {
                    // Since 4 December 2026: no chart (Home has Loop's), and whole sentences.
                    VStack(alignment: .leading, spacing: 4) {
                        Text(outlook)
                            .font(.title3.weight(.semibold))
                        ForEach(now.explanation ?? [], id: \.self) { line in
                            Text(line)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !now.drivers.isEmpty || now.balance != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(Self.text("Why"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                            ForEach(now.drivers) { driver in
                                InsightBoardReasonRow(symbol: driver.symbol, symbolIsSystem: driver.symbolIsSystem, text: driver.text, tone: driver.tone)
                            }
                            if let balance = now.balance {
                                InsightBoardReasonRow(symbol: "scalemass.fill", symbolIsSystem: true, text: balance.text, tone: balance.tone)
                            }
                        }
                    }
                } else {
                    // A board from an older Loop.
                    InsightBoardNowChart(now: now)
                        .frame(height: 130)
                    Text(now.expectation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !now.drivers.isEmpty {
                        InsightBoardFlow(spacing: 6) {
                            ForEach(now.drivers) { driver in
                                InsightBoardChip(driver: driver)
                            }
                        }
                    }
                    if let balance = now.balance {
                        InsightBoardBalanceView(balance: balance)
                    }
                }
                if let span = now.span {
                    // The hours behind now, as a whole (since 6 December 2026).
                    VStack(alignment: .leading, spacing: 4) {
                        Label {
                            Text(span.headline)
                                .font(.subheadline.weight(.semibold))
                        } icon: {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(InsightBoardColor.tone(span.tone))
                        }
                        ForEach(span.lines, id: \.self) { line in
                            Text(line)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(InsightBoardColor.tone(span.tone).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.point.right.fill")
                        .foregroundStyle(InsightBoardColor.tone(now.actionTone == .neutral ? .good : now.actionTone))
                    Text(now.action)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(InsightBoardColor.tone(now.actionTone == .neutral ? .good : now.actionTone).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(.vertical, 4)
        } header: {
            Text(Self.text("Now") + " · " + now.date.formatted(date: .omitted, time: .shortened))
        }
    }

    // MARK: Settings

    /// "🏫", "🏠" or "both": which settings the tabs show.
    private func tab(of check: InsightBoard.Check) -> String {
        check.set ?? "both"
    }

    private static func needsAttention(_ check: InsightBoard.Check) -> Bool {
        // Held back or rejected: out of the way until it is due again.
        if check.change?.decision?.isActive(at: Date()) == true { return false }
        return ![.fits, .off, .unknown].contains(check.status)
    }

    @ViewBuilder
    private var settingsSection: some View {
        if board.splitByDayKind {
            // Kindergarten, home and both, as tabs, with the two sets side by side over the
            // suggestions (Julia, 4 December 2026: "Veldig rotete å ha alt i en liste nedover").
            let selected = setTab ?? board.sets?.today ?? "🏫"
            let tabs: [(id: String, title: String)] = [
                ("🏫", Self.text("Kindergarten")),
                ("🏠", Self.text("Home")),
                ("both", Self.text("Both Sets")),
            ]
            let shown = board.settings.filter { tab(of: $0) == selected }
            Section {
                setup
                // A heading, so these tabs aren't taken for the choice of set above them.
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.text("Suggestions for"))
                        .font(.subheadline.weight(.semibold))
                    InsightBoardTabs(
                        tabs: tabs.map { tab in (tab.id, tab.title, board.settings.filter { self.tab(of: $0) == tab.id && Self.needsAttention($0) }.count) },
                        selected: selected,
                        select: { setTab = $0 }
                    )
                }
                .padding(.vertical, 2)
                if let table = board.sets {
                    InsightBoardSetTableView(table: table, tab: selected)
                }
                checkRows(shown, showsSet: false)
            } header: {
                Text(Self.text("The Settings Now"))
            } footer: {
                Text(selected == "both"
                     ? Self.text("Both: what is the same every day, from 17:00 to 06:00, and the settings that are not in a set. Change one thing at a time and give it three days. Nothing changes until someone taps «Turn On».")
                     : Self.text("From 06:00 to 17:00 each set has its own numbers. An arrow shows what a suggestion would change. Change one thing at a time and give it three days. Nothing changes until someone taps «Turn On»."))
            }
        } else {
            Section {
                setup
                checkRows(board.settings, showsSet: true)
            } header: {
                Text(Self.text("The Settings Now"))
            } footer: {
                Text(Self.text("Change one thing at a time and give it three days. Nothing changes until someone taps «Turn on», and each change can be undone in the settings history."))
            }
        }
    }

    @ViewBuilder
    private func checkRows(_ checks: [InsightBoard.Check], showsSet: Bool) -> some View {
        let attention = checks.filter(Self.needsAttention)
        let quiet = checks.filter { !Self.needsAttention($0) }
        if attention.isEmpty {
            Label(Self.text("Every setting fits what the last weeks show."), systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
                .font(.subheadline)
        }
        ForEach(attention) { check in
            checkRow(check, showsSet: showsSet)
        }
        if !quiet.isEmpty {
            DisclosureGroup(isExpanded: $showsFitting) {
                ForEach(quiet) { check in
                    checkRow(check, showsSet: showsSet)
                }
            } label: {
                Text(String(format: Self.text("%d more settings: fit or too little data"), quiet.count))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func checkRow(_ check: InsightBoard.Check, showsSet: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if showsSet, let set = check.set {
                    Text(set)
                }
                Text(check.title)
                    .font(.subheadline.weight(.semibold))
                Text(check.value)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                InsightBoardPill(text: check.statusText, color: InsightBoardColor.status(check.status))
            }
            if let detail = check.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let change = check.change {
                changeRow(change)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func changeRow(_ change: InsightBoard.Change) -> some View {
        let state = progress(change)
        if let decision = change.decision, decision.isActive(at: Date()), change.state == .open {
            decisionRow(change, decision)
        } else {
        HStack(spacing: 8) {
            switch change.state {
            case .open:
                if case .working = state {
                    ProgressView()
                    Text(Self.text("Turning on…")).font(.caption)
                } else if case .sent = state {
                    Label(Self.text("Sent to Loop"), systemImage: "paperplane.fill").font(.caption).foregroundStyle(.secondary)
                } else if activate != nil {
                    Button {
                        confirming = change
                    } label: {
                        Text(change.label + " · " + Self.text("Turn On"))
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.accentColor)
                    .accessibilityHint(change.reason)
                } else {
                    Text(change.label).font(.caption.weight(.semibold))
                }
                if decide != nil, !isWorking(state) {
                    decisionMenu(change)
                }
            case .done:
                Label(Self.text("Turned on") + " " + change.label, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                if change.canUndo, let undo {
                    Button(Self.text("Undo")) { undo(change) }
                        .font(.caption)
                        .buttonStyle(.borderless)
                }
            case .changed:
                EmptyView()
            }
            Spacer(minLength: 0)
        }
        if case let .failed(message) = state {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
        }
        }
    }

    private func isWorking(_ state: InsightBoardChangeProgress) -> Bool {
        if case .working = state { return true }
        if case .sent = state { return true }
        return false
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
                .font(.body)
                .frame(minWidth: 36, minHeight: 32)
        }
        .accessibilityLabel(Self.text("Hold back or reject"))
    }

    /// A change held back or rejected: what was said, and a way to have it back.
    private func decisionRow(_ change: InsightBoard.Change, _ decision: InsightBoard.Decision) -> some View {
        VStack(alignment: .leading, spacing: 2) {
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
            if let comment = decision.comment {
                Text(verbatim: "«\(comment)»")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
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

    // MARK: Days

    private func daysSection(_ days: InsightBoard.Days) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                InsightBoardDaysGrid(days: days)
                HStack(spacing: 10) {
                    legend(.bad, Self.text("higher than Loop expected"))
                    legend(.low, Self.text("lower"))
                    legend(.good, Self.text("as expected"))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                Text(days.headline)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        } header: {
            Text(Self.text("Last 14 Days · Does Loop Miss?"))
        }
    }

    private func legend(_ tone: InsightBoard.Tone, _ text: String) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 2).fill(InsightBoardColor.tone(tone)).frame(width: 9, height: 9)
            Text(text)
        }
    }

    // MARK: Meals

    @ViewBuilder
    private func mealSection(_ day: InsightBoard.MealDay) -> some View {
        Section {
            if day.meals.isEmpty {
                Text(Self.text("No meals yet"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if day.folded {
                DisclosureGroup {
                    ForEach(day.meals) { mealRow($0) }
                } label: {
                    mealSummary(day.meals)
                }
            } else {
                ForEach(day.meals) { mealRow($0) }
            }
        } header: {
            Text(day.title)
        }
    }

    /// "5 meals: 2 too much, 3 too little", in words.
    private func mealSummary(_ meals: [InsightBoard.Meal]) -> some View {
        var counts: [(text: String, count: Int, color: Color)] = []
        for meal in meals {
            if let index = counts.firstIndex(where: { $0.text == meal.outcomeText }) {
                counts[index].count += 1
            } else {
                counts.append((meal.outcomeText, 1, InsightBoardColor.outcome(meal.outcome)))
            }
        }
        return HStack(spacing: 6) {
            Text(String(format: Self.text("%d meals"), meals.count) + ":")
                .font(.subheadline)
            ForEach(Array(counts.enumerated()), id: \.offset) { _, item in
                Text("\(item.count) \(item.text.lowercased())")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(item.color)
            }
        }
    }

    private func mealRow(_ meal: InsightBoard.Meal) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(meal.date.formatted(date: .omitted, time: .shortened))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(meal.name)
                    .font(.subheadline)
                    .lineLimit(2)
                Text(meal.amounts)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !meal.course.isEmpty {
                    Text(meal.course)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let why = meal.why, !why.isEmpty {
                    Text(why)
                        .font(.caption)
                        .foregroundStyle(InsightBoardColor.outcome(meal.outcome))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                InsightBoardPill(text: meal.outcomeText, color: InsightBoardColor.outcome(meal.outcome))
                InsightBoardSparkline(values: meal.curve)
                    .frame(width: 56, height: 20)
            }
        }
        .padding(.vertical, 2)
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
                title: Text(proposal.label),
                message: Text(proposal.why),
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
            Text(proposal.label)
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
