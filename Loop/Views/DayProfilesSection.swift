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
