//
//  InsightBoardBuilder.swift
//  Loop
//
//  Works out the insight board (InsightBoard.swift) from the weeks in Nightscout, Loop's state now,
//  the settings and their history, and the high watch. Everything is counted in code; the words
//  only say what the numbers show.
//
//  The yardstick is Loop's own forecast. Where glucose ends up above what Loop forecast an hour
//  or two before, Loop expected more of the insulin (or less of the food) than happened, and the
//  settings behind the forecast are what to look at. Found on Walter's data 3 December 2026:
//  corrections from 21:00 brought him down only 58 % of what Loop forecast, on 11 of 14 evenings,
//  which is why both Loop and the high watch gave too little on the evening of 2 December.
//

import Foundation
import LoopKit

/// A change on the board that is not a carb ratio, sensitivity or basal schedule (those go through
/// `GlucoseInsightSuggestion`, as before).
enum InsightBoardAction: Codable, Equatable {
    case suspendThreshold(fromMgdl: Double, toMgdl: Double)
    case highWatch(from: EveningWatchSettings, to: EveningWatchSettings, forgetLearned: Bool)
    /// The whole correction range schedule, in mg/dL (since 6 December 2026).
    case correctionRange(from: [TherapySnapshot.RangeItem], to: [TherapySnapshot.RangeItem])
}

struct InsightBoardInput {
    var history: NightscoutHistory
    var now: Date
    var loop: LoopNow?
    /// Loop's settings in use (mg/dL for glucose).
    var therapy: TherapySnapshot
    /// Each set, when Loop keeps one for kindergarten days and one for home days.
    var daySets: [InsightDayKind: TherapySnapshot]?
    var profile: InsightProfile
    /// Newest last, as kept.
    var settingsHistory: [SettingsHistoryEntry]
    var highWatch: EveningWatchSettings
    var highWatchState: EveningWatchState
    var moments: [InsightMoment]
    /// What the family has said about what the insight has shown, newest last.
    var feedback: [InsightFeedbackNote] = []
    var calendar: Calendar = .current
    /// The range time in range is counted in, as set in Loop (mmol/L).
    var rangeMmol: ClosedRange<Double> = 3.9...10
}

struct InsightBoardResult {
    var board: InsightBoard
    /// Carb ratio, sensitivity and basal changes, with `id` set to their `remoteID`.
    var suggestions: [GlucoseInsightSuggestion]
    var actions: [String: InsightBoardAction]
}

enum InsightBoardBuilder {
    static let days = 14
    static let mgdlPerMmol = 18.0182

    // MARK: - Words

    static func text(_ key: String.LocalizationValue, _ comment: StaticString) -> String {
        String(localized: key, table: "InsightBoard", comment: comment)
    }

    static func format(_ key: String.LocalizationValue, _ comment: StaticString, _ args: CVarArg...) -> String {
        String(format: String(localized: key, table: "InsightBoard", comment: comment), arguments: args)
    }

