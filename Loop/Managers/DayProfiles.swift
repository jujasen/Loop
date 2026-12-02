//
//  DayProfiles.swift
//  Loop
//
//  Two sets of the settings that follow the clock — carb ratio, insulin sensitivity and basal
//  rate — one for kindergarten days and one for home days. Kindergarten days and home days are
//  far apart in the daytime, and one schedule can't fit both. From 17:00 he is at home every day,
//  so the sets are the same from 17:00 to 06:00 and only the daytime can differ.
//
//  The set in use is Loop's own settings; the other is kept here. Loop changes to the set for
//  the coming day at 17:00 (by the kindergarten weekdays in the insight's profile), and the family
//  can choose the other one for a day. The numbers in a set only change when someone changes
//  them: in Loop's settings, from LoopFollow, or by turning on an insight suggestion.
//

import Foundation
import HealthKit
import LoopCore
import LoopKit
import os.log

/// One set of the settings that follow the clock.
struct DayProfileSettings: Codable, Equatable {
    typealias Item = GlucoseInsightActivation.Item

    var carbRatio: [Item]
    /// In `insulinSensitivityUnit`, as Loop keeps it, so a set that goes back changes nothing.
    var insulinSensitivity: [Item]
    /// "mg/dL" or "mmol/L".
    var insulinSensitivityUnit: String
    var basalRate: [Item]

    /// The part of the day that can differ, in seconds from midnight.
    static let dayStart: TimeInterval = 6 * 3600
    static let dayEnd: TimeInterval = 17 * 3600

    static func inDay(_ time: TimeInterval) -> Bool {
        time >= dayStart && time < dayEnd
    }

    init(carbRatio: [Item], insulinSensitivity: [Item], insulinSensitivityUnit: String, basalRate: [Item]) {
        self.carbRatio = carbRatio
        self.insulinSensitivity = insulinSensitivity
        self.insulinSensitivityUnit = insulinSensitivityUnit
        self.basalRate = basalRate
    }

    init?(_ settings: LoopSettings?) {
        guard let settings,
              let carbRatio = settings.carbRatioSchedule,
              let sensitivity = settings.insulinSensitivitySchedule,
              let basal = settings.basalRateSchedule
        else { return nil }
        self.carbRatio = carbRatio.items.map(Item.init)
        self.insulinSensitivity = sensitivity.items.map(Item.init)
        self.insulinSensitivityUnit = sensitivity.unit == .milligramsPerDeciliter ? "mg/dL" : "mmol/L"
        self.basalRate = basal.items.map(Item.init)
    }

    var sensitivityUnit: HKUnit {
        insulinSensitivityUnit == "mg/dL" ? .milligramsPerDeciliter : .millimolesPerLiter
    }

    /// Insulin sensitivity in mmol/L per unit, as the insight works with it.
    var insulinSensitivityMmol: [Item] {
        insulinSensitivity.map { Item(start: $0.start, value: HKQuantity(unit: sensitivityUnit, doubleValue: $0.value).doubleValue(for: .millimolesPerLiter)) }
    }

    func items(for setting: GlucoseInsightSuggestion.Setting) -> [Item] {
        switch setting {
        case .carbRatio: return carbRatio
        case .insulinSensitivity: return insulinSensitivityMmol
        case .basalRate: return basalRate
        }
    }

    /// With `items` (in the insight's unit: g/U, mmol/L/U or U/h) for `setting`.
    func replacing(_ setting: GlucoseInsightSuggestion.Setting, with items: [Item]) -> DayProfileSettings {
        var copy = self
        switch setting {
        case .carbRatio:
            copy.carbRatio = items
        case .insulinSensitivity:
            copy.insulinSensitivity = items.map { Item(start: $0.start, value: HKQuantity(unit: .millimolesPerLiter, doubleValue: $0.value).doubleValue(for: sensitivityUnit)) }
        case .basalRate:
            copy.basalRate = items
        }
        return copy
    }

