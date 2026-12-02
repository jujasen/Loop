//
//  SettingsHistory.swift
//  Loop
//
//  Every change to the therapy settings, wherever it came from — Loop's own settings, LoopFollow,
//  an insight suggestion, the day sets changing at 17:00 — kept here and shared in Nightscout so
//  LoopFollow shows the same list (Julia, 2 December 2026). Each change can be undone, and Loop can
//  go back to how everything was right after any change in use.
//
//  A change keeps only what it changed (whole schedules), before and after. How everything was at
//  an earlier point is worked out from the settings now by putting back, newest first, what each
//  later change replaced.
//

import Foundation
import HealthKit
import LoopCore
import LoopKit
import os.log

/// The therapy settings as numbers: glucose in mg/dL, insulin sensitivity in mg/dL per unit, times in
/// seconds after midnight. Any key may be missing.
struct TherapySnapshot: Codable, Equatable {
    struct Item: Codable, Equatable {
        var start: TimeInterval
        var value: Double
    }

    struct RangeItem: Codable, Equatable {
        var start: TimeInterval
        var min: Double
        var max: Double
    }

    struct Range: Codable, Equatable {
        var min: Double
        var max: Double
    }

    enum Key: String, Codable, CaseIterable {
        case carbRatio, insulinSensitivity, basalRate, correctionRange, preMealRange, workoutRange
        case suspendThreshold, maximumBasalRate, maximumBolus, insulinModel, dosingStrategy, closedLoop

        /// What a day set keeps.
        var isSetSchedule: Bool { self == .carbRatio || self == .insulinSensitivity || self == .basalRate }
    }

    var carbRatio: [Item]?
    var insulinSensitivity: [Item]?
    var basalRate: [Item]?
    var correctionRange: [RangeItem]?
    var preMealRange: Range?
    var workoutRange: Range?
    var suspendThreshold: Double?
    var maximumBasalRate: Double?
    var maximumBolus: Double?
    var insulinModel: String?
    var dosingStrategy: String?
    var closedLoop: Bool?

    init() {}

    init(_ settings: LoopSettings) {
        let mgdl = HKUnit.milligramsPerDeciliter
        carbRatio = settings.carbRatioSchedule?.items.map { Item(start: $0.startTime, value: Self.round($0.value)) }
        if let schedule = settings.insulinSensitivitySchedule {
            insulinSensitivity = schedule.items.map { Item(start: $0.startTime, value: Self.round(HKQuantity(unit: schedule.unit, doubleValue: $0.value).doubleValue(for: mgdl))) }
        }
        basalRate = settings.basalRateSchedule?.items.map { Item(start: $0.startTime, value: Self.round($0.value)) }
        if let schedule = settings.glucoseTargetRangeSchedule {
            correctionRange = schedule.items.map {
                RangeItem(start: $0.startTime,
                          min: Self.round(HKQuantity(unit: schedule.unit, doubleValue: $0.value.minValue).doubleValue(for: mgdl)),
                          max: Self.round(HKQuantity(unit: schedule.unit, doubleValue: $0.value.maxValue).doubleValue(for: mgdl)))
            }
        }
        preMealRange = settings.preMealTargetRange.map { Range(min: Self.round($0.lowerBound.doubleValue(for: mgdl)), max: Self.round($0.upperBound.doubleValue(for: mgdl))) }
        workoutRange = settings.legacyWorkoutTargetRange.map { Range(min: Self.round($0.lowerBound.doubleValue(for: mgdl)), max: Self.round($0.upperBound.doubleValue(for: mgdl))) }
        suspendThreshold = settings.suspendThreshold.map { Self.round($0.quantity.doubleValue(for: mgdl)) }
        maximumBasalRate = settings.maximumBasalRatePerHour.map(Self.round)
        maximumBolus = settings.maximumBolus.map(Self.round)
        insulinModel = settings.defaultRapidActingModel?.rawValue
        dosingStrategy = settings.automaticDosingStrategy == .automaticBolus ? "automaticBolus" : "tempBasalOnly"
        closedLoop = settings.dosingEnabled
    }

