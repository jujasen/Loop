//
//  InsightAnalysis.swift
//  Loop
//
//  The insight's numbers, worked out in code so the AI explains them instead of guessing them
//  (Julia, 28 November 2026: the old insight kept saying the bolus came late, said not to give
//  more insulin when he needed it, and almost never suggested a setting).
//
//  - Days are kindergarten days or home days. On a kindergarten day the meals come at fixed times
//    (08:30, 11, 14 by default), close enough that glucose has not come down before the next one.
//    Each meal is therefore followed until the next meal starts, not for a fixed three hours: the
//    old analysis threw such meals out as "extra carbs" and so found no pattern.
//  - Settings suggestions come from these patterns in code, with the days they rest on.
//  - "Now" is compared with the moments most like it in the last four weeks, and what followed
//    with and without a correction.
//

import Foundation
import LoopKit

// MARK: - What the family has told it

struct InsightProfile: Codable, Equatable {
    struct MealSlot: Codable, Equatable, Hashable, Identifiable {
        var id: String
        var name: String
        var minuteOfDay: Int
    }

    struct Note: Codable, Equatable, Hashable, Identifiable {
        enum Source: String, Codable {
            /// Written by the family.
            case family
            /// Proposed by the AI and confirmed by the family.
            case learned
        }

        var id = UUID().uuidString
        var text: String
        var source: Source
        var date: Date
    }

    /// Calendar weekdays with kindergarten (1 is Sunday, 2 Monday).
    var kindergartenWeekdays: [Int] = [2, 3, 4, 5, 6]
    var kindergartenMeals: [MealSlot] = InsightProfile.defaultMeals
    /// What the insight must take as given about him.
    var notes: [Note] = InsightProfile.defaultNotes
    /// Learned by the AI, waiting for a yes before it is used.
    var proposed: [Note] = []
    /// What the AI proposed and the family said no to, so it is not proposed again.
    var dismissed: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = InsightProfile()
        kindergartenWeekdays = try container.decodeIfPresent([Int].self, forKey: .kindergartenWeekdays) ?? standard.kindergartenWeekdays
        kindergartenMeals = try container.decodeIfPresent([MealSlot].self, forKey: .kindergartenMeals) ?? standard.kindergartenMeals
        notes = try container.decodeIfPresent([Note].self, forKey: .notes) ?? standard.notes
        proposed = try container.decodeIfPresent([Note].self, forKey: .proposed) ?? []
        dismissed = try container.decodeIfPresent([String].self, forKey: .dismissed) ?? []
    }

    static let defaultMeals = [
        MealSlot(id: "kg-breakfast", name: "Frokost", minuteOfDay: 8 * 60 + 30),
        MealSlot(id: "kg-lunch", name: "Lunsj", minuteOfDay: 11 * 60),
        MealSlot(id: "kg-snack", name: "Mellommåltid", minuteOfDay: 14 * 60),
    ]

    static let defaultNotes = [
        Note(
            id: "bolus-at-entry",
            text: "Bolusen gis når maten legges inn, rett før eller idet han begynner å spise. Spiser han mer, legges det til underveis, i samme måltid eller som et nytt måltid.",
            source: .family,
            date: Date(timeIntervalSince1970: 1_795_824_000)
        ),
    ]

    var sortedMeals: [MealSlot] { kindergartenMeals.sorted { $0.minuteOfDay < $1.minuteOfDay } }
}

extension UserDefaults {
    private static let insightProfileKey = "com.loopkit.Loop.insightProfile"

    var insightProfile: InsightProfile {
        get {
            guard let data = data(forKey: Self.insightProfileKey) else { return InsightProfile() }
            return (try? JSONDecoder().decode(InsightProfile.self, from: data)) ?? InsightProfile()
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: Self.insightProfileKey) }
    }
}

// MARK: - The numbers

enum InsightDayKind: String, Codable {
    case kindergarten
    case home
}

/// One meal, followed until the next meal starts (or three hours).
struct InsightMealEpisode: Codable, Equatable {
    var date: Date
    var dayKind: InsightDayKind
    /// A kindergarten meal's slot, or the part of the day on a home day.
    var slotID: String
    var slotName: String
    var carbsGrams: Double
    var foods: [String]
    /// Insulin given by hand within 20 minutes before to 5 minutes after each entry.
    var bolusAtEntriesUnits: Double
    /// All insulin given by hand for the meal.
    var bolusUnits: Double
    var automaticUnits: Double
    var startMmol: Double?
    var peakMmol: Double?
    /// At the start of the next meal, or three hours on.
    var endMmol: Double?
    var lowestMmol: Double?
    var end: Date
    var endIsNextMeal: Bool
    var minutesAboveTen: Int
    /// 10 g or more entered with no bolus at any of the meal's entries, and the first bolus 15+
    /// minutes later. Food added as he eats, with its bolus, is how the family does it, not late.
    var lateBolusMinutes: Int?