    /// This set's daytime with the evening and night from `shared`.
    func keepingDay(sharedFrom shared: DayProfileSettings) -> DayProfileSettings {
        var sensitivity = insulinSensitivity
        if insulinSensitivityUnit != shared.insulinSensitivityUnit {
            sensitivity = insulinSensitivity.map { Item(start: $0.start, value: HKQuantity(unit: sensitivityUnit, doubleValue: $0.value).doubleValue(for: shared.sensitivityUnit)) }
        }
        return DayProfileSettings(
            carbRatio: Self.merged(day: carbRatio, rest: shared.carbRatio),
            insulinSensitivity: Self.merged(day: sensitivity, rest: shared.insulinSensitivity),
            insulinSensitivityUnit: shared.insulinSensitivityUnit,
            basalRate: Self.merged(day: basalRate, rest: shared.basalRate)
        )
    }

    static func value(at time: TimeInterval, in items: [Item]) -> Double? {
        let sorted = items.sorted { $0.start < $1.start }
        return (sorted.last { $0.start <= time } ?? sorted.first)?.value
    }

    /// A schedule with `day`'s values from 06:00 to 17:00 and `rest`'s outside.
    static func merged(day: [Item], rest: [Item]) -> [Item] {
        guard !day.isEmpty, !rest.isEmpty else { return rest }
        let starts = Set([0, dayStart, dayEnd] + day.map(\.start).filter(inDay) + rest.map(\.start).filter { !inDay($0) }).sorted()
        var result: [Item] = []
        for start in starts {
            guard let value = value(at: start, in: inDay(start) ? day : rest) else { continue }
            if let last = result.last, abs(last.value - value) < 1e-9 { continue }
            result.append(Item(start: start, value: value))
        }
        return result
    }

    /// The first setting whose evening or night (17:00–06:00) is not `other`'s, or nil when they
    /// all match. Values a hair apart (a unit converted and back) count as the same.
    func sharedDiffers(from other: DayProfileSettings) -> GlucoseInsightSuggestion.Setting? {
        let pairs: [(GlucoseInsightSuggestion.Setting, [Item], [Item])] = [
            (.carbRatio, carbRatio, other.carbRatio),
            (.insulinSensitivity, insulinSensitivityMmol, other.insulinSensitivityMmol),
            (.basalRate, basalRate, other.basalRate),
        ]
        for (setting, mine, theirs) in pairs {
            let times = Set([0, Self.dayEnd] + (mine + theirs).map(\.start)).filter { !Self.inDay($0) }
            for time in times {
                guard let a = Self.value(at: time, in: mine), let b = Self.value(at: time, in: theirs) else { continue }
                if abs(a - b) > max(0.001, abs(b) * 0.005) { return setting }
            }
        }
        return nil
    }

    /// Whether the daytime differs from `other`'s.
    func dayDiffers(from other: DayProfileSettings) -> Bool {
        keepingDay(sharedFrom: other) != other
    }

    /// The change that turns `current` into this set, with only the schedules that differ; nil when none do.
    func change(from current: DayProfileSettings) throws -> RemoteTherapySettingsChange? {
        let carbRatio = carbRatio != current.carbRatio ? carbRatio.map(\.scheduleValue) : nil
        let sensitivity = insulinSensitivity != current.insulinSensitivity || insulinSensitivityUnit != current.insulinSensitivityUnit
            ? insulinSensitivity.map(\.scheduleValue) : nil
        let basal = basalRate != current.basalRate ? basalRate.map(\.scheduleValue) : nil
        guard carbRatio != nil || sensitivity != nil || basal != nil else { return nil }
        return try RemoteTherapySettingsChange(
            carbRatioItems: carbRatio,
            insulinSensitivityItems: sensitivity,
            insulinSensitivityUnit: sensitivity == nil ? nil : sensitivityUnit,
            basalRateItems: basal
        )
    }
}

/// What is kept between launches.
struct DayProfilesState: Codable, Equatable {
    var enabled = false
    var kindergarten: DayProfileSettings?
    var home: DayProfileSettings?
    /// The set that is Loop's settings now.
    var active: InsightDayKind?
    /// The family's choice for one day (`dayKey`), against the weekday.
    var chosenDay: String?
    var chosenKind: InsightDayKind?
    var lastSwitch: Date?
    var lastAttempt: Date?
    var lastError: String?

