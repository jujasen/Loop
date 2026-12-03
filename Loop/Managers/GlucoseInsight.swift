//
//  GlucoseInsight.swift
//  Loop
//
//  The child's glucose today and over the weeks behind, worked out on the phone from the
//  Nightscout history: time in range per part of the day, how meals went (with the ones muddled by
//  extra carbs, corrections or treated lows marked), how far Loop's forecast missed, and how the
//  AI doses that were shown turned out. Every number is worked out here, in code; the model only
//  reads them and writes what they mean (see GlucoseInsightManager).
//

import Foundation
import LoopKit

// MARK: - Numbers

struct GlucoseInsightPeriod: Codable, Equatable {
    var meanMmol: Double
    var timeInRangePercent: Int
    var belowRangePercent: Int
    var aboveRangePercent: Int
    /// Two readings or more in a row below 3.9 mmol/L count as one.
    var lowEpisodes: Int
    var readings: Int
}

struct GlucoseInsightMeal: Codable, Equatable {
    enum Flag: String, Codable {
        /// More carbs (not for a low) within three hours: the outcome is not this meal's alone.
        case extraCarbs = "extra_carbs"
        /// A bolus without carbs within three hours.
        case correction
        /// Carbs given for a low within four hours.
        case treatedLow = "treated_low"
        /// Glucose was under 4.5 mmol/L when the meal started.
        case startedLow = "started_low"
        /// Less than four hours ago.
        case unfinished
    }

    var date: Date
    var daypart: String
    var carbsGrams: Double
    var foods: [String]
    var bolusUnits: Double
    var automaticUnitsWithin3h: Double
    var startMmol: Double?
    var peakMmol: Double?
    var after2hMmol: Double?
    var after3hMmol: Double?
    var lowestWithin4hMmol: Double?
    var flags: [Flag]
    /// Minutes from the first carbs to the first meal bolus: negative when the bolus came first.
    /// Nil without a bolus.
    var bolusMinutesAfterStart: Int? = nil

    var isClean: Bool { flags.isEmpty }
}

struct GlucoseInsightDaypart: Codable, Equatable {
    var name: String
    var last7Days: GlucoseInsightPeriod?
    var last30Days: GlucoseInsightPeriod?
    /// Median of actual minus forecast, in mmol/L: positive when Loop forecast too low.
    var loopForecastError1hMmol: Double?
    var loopForecastError2hMmol: Double?
    var forecastChecks: Int
    /// Meals without anything muddling their outcome.
    var cleanMeals: Int
    var medianGramsPerUnit: Double?
    var medianRiseMmol: Double?
    var median3hChangeMmol: Double?
    /// Share of clean meals with glucose under 3.9 within four hours.
    var lowAfterMealPercent: Int?
    /// Share of clean meals over 10 mmol/L three hours on.
    var highAt3hPercent: Int?
}

/// How an AI dose that was shown turned out.
struct GlucoseInsightAdvice: Codable, Equatable {
    var date: Date
    var loopUnits: Double?
    var suggestedUnits: Double
    var accepted: Bool
    var after3hMmol: Double?
    var lowestWithin4hMmol: Double?
}

struct GlucoseInsightLongTerm: Codable, Equatable {
    var days: Int
    var last7Days: GlucoseInsightPeriod?
    /// The days before the last seven, to see which way things are going.
    var earlierDays: GlucoseInsightPeriod?
    var dayparts: [GlucoseInsightDaypart]
    /// 09–15, kindergarten hours on weekdays.
    var weekdayDaytime: GlucoseInsightPeriod?
    var weekendDaytime: GlucoseInsightPeriod?
    var averageDailyCarbsGrams: Double
    var averageDailyBolusUnits: Double
    /// Finished meals, newest last.
    var meals: [GlucoseInsightMeal]
    var advice: [GlucoseInsightAdvice]
    /// How many of the last two weeks' days showed each pattern, per part of the day; what a
    /// suggested settings change must rest on (see `GlucoseInsight.validSuggestions`).
    var patterns: [GlucoseInsightPattern]?
    /// The last two weeks day by day, newest last, so a bad day is seen against the ones before.
    var recentDays: [GlucoseInsightDay]? = nil
    /// The last four weeks week by week, newest last: which way things are going over the month.
    var weeks: [GlucoseInsightWeek]? = nil
    var computedAt: Date
}

/// One whole day.
struct GlucoseInsightDay: Codable, Equatable {
    var date: Date
    var timeInRangePercent: Int
    var meanMmol: Double
    var lowEpisodes: Int
    var hoursAboveTen: Double
    var carbsGrams: Double
    var bolusUnits: Double
    var automaticUnits: Double
}

/// Seven days ending at `end`.
struct GlucoseInsightWeek: Codable, Equatable {
    var end: Date
    var period: GlucoseInsightPeriod
    var carbsGramsPerDay: Double
    var bolusUnitsPerDay: Double
}

/// A part of the day today, against the same hours over the week before.
struct GlucoseInsightTodayPart: Codable, Equatable {
    var daypart: String
    var today: GlucoseInsightPeriod
    var usual: GlucoseInsightPeriod?
}

/// Carbs and insulin from midnight to now.
struct GlucoseInsightSoFar: Codable, Equatable {
    var carbsGrams: Double
    var bolusUnits: Double
    var automaticUnits: Double
}

/// Days in the last two weeks on which a part of the day went the same way.
struct GlucoseInsightPattern: Codable, Equatable {
    var daypart: String
    /// Days with enough readings in this part of the day to count.
    var daysWithData: Int
    /// Days with a clean meal still over 10 mmol/L three hours on.
    var highAfterMealDays: Int
    /// Days with a clean meal followed by a low within four hours.
    var lowAfterMealDays: Int
    /// Days with a low (two readings under 3.9 in a row).
    var lowDays: Int
    /// Days whose mean in this part of the day was over 10.
    var highDays: Int
    /// Night only: nights without carbs that rose, or fell, 2.5 mmol/L or more from 00:30 to 05:30.
    var risingNights: Int?
    var fallingNights: Int?
}

