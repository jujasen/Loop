//
//  SettingsHistoryView.swift
//  Loop
//
//  The history of therapy settings changes, from Settings: who changed what and when, with undo
//  and «go back to here». The same list is in LoopFollow.
//

import HealthKit
import LoopKit
import LoopKitUI
import SwiftUI

struct SettingsHistoryView: View {
    @ObservedObject private var history = SettingsHistoryManager.shared
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference

    var body: some View {
        List {
            if history.entries.isEmpty {
                Section {
                    Text("No changes yet. From now on every change to the therapy settings shows here, made in Loop or from LoopFollow.", comment: "Settings history: empty")
                        .foregroundColor(.secondary)
                }
            } else {
                ForEach(groupedByDay, id: \.day) { group in
                    Section {
                        ForEach(group.entries) { entry in
                            NavigationLink {
                                SettingsHistoryEntryView(entry: entry)
                            } label: {
                                SettingsHistoryRow(entry: entry, unit: displayGlucosePreference.unit)
                            }
                        }
                    } header: {
                        Text(verbatim: group.title)
                    }
                }
            }
            Section {
                EmptyView()
            } footer: {
                if let error = history.lastError {
                    Text(String(format: String(localized: "Sharing with Nightscout failed: %@", comment: "Care alerts: the state could not be shared (1: error)"), error))
                } else {
                    Text("Kept for 90 days, at most 60 changes. LoopFollow shows the same list.", comment: "Settings history: footer")
                }
            }
        }
        .insetGroupedListStyle()
        .navigationTitle(Text("Settings History", comment: "Settings history: title"))
    }

    private var groupedByDay: [(day: Date, title: String, entries: [SettingsHistoryEntry])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: history.entries) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { day in
            let title = calendar.isDateInToday(day) ? String(localized: "Today", comment: "Settings history: day header")
                : calendar.isDateInYesterday(day) ? String(localized: "Yesterday", comment: "Settings history: day header")
                : DateFormatter.localizedString(from: day, dateStyle: .medium, timeStyle: .none)
            return (day, title, groups[day]!.sorted { $0.date > $1.date })
        }
    }
}