    /// A day set: carb ratio, insulin sensitivity and basal rate only.
    init(_ set: DayProfileSettings) {
        carbRatio = set.carbRatio.map { Item(start: $0.start, value: Self.round($0.value)) }
        insulinSensitivity = set.insulinSensitivity.map { Item(start: $0.start, value: Self.round(HKQuantity(unit: set.sensitivityUnit, doubleValue: $0.value).doubleValue(for: .milligramsPerDeciliter))) }
        basalRate = set.basalRate.map { Item(start: $0.start, value: Self.round($0.value)) }
    }

    /// Without the noise of unit conversions.
    static func round(_ value: Double) -> Double {
        (value * 10_000).rounded() / 10_000
    }

    var hasSchedules: Bool { carbRatio?.isEmpty == false || basalRate?.isEmpty == false || insulinSensitivity?.isEmpty == false }

    func changedKeys(from other: TherapySnapshot) -> [Key] {
        Key.allCases.filter { !same($0, as: other) }
    }

    func same(_ key: Key, as other: TherapySnapshot) -> Bool {
        switch key {
        case .carbRatio: return carbRatio == other.carbRatio
        case .insulinSensitivity: return insulinSensitivity == other.insulinSensitivity
        case .basalRate: return basalRate == other.basalRate
        case .correctionRange: return correctionRange == other.correctionRange
        case .preMealRange: return preMealRange == other.preMealRange
        case .workoutRange: return workoutRange == other.workoutRange
        case .suspendThreshold: return suspendThreshold == other.suspendThreshold
        case .maximumBasalRate: return maximumBasalRate == other.maximumBasalRate
        case .maximumBolus: return maximumBolus == other.maximumBolus
        case .insulinModel: return insulinModel == other.insulinModel
        case .dosingStrategy: return dosingStrategy == other.dosingStrategy
        case .closedLoop: return closedLoop == other.closedLoop
        }
    }

    /// `other`'s values for `keys`.
    mutating func take(_ keys: [Key], from other: TherapySnapshot) {
        for key in keys {
            switch key {
            case .carbRatio: carbRatio = other.carbRatio
            case .insulinSensitivity: insulinSensitivity = other.insulinSensitivity
            case .basalRate: basalRate = other.basalRate
            case .correctionRange: correctionRange = other.correctionRange
            case .preMealRange: preMealRange = other.preMealRange
            case .workoutRange: workoutRange = other.workoutRange
            case .suspendThreshold: suspendThreshold = other.suspendThreshold
            case .maximumBasalRate: maximumBasalRate = other.maximumBasalRate
            case .maximumBolus: maximumBolus = other.maximumBolus
            case .insulinModel: insulinModel = other.insulinModel
            case .dosingStrategy: dosingStrategy = other.dosingStrategy
            case .closedLoop: closedLoop = other.closedLoop
            }
        }
    }

    func only(_ keys: [Key]) -> TherapySnapshot {
        var snapshot = TherapySnapshot()
        snapshot.take(keys, from: self)
        return snapshot
    }

    func has(_ key: Key) -> Bool {
        switch key {
        case .carbRatio: return carbRatio != nil
        case .insulinSensitivity: return insulinSensitivity != nil
        case .basalRate: return basalRate != nil
        case .correctionRange: return correctionRange != nil
        case .preMealRange: return preMealRange != nil
        case .workoutRange: return workoutRange != nil
        case .suspendThreshold: return suspendThreshold != nil
        case .maximumBasalRate: return maximumBasalRate != nil
        case .maximumBolus: return maximumBolus != nil
        case .insulinModel: return insulinModel != nil
        case .dosingStrategy: return dosingStrategy != nil
        case .closedLoop: return closedLoop != nil
        }
    }