/// A change to the therapy settings the AI suggests, kept only when the pattern behind it was
/// seen on at least `GlucoseInsight.minimumPatternDays` days.
struct GlucoseInsightSuggestion: Codable, Hashable {
    enum Setting: String, Codable, CaseIterable {
        case carbRatio = "carb_ratio"
        case insulinSensitivity = "insulin_sensitivity"
        case basalRate = "basal_rate"
    }

    var setting: Setting
    var daypart: String
    var startHour: Int
    var endHour: Int
    var current: Double
    var proposed: Double
    var reason: String
    /// The days the pattern behind it was seen on, in the last two weeks.
    var evidenceDays: Int
    /// The set it is for when Loop keeps one for kindergarten days and one for home days; nil for
    /// Loop's settings, or for both sets when it is about the evening or night, which they share.
    var dayKind: InsightDayKind? = nil
    /// How the setting is now, worked out when the insight is shown or shared (see
    /// `GlucoseInsight.state(of:therapy:)`); nil in what the model wrote.
    var state: State? = nil
    /// Set only in what is shared with LoopFollow, which sends it back to turn the suggestion on
    /// or off (see `remoteID`).
    var id: String? = nil
    /// When the suggestion was turned on, while the setting is still as it left it (shared only).
    var activatedAt: Date? = nil

    /// Names the suggestion across apps: the setting, the set, the hours and the two values.
    var remoteID: String {
        let values = [current, proposed].map { String(format: "%.3f", $0) }.joined(separator: ">")
        return "\(setting.rawValue)|\(dayKind?.rawValue ?? "both")|\(startHour)-\(endHour)|\(values)"
    }

    enum State: String, Codable {
        /// The setting is still what the suggestion was made from.
        case open
        /// The setting already has the proposed value.
        case done
        /// The setting has been changed to something else since.
        case changed
    }

    /// More insulin than now: a lower carb ratio or sensitivity, or a higher basal rate.
    var givesMoreInsulin: Bool {
        setting == .basalRate ? proposed > current : proposed < current
    }
}

struct GlucoseInsightToday: Codable, Equatable {
    var period: GlucoseInsightPeriod?
    var lowEpisodeStarts: [Date]
    var hoursAboveTen: Double
    var meals: [GlucoseInsightMeal]
    /// Today's median forecast error an hour on, and the usual one for the same hours.
    var loopForecastError1hMmol: Double?
    var usualForecastError1hMmol: Double?
    /// Today's minus the usual: positive when Loop is missing low by more than usual today, so
    /// more insulin is needed than it thinks.
    var forecastDeviationMmol: Double?
    /// Each part of the day so far, against the same hours over the week before.
    var dayparts: [GlucoseInsightTodayPart]? = nil
    /// Eaten and given since midnight, and the average by this time of day over the two weeks before.
    var soFar: GlucoseInsightSoFar? = nil
    var usualSoFar: GlucoseInsightSoFar? = nil
    /// Since the last pod change; an old pod or site can need more insulin.
    var hoursSinceSiteChange: Double? = nil
    var computedAt: Date
}

/// What the model made of the numbers.
struct GlucoseInsightText: Codable, Equatable {
    /// The day so far in today's text, the week in the nightly one: one or two short sentences.
    var summary: String
    var points: [String]
    var doseHints: [String]
    var createdAt: Date
    /// Today's text only: the situation right now, in one sentence.
    var now: String?
    /// Today's text only: what to do now, when something needs doing.
    var action: String?
    /// The nightly text only: settings changes backed by a pattern of at least three days.
    var suggestions: [GlucoseInsightSuggestion]?
    /// The nightly text only: the last days, weeks and month against each other, in one sentence.
    var trend: String? = nil
    /// Today's text only: why the day is going as it is, when it is off.
    var causes: [String]? = nil
    /// What to do to get more time in range: for the rest of today in today's text, from now on in
    /// the nightly one. Concrete: what, when, how much.
    var fixes: [String]? = nil

    enum CodingKeys: String, CodingKey {
        case summary, points, now, action, suggestions, trend, causes, fixes
        case doseHints = "dose_hints"
        case createdAt = "created_at"
    }
}

struct GlucoseInsightStatus: Codable, Equatable {
    var longTerm: GlucoseInsightLongTerm?
    var today: GlucoseInsightToday?
    /// Written at night by the deep model, from the weeks behind.
    var longTermText: GlucoseInsightText?
    /// Written through the day by the fast model, when a meal is over or after a low.
    var todayText: GlucoseInsightText?
    var dataUpdatedAt: Date?
    var lastError: String?
    /// Since 28 November 2026: the patterns worked out in code, the AI's headline and points, the
    /// assessment of now and how the assessments have gone, and what the family has said about him.
    var analysis: InsightAnalysisReport? = nil
    var ai: InsightAIText? = nil
    var assessment: InsightNowAssessment? = nil
    var accuracy: InsightAccuracy? = nil
    var profile: InsightProfile? = nil
    /// Since 29 November 2026: the set for kindergarten days and the one for home days.
    var dayProfiles: DayProfilesShared? = nil
    /// Since 1 December 2026: how the last suggestion turned on or undone from LoopFollow went.
    var remoteActivation: GlucoseInsightRemoteActivation? = nil
    /// Since 3 December 2026: the insight as both apps show it (InsightBoard.swift).
    var board: InsightBoard? = nil
}

