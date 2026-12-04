//
//  DayProfilesSection.swift
//  Loop
//
//  The insight's section for the two sets of settings: which one is in use, the one for the
//  coming day (by the weekday, or as chosen), and how the daytime differs between them.
//

import SwiftUI

struct DayProfilesSection: View {
    @ObservedObject var manager: DayProfileManager
    /// Off where the insight board shows both sets next to its suggestions.
    var showsComparison = true
    @State private var confirmingOff = false
    @State private var working = false

    var body: some View {
        Section {
            if manager.isEnabled {
                enabledRows
            } else {
                Text("Keep one set of carb ratio, insulin sensitivity and basal rate for kindergarten days and one for home days. Only 06–17 can differ: from 17:00 both sets are the same. Both start as a copy of the settings now.", comment: "Day profiles: what turning them on does")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    working = true
                    Task {
                        await manager.enable()
                        await manager.tick()
                        working = false
                    }
                } label: {
                    Text("Turn On Two Sets", comment: "Day profiles: button turning them on")
                }
                .disabled(working)
            }
        } header: {
            Text("Kindergarten and Home Settings", comment: "Day profiles: section header")
        } footer: {
            if manager.isEnabled {
                Text("Loop changes to the set for the next day at 17:00, by the kindergarten days under About Him. The numbers in a set only change when someone changes them: in Loop's settings, from LoopFollow, or with a suggestion below.", comment: "Day profiles: how the set is chosen and changed")
            }
        }
        .confirmationDialog(
            Text("Use One Set?", comment: "Day profiles: title of the confirmation before turning them off"),
            isPresented: $confirmingOff,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Use One Set", comment: "Day profiles: button turning them off"), role: .destructive) {
                manager.disable()
            }
        } message: {
            Text("Loop keeps the settings in use now. The other set is forgotten.", comment: "Day profiles: what turning them off does")
        }
    }

    @ViewBuilder
    private var enabledRows: some View {
        let now = Date()
        let wanted = manager.wanted(now: now)
        let planned = manager.planned(now: now)
        let tomorrow = DayProfilePlan.isTomorrow(now)

        HStack {
            Text("In use now", comment: "Day profiles: the set Loop uses now")
            Spacer()
            Text(verbatim: manager.state.active?.setName ?? "–").foregroundColor(.secondary)
        }

        VStack(alignment: .leading, spacing: 8) {
            Text(tomorrow
                 ? String(localized: "Tomorrow", comment: "Day profiles: the choice is for tomorrow (after 17:00)")
                 : String(localized: "Today", comment: "Day profiles: the choice is for today"))
                .font(.subheadline.weight(.semibold))
            Picker(selection: Binding(
                get: { wanted },
                set: { kind in Task { await manager.choose(kind) } }
            )) {
                Text(verbatim: InsightDayKind.kindergarten.setName).tag(InsightDayKind.kindergarten)
                Text(verbatim: InsightDayKind.home.setName).tag(InsightDayKind.home)
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            if wanted != planned {
                HStack {
                    Text(String(format: NSLocalizedString("Chosen; the weekday says %@.", comment: "Day profiles: the set was chosen against the weekday (1: set name)"), planned.setName))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(String(localized: "Follow Weekday", comment: "Day profiles: button going back to the set for the weekday")) {
                        Task { await manager.choose(nil) }
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 2)

        if let error = manager.state.lastError, manager.state.active != wanted {
            Text(String(format: NSLocalizedString("Could not change set: %@. Loop tries again in ten minutes.", comment: "Day profiles: changing set failed (1: error)"), error))
                .font(.footnote)
                .foregroundColor(.red)
                .fixedSize(horizontal: false, vertical: true)
        } else if manager.state.active != wanted {
            Text(String(format: NSLocalizedString("Changes to %@ after the next loop.", comment: "Day profiles: the set changes soon (1: set name)"), wanted.setName))
                .font(.footnote)
                .foregroundColor(.secondary)
        }

        if showsComparison, let kindergarten = manager.settings(for: .kindergarten), let home = manager.settings(for: .home) {
            DayProfilesComparison(kindergarten: kindergarten, home: home)
        }

        Button(role: .destructive) {
            confirmingOff = true
        } label: {
            Text("Use One Set", comment: "Day profiles: button turning them off")
        }
    }
}

/// The daytime of both sets, stretch by stretch where either changes.
struct DayProfilesComparison: View {
    let kindergarten: DayProfileSettings
    let home: DayProfileSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("06–17", comment: "Day profiles: the hours the sets can differ")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Text(verbatim: "🏫").frame(width: 56, alignment: .trailing)
                Text(verbatim: "🏠").frame(width: 56, alignment: .trailing)
            }
            block(String(localized: "Carb ratio", comment: "Glucose insight suggestion: carb ratio"), unit: "g/E", kindergarten.carbRatio, home.carbRatio, digits: 1)
            block(String(localized: "Insulin sensitivity", comment: "Glucose insight suggestion: insulin sensitivity"), unit: "mmol/L/E", kindergarten.insulinSensitivityMmol, home.insulinSensitivityMmol, digits: 1)
            block(String(localized: "Basal rate", comment: "Glucose insight suggestion: basal rate"), unit: "E/t", kindergarten.basalRate, home.basalRate, digits: 2)
        }
        .padding(.vertical, 4)
    }

    private func block(_ title: String, unit: String, _ first: [DayProfileSettings.Item], _ second: [DayProfileSettings.Item], digits: Int) -> some View {
        let rows = Self.rows(first, second)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(title) (\(unit))").font(.footnote.weight(.semibold))
            ForEach(rows, id: \.start) { row in
                HStack {
                    Text(verbatim: "\(Self.clock(row.start))–\(Self.clock(row.end))")
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(verbatim: Self.number(row.first, digits)).frame(width: 56, alignment: .trailing)
                    Text(verbatim: Self.number(row.second, digits)).frame(width: 56, alignment: .trailing)
                }
                .font(.footnote.monospacedDigit())
                .foregroundColor(abs(row.first - row.second) > 1e-6 ? .primary : .secondary)
            }
        }
    }

    struct Row {
        var start: TimeInterval
        var end: TimeInterval
        var first: Double
        var second: Double
    }

    /// Stretches of the daytime where neither set changes.
    static func rows(_ first: [DayProfileSettings.Item], _ second: [DayProfileSettings.Item]) -> [Row] {
        let starts = Set([DayProfileSettings.dayStart] + (first + second).map(\.start).filter(DayProfileSettings.inDay)).sorted()
        var rows: [Row] = []
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : DayProfileSettings.dayEnd
            guard let a = DayProfileSettings.value(at: start, in: first), let b = DayProfileSettings.value(at: start, in: second) else { continue }
            if let last = rows.last, abs(last.first - a) < 1e-9, abs(last.second - b) < 1e-9 {
                rows[rows.count - 1].end = end
            } else {
                rows.append(Row(start: start, end: end, first: a, second: b))
            }
        }
        return rows
    }

    static func clock(_ seconds: TimeInterval) -> String {
        String(format: "%02d", Int(seconds) / 3600) + (Int(seconds) % 3600 == 0 ? "" : String(format: ":%02d", Int(seconds) % 3600 / 60))
    }

    static func number(_ value: Double, _ digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)).locale(Locale(identifier: "nb_NO")))
    }
}