    /// The change that puts `keys` to these values. A key without a value here (a range that was not
    /// set then) can't be sent; it is left out and named in `skipped`.
    func change(for keys: [Key], daySet: InsightDayKind?) throws -> (change: RemoteTherapySettingsChange, skipped: [Key]) {
        let mgdl = HKUnit.milligramsPerDeciliter
        let sendable = keys.filter { has($0) && (daySet == nil || $0.isSetSchedule) }
        func items(_ list: [Item]?) -> [RepeatingScheduleValue<Double>]? {
            list.map { $0.map { RepeatingScheduleValue(startTime: $0.start, value: $0.value) } }
        }
        func wants(_ key: Key) -> Bool { sendable.contains(key) }
        var change = try RemoteTherapySettingsChange(
            carbRatioItems: wants(.carbRatio) ? items(carbRatio) : nil,
            insulinSensitivityItems: wants(.insulinSensitivity) ? items(insulinSensitivity) : nil,
            insulinSensitivityUnit: mgdl,
            glucoseUnit: mgdl,
            basalRateItems: wants(.basalRate) ? items(basalRate) : nil,
            correctionRangeItems: wants(.correctionRange) ? correctionRange?.map { RepeatingScheduleValue(startTime: $0.start, value: DoubleRange(minValue: $0.min, maxValue: $0.max)) } : nil,
            preMealTargetRange: wants(.preMealRange) ? preMealRange.map { DoubleRange(minValue: $0.min, maxValue: $0.max) } : nil,
            workoutTargetRange: wants(.workoutRange) ? workoutRange.map { DoubleRange(minValue: $0.min, maxValue: $0.max) } : nil,
            suspendThreshold: wants(.suspendThreshold) ? suspendThreshold : nil,
            maximumBasalRatePerHour: wants(.maximumBasalRate) ? maximumBasalRate : nil,
            maximumBolus: wants(.maximumBolus) ? maximumBolus : nil,
            insulinModel: wants(.insulinModel) ? insulinModel.flatMap(ExponentialInsulinModelPreset.init(rawValue:)) : nil,
            dosingStrategy: wants(.dosingStrategy) ? (dosingStrategy == "automaticBolus" ? .automaticBolus : .tempBasalOnly) : nil,
            closedLoop: wants(.closedLoop) ? closedLoop : nil
        )
        change.daySet = daySet?.rawValue
        return (change, keys.filter { !sendable.contains($0) })
    }
}

enum SettingsHistorySource: String, Codable {
    /// In Loop's own settings.
    case loop
    /// A therapy settings command from LoopFollow.
    case loopFollow
    /// An insight suggestion turned on (in Loop or from LoopFollow).
    case insight
    /// Loop changed to the other day set.
    case daySwitch
    /// Undone or gone back to from the history.
    case revert
}

struct SettingsHistoryEntry: Codable, Equatable, Identifiable {
    var id: String
    var date: Date
    var source: SettingsHistorySource
    var by: String?
    /// nil: the settings in use; otherwise the day set not in use then.
    var daySet: InsightDayKind?
    var changed: [TherapySnapshot.Key]
    var before: TherapySnapshot
    var after: TherapySnapshot
    var revertOf: String?
    var revertable: Bool
}

enum SettingsHistory {
    static let maximumEntries = 60
    static let keep: TimeInterval = .days(90)

    /// How the settings in use were right after `entry` (one with `daySet == nil`).
    static func state(after entry: SettingsHistoryEntry, current: TherapySnapshot, entries: [SettingsHistoryEntry]) -> TherapySnapshot {
        var state = current
        for later in entries.sorted(by: { $0.date > $1.date }) where later.date > entry.date && later.daySet == nil {
            state.take(later.changed, from: later.before)
        }
        return state
    }

    static func trimmed(_ entries: [SettingsHistoryEntry], now: Date) -> [SettingsHistoryEntry] {
        Array(entries.filter { now.timeIntervalSince($0.date) <= keep }.sorted { $0.date > $1.date }.prefix(maximumEntries))
    }
}

// MARK: - Keeping and sharing

@MainActor
final class SettingsHistoryManager: ObservableObject {
    static let shared = SettingsHistoryManager()

    @Published private(set) var entries: [SettingsHistoryEntry]
    @Published private(set) var lastSharedAt: Date?
    @Published private(set) var lastError: String?