/// The outcome of a suggestion LoopFollow asked Loop to turn on or undo.
struct GlucoseInsightRemoteActivation: Codable, Equatable {
    /// The suggestion's `remoteID`.
    var target: String
    /// "activate" or "undo".
    var action: String
    var ok: Bool
    var message: String?
    var date: Date
}

// MARK: - Working it out

enum GlucoseInsight {
    /// Day parts in local time; the day is mostly kindergarten hours.
    static let dayparts: [(name: String, hours: Range<Int>)] = [
        ("natt 00-06", 0..<6),
        ("morgen 06-09", 6..<9),
        ("dag 09-15", 9..<15),
        ("ettermiddag 15-19", 15..<19),
        ("kveld 19-24", 19..<24),
    ]

    static let rangeMgdl: ClosedRange<Double> = 70...180 // 3.9–10 mmol/L
    /// Carbs entered under 5 mmol/L without a bolus are for a low, not a meal.
    static let treatmentCarbsBelowMgdl = 90.0
    static let startedLowBelowMgdl = 81.0 // 4.5
    /// Entries this close are one meal.
    static let mealGap: TimeInterval = .hours(1)
    /// Most finished meals kept.
    static let maximumMeals = 120

    static func mmol(_ mgdl: Double) -> Double {
        round1(mgdl / 18.0182)
    }