    var gramsPerUnit: Double? { bolusUnits > 0 ? carbsGrams / bolusUnits : nil }
    var endsHigh: Bool { (endMmol ?? 0) > 10 }
    var wentLow: Bool { (lowestMmol ?? 99) < 3.9 }
}

/// A meal slot over the last weeks: kindergarten lunch, or lunch on home days.
struct InsightSlotSummary: Codable, Equatable, Identifiable {
    var id: String { dayKind.rawValue + "-" + slotID }
    var dayKind: InsightDayKind
    var slotID: String
    var slotName: String
    /// "08:30" for a kindergarten meal, "10–13" for a part of a home day.
    var timeLabel: String
    var days: Int
    var endHighDays: Int
    var lowDays: Int
    var medianStartMmol: Double?
    var medianPeakMmol: Double?
    var medianEndMmol: Double?
    var medianCarbsGrams: Double?
    var medianGramsPerUnit: Double?
    /// The carb ratio in Loop at the slot's usual time.
    var settingGramsPerUnit: Double?
    /// Most often "at the next meal": what the end is.
    var endsAtNextMeal: Bool
    /// Glucose at the end, one per day, oldest first (the last ten such days).
    var recentEnds: [Double?]
    /// Earliest and latest start hour seen, for the hours a suggestion would change.
    var firstHour: Int
    var lastHour: Int
}

/// Whether bolus timing is a problem, worked out so the AI does not have to guess.
struct InsightBolusTiming: Codable, Equatable {
    var entries: Int
    var withBolusAtEntry: Int
    /// Meals with a late bolus, newest last.
    var lateMeals: [Date]
}

struct InsightNights: Codable, Equatable {
    var nights: Int
    var rising: Int
    var falling: Int
    var lowNights: Int
    var medianChangeMmol: Double?
    /// Nights without food left out because he came into them high or with correction insulin
    /// on board; nil from a build before 9 December 2026.
    var carriedNights: Int? = nil
}

struct InsightAnalysisReport: Codable, Equatable {
    var computedAt: Date
    var days: Int
    var kindergartenDays: Int
    var homeDays: Int
    var todayKind: InsightDayKind
    var slots: [InsightSlotSummary]
    var bolusTiming: InsightBolusTiming
    var nights: InsightNights?
    var recommendations: [GlucoseInsightSuggestion]
    var todayMeals: [InsightMealEpisode]
}

enum InsightAnalysis {
    /// Days the patterns are read from.
    static let days = 21
    static let minimumSlotDays = 5
    /// Entries this close are one meal: a smoothie added to breakfast.
    static let entryGap: TimeInterval = .minutes(40)
    /// A meal is followed until the next one, if it starts within this long.
    static let longestEpisode: TimeInterval = .hours(4)
    static let plainEpisode: TimeInterval = .hours(3)
    /// A kindergarten meal entered this close to its time belongs to it.
    static let slotMargin = 45
    /// From this hour he is at home every day, so meals after it count as home meals.
    static let homeFromHour = 17

    /// Parts of a home day, and of a kindergarten day outside its meals.
    static let homeSlots: [(id: String, name: String, hours: Range<Int>)] = [
        ("night", "Natt", 0..<5),
        ("breakfast", "Frokost", 5..<10),
        ("lunch", "Lunsj", 10..<13),
        ("afternoon", "Ettermiddag", 13..<17),
        ("dinner", "Middag", 17..<20),
        ("evening", "Kveld", 20..<24),
    ]

    static func mmol(_ mgdl: Double) -> Double { GlucoseInsight.mmol(mgdl) }
    static func round1(_ value: Double) -> Double { GlucoseInsight.round1(value) }