    static let documentID = "6c6f6f707365746869737431" // "loopsethist1"
    static let documentType = "loopSettingsHistory"

    private let log = OSLog(category: "SettingsHistory")
    private let defaults: UserDefaults
    private var current: () -> LoopSettings? = { nil }
    private var apply: ((RemoteTherapySettingsChange) async throws -> Void)?
    private var expected: (source: SettingsHistorySource, by: String?, revertOf: String?, until: Date)?
    private var lastUploaded: Data?
    private var isSharing = false
    private var shareAgain = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.settingsHistory
    }

    func start(current: @escaping () -> LoopSettings?, apply: @escaping (RemoteTherapySettingsChange) async throws -> Void) {
        self.current = current
        self.apply = apply
        Task { await share() }
    }

    /// The next change comes from `source`, not from Loop's own settings screens.
    func expect(_ source: SettingsHistorySource, by: String? = nil, revertOf: String? = nil) {
        expected = (source, by, revertOf, Date().addingTimeInterval(120))
    }

    /// From the settings store, on any thread: Loop's settings in use changed.
    nonisolated static func settingsDidChange(from before: LoopSettings, to after: LoopSettings) {
        let old = TherapySnapshot(before)
        let new = TherapySnapshot(after)
        guard old != new, old.hasSchedules else { return }
        Task { @MainActor in shared.record(before: old, after: new, daySet: nil) }
    }

    /// A day set not in use changed.
    func setDidChange(_ kind: InsightDayKind, from before: DayProfileSettings?, to after: DayProfileSettings) {
        guard let before else { return }
        record(before: TherapySnapshot(before), after: TherapySnapshot(after), daySet: kind)
    }

    func record(before: TherapySnapshot, after: TherapySnapshot, daySet: InsightDayKind?, now: Date = Date()) {
        let changed = after.changedKeys(from: before)
        guard !changed.isEmpty else { return }
        var source = SettingsHistorySource.loop
        var by: String? = nil
        var revertOf: String? = nil
        if let expected, expected.until > now {
            source = expected.source
            by = expected.by
            revertOf = expected.revertOf
            self.expected = nil
        }
        let entry = SettingsHistoryEntry(
            id: "h-\(Int(now.timeIntervalSince1970))-\(String(UUID().uuidString.prefix(4)).lowercased())",
            date: now,
            source: source,
            by: by,
            daySet: daySet,
            changed: changed,
            before: before.only(changed),
            after: after.only(changed),
            revertOf: revertOf,
            revertable: source != .daySwitch
        )
        log.default("Settings changed (%{public}@): %{public}@", source.rawValue, changed.map(\.rawValue).joined(separator: ", "))
        save(SettingsHistory.trimmed([entry] + entries, now: now))
        Task { await share() }
    }

    // MARK: Going back

    enum RevertError: LocalizedError {
        case unavailable
        case nothingToChange
        case onlyInUse

        var errorDescription: String? {
            switch self {
            case .unavailable: return String(localized: "Loop is not ready to change the settings.", comment: "Settings history: revert error, Loop not ready")
            case .nothingToChange: return String(localized: "The settings are already like that.", comment: "Settings history: revert error, nothing differs")
            case .onlyInUse: return String(localized: "Only the settings in use can go back to a point.", comment: "Settings history: revert error, point-in-time for a day set")
            }
        }
    }

    var currentSnapshot: TherapySnapshot? { current().map(TherapySnapshot.init) }

    /// What undoing `entry` would send: its before-values for what it changed and still differs.
    func undoPlan(_ entry: SettingsHistoryEntry) -> (values: TherapySnapshot, keys: [TherapySnapshot.Key]) {
        let now = entry.daySet == nil ? currentSnapshot : daySetSnapshot(entry.daySet)
        let keys = entry.changed.filter { key in now.map { !entry.before.same(key, as: $0) } ?? true }
        return (entry.before, keys)
    }

    /// What going back to right after `entry` would send.
    func restorePlan(_ entry: SettingsHistoryEntry) -> (values: TherapySnapshot, keys: [TherapySnapshot.Key])? {
        guard entry.daySet == nil, let now = currentSnapshot else { return nil }
        let target = SettingsHistory.state(after: entry, current: now, entries: entries)
        return (target, target.changedKeys(from: now))
    }

    private func daySetSnapshot(_ kind: InsightDayKind?) -> TherapySnapshot? {
        guard let kind else { return currentSnapshot }
        return DayProfileManager.shared.settings(for: kind).map(TherapySnapshot.init)
    }

    func undo(_ entry: SettingsHistoryEntry) async throws -> [TherapySnapshot.Key] {
        let plan = undoPlan(entry)
        return try await send(plan.values, keys: plan.keys, daySet: entry.daySet, revertOf: entry.id)
    }

    func restore(_ entry: SettingsHistoryEntry) async throws -> [TherapySnapshot.Key] {
        guard let plan = restorePlan(entry) else { throw RevertError.onlyInUse }
        return try await send(plan.values, keys: plan.keys, daySet: nil, revertOf: entry.id)
    }

    /// Returns the keys that could not be sent.
    private func send(_ values: TherapySnapshot, keys: [TherapySnapshot.Key], daySet: InsightDayKind?, revertOf: String) async throws -> [TherapySnapshot.Key] {
        guard let apply else { throw RevertError.unavailable }
        guard !keys.isEmpty else { throw RevertError.nothingToChange }
        let (change, skipped) = try values.change(for: keys, daySet: daySet)
        expect(.revert, by: CareAlertManager.shared.loopPhone.person, revertOf: revertOf)
        do {
            try await apply(change)
        } catch {
            expected = nil
            throw error
        }
        return skipped
    }

    // MARK: Nightscout

    func document(now: Date) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(CareAlertNightscout.dateString(date))
        }
        func json<T: Encodable>(_ value: T) throws -> Any {
            try JSONSerialization.jsonObject(with: encoder.encode(value), options: [.fragmentsAllowed])
        }
        var document: [String: Any] = [
            "_id": Self.documentID,
            "type": Self.documentType,
            "version": 1,
            "created_at": CareAlertNightscout.fixedCreatedAt,
            "updatedAt": CareAlertNightscout.dateString(now),
            "entries": try json(entries),
        ]
        if let current = currentSnapshot {
            document["current"] = try json(current)
        }
        let days = DayProfileManager.shared
        if days.isEnabled {
            var sets: [String: Any] = ["active": days.state.active?.rawValue ?? NSNull()]
            for kind in [InsightDayKind.kindergarten, .home] {
                if let set = days.settings(for: kind) { sets[kind.rawValue] = try json(TherapySnapshot(set)) }
            }
            document["daySets"] = sets
        }
        return document
    }

    func share(now: Date = Date()) async {
        guard !isSharing else { shareAgain = true; return }
        isSharing = true
        defer { isSharing = false }
        repeat {
            shareAgain = false
            guard let document = try? document(now: now) else { return }
            var comparable = document
            comparable["updatedAt"] = nil
            let data = try? JSONSerialization.data(withJSONObject: comparable, options: [.sortedKeys])
            guard data != lastUploaded else { continue }
            do {
                try await CareAlertNightscout.putFood(document, id: Self.documentID)
                lastUploaded = data
                lastSharedAt = now
                lastError = nil
            } catch {
                lastError = CareAlertManager.describe(error)
                log.error("Sharing the settings history failed: %{public}@", String(describing: error))
            }
        } while shareAgain
    }

    private func save(_ entries: [SettingsHistoryEntry]) {
        self.entries = entries
        defaults.settingsHistory = entries
    }
}

extension UserDefaults {
    private static let settingsHistoryKey = "com.loopkit.Loop.settingsHistory"

    var settingsHistory: [SettingsHistoryEntry] {
        get { data(forKey: Self.settingsHistoryKey).flatMap { try? JSONDecoder().decode([SettingsHistoryEntry].self, from: $0) } ?? [] }
        set { set(try? JSONEncoder().encode(newValue), forKey: Self.settingsHistoryKey) }
    }
}