    static func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    static func daypartName(_ date: Date, calendar: Calendar) -> String {
        let hour = calendar.component(.hour, from: date)
        return dayparts.first { $0.hours.contains(hour) }?.name ?? dayparts[0].name
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    static func percent(_ count: Int, of total: Int) -> Int? {
        total > 0 ? Int((Double(count) / Double(total) * 100).rounded()) : nil
    }

    // MARK: Periods

    static func period(_ readings: [NightscoutGlucoseReading]) -> GlucoseInsightPeriod? {
        guard !readings.isEmpty else { return nil }
        let count = Double(readings.count)
        let below = readings.filter { $0.mgdl < rangeMgdl.lowerBound }.count
        let above = readings.filter { $0.mgdl > rangeMgdl.upperBound }.count
        return GlucoseInsightPeriod(
            meanMmol: mmol(readings.map(\.mgdl).reduce(0, +) / count),
            timeInRangePercent: Int((Double(readings.count - below - above) / count * 100).rounded()),
            belowRangePercent: Int((Double(below) / count * 100).rounded()),
            aboveRangePercent: Int((Double(above) / count * 100).rounded()),
            lowEpisodes: lowEpisodeStarts(readings).count,
            readings: readings.count
        )
    }

    /// Where runs of two or more readings below range begin. A gap over 15 minutes ends a run.
    static func lowEpisodeStarts(_ readings: [NightscoutGlucoseReading]) -> [Date] {
        var starts: [Date] = []
        var runStart: Date?
        var runLength = 0
        var previous: Date?
        for reading in readings.sorted(by: { $0.date < $1.date }) {
            let continues = previous.map { reading.date.timeIntervalSince($0) <= .minutes(15) } ?? false
            if reading.mgdl < rangeMgdl.lowerBound {
                if continues && runLength > 0 {
                    runLength += 1
                } else {
                    runStart = reading.date
                    runLength = 1
                }
                if runLength == 2, let runStart {
                    starts.append(runStart)
                }
            } else {
                runLength = 0
            }
            previous = reading.date
        }
        return starts
    }

    // MARK: Meals

    static func reading(near date: Date, in glucose: [NightscoutGlucoseReading]) -> Double? {
        glucose
            .filter { abs($0.date.timeIntervalSince(date)) <= .minutes(10) }
            .min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?
            .mgdl
    }

    /// The meals in `treatments`, each with how glucose went for four hours after it.
    static func meals(glucose: [NightscoutGlucoseReading], treatments: [NightscoutTreatment], now: Date, calendar: Calendar) -> [GlucoseInsightMeal] {
        let glucose = glucose.sorted { $0.date < $1.date }
        let treatments = treatments.sorted { $0.date < $1.date }
        let carbEntries = treatments.filter { ($0.carbs ?? 0) > 0 }

        func isTreatment(_ entry: NightscoutTreatment) -> Bool {
            guard let mgdl = reading(near: entry.date, in: glucose), mgdl < treatmentCarbsBelowMgdl else { return false }
            let bolused = treatments.contains { !$0.isAutomatic && ($0.insulin ?? 0) > 0 && $0.date >= entry.date.addingTimeInterval(-.minutes(20)) && $0.date <= entry.date.addingTimeInterval(.minutes(30)) }
            return !bolused
        }

        // Entries an hour or less apart are one meal; carbs for a low are not a meal.
        var groups: [[NightscoutTreatment]] = []
        for entry in carbEntries where !isTreatment(entry) {
            if let last = groups.last?.last, entry.date.timeIntervalSince(last.date) <= mealGap {
                groups[groups.count - 1].append(entry)
            } else {
                groups.append([entry])
            }
        }

        return groups.map { group in
            let start = group[0].date
            let last = group[group.count - 1].date
            let carbs = group.compactMap(\.carbs).reduce(0, +)
            let mealBoluses = treatments.filter { !$0.isAutomatic && ($0.insulin ?? 0) > 0 && $0.date >= start.addingTimeInterval(-.minutes(20)) && $0.date <= last.addingTimeInterval(.minutes(30)) }
            let automatic = treatments.filter { $0.isAutomatic && $0.date >= start && $0.date <= start.addingTimeInterval(.hours(3)) }
            let after = glucose.filter { $0.date >= start && $0.date <= start.addingTimeInterval(.hours(4)) }
            let firstThree = after.filter { $0.date <= start.addingTimeInterval(.hours(3)) }
            let startMgdl = reading(near: start, in: glucose)

            var flags: [GlucoseInsightMeal.Flag] = []
            let laterCarbs = carbEntries.filter { $0.date > last && $0.date <= start.addingTimeInterval(.hours(4)) }
            if laterCarbs.contains(where: { $0.date <= start.addingTimeInterval(.hours(3)) && !isTreatment($0) }) {
                flags.append(.extraCarbs)
            }
            let corrections = treatments.filter { !$0.isAutomatic && ($0.insulin ?? 0) > 0 && $0.date > last.addingTimeInterval(.minutes(30)) && $0.date <= start.addingTimeInterval(.hours(3)) }
            let correctionsWithoutCarbs = corrections.filter { bolus in !carbEntries.contains { abs($0.date.timeIntervalSince(bolus.date)) <= .minutes(30) } }
            if !correctionsWithoutCarbs.isEmpty {
                flags.append(.correction)
            }
            if laterCarbs.contains(where: isTreatment) {
                flags.append(.treatedLow)
            }
            if let startMgdl, startMgdl < startedLowBelowMgdl {
                flags.append(.startedLow)
            }
            if now < start.addingTimeInterval(.hours(4)) {
                flags.append(.unfinished)
            }

            return GlucoseInsightMeal(
                date: start,
                daypart: daypartName(start, calendar: calendar),
                carbsGrams: carbs,
                foods: group.compactMap(\.foodType),
                bolusUnits: (mealBoluses.compactMap(\.insulin).reduce(0, +) * 100).rounded() / 100,
                automaticUnitsWithin3h: (automatic.compactMap(\.insulin).reduce(0, +) * 100).rounded() / 100,
                startMmol: startMgdl.map(mmol),
                peakMmol: firstThree.map(\.mgdl).max().map(mmol),
                after2hMmol: reading(near: start.addingTimeInterval(.hours(2)), in: glucose).map(mmol),
                after3hMmol: reading(near: start.addingTimeInterval(.hours(3)), in: glucose).map(mmol),
                lowestWithin4hMmol: after.map(\.mgdl).min().map(mmol),
                flags: flags,
                bolusMinutesAfterStart: mealBoluses.first.map { Int(($0.date.timeIntervalSince(start) / 60).rounded()) }
            )
        }
    }

    // MARK: Loop's forecast

    /// Actual minus forecast, in mmol/L, for each forecast whose hour (or two) has come.
    static func forecastErrors(_ forecasts: [LoopForecastCheck], glucose: [NightscoutGlucoseReading], hours: Int) -> [(date: Date, mmol: Double)] {
        forecasts.compactMap { forecast in
            guard let predicted = hours == 1 ? forecast.in60Mgdl : forecast.in120Mgdl,
                  let actual = reading(near: forecast.date.addingTimeInterval(.hours(Double(hours))), in: glucose)
            else { return nil }
            return (forecast.date, (actual - predicted) / 18.0182)
        }
    }

    // MARK: All of it

    static func longTerm(history: NightscoutHistory, advice: [AIDoseAdviceRecord], days: Int, now: Date, calendar: Calendar = .current) -> GlucoseInsightLongTerm {
        let start = now.addingTimeInterval(-.hours(24 * Double(days)))
        let weekStart = now.addingTimeInterval(-.hours(24 * 7))
        let glucose = history.glucose.filter { $0.date >= start && $0.date <= now }.sorted { $0.date < $1.date }
        let treatments = history.treatments.filter { $0.date >= start && $0.date <= now }
        let meals = Self.meals(glucose: glucose, treatments: treatments, now: now, calendar: calendar).filter { !$0.flags.contains(.unfinished) }
        let errors1h = forecastErrors(history.forecasts, glucose: glucose, hours: 1)
        let errors2h = forecastErrors(history.forecasts, glucose: glucose, hours: 2)

        func hour(_ date: Date) -> Int { calendar.component(.hour, from: date) }

        let parts = dayparts.map { part -> GlucoseInsightDaypart in
            let inPart = glucose.filter { part.hours.contains(hour($0.date)) }
            let clean = meals.filter { $0.daypart == part.name && $0.isClean }
            let gramsPerUnit = clean.filter { $0.bolusUnits > 0 }.map { $0.carbsGrams / $0.bolusUnits }
            let rises = clean.compactMap { meal in meal.peakMmol.flatMap { peak in meal.startMmol.map { peak - $0 } } }
            let changes = clean.compactMap { meal in meal.after3hMmol.flatMap { after in meal.startMmol.map { after - $0 } } }
            let partErrors1h = errors1h.filter { part.hours.contains(hour($0.date)) }.map(\.mmol)
            let partErrors2h = errors2h.filter { part.hours.contains(hour($0.date)) }.map(\.mmol)
            return GlucoseInsightDaypart(
                name: part.name,
                last7Days: period(inPart.filter { $0.date >= weekStart }),
                last30Days: period(inPart),
                loopForecastError1hMmol: median(partErrors1h).map(round1),
                loopForecastError2hMmol: median(partErrors2h).map(round1),
                forecastChecks: partErrors1h.count,
                cleanMeals: clean.count,
                medianGramsPerUnit: median(gramsPerUnit).map(round1),
                medianRiseMmol: median(rises).map(round1),
                median3hChangeMmol: median(changes).map(round1),
                lowAfterMealPercent: percent(clean.filter { ($0.lowestWithin4hMmol ?? 99) < 3.9 }.count, of: clean.count),
                highAt3hPercent: percent(clean.filter { ($0.after3hMmol ?? 0) > 10 }.count, of: clean.filter { $0.after3hMmol != nil }.count)
            )
        }

        let daytime = glucose.filter { (9..<15).contains(hour($0.date)) }
        let isWeekend: (Date) -> Bool = { calendar.isDateInWeekend($0) }

        let adviceOutcomes = advice.filter { $0.date >= start }.map { record -> GlucoseInsightAdvice in
            let finished = now >= record.date.addingTimeInterval(.hours(4))
            let after = glucose.filter { $0.date >= record.date && $0.date <= record.date.addingTimeInterval(.hours(4)) }
            return GlucoseInsightAdvice(
                date: record.date,
                loopUnits: record.loopUnits,
                suggestedUnits: record.suggestedUnits,
                accepted: record.accepted,
                after3hMmol: finished ? reading(near: record.date.addingTimeInterval(.hours(3)), in: glucose).map(mmol) : nil,
                lowestWithin4hMmol: finished ? after.map(\.mgdl).min().map(mmol) : nil
            )
        }

        let patternStart = max(start, now.addingTimeInterval(-.hours(24 * 14)))
        let patterns = Self.patterns(
            glucose: glucose.filter { $0.date >= patternStart },
            treatments: treatments.filter { $0.date >= patternStart },
            meals: meals.filter { $0.date >= patternStart },
            calendar: calendar
        )

        // Whole days, the last two weeks, and seven-day blocks back from now.
        let today = calendar.startOfDay(for: now)
        let recentDays: [GlucoseInsightDay] = (1...14).reversed().compactMap { back in
            guard let dayStart = calendar.date(byAdding: .day, value: -back, to: today),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart),
                  dayStart >= start
            else { return nil }
            return day(from: dayStart, to: dayEnd, glucose: glucose, treatments: treatments)
        }
        let weeks: [GlucoseInsightWeek] = (0..<min(4, days / 7)).reversed().compactMap { back in
            let end = now.addingTimeInterval(-.hours(24 * 7 * Double(back)))
            let from = end.addingTimeInterval(-.hours(24 * 7))
            let inWeek = glucose.filter { $0.date >= from && $0.date < end }
            // At least half the week's readings.
            guard inWeek.count >= 7 * 144, let period = period(inWeek) else { return nil }
            let weekTreatments = treatments.filter { $0.date >= from && $0.date < end }
            return GlucoseInsightWeek(
                end: end,
                period: period,
                carbsGramsPerDay: (weekTreatments.compactMap(\.carbs).reduce(0, +) / 7).rounded(),
                bolusUnitsPerDay: round1(weekTreatments.filter { !$0.isAutomatic }.compactMap(\.insulin).reduce(0, +) / 7)
            )
        }

        return GlucoseInsightLongTerm(
            days: days,
            last7Days: period(glucose.filter { $0.date >= weekStart }),
            earlierDays: period(glucose.filter { $0.date < weekStart }),
            dayparts: parts,
            weekdayDaytime: period(daytime.filter { !isWeekend($0.date) }),
            weekendDaytime: period(daytime.filter { isWeekend($0.date) }),
            averageDailyCarbsGrams: (treatments.compactMap(\.carbs).reduce(0, +) / Double(days)).rounded(),
            averageDailyBolusUnits: round1(treatments.filter { !$0.isAutomatic }.compactMap(\.insulin).reduce(0, +) / Double(days)),
            meals: Array(meals.suffix(maximumMeals)),
            advice: adviceOutcomes,
            patterns: patterns,
            recentDays: recentDays,
            weeks: weeks,
            computedAt: now
        )
    }