struct SettingsHistoryRow: View {
    let entry: SettingsHistoryEntry
    let unit: HKUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(verbatim: SettingsHistoryText.clock(entry.date))
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: SettingsHistoryText.source(entry))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Text(verbatim: entry.changed.map(SettingsHistoryText.name).joined(separator: ", "))
                .font(.footnote)
            if let first = SettingsHistoryText.lines(entry, unit: unit).first {
                Text(verbatim: first)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

struct SettingsHistoryEntryView: View {
    let entry: SettingsHistoryEntry
    @ObservedObject private var history = SettingsHistoryManager.shared
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference
    @Environment(\.authenticate) private var authenticate
    @State private var asking: Action?
    @State private var working = false
    @State private var message: String?

    enum Action: Identifiable {
        case undo, restore
        var id: Self { self }
    }

    private var unit: HKUnit { displayGlucosePreference.unit }

    var body: some View {
        List {
            Section {
                LabeledContent(String(localized: "When", comment: "Settings history: when"), value: DateFormatter.localizedString(from: entry.date, dateStyle: .medium, timeStyle: .short))
                LabeledContent(String(localized: "From", comment: "Settings history: where the change came from"), value: SettingsHistoryText.source(entry))
                if let set = entry.daySet {
                    LabeledContent(String(localized: "Set", comment: "Settings history: which day set"), value: SettingsHistoryText.set(set))
                }
            }

            ForEach(entry.changed, id: \.self) { key in
                Section(SettingsHistoryText.name(key)) {
                    ForEach(SettingsHistoryText.lines(for: key, before: entry.before, after: entry.after, unit: unit), id: \.self) { line in
                        Text(verbatim: line)
                    }
                }
            }

            if entry.revertable {
                Section {
                    Button(String(localized: "Undo This Change", comment: "Settings history: undo one change")) { asking = .undo }
                    if entry.daySet == nil {
                        Button(String(localized: "Go Back to Here", comment: "Settings history: all settings as right after this change")) { asking = .restore }
                    }
                    if working { ProgressView() }
                    if let message {
                        Text(verbatim: message).font(.footnote).foregroundColor(.secondary)
                    }
                } footer: {
                    Text(entry.daySet == nil
                         ? String(localized: "Undo puts back only what this change changed. Go back to here makes every setting as it was right after this change, also undoing later changes. Both go through the same limits as any change, and show up here as a new change.", comment: "Settings history: footer under the revert buttons")
                         : String(localized: "Undo puts back what this change changed in the set. It goes through the same limits as any change and shows up here as a new change.", comment: "Settings history: footer under undo for a day set"))
                }
                .disabled(working)
            } else {
                Section {
                    EmptyView()
                } footer: {
                    Text("Loop changed to the other set by itself. Change the set or choose the day in the insight instead.", comment: "Settings history: a day switch can't be undone")
                }
            }
        }
        .insetGroupedListStyle()
        .navigationTitle(SettingsHistoryText.clock(entry.date))
        .alert(item: $asking) { action in
            let plan = action == .undo ? history.undoPlan(entry) : (history.restorePlan(entry) ?? (TherapySnapshot(), []))
            let what = plan.keys.isEmpty
                ? String(localized: "The settings are already like that.", comment: "Settings history: revert error, nothing differs")
                : plan.keys.map(SettingsHistoryText.name).joined(separator: ", ")
            return Alert(
                title: Text(action == .undo ? String(localized: "Undo This Change?", comment: "Settings history: confirm undo") : String(localized: "Go Back to Here?", comment: "Settings history: confirm restore")),
                message: Text(String(format: String(localized: "Changes: %@", comment: "Settings history: what a revert will change (1: setting names)"), what)),
                primaryButton: plan.keys.isEmpty ? .cancel() : .destructive(Text(String(localized: "Change", comment: "Settings history: confirm the revert"))) { authenticateAndRun(action) },
                secondaryButton: .cancel()
            )
        }
    }

    /// Undo changes therapy settings (closed loop too), so it asks for Face ID like the settings editors.
    private func authenticateAndRun(_ action: Action) {
        authenticate(String(localized: "Authenticate to change the settings back", comment: "Face ID prompt when undoing a settings change from the history")) { result in
            if case .success = result { run(action) }
        }
    }

    private func run(_ action: Action) {
        working = true
        message = nil
        Task {
            do {
                let skipped = action == .undo ? try await history.undo(entry) : try await history.restore(entry)
                message = skipped.isEmpty
                    ? String(localized: "Done.", comment: "Settings history: revert done")
                    : String(format: String(localized: "Done, except: %@ (had no value then).", comment: "Settings history: revert done but some keys could not be sent (1: names)"), skipped.map(SettingsHistoryText.name).joined(separator: ", "))
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }
}

/// What a change says, in the unit shown.
enum SettingsHistoryText {
    static func clock(_ date: Date) -> String {
        DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
    }

    static func source(_ entry: SettingsHistoryEntry) -> String {
        switch entry.source {
        case .loop: return String(localized: "In Loop", comment: "Settings history source")
        case .loopFollow: return String(localized: "From LoopFollow", comment: "Settings history source")
        case .insight: return String(localized: "Insight suggestion", comment: "Settings history source")
        case .daySwitch: return String(localized: "Changed set", comment: "Settings history source: Loop changed to the other day set")
        case .revert: return String(localized: "Undone from the history", comment: "Settings history source")
        }
    }

    static func set(_ kind: InsightDayKind) -> String {
        kind == .kindergarten ? String(localized: "Kindergarten", comment: "Settings history: day set") : String(localized: "Home", comment: "Settings history: day set")
    }

    static func name(_ key: TherapySnapshot.Key) -> String {
        switch key {
        case .carbRatio: return String(localized: "Carb Ratio", comment: "Settings history: setting")
        case .insulinSensitivity: return String(localized: "Insulin Sensitivity", comment: "Settings history: setting")
        case .basalRate: return String(localized: "Basal Rate", comment: "Settings history: setting")
        case .correctionRange: return String(localized: "Correction Range", comment: "Settings history: setting")
        case .preMealRange: return String(localized: "Pre-Meal Range", comment: "Settings history: setting")
        case .workoutRange: return String(localized: "Workout Range", comment: "Settings history: setting")
        case .suspendThreshold: return String(localized: "Glucose Safety Limit", comment: "Settings history: setting")
        case .maximumBasalRate: return String(localized: "Maximum Basal Rate", comment: "Settings history: setting")
        case .maximumBolus: return String(localized: "Maximum Bolus", comment: "Settings history: setting")
        case .insulinModel: return String(localized: "Insulin Model", comment: "Settings history: setting")
        case .dosingStrategy: return String(localized: "Dosing Strategy", comment: "Settings history: setting")
        case .closedLoop: return String(localized: "Closed Loop", comment: "Settings history: setting")
        }
    }

    static func lines(_ entry: SettingsHistoryEntry, unit: HKUnit) -> [String] {
        entry.changed.flatMap { lines(for: $0, before: entry.before, after: entry.after, unit: unit) }
    }

    private static func number(_ value: Double, digits: Int) -> String {
        let formatter = NumberFormatter()
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = digits
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func glucose(_ mgdl: Double, unit: HKUnit) -> String {
        unit == .millimolesPerLiter ? number(mgdl / 18.0182, digits: 1) : number(mgdl, digits: 0)
    }

    private static func time(_ seconds: TimeInterval) -> String {
        String(format: "%02d:%02d", Int(seconds) / 3600, (Int(seconds) % 3600) / 60)
    }

    /// "06:00: 18 → 16 g/U", "+ 09:00: 17 g/U", "− 12:00 (was 15 g/U)".
    private static func scheduleLines<T: Equatable>(_ before: [(TimeInterval, T)], _ after: [(TimeInterval, T)], format: (T) -> String, suffix: String) -> [String] {
        let starts = Set(before.map(\.0) + after.map(\.0)).sorted()
        var lines: [String] = []
        for start in starts {
            let old = before.first { $0.0 == start }?.1
            let new = after.first { $0.0 == start }?.1
            switch (old, new) {
            case let (old?, new?) where old != new:
                lines.append("\(time(start)): \(format(old)) → \(format(new)) \(suffix)")
            case let (nil, new?):
                lines.append("+ \(time(start)): \(format(new)) \(suffix)")
            case let (old?, nil):
                lines.append("− " + String(format: String(localized: "%1$@ (was %2$@)", comment: "Settings history: a time removed from a schedule (1: time)(2: old value)"), time(start), "\(format(old)) \(suffix)"))
            default:
                break
            }
        }
        return lines
    }

    static func lines(for key: TherapySnapshot.Key, before: TherapySnapshot, after: TherapySnapshot, unit: HKUnit) -> [String] {
        let glucoseUnit = unit == .millimolesPerLiter ? "mmol/L" : "mg/dL"
        let none = String(localized: "not set", comment: "Settings history: a value that was not set")
        func single(_ old: Double?, _ new: Double?, _ format: (Double) -> String, _ suffix: String) -> [String] {
            ["\(old.map(format) ?? none) → \(new.map(format) ?? none) \(suffix)".trimmingCharacters(in: .whitespaces)]
        }
        func range(_ value: TherapySnapshot.Range?) -> String {
            value.map { "\(glucose($0.min, unit: unit))–\(glucose($0.max, unit: unit))" } ?? none
        }
        switch key {
        case .carbRatio:
            return scheduleLines((before.carbRatio ?? []).map { ($0.start, $0.value) }, (after.carbRatio ?? []).map { ($0.start, $0.value) }, format: { number($0, digits: 1) }, suffix: "g/U")
        case .insulinSensitivity:
            return scheduleLines((before.insulinSensitivity ?? []).map { ($0.start, $0.value) }, (after.insulinSensitivity ?? []).map { ($0.start, $0.value) }, format: { glucose($0, unit: unit) }, suffix: glucoseUnit + "/U")
        case .basalRate:
            return scheduleLines((before.basalRate ?? []).map { ($0.start, $0.value) }, (after.basalRate ?? []).map { ($0.start, $0.value) }, format: { number($0, digits: 3) }, suffix: "U/h")
        case .correctionRange:
            return scheduleLines((before.correctionRange ?? []).map { ($0.start, [$0.min, $0.max]) }, (after.correctionRange ?? []).map { ($0.start, [$0.min, $0.max]) },
                                 format: { "\(glucose($0[0], unit: unit))–\(glucose($0[1], unit: unit))" }, suffix: glucoseUnit)
        case .preMealRange:
            return ["\(range(before.preMealRange)) → \(range(after.preMealRange)) \(glucoseUnit)"]
        case .workoutRange:
            return ["\(range(before.workoutRange)) → \(range(after.workoutRange)) \(glucoseUnit)"]
        case .suspendThreshold:
            return single(before.suspendThreshold, after.suspendThreshold, { glucose($0, unit: unit) }, glucoseUnit)
        case .maximumBasalRate:
            return single(before.maximumBasalRate, after.maximumBasalRate, { number($0, digits: 2) }, "U/h")
        case .maximumBolus:
            return single(before.maximumBolus, after.maximumBolus, { number($0, digits: 2) }, "U")
        case .insulinModel:
            return ["\(before.insulinModel ?? none) → \(after.insulinModel ?? none)"]
        case .dosingStrategy:
            func name(_ value: String?) -> String {
                switch value {
                case "automaticBolus": return String(localized: "Automatic Bolus", comment: "Settings history: dosing strategy")
                case "tempBasalOnly": return String(localized: "Temp Basal Only", comment: "Settings history: dosing strategy")
                default: return none
                }
            }
            return ["\(name(before.dosingStrategy)) → \(name(after.dosingStrategy))"]
        case .closedLoop:
            func name(_ value: Bool?) -> String {
                value.map { $0 ? String(localized: "On", comment: "Settings history: closed loop on") : String(localized: "Off", comment: "Settings history: closed loop off") } ?? none
            }
            return ["\(name(before.closedLoop)) → \(name(after.closedLoop))"]
        }
    }
}