    subscript(kind: InsightDayKind) -> DayProfileSettings? {
        get { kind == .kindergarten ? kindergarten : home }
        set {
            if kind == .kindergarten { kindergarten = newValue } else { home = newValue }
        }
    }
}

extension InsightDayKind {
    var other: InsightDayKind { self == .kindergarten ? .home : .kindergarten }

    var setName: String {
        self == .kindergarten ? "🏫 Barnehage" : "🏠 Hjemme"
    }
}

enum DayProfilePlan {
    /// Loop changes to the coming day's set at this hour, when the sets are the same anyway.
    static let switchHour = 17

    /// The day the set is for: today until 17:00, tomorrow after.
    static func day(for now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.component(.hour, from: now) >= switchHour ? calendar.date(byAdding: .day, value: 1, to: today) ?? today : today
    }

    static func dayKey(for now: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: day(for: now, calendar: calendar))
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    static func isTomorrow(_ now: Date, calendar: Calendar = .current) -> Bool {
        calendar.component(.hour, from: now) >= switchHour
    }

    /// By the weekday alone.
    static func planned(for now: Date, weekdays: [Int], calendar: Calendar = .current) -> InsightDayKind {
        weekdays.contains(calendar.component(.weekday, from: day(for: now, calendar: calendar))) ? .kindergarten : .home
    }

    /// The family's choice for the day, otherwise the weekday's.
    static func wanted(for now: Date, state: DayProfilesState, weekdays: [Int], calendar: Calendar = .current) -> InsightDayKind {
        if state.chosenDay == dayKey(for: now, calendar: calendar), let chosen = state.chosenKind {
            return chosen
        }
        return planned(for: now, weekdays: weekdays, calendar: calendar)
    }
}

/// The two sets as LoopFollow is shown them: the daytime of each, in mmol/L for sensitivity.
struct DayProfilesShared: Codable, Equatable {
    struct Set: Codable, Equatable {
        var carbRatio: [GlucoseInsightActivation.Item]
        var insulinSensitivityMmol: [GlucoseInsightActivation.Item]
        var basalRate: [GlucoseInsightActivation.Item]
    }

    var enabled: Bool
    var active: InsightDayKind?
    /// The set for the coming day: by the weekday, or as chosen.
    var wanted: InsightDayKind
    var planned: InsightDayKind
    var chosen: InsightDayKind?
    /// After 17:00 the choice is about tomorrow.
    var forTomorrow: Bool
    var lastSwitch: Date?
    var lastError: String?
    var kindergarten: Set?
    var home: Set?
    var dayStartHour = 6
    var dayEndHour = 17
    /// Since 1 December 2026: LoopFollow may send a therapy-settings change for one set ("day-set").
    var remoteEdit = true
}

enum DayProfileRemoteError: LocalizedError, Equatable {
    case setsOff
    case noSet
    case sharedDiffers(GlucoseInsightSuggestion.Setting)

    var errorDescription: String? {
        switch self {
        case .setsOff:
            return String(localized: "Loop doesn't keep a set for kindergarten days and one for home days now, so nothing was changed.", comment: "Day sets: a change for one set from LoopFollow while the sets are off")
        case .noSet:
            return String(localized: "Loop has no settings for this set yet.", comment: "Day sets: a change from LoopFollow for a set Loop has not kept yet")
        case .sharedDiffers(let setting):
            let name: String
            switch setting {
            case .carbRatio: name = String(localized: "Carb ratio", comment: "Day sets: carb ratio, in an error")
            case .insulinSensitivity: name = String(localized: "Insulin sensitivity", comment: "Day sets: insulin sensitivity, in an error")
            case .basalRate: name = String(localized: "Basal rate", comment: "Day sets: basal rate, in an error")
            }
            return String(format: String(localized: "%@ from 17:00 to 06:00 is the same in both sets. Change it in the set in use. Nothing was changed.", comment: "Day sets: a change from LoopFollow for the set not in use that changes the shared evening or night (1: setting)"), name)
        }
    }
}