    /// Hours over 10, counting each reading until the next (at most ten minutes).
    static func hoursAboveTen(_ readings: [NightscoutGlucoseReading]) -> Double {
        var minutes = 0.0
        for (reading, next) in zip(readings, readings.dropFirst()) where reading.mgdl > rangeMgdl.upperBound {
            minutes += min(next.date.timeIntervalSince(reading.date), .minutes(10)) / 60
        }
        return round1(minutes / 60)
    }

    static func soFar(_ treatments: [NightscoutTreatment]) -> GlucoseInsightSoFar {
        GlucoseInsightSoFar(
            carbsGrams: treatments.compactMap(\.carbs).reduce(0, +).rounded(),
            bolusUnits: round1(treatments.filter { !$0.isAutomatic }.compactMap(\.insulin).reduce(0, +)),
            automaticUnits: round1(treatments.filter(\.isAutomatic).compactMap(\.insulin).reduce(0, +))
        )
    }

    /// A whole day, or nil with less than half of its readings.
    static func day(from dayStart: Date, to dayEnd: Date, glucose: [NightscoutGlucoseReading], treatments: [NightscoutTreatment]) -> GlucoseInsightDay? {
        let readings = glucose.filter { $0.date >= dayStart && $0.date < dayEnd }.sorted { $0.date < $1.date }
        guard readings.count >= 144, let period = period(readings) else { return nil }
        let totals = soFar(treatments.filter { $0.date >= dayStart && $0.date < dayEnd })
        return GlucoseInsightDay(
            date: dayStart,
            timeInRangePercent: period.timeInRangePercent,
            meanMmol: period.meanMmol,
            lowEpisodes: period.lowEpisodes,
            hoursAboveTen: hoursAboveTen(readings),
            carbsGrams: totals.carbsGrams,
            bolusUnits: totals.bolusUnits,
            automaticUnits: totals.automaticUnits
        )
    }

    // MARK: Patterns and suggestions

    /// A settings change is only suggested on a pattern seen this many days.
    static let minimumPatternDays = 3
    /// The most a suggestion may change a setting, as a share of it.
    static let maximumSuggestedChange = 0.2