/// The rows about the sets at the top of the insight's settings: which set Loop uses (or one
/// set for every day), and the kindergarten days that decide it. Since 4 December 2026 this is
/// where the sets are chosen, next to the suggestions for them.
struct DaySetSetup: View {
    @ObservedObject var manager: DayProfileManager
    @ObservedObject var insight: GlucoseInsightManager
    @State private var confirmingOff = false
    @State private var working = false

    private enum Choice: Hashable {
        case kindergarten, home, one
    }

    private static let weekdayNames: [Int: String] = {
        let symbols = Calendar.current.shortWeekdaySymbols
        return Dictionary(uniqueKeysWithValues: (1...7).map { ($0, String(symbols[$0 - 1].prefix(2))) })
    }()

    /// "ma ti on to fr · 09:00, 11:00, 14:00"
    private var kindergartenSummary: String {
        let profile = insight.profile
        let days = [2, 3, 4, 5, 6, 7, 1].filter(profile.kindergartenWeekdays.contains).compactMap { Self.weekdayNames[$0] }
        let meals = profile.kindergartenMeals.map(\.minuteOfDay).sorted().map { String(format: "%02d:%02d", $0 / 60, $0 % 60) }
        let dayText = days.isEmpty ? "–" : days.joined(separator: " ")
        return meals.isEmpty ? dayText : dayText + " · " + meals.joined(separator: ", ")
    }