    static func minuteOfDay(_ date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    // MARK: Meals

    struct MealGroup {
        var entries: [NightscoutTreatment]
        var start: Date { entries[0].date }
        var last: Date { entries[entries.count - 1].date }
        var carbs: Double { entries.compactMap(\.carbs).reduce(0, +) }
    }

    /// Carbs entered under 5 with no bolus near them are for a low, not a meal.
    static func isLowTreatment(_ entry: NightscoutTreatment, glucose: [NightscoutGlucoseReading], boluses: [NightscoutTreatment]) -> Bool {
        guard let mgdl = GlucoseInsight.reading(near: entry.date, in: glucose), mgdl < GlucoseInsight.treatmentCarbsBelowMgdl else { return false }
        return !boluses.contains { $0.date >= entry.date.addingTimeInterval(-.minutes(20)) && $0.date <= entry.date.addingTimeInterval(.minutes(30)) }
    }

    static func mealGroups(treatments: [NightscoutTreatment], glucose: [NightscoutGlucoseReading]) -> [MealGroup] {
        let sorted = treatments.sorted { $0.date < $1.date }
        let boluses = sorted.filter { !$0.isAutomatic && ($0.insulin ?? 0) > 0 }
        var groups: [MealGroup] = []
        for entry in sorted where (entry.carbs ?? 0) > 0 && !isLowTreatment(entry, glucose: glucose, boluses: boluses) {
            if let last = groups.last, entry.date.timeIntervalSince(last.last) <= entryGap {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append(MealGroup(entries: [entry]))
            }
        }
        return groups
    }

    static func isKindergartenWeekday(_ date: Date, profile: InsightProfile, calendar: Calendar) -> Bool {
        profile.kindergartenWeekdays.contains(calendar.component(.weekday, from: date))
    }

    /// The kindergarten meal an entry at `date` belongs to, if any.
    static func kindergartenSlot(_ date: Date, profile: InsightProfile, calendar: Calendar) -> InsightProfile.MealSlot? {
        let minute = minuteOfDay(date, calendar: calendar)
        return profile.sortedMeals
            .filter { abs($0.minuteOfDay - minute) <= slotMargin }
            .min { abs($0.minuteOfDay - minute) < abs($1.minuteOfDay - minute) }
    }

    /// A kindergarten day: a kindergarten weekday with meals at two or more of its times.
    static func dayKind(of day: Date, groups: [MealGroup], profile: InsightProfile, calendar: Calendar) -> InsightDayKind {
        guard isKindergartenWeekday(day, profile: profile, calendar: calendar) else { return .home }
        let slots = Set(groups.filter { calendar.isDate($0.start, inSameDayAs: day) }.compactMap { kindergartenSlot($0.start, profile: profile, calendar: calendar)?.id })
        return slots.count >= min(2, profile.kindergartenMeals.count) ? .kindergarten : .home
    }

    static func homeSlot(_ date: Date, calendar: Calendar) -> (id: String, name: String, hours: Range<Int>) {
        let hour = calendar.component(.hour, from: date)
        return homeSlots.first { $0.hours.contains(hour) } ?? homeSlots[0]
    }

    static func episodes(history: NightscoutHistory, profile: InsightProfile, from start: Date, now: Date, calendar: Calendar) -> [InsightMealEpisode] {
        let glucose = history.glucose.filter { $0.date >= start.addingTimeInterval(-.hours(1)) && $0.date <= now }.sorted { $0.date < $1.date }
        let treatments = history.treatments.filter { $0.date >= start.addingTimeInterval(-.hours(1)) && $0.date <= now }.sorted { $0.date < $1.date }
        let boluses = treatments.filter { !$0.isAutomatic && ($0.insulin ?? 0) > 0 }
        let automatic = treatments.filter { $0.isAutomatic && ($0.insulin ?? 0) > 0 }
        let groups = mealGroups(treatments: treatments, glucose: glucose).filter { $0.start >= start }

        var kinds: [Date: InsightDayKind] = [:]
        func kind(_ date: Date) -> InsightDayKind {
            let day = calendar.startOfDay(for: date)
            if let known = kinds[day] { return known }
            let found = dayKind(of: day, groups: groups, profile: profile, calendar: calendar)
            kinds[day] = found
            return found
        }

        return groups.enumerated().map { index, group in
            // A little extra to lift a dip, or a taste, does not end a big meal: on 8 December
            // 2026 a smoothie of 8 g closed 45 g of pasta before it had gone low and then high,
            // and the pasta read as fine.
            let next = groups[(index + 1)...].first { !($0.carbs < smallExtraGrams && $0.carbs < group.carbs / 3) }?.start
            let endIsNextMeal = next.map { $0.timeIntervalSince(group.start) <= longestEpisode } ?? false
            let end = endIsNextMeal ? next! : group.start.addingTimeInterval(plainEpisode)
            let during = glucose.filter { $0.date > group.start && $0.date <= end }

            var atEntries = 0.0
            var counted = Set<Date>()
            for entry in group.entries {
                for bolus in boluses where bolus.date >= entry.date.addingTimeInterval(-.minutes(20)) && bolus.date <= entry.date.addingTimeInterval(.minutes(5)) && !counted.contains(bolus.date) {
                    atEntries += bolus.insulin ?? 0
                    counted.insert(bolus.date)
                }
            }
            let mealBoluses = boluses.filter { $0.date >= group.start.addingTimeInterval(-.minutes(20)) && $0.date <= group.last.addingTimeInterval(.minutes(30)) }

            var late: Int?
            let first = group.entries[0]
            if (first.carbs ?? 0) >= 10, atEntries == 0,
               let firstBolus = boluses.first(where: { $0.date > first.date.addingTimeInterval(.minutes(15)) && $0.date <= first.date.addingTimeInterval(.hours(1)) }) {
                late = Int(firstBolus.date.timeIntervalSince(first.date) / 60)
            }

            var aboveSeconds = 0.0
            for (reading, following) in zip(during, during.dropFirst()) where reading.mgdl > GlucoseInsight.rangeMgdl.upperBound {
                aboveSeconds += min(following.date.timeIntervalSince(reading.date), .minutes(10))
            }

            let dayKind = calendar.component(.hour, from: group.start) >= homeFromHour ? .home : kind(group.start)
            let slot: (id: String, name: String)
            if dayKind == .kindergarten, let kindergarten = kindergartenSlot(group.start, profile: profile, calendar: calendar) {
                slot = (kindergarten.id, kindergarten.name)
            } else {
                let part = homeSlot(group.start, calendar: calendar)
                slot = (part.id, part.name)
            }

            return InsightMealEpisode(
                date: group.start,
                dayKind: dayKind,
                slotID: slot.id,
                slotName: slot.name,
                carbsGrams: group.carbs,
                foods: group.entries.compactMap(\.foodType),
                bolusAtEntriesUnits: (atEntries * 100).rounded() / 100,
                bolusUnits: (mealBoluses.compactMap(\.insulin).reduce(0, +) * 100).rounded() / 100,
                automaticUnits: (automatic.filter { $0.date >= group.start && $0.date <= end }.compactMap(\.insulin).reduce(0, +) * 100).rounded() / 100,
                startMmol: GlucoseInsight.reading(near: group.start, in: glucose).map(mmol),
                peakMmol: during.map(\.mgdl).max().map(mmol),
                endMmol: (during.last { $0.date >= end.addingTimeInterval(-.minutes(10)) } ?? GlucoseInsight.reading(near: end, in: glucose).map { NightscoutGlucoseReading(date: end, mgdl: $0) }).map { mmol($0.mgdl) },
                lowestMmol: during.map(\.mgdl).min().map(mmol),
                end: end,
                endIsNextMeal: endIsNextMeal,
                minutesAboveTen: Int(aboveSeconds / 60),
                lateBolusMinutes: late
            )
        }
    }

    // MARK: Slots

    static func slotSummaries(_ episodes: [InsightMealEpisode], profile: InsightProfile, carbRatioAt: (Int) -> Double?, carbRatioFor: ((InsightDayKind, Int) -> Double?)? = nil, now: Date, calendar: Calendar) -> [InsightSlotSummary] {
        let finished = episodes.filter { $0.end <= now }
        let order: [String] = profile.sortedMeals.map(\.id) + homeSlots.map(\.id)
        let grouped = Dictionary(grouping: finished) { "\($0.dayKind.rawValue)|\($0.slotID)" }

        let summaries: [InsightSlotSummary] = grouped.compactMap { _, meals in
            guard let first = meals.first else { return nil }
            // One per day: the biggest meal in the slot.
            let byDay = Dictionary(grouping: meals) { calendar.startOfDay(for: $0.date) }
                .mapValues { $0.max { $0.carbsGrams < $1.carbsGrams }! }
            let perDay = byDay.values.sorted { $0.date < $1.date }
            let minutes = perDay.map { minuteOfDay($0.date, calendar: calendar) }
            let usualMinute: Int
            let label: String
            if let kindergarten = profile.kindergartenMeals.first(where: { $0.id == first.slotID }), first.dayKind == .kindergarten {
                usualMinute = kindergarten.minuteOfDay
                label = clock(kindergarten.minuteOfDay)
            } else {
                usualMinute = Int(GlucoseInsight.median(minutes.map(Double.init)) ?? 0)
                let hours = homeSlots.first { $0.id == first.slotID }?.hours ?? 0..<24
                label = "\(String(format: "%02d", hours.lowerBound))–\(String(format: "%02d", hours.upperBound))"
            }

            return InsightSlotSummary(
                dayKind: first.dayKind,
                slotID: first.slotID,
                slotName: first.slotName,
                timeLabel: label,
                days: perDay.count,
                endHighDays: perDay.filter(\.endsHigh).count,
                lowDays: perDay.filter(\.wentLow).count,
                medianStartMmol: GlucoseInsight.median(perDay.compactMap(\.startMmol)).map(round1),
                medianPeakMmol: GlucoseInsight.median(perDay.compactMap(\.peakMmol)).map(round1),
                medianEndMmol: GlucoseInsight.median(perDay.compactMap(\.endMmol)).map(round1),
                medianCarbsGrams: GlucoseInsight.median(perDay.map(\.carbsGrams)).map { $0.rounded() },
                medianGramsPerUnit: GlucoseInsight.median(perDay.compactMap(\.gramsPerUnit)).map(round1),
                settingGramsPerUnit: carbRatioFor.map { $0(first.dayKind, usualMinute) } ?? carbRatioAt(usualMinute),
                endsAtNextMeal: perDay.filter(\.endIsNextMeal).count * 2 >= perDay.count,
                recentEnds: perDay.suffix(10).map(\.endMmol),
                firstHour: (minutes.min() ?? usualMinute) / 60,
                lastHour: (minutes.max() ?? usualMinute) / 60
            )
        }
        return summaries.sorted {
            if $0.dayKind != $1.dayKind { return $0.dayKind == .kindergarten }
            return (order.firstIndex(of: $0.slotID) ?? 99) < (order.firstIndex(of: $1.slotID) ?? 99)
        }
    }

    static func bolusTiming(_ episodes: [InsightMealEpisode], treatments: [NightscoutTreatment]) -> InsightBolusTiming {
        let boluses = treatments.filter { !$0.isAutomatic && ($0.insulin ?? 0) > 0 }
        let entries = treatments.filter { ($0.carbs ?? 0) >= 5 }
        let atEntry = entries.filter { entry in
            boluses.contains { $0.date >= entry.date.addingTimeInterval(-.minutes(20)) && $0.date <= entry.date.addingTimeInterval(.minutes(2)) }
        }
        return InsightBolusTiming(
            entries: entries.count,
            withBolusAtEntry: atEntry.count,
            lateMeals: episodes.filter { $0.lateBolusMinutes != nil }.map(\.date)
        )
    }

    /// A night only says something about the basal rate when he comes into it settled: not
    /// above this at 00:30 …
    /// Food under this, and under a third of the meal before it, is a little extra and not the next meal.
    static let smallExtraGrams = 10.0
    static let settledNightCeilingMmol = 10.0
    /// … and with no more bolus insulin than this still working.
    static let settledNightInsulinOnBoard = 0.4

    /// Nights without food, from 00:30 to 05:30. A night he comes into high, or with correction
    /// insulin on board, is not counted: the fall that follows is the evening's insulin working,
    /// not the basal rate. (Until 9 December 2026 those nights counted as "falling", and the
    /// insight proposed less basal at night though the settled nights were flat; Julia: «Natten
    /// er eneste gangene han pleier å ha stabilt bs».)
    static func nights(glucose: [NightscoutGlucoseReading], treatments: [NightscoutTreatment], now: Date, calendar: Calendar) -> InsightNights? {
        let today = calendar.startOfDay(for: now)
        var rising = 0, falling = 0, lows = 0, counted = 0, carried = 0
        var changes: [Double] = []
        let boluses = treatments.filter { ($0.insulin ?? 0) > 0 }
        for back in 0..<14 {
            guard let night = calendar.date(byAdding: .day, value: -back, to: today), night.addingTimeInterval(.hours(6)) <= now else { continue }
            let quiet = !treatments.contains { ($0.carbs ?? 0) > 0 && $0.date >= night.addingTimeInterval(-.hours(3)) && $0.date < night.addingTimeInterval(.hours(6)) }
            let readings = glucose.filter { $0.date >= night && $0.date < night.addingTimeInterval(.hours(6)) }
            guard readings.count >= 36 else { continue }
            if !GlucoseInsight.lowEpisodeStarts(readings).isEmpty { lows += 1 }
            guard quiet,
                  let start = GlucoseInsight.reading(near: night.addingTimeInterval(.minutes(30)), in: glucose),
                  let end = GlucoseInsight.reading(near: night.addingTimeInterval(.minutes(330)), in: glucose)
            else { continue }
            let onBoard = InsightMoments.insulinOnBoard(at: night.addingTimeInterval(.minutes(30)), doses: boluses)
            guard mmol(start) <= settledNightCeilingMmol, onBoard <= settledNightInsulinOnBoard else {
                carried += 1
                continue
            }
            counted += 1
            let change = mmol(end) - mmol(start)
            changes.append(change)
            if change >= 2.5 { rising += 1 }
            if change <= -2.5 { falling += 1 }
        }
        guard counted > 0 || carried > 0 else { return nil }
        return InsightNights(nights: counted, rising: rising, falling: falling, lowNights: lows, medianChangeMmol: GlucoseInsight.median(changes).map(round1), carriedNights: carried)
    }

    // MARK: Suggestions

    /// Settings changes the slots bear out. With one schedule for every day, a change for
    /// kindergarten days is held back when home days at the same hours go low. With a set for
    /// each kind of day (`carbRatioFor`), each daytime slot is suggested for its own set, and a
    /// slot from 17:00 for both, since the evening is the same in both.
    static func recommendations(slots: [InsightSlotSummary], nights: InsightNights?, carbRatioAt: (Int) -> Double?, basalAt: (Int) -> Double?, carbRatioFor: ((InsightDayKind, Int) -> Double?)? = nil) -> [GlucoseInsightSuggestion] {
        var result: [GlucoseInsightSuggestion] = []

        for slot in slots where slot.days >= minimumSlotDays {
            var startHour = slot.firstHour
            var endHour = min(24, slot.lastHour + 1)
            let set: InsightDayKind?
            if carbRatioFor != nil {
                if startHour < homeFromHour {
                    set = slot.dayKind
                    startHour = max(startHour, Int(DayProfileSettings.dayStart / 3600))
                    endHour = min(endHour, homeFromHour)
                } else {
                    set = nil
                }
            } else {
                set = nil
            }
            let minute = (startHour + endHour) * 30
            guard startHour < endHour, let current = set.flatMap({ kind in carbRatioFor?(kind, minute) }) ?? carbRatioAt(minute), current > 0 else { continue }
            let share = Double(slot.endHighDays) / Double(slot.days)
            let lowShare = Double(slot.lowDays) / Double(slot.days)
            let otherDays = set != nil ? [] : slots.filter { $0.dayKind != slot.dayKind && $0.firstHour < endHour && $0.lastHour + 1 > startHour }
            let otherLows = otherDays.map(\.lowDays).reduce(0, +)
            let endsAt = slot.endsAtNextMeal ? "ved neste måltid" : "3 timer etter"
            let kind = slot.dayKind == .kindergarten ? "barnehagedager" : "hjemmedager"

            if share >= 0.5, slot.endHighDays >= 4, slot.lowDays <= 1, (slot.medianEndMmol ?? 0) > 10, otherLows <= 1 {
                let proposed = GlucoseInsight.rounded(current * (share >= 0.7 ? 0.85 : 0.9), for: .carbRatio)
                guard proposed < current else { continue }
                let reason = "\(slot.slotName) på \(kind): over 10 \(endsAt) \(slot.endHighDays) av \(slot.days) dager (median \(text(slot.medianEndMmol))), lavt \(slot.lowDays) av \(slot.days)."
                result.append(suggestion(.carbRatio, slot: slot, set: set, startHour: startHour, endHour: endHour, current: current, proposed: proposed, reason: reason, evidence: slot.endHighDays))
            } else if lowShare >= 0.3, slot.lowDays >= 3, slot.endHighDays <= 1 {
                let proposed = GlucoseInsight.rounded(current * 1.1, for: .carbRatio)
                guard proposed > current else { continue }
                let reason = "\(slot.slotName) på \(kind): under 3,9 før neste måltid \(slot.lowDays) av \(slot.days) dager, høyt bare \(slot.endHighDays)."
                result.append(suggestion(.carbRatio, slot: slot, set: set, startHour: startHour, endHour: endHour, current: current, proposed: proposed, reason: reason, evidence: slot.lowDays))
            }
        }

        if let nights, nights.nights >= 7, let current = basalAt(3 * 60), current > 0 {
            if nights.rising >= 3, nights.lowNights <= 1 {
                var proposed = GlucoseInsight.rounded(current * 1.1, for: .basalRate)
                if proposed <= current, nights.rising >= 5, nights.lowNights == 0 { proposed = current + 0.05 }
                if proposed > current {
                    result.append(GlucoseInsightSuggestion(setting: .basalRate, daypart: "natt 00-06", startHour: 0, endHour: 6, current: current, proposed: proposed,
                                                           reason: "Natt uten mat: steg 2,5 eller mer \(nights.rising) av \(nights.nights) netter, lavt \(nights.lowNights).", evidenceDays: nights.rising))
                }
            } else if nights.falling + nights.lowNights >= 3, nights.rising == 0 {
                var proposed = GlucoseInsight.rounded(current * 0.9, for: .basalRate)
                if proposed >= current, current - 0.05 >= 0.05 { proposed = current - 0.05 }
                if proposed < current {
                    result.append(GlucoseInsightSuggestion(setting: .basalRate, daypart: "natt 00-06", startHour: 0, endHour: 6, current: current, proposed: proposed,
                                                           reason: "Natt uten mat: falt 2,5 eller mer \(nights.falling) av \(nights.nights) netter, lavt \(nights.lowNights).", evidenceDays: nights.falling + nights.lowNights))
                }
            }
        }
        return result
    }

    private static func suggestion(_ setting: GlucoseInsightSuggestion.Setting, slot: InsightSlotSummary, set: InsightDayKind?, startHour: Int, endHour: Int, current: Double, proposed: Double, reason: String, evidence: Int) -> GlucoseInsightSuggestion {
        GlucoseInsightSuggestion(setting: setting, daypart: slot.slotName, startHour: startHour, endHour: endHour, current: current, proposed: proposed, reason: reason, evidenceDays: evidence, dayKind: set)
    }

    static func text(_ mmol: Double?) -> String {
        mmol.map { $0.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "nb_NO"))) } ?? "–"
    }

    // MARK: All of it

    /// `carbRatioSince` and `basalSince`: when the setting was last changed. Suggestions only count
    /// the days after, so a change is not followed by another one on the strength of the old days.
    /// The two sets, when Loop keeps one for kindergarten days and one for home days.
    struct DaySets {
        var carbRatioAt: (InsightDayKind, Int) -> Double?
        /// When each set's carb ratio was last changed; evening meals count as home meals.
        var carbRatioSince: [InsightDayKind: Date]
    }

    static func report(history: NightscoutHistory, profile: InsightProfile, carbRatioAt: @escaping (Int) -> Double?, basalAt: @escaping (Int) -> Double?, carbRatioSince: Date? = nil, basalSince: Date? = nil, daySets: DaySets? = nil, now: Date, calendar: Calendar = .current) -> InsightAnalysisReport {
        let start = calendar.startOfDay(for: now.addingTimeInterval(-.hours(24 * Double(days))))
        let all = episodes(history: history, profile: profile, from: start, now: now, calendar: calendar)
        let slots = slotSummaries(all, profile: profile, carbRatioAt: carbRatioAt, carbRatioFor: daySets?.carbRatioAt, now: now, calendar: calendar)
        let suggestionSlots: [InsightSlotSummary]
        if let daySets {
            let counted = all.filter { episode in daySets.carbRatioSince[episode.dayKind].map { episode.date >= $0 } ?? true }
            suggestionSlots = slotSummaries(counted, profile: profile, carbRatioAt: carbRatioAt, carbRatioFor: daySets.carbRatioAt, now: now, calendar: calendar)
        } else {
            suggestionSlots = carbRatioSince.map { since in slotSummaries(all.filter { $0.date >= since }, profile: profile, carbRatioAt: carbRatioAt, now: now, calendar: calendar) } ?? slots
        }
        let nights = nights(glucose: history.glucose.filter { $0.date >= start }, treatments: history.treatments.filter { $0.date >= start }, now: now, calendar: calendar)
        let byDay = Dictionary(grouping: all) { calendar.startOfDay(for: $0.date) }
        let today = calendar.startOfDay(for: now)
        let past = byDay.filter { $0.key < today }
        let todayKind = all.first { calendar.isDate($0.date, inSameDayAs: now) && calendar.component(.hour, from: $0.date) < homeFromHour }?.dayKind
            ?? (isKindergartenWeekday(now, profile: profile, calendar: calendar) ? .kindergarten : .home)

        return InsightAnalysisReport(
            computedAt: now,
            days: days,
            kindergartenDays: past.values.filter { $0.first?.dayKind == .kindergarten }.count,
            homeDays: past.values.filter { $0.first?.dayKind == .home }.count,
            todayKind: todayKind,
            slots: slots,
            bolusTiming: bolusTiming(all, treatments: history.treatments.filter { $0.date >= start }),
            nights: nights,
            recommendations: recommendations(
                slots: suggestionSlots,
                nights: basalSince.map { since in Self.nights(glucose: history.glucose.filter { $0.date >= max(start, since) }, treatments: history.treatments.filter { $0.date >= start }, now: now, calendar: calendar) } ?? nights,
                carbRatioAt: carbRatioAt,
                basalAt: basalAt,
                carbRatioFor: daySets?.carbRatioAt
            ),
            todayMeals: all.filter { calendar.isDate($0.date, inSameDayAs: now) }
        )
    }
}