    static func patterns(glucose: [NightscoutGlucoseReading], treatments: [NightscoutTreatment], meals: [GlucoseInsightMeal], calendar: Calendar) -> [GlucoseInsightPattern] {
        func day(_ date: Date) -> Date { calendar.startOfDay(for: date) }
        func hour(_ date: Date) -> Int { calendar.component(.hour, from: date) }

        return dayparts.map { part in
            let inPart = glucose.filter { part.hours.contains(hour($0.date)) }
            let byDay = Dictionary(grouping: inPart) { day($0.date) }
            // At least a third of the part's readings (one every five minutes).
            let enough = byDay.filter { $0.value.count >= part.hours.count * 4 }
            let clean = meals.filter { $0.daypart == part.name && $0.isClean }
            let highAfterMeal = Set(clean.filter { ($0.after3hMmol ?? 0) > 10 }.map { day($0.date) })
            let lowAfterMeal = Set(clean.filter { ($0.lowestWithin4hMmol ?? 99) < 3.9 }.map { day($0.date) })
            let lowDays = Set(lowEpisodeStarts(inPart).map(day))
            let highDays = enough.filter { $0.value.map(\.mgdl).reduce(0, +) / Double($0.value.count) > rangeMgdl.upperBound }

            var rising: Int?
            var falling: Int?
            if part.hours.lowerBound == 0 {
                var up = 0
                var down = 0
                for night in enough.keys {
                    // Carbs from 21:00 the evening before still move the night.
                    let quietFrom = night.addingTimeInterval(-.hours(3))
                    let quietTo = night.addingTimeInterval(.hours(6))
                    guard !treatments.contains(where: { ($0.carbs ?? 0) > 0 && $0.date >= quietFrom && $0.date < quietTo }),
                          let start = reading(near: night.addingTimeInterval(.minutes(30)), in: glucose),
                          let end = reading(near: night.addingTimeInterval(.minutes(330)), in: glucose)
                    else { continue }
                    let change = mmol(end) - mmol(start)
                    if change >= 2.5 { up += 1 }
                    if change <= -2.5 { down += 1 }
                }
                rising = up
                falling = down
            }

            return GlucoseInsightPattern(
                daypart: part.name,
                daysWithData: enough.count,
                highAfterMealDays: highAfterMeal.count,
                lowAfterMealDays: lowAfterMeal.count,
                lowDays: lowDays.count,
                highDays: highDays.count,
                risingNights: rising,
                fallingNights: falling
            )
        }
    }

    /// The AI's suggestions that the patterns bear out: in the direction the days show, at least
    /// `minimumPatternDays` of them, from the setting as it is now and by no more than a fifth.
    /// Anything else is dropped, so a suggestion never rests on the model's word alone.
    static func validSuggestions(_ suggestions: [GlucoseInsightSuggestion], patterns: [GlucoseInsightPattern], therapy: [GlucoseInsightTherapy]) -> [GlucoseInsightSuggestion] {
        suggestions.compactMap { suggestion in
            guard let pattern = patterns.first(where: { $0.daypart == suggestion.daypart }),
                  let settings = therapy.first(where: { $0.daypart == suggestion.daypart }),
                  let part = dayparts.first(where: { $0.name == suggestion.daypart })
            else { return nil }

            let current: Double?
            switch suggestion.setting {
            case .carbRatio: current = settings.carbRatioGramsPerUnit
            case .insulinSensitivity: current = settings.insulinSensitivityMmolPerUnit
            case .basalRate: current = settings.basalRateUnitsPerHour
            }
            guard let current, current > 0, suggestion.proposed > 0, suggestion.proposed != current else { return nil }

            var result = suggestion
            result.current = current
            result.startHour = part.hours.lowerBound
            result.endHour = part.hours.upperBound
            let limit = current * maximumSuggestedChange
            let proposed = min(max(suggestion.proposed, current - limit), current + limit)
            switch suggestion.setting {
            case .carbRatio: result.proposed = (proposed * 2).rounded() / 2
            case .insulinSensitivity: result.proposed = round1(proposed)
            case .basalRate: result.proposed = (proposed * 20).rounded() / 20
            }
            guard result.proposed != current else { return nil }

            let evidence: Int
            switch (suggestion.setting, result.givesMoreInsulin) {
            case (.carbRatio, true):
                evidence = pattern.lowAfterMealDays <= 1 ? pattern.highAfterMealDays : 0
            case (.carbRatio, false):
                evidence = pattern.lowAfterMealDays
            case (.insulinSensitivity, true):
                evidence = pattern.lowDays <= 1 ? max(pattern.highAfterMealDays, pattern.highDays, pattern.risingNights ?? 0) : 0
            case (.insulinSensitivity, false):
                evidence = pattern.lowDays
            case (.basalRate, true):
                evidence = pattern.lowDays <= 1 ? max(pattern.risingNights ?? 0, pattern.highDays) : 0
            case (.basalRate, false):
                evidence = max(pattern.fallingNights ?? 0, pattern.lowDays)
            }
            guard evidence >= minimumPatternDays else { return nil }
            result.evidenceDays = evidence
            return result
        }
    }

    /// A day going clearly worse than usual: worth the stronger model for today's text.
    static func isOffDay(_ today: GlucoseInsightToday, longTerm: GlucoseInsightLongTerm?) -> Bool {
        // At least three hours of readings.
        guard let period = today.period, period.readings >= 36 else { return false }
        if today.hoursAboveTen >= 3 || today.lowEpisodeStarts.count >= 2 { return true }
        if let usual = longTerm?.last7Days, period.timeInRangePercent <= usual.timeInRangePercent - 15 { return true }
        return false
    }