    var body: some View {
        let now = Date()
        let tomorrow = DayProfilePlan.isTomorrow(now)
        let wanted = manager.wanted(now: now)
        let planned = manager.planned(now: now)
        let selection: Choice = !manager.isEnabled ? .one : (wanted == .kindergarten ? .kindergarten : .home)

        VStack(alignment: .leading, spacing: 8) {
            Text(tomorrow
                 ? String(localized: "The set tomorrow", comment: "Insight settings: which set Loop uses tomorrow (after 17:00)")
                 : String(localized: "The set today", comment: "Insight settings: which set Loop uses today"))
                .font(.subheadline.weight(.semibold))

            Picker(selection: Binding(get: { selection }, set: { choose($0, planned: planned) })) {
                Text(verbatim: InsightDayKind.kindergarten.setName).tag(Choice.kindergarten)
                Text(verbatim: InsightDayKind.home.setName).tag(Choice.home)
                Text("One Set", comment: "Insight settings: the same settings every day, no kindergarten and home sets").tag(Choice.one)
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .disabled(working)

            if !manager.isEnabled {
                Text("The same settings every day. Choose Kindergarten or Home to keep one set for each: only 06–17 can differ, and both start as a copy of the settings now.", comment: "Insight settings: what one set means and what choosing a set does")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if wanted != planned {
                HStack {
                    Text(String(format: NSLocalizedString("Chosen; the weekday says %@.", comment: "Day profiles: the set was chosen against the weekday (1: set name)"), planned.setName))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(String(localized: "Follow Weekday", comment: "Day profiles: button going back to the set for the weekday")) {
                        Task { await manager.choose(nil) }
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                }
            }

            if manager.isEnabled {
                if let error = manager.state.lastError, manager.state.active != wanted {
                    Text(String(format: NSLocalizedString("Could not change set: %@. Loop tries again in ten minutes.", comment: "Day profiles: changing set failed (1: error)"), error))
                        .font(.footnote)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if manager.state.active != wanted {
                    Text(String(format: NSLocalizedString("Changes to %@ after the next loop.", comment: "Day profiles: the set changes soon (1: set name)"), wanted.setName))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .confirmationDialog(
            Text("Use One Set?", comment: "Day profiles: title of the confirmation before turning them off"),
            isPresented: $confirmingOff,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Use One Set", comment: "Day profiles: button turning them off"), role: .destructive) {
                manager.disable()
            }
        } message: {
            Text("Loop keeps the settings in use now. The other set is forgotten.", comment: "Day profiles: what turning them off does")
        }

        if manager.isEnabled {
            NavigationLink {
                InsightProfileView(manager: insight, part: .kindergarten)
            } label: {
                HStack {
                    Text("Kindergarten Days", comment: "Insight profile: title when only kindergarten days and meals are shown")
                    Spacer()
                    Text(verbatim: kindergartenSummary)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
    }

    private func choose(_ choice: Choice, planned: InsightDayKind) {
        switch choice {
        case .one:
            if manager.isEnabled { confirmingOff = true }
        case .kindergarten, .home:
            let kind: InsightDayKind = choice == .kindergarten ? .kindergarten : .home
            working = true
            Task {
                if !manager.isEnabled {
                    await manager.enable()
                    await manager.tick()
                }
                // The weekday's own set is "follow the weekday", not a choice against it.
                await manager.choose(kind == planned ? nil : kind)
                working = false
            }
        }
    }
}