// MARK: - Now, against the moments most like it

/// A moment in the last weeks, with what followed it.
struct InsightMoment: Equatable {
    var date: Date
    var mmol: Double
    var change15: Double
    var insulinOnBoard: Double
    var carbsOnBoard: Double
    var minuteOfDay: Int
    /// Insulin given by hand from 5 minutes before to 20 minutes after.
    var correctionUnits: Double
    /// Carbs entered from 5 minutes before to an hour after.
    var carbsAfter: Double
    var after2h: Double?
    var lowest3h: Double?
    var highest3h: Double?
}

struct InsightSituation: Codable, Equatable {
    var mmol: Double
    var change15: Double
    var insulinOnBoard: Double
    var carbsOnBoard: Double
    var minuteOfDay: Int
}

struct InsightOutcomeGroup: Codable, Equatable {
    var count: Int
    var median2h: Double
    var over10: Int
    var under4: Int
    var lowestMedian: Double
    var medianUnits: Double?
}

enum InsightMoments {
    static let insulinModel = ExponentialInsulinModel(actionDuration: .hours(6), peakActivityTime: .minutes(75), delay: 0)

    static func insulinOnBoard(at date: Date, doses: [NightscoutTreatment]) -> Double {
        doses.reduce(0) { total, dose in
            guard dose.date <= date, date.timeIntervalSince(dose.date) < .hours(6) else { return total }
            return total + (dose.insulin ?? 0) * insulinModel.percentEffectRemaining(at: date.timeIntervalSince(dose.date))
        }
    }