    /// How the setting stands against the suggestion now. Values are held to the steps the
    /// insight shows them in, as `therapy` is.
    static func state(of suggestion: GlucoseInsightSuggestion, therapy: [GlucoseInsightTherapy]) -> GlucoseInsightSuggestion.State? {
        guard let settings = therapy.first(where: { $0.daypart == suggestion.daypart }) else { return nil }
        let now: Double?
        let step: Double
        switch suggestion.setting {
        case .carbRatio:
            now = settings.carbRatioGramsPerUnit
            step = 0.25
        case .insulinSensitivity:
            now = settings.insulinSensitivityMmolPerUnit
            step = 0.05
        case .basalRate:
            now = settings.basalRateUnitsPerHour
            step = 0.025
        }
        guard let now else { return nil }
        if abs(now - suggestion.current) <= step { return .open }
        if abs(now - suggestion.proposed) <= step { return .done }
        return .changed
    }

    /// The suggestions with `state` set from the settings as they are now.
    static func withStates(_ suggestions: [GlucoseInsightSuggestion], therapy: [GlucoseInsightTherapy]) -> [GlucoseInsightSuggestion] {
        suggestions.map { suggestion in
            var suggestion = suggestion
            suggestion.state = state(of: suggestion, therapy: therapy)
            return suggestion
        }
    }

    static func today(history: NightscoutHistory, now: Date, calendar: Calendar = .current) -> GlucoseInsightToday {
        let startOfDay = calendar.startOfDay(for: now)
        let glucose = history.glucose.filter { $0.date >= startOfDay && $0.date <= now }.sorted { $0.date < $1.date }
        // Meals from late yesterday evening still count for this morning's glucose, but only today's are listed.
        let treatments = history.treatments.filter { $0.date >= startOfDay.addingTimeInterval(-.hours(4)) && $0.date <= now }
        let glucoseForMeals = history.glucose.filter { $0.date >= startOfDay.addingTimeInterval(-.hours(4)) && $0.date <= now }
        let meals = Self.meals(glucose: glucoseForMeals, treatments: treatments, now: now, calendar: calendar).filter { $0.date >= startOfDay }

        // Each part of the day so far, against the same hours the seven days before.
        let weekBefore = history.glucose.filter { $0.date >= startOfDay.addingTimeInterval(-.hours(24 * 7)) && $0.date < startOfDay }
        let parts: [GlucoseInsightTodayPart] = dayparts.compactMap { part in
            let inPart = { (reading: NightscoutGlucoseReading) in part.hours.contains(calendar.component(.hour, from: reading.date)) }
            guard let todayPeriod = period(glucose.filter(inPart)), todayPeriod.readings >= 6 else { return nil }
            return GlucoseInsightTodayPart(daypart: part.name, today: todayPeriod, usual: period(weekBefore.filter(inPart)))
        }

        // What had been eaten and given by this time of day, on average, the two weeks before.
        let secondsIntoDay = now.timeIntervalSince(startOfDay)
        let earlierDays: [GlucoseInsightSoFar] = (1...14).compactMap { back in
            guard let dayStart = calendar.date(byAdding: .day, value: -back, to: startOfDay),
                  history.glucose.contains(where: { $0.date >= dayStart && $0.date < dayStart.addingTimeInterval(secondsIntoDay) })
            else { return nil }
            return soFar(history.treatments.filter { $0.date >= dayStart && $0.date < dayStart.addingTimeInterval(secondsIntoDay) })
        }
        let usualSoFar = earlierDays.isEmpty ? nil : GlucoseInsightSoFar(
            carbsGrams: (earlierDays.map(\.carbsGrams).reduce(0, +) / Double(earlierDays.count)).rounded(),
            bolusUnits: round1(earlierDays.map(\.bolusUnits).reduce(0, +) / Double(earlierDays.count)),
            automaticUnits: round1(earlierDays.map(\.automaticUnits).reduce(0, +) / Double(earlierDays.count))
        )

        // Today's forecast misses, against the usual for the same hours over the last two weeks.
        let allErrors = forecastErrors(history.forecasts, glucose: history.glucose, hours: 1)
        let todayErrors = allErrors.filter { $0.date >= startOfDay }
        let hoursToday = Set(todayErrors.map { calendar.component(.hour, from: $0.date) })
        let usual = allErrors.filter { $0.date < startOfDay && hoursToday.contains(calendar.component(.hour, from: $0.date)) }
        let todayError = todayErrors.count >= 3 ? median(todayErrors.map(\.mmol)) : nil
        let usualError = todayErrors.count >= 3 ? median(usual.map(\.mmol)) : nil

        return GlucoseInsightToday(
            period: period(glucose),
            lowEpisodeStarts: lowEpisodeStarts(glucose),
            hoursAboveTen: hoursAboveTen(glucose),
            meals: meals,
            loopForecastError1hMmol: todayError.map(round1),
            usualForecastError1hMmol: usualError.map(round1),
            forecastDeviationMmol: todayError.flatMap { today in usualError.map { round1(today - $0) } },
            dayparts: parts,
            soFar: soFar(history.treatments.filter { $0.date >= startOfDay && $0.date <= now }),
            usualSoFar: usualSoFar,
            hoursSinceSiteChange: history.lastSiteChange.flatMap { $0 <= now ? round1(now.timeIntervalSince($0) / 3600) : nil },
            computedAt: now
        )
    }

    // MARK: Similar meals

    /// The finished meals most like this one: the same part of the day and hour, the same food, a
    /// similar amount of carbs, and clean outcomes and recent ones first.
    static func similarMeals(to carbs: Double, foodType: String?, at date: Date, in meals: [GlucoseInsightMeal], count: Int = 5, calendar: Calendar = .current) -> [GlucoseInsightMeal] {
        let daypart = daypartName(date, calendar: calendar)
        let minuteOfDay = { (date: Date) -> Double in
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        }
        let words = foodWords(foodType)

        func score(_ meal: GlucoseInsightMeal) -> Double {
            var score = 0.0
            if meal.daypart == daypart { score += 3 }
            let minutes = abs(minuteOfDay(meal.date) - minuteOfDay(date))
            score -= min(minutes, 1440 - minutes) / 120
            if !words.isEmpty, !words.isDisjoint(with: meal.foods.reduce(into: Set<String>()) { $0.formUnion(foodWords($1)) }) {
                score += 3
            }
            if carbs > 0, meal.carbsGrams > 0 {
                score -= abs(log(meal.carbsGrams / carbs)) * 2
            }
            if meal.isClean { score += 1.5 }
            score -= date.timeIntervalSince(meal.date) / .hours(24 * 30)
            return score
        }

        return Array(meals.filter { !$0.flags.contains(.unfinished) }.sorted { score($0) > score($1) }.prefix(count))
    }