    static func mmol(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }
    static func units(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
    static func whole(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0))) }
    static func factor(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }

    static func clock(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60) % 1440
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static func hours(_ start: TimeInterval, _ end: TimeInterval) -> String {
        func short(_ seconds: TimeInterval) -> String {
            let minutes = Int(seconds / 60) % 1440
            return minutes % 60 == 0 ? String(format: "%02d", minutes / 60) : String(format: "%02d:%02d", minutes / 60, minutes % 60)
        }
        return "\(short(start))–\(short(end))"
    }

    static func dayText(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return text("today", "Insight board: a date that is today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return text("yesterday", "Insight board: a date that was yesterday")
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    // MARK: - Glucose lookup

    /// Readings by five-minute bucket: one per bucket, even where Nightscout has the same reading twice.
    struct Glucose {
        var byBucket: [Int: Double] = [:]
        var sorted: [NightscoutGlucoseReading]

        init(_ readings: [NightscoutGlucoseReading]) {
            var kept: [Int: NightscoutGlucoseReading] = [:]
            for reading in readings {
                kept[Int(reading.date.timeIntervalSince1970 / 300)] = reading
            }
            sorted = kept.values.sorted { $0.date < $1.date }
            for (bucket, reading) in kept { byBucket[bucket] = reading.mgdl / InsightBoardBuilder.mgdlPerMmol }
        }

        func mmol(at date: Date) -> Double? {
            let bucket = Int(date.timeIntervalSince1970 / 300)
            for offset in [0, -1, 1] {
                if let value = byBucket[bucket + offset] { return value }
            }
            return nil
        }

        func between(_ start: Date, _ end: Date) -> [NightscoutGlucoseReading] {
            sorted.filter { $0.date >= start && $0.date < end }
        }
    }

    // MARK: - Loop's forecast against what happened

    struct Miss {
        var date: Date
        var start: Double
        var miss60: Double?
        var miss120: Double?
        /// Loop forecast a fall this big over one hour (positive is down), and what happened.
        var forecastDrop60: Double? = nil
        var drop60: Double? = nil
        /// Loop forecast a fall this big over two hours (positive is down).
        var forecastDrop120: Double?
        var drop120: Double?
        /// Carbs from three hours before to two hours after.
        var carbsAround: Bool
        /// Carbs from three hours before to now.
        var carbsBefore: Bool
    }

    static func misses(_ history: NightscoutHistory, glucose: Glucose) -> [Miss] {
        let carbDates = history.treatments.filter { ($0.carbs ?? 0) >= 3 }.map(\.date).sorted()
        func hasCarbs(from start: Date, to end: Date) -> Bool {
            carbDates.contains { $0 >= start && $0 <= end }
        }
        return history.forecasts.map { forecast in
            let start = forecast.startMgdl / mgdlPerMmol
            let in60 = forecast.in60Mgdl.map { $0 / mgdlPerMmol }
            let in120 = forecast.in120Mgdl.map { $0 / mgdlPerMmol }
            let at60 = glucose.mmol(at: forecast.date.addingTimeInterval(.hours(1)))
            let at120 = glucose.mmol(at: forecast.date.addingTimeInterval(.hours(2)))
            return Miss(
                date: forecast.date,
                start: start,
                miss60: at60.flatMap { actual in in60.map { actual - $0 } },
                miss120: at120.flatMap { actual in in120.map { actual - $0 } },
                forecastDrop60: in60.map { start - $0 },
                drop60: at60.map { start - $0 },
                forecastDrop120: in120.map { start - $0 },
                drop120: at120.map { start - $0 },
                carbsAround: hasCarbs(from: forecast.date.addingTimeInterval(-.hours(3)), to: forecast.date.addingTimeInterval(.hours(2))),
                carbsBefore: hasCarbs(from: forecast.date.addingTimeInterval(-.hours(3)), to: forecast.date)
            )
        }
    }

    // MARK: - Settings over time

    typealias Items = [TherapySnapshot.Item]

    static func value(at seconds: TimeInterval, in items: Items) -> Double? {
        let sorted = items.sorted { $0.start < $1.start }
        return (sorted.last { $0.start <= seconds } ?? sorted.first)?.value
    }

    static func secondsOfDay(_ date: Date, calendar: Calendar) -> TimeInterval {
        date.timeIntervalSince(calendar.startOfDay(for: date))
    }

    /// A schedule's stretches: start, end and value, with the last ending at midnight.
    static func stretches(_ items: Items) -> [(start: TimeInterval, end: TimeInterval, value: Double)] {
        let sorted = items.sorted { $0.start < $1.start }
        return sorted.enumerated().map { index, item in
            (item.start, index + 1 < sorted.count ? sorted[index + 1].start : 86400, item.value)
        }
    }

    /// The schedule for `key` as it was at `date`, worked back from now through the history.
    static func items(_ key: TherapySnapshot.Key, at date: Date, current: Items, history: [SettingsHistoryEntry], daySet: InsightDayKind?) -> Items {
        var items = current
        for entry in history.sorted(by: { $0.date > $1.date }) where entry.date > date && entry.changed.contains(key) && entry.daySet == daySet {
            if let before = entry.before.items(key) { items = before }
        }
        return items
    }

    /// When the value at `seconds` last changed, for `key`.
    static func lastChange(_ key: TherapySnapshot.Key, at seconds: TimeInterval, history: [SettingsHistoryEntry], daySet: InsightDayKind?) -> (date: Date, from: Double?, to: Double?)? {
        for entry in history.sorted(by: { $0.date > $1.date }) where entry.changed.contains(key) && (entry.daySet == daySet || entry.daySet == nil) {
            let before = entry.before.items(key).flatMap { value(at: seconds, in: $0) }
            let after = entry.after.items(key).flatMap { value(at: seconds, in: $0) }
            if before != after { return (entry.date, before, after) }
        }
        return nil
    }

    static func roundTo(_ value: Double, _ step: Double) -> Double {
        (value / step).rounded() * step
    }

    // MARK: - Building

    static func build(_ input: InsightBoardInput) -> InsightBoardResult {
        let calendar = input.calendar
        let now = input.now
        let glucose = Glucose(input.history.glucose)
        let misses = misses(input.history, glucose: glucose)
        let split = input.daySets != nil
        let windowStart = now.addingTimeInterval(-.hours(24 * 21))
        let episodes = InsightAnalysis.episodes(history: input.history, profile: input.profile, from: windowStart, now: now, calendar: calendar)

        var checks: [InsightBoard.Check] = []
        var suggestions: [GlucoseInsightSuggestion] = []
        var actions: [String: InsightBoardAction] = [:]

        // Sensitivity first: the carb ratio check uses how much insulin really does.
        let sensitivity = sensitivityChecks(input, glucose: glucose, misses: misses)
        checks += sensitivity.checks
        suggestions += sensitivity.suggestions
        let carbRatio = carbRatioChecks(input, episodes: episodes, effectiveSensitivity: sensitivity.effective)
        checks += carbRatio.checks
        suggestions += carbRatio.suggestions
        let basal = basalCheck(input, glucose: glucose)
        checks += basal.checks
        suggestions += basal.suggestions
        let limits = limitChecks(input, glucose: glucose, carbRatioWeak: carbRatio.weakGroups)
        checks += limits.checks
        actions.merge(limits.actions) { _, new in new }
        let watch = highWatchCheck(input, glucose: glucose, effective: sensitivity.effective)
        checks += watch.checks
        actions.merge(watch.actions) { _, new in new }
        // Every other setting too, and every setting of the high watch (Julia, 6 December 2026:
        // "ALLE behandlingsinnstillinger vurderes, ikke bare kf og isf" and "Høyvakt må vurderes
        // i samme ai-innsikt angående innstillingene dens").
        let more = moreChecks(input, glucose: glucose, misses: misses)
        checks += more.checks
        actions.merge(more.actions) { _, new in new }
        let watchMore = highWatchSettingChecks(input, glucose: glucose)
        checks += watchMore.checks
        actions.merge(watchMore.actions) { _, new in new }

        let order: [InsightBoard.Check.Status] = [.tooWeak, .tooStrong, .varies, .tip, .new, .fits, .unknown, .off]
        checks = checks.enumerated().sorted { a, b in
            let left = order.firstIndex(of: a.element.status) ?? 99
            let right = order.firstIndex(of: b.element.status) ?? 99
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)

        var board = InsightBoard(
            computedAt: now,
            now: nowPart(input, glucose: glucose, misses: misses, effectiveSensitivity: sensitivity.effective, carbGroups: carbRatio.groups),
            settings: checks,
            days: daysPart(input, glucose: glucose, misses: misses),
            meals: mealsPart(input, episodes: episodes, glucose: glucose, carbGroups: carbRatio.groups),
            splitByDayKind: split,
            sets: setTable(input, suggestions: suggestions)
        )
        board.context = context(input, board: board, glucose: glucose)
        board.mealNow = InsightJournal.mealNow(InsightJournal.Book(input, glucose: glucose))?.meal
        board.dayRange = dayRange(input, glucose: glucose)
        board.rangeLow = input.rangeMmol.lowerBound
        board.rangeHigh = input.rangeMmol.upperBound
        return InsightBoardResult(
            board: board,
            suggestions: suggestions.map { suggestion in
                var suggestion = suggestion
                suggestion.id = suggestion.remoteID
                return suggestion
            },
            actions: actions
        )
    }

    // MARK: - The two sets side by side

    /// Both sets, stretch by stretch, next to the suggestions on the board (Julia, 4 December
    /// 2026: the comparison "må også komme lenger opp, nærmere innstillingsforslagene så man ser
    /// en klar sammenheng").
    static func setTable(_ input: InsightBoardInput, suggestions: [GlucoseInsightSuggestion]) -> InsightBoard.SetTable? {
        guard let kindergarten = input.daySets?[.kindergarten], let home = input.daySets?[.home] else { return nil }
        let keys: [(key: TherapySnapshot.Key, setting: GlucoseInsightSuggestion.Setting, name: String, unit: String, scale: Double, format: (Double) -> String)] = [
            (.carbRatio, .carbRatio, text("Carb ratio", "Insight board: the carb ratio in the table of both sets"), text("g/U", "Insight board: unit of the carb ratio"), 1, factor),
            (.insulinSensitivity, .insulinSensitivity, text("Insulin sensitivity", "Insight board: the insulin sensitivity in the table of both sets"), text("mmol/L per U", "Insight board: unit of the insulin sensitivity"), mgdlPerMmol, factor),
            (.basalRate, .basalRate, text("Basal rate", "Insight board: the basal rate in the table of both sets"), text("U/h", "Insight board: unit of the basal rate"), 1, units),
        ]
        var rows: [InsightBoard.SetRow] = []
        for entry in keys {
            guard let first = kindergarten.items(entry.key), let second = home.items(entry.key), !first.isEmpty, !second.isEmpty else { continue }
            let starts = Set([0, DayProfileSettings.dayStart, DayProfileSettings.dayEnd] + (first + second).map(\.start)).filter { $0 < 86400 }.sorted()
            var stretches: [(start: TimeInterval, end: TimeInterval, a: Double, b: Double)] = []
            for (index, start) in starts.enumerated() {
                let end = index + 1 < starts.count ? starts[index + 1] : 86400
                guard let a = value(at: start, in: first), let b = value(at: start, in: second) else { continue }
                let sameSide = stretches.last.map { ($0.start < DayProfileSettings.dayStart || $0.start >= DayProfileSettings.dayEnd) == (start < DayProfileSettings.dayStart || start >= DayProfileSettings.dayEnd) } ?? false
                if let last = stretches.last, sameSide, abs(last.a - a) < 1e-9, abs(last.b - b) < 1e-9 {
                    stretches[stretches.count - 1].end = end
                } else {
                    stretches.append((start, end, a, b))
                }
            }
            // The evening and night from 17:00, through midnight, as the sets share them.
            let day = stretches.filter { $0.start >= DayProfileSettings.dayStart && $0.start < DayProfileSettings.dayEnd }
            let evening = stretches.filter { $0.start >= DayProfileSettings.dayEnd }
            var night = stretches.filter { $0.start < DayProfileSettings.dayStart }
            var shared = evening
            if let last = shared.last, let first = night.first, abs(last.a - first.a) < 1e-9, abs(last.b - first.b) < 1e-9 {
                // Over midnight as one stretch: "21–06" rather than "21–00" and "00–06".
                shared[shared.count - 1].end = first.end
                night.removeFirst()
            }
            shared += night
            for stretch in day + shared {
                let isShared = stretch.start < DayProfileSettings.dayStart || stretch.start >= DayProfileSettings.dayEnd
                func proposed(_ set: InsightDayKind) -> String? {
                    suggestions.first { suggestion in
                        guard suggestion.setting == entry.setting, suggestion.dayKind == nil || suggestion.dayKind == set else { return false }
                        let start = TimeInterval(suggestion.startHour * 3600)
                        let end = TimeInterval(suggestion.endHour * 3600)
                        if stretch.end <= stretch.start {
                            // Over midnight.
                            return end > stretch.start || start < stretch.end
                        }
                        return start < stretch.end && end > stretch.start
                    }.map { entry.format($0.proposed) }
                }
                rows.append(InsightBoard.SetRow(
                    setting: entry.name,
                    unit: entry.unit,
                    hours: hours(stretch.start, stretch.end),
                    shared: isShared,
                    kindergarten: entry.format(stretch.a / entry.scale),
                    home: entry.format(stretch.b / entry.scale),
                    kindergartenProposed: proposed(.kindergarten),
                    homeProposed: proposed(.home)
                ))
            }
        }
        guard !rows.isEmpty else { return nil }
        return InsightBoard.SetTable(today: setSymbol(dayKind(of: input.now, input)), rows: rows)
    }

    // MARK: - Sensitivity

    struct Effective {
        /// mmol/L per unit as it works, by stretch of the day.
        var stretches: [(start: TimeInterval, end: TimeInterval, set: InsightDayKind?, setting: Double, effective: Double?)]

        func at(_ seconds: TimeInterval, set: InsightDayKind?) -> (setting: Double, effective: Double?)? {
            let found = stretches.first { $0.start <= seconds && seconds < $0.end && ($0.set == nil || $0.set == set) }
            return found.map { ($0.setting, $0.effective) }
        }
    }

    /// The sets a stretch of the day belongs to: both sets share 17–06, so it is checked once.
    static func setsToCheck(_ input: InsightBoardInput, start: TimeInterval, end: TimeInterval) -> [InsightDayKind?] {
        guard input.daySets != nil else { return [nil] }
        let overlapsDay = start < DayProfileSettings.dayEnd && end > DayProfileSettings.dayStart
        return overlapsDay ? [.kindergarten, .home] : [nil]
    }

    static func snapshot(_ input: InsightBoardInput, set: InsightDayKind?) -> TherapySnapshot {
        set.flatMap { input.daySets?[$0] } ?? input.therapy
    }

    static func dayKind(of date: Date, _ input: InsightBoardInput) -> InsightDayKind {
        InsightAnalysis.isKindergartenWeekday(date, profile: input.profile, calendar: input.calendar) ? .kindergarten : .home
    }

    static func setSymbol(_ set: InsightDayKind?) -> String? {
        switch set {
        case .kindergarten?: return "🏫"
        case .home?: return "🏠"
        case nil: return nil
        }
    }

    static func sensitivityChecks(_ input: InsightBoardInput, glucose: Glucose, misses: [Miss]) -> (checks: [InsightBoard.Check], suggestions: [GlucoseInsightSuggestion], effective: Effective) {
        let calendar = input.calendar
        let now = input.now
        let since = now.addingTimeInterval(-.hours(24 * 21))
        var checks: [InsightBoard.Check] = []
        var suggestions: [GlucoseInsightSuggestion] = []
        var effective = Effective(stretches: [])

        // Corrections: no food from three hours before to two hours after, glucose from 9, and Loop
        // forecasting a fall of at least 1 over two hours. One every 45 minutes.
        var windows: [Miss] = []
        for miss in misses where miss.date >= since && !miss.carbsAround && miss.start >= 9 {
            guard let forecast = miss.forecastDrop120, forecast >= 1, miss.drop120 != nil else { continue }
            if let last = windows.last, miss.date.timeIntervalSince(last.date) < .minutes(45) { continue }
            windows.append(miss)
        }

        let baseItems = input.therapy.insulinSensitivity ?? []
        let allStarts = Set(([input.therapy] + (input.daySets.map { Array($0.values) } ?? [])).flatMap { ($0.insulinSensitivity ?? []).map(\.start) })
        let breaks = allStarts.sorted()
        guard !baseItems.isEmpty else { return (checks, suggestions, effective) }

        for (index, start) in breaks.enumerated() {
            let end = index + 1 < breaks.count ? breaks[index + 1] : 86400
            for set in setsToCheck(input, start: start, end: end) {
                let current = snapshot(input, set: set).insulinSensitivity ?? baseItems
                guard let settingMgdl = value(at: start, in: current) else { continue }
                let setting = settingMgdl / mgdlPerMmol
                let inStretch = windows.filter { window in
                    let seconds = secondsOfDay(window.date, calendar: calendar)
                    guard seconds >= start && seconds < end else { return false }
                    return set == nil || dayKind(of: window.date, input) == set
                }
                // How much each correction did against what Loop expected, against the setting then.
                var worked: [Double] = []
                var perDay: [Date: [Double]] = [:]
                for window in inStretch {
                    guard let forecast = window.forecastDrop120, let drop = window.drop120 else { continue }
                    let ratio = max(-0.5, min(2.5, drop / forecast))
                    let then = items(.insulinSensitivity, at: window.date, current: current, history: input.settingsHistory, daySet: set)
                    guard let thenMgdl = value(at: secondsOfDay(window.date, calendar: calendar), in: then) else { continue }
                    worked.append(max(1, thenMgdl / mgdlPerMmol * ratio))
                    perDay[calendar.startOfDay(for: window.date), default: []].append(ratio)
                }
                let days = perDay.count
                let lowDays = Set(glucose.sorted.filter { reading in
                    let seconds = secondsOfDay(reading.date, calendar: calendar)
                    return reading.date >= since && seconds >= start && seconds < end && reading.mgdl < 3.9 * mgdlPerMmol
                        && (set == nil || dayKind(of: reading.date, input) == set)
                }.map { calendar.startOfDay(for: $0.date) }).count

                let id = "isf-\(Int(start))-\(set?.rawValue ?? "all")"
                var check = InsightBoard.Check(
                    id: id,
                    title: format("ISF %@", "Insight board: insulin sensitivity for a stretch of the day (1: hours)", hours(start, end)),
                    value: factor(setting),
                    set: setSymbol(set),
                    status: .unknown,
                    statusText: text("Too little data", "Insight board: a setting without enough to judge it by"),
                    detail: format("%d corrections without food in 3 weeks", "Insight board: too few corrections to judge sensitivity (1: count)", worked.count),
                    evidence: evidence(perDay, now: now, calendar: calendar)
                )
                var stretchEffective: Double?
                if worked.count >= 5, days >= 3, let workedMedian = GlucoseInsight.median(worked) {
                    stretchEffective = workedMedian
                    let missedDays = perDay.values.filter { (GlucoseInsight.median($0) ?? 1) < 0.8 }.count
                    if workedMedian < setting * 0.8 {
                        if lowDays >= 2 {
                            check.status = .varies
                            check.statusText = text("Varies", "Insight board: a setting that gives both highs and lows")
                            check.detail = format("Works like ~%@, but low on %d days", "Insight board: sensitivity weaker than set, yet lows (1: effective)(2: days with lows)", factor(workedMedian), lowDays)
                        } else {
                            check.status = .tooWeak
                            check.statusText = text("Too weak", "Insight board: the setting gives too little insulin")
                            check.detail = format("Works like ~%1$@, Loop counts on %2$@ · %3$d of %4$d days", "Insight board: sensitivity weaker than set (1: effective)(2: setting)(3: days)(4: days)", factor(workedMedian), factor(setting), missedDays, days)
                            let proposed = max(roundTo(max(workedMedian, setting * 0.8), 0.5), 1)
                            if proposed < setting, let suggestion = makeSuggestion(.insulinSensitivity, start: start, end: end, current: setting, proposed: proposed, set: set, days: days, reason: format("Here the insulin works like a sensitivity of ~%1$@, not %2$@ (%3$d of %4$d days). One step is at most 20 %%.", "Insight board: why a lower sensitivity is suggested (1: effective)(2: setting)(3: days)(4: days)", factor(workedMedian), factor(setting), missedDays, days)) {
                                suggestions.append(suggestion)
                                check.change = makeChange(suggestion, reason: suggestion.reason)
                            }
                        }
                    } else if workedMedian > setting * 1.25 {
                        check.status = .tooStrong
                        check.statusText = text("Too strong", "Insight board: the setting gives too much insulin")
                        check.detail = format("Works like ~%1$@, Loop counts on %2$@ · %3$d days", "Insight board: sensitivity stronger than set (1: effective)(2: setting)(3: days)", factor(workedMedian), factor(setting), days)
                        let proposed = roundTo(min(workedMedian, setting * 1.2), 0.5)
                        if proposed > setting, let suggestion = makeSuggestion(.insulinSensitivity, start: start, end: end, current: setting, proposed: proposed, set: set, days: days, reason: format("Here the insulin works like a sensitivity of ~%1$@, not %2$@: he falls more than Loop expects.", "Insight board: why a higher sensitivity is suggested (1: effective)(2: setting)", factor(workedMedian), factor(setting))) {
                            suggestions.append(suggestion)
                            check.change = makeChange(suggestion, reason: suggestion.reason)
                        }
                    } else {
                        check.status = .fits
                        check.statusText = text("Fits", "Insight board: the setting works")
                        check.detail = format("Works like ~%@ (%d days)", "Insight board: sensitivity as set (1: effective)(2: days)", factor(workedMedian), days)
                    }
                }
                if let change = lastChange(.insulinSensitivity, at: start, history: input.settingsHistory, daySet: set),
                   now.timeIntervalSince(change.date) < .hours(48) {
                    let note = format("Changed %@", "Insight board: when a setting was last changed (1: day)", dayText(change.date, now: now, calendar: calendar))
                    check.detail = [note, check.detail].compactMap { $0 }.joined(separator: " · ")
                    if check.status == .fits {
                        check.status = .new
                        check.statusText = text("New", "Insight board: a setting changed too recently to judge")
                    }
                }
                effective.stretches.append((start, end, set, setting, stretchEffective))
                checks.append(check)
            }
        }
        return (checks, suggestions, effective)
    }

    /// One value per day for the last two weeks, oldest first.
    static func evidence(_ perDay: [Date: [Double]], now: Date, calendar: Calendar) -> [Double?] {
        let today = calendar.startOfDay(for: now)
        return (0..<days).reversed().map { back in
            calendar.date(byAdding: .day, value: -back, to: today).flatMap { perDay[$0] }.flatMap { GlucoseInsight.median($0) }
        }
    }

    static func makeSuggestion(_ setting: GlucoseInsightSuggestion.Setting, start: TimeInterval, end: TimeInterval, current: Double, proposed: Double, set: InsightDayKind?, days: Int, reason: String) -> GlucoseInsightSuggestion? {
        let startHour = Int((start / 3600).rounded(.up))
        let endHour = Int((end / 3600).rounded(.down))
        guard startHour < endHour else { return nil }
        return GlucoseInsightSuggestion(
            setting: setting,
            daypart: hours(TimeInterval(startHour * 3600), TimeInterval(endHour * 3600)),
            startHour: startHour,
            endHour: endHour,
            current: current,
            proposed: proposed,
            reason: reason,
            evidenceDays: days,
            dayKind: set
        )
    }

    static func makeChange(_ suggestion: GlucoseInsightSuggestion, reason: String) -> InsightBoard.Change {
        InsightBoard.Change(
            id: suggestion.remoteID,
            // A basal rate is set in steps of 0.05, so it needs two decimals: with one, 0.15 → 0.1
            // read "0,2 → 0,1".
            label: suggestion.setting == .basalRate
                ? "\(units(suggestion.current)) → \(units(suggestion.proposed))"
                : "\(factor(suggestion.current)) → \(factor(suggestion.proposed))",
            reason: reason,
            state: .open,
            activatedAt: nil,
            canUndo: false
        )
    }

    // MARK: - Carb ratio

    struct MealGroup {
        var id: String
        var set: InsightDayKind?
        var start: TimeInterval
        var end: TimeInterval
        var name: String
        var setting: Double
        var meals: Int
        var high: Int
        var low: Int
        /// What the meals needed, in g/U, from what was given and how it ended.
        var needed: Double?
        var given: Double?
        var medianStart: Double?
        var medianPeak: Double?
        var status: InsightBoard.Check.Status
    }

    static func neededGramsPerUnit(_ episode: InsightMealEpisode, sensitivity: Double) -> Double? {
        guard let start = episode.startMmol, let end = episode.endMmol, episode.carbsGrams >= 5 else { return nil }
        let given = episode.bolusUnits + episode.automaticUnits
        var settle = end
        if let lowest = episode.lowestMmol, lowest < 3.9 {
            settle = min(end, lowest - 1.5)
        }
        let units = given + (settle - start) / max(sensitivity, 1)
        guard units >= 0.1 else { return nil }
        return min(80, episode.carbsGrams / units)
    }

    static func carbRatioChecks(_ input: InsightBoardInput, episodes: [InsightMealEpisode], effectiveSensitivity: Effective) -> (checks: [InsightBoard.Check], suggestions: [GlucoseInsightSuggestion], groups: [MealGroup], weakGroups: [MealGroup]) {
        let calendar = input.calendar
        let now = input.now
        var checks: [InsightBoard.Check] = []
        var suggestions: [GlucoseInsightSuggestion] = []
        var groups: [MealGroup] = []
        let done = episodes.filter { $0.end <= now }
        let allStarts = Set(([input.therapy] + (input.daySets.map { Array($0.values) } ?? [])).flatMap { ($0.carbRatio ?? []).map(\.start) })
        let breaks = allStarts.sorted()

        for (index, start) in breaks.enumerated() {
            let end = index + 1 < breaks.count ? breaks[index + 1] : 86400
            for set in setsToCheck(input, start: start, end: end) {
                guard let setting = snapshot(input, set: set).carbRatio.flatMap({ value(at: start, in: $0) }) else { continue }
                let meals = done.filter { episode in
                    let seconds = secondsOfDay(episode.date, calendar: calendar)
                    return seconds >= start && seconds < end && (set == nil || episode.dayKind == set)
                }
                guard !meals.isEmpty else { continue }
                let names = Dictionary(grouping: meals, by: \.slotName).max { $0.value.count < $1.value.count }?.key ?? ""
                var needed: [Double] = []
                var given: [Double] = []
                for meal in meals {
                    let seconds = secondsOfDay(meal.date, calendar: calendar)
                    let sensitivity = effectiveSensitivity.at(seconds, set: set ?? meal.dayKind)
                    if let need = neededGramsPerUnit(meal, sensitivity: sensitivity?.effective ?? sensitivity?.setting ?? 10) { needed.append(need) }
                    if let perUnit = meal.gramsPerUnit { given.append(perUnit) }
                }
                let days = Set(meals.map { calendar.startOfDay(for: $0.date) }).count
                var group = MealGroup(
                    id: "cr-\(Int(start))-\(set?.rawValue ?? "all")",
                    set: set, start: start, end: end, name: names, setting: setting,
                    meals: meals.count,
                    high: meals.filter(\.endsHigh).count,
                    low: meals.filter(\.wentLow).count,
                    needed: GlucoseInsight.median(needed),
                    given: GlucoseInsight.median(given),
                    medianStart: GlucoseInsight.median(meals.compactMap(\.startMmol)),
                    medianPeak: GlucoseInsight.median(meals.compactMap(\.peakMmol)),
                    status: .unknown
                )
                let title = names.isEmpty
                    ? format("Carb ratio %@", "Insight board: carb ratio for a stretch of the day (1: hours)", hours(start, end))
                    : format("Carb ratio %1$@ %2$@", "Insight board: carb ratio for a meal (1: meal)(2: hours)", names.lowercased(), hours(start, end))
                var check = InsightBoard.Check(
                    id: group.id,
                    title: title,
                    value: format("%@ g/U", "Insight board: a carb ratio (1: grams per unit)", factor(setting)),
                    set: setSymbol(set),
                    status: .unknown,
                    statusText: text("Too little data", "Insight board: a setting without enough to judge it by"),
                    detail: format("%d meals in 3 weeks", "Insight board: too few meals to judge (1: count)", meals.count),
                    evidence: nil
                )
                if meals.count >= 5, days >= 4, let need = group.needed {
                    let highShare = Double(group.high) / Double(meals.count)
                    let lowShare = Double(group.low) / Double(meals.count)
                    let ratio = need / setting
                    let counts = format("high %1$d, low %2$d of %3$d", "Insight board: how meals ended (1: high)(2: low)(3: meals)", group.high, group.low, meals.count)
                    var practice: String?
                    if let given = group.given, given < setting * 0.8 || given > setting * 1.25 {
                        practice = format("you give %@ in practice", "Insight board: the grams per unit actually given (1: g/U)", factor(given))
                    }
                    let practiceFloor = lowShare > 0.15 ? (group.given ?? setting) : 0
                    if ratio < 0.85, lowShare <= 0.25, roundTo(setting * max(ratio, 0.85), 1) >= practiceFloor {
                        group.status = .tooWeak
                        check.statusText = text("Too weak", "Insight board: the setting gives too little insulin")
                        let proposed = roundTo(setting * max(ratio, 0.85), 1)
                        if proposed < setting, let suggestion = makeSuggestion(.carbRatio, start: start, end: end, current: setting, proposed: proposed, set: set, days: days, reason: format("These meals needed about %@ g/U (%@).", "Insight board: why a lower carb ratio is suggested (1: g/U)(2: how they ended)", factor(need), counts)) {
                            suggestions.append(suggestion)
                            check.change = makeChange(suggestion, reason: suggestion.reason)
                        }
                    } else if ratio > 1.15, highShare <= 0.25 {
                        group.status = .tooStrong
                        check.statusText = text("Too strong", "Insight board: the setting gives too much insulin")
                        let proposed = roundTo(setting * min(ratio, 1.15), 1)
                        if proposed > setting, let suggestion = makeSuggestion(.carbRatio, start: start, end: end, current: setting, proposed: proposed, set: set, days: days, reason: format("These meals needed about %@ g/U (%@).", "Insight board: why a lower carb ratio is suggested (1: g/U)(2: how they ended)", factor(need), counts)) {
                            suggestions.append(suggestion)
                            check.change = makeChange(suggestion, reason: suggestion.reason)
                        }
                    } else if highShare >= 0.3, lowShare >= 0.2 {
                        group.status = .varies
                        check.statusText = text("Varies", "Insight board: a setting that gives both highs and lows")
                    } else {
                        group.status = .fits
                        check.statusText = text("Fits", "Insight board: the setting works")
                    }
                    check.status = group.status
                    check.detail = [format("needs ~%@ g/U", "Insight board: what the meals needed (1: g/U)", factor(need)), counts, practice].compactMap { $0 }.joined(separator: " · ")
                }
                if let change = lastChange(.carbRatio, at: start, history: input.settingsHistory, daySet: set), now.timeIntervalSince(change.date) < .hours(48) {
                    let note = format("Changed %@", "Insight board: when a setting was last changed (1: day)", dayText(change.date, now: now, calendar: calendar))
                    check.detail = [note, check.detail].compactMap { $0 }.joined(separator: " · ")
                    if check.status == .fits {
                        check.status = .new
                        check.statusText = text("New", "Insight board: a setting changed too recently to judge")
                    }
                }
                groups.append(group)
                checks.append(check)
            }
        }
        let weak = groups.filter { $0.status == .tooWeak || $0.status == .varies }
        return (checks, suggestions, groups, weak)
    }

    // MARK: - Basal at night

    static func basalCheck(_ input: InsightBoardInput, glucose: Glucose) -> (checks: [InsightBoard.Check], suggestions: [GlucoseInsightSuggestion]) {
        let calendar = input.calendar
        let now = input.now
        guard let items = input.therapy.basalRate, !items.isEmpty else { return ([], []) }
        let night = stretches(items).filter { $0.start < 6 * 3600 }
        let valueText = night.map { units($0.value) }.joined(separator: " / ")
        var check = InsightBoard.Check(
            id: "basal-night",
            title: text("Basal at night 00–06", "Insight board: the basal rate at night"),
            value: format("%@ U/h", "Insight board: basal rate (1: units per hour)", valueText),
            set: nil,
            status: .unknown,
            statusText: text("Too little data", "Insight board: a setting without enough to judge it by"),
            detail: nil,
            evidence: nil
        )
        guard let nights = InsightAnalysis.nights(glucose: glucose.sorted, treatments: input.history.treatments, now: now, calendar: calendar) else {
            return ([check], [])
        }
        var suggestions: [GlucoseInsightSuggestion] = []
        let changeText = nights.medianChangeMmol.map { ($0 >= 0 ? "+" : "") + mmol($0) } ?? "–"
        var detail = format("%1$d quiet nights: up %2$d, down %3$d, median %4$@ · low %5$d", "Insight board: nights without food (1: nights)(2: rising)(3: falling)(4: median change)(5: nights with a low)", nights.nights, nights.rising, nights.falling, changeText, nights.lowNights)
        if let carried = nights.carriedNights, carried > 0 {
            // Those nights say something about the evening, not about the basal rate.
            detail += " · " + format("%d nights not counted (high or correction insulin at midnight)", "Insight board: nights left out of the basal check (1: nights)", carried)
        }
        check.detail = detail
        // The stretch over the middle of the night.
        let middle = night.max { overlap($0, 1 * 3600, 5 * 3600) < overlap($1, 1 * 3600, 5 * 3600) }
        if nights.nights >= 4, nights.rising * 2 >= nights.nights, nights.lowNights == 0 {
            check.status = .tooWeak
            check.statusText = text("Too weak", "Insight board: the setting gives too little insulin")
            if let middle, let suggestion = makeSuggestion(.basalRate, start: middle.start, end: middle.end, current: middle.value, proposed: roundTo(middle.value + 0.05, 0.05), set: nil, days: nights.nights, reason: format("He rose on %d of %d quiet nights.", "Insight board: why more basal at night (1: nights)(2: nights)", nights.rising, nights.nights)) {
                suggestions.append(suggestion)
                check.change = makeChange(suggestion, reason: suggestion.reason)
            }
        } else if nights.nights >= 4, nights.falling * 2 >= nights.nights || nights.lowNights >= 2 {
            check.status = .tooStrong
            check.statusText = text("Too strong", "Insight board: the setting gives too much insulin")
            if let middle, middle.value > 0.05, let suggestion = makeSuggestion(.basalRate, start: middle.start, end: middle.end, current: middle.value, proposed: max(0.05, roundTo(middle.value - 0.05, 0.05)), set: nil, days: nights.nights, reason: format("He fell on %1$d of %2$d quiet nights, low on %3$d.", "Insight board: why less basal at night (1: nights)(2: nights)(3: nights)", nights.falling, nights.nights, nights.lowNights)) {
                suggestions.append(suggestion)
                check.change = makeChange(suggestion, reason: suggestion.reason)
            }
        } else if nights.nights >= 4 {
            check.status = .fits
            check.statusText = text("Fits", "Insight board: the setting works")
        }
        return ([check], suggestions)
    }

    static func overlap(_ stretch: (start: TimeInterval, end: TimeInterval, value: Double), _ start: TimeInterval, _ end: TimeInterval) -> TimeInterval {
        max(0, min(stretch.end, end) - max(stretch.start, start))
    }

    // MARK: - Correction range, safety limit, pre-meal

    /// Lows with no food and no bolus by hand in the three hours before: Loop's own doing.
    static func loopLows(_ input: InsightBoardInput, glucose: Glucose) -> [Date] {
        let since = input.now.addingTimeInterval(-.hours(24 * Double(days)))
        let readings = glucose.between(since, input.now)
        let starts = GlucoseInsight.lowEpisodeStarts(readings)
        return starts.filter { start in
            !input.history.treatments.contains { treatment in
                treatment.date >= start.addingTimeInterval(-.hours(3)) && treatment.date <= start
                    && ((treatment.carbs ?? 0) >= 3 || (!treatment.isAutomatic && (treatment.insulin ?? 0) >= 0.05))
            }
        }
    }

    static func limitChecks(_ input: InsightBoardInput, glucose: Glucose, carbRatioWeak: [MealGroup]) -> (checks: [InsightBoard.Check], actions: [String: InsightBoardAction]) {
        let now = input.now
        let calendar = input.calendar
        var checks: [InsightBoard.Check] = []
        var actions: [String: InsightBoardAction] = [:]
        let lows = loopLows(input, glucose: glucose)
        let lowDays = Set(lows.map { calendar.startOfDay(for: $0) }).count
        let readings = glucose.between(now.addingTimeInterval(-.hours(24 * Double(days))), now)
        let inRange = readings.isEmpty ? nil : Int((Double(readings.filter { isInRange($0.mgdl, input) }.count) / Double(readings.count) * 100).rounded())

        // Correction range.
        if let ranges = input.therapy.correctionRange, !ranges.isEmpty {
            let text = ranges.map { "\(mmol($0.min / mgdlPerMmol))–\(mmol($0.max / mgdlPerMmol))" }
            var unique: [String] = []
            for item in text where !unique.contains(item) { unique.append(item) }
            var check = InsightBoard.Check(
                id: "correction-range",
                title: Self.text("Correction range", "Insight board: Loop's correction range"),
                value: unique.joined(separator: " / "),
                set: nil,
                status: .fits,
                statusText: Self.text("Fits", "Insight board: the setting works"),
                detail: inRange.map { format("%1$d %% in range · %2$d lows with no food or bolus before", "Insight board: correction range evidence (1: percent in range)(2: lows Loop caused)", $0, lows.count) },
                evidence: nil
            )
            if lowDays >= 3 {
                check.status = .tooStrong
                check.statusText = Self.text("Too low", "Insight board: a target or limit set too low")
            } else if readings.count >= 288 * 5 {
                // Set higher than it needs to be: much of the time at 8–10 and hardly any lows
                // (Julia, 6 December 2026: "han ligger for ofte på 8-9 … ønsker jeg at det skal
                // være mer mot 6").
                let values = readings.map { $0.mgdl / mgdlPerMmol }
                let total = Double(values.count)
                let lowShare = Double(values.filter { $0 < 3.9 }.count) / total
                let upperShare = Double(values.filter { $0 >= 8 && $0 <= 10 }.count) / total
                let median = GlucoseInsight.median(values) ?? 0
                let bottom = (ranges.map(\.min).min() ?? 0) / mgdlPerMmol
                let top = (ranges.map(\.max).max() ?? 0) / mgdlPerMmol
                let floor = 5.0
                let changedLately = input.settingsHistory.contains { $0.changed.contains(.correctionRange) && now.timeIntervalSince($0.date) < .hours(72) }
                if !changedLately, lowShare < 0.04, lowDays <= 1, median >= 7.5 || upperShare >= 0.25, bottom >= floor + 0.2 {
                    check.status = .tooWeak
                    check.statusText = Self.text("Can be lower", "Insight board: a target that can be set lower")
                    check.detail = format("Median %1$@ · %2$d %% of the time at 8–10 · %3$d %% under 3.9", "Insight board: correction range set high (1: median)(2: percent at 8–10)(3: percent low)", mmol(median), Int((upperShare * 100).rounded()), Int((lowShare * 100).rounded()))
                    let step = 0.3
                    let proposed = ranges.map { item in
                        TherapySnapshot.RangeItem(
                            start: item.start,
                            min: roundTo(max(floor, item.min / mgdlPerMmol - step), 0.1) * mgdlPerMmol,
                            max: roundTo(max(floor + 0.2, item.max / mgdlPerMmol - step), 0.1) * mgdlPerMmol
                        )
                    }
                    let newBottom = (proposed.map(\.min).min() ?? 0) / mgdlPerMmol
                    let newTop = (proposed.map(\.max).max() ?? 0) / mgdlPerMmol
                    if newBottom < bottom - 0.05 {
                        let id = "correction-range|\(mmol(bottom))-\(mmol(top))>\(mmol(newBottom))-\(mmol(newTop))"
                        actions[id] = .correctionRange(from: ranges, to: proposed)
                        check.change = InsightBoard.Change(
                            id: id,
                            label: "\(mmol(bottom))–\(mmol(top)) → \(mmol(newBottom))–\(mmol(newTop))",
                            reason: format("He is at 8–10 %1$d %% of the time and under 3.9 only %2$d %%, so Loop can aim a little lower. One step of 0.3 at a time, then three days.", "Insight board: why a lower correction range (1: percent at 8–10)(2: percent low)", Int((upperShare * 100).rounded()), Int((lowShare * 100).rounded())),
                            state: .open, activatedAt: nil, canUndo: false
                        )
                    }
                }
            }
            if let change = input.settingsHistory.last(where: { $0.changed.contains(.correctionRange) && $0.daySet == nil }), now.timeIntervalSince(change.date) < .hours(72) {
                let before = change.before.correctionRange?.first.map { "\(mmol($0.min / mgdlPerMmol))–\(mmol($0.max / mgdlPerMmol))" } ?? "–"
                check.detail = format("Changed %1$@ from %2$@ · judged from %3$@", "Insight board: a range changed recently (1: day)(2: before)(3: day it will be judged from)", dayText(change.date, now: now, calendar: calendar), before, (change.date.addingTimeInterval(.hours(72))).formatted(.dateTime.day().month(.abbreviated)))
                if check.status == .fits {
                    check.status = .new
                    check.statusText = Self.text("New", "Insight board: a setting changed too recently to judge")
                }
            }
            checks.append(check)
        }

        // Safety limit.
        if let limit = input.therapy.suspendThreshold {
            var check = InsightBoard.Check(
                id: "safety-limit",
                title: text("Glucose safety limit", "Insight board: Loop's glucose safety limit"),
                value: mmol(limit / mgdlPerMmol),
                set: nil,
                status: .fits,
                statusText: text("Fits", "Insight board: the setting works"),
                detail: format("%1$d lows with no food or bolus before, on %2$d days", "Insight board: safety limit evidence (1: lows)(2: days)", lows.count, lowDays),
                evidence: nil
            )
            if lowDays >= 3, limit / mgdlPerMmol < 5 {
                check.status = .tooStrong
                check.statusText = text("Too low", "Insight board: a target or limit set too low")
                let proposed = min(5 * mgdlPerMmol, limit + 0.3 * mgdlPerMmol)
                let id = "safety-limit|\(Int(limit))>\(Int(proposed))"
                actions[id] = .suspendThreshold(fromMgdl: limit, toMgdl: proposed)
                check.change = InsightBoard.Change(
                    id: id,
                    label: "\(mmol(limit / mgdlPerMmol)) → \(mmol(proposed / mgdlPerMmol))",
                    reason: format("Low on %d days in two weeks with no food or bolus before: Loop dosed into it.", "Insight board: why a higher safety limit (1: days)", lowDays),
                    state: .open, activatedAt: nil, canUndo: false
                )
            }
            checks.append(check)
        }

        // Pre-meal: a tip where a meal peaks high from a good start.
        if let preMeal = input.therapy.preMealRange {
            var check = InsightBoard.Check(
                id: "pre-meal",
                title: text("Pre-meal range", "Insight board: Loop's pre-meal range"),
                value: "\(mmol(preMeal.min / mgdlPerMmol))–\(mmol(preMeal.max / mgdlPerMmol))",
                set: nil,
                status: .fits,
                statusText: text("Fits", "Insight board: the setting works"),
                detail: text("No meal peaks high from a good start", "Insight board: pre-meal not needed"),
                evidence: nil
            )
            if let peaky = carbRatioWeak.filter({ ($0.medianPeak ?? 0) >= 12 && ($0.medianStart ?? 99) <= 8 }).max(by: { ($0.medianPeak ?? 0) < ($1.medianPeak ?? 0) }) {
                check.status = .tip
                check.statusText = text("Tip", "Insight board: a setting worth using")
                check.detail = format("Turn on 30 min before %1$@: it peaks at %2$@ from %3$@", "Insight board: pre-meal tip (1: meal)(2: median peak)(3: median start)", peaky.name.isEmpty ? hours(peaky.start, peaky.end) : peaky.name.lowercased(), mmol(peaky.medianPeak ?? 0), mmol(peaky.medianStart ?? 0))
            }
            checks.append(check)
        }
        return (checks, actions)
    }

    // MARK: - High watch

    /// How the high watch's doses of the last two weeks went, weighed as a whole. (Until
    /// 9 December 2026 two lows after any of its doses made it "too strong", whatever else had
    /// happened: 3 lows after 49 doses proposed smaller corrections in a week he was above 13 a
    /// third of the time and the family gave four times what it suggested. Julia: «Han trenger
    /// større korreksjoner, ikke mindre».)
    struct WatchDoseRecord: Equatable {
        /// Doses given whose outcome is known.
        var judged: Int
        /// Of those, followed by a reading under 3.9.
        var lows: Int
        /// Suggestions the family answered with clearly more than suggested, with no low after.
        var raised: Int

        /// A pattern and not a coincidence: at least three, and at least one dose in five.
        var lowsArePattern: Bool { lows >= 3 && Double(lows) >= Double(judged) * 0.2 }
        /// Few enough to give more: none, or under one dose in ten.
        var lowsAreRare: Bool { lows == 0 || Double(lows) < Double(judged) * 0.1 }
    }

    static func watchDoseRecord(_ state: EveningWatchState, now: Date) -> WatchDoseRecord {
        let recent = state.actions.filter { $0.date >= now.addingTimeInterval(-.hours(24 * 14)) }
        let judged = recent.filter { $0.state == .given && $0.outcome?.lowest != nil }
        let lows = recent.filter { ($0.outcome?.lowest ?? 99) < 3.9 }
        let raised = recent.filter { $0.kind == .suggestion && $0.state == .given && ($0.givenUnits ?? 0) >= $0.units * 1.5 && ($0.outcome?.lowest ?? 99) >= 3.9 }
        return WatchDoseRecord(judged: max(judged.count, lows.count), lows: lows.count, raised: raised.count)
    }

    static func highWatchCheck(_ input: InsightBoardInput, glucose: Glucose, effective: Effective) -> (checks: [InsightBoard.Check], actions: [String: InsightBoardAction]) {
        let settings = input.highWatch
        let state = input.highWatchState
        let calendar = input.calendar
        let now = input.now
        let learned = state.learnedUnits ?? settings.startUnits
        var check = InsightBoard.Check(
            id: "high-watch",
            title: text("📈 High watch", "Insight board: the high watch"),
            value: format("%1$@ U at 12 · from %2$@", "Insight board: the high watch's dose (1: units)(2: high limit)", units(learned), mmol(settings.highFrom)),
            set: nil,
            status: .fits,
            statusText: text("Fits", "Insight board: the setting works"),
            detail: nil,
            evidence: nil
        )
        guard settings.mode != .off else {
            check.status = .off
            check.statusText = text("Off", "Insight board: a watch that is off")
            return ([check], [:])
        }

        // The last seven evenings in its window.
        let today = calendar.startOfDay(for: now)
        let given = state.actions.filter { $0.state == .given }
        var hard = 0
        var counted = 0
        var lastHard: (date: Date, hours: Double, family: Double, watch: Double)?
        var hardRecently = false
        var perDay: [Date: [Double]] = [:]
        for back in 1...7 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            let start = day.addingTimeInterval(TimeInterval(settings.start * 60))
            var end = day.addingTimeInterval(TimeInterval(settings.end * 60))
            if end <= start { end = end.addingTimeInterval(.hours(24)) }
            guard end <= now else { continue }
            let readings = glucose.between(start, end)
            guard readings.count >= 24 else { continue }
            counted += 1
            let highHours = Double(readings.filter { $0.mgdl >= (settings.highFrom + 2) * mgdlPerMmol }.count) * 5 / 60
            let watchDoses = given.filter { ($0.closedAt ?? $0.date) >= start && ($0.closedAt ?? $0.date) < end }
            let watchUnits = watchDoses.map { $0.givenUnits ?? $0.units }.reduce(0, +)
            let family = input.history.treatments.filter { treatment in
                guard !treatment.isAutomatic, let insulin = treatment.insulin, insulin >= 0.05, treatment.date >= start, treatment.date < end else { return false }
                let withFood = input.history.treatments.contains { ($0.carbs ?? 0) >= 3 && abs($0.date.timeIntervalSince(treatment.date)) <= .minutes(20) }
                let fromWatch = watchDoses.contains { abs(($0.closedAt ?? $0.date).timeIntervalSince(treatment.date)) <= .minutes(3) }
                return !withFood && !fromWatch
            }.compactMap(\.insulin).reduce(0, +)
            perDay[day] = [highHours]
            if highHours >= 1.5, family >= 0.2 {
                hard += 1
                if lastHard == nil { lastHard = (day, highHours, family, watchUnits) }
                if back <= 3 { hardRecently = true }
            }
        }
        let record = watchDoseRecord(state, now: now)
        let lowsAfter = record.lows
        check.evidence = evidence(perDay, now: now, calendar: calendar)
        let late = clock(TimeInterval(settings.lateFrom * 60))
        let lateNote = format("after %@ it gives 60 %%", "Insight board: the high watch's late dose (1: time)", late)
        var actions: [String: InsightBoardAction] = [:]

        // Insulin weaker than set in the middle of its window: its doses are too small the same way.
        let middle = TimeInterval(((settings.start + (settings.end < settings.start ? settings.end + 1440 : settings.end)) / 2 % 1440) * 60)
        let stretch = effective.at(middle, set: nil)
        let weakness = stretch.flatMap { stretch in stretch.effective.map { stretch.setting / $0 } } ?? 1
        if counted >= 3, record.lowsAreRare, hard >= 2 || record.raised >= 2 || (hardRecently && weakness >= 1.2) {
            check.status = .tooWeak
            check.statusText = text("Too kind", "Insight board: the high watch gives too little")
            if let lastHard {
                check.detail = format("%1$@: %2$@ h over %3$@, you gave %4$@ U, the watch %5$@ U · %6$d of %7$d evenings", "Insight board: a hard evening for the high watch (1: day)(2: hours)(3: limit)(4: family units)(5: watch units)(6: evenings)(7: evenings)",
                                      dayText(lastHard.date, now: now, calendar: calendar), factor(lastHard.hours), whole(settings.highFrom + 2), units(lastHard.family), units(lastHard.watch), hard, counted)
            }
            let proposedUnits = min(EveningWatchSettings.startUnitsRange.upperBound, roundTo(learned * min(1.5, max(1.2, weakness)), 0.05))
            if proposedUnits > learned + 0.04 {
                var proposed = settings
                proposed.startUnits = proposedUnits
                let id = "high-watch|\(units(learned))>\(units(proposedUnits))"
                actions[id] = .highWatch(from: settings, to: proposed, forgetLearned: true)
                check.change = InsightBoard.Change(
                    id: id,
                    label: format("bigger corrections (%1$@ → %2$@ U)", "Insight board: the high watch's corrections get bigger (1: dose at 12 now)(2: proposed)", units(learned), units(proposedUnits)),
                    reason: hard >= 2 || record.raised < 2
                        ? format("You had to give more yourselves after it on %1$d of the last %2$d evenings.", "Insight board: why bigger high watch corrections (1: evenings)(2: evenings)", hard, counted)
                        : format("You gave more than it suggested %d times in two weeks, and he did not go low.", "Insight board: why bigger high watch corrections, from the family's own doses (1: times)", record.raised),
                    state: .open, activatedAt: nil, canUndo: false
                )
            }
        } else if record.lowsArePattern, hard < 2, record.raised < 2 {
            check.status = .tooStrong
            check.statusText = text("Too strong", "Insight board: the setting gives too much insulin")
            check.detail = format("Low after %1$d of its %2$d doses in two weeks", "Insight board: lows after the high watch, of all its doses (1: lows)(2: doses)", lowsAfter, record.judged)
            let proposedUnits = max(EveningWatchSettings.startUnitsRange.lowerBound, roundTo(learned * 0.8, 0.05))
            if proposedUnits < learned - 0.04 {
                var proposed = settings
                proposed.startUnits = proposedUnits
                let id = "high-watch|\(units(learned))>\(units(proposedUnits))"
                actions[id] = .highWatch(from: settings, to: proposed, forgetLearned: true)
                check.change = InsightBoard.Change(
                    id: id,
                    label: format("smaller corrections (%1$@ → %2$@ U)", "Insight board: the high watch's corrections get smaller (1: dose at 12 now)(2: proposed)", units(learned), units(proposedUnits)),
                    reason: format("He went under 3.9 after %d of its corrections in the last two weeks.", "Insight board: why smaller high watch corrections (1: count)", lowsAfter),
                    state: .open, activatedAt: nil, canUndo: false
                )
            }
        } else if counted >= 3 {
            check.detail = format("%1$d evenings: hard on %2$d · %3$@", "Insight board: the high watch's last evenings (1: evenings)(2: hard ones)(3: late note)", counted, hard, lateNote)
        } else {
            check.status = .unknown
            check.statusText = text("Too little data", "Insight board: a setting without enough to judge it by")
        }
        return ([check], actions)
    }

    // MARK: - Now

    static func nowPart(_ input: InsightBoardInput, glucose: Glucose, misses: [Miss], effectiveSensitivity: Effective, carbGroups: [MealGroup]) -> InsightBoard.Now? {
        guard let loop = input.loop, let current = loop.glucoseMmol, (loop.glucoseMinutesAgo ?? 99) <= 15 else { return nil }
        let now = input.now
        let calendar = input.calendar
        let seconds = secondsOfDay(now, calendar: calendar)
        let set: InsightDayKind? = input.daySets == nil ? nil : dayKind(of: now, input)
        let therapy = snapshot(input, set: set)
        let sensitivitySetting = therapy.insulinSensitivity.flatMap { value(at: seconds, in: $0) }.map { $0 / mgdlPerMmol } ?? 10
        let sensitivity = effectiveSensitivity.at(seconds, set: set)?.effective ?? sensitivitySetting
        let carbRatio = therapy.carbRatio.flatMap { value(at: seconds, in: $0) } ?? 20
        let iob = max(0, loop.insulinOnBoardUnits ?? 0)
        let cob = max(0, loop.carbsOnBoardGrams ?? 0)
        let change15 = loop.change15MinMmol ?? 0

        // The graph.
        var past = glucose.between(now.addingTimeInterval(-.hours(3)), now.addingTimeInterval(-.minutes(55)))
            .filter { Int($0.date.timeIntervalSince1970 / 300) % 2 == 0 }
            .map { InsightBoard.Point(minutes: Int($0.date.timeIntervalSince(now) / 60), mmol: GlucoseInsight.round1($0.mgdl / mgdlPerMmol)) }
        past += loop.lastHour.map { InsightBoard.Point(minutes: $0.minutes, mmol: $0.mmol) }
        let forecast = [InsightBoard.Point(minutes: 0, mmol: current)] + loop.forecast.map { InsightBoard.Point(minutes: $0.minutes, mmol: $0.mmol) }
        // Food and doses by hand, those within 30 minutes of each other as one.
        var markers: [InsightBoard.Marker] = []
        var sums: [(kind: InsightBoard.Marker.Kind, minutes: Int, amount: Double, emoji: String)] = []
        for treatment in input.history.treatments.filter({ $0.date >= now.addingTimeInterval(-.hours(3)) && $0.date <= now }).sorted(by: { $0.date < $1.date }) {
            let minutes = Int(treatment.date.timeIntervalSince(now) / 60)
            var kind: InsightBoard.Marker.Kind
            var amount: Double
            var emoji = ""
            if let carbs = treatment.carbs, carbs >= 3 {
                kind = .carbs
                amount = carbs
                emoji = treatment.foodType.flatMap { $0.first.map(String.init) }.flatMap { $0.unicodeScalars.first?.properties.isEmojiPresentation == true ? $0 : nil } ?? "🍽"
            } else if let insulin = treatment.insulin, !treatment.isAutomatic, insulin >= 0.05 {
                kind = .bolus
                amount = insulin
            } else {
                continue
            }
            if let index = sums.lastIndex(where: { $0.kind == kind }), minutes - sums[index].minutes <= 30 {
                sums[index].amount += amount
            } else {
                sums.append((kind, minutes, amount, emoji))
            }
        }
        for sum in sums {
            let label = sum.kind == .carbs ? "\(sum.emoji) \(whole(sum.amount)) g" : "▲ \(units(sum.amount))"
            markers.append(InsightBoard.Marker(kind: sum.kind, minutes: sum.minutes, label: label))
        }

        // Times like now.
        let situation = InsightSituation(mmol: current, change15: change15, insulinOnBoard: iob, carbsOnBoard: cob, minuteOfDay: Int(seconds / 60))
        let similar = InsightMoments.similar(to: situation, in: input.moments, before: now)
        let afters = similar.without.compactMap(\.after2h).sorted()
        var band: InsightBoard.Band?
        if afters.count >= 4 {
            band = InsightBoard.Band(minutes: 120, low: afters[afters.count / 4], high: afters[(afters.count * 3) / 4], median: GlucoseInsight.median(afters) ?? 0, count: afters.count)
        }

        // How Loop has missed at this time of day, in the same situation with or without food.
        let withFood = cob >= 5 || input.history.treatments.contains { ($0.carbs ?? 0) >= 3 && $0.date >= now.addingTimeInterval(-.hours(3)) && $0.date <= now }
        let recentMisses = misses.filter { miss in
            guard miss.date >= now.addingTimeInterval(-.hours(24 * Double(days))), miss.carbsBefore == withFood else { return false }
            let distance = abs(secondsOfDay(miss.date, calendar: calendar) - seconds)
            return min(distance, 86400 - distance) <= 90 * 60
        }.compactMap(\.miss120)
        let typicalMiss = recentMisses.count >= 6 ? GlucoseInsight.median(recentMisses) : nil
        let loopIn2h = loop.forecast.first { $0.minutes == 120 }?.mmol ?? loop.forecast.last?.mmol
        let expected = loopIn2h.map { $0 + (typicalMiss ?? 0) }

        // Insulin on board against what the food on board needs, in two plain sentences (Julia,
        // 4 December 2026, of the two bars: "Skjønner heller ikke «maten trenger» diagrammet").
        let carbsNeed = cob / max(carbRatio, 1)
        let surplus = iob - carbsNeed
        var balance: InsightBoard.Balance?
        if iob >= 0.05, cob < 3 {
            // No food left: every unit on board is there to bring him down. A number in mmol/L
            // would read as a promise, while Loop's forecast also counts what pushes him up.
            balance = InsightBoard.Balance(
                insulinUnits: (iob * 100).rounded() / 100,
                carbsNeedUnits: 0,
                text: format("Active insulin %@ U, and no food left to take up: all of it works to bring him down.", "Insight board: insulin on board and no carbs (1: units)", units(iob)),
                tone: current < 6 ? .low : .good
            )
        } else if iob >= 0.05 || cob >= 3 {
            var text = format("Active insulin %1$@ U. Active carbs %2$@ g, which need about %3$@ U.", "Insight board: insulin and carbs on board (1: units)(2: grams)(3: units the carbs need)", units(iob), whole(cob), units(carbsNeed))
            let tone: InsightBoard.Tone
            let effect = abs(surplus) * sensitivity
            if surplus >= 0.05 {
                text += " " + (effect >= 0.5
                    ? format("That is %1$@ U more than the food needs, which can take him about %2$@ lower.", "Insight board: insulin beyond the food on board (1: units)(2: mmol/L)", units(surplus), mmol(effect))
                    : format("That is %@ U more than the food needs, too little to matter.", "Insight board: a little insulin beyond the food (1: units)", units(surplus)))
                tone = current < 6 && effect >= 0.5 ? .low : .good
            } else if surplus <= -0.05 {
                text += " " + format("That is %1$@ U too little for the food, which can take him about %2$@ higher.", "Insight board: insulin short of the food on board (1: units)(2: mmol/L)", units(-surplus), mmol(effect))
                tone = effect >= 1 ? .watch : .good
            } else {
                text += " " + Self.text("The insulin covers the food.", "Insight board: insulin matches food on board")
                tone = .good
            }
            balance = InsightBoard.Balance(insulinUnits: (iob * 100).rounded() / 100, carbsNeedUnits: (carbsNeed * 100).rounded() / 100, text: text, tone: tone)
        }

        // What drives it.
        var drivers: [InsightBoard.Driver] = []
        let recentCarbs = input.history.treatments.filter { ($0.carbs ?? 0) >= 3 && $0.date >= now.addingTimeInterval(-.hours(3)) && $0.date <= now }.sorted { $0.date < $1.date }
        if let last = recentCarbs.last {
            // The meal: entries no more than 40 minutes apart, back from the last one.
            var start = last
            for entry in recentCarbs.reversed() where start.date.timeIntervalSince(entry.date) <= .minutes(40) { start = entry }
            let meal = start
            let grams = recentCarbs.filter { $0.date >= meal.date && $0.date <= last.date }.compactMap(\.carbs).reduce(0, +)
            let bolus = input.history.treatments.filter { !$0.isAutomatic && ($0.insulin ?? 0) > 0 && $0.date >= meal.date.addingTimeInterval(-.minutes(40)) && $0.date <= now }.compactMap(\.insulin).reduce(0, +)
            let mealSeconds = secondsOfDay(meal.date, calendar: calendar)
            let group = carbGroups.first { $0.start <= mealSeconds && mealSeconds < $0.end && ($0.set == nil || $0.set == set) }
            let emoji = meal.foodType.flatMap { $0.first.map(String.init) } ?? "🍽"
            // Whole sentences, no g/U (Julia, 4 December 2026: "DEt må være veldig praktisk og
            // enkelt forklart").
            let text = bolus >= 0.05
                ? format("Ate %1$@ g at %2$@ and got %3$@ U.", "Insight board: the last meal and its bolus (1: grams)(2: time)(3: units)", whole(grams), clock(mealSeconds), units(bolus))
                : format("Ate %1$@ g at %2$@, with no bolus.", "Insight board: the last meal without a bolus (1: grams)(2: time)", whole(grams), clock(mealSeconds))
            drivers.append(InsightBoard.Driver(symbol: emoji, symbolIsSystem: false, text: text, tone: .neutral))
            if let group, let need = group.needed, group.status == .tooWeak || group.status == .varies, bolus > 0, grams / need > bolus * 1.1 {
                drivers.append(InsightBoard.Driver(
                    symbol: "exclamationmark.triangle.fill",
                    symbolIsSystem: true,
                    text: format("Meals at this time have needed more insulin than set: %1$@ g has needed about %2$@ U.", "Insight board: what the meal usually needs (1: grams)(2: units)", whole(grams), units(roundTo(grams / need, 0.05))),
                    tone: .watch
                ))
            }
        } else if change15 >= 0.3 {
            drivers.append(InsightBoard.Driver(symbol: "arrow.up.right", symbolIsSystem: true, text: text("He is rising without having eaten.", "Insight board: glucose rises with no carbs eaten"), tone: .watch))
        }
        if let stretch = effectiveSensitivity.at(seconds, set: set), let effective = stretch.effective, effective < stretch.setting * 0.8 {
            let share = Int((effective / stretch.setting * 100).rounded())
            drivers.append(InsightBoard.Driver(symbol: "drop.fill", symbolIsSystem: true, text: format("At this time of day the insulin only does about %d %% of what Loop counts on.", "Insight board: insulin weaker than set at this time (1: percent)", share), tone: .watch))
        }
        if let site = input.history.lastSiteChange, now.timeIntervalSince(site) >= .hours(60), current >= 10 {
            drivers.append(InsightBoard.Driver(symbol: "◉", symbolIsSystem: false, text: format("The pod is %d hours old. An old pod often works less well.", "Insight board: pod age (1: hours)", Int(now.timeIntervalSince(site) / 3600)), tone: .watch))
        }

        // Headline and what to do.
        let checkAt = Date(timeIntervalSince1970: (now.addingTimeInterval(.minutes(40)).timeIntervalSince1970 / 300).rounded() * 300)
        let checkClock = clock(secondsOfDay(checkAt, calendar: calendar))
        let lowest = loop.lowestForecastMmol ?? current
        var headline: String
        var tone: InsightBoard.Tone
        var action: String
        var actionTone: InsightBoard.Tone = .neutral
        let sensitivityPerGram = sensitivity / max(carbRatio, 1)
        func grams(to target: Double, from value: Double) -> Int {
            Int(min(12, max(3, ((target - value) / max(sensitivityPerGram, 0.1)).rounded())))
        }
        if current < 3.9 {
            headline = text("Low", "Insight board: glucose is low")
            tone = .bad
            action = format("Give %d g fast carbs and check again in 15 minutes.", "Insight board: what to do when low (1: grams)", grams(to: 5.5, from: current))
            actionTone = .bad
        } else if lowest < 3.9 || (change15 <= -0.8 && current < 6.5) {
            headline = text("Heading low", "Insight board: glucose is heading low")
            tone = .watch
            if lowest < 3.5 {
                action = format("Give %d g fast carbs now.", "Insight board: what to do when heading low (1: grams)", grams(to: 5, from: lowest))
                actionTone = .bad
            } else {
                action = format("Loop holds insulin back. Check again at %@.", "Insight board: heading low but Loop handles it (1: time)", checkClock)
                actionTone = .watch
            }
        } else if current >= 10 {
            if let expected, expected >= 10, (band?.median ?? expected) >= 9.5 {
                headline = text("High, and staying high", "Insight board: high and not coming down")
                tone = .bad
                let correction = min(1, max(0.05, roundTo((expected - 7.5) / max(sensitivity, 1), 0.05)))
                var line = format("A correction of about %@ U.", "Insight board: suggested correction (1: units)", units(correction))
                if let units = loop.loopRecommendedBolusUnits, units >= 0.05 {
                    line += " " + format("Loop recommends %@ U.", "Insight board: Loop's recommendation (1: units)", Self.units(units))
                }
                if let typicalMiss, typicalMiss >= 0.8 {
                    line += " " + text("Loop counts on more from the insulin than it does now.", "Insight board: why more than Loop recommends")
                }
                action = line
                actionTone = .watch
            } else {
                headline = text("High, but on its way down", "Insight board: high but coming down")
                tone = .watch
                action = format("No extra insulin now: expected ~%1$@ in 2 h. Check again at %2$@.", "Insight board: high but coming down (1: mmol/L)(2: time)", mmol(expected ?? current), checkClock)
            }
        } else if let expected, expected >= 11 {
            headline = change15 >= 0.3 ? text("Rising", "Insight board: glucose rising") : text("In range, but heading high", "Insight board: in range now, high later")
            tone = .watch
            action = format("Keep an eye on it: expected ~%1$@ in 2 h. Check again at %2$@.", "Insight board: rising (1: mmol/L)(2: time)", mmol(expected), checkClock)
            actionTone = .watch
        } else if change15 >= 0.3, let loopIn2h, loopIn2h < current {
            headline = text("Rising, but on its way down", "Insight board: rising now, forecast down")
            tone = .good
            action = text("Nothing to do.", "Insight board: nothing to do")
        } else {
            headline = text("In range", "Insight board: glucose in range")
            tone = .good
            action = text("Nothing to do.", "Insight board: nothing to do")
        }

        // The hours behind now: a long high or repeated lows. Its advice is what to do, so the two
        // never say different things.
        let span = span(input, glucose: glucose, misses: misses, loop: loop, current: current, sensitivitySetting: sensitivitySetting)
        if let span, current >= 3.9, lowest >= 3.9 {
            action = span.advice
            actionTone = span.tone == .low ? .watch : span.tone
            if span.tone == .bad, current >= 10 {
                headline = span.headline
                tone = .bad
            }
        }

        var expectation = mmol(current)
        if let loopIn2h {
            expectation += " → " + format("Loop expects %@ in 2 h", "Insight board: Loop's forecast in two hours (1: mmol/L)", mmol(loopIn2h))
        }
        if let typicalMiss, abs(typicalMiss) >= 0.5, let expected {
            expectation += " · " + format("with its usual miss ~%@", "Insight board: Loop's forecast with its usual miss (1: mmol/L)", mmol(expected))
        }
        if let band {
            expectation += " · " + format("similar times ended %1$@–%2$@", "Insight board: where similar moments ended (1: low)(2: high)", mmol(band.low), mmol(band.high))
        }

        // The same in plain words: one number to go by, and why (Julia, 4 December 2026, of
        // "12,6 → loop venter 6,3 om 2 t · med vanlig bom 7,4 · lignende ganger endte 9,0–13":
        // "gir ingen form for kjapp oversikt").
        var outlook: String?
        var explanation: [String] = []
        if let loopIn2h {
            let best = expected ?? loopIn2h
            outlook = format("In 2 hours: about %@", "Insight board: where glucose is heading (1: mmol/L)", mmol(best))
            if let typicalMiss, abs(typicalMiss) >= 0.5 {
                explanation.append(typicalMiss > 0
                    ? format("Loop counts on %1$@. At this time of day he has ended about %2$@ higher than Loop counted on, the last two weeks.", "Insight board: Loop's forecast and its usual miss upwards (1: mmol/L)(2: mmol/L)", mmol(loopIn2h), mmol(typicalMiss))
                    : format("Loop counts on %1$@. At this time of day he has ended about %2$@ lower than Loop counted on, the last two weeks.", "Insight board: Loop's forecast and its usual miss downwards (1: mmol/L)(2: mmol/L)", mmol(loopIn2h), mmol(-typicalMiss)))
            } else if typicalMiss != nil {
                explanation.append(text("That is what Loop counts on, and Loop has been right at this time of day the last two weeks.", "Insight board: Loop's forecast has been right here"))
            } else {
                explanation.append(text("That is what Loop counts on.", "Insight board: the outlook is Loop's forecast"))
            }
        }
        if let band {
            explanation.append(format("The %1$d times he was about like now in the last four weeks, he ended between %2$@ and %3$@ two hours later.", "Insight board: where similar moments ended (1: count)(2: low)(3: high)", band.count, mmol(band.low), mmol(band.high)))
        }

        return InsightBoard.Now(
            date: now,
            mmol: current,
            change15: loop.change15MinMmol,
            headline: headline,
            tone: tone,
            past: past,
            forecast: forecast,
            similar: band,
            markers: markers,
            expectation: expectation,
            outlook: outlook,
            explanation: explanation.isEmpty ? nil : explanation,
            drivers: Array(drivers.prefix(4)),
            balance: balance,
            action: action,
            actionTone: actionTone,
            span: span
        )
    }

    // MARK: - The last hours as a whole

    /// High for hours and not coming down, or low again and again: the hours behind now, so the
    /// insight does not only look at the moment (Julia, 6 December 2026: "Hvis han har lagt høyt i
    /// flere timer og ikke går ned må en analysere det og hva som bør gjøres").
    static func span(_ input: InsightBoardInput, glucose: Glucose, misses: [Miss], loop: LoopNow, current: Double, sensitivitySetting: Double) -> InsightBoard.Span? {
        let now = input.now
        let calendar = input.calendar
        let readings = glucose.between(now.addingTimeInterval(-.hours(10)), now.addingTimeInterval(.minutes(1)))
            .map { (date: $0.date, mmol: $0.mgdl / mgdlPerMmol) }
        guard readings.count >= 12 else { return nil }
        let treatments = input.history.treatments
        func time(_ date: Date) -> String { clock(secondsOfDay(date, calendar: calendar)) }

        if current >= 10 {
            // Back from now while over 10, letting him be under for at most 20 minutes.
            var start = now
            var lastHigh = now
            for reading in readings.reversed() {
                if reading.mmol >= 10 {
                    start = reading.date
                    lastHigh = reading.date
                } else if lastHigh.timeIntervalSince(reading.date) > .minutes(20) {
                    break
                }
            }
            let duration = now.timeIntervalSince(start)
            guard duration >= .hours(2) else { return nil }
            let inSpan = readings.filter { $0.date >= start }
            let peak = inSpan.map(\.mmol).max() ?? current
            let hourAgo = glucose.mmol(at: now.addingTimeInterval(-.hours(1)))
            let change60 = hourAgo.map { current - $0 }
            let loopIn2h = loop.forecast.first { $0.minutes == 120 }?.mmol ?? loop.forecast.last?.mmol
            let falling = (change60 ?? 0) <= -1 && (loopIn2h ?? current) <= current - 1

            let manual = treatments.filter { !$0.isAutomatic && ($0.insulin ?? 0) >= 0.05 && $0.date >= start.addingTimeInterval(-.minutes(30)) && $0.date <= now }
            let manualUnits = manual.compactMap(\.insulin).reduce(0, +)
            let automaticUnits = treatments.filter { $0.isAutomatic && $0.date >= start && $0.date <= now }.compactMap(\.insulin).reduce(0, +)
            let carbs = treatments.filter { ($0.carbs ?? 0) >= 3 && $0.date >= start.addingTimeInterval(-.hours(2)) && $0.date <= now }
            let grams = carbs.compactMap(\.carbs).reduce(0, +)
            // How Loop's forecasts in the stretch turned out an hour later.
            let spanMisses = misses.filter { $0.date >= start && $0.date <= now.addingTimeInterval(-.hours(1)) }.compactMap(\.miss60)
            let missMedian = spanMisses.count >= 2 ? GlucoseInsight.median(spanMisses) : nil
            let siteAge = input.history.lastSiteChange.map { now.timeIntervalSince($0) }

            let hoursText = duration >= .hours(1)
                ? format("%1$d h %2$d min", "Insight board: a duration (1: hours)(2: minutes)", Int(duration / 3600), Int(duration.truncatingRemainder(dividingBy: 3600) / 60))
                : format("%d min", "Insight board: a duration in minutes (1: minutes)", Int(duration / 60))
            let headline = falling
                ? format("High for %@, now on its way down", "Insight board: high for a long time but falling now (1: duration)", hoursText)
                : format("High for %@ and not coming down", "Insight board: high for a long time and not falling (1: duration)", hoursText)

            var lines: [String] = []
            lines.append(format("Over 10 since %1$@, highest %2$@.", "Insight board: when a long high started and its peak (1: time)(2: mmol/L)", time(start), mmol(peak)))
            if let change60 {
                lines.append(abs(change60) < 0.5
                    ? text("The last hour he has stayed about the same.", "Insight board: a long high, flat the last hour")
                    : change60 > 0
                        ? format("The last hour he has risen %@.", "Insight board: a long high, rising the last hour (1: mmol/L)", mmol(change60))
                        : format("The last hour he has fallen %@.", "Insight board: a long high, falling the last hour (1: mmol/L)", mmol(-change60)))
            }
            lines.append(manualUnits >= 0.05
                ? format("Since then %1$@ U have been given by hand and %2$@ U by Loop.", "Insight board: insulin during a long high (1: units by hand)(2: units by Loop)", units(manualUnits), units(automaticUnits))
                : format("No insulin has been given by hand since then; Loop has given %@ U.", "Insight board: no correction during a long high (1: units by Loop)", units(automaticUnits)))
            if grams >= 3 {
                lines.append(format("He has eaten %1$@ g since %2$@.", "Insight board: carbs during a long high (1: grams)(2: time)", whole(grams), time(start.addingTimeInterval(-.hours(2)))))
            }
            if let missMedian, missMedian >= 1 {
                lines.append(format("An hour on he has been about %@ higher than Loop counted on: the insulin does less than Loop expects right now.", "Insight board: Loop's forecast missing high during a long high (1: mmol/L)", mmol(missMedian)))
            }
            if let siteAge, siteAge >= .hours(60) {
                lines.append(format("The pod is %d hours old.", "Insight board: the pod's age during a long high (1: hours)", Int(siteAge / 3600)))
            } else if let site = input.history.lastSiteChange, site >= start.addingTimeInterval(-.hours(1)) {
                lines.append(format("New pod at %@: a new cannula sometimes takes a while to work.", "Insight board: a new pod during a long high (1: time)", time(site)))
            }
            if let iob = loop.insulinOnBoardUnits, iob >= 0.05 {
                lines.append(format("Active insulin now: %@ U.", "Insight board: insulin on board during a long high (1: units)", units(iob)))
            }

            // What to do.
            let given = manualUnits + automaticUnits
            let enoughForLoop = given * sensitivitySetting >= max(1, peak - 6.5)
            let advice: String
            let tone: InsightBoard.Tone
            if falling {
                advice = text("He is on his way down. Keep an eye on it; more insulin now may take him low later.", "Insight board: a long high that is falling now")
                tone = .watch
            } else if enoughForLoop, (missMedian ?? 0) >= 1 || manualUnits >= 0.3 {
                advice = text("The insulin is working much less than Loop counts on. Check the pod and the cannula (wet, bent, red), and measure ketones. If a correction has not helped within an hour, change the pod.", "Insight board: a long high where the insulin does not work")
                tone = .bad
            } else if manualUnits < 0.05 {
                if let recommended = loop.loopRecommendedBolusUnits, recommended >= 0.05 {
                    advice = format("No correction has been given. Loop recommends %@ U now; consider giving it.", "Insight board: a long high with no correction, Loop recommends (1: units)", units(recommended))
                } else {
                    advice = text("No correction has been given, and Loop recommends nothing because of the insulin already active. Check again in 30 minutes; if he is still not coming down, give a small correction.", "Insight board: a long high, no correction, Loop recommends nothing")
                }
                tone = duration >= .hours(3) ? .bad : .watch
            } else {
                var line = format("%@ U by hand has not brought him down.", "Insight board: a long high after a correction (1: units)", units(manualUnits))
                if let recommended = loop.loopRecommendedBolusUnits, recommended >= 0.05 {
                    line += " " + format("Loop recommends %@ U more.", "Insight board: Loop recommends more during a long high (1: units)", units(recommended))
                }
                line += " " + text("Check the pod if the next correction does not bite either.", "Insight board: check the pod during a long high")
                advice = line
                tone = .bad
            }
            return InsightBoard.Span(headline: headline, tone: tone, lines: lines, advice: advice)
        }

        // Low again and again in the last six hours.
        let lastSix = glucose.between(now.addingTimeInterval(-.hours(6)), now.addingTimeInterval(.minutes(1)))
        let lowStarts = GlucoseInsight.lowEpisodeStarts(lastSix)
        if lowStarts.count >= 2 {
            let lowest = lastSix.map { $0.mgdl / mgdlPerMmol }.min() ?? current
            let manualUnits = treatments.filter { !$0.isAutomatic && ($0.insulin ?? 0) >= 0.05 && $0.date >= now.addingTimeInterval(-.hours(6)) }.compactMap(\.insulin).reduce(0, +)
            var lines = [format("Low at %1$@, lowest %2$@.", "Insight board: when he was low lately (1: times)(2: lowest)", lowStarts.map(time).joined(separator: ", "), mmol(lowest))]
            if manualUnits >= 0.05 {
                lines.append(format("%@ U given by hand in these six hours.", "Insight board: insulin by hand during repeated lows (1: units)", units(manualUnits)))
            }
            return InsightBoard.Span(
                headline: format("Low %d times in six hours", "Insight board: repeated lows lately (1: count)", lowStarts.count),
                tone: .low,
                lines: lines,
                advice: text("He needs less insulin than set today. Consider a higher temporary target for the rest of the day, and smaller corrections.", "Insight board: what to do about repeated lows")
            )
        }
        return nil
    }

    // MARK: - The other settings

    /// Maximum bolus, maximum basal rate, the insulin model and the daytime basal: every setting
    /// gets a line, with what the last two weeks say about it.
    static func moreChecks(_ input: InsightBoardInput, glucose: Glucose, misses: [Miss]) -> (checks: [InsightBoard.Check], actions: [String: InsightBoardAction]) {
        let now = input.now
        let calendar = input.calendar
        let since = now.addingTimeInterval(-.hours(24 * Double(days)))
        let therapy = input.therapy
        var checks: [InsightBoard.Check] = []
        let fits = text("Fits", "Insight board: the setting works")

        // Maximum bolus.
        if let maximumBolus = therapy.maximumBolus {
            let boluses = input.history.treatments.filter { !$0.isAutomatic && $0.date >= since }.compactMap(\.insulin).filter { $0 >= 0.05 }
            let largest = boluses.max() ?? 0
            let atMaximum = boluses.filter { $0 >= maximumBolus - 0.025 }.count
            var check = InsightBoard.Check(
                id: "maximum-bolus",
                title: text("Maximum bolus", "Insight board: Loop's maximum bolus"),
                value: format("%@ U", "Insight board: units (1: units)", units(maximumBolus)),
                set: nil, status: .fits, statusText: fits,
                detail: format("Largest bolus in two weeks: %@ U", "Insight board: the largest bolus (1: units)", units(largest)),
                evidence: nil
            )
            if atMaximum >= 2 {
                check.status = .tip
                check.statusText = text("Reached", "Insight board: a limit that has been reached")
                check.detail = format("Reached on %d boluses: those meals may have got less than they needed.", "Insight board: boluses at the maximum (1: count)", atMaximum)
            } else if !boluses.isEmpty, largest < maximumBolus * 0.35, maximumBolus >= 2 {
                check.status = .tip
                check.statusText = text("High", "Insight board: a limit set high")
                check.detail = format("The largest bolus was %1$@ U. A maximum nearer %2$@ U guards against a typing error.", "Insight board: maximum bolus far above what is given (1: largest)(2: suggested)", units(largest), units(roundTo(max(largest * 1.5, 1), 0.5)))
            }
            checks.append(check)
        }

        // Maximum basal rate, against the highest scheduled basal rate.
        let basalValues = ([therapy] + (input.daySets.map { Array($0.values) } ?? [])).flatMap { ($0.basalRate ?? []).map(\.value) }
        if let maximumBasal = therapy.maximumBasalRate, let highest = basalValues.max(), highest > 0 {
            let ratio = maximumBasal / highest
            var check = InsightBoard.Check(
                id: "maximum-basal",
                title: text("Maximum basal rate", "Insight board: Loop's maximum basal rate"),
                value: format("%@ U/h", "Insight board: basal rate (1: units per hour)", units(maximumBasal)),
                set: nil, status: .fits, statusText: fits,
                detail: format("%1$@ × the highest basal rate (%2$@ U/h)", "Insight board: maximum basal against the schedule (1: factor)(2: highest basal)", factor(ratio), units(highest)),
                evidence: nil
            )
            if ratio < 2.5 {
                check.status = .tooWeak
                check.statusText = text("Low", "Insight board: a limit set low")
                check.detail = format("Only %1$@ × the highest basal rate: in a long high Loop can't give much more. Usually 3–4 ×, about %2$@ U/h.", "Insight board: maximum basal low (1: factor)(2: suggested)", factor(ratio), units(roundTo(highest * 3.5, 0.05)))
            } else if ratio > 6 {
                check.status = .tip
                check.statusText = text("High", "Insight board: a limit set high")
                check.detail = format("%1$@ × the highest basal rate. Usually 3–4 ×, about %2$@ U/h.", "Insight board: maximum basal high (1: factor)(2: suggested)", factor(ratio), units(roundTo(highest * 4, 0.05)))
            }
            checks.append(check)
        }

        // The insulin model: how corrections land after one hour against after two.
        if let model = therapy.insulinModel {
            var ratio60: [Double] = []
            var ratio120: [Double] = []
            var last: Date?
            for miss in misses where miss.date >= since && !miss.carbsAround && miss.start >= 9 {
                guard let forecast60 = miss.forecastDrop60, forecast60 >= 0.5, let drop60 = miss.drop60,
                      let forecast120 = miss.forecastDrop120, forecast120 >= 1, let drop120 = miss.drop120 else { continue }
                if let last, miss.date.timeIntervalSince(last) < .minutes(45) { continue }
                last = miss.date
                ratio60.append(max(-0.5, min(2.5, drop60 / forecast60)))
                ratio120.append(max(-0.5, min(2.5, drop120 / forecast120)))
            }
            var check = InsightBoard.Check(
                id: "insulin-model",
                title: text("Insulin model", "Insight board: Loop's insulin model"),
                value: modelName(model),
                set: nil, status: .unknown,
                statusText: text("Too little data", "Insight board: a setting without enough to judge it by"),
                detail: format("%d corrections without food in two weeks", "Insight board: corrections to judge the insulin model by (1: count)", ratio60.count),
                evidence: nil
            )
            if ratio60.count >= 8, let early = GlucoseInsight.median(ratio60), let later = GlucoseInsight.median(ratio120) {
                let earlyPercent = Int((early * 100).rounded())
                let laterPercent = Int((later * 100).rounded())
                check.detail = format("After 1 h he has come down %1$d %% of what Loop expects, after 2 h %2$d %%.", "Insight board: how corrections land over time (1: percent at one hour)(2: percent at two hours)", earlyPercent, laterPercent)
                if early < 0.6, later >= 0.85 {
                    check.status = .tip
                    check.statusText = text("Slower than set", "Insight board: insulin starts later than the model")
                    check.detail = (check.detail ?? "") + " " + text("The insulin starts later than the model; corrections catch up later.", "Insight board: insulin slower than the model")
                } else if early >= 1.3, later >= 1.1 {
                    check.status = .tip
                    check.statusText = text("Faster than set", "Insight board: insulin works sooner than the model")
                } else {
                    check.status = .fits
                    check.statusText = fits
                    if early < 0.7, later < 0.7 {
                        check.detail = (check.detail ?? "") + " " + text("Both are low, and about alike: the timing fits, it is the sensitivity that is too weak.", "Insight board: insulin model fits, sensitivity weak")
                    }
                }
            }
            checks.append(check)
        }

        // Daytime basal: quiet hours with no food from three hours before to two after, where
        // Loop expected him to stay about level.
        var perDay: [Date: [Double]] = [:]
        for miss in misses where miss.date >= since && !miss.carbsAround && miss.start >= 4.5 && miss.start <= 10 {
            let hour = calendar.component(.hour, from: miss.date)
            guard (6..<21).contains(hour), let forecast = miss.forecastDrop120, abs(forecast) < 0.8, let drop = miss.drop120 else { continue }
            perDay[calendar.startOfDay(for: miss.date), default: []].append(-drop)
        }
        let dayValues = therapy.basalRate.map { stretches($0).filter { $0.end > 6 * 3600 && $0.start < 21 * 3600 }.map { units($0.value) } } ?? []
        var basal = InsightBoard.Check(
            id: "basal-day",
            title: text("Basal by day 06–21", "Insight board: the basal rate in the daytime"),
            value: format("%@ U/h", "Insight board: basal rate (1: units per hour)", dayValues.joined(separator: " / ")),
            set: nil, status: .unknown,
            statusText: text("Too little data", "Insight board: a setting without enough to judge it by"),
            detail: text("Few quiet hours without food in the daytime", "Insight board: too few quiet daytime hours"),
            evidence: evidence(perDay, now: now, calendar: calendar)
        )
        let daySeen = perDay.count
        let rising = perDay.values.filter { (GlucoseInsight.median($0) ?? 0) >= 1 }.count
        let falling = perDay.values.filter { (GlucoseInsight.median($0) ?? 0) <= -1 }.count
        if daySeen >= 4 {
            basal.detail = format("Quiet daytime hours on %1$d days: rose on %2$d, fell on %3$d", "Insight board: daytime basal evidence (1: days)(2: rising)(3: falling)", daySeen, rising, falling)
            if rising * 2 >= daySeen {
                basal.status = .tooWeak
                basal.statusText = text("Too weak", "Insight board: the setting gives too little insulin")
            } else if falling * 2 >= daySeen {
                basal.status = .tooStrong
                basal.statusText = text("Too strong", "Insight board: the setting gives too much insulin")
            } else {
                basal.status = .fits
                basal.statusText = fits
            }
        }
        checks.append(basal)

        if therapy.closedLoop == false {
            checks.append(InsightBoard.Check(
                id: "closed-loop",
                title: text("Closed loop", "Insight board: whether Loop doses by itself"),
                value: text("Off", "Insight board: a watch that is off"),
                set: nil, status: .tooWeak,
                statusText: text("Off", "Insight board: a watch that is off"),
                detail: text("Loop does not dose by itself now.", "Insight board: closed loop off"),
                evidence: nil
            ))
        }
        return (checks, [:])
    }

    static func modelName(_ raw: String) -> String {
        switch raw {
        case "rapidActingChild": return text("Rapid-acting, child", "Insight board: insulin model")
        case "rapidActingAdult": return text("Rapid-acting, adult", "Insight board: insulin model")
        case "fiasp": return "Fiasp"
        case "lyumjev": return "Lyumjev"
        case "afrezza": return "Afrezza"
        default: return raw
        }
    }

    // MARK: - The high watch's other settings

    /// Its limit, its caps and its hours, from what it decided over the last three evenings and
    /// the highs of the last week.
    static func highWatchSettingChecks(_ input: InsightBoardInput, glucose: Glucose) -> (checks: [InsightBoard.Check], actions: [String: InsightBoardAction]) {
        let settings = input.highWatch
        guard settings.mode != .off else { return ([], [:]) }
        let state = input.highWatchState
        let now = input.now
        let calendar = input.calendar
        var checks: [InsightBoard.Check] = []
        var actions: [String: InsightBoardAction] = [:]
        let fits = text("Fits", "Insight board: the setting works")
        let recent = state.decisions.filter { now.timeIntervalSince($0.date) <= .hours(72) }
        func evenings(_ kinds: Set<EveningWatchDecision.Kind>, from glucose: Double) -> Int {
            Set(recent.filter { kinds.contains($0.kind) && ($0.glucose ?? 0) >= glucose }.map { calendar.startOfDay(for: $0.date.addingTimeInterval(-.hours(6))) }).count
        }
        let record = watchDoseRecord(state, now: now)
        let lowsAfter = record.lows
        func change(_ id: String, _ label: String, _ reason: String, to proposed: EveningWatchSettings) -> InsightBoard.Change {
            actions[id] = .highWatch(from: settings, to: proposed, forgetLearned: false)
            return InsightBoard.Change(id: id, label: label, reason: reason, state: .open, activatedAt: nil, canUndo: false)
        }

        // Its limit: over 10, left alone because he was under it.
        let belowLimit = evenings([.belowLimit, .notRising], from: 10.5)
        var limit = InsightBoard.Check(
            id: "high-watch-limit",
            title: text("📈 High watch: limits", "Insight board: the high watch's glucose limits"),
            value: format("high %1$@ · rising %2$@", "Insight board: the high watch's limits (1: high)(2: rising)", mmol(settings.highFrom), mmol(settings.risingFrom)),
            set: nil, status: .fits, statusText: fits,
            detail: format("Left him alone over 10.5 on %d of the last 3 evenings because he was under its limits", "Insight board: evenings the high watch let pass (1: evenings)", belowLimit),
            evidence: nil
        )
        if belowLimit >= 2, record.lowsAreRare, settings.highFrom - 1 >= EveningWatchSettings.highRange.lowerBound {
            limit.status = .tooWeak
            limit.statusText = text("Too high", "Insight board: a limit set too high")
            var proposed = settings
            proposed.highFrom = settings.highFrom - 1
            limit.change = change(
                "high-watch-limit|\(mmol(settings.highFrom))>\(mmol(proposed.highFrom))",
                format("high %1$@ → %2$@", "Insight board: a new high watch limit (1: from)(2: to)", mmol(settings.highFrom), mmol(proposed.highFrom)),
                format("It saw him over 10.5 on %1$d of the last 3 evenings and did nothing, because he was under %2$@. No lows after its doses.", "Insight board: why a lower high watch limit (1: evenings)(2: limit)", belowLimit, mmol(settings.highFrom)),
                to: proposed
            )
        }
        checks.append(limit)

        // Its caps on insulin: held back while he was still high.
        let byInsulin = evenings([.highIOB], from: settings.highFrom + 1)
        let byTotal = evenings([.enoughTonight], from: settings.highFrom + 1)
        var caps = InsightBoard.Check(
            id: "high-watch-caps",
            title: text("📈 High watch: insulin limits", "Insight board: the high watch's limits on insulin"),
            value: format("max %1$@ U active · %2$@ U an evening", "Insight board: the high watch's insulin limits (1: units active)(2: units per evening)", units(settings.maximumIOB), units(settings.maximumPerEvening)),
            set: nil, status: .fits, statusText: fits,
            detail: format("Held back while high: %1$d evenings by active insulin, %2$d by the evening's total (3 evenings)", "Insight board: evenings the high watch was held back (1: by insulin on board)(2: by the evening's total)", byInsulin, byTotal),
            evidence: nil
        )
        if record.lowsAreRare, byInsulin >= 2, settings.maximumIOB + 0.2 <= EveningWatchSettings.maximumIOBRange.upperBound {
            caps.status = .tooWeak
            caps.statusText = text("Holds back", "Insight board: a limit that holds the high watch back")
            var proposed = settings
            proposed.maximumIOB = roundTo(settings.maximumIOB + 0.2, 0.1)
            caps.change = change(
                "high-watch-iob|\(units(settings.maximumIOB))>\(units(proposed.maximumIOB))",
                format("max active %1$@ → %2$@ U", "Insight board: a new high watch insulin on board limit (1: from)(2: to)", units(settings.maximumIOB), units(proposed.maximumIOB)),
                format("It held back on %1$d of the last 3 evenings because %2$@ U was already active, while he stayed over %3$@. No lows after its doses.", "Insight board: why a higher high watch insulin on board limit (1: evenings)(2: units)(3: mmol/L)", byInsulin, units(settings.maximumIOB), mmol(settings.highFrom + 1)),
                to: proposed
            )
        } else if record.lowsAreRare, byTotal >= 2, settings.maximumPerEvening + 0.25 <= EveningWatchSettings.maximumPerEveningRange.upperBound {
            caps.status = .tooWeak
            caps.statusText = text("Holds back", "Insight board: a limit that holds the high watch back")
            var proposed = settings
            proposed.maximumPerEvening = roundTo(settings.maximumPerEvening + 0.25, 0.05)
            caps.change = change(
                "high-watch-total|\(units(settings.maximumPerEvening))>\(units(proposed.maximumPerEvening))",
                format("%1$@ → %2$@ U an evening", "Insight board: a new high watch evening total (1: from)(2: to)", units(settings.maximumPerEvening), units(proposed.maximumPerEvening)),
                format("It had given all it may on %1$d of the last 3 evenings while he stayed over %2$@. No lows after its doses.", "Insight board: why a higher high watch evening total (1: evenings)(2: mmol/L)", byTotal, mmol(settings.highFrom + 1)),
                to: proposed
            )
        } else if record.lowsArePattern {
            caps.status = .tooStrong
            caps.statusText = text("Too strong", "Insight board: the setting gives too much insulin")
            caps.detail = format("Low after %1$d of its %2$d doses in two weeks", "Insight board: lows after the high watch, of all its doses (1: lows)(2: doses)", lowsAfter, record.judged)
        }
        checks.append(caps)

        // Its hours: long highs outside them.
        if !settings.allDay {
            func inWindow(_ minute: Int) -> Bool {
                settings.start <= settings.end ? (minute >= settings.start && minute < settings.end) : (minute >= settings.start || minute < settings.end)
            }
            let carbDates = input.history.treatments.filter { ($0.carbs ?? 0) >= 3 }.map(\.date)
            let today = calendar.startOfDay(for: now)
            var outsideDays = 0
            var seenDays = 0
            for back in 1...7 {
                guard let day = calendar.date(byAdding: .day, value: -back, to: today), let next = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
                let readings = glucose.between(day, next)
                guard readings.count >= 200 else { continue }
                seenDays += 1
                let high = readings.filter { reading in
                    let minute = Int(secondsOfDay(reading.date, calendar: calendar) / 60)
                    return !inWindow(minute) && reading.mgdl >= (settings.highFrom + 1) * mgdlPerMmol
                        && !carbDates.contains { $0 <= reading.date && reading.date.timeIntervalSince($0) <= .hours(2.5) }
                }
                if Double(high.count) * 5 / 60 >= 2 { outsideDays += 1 }
            }
            var hours = InsightBoard.Check(
                id: "high-watch-hours",
                title: text("📈 High watch: hours", "Insight board: the high watch's hours"),
                value: windowText(settings.start, settings.end),
                set: nil, status: .fits, statusText: fits,
                detail: format("Over %1$@ for 2 h or more outside its hours, not after food: %2$d of %3$d days", "Insight board: long highs outside the high watch's hours (1: mmol/L)(2: days)(3: days)", mmol(settings.highFrom + 1), outsideDays, seenDays),
                evidence: nil
            )
            if seenDays >= 4, outsideDays >= 3 {
                hours.status = .tip
                hours.statusText = text("Too short", "Insight board: the high watch's hours are too short")
                var proposed = settings
                proposed.allDay = true
                hours.change = change(
                    "high-watch-hours|window>allday",
                    text("Around the clock", "Insight board: the high watch around the clock"),
                    format("He was over %1$@ for 2 hours or more outside its hours on %2$d of the last %3$d days. Around the clock it only suggests outside its hours; it never doses there by itself.", "Insight board: why the high watch around the clock (1: mmol/L)(2: days)(3: days)", mmol(settings.highFrom + 1), outsideDays, seenDays),
                    to: proposed
                )
            }
            checks.append(hours)
        }
        return (checks, actions)
    }

    static func windowText(_ startMinute: Int, _ endMinute: Int) -> String {
        "\(clock(TimeInterval(startMinute * 60)))–\(clock(TimeInterval(endMinute * 60)))"
    }

    // MARK: - Everything, for the AI chat

    private static func n(_ value: Double, _ digits: Int = 1) -> String {
        String(format: "%.\(digits)f", value).replacingOccurrences(of: ".", with: ",")
    }

    private static func schedule(_ items: Items?, scale: Double = 1, digits: Int = 1) -> String {
        guard let items, !items.isEmpty else { return "–" }
        return stretches(items).map { "\(hours($0.start, $0.end)) \(n($0.value / scale, digits))" }.joined(separator: ", ")
    }

    /// Every setting in Loop and (with `highWatch`) the high watch with what it has done, as lines.
    static func settingsText(_ input: InsightBoardInput, highWatch: Bool = true) -> [String] {
        var lines: [String] = []
        let t = input.therapy
        lines.append("INNSTILLINGER I LOOP NÅ (blodsukker i mmol/L):")
        lines.append("- Karbofaktor (g per E): \(schedule(t.carbRatio))")
        lines.append("- Insulinfølsomhet ISF (mmol/L per E): \(schedule(t.insulinSensitivity, scale: mgdlPerMmol))")
        lines.append("- Basal (E/t): \(schedule(t.basalRate, digits: 2))")
        if let ranges = t.correctionRange, !ranges.isEmpty {
            let sorted = ranges.sorted { $0.start < $1.start }
            let text = sorted.enumerated().map { index, item in
                let end = index + 1 < sorted.count ? sorted[index + 1].start : 86400
                return "\(hours(item.start, end)) \(n(item.min / mgdlPerMmol))–\(n(item.max / mgdlPerMmol))"
            }.joined(separator: ", ")
            lines.append("- Korreksjonsområde (målet Loop doserer mot): \(text)")
        }
        if let range = t.preMealRange { lines.append("- Før måltid-mål: \(n(range.min / mgdlPerMmol))–\(n(range.max / mgdlPerMmol))") }
        if let range = t.workoutRange { lines.append("- Treningsmål: \(n(range.min / mgdlPerMmol))–\(n(range.max / mgdlPerMmol))") }
        if let limit = t.suspendThreshold { lines.append("- Sikkerhetsgrense (Loop gir ingenting under): \(n(limit / mgdlPerMmol))") }
        if let value = t.maximumBasalRate { lines.append("- Maks basal: \(n(value, 2)) E/t") }
        if let value = t.maximumBolus { lines.append("- Maks bolus: \(n(value, 2)) E") }
        if let value = t.insulinModel { lines.append("- Insulinmodell: \(modelName(value))") }
        if let value = t.dosingStrategy { lines.append("- Dosering: \(value == "automaticBolus" ? "automatisk bolus" : "bare midlertidig basal")") }
        if let value = t.closedLoop { lines.append("- Lukket loop: \(value ? "på" : "av")") }
        // Said either way, so no AI ever guesses (12 December 2026: the chat proposed a change for
        // kindergarten days while Loop had one set).
        lines.append("SETT: " + InsightChat.setsRule(split: input.daySets != nil))
        if let daySets = input.daySets {
            lines.append("To sett: barnehage og hjemme. 06–17 kan være ulike, 17–06 er felles i begge. Loop bruker settet for i dag.")
            for (set, name) in [(InsightDayKind.kindergarten, "barnehage"), (.home, "hjemme")] {
                guard let snapshot = daySets[set] else { continue }
                lines.append("- Sett \(name): karbofaktor \(schedule(snapshot.carbRatio)); ISF \(schedule(snapshot.insulinSensitivity, scale: mgdlPerMmol)); basal \(schedule(snapshot.basalRate, digits: 2))")
            }
        }

        guard highWatch else { return lines }
        // The high watch.
        let watch = input.highWatch
        let watchState = input.highWatchState
        lines.append("")
        lines.append("HØYVAKT (gir eller foreslår ekstra insulin ved langvarig høyt, ved siden av Loop):")
        let modeText: String
        switch watch.mode {
        case .off: modeText = "av"
        case .suggest: modeText = "foreslår, en person gir"
        case .automatic: modeText = "gir selv"
        }
        lines.append("- Modus: \(modeText). \(watch.allDay ? "Hele døgnet (gir selv bare i tidsrommet)" : "Tidsrom") \(windowText(watch.start, watch.end)). Sent fra \(clock(TimeInterval(watch.lateFrom * 60))) (grensene høyere og dosen mindre til 06).")
        lines.append("- Høy fra \(n(watch.highFrom)) (hver måling i en halvtime nær dette og ikke fallende). Stigende fra \(n(watch.risingFrom)).")
        lines.append("- Dose ved 12: startdose \(n(watch.startUnits, 2)) E, lært \(watchState.learnedUnits.map { n($0, 2) + " E" } ?? "ingenting ennå"). Maks aktivt insulin \(n(watch.maximumIOB, 2)) E. Maks \(n(watch.maximumPerEvening, 2)) E per kveld, \(watch.dosesPerEvening) doser, minst \(watch.minutesBetween) min mellom.")
        let twoWeeks = input.now.addingTimeInterval(-.hours(24 * 14))
        let watchActions = watchState.actions.filter { $0.date >= twoWeeks }
        if !watchActions.isEmpty {
            let given = watchActions.filter { $0.state == .given }
            let declined = watchActions.filter { $0.state == .declined }.count
            let lapsed = watchActions.filter { $0.state == .lapsed }.count
            let lows = watchActions.filter { ($0.outcome?.lowest ?? 99) < 3.9 }.count
            let total = given.map { $0.givenUnits ?? $0.units }.reduce(0, +)
            lines.append("- Siste 14 dager: \(given.count) doser gitt (\(n(total, 2)) E i alt), \(declined) avslått, \(lapsed) gikk ut. Lavt etter \(lows) av dosene.")
        }
        let recentDecisions = watchState.decisions.filter { input.now.timeIntervalSince($0.date) <= .hours(72) }
        if !recentDecisions.isEmpty {
            var counts: [String: Int] = [:]
            for decision in recentDecisions { counts[decision.kind.rawValue, default: 0] += 1 }
            lines.append("- Vurderinger siste 3 døgn (antall runder): " + counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ". highIOB = holdt tilbake av aktivt insulin, enoughTonight = kveldens maks nådd, belowLimit = under grensen.")
        }
        return lines
    }

    /// Glucose by level over the last days, and by time of day over two weeks.
    static func glucoseStatsText(_ input: InsightBoardInput, glucose: Glucose, days: [Double]) -> [String] {
        let now = input.now
        let calendar = input.calendar
        var lines: [String] = []
        // The weeks in numbers.
        func stats(_ days: Double) -> String? {
            let readings = glucose.between(now.addingTimeInterval(-.hours(24 * days)), now).map { $0.mgdl / mgdlPerMmol }
            guard readings.count >= 100 else { return nil }
            let total = Double(readings.count)
            func share(_ test: (Double) -> Bool) -> String { "\(Int((Double(readings.filter(test).count) / total * 100).rounded())) %" }
            let mean = readings.reduce(0, +) / total
            return "under 3,9: \(share { $0 < 3.9 }), 3,9–6: \(share { $0 >= 3.9 && $0 < 6 }), 6–8: \(share { $0 >= 6 && $0 < 8 }), 8–10: \(share { $0 >= 8 && $0 <= 10 }), 10–13: \(share { $0 > 10 && $0 <= 13 }), over 13: \(share { $0 > 13 }). Median \(n(GlucoseInsight.median(readings) ?? 0)), snitt \(n(mean)), GMI ca. \(n(3.31 + 0.02392 * mean * mgdlPerMmol)) %."
        }
        for count in days {
            if let value = stats(count) { lines.append("- \(count == 1 ? "Siste døgn" : "\(Int(count)) dager"): \(value)") }
        }
        // By time of day, two hours at a time.
        let fourteen = glucose.between(now.addingTimeInterval(-.hours(24 * 14)), now)
        var blocks: [String] = []
        for start in stride(from: 0, to: 24, by: 2) {
            let values = fourteen.filter { (start..<start + 2).contains(calendar.component(.hour, from: $0.date)) }.map { $0.mgdl / mgdlPerMmol }
            guard values.count >= 20 else { continue }
            let high = Int((Double(values.filter { $0 > 10 }.count) / Double(values.count) * 100).rounded())
            let low = Int((Double(values.filter { $0 < 3.9 }.count) / Double(values.count) * 100).rounded())
            blocks.append("\(String(format: "%02d", start))–\(String(format: "%02d", start + 2)): median \(n(GlucoseInsight.median(values) ?? 0)), over 10 \(high) %, under 3,9 \(low) %")
        }
        if !blocks.isEmpty {
            lines.append("- Etter tid på døgnet (14 dager): " + blocks.joined(separator: "; "))
        }
        return lines
    }

    /// Every setting, the high watch with what it has done, the weeks in numbers, the last twelve
    /// hours and what the board says, as plain Norwegian text. Both apps give it to the AI chat.
    static func context(_ input: InsightBoardInput, board: InsightBoard, glucose: Glucose) -> String {
        let now = input.now
        let calendar = input.calendar
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nb_NO")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE d. MMMM HH:mm"
        var lines: [String] = []
        let kind = dayKind(of: now, input)
        lines.append("Tidspunkt: \(formatter.string(from: now)). I dag er en \(kind == .kindergarten ? "barnehagedag" : "hjemmedag").")

        lines.append("")
        lines += settingsText(input)

        lines.append("")
        lines.append("BLODSUKKER:")
        lines += glucoseStatsText(input, glucose: glucose, days: [14, 3, 1])

        // The last twelve hours.
        lines.append("")
        lines.append("SISTE 12 TIMER:")
        let twelve = now.addingTimeInterval(-.hours(12))
        var points: [String] = []
        var cursor = twelve
        while cursor <= now {
            if let value = glucose.mmol(at: cursor) { points.append("\(clock(secondsOfDay(cursor, calendar: calendar))) \(n(value))") }
            cursor = cursor.addingTimeInterval(.minutes(30))
        }
        lines.append("- Blodsukker hver halvtime: " + points.joined(separator: ", "))
        let recent = input.history.treatments.filter { $0.date >= twelve && $0.date <= now }.sorted { $0.date < $1.date }
        let handled = recent.compactMap { treatment -> String? in
            let time = clock(secondsOfDay(treatment.date, calendar: calendar))
            if let carbs = treatment.carbs, carbs >= 1 {
                return "\(time) karbo \(whole(carbs)) g\(treatment.foodType.map { " (\($0))" } ?? "")\(treatment.absorptionMinutes.map { ", \(n($0 / 60)) t" } ?? "")"
            }
            if let insulin = treatment.insulin, !treatment.isAutomatic, insulin >= 0.05 { return "\(time) bolus \(n(insulin, 2)) E" }
            return nil
        }
        lines.append("- Mat og boluser: " + (handled.isEmpty ? "ingen" : handled.joined(separator: "; ")))
        var automatic: [String] = []
        for hour in 0..<12 {
            let start = twelve.addingTimeInterval(.hours(Double(hour)))
            let sum = recent.filter { $0.isAutomatic && $0.date >= start && $0.date < start.addingTimeInterval(.hours(1)) }.compactMap(\.insulin).reduce(0, +)
            if sum >= 0.05 { automatic.append("\(clock(secondsOfDay(start, calendar: calendar))) \(n(sum, 2))") }
        }
        if !automatic.isEmpty { lines.append("- Loops automatiske boluser per time (E): " + automatic.joined(separator: ", ")) }
        if let loop = input.loop {
            var parts: [String] = []
            if let value = loop.glucoseMmol { parts.append("BS \(n(value))") }
            if let value = loop.change15MinMmol { parts.append("endring 15 min \(value >= 0 ? "+" : "")\(n(value))") }
            if let value = loop.insulinOnBoardUnits { parts.append("aktivt insulin \(n(value, 2)) E") }
            if let value = loop.carbsOnBoardGrams { parts.append("aktive karbo \(whole(value)) g") }
            if !loop.forecast.isEmpty { parts.append("Loops prognose " + loop.forecast.map { "\($0.minutes) min: \(n($0.mmol))" }.joined(separator: ", ")) }
            if let value = loop.loopRecommendedBolusUnits { parts.append("Loop anbefaler bolus \(n(value, 2)) E") }
            if let value = loop.activeOverride { parts.append("overstyring på: \(value)") }
            lines.append("- Nå: " + parts.joined(separator: ", "))
        }
        if let site = input.history.lastSiteChange {
            lines.append("- Siste pod-bytte: \(formatter.string(from: site)) (\(Int(now.timeIntervalSince(site) / 3600)) timer siden).")
        }

        // Night by night and day by day, so the chat sees what happened and not only averages.
        let book = InsightJournal.Book(input, glucose: glucose)
        lines.append("")
        lines += InsightJournal.nights(book)
        lines.append("")
        lines += InsightJournal.days(book, count: 7)

        // What the board says.
        if let nowPart = board.now {
            lines.append("")
            lines.append("APPENS VURDERING AV NÅ: \(nowPart.headline). \(nowPart.outlook ?? "") \((nowPart.explanation ?? []).joined(separator: " ")) Tiltak: \(nowPart.action)")
            if let span = nowPart.span {
                lines.append("SISTE TIMER SOM HELHET: \(span.headline). \(span.lines.joined(separator: " ")) Råd: \(span.advice)")
            }
        }
        lines.append("")
        lines.append("APPENS GROVE REGLER (enkle terskler som ofte tar feil; bare hint, legens gjennomgang går foran):")
        for check in board.settings {
            var line = "- \(check.set.map { $0 == "🏫" ? "[barnehage] " : "[hjemme] " } ?? "")\(check.title) \(check.value): \(check.statusText)."
            if let detail = check.detail { line += " " + detail + (detail.hasSuffix(".") ? "" : ".") }
            if let change = check.change { line += " Forslag: \(change.label) (\(change.reason))" }
            lines.append(line)
        }
        if let days = board.days { lines.append("Dag for dag: \(days.headline)") }
        let meals = board.meals.prefix(2).flatMap { day in day.meals.map { "\(day.title) \(clock(secondsOfDay($0.date, calendar: calendar))) \($0.name): \($0.amounts), \($0.course), \($0.outcomeText)\($0.why.map { " – \($0)" } ?? "")" } }
        if !meals.isEmpty {
            lines.append("")
            lines.append("MÅLTIDER I DAG OG I GÅR:")
            lines += meals.map { "- \($0)" }
        }
        if !input.profile.notes.isEmpty {
            lines.append("")
            lines.append("DET FAMILIEN HAR FORTALT (fakta):")
            lines += input.profile.notes.map { "- \($0.text)" }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Days

    static func daysPart(_ input: InsightBoardInput, glucose: Glucose, misses: [Miss]) -> InsightBoard.Days? {
        let calendar = input.calendar
        let now = input.now
        let today = calendar.startOfDay(for: now)
        let dates = (0..<days).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        guard let first = dates.first else { return nil }
        let parts: [(id: String, title: String, start: TimeInterval, end: TimeInterval)] = [
            ("evening", text("Evening", "Insight board: row for 17–24"), 17 * 3600, 24 * 3600),
            ("day", text("Day", "Insight board: row for 06–17"), 6 * 3600, 17 * 3600),
            ("night", text("Night", "Insight board: row for 00–06"), 0, 6 * 3600),
        ]
        func tone(_ miss: Double?) -> InsightBoard.Tone {
            guard let miss else { return .neutral }
            if miss >= 1.8 { return .bad }
            if miss >= 0.8 { return .watch }
            if miss <= -0.8 { return .low }
            return .good
        }
        var rows: [InsightBoard.Row] = []
        var means: [String: [Double?]] = [:]
        for part in parts {
            let values: [Double?] = dates.map { day in
                let inPart = misses.filter { $0.date >= day.addingTimeInterval(part.start) && $0.date < day.addingTimeInterval(part.end) }.compactMap(\.miss60)
                return inPart.count >= 4 ? GlucoseInsight.median(inPart).map(GlucoseInsight.round1) : nil
            }
            means[part.id] = values
            rows.append(InsightBoard.Row(id: part.id, title: part.title, cells: values.map { InsightBoard.Cell(miss: $0, percent: nil, tone: tone($0)) }))
        }
        let inRange: [InsightBoard.Cell] = dates.map { day in
            let readings = glucose.between(day, min(now, day.addingTimeInterval(.hours(24))))
            guard readings.count >= 36 else { return InsightBoard.Cell(miss: nil, percent: nil, tone: .neutral) }
            let percent = Int((Double(readings.filter { isInRange($0.mgdl, input) }.count) / Double(readings.count) * 100).rounded())
            return InsightBoard.Cell(miss: nil, percent: percent, tone: percent >= 70 ? .good : percent >= 50 ? .watch : .bad)
        }
        rows.append(InsightBoard.Row(id: "in-range", title: text("In range", "Insight board: row for time in range"), cells: inRange))

        // Settings changes and pods.
        var markers: [InsightBoard.DayMarker] = []
        for entry in input.settingsHistory where entry.date >= first {
            guard let day = dates.lastIndex(where: { $0 <= entry.date }) else { continue }
            let names = entry.changed.map(shortName).joined(separator: ", ")
            markers.append(InsightBoard.DayMarker(day: day, symbol: "⚙", text: names))
        }
        for site in input.history.siteChanges ?? input.history.lastSiteChange.map({ [$0] }) ?? [] where site >= first {
            guard let day = dates.lastIndex(where: { $0 <= site }) else { continue }
            markers.append(InsightBoard.DayMarker(day: day, symbol: "◉", text: text("pod", "Insight board: a pod change")))
        }
        // One marker per day and symbol, the names together.
        var merged: [InsightBoard.DayMarker] = []
        for marker in markers {
            if let index = merged.firstIndex(where: { $0.day == marker.day && $0.symbol == marker.symbol }) {
                let names = Set((merged[index].text + ", " + marker.text).components(separatedBy: ", "))
                merged[index].text = names.sorted().joined(separator: ", ")
            } else {
                merged.append(marker)
            }
        }

        return InsightBoard.Days(dates: dates, rows: rows, markers: merged.sorted { $0.day < $1.day }, headline: daysHeadline(parts: parts.map { ($0.id, $0.title) }, means: means, dates: dates, markers: merged, now: now, calendar: calendar))
    }

    static func shortName(_ key: TherapySnapshot.Key) -> String {
        switch key {
        case .carbRatio: return text("CR", "Insight board: short name for carb ratio")
        case .insulinSensitivity: return text("ISF", "Insight board: short name for insulin sensitivity")
        case .basalRate: return text("basal", "Insight board: short name for basal rate")
        case .correctionRange: return text("target", "Insight board: short name for correction range")
        case .suspendThreshold: return text("safety", "Insight board: short name for safety limit")
        case .preMealRange: return text("pre-meal", "Insight board: short name for pre-meal range")
        default: return text("other", "Insight board: short name for another setting")
        }
    }

    static func daysHeadline(parts: [(id: String, title: String)], means: [String: [Double?]], dates: [Date], markers: [InsightBoard.DayMarker], now: Date, calendar: Calendar) -> String {
        func signed(_ value: Double) -> String { (value >= 0 ? "+" : "−") + mmol(abs(value)) }
        func day(_ index: Int) -> String {
            dates.indices.contains(index) ? dayText(dates[index], now: now, calendar: calendar) : ""
        }
        // Changes between the last three days and the week before, biggest first.
        var shifts: [(title: String, recent: Double, before: Double)] = []
        for part in parts {
            guard let values = means[part.id], values.count == dates.count else { continue }
            let recent = values.suffix(3).compactMap { $0 }
            let before = values.dropLast(3).suffix(7).compactMap { $0 }
            guard recent.count >= 2, before.count >= 3 else { continue }
            let recentMean = recent.reduce(0, +) / Double(recent.count)
            let beforeMean = before.reduce(0, +) / Double(before.count)
            if abs(recentMean - beforeMean) >= 1 { shifts.append((part.title, recentMean, beforeMean)) }
        }
        shifts.sort { abs($0.recent - $0.before) > abs($1.recent - $1.before) }
        var lines = shifts.prefix(2).map { shift in
            format("%1$@: Loop has missed by %2$@ the last 3 days, against %3$@ before.", "Insight board: a shift in how Loop misses (1: part of day)(2: recent)(3: before)", shift.title, signed(shift.recent), signed(shift.before))
        }
        // Yesterday or today far off, even without a shift.
        for part in parts {
            guard let values = means[part.id], let last = values.suffix(2).compactMap({ $0 }).max(by: { abs($0) < abs($1) }), abs(last) >= 2.5,
                  !shifts.contains(where: { $0.title == part.title })
            else { continue }
            let index = values.lastIndex { $0 == last } ?? values.count - 1
            lines.append(format("%1$@ %2$@: Loop missed by %3$@.", "Insight board: one day far off (1: part of day)(2: day)(3: mmol/L)", part.title, day(index), signed(last)))
        }
        if lines.isEmpty {
            var worst: (title: String, mean: Double)?
            for part in parts {
                let values = (means[part.id] ?? []).compactMap { $0 }
                guard values.count >= 5 else { continue }
                let mean = values.reduce(0, +) / Double(values.count)
                if abs(mean) > abs(worst?.mean ?? 0) { worst = (part.title, mean) }
            }
            if let worst, abs(worst.mean) >= 0.8 {
                lines.append(worst.mean > 0
                    ? format("%1$@ misses the most: he ends %2$@ higher than Loop expects an hour before.", "Insight board: where Loop misses most, too low (1: part of day)(2: mmol/L)", worst.title, mmol(worst.mean))
                    : format("%1$@ misses the most: he ends %2$@ lower than Loop expects an hour before.", "Insight board: where Loop misses most, too high (1: part of day)(2: mmol/L)", worst.title, mmol(-worst.mean)))
            } else {
                lines.append(text("Loop has forecast well the last two weeks.", "Insight board: Loop has not missed"))
            }
        }
        return lines.joined(separator: " ")
    }

    // MARK: - Meals

    static func mealsPart(_ input: InsightBoardInput, episodes: [InsightMealEpisode], glucose: Glucose, carbGroups: [MealGroup]) -> [InsightBoard.MealDay] {
        let calendar = input.calendar
        let now = input.now
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return [] }
        func meals(from start: Date, to end: Date) -> [InsightBoard.Meal] {
            episodes.filter { $0.date >= start && $0.date < end && $0.carbsGrams >= 5 }.map { meal(for: $0, input: input, glucose: glucose, carbGroups: carbGroups) }
        }
        // Today first, then back a week, for the arrows (Julia, 6 December 2026: "Seksjonen i går
        // kan heller flyttes opp inn i samme seksjon som i dag med en pilknapp").
        var result: [InsightBoard.MealDay] = []
        result.append(InsightBoard.MealDay(title: text("Today", "Insight board: heading of today's meals"), meals: meals(from: today, to: now), folded: false))
        for back in 1...6 {
            guard let start = calendar.date(byAdding: .day, value: -back, to: today), let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
            let title = back == 1 ? text("Yesterday", "Insight board: heading of yesterday's meals") : start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            result.append(InsightBoard.MealDay(title: title, meals: meals(from: start, to: end), folded: true))
        }
        _ = yesterday
        return result
    }

    /// Time in range for each of the last 14 days, oldest first, today last.
    static func dayRange(_ input: InsightBoardInput, glucose: Glucose) -> [Int?] {
        let calendar = input.calendar
        let today = calendar.startOfDay(for: input.now)
        return (0..<days).reversed().map { back in
            guard let start = calendar.date(byAdding: .day, value: -back, to: today), let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
            let readings = glucose.between(start, min(end, input.now))
            guard readings.count >= 24 else { return nil }
            let inRange = readings.filter { isInRange($0.mgdl, input) }.count
            return Int((Double(inRange) / Double(readings.count) * 100).rounded())
        }
    }

    /// In the range time in range is counted in, as set in Loop.
    static func isInRange(_ mgdl: Double, _ input: InsightBoardInput) -> Bool {
        mgdl >= input.rangeMmol.lowerBound * mgdlPerMmol - 0.5 && mgdl <= input.rangeMmol.upperBound * mgdlPerMmol + 0.5
    }

    static func meal(for episode: InsightMealEpisode, input: InsightBoardInput, glucose: Glucose, carbGroups: [MealGroup]) -> InsightBoard.Meal {
        let calendar = input.calendar
        let now = input.now
        var counts: [(String, Int)] = []
        for food in episode.foods {
            if let index = counts.firstIndex(where: { $0.0 == food }) { counts[index].1 += 1 } else { counts.append((food, 1)) }
        }
        let name = counts.isEmpty
            ? (episode.slotName.isEmpty ? text("Meal", "Insight board: a meal without a name") : episode.slotName)
            : counts.prefix(3).map { $0.1 > 1 ? "\($0.0) ×\($0.1)" : $0.0 }.joined(separator: ", ")

        // Plain words, no g/U (Julia, 4 December 2026: "hva vil det si når den lister måltid, og
        // sier dette måltidet trenger «tall» g/E? Skjønner ikke").
        var amounts = format("%1$@ g carbs · got %2$@ U", "Insight board: a meal's carbs and bolus (1: grams)(2: units)", whole(episode.carbsGrams), units(episode.bolusUnits))
        if episode.automaticUnits >= 0.1 {
            amounts += " · " + format("Loop added %@ U", "Insight board: Loop's automatic insulin after a meal (1: units)", units(episode.automaticUnits))
        }
        let ongoing = episode.end > now
        var courseParts: [String] = []
        if let start = episode.startMmol {
            courseParts.append(format("%@ before", "Insight board: glucose before a meal (1: mmol/L)", mmol(start)))
        }
        if let peak = episode.peakMmol {
            courseParts.append(format("highest %@", "Insight board: highest glucose after a meal (1: mmol/L)", mmol(peak)))
        }
        if ongoing, let latest = glucose.mmol(at: now) {
            courseParts.append(format("now %@", "Insight board: glucose now, during a meal (1: mmol/L)", mmol(latest)))
        } else if let endValue = episode.endMmol {
            courseParts.append(format("%@ after", "Insight board: glucose when a meal is over (1: mmol/L)", mmol(endValue)))
        }
        let course = courseParts.isEmpty ? "" : text("Glucose", "Insight board: before the glucose of a meal") + " " + courseParts.joined(separator: " · ")

        let low = episode.wentLow
        let high = episode.endsHigh
        let outcome: InsightBoard.Meal.Outcome = ongoing ? .ongoing : (low && high ? .both : low ? .tooMuch : high ? .tooLittle : .hit)
        let outcomeText: String
        switch outcome {
        case .ongoing: outcomeText = text("Ongoing", "Insight board: a meal still going on")
        case .hit: outcomeText = text("Good", "Insight board: a meal that ended in range")
        case .tooLittle: outcomeText = text("Too little insulin", "Insight board: a meal that got too little insulin")
        case .tooMuch: outcomeText = text("Too much insulin", "Insight board: a meal that got too much insulin")
        case .both: outcomeText = text("Low, then high", "Insight board: a meal that went low and then high")
        }

        let seconds = secondsOfDay(episode.date, calendar: calendar)
        let group = carbGroups.first { $0.start <= seconds && seconds < $0.end && ($0.set == nil || $0.set == episode.dayKind) }
        let correctionBefore = input.history.treatments.filter { !$0.isAutomatic && $0.carbs == nil && ($0.insulin ?? 0) >= 0.1 && $0.date >= episode.date.addingTimeInterval(-.hours(1)) && $0.date < episode.date.addingTimeInterval(-.minutes(5)) }.compactMap(\.insulin).reduce(0, +)
        var why: String?
        switch outcome {
        case .tooMuch, .both:
            if correctionBefore >= 0.1 {
                why = format("He had a correction of %@ U just before the food.", "Insight board: why a meal went low (1: units)", units(correctionBefore))
            } else if let start = episode.startMmol, start < 5.5 {
                why = format("He started low (%@), so the food needed less insulin.", "Insight board: a meal that started low (1: mmol/L)", mmol(start))
            } else if let lowest = episode.lowestMmol {
                why = format("He went down to %@.", "Insight board: the lowest after a meal (1: mmol/L)", mmol(lowest))
            }
            if outcome == .both {
                why = [why, text("Then he went high again.", "Insight board: high after a low")].compactMap { $0 }.joined(separator: " ")
            }
        case .tooLittle:
            if let start = episode.startMmol, start >= 10 {
                why = format("He started high (%@), so it needed extra insulin.", "Insight board: a meal that started high (1: mmol/L)", mmol(start))
            } else if let minutes = episode.lateBolusMinutes {
                why = format("The insulin came %d minutes after the food.", "Insight board: a late bolus (1: minutes)", minutes)
            } else if let need = group?.needed, let given = episode.gramsPerUnit, given > need * 1.1 {
                why = format("It got %1$@ U, but it probably needed about %2$@ U.", "Insight board: a meal given too little (1: given units)(2: needed units)", units(episode.bolusUnits), units(roundTo(episode.carbsGrams / need, 0.05)))
            } else if let sensitivity = group, sensitivity.status == .varies {
                why = text("Meals at this time sometimes go too high and sometimes too low.", "Insight board: a meal slot that varies")
            }
        case .hit, .ongoing:
            break
        }

        let end = min(episode.end, now)
        let curve = stride(from: episode.date, through: end, by: 15 * 60).compactMap { glucose.mmol(at: $0).map(GlucoseInsight.round1) }
        return InsightBoard.Meal(date: episode.date, name: name, amounts: amounts, course: course, outcome: outcome, outcomeText: outcomeText, why: why, curve: curve)
    }
}

extension TherapySnapshot {
    /// The schedule for `key`, for the three schedules.
    func items(_ key: Key) -> [Item]? {
        switch key {
        case .carbRatio: return carbRatio
        case .insulinSensitivity: return insulinSensitivity
        case .basalRate: return basalRate
        default: return nil
        }
    }
}