    static func carbsOnBoard(at date: Date, entries: [NightscoutTreatment]) -> Double {
        entries.reduce(0) { total, entry in
            guard entry.date <= date else { return total }
            let absorption = entry.absorptionMinutes ?? 180
            let left = max(0, 1 - date.timeIntervalSince(entry.date) / 60 / absorption)
            return total + (entry.carbs ?? 0) * left
        }
    }

    /// Every reading in the history, five minutes apart, with what followed it.
    static func moments(history: NightscoutHistory, calendar: Calendar = .current) -> [InsightMoment] {
        var byBucket: [Int: NightscoutGlucoseReading] = [:]
        for reading in history.glucose {
            byBucket[Int(reading.date.timeIntervalSince1970 / 300)] = reading
        }
        func mgdl(at date: Date) -> Double? {
            let bucket = Int(date.timeIntervalSince1970 / 300)
            for offset in [0, -1, 1, -2, 2] {
                if let reading = byBucket[bucket + offset] { return reading.mgdl }
            }
            return nil
        }
        let sorted = byBucket.values.sorted { $0.date < $1.date }
        let insulin = history.treatments.filter { ($0.insulin ?? 0) > 0 }.sorted { $0.date < $1.date }
        let carbs = history.treatments.filter { ($0.carbs ?? 0) > 0 }.sorted { $0.date < $1.date }
        let manual = insulin.filter { !$0.isAutomatic }

        var result: [InsightMoment] = []
        result.reserveCapacity(sorted.count)
        var lower = 0
        var carbLower = 0
        for (index, reading) in sorted.enumerated() {
            guard let before = mgdl(at: reading.date.addingTimeInterval(-.minutes(15))) else { continue }
            while lower < insulin.count, insulin[lower].date < reading.date.addingTimeInterval(-.hours(6)) { lower += 1 }
            while carbLower < carbs.count, carbs[carbLower].date < reading.date.addingTimeInterval(-.hours(6)) { carbLower += 1 }
            let recentInsulin = insulin[lower...].prefix { $0.date <= reading.date }
            let recentCarbs = carbs[carbLower...].prefix { $0.date <= reading.date.addingTimeInterval(.hours(1)) }
            let following = sorted[(index + 1)...].prefix { $0.date <= reading.date.addingTimeInterval(.hours(3)) }
            result.append(InsightMoment(
                date: reading.date,
                mmol: GlucoseInsight.mmol(reading.mgdl),
                change15: GlucoseInsight.round1((reading.mgdl - before) / 18.0182),
                insulinOnBoard: insulinOnBoard(at: reading.date, doses: Array(recentInsulin)),
                carbsOnBoard: carbsOnBoard(at: reading.date, entries: recentCarbs.filter { $0.date <= reading.date }),
                minuteOfDay: InsightAnalysis.minuteOfDay(reading.date, calendar: calendar),
                correctionUnits: manual.filter { $0.date >= reading.date.addingTimeInterval(-.minutes(5)) && $0.date <= reading.date.addingTimeInterval(.minutes(20)) }.compactMap(\.insulin).reduce(0, +),
                carbsAfter: recentCarbs.filter { $0.date >= reading.date.addingTimeInterval(-.minutes(5)) }.compactMap(\.carbs).reduce(0, +),
                after2h: mgdl(at: reading.date.addingTimeInterval(.hours(2))).map(GlucoseInsight.mmol),
                lowest3h: following.map(\.mgdl).min().map(GlucoseInsight.mmol),
                highest3h: following.map(\.mgdl).max().map(GlucoseInsight.mmol)
            ))
        }
        return result
    }