    /// Lowercased words and emoji of a food type, "🍕 Pizza m/ ost" → {"🍕", "pizza", "ost"}.
    static func foodWords(_ foodType: String?) -> Set<String> {
        guard let foodType else { return [] }
        var words = Set<String>()
        for word in foodType.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "/" || $0 == "&" }) {
            let text = String(word)
            if text.count >= 3 || text.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) {
                words.insert(text)
            }
        }
        return words
    }
}

// MARK: - Turning a suggestion on

/// One stretch of the day a suggestion changes, shown before it is turned on.
struct GlucoseInsightScheduleChange: Equatable {
    /// Seconds from midnight.
    var start: TimeInterval
    var end: TimeInterval
    var from: Double
    var to: Double
}

/// A suggestion that was turned on, with the schedule as it was, so it can be undone.
struct GlucoseInsightActivation: Codable, Equatable {
    struct Item: Codable, Equatable {
        /// Seconds from midnight.
        var start: TimeInterval
        var value: Double
    }

    var suggestion: GlucoseInsightSuggestion
    var date: Date
    /// In the suggestion's unit: g/U, mmol/L/U or U/h.
    var previousItems: [Item]
    var newItems: [Item]

    func matches(_ suggestion: GlucoseInsightSuggestion) -> Bool {
        self.suggestion.setting == suggestion.setting
            && self.suggestion.daypart == suggestion.daypart
            && self.suggestion.current == suggestion.current
            && self.suggestion.proposed == suggestion.proposed
            && self.suggestion.dayKind == suggestion.dayKind
    }
}

extension GlucoseInsightActivation.Item {
    init(_ item: RepeatingScheduleValue<Double>) {
        self.init(start: item.startTime, value: item.value)
    }

    var scheduleValue: RepeatingScheduleValue<Double> {
        RepeatingScheduleValue(startTime: start, value: value)
    }
}

extension GlucoseInsight {
    /// The schedule with the suggestion's hours scaled by proposed / current. Each stretch inside the
    /// hours keeps its shape, so the stretch the suggestion was read from gets just the proposed value
    /// and no stretch moves by more, in proportion, than the suggestion does. Values are in the
    /// suggestion's unit (mmol/L/U for sensitivity). Nil when nothing would change, or when the
    /// setting is no longer what the suggestion was made from.
    static func applying(_ suggestion: GlucoseInsightSuggestion, to items: [RepeatingScheduleValue<Double>]) -> (items: [RepeatingScheduleValue<Double>], changes: [GlucoseInsightScheduleChange])? {
        let day = TimeInterval(24 * 3600)
        let start = TimeInterval(suggestion.startHour * 3600)
        let end = TimeInterval(suggestion.endHour * 3600)
        let sorted = items.sorted { $0.startTime < $1.startTime }
        guard let first = sorted.first, suggestion.current > 0, suggestion.proposed > 0, start < end, end <= day else {
            return nil
        }
        let factor = suggestion.proposed / suggestion.current

        func value(at time: TimeInterval) -> Double {
            sorted.last { $0.startTime <= time }?.value ?? first.value
        }
        // Only from the setting the suggestion was made from: the value in the middle of its hours.
        // `current` was rounded as the insight shows it, so the value is held to that step.
        let step: Double
        switch suggestion.setting {
        case .carbRatio: step = 0.001
        case .insulinSensitivity: step = 0.05
        case .basalRate: step = 0.005
        }
        guard abs(value(at: (start + end) / 2) - suggestion.current) <= step + 1e-9 else {
            return nil
        }

        var starts = Set(sorted.map(\.startTime))
        starts.insert(0)
        starts.insert(start)
        if end < day {
            starts.insert(end)
        }
        let breaks = starts.filter { $0 >= 0 && $0 < day }.sorted()

        var result: [RepeatingScheduleValue<Double>] = []
        var changes: [GlucoseInsightScheduleChange] = []
        for (index, time) in breaks.enumerated() {
            let old = value(at: time)
            var new = old
            if time >= start && time < end {
                new = rounded(old * factor, for: suggestion.setting)
            }
            if abs(new - old) > 1e-9 {
                let stretchEnd = index + 1 < breaks.count ? breaks[index + 1] : day
                if var last = changes.last, last.end == time, last.from == old, last.to == new {
                    last.end = stretchEnd
                    changes[changes.count - 1] = last
                } else {
                    changes.append(GlucoseInsightScheduleChange(start: time, end: stretchEnd, from: old, to: new))
                }
            }
            if result.last?.value != new {
                result.append(RepeatingScheduleValue(startTime: time, value: new))
            }
        }
        guard !changes.isEmpty else { return nil }
        return (result, changes)
    }

    /// To the steps the suggestions are given in: half grams, tenths of mmol/L, 0.05 U/h (never 0).
    static func rounded(_ value: Double, for setting: GlucoseInsightSuggestion.Setting) -> Double {
        switch setting {
        case .carbRatio: return (value * 2).rounded() / 2
        case .insulinSensitivity: return round1(value)
        case .basalRate: return value > 0 ? max(0.05, (value * 20).rounded() / 20) : 0
        }
    }
}