// MARK: - Keeping the sets

@MainActor
final class DayProfileManager: ObservableObject {
    static let shared = DayProfileManager()

    @Published private(set) var state: DayProfilesState
    /// Called when something LoopFollow shows has changed.
    var onChange: (() -> Void)?
    /// Called when the sets are turned on or off: the suggestions are worked out again.
    var onEnabledChange: (() -> Void)?

    private let log = OSLog(category: "DayProfileManager")
    private let defaults: UserDefaults
    private var settings: () -> LoopSettings? = { nil }
    private var applyChange: ((RemoteTherapySettingsChange) async throws -> Void)?
    private var weekdays: () -> [Int] = { [2, 3, 4, 5, 6] }
    private var observer: NSObjectProtocol?
    private var switching = false
    static let retryInterval: TimeInterval = .minutes(10)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        state = defaults.dayProfilesState
    }

    func start(settings: @escaping () -> LoopSettings?, apply: @escaping (RemoteTherapySettingsChange) async throws -> Void, weekdays: @escaping () -> [Int]) {
        self.settings = settings
        self.applyChange = apply
        self.weekdays = weekdays
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .LoopCompleted, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    var live: DayProfileSettings? { DayProfileSettings(settings()) }

    var isEnabled: Bool { state.enabled && state.active != nil }

    /// The set for `kind` as it is now: Loop's settings for the one in use.
    func settings(for kind: InsightDayKind) -> DayProfileSettings? {
        kind == state.active ? live : state[kind]
    }

    func wanted(now: Date = Date()) -> InsightDayKind {
        DayProfilePlan.wanted(for: now, state: state, weekdays: weekdays())
    }

    func planned(now: Date = Date()) -> InsightDayKind {
        DayProfilePlan.planned(for: now, weekdays: weekdays())
    }

    /// Starts both sets as copies of the settings now. The one in use is the one for today.
    func enable(now: Date = Date()) async {
        guard let live else { return }
        var state = self.state
        state.enabled = true
        state.kindergarten = live
        state.home = live
        state.active = DayProfilePlan.planned(for: now, weekdays: weekdays())
        state.chosenDay = nil
        state.chosenKind = nil
        state.lastError = nil
        save(state)
        log.default("Day profiles turned on, %{public}@ in use", state.active?.rawValue ?? "")
    }

    /// Loop keeps the settings in use now; the other set is forgotten.
    func disable() {
        var state = DayProfilesState()
        state.enabled = false
        save(state)
        log.default("Day profiles turned off")
    }

    /// The family's choice for the coming day; nil goes back to the weekday.
    func choose(_ kind: InsightDayKind?, now: Date = Date()) async {
        var state = self.state
        if let kind, kind != DayProfilePlan.planned(for: now, weekdays: weekdays()) {
            state.chosenDay = DayProfilePlan.dayKey(for: now)
            state.chosenKind = kind
        } else {
            state.chosenDay = nil
            state.chosenKind = nil
        }
        state.lastAttempt = nil
        save(state)
        await tick(now: now)
    }

    /// Keeps the set in use in step with Loop's settings, gives the other set the same evening and
    /// night, and changes set when the coming day wants the other one.
    func tick(now: Date = Date()) async {
        guard state.enabled, !switching, let live else { return }
        var state = self.state
        if let active = state.active {
            state[active] = live
            state[active.other] = (state[active.other] ?? live).keepingDay(sharedFrom: live)
        } else {
            state.kindergarten = state.kindergarten ?? live
            state.home = state.home ?? live
            state.active = DayProfilePlan.planned(for: now, weekdays: weekdays())
        }
        if state != self.state { save(state) }

        let wanted = DayProfilePlan.wanted(for: now, state: state, weekdays: weekdays())
        guard wanted != state.active, let target = state[wanted]?.keepingDay(sharedFrom: live),
              now.timeIntervalSince(state.lastAttempt ?? .distantPast) >= Self.retryInterval
        else { return }
        await switchTo(wanted, target: target, from: live, now: now)
    }

    private func switchTo(_ kind: InsightDayKind, target: DayProfileSettings, from live: DayProfileSettings, now: Date) async {
        guard let applyChange else { return }
        switching = true
        defer { switching = false }
        var state = self.state
        state.lastAttempt = now
        do {
            if let change = try target.change(from: live) {
                try await applyChange(change)
            }
            // The set that was in use is kept as it was; the new one is Loop's settings from now on.
            state[kind.other] = live
            state[kind] = target
            state.active = kind
            state.lastSwitch = now
            state.lastError = nil
            log.default("Changed to the %{public}@ settings", kind.rawValue)
        } catch {
            state.lastError = error.localizedDescription
            log.error("Could not change to the %{public}@ settings: %{public}@", kind.rawValue, String(describing: error))
        }
        save(state)
    }

    /// Saves a set that is not in use; the one in use is changed through Loop's settings instead.
    func store(_ set: DayProfileSettings, for kind: InsightDayKind) {
        guard kind != state.active else { return }
        SettingsHistoryManager.shared.setDidChange(kind, from: state[kind], to: set)
        var state = self.state
        state[kind] = set
        save(state)
    }

    /// The settings of the set a change from LoopFollow is for, or nil when that set is Loop's settings now.
    func remoteTarget(_ kind: InsightDayKind) throws -> DayProfileSettings? {
        guard isEnabled else { throw DayProfileRemoteError.setsOff }
        guard kind != state.active else { return nil }
        guard let set = state[kind] else { throw DayProfileRemoteError.noSet }
        return set
    }

    /// Keeps a change from LoopFollow for the set not in use, already held to Loop's limits, until Loop
    /// changes to that set. Only the daytime is the set's own: a change to the shared evening or night
    /// is refused, so the two sets can't drift apart there.
    func storeRemote(_ changed: DayProfileSettings, for kind: InsightDayKind) throws {
        guard isEnabled, let live else { throw DayProfileRemoteError.setsOff }
        guard kind != state.active else { return }
        if let setting = changed.sharedDiffers(from: live) { throw DayProfileRemoteError.sharedDiffers(setting) }
        store(changed.keepingDay(sharedFrom: live), for: kind)
        log.default("Changed the %{public}@ settings from LoopFollow", kind.rawValue)
    }

    /// The other set takes the evening and night from Loop's settings at once (after a change from here).
    func syncShared() {
        guard isEnabled, let live, let active = state.active else { return }
        var state = self.state
        state[active] = live
        state[active.other] = (state[active.other] ?? live).keepingDay(sharedFrom: live)
        if state != self.state { save(state) }
    }

    func shared(now: Date = Date()) -> DayProfilesShared {
        func set(_ kind: InsightDayKind) -> DayProfilesShared.Set? {
            settings(for: kind).map { DayProfilesShared.Set(carbRatio: $0.carbRatio, insulinSensitivityMmol: $0.insulinSensitivityMmol, basalRate: $0.basalRate) }
        }
        return DayProfilesShared(
            enabled: isEnabled,
            active: state.active,
            wanted: wanted(now: now),
            planned: planned(now: now),
            chosen: state.chosenDay == DayProfilePlan.dayKey(for: now) ? state.chosenKind : nil,
            forTomorrow: DayProfilePlan.isTomorrow(now),
            lastSwitch: state.lastSwitch,
            lastError: state.lastError,
            kindergarten: isEnabled ? set(.kindergarten) : nil,
            home: isEnabled ? set(.home) : nil
        )
    }

    private func save(_ state: DayProfilesState) {
        let enabledChanged = state.enabled != self.state.enabled
        self.state = state
        defaults.dayProfilesState = state
        onChange?()
        if enabledChanged { onEnabledChange?() }
    }
}

extension UserDefaults {
    private static let dayProfilesStateKey = "com.loopkit.Loop.dayProfiles"

    var dayProfilesState: DayProfilesState {
        get {
            guard let data = data(forKey: Self.dayProfilesStateKey) else { return DayProfilesState() }
            return (try? JSONDecoder().decode(DayProfilesState.self, from: data)) ?? DayProfilesState()
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: Self.dayProfilesStateKey) }
    }
}