    /// The moments like `situation`, at most one every 45 minutes, with no meal right after, split
    /// by whether a correction was given.
    static func similar(to situation: InsightSituation, in moments: [InsightMoment], before: Date) -> (without: [InsightMoment], with: [InsightMoment]) {
        var without: [InsightMoment] = []
        var with: [InsightMoment] = []
        var last: Date?
        for moment in moments.sorted(by: { $0.date < $1.date }) where moment.date < before.addingTimeInterval(-.hours(3)) {
            guard abs(moment.mmol - situation.mmol) <= 1.5,
                  abs(moment.change15 - situation.change15) <= 0.8
            else { continue }
            let hours = abs(moment.minuteOfDay - situation.minuteOfDay)
            guard min(hours, 1440 - hours) <= 180 else { continue }
            guard abs(moment.insulinOnBoard - situation.insulinOnBoard) <= max(0.4, 0.4 * situation.insulinOnBoard) else { continue }
            guard (moment.carbsOnBoard < 5) == (situation.carbsOnBoard < 5) else { continue }
            guard moment.carbsAfter < 5, moment.after2h != nil, moment.lowest3h != nil else { continue }
            if let last, moment.date.timeIntervalSince(last) < .minutes(45) { continue }
            last = moment.date
            if moment.correctionUnits >= 0.05 {
                with.append(moment)
            } else {
                without.append(moment)
            }
        }
        return (without, with)
    }

    static func group(_ moments: [InsightMoment], units: Bool) -> InsightOutcomeGroup? {
        guard !moments.isEmpty else { return nil }
        let after = moments.compactMap(\.after2h)
        let lowest = moments.compactMap(\.lowest3h)
        return InsightOutcomeGroup(
            count: moments.count,
            median2h: GlucoseInsight.round1(GlucoseInsight.median(after) ?? 0),
            over10: after.filter { $0 > 10 }.count,
            under4: lowest.filter { $0 < 3.9 }.count,
            lowestMedian: GlucoseInsight.round1(GlucoseInsight.median(lowest) ?? 0),
            medianUnits: units ? GlucoseInsight.median(moments.map(\.correctionUnits)).map { ($0 * 100).rounded() / 100 } : nil
        )
    }
}
