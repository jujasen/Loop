//
//  InsightJournal.swift
//  Loop
//
//  The journal the AI reads, the way a doctor reads a chart: every night, every day with its
//  meals, every dose from the high watch with what followed, the changes to the settings, and
//  what the family has said. The app's threshold rules come last, as hints only.
//
//  Julia, 9 December 2026: "føler forslagene ikke er smarte og at de ikke ser mønstre … den må
//  være litt mer som en person/lege som ser og kjenner igjen mønstre, og av logisk og praktisk
//  begrunnelse da gir forslag". Until then the AI got the rules' verdicts and averages, and could
//  only put them into words. Here it gets what happened, in Norwegian, with the numbers counted
//  in code.
//

import Foundation
import LoopKit

enum InsightJournal {
    typealias Glucose = InsightBoardBuilder.Glucose

    /// Food entered within this long of the last entry is the same meal: he eats, and more is
    /// added as he goes.
    static let mealGap: TimeInterval = .minutes(40)
    static let nightsShown = 14
    static let daysShown = 10

    struct Meal: Equatable {
        var start: Date
        var last: Date
        var carbs: Double
        var foods: [String]
        var biggestName: String
        var biggestCarbs: Double
    }

    /// The history, ready to be asked.
    struct Book {
        var input: InsightBoardInput
        var glucose: Glucose
        /// Oldest first.
        var carbs: [NightscoutTreatment]
        var boluses: [NightscoutTreatment]

        /// Who is behind each bolus, in step with `boluses`.
        var givers: [Giver]

        var now: Date { input.now }
        var calendar: Calendar { input.calendar }

        init(_ input: InsightBoardInput, glucose: Glucose? = nil) {
            self.input = input
            self.glucose = glucose ?? Glucose(input.history.glucose)
            let sorted = input.history.treatments.sorted { $0.date < $1.date }
            carbs = sorted.filter { ($0.carbs ?? 0) >= 1 }
            boluses = sorted.filter { ($0.insulin ?? 0) > 0 }
            givers = InsightJournal.givers(of: boluses, carbs: carbs, watch: input.highWatchState.actions)
        }

        /// The boluses of one kind in a stretch of time, oldest first.
        func doses(_ giver: Giver, _ start: Date, _ end: Date) -> [NightscoutTreatment] {
            zip(boluses, givers).filter { $0.1 == giver && $0.0.date >= start && $0.0.date < end }.map(\.0)
        }

        func units(_ giver: Giver, _ start: Date, _ end: Date) -> Double {
            doses(giver, start, end).compactMap(\.insulin).reduce(0, +)
        }

        func at(_ date: Date) -> Double? { glucose.mmol(at: date) }

        func values(_ start: Date, _ end: Date) -> [Double] {
            glucose.between(start, end).map { $0.mgdl / InsightBoardBuilder.mgdlPerMmol }
        }

        func hand(_ start: Date, _ end: Date) -> Double {
            boluses.filter { !$0.isAutomatic && $0.date >= start && $0.date < end }.compactMap(\.insulin).reduce(0, +)
        }

        func automatic(_ start: Date, _ end: Date) -> Double {
            boluses.filter { $0.isAutomatic && $0.date >= start && $0.date < end }.compactMap(\.insulin).reduce(0, +)
        }

        func onBoard(_ date: Date) -> Double {
            InsightMoments.insulinOnBoard(at: date, doses: boluses)
        }

        func meals(_ start: Date, _ end: Date) -> [Meal] {
            var meals: [Meal] = []
            for entry in carbs where entry.date >= start && entry.date < end {
                let grams = entry.carbs ?? 0
                let name = entry.foodType.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 } ?? "mat"
                if var meal = meals.last, entry.date.timeIntervalSince(meal.last) <= InsightJournal.mealGap {
                    meal.last = entry.date
                    meal.carbs += grams
                    if !meal.foods.contains(name) { meal.foods.append(name) }
                    if grams > meal.biggestCarbs {
                        meal.biggestCarbs = grams
                        meal.biggestName = name
                    }
                    meals[meals.count - 1] = meal
                } else {
                    meals.append(Meal(start: entry.date, last: entry.date, carbs: grams, foods: [name], biggestName: name, biggestCarbs: grams))
                }
            }
            return meals
        }

        func day(_ back: Int) -> Date {
            calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now)) ?? now
        }
    }

    // MARK: - Who gave the insulin

    /// Nightscout only tells Loop's automatic boluses from the rest. The rest are three different
    /// things, and a review that lumps them together reads a parent's choice as Loop's doing
    /// (Julia, 10 December 2026: "skjønne hvilke korreksjoner jeg selv gir … hvilke som er gitt
    /// eller foreslått og da akseptert … og loops egne korreksjoner").
    enum Giver: Equatable {
        /// Loop itself, every loop, from its forecast.
        case loop
        /// Given by a parent with food (within `mealBolusWindow` of it).
        case meal
        /// Given by a parent without food, in Loop or from LoopFollow: their own call.
        case parent
        /// A correction the high watch suggested and a parent accepted, in Loop or LoopFollow, or
        /// that the watch gave itself.
        case watch
    }

    static let mealBolusWindow: TimeInterval = .minutes(20)

    static func givers(of boluses: [NightscoutTreatment], carbs: [NightscoutTreatment], watch: [EveningWatchAction]) -> [Giver] {
        // The watch's doses, by when they were given: the pump's own start is seconds to a few
        // minutes later.
        var given = watch.filter { $0.state == .given }.map { (date: $0.closedAt ?? $0.date, units: $0.givenUnits ?? $0.units) }
        let carbDates = carbs.map(\.date)
        return boluses.map { bolus in
            if bolus.isAutomatic { return .loop }
            let units = bolus.insulin ?? 0
            if let index = given.firstIndex(where: { abs($0.units - units) < 0.03 && bolus.date.timeIntervalSince($0.date) > -90 && bolus.date.timeIntervalSince($0.date) < 300 }) {
                given.remove(at: index)
                return .watch
            }
            if carbDates.contains(where: { abs($0.timeIntervalSince(bolus.date)) <= mealBolusWindow }) { return .meal }
            return .parent
        }
    }

    static let giverLegend = [
        "HVEM SOM GA INSULINET (journalen holder fire slag fra hverandre):",
        "- Måltidsbolus: gitt for hånd av en forelder sammen med mat (innen 20 minutter fra maten).",
        "- Egen korreksjon: gitt for hånd av en forelder uten mat, i Loop eller fra LoopFollow. Det er foreldrenes eget valg: de så noe Loop ikke tok.",
        "- Høyvakt: en korreksjon høyvakten foreslo og en forelder godtok (i Loop eller LoopFollow), eller som høyvakten ga selv. Hver enkelt står i HØYVAKTENS DOSER OG FORSLAG.",
        "- Loop selv: de små automatiske bolusene Loop gir hver runde ut fra prognosen og innstillingene. Ingen har valgt dem.",
    ]

    /// "09:46 0,5 E, 11:02 0,3 E", or "ingen".
    static func doseList(_ doses: [NightscoutTreatment], _ calendar: Calendar) -> String {
        let shown = doses.filter { ($0.insulin ?? 0) >= 0.05 }
        return shown.isEmpty ? "ingen" : shown.map { "\(clock($0.date, calendar)) \(n($0.insulin ?? 0, 2)) E" }.joined(separator: ", ")
    }

    // MARK: - Words

    static func n(_ value: Double?, _ digits: Int = 1) -> String {
        guard let value else { return "–" }
        return String(format: "%.\(digits)f", value).replacingOccurrences(of: ".", with: ",")
    }

    static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "8.12".
    static func dayLabel(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.day, .month], from: date)
        return "\(parts.day ?? 0).\(parts.month ?? 0)"
    }

    static let weekdays = ["søn", "man", "tir", "ons", "tor", "fre", "lør"]

    /// "tir 8.12".
    static func weekdayLabel(_ date: Date, _ calendar: Calendar) -> String {
        "\(weekdays[(calendar.component(.weekday, from: date) + 6) % 7]) \(dayLabel(date, calendar))"
    }

    static func foods(_ meal: Meal) -> String {
        meal.foods.joined(separator: ", ")
    }

    // MARK: - The nights

    /// One line per night: glucose every hour from 21 to 06, the insulin, the food before it.
    static func nights(_ book: Book, count: Int = nightsShown) -> [String] {
        let calendar = book.calendar
        var lines = ["NETTENE (siste \(count)): blodsukker hver hele time kl. 21, 22, 23, 00, 01, 02, 03, 04, 05 og 06 · bolus kl. 21–01 og kl. 01–06, hver delt i Loop selv + egne korreksjoner + høyvakt + måltid · aktivt insulin kl. 00:30 · mat etter kl. 18 · laveste kl. 00–06. «Natt til tir 8.12» er natten som ender tirsdag morgen."]
        func split(_ start: Date, _ end: Date) -> String {
            "Loop \(n(book.units(.loop, start, end), 2)) + egne \(n(book.units(.parent, start, end), 2)) + høyvakt \(n(book.units(.watch, start, end), 2)) + måltid \(n(book.units(.meal, start, end), 2)) E"
        }
        for back in 0..<count {
            let midnight = book.day(back)
            guard midnight.addingTimeInterval(.hours(6)) <= book.now else { continue }
            let readings = (-3...6).map { book.at(midnight.addingTimeInterval(.hours(Double($0)))) }
            // A night without readings says nothing.
            guard readings.compactMap({ $0 }).count >= 3 else { continue }
            let hourly = readings.map { n($0) }.joined(separator: " ")
            let evening = midnight.addingTimeInterval(-.hours(3))
            let one = midnight.addingTimeInterval(.hours(1))
            let six = midnight.addingTimeInterval(.hours(6))
            let food = book.meals(midnight.addingTimeInterval(-.hours(6)), six).map { "\(clock($0.start, calendar)) \(n($0.carbs, 0)) g \(foods($0))" }
            lines.append("- natt til \(weekdayLabel(midnight, calendar)): \(hourly) · bolus 21–01: \(split(evening, one)), 01–06: \(split(one, six)) · aktivt 00:30: \(n(book.onBoard(midnight.addingTimeInterval(.minutes(30))), 2)) E · mat: \(food.isEmpty ? "ingen" : food.joined(separator: "; ")) · laveste \(n(book.values(midnight, six).min()))")
        }
        return lines
    }

    // MARK: - The days

    static func mealLine(_ meal: Meal, _ book: Book) -> String {
        let now = book.now
        let start = meal.start
        let three = book.values(start, min(now, start.addingTimeInterval(.hours(3))))
        let four = book.values(start, min(now, start.addingTimeInterval(.hours(4))))
        var line = "\(clock(start, book.calendar)) \(foods(meal)): \(n(meal.carbs, 0)) g · \(n(book.hand(start.addingTimeInterval(-.minutes(20)), meal.last.addingTimeInterval(.minutes(20))), 2)) E + auto \(n(book.automatic(start, start.addingTimeInterval(.hours(3))), 2)) E · \(n(book.at(start))) → \(n(three.max())) → \(n(book.at(start.addingTimeInterval(.hours(2))))) → \(n(book.at(start.addingTimeInterval(.hours(3))))) (laveste \(n(four.min())))"
        // What a slow dinner does shows hours later.
        if book.calendar.component(.hour, from: start) >= 16 {
            let late = book.values(start.addingTimeInterval(.hours(3)), min(now, start.addingTimeInterval(.hours(7))))
            if let highest = late.max() { line += " · høyest 3–7 t etter \(n(highest))" }
        }
        return line
    }

    /// One block per day: time in range, and every meal with what was eaten, given and followed.
    static func days(_ book: Book, count: Int = daysShown) -> [String] {
        let calendar = book.calendar
        var lines = ["DAGENE (siste \(count)): hvert måltid med mat, karbo, bolus for hånd ved måltidet (±20 min), automatisk insulin de neste 3 t, og blodsukker før → høyest → etter 2 t → etter 3 t (laveste innen 4 t). Mat lagt inn med under 40 min mellomrom er ett måltid. Under måltidene står dagens korreksjoner uten mat kl. 06–24: foreldrenes egne, høyvaktens, og hvor mye Loop ga selv. «I mål» er målområdet familien har valgt i Loop: \(InsightBoardBuilder.mmol(book.input.rangeMmol.lowerBound))–\(InsightBoardBuilder.mmol(book.input.rangeMmol.upperBound)) mmol/L."]
        for back in stride(from: count - 1, through: 0, by: -1) {
            let midnight = book.day(back)
            let end = min(book.now, midnight.addingTimeInterval(.hours(24)))
            let readings = book.values(midnight.addingTimeInterval(.hours(6)), end)
            guard !readings.isEmpty else { continue }
            let total = Double(readings.count)
            func share(_ test: (Double) -> Bool) -> String { "\(Int((Double(readings.filter(test).count) / total * 100).rounded())) %" }
            let kind = InsightBoardBuilder.dayKind(of: midnight.addingTimeInterval(.hours(12)), book.input) == .kindergarten ? "barnehage" : "hjemme"
            lines.append("\(weekdayLabel(midnight, calendar)) (\(kind)\(back == 0 ? ", så langt" : "")): i mål \(share { $0 >= book.input.rangeMmol.lowerBound - 0.03 && $0 <= book.input.rangeMmol.upperBound + 0.03 }), over 13 \(share { $0 > 13 }), under 3,9 \(share { $0 < 3.9 })")
            for meal in book.meals(midnight.addingTimeInterval(.hours(5)), end) {
                lines.append("  " + mealLine(meal, book))
            }
            let morning = midnight.addingTimeInterval(.hours(6))
            lines.append("  korreksjoner uten mat: egne \(doseList(book.doses(.parent, morning, end), calendar)) · høyvakt \(doseList(book.doses(.watch, morning, end), calendar)) · Loop selv i alt \(n(book.units(.loop, morning, end), 2)) E")
        }
        return lines
    }

    // MARK: - The high watch

    static func watchDoses(_ book: Book) -> [String] {
        let since = book.now.addingTimeInterval(-.hours(24 * 14))
        let actions = book.input.highWatchState.actions.filter { $0.date >= since && $0.state != .open && $0.state != .delivering }.sorted { $0.date < $1.date }
        guard !actions.isEmpty else { return [] }
        var lines = ["HØYVAKTENS DOSER OG FORSLAG (siste 14 dager): tid · BS · foreslått → gitt (av hvem) · BS 2 t etter · laveste innen 4 t · annet insulin innen 2 t etter (mye annet insulin betyr at et måltid eller en bolus for hånd virket samtidig)"]
        for action in actions {
            let given: String
            switch action.state {
            case .given:
                let who: String
                switch action.givenFrom {
                case "loopFollow": who = "forelder i LoopFollow"
                case "loop": who = "forelder i Loop"
                case "watch": who = "høyvakten selv"
                default: who = action.kind == .automatic ? "høyvakten selv" : "forelder"
                }
                given = "\(n(action.givenUnits ?? action.units, 2)) E (\(who))"
            case .declined: given = "avslått"
            case .failed: given = "pumpen tok den ikke"
            default: given = "ikke besvart"
            }
            let other = book.boluses.filter { $0.date > action.date.addingTimeInterval(.minutes(3)) && $0.date < action.date.addingTimeInterval(.hours(2)) }.compactMap(\.insulin).reduce(0, +)
            lines.append("- \(weekdayLabel(action.date, book.calendar)) \(clock(action.date, book.calendar)) · \(n(action.glucose)) · \(n(action.units, 2)) E → \(given) · \(n(book.at(action.date.addingTimeInterval(.hours(2))))) · \(n(book.values(action.date, min(book.now, action.date.addingTimeInterval(.hours(4)))).min())) · \(n(other, 2)) E")
        }
        return lines
    }

    // MARK: - What has been changed

    static func settingName(_ key: TherapySnapshot.Key) -> String {
        switch key {
        case .carbRatio: return "Karbofaktor"
        case .insulinSensitivity: return "ISF"
        case .basalRate: return "Basal"
        case .correctionRange: return "Korreksjonsområde"
        case .preMealRange: return "Før måltid-mål"
        case .workoutRange: return "Treningsmål"
        case .suspendThreshold: return "Sikkerhetsgrense"
        case .maximumBasalRate: return "Maks basal"
        case .maximumBolus: return "Maks bolus"
        case .insulinModel: return "Insulinmodell"
        case .dosingStrategy: return "Dosering"
        case .closedLoop: return "Lukket loop"
        }
    }

    /// The settings changed in the last three weeks, so a pattern from before a change is not
    /// read as one that still holds.
    static func settingsChanges(_ book: Book) -> [String] {
        let since = book.now.addingTimeInterval(-.hours(24 * 21))
        let entries = book.input.settingsHistory.filter { $0.date >= since }.sorted { $0.date < $1.date }
        guard !entries.isEmpty else { return ["ENDRINGER I INNSTILLINGENE: ingen de siste 3 ukene."] }
        var lines = ["ENDRINGER I INNSTILLINGENE (siste 3 uker; et mønster fra før en endring gjelder kanskje ikke lenger):"]
        for entry in entries.suffix(20) {
            let parts = entry.changed.map { key -> String in
                let scale = key == .insulinSensitivity ? InsightBoardBuilder.mgdlPerMmol : 1
                let digits = key == .basalRate ? 2 : 1
                guard let before = entry.before.items(key), let after = entry.after.items(key) else { return settingName(key) }
                var starts = Set(before.map(\.start))
                starts.formUnion(after.map(\.start))
                let changes = starts.sorted().compactMap { start -> String? in
                    guard let old = InsightBoardBuilder.value(at: start, in: before), let new = InsightBoardBuilder.value(at: start, in: after), old != new else { return nil }
                    return "fra kl. \(InsightBoardBuilder.clock(start)) \(n(old / scale, digits)) → \(n(new / scale, digits))"
                }
                return changes.isEmpty ? settingName(key) : "\(settingName(key)) \(changes.joined(separator: ", "))"
            }
            let set = entry.daySet.map { $0 == .kindergarten ? " [sett barnehage]" : " [sett hjemme]" } ?? ""
            lines.append("- \(weekdayLabel(entry.date, book.calendar)) \(clock(entry.date, book.calendar))\(set): \(parts.joined(separator: "; "))")
        }
        return lines
    }

    static func podChanges(_ book: Book) -> [String] {
        let since = book.now.addingTimeInterval(-.hours(24 * 14))
        let changes = (book.input.history.siteChanges ?? book.input.history.lastSiteChange.map { [$0] } ?? []).filter { $0 >= since }.sorted()
        guard !changes.isEmpty else { return [] }
        return ["POD-BYTTER (siste 14 dager): " + changes.map { "\(weekdayLabel($0, book.calendar)) \(clock($0, book.calendar))" }.joined(separator: ", ")]
    }

    // MARK: - What the family says

    static func family(_ book: Book) -> [String] {
        var lines = ["DET FAMILIEN HAR SAGT (veier tyngst):"]
        lines += book.input.profile.notes.map { "- \($0.text)" }
        let since = book.now.addingTimeInterval(-.hours(24 * 30))
        for note in book.input.feedback.filter({ $0.date >= since }).suffix(12) {
            let verdict = note.helpful ? "nyttig" : (note.about.contains("feil") ? "feil vurdering" : "ikke nyttig")
            lines.append("- \(dayLabel(note.date, book.calendar)) om «\(note.shown)»: \(verdict)\(note.comment.map { ": «\($0)»" } ?? "")")
        }
        return lines
    }

    /// The app's own checks, as hints.
    static func rules(_ board: InsightBoard) -> [String] {
        var lines = ["APPENS GROVE REGLER (enkle terskler som ofte tar feil; bare hint, vurder selv mot dagene og nettene over):"]
        for check in board.settings {
            var line = "- \(check.set.map { $0 == "🏫" ? "[barnehage] " : "[hjemme] " } ?? "")\(check.title) \(check.value): \(check.statusText)."
            if let detail = check.detail { line += " " + detail + (detail.hasSuffix(".") ? "" : ".") }
            if let change = check.change { line += " Forslag: \(change.label) (\(change.reason))" }
            lines.append(line)
        }
        return lines
    }

    static func timeLine(_ book: Book) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nb_NO")
        formatter.timeZone = book.calendar.timeZone
        formatter.dateFormat = "EEEE d. MMMM HH:mm"
        let kind = InsightBoardBuilder.dayKind(of: book.now, book.input)
        return "Tidspunkt: \(formatter.string(from: book.now)). I dag er en \(kind == .kindergarten ? "barnehagedag" : "hjemmedag")."
    }

    // MARK: - The whole journal, for the settings review

    /// `previous`: the review before this one, so what still holds stays as it was.
    static func review(_ input: InsightBoardInput, board: InsightBoard, previous: InsightBoard.Review? = nil) -> String {
        let book = Book(input)
        var before: [String] = []
        if let previous {
            before = [
                "FORRIGE GJENNOMGANG (\(weekdayLabel(previous.createdAt, book.calendar)) \(clock(previous.createdAt, book.calendar))). Behold det som fortsatt stemmer; endre bare når dagene gir grunn til det:",
                InsightChat.reviewText(previous),
            ]
        }
        let sections: [[String]] = [
            [timeLine(book)],
            InsightBoardBuilder.settingsText(input),
            settingsChanges(book),
            ["BLODSUKKER 14 DAGER:"] + InsightBoardBuilder.glucoseStatsText(input, glucose: book.glucose, days: [14]),
            giverLegend,
            nights(book),
            days(book),
            watchDoses(book),
            podChanges(book),
            family(book),
            before,
            rules(board),
        ]
        return sections.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    // MARK: - The meal he is in

    /// The parts of the day a meal is compared within.
    static let mealWindows: [(start: Double, end: Double, name: String)] = [
        (5, 10, "frokost"), (10, 13.5, "lunsj"), (13.5, 16.5, "ettermiddag"), (16.5, 19.5, "middag"), (19.5, 24, "kveld"),
    ]

    struct MealComparison {
        var meal: InsightBoard.MealNow
        var window: (start: Double, end: Double, name: String)
        var usualBiggest: Double
        var mostCarbs: Double
        var mostUnits: Double
        var biggestCarbs: Double
    }

    /// What he has eaten and been given in this part of the day, against the same hours on the
    /// days before. Nil when nothing has been eaten in the last three hours.
    static func mealNow(_ book: Book) -> MealComparison? {
        let now = book.now
        guard let latest = book.carbs.last(where: { $0.date <= now && now.timeIntervalSince($0.date) <= .hours(3) }) else { return nil }
        let midnight = book.calendar.startOfDay(for: latest.date)
        let hour = latest.date.timeIntervalSince(midnight) / 3600
        guard let window = mealWindows.first(where: { hour >= $0.start && hour < $0.end }) else { return nil }
        func span(_ day: Date) -> (Date, Date) { (day.addingTimeInterval(.hours(window.start)), day.addingTimeInterval(.hours(window.end))) }
        let (start, end) = span(midnight)
        let entries = book.carbs.filter { $0.date >= start && $0.date < min(end, now.addingTimeInterval(1)) }
        guard let first = entries.first, let biggest = entries.max(by: { ($0.carbs ?? 0) < ($1.carbs ?? 0) }) else { return nil }
        let carbs = entries.compactMap(\.carbs).reduce(0, +)
        guard carbs >= 5 else { return nil }
        let units = book.hand(start.addingTimeInterval(-.minutes(20)), min(end, now.addingTimeInterval(1)))

        var totals: [Double] = []
        var given: [Double] = []
        var biggests: [Double] = []
        for back in 1...28 {
            guard let day = book.calendar.date(byAdding: .day, value: -back, to: midnight) else { continue }
            let (from, to) = span(day)
            let then = book.carbs.filter { $0.date >= from && $0.date < to }
            guard !then.isEmpty else { continue }
            totals.append(then.compactMap(\.carbs).reduce(0, +))
            biggests.append(then.compactMap(\.carbs).max() ?? 0)
            given.append(book.hand(from.addingTimeInterval(-.minutes(20)), to))
        }
        guard totals.count >= 5, let usualCarbs = GlucoseInsight.median(totals), let usualUnits = GlucoseInsight.median(given) else { return nil }
        return MealComparison(
            meal: InsightBoard.MealNow(date: first.date, name: biggest.foodType ?? "", carbs: carbs, usualCarbs: usualCarbs, units: units, usualUnits: usualUnits),
            window: window,
            usualBiggest: GlucoseInsight.median(biggests) ?? 0,
            mostCarbs: totals.max() ?? 0,
            mostUnits: given.max() ?? 0,
            biggestCarbs: biggest.carbs ?? 0
        )
    }

    static let foodStopWords: Set<String> = ["med", "uten", "halv", "halvt", "hel", "liten", "lite", "stor", "stort", "barneporsjon", "hjemmelaget", "tynn", "porsjon", "skje", "teskje", "pose", "boks", "glass", "bit", "biter"]

    /// The words and the picture a food is known by: "🍝 30 penne pasta i tomatsaus" is 🍝, penne,
    /// pasta and tomatsaus.
    static func foodKeys(_ name: String) -> Set<String> {
        var keys = Set(name.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 4 && !foodStopWords.contains($0) })
        if let first = name.trimmingCharacters(in: .whitespaces).first, !first.isLetter, !first.isNumber, first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x238C }) {
            keys.insert(String(first))
        }
        return keys
    }

    /// How it went the times he ate the same kind of food, and the big meals at this time of day.
    static func similarBefore(_ comparison: MealComparison, _ book: Book) -> [String] {
        let now = book.now
        func outcome(_ start: Date, last: Date) -> String {
            let first = book.values(start, start.addingTimeInterval(.hours(3)))
            let late = book.values(start.addingTimeInterval(.hours(3)), start.addingTimeInterval(.hours(7)))
            return "\(n(book.hand(start.addingTimeInterval(-.minutes(20)), last.addingTimeInterval(.minutes(20))), 2)) E · \(n(book.at(start))) → \(n(first.min())) → \(n(late.max()))"
        }
        var lines: [String] = []
        let keys = foodKeys(comparison.meal.name)
        if comparison.biggestCarbs >= 10, !keys.isEmpty {
            // Only the times there are readings from: a line of dashes says nothing.
            let same = book.carbs.filter { $0.date < now.addingTimeInterval(-.hours(7)) && !foodKeys($0.foodType ?? "").isDisjoint(with: keys) && book.at($0.date) != nil }.suffix(6)
            lines.append("LIGNENDE MAT FØR (samme slags mat som \(comparison.meal.name)): dato · mat · karbo · bolus for hånd · BS før → laveste første 3 t → høyeste 3–7 t etter")
            lines += same.isEmpty ? ["- Ingen med målinger i historikken; gå ut fra det som er vanlig for slik mat."] : same.map { "- \(dayLabel($0.date, book.calendar)) \(clock($0.date, book.calendar)) \($0.foodType ?? "mat"): \(n($0.carbs ?? 0, 0)) g · \(outcome($0.date, last: $0.date))" }
        }
        var big: [String] = []
        let midnight = book.calendar.startOfDay(for: comparison.meal.date)
        for back in 1...28 {
            guard let day = book.calendar.date(byAdding: .day, value: -back, to: midnight) else { continue }
            for meal in book.meals(day.addingTimeInterval(.hours(comparison.window.start)), day.addingTimeInterval(.hours(comparison.window.end))) where meal.carbs >= max(comparison.meal.usualCarbs * 1.4, comparison.meal.usualCarbs + 10) {
                big.append("- \(dayLabel(meal.start, book.calendar)) \(clock(meal.start, book.calendar)) \(foods(meal)): \(n(meal.carbs, 0)) g · \(outcome(meal.start, last: meal.last))")
            }
        }
        if !big.isEmpty {
            lines.append("STORE MÅLTIDER FØR (\(comparison.window.name), siste 4 uker): dato · mat · karbo · bolus for hånd · BS før → laveste første 3 t → høyeste 3–7 t etter")
            lines += big.prefix(6)
        }
        return lines
    }

    // MARK: - Now

    /// What the AI gets for the assessment of now: the last hours, the meal against the usual,
    /// how the same food went before, the evenings behind, and the review, so the two agree.
    static func now(_ input: InsightBoardInput, board: InsightBoard, review: InsightBoard.Review?, highWatch: InsightBoard.HighWatch?) -> String {
        let book = Book(input)
        let now = book.now
        let calendar = book.calendar
        var sections: [[String]] = [[timeLine(book)]]

        let from = now.addingTimeInterval(-.hours(6))
        var hours = ["SISTE 6 TIMER:"]
        var points: [String] = []
        var cursor = from
        while cursor <= now {
            if let value = book.at(cursor) { points.append("\(clock(cursor, calendar)) \(n(value))") }
            cursor = cursor.addingTimeInterval(.minutes(15))
        }
        hours.append("- Blodsukker hvert kvarter: " + points.joined(separator: ", "))
        let food = book.carbs.filter { $0.date >= from && $0.date <= now }.map { "\(clock($0.date, calendar)) \(n($0.carbs ?? 0, 0)) g \($0.foodType ?? "mat")" }
        hours.append("- Mat: " + (food.isEmpty ? "ingen" : food.joined(separator: "; ")))
        let until = now.addingTimeInterval(1)
        hours.append("- Måltidsbolus (forelder, med mat): " + doseList(book.doses(.meal, from, until), calendar))
        hours.append("- Egne korreksjoner (forelder, uten mat, i Loop eller LoopFollow): " + doseList(book.doses(.parent, from, until), calendar))
        hours.append("- Høyvaktens korreksjoner (foreslått og godtatt, eller gitt av høyvakten selv): " + doseList(book.doses(.watch, from, until), calendar))
        hours.append("- Loop selv (automatiske boluser) i alt: \(n(book.units(.loop, from, until), 2)) E")
        if let loop = input.loop {
            var parts: [String] = []
            if let value = loop.glucoseMmol { parts.append("BS \(n(value))") }
            if let value = loop.change15MinMmol { parts.append("endring 15 min \(value >= 0 ? "+" : "")\(n(value))") }
            if let value = loop.insulinOnBoardUnits { parts.append("aktivt insulin \(n(value, 2)) E") }
            if let value = loop.carbsOnBoardGrams { parts.append("aktive karbo \(n(value, 0)) g") }
            if !loop.forecast.isEmpty { parts.append("prognose " + loop.forecast.map { "\($0.minutes) min: \(n($0.mmol))" }.joined(separator: ", ")) }
            if let value = loop.lowestForecastMmol { parts.append("laveste i prognosen \(n(value))") }
            if let value = loop.loopRecommendedBolusUnits { parts.append("anbefalt bolus nå \(n(value, 2)) E") }
            if let value = loop.activeOverride { parts.append("overstyring på: \(value)") }
            hours.append("- Nå: " + parts.joined(separator: ", "))
        } else {
            hours.append("- Nå: BS \(n(book.at(now))), aktivt insulin ca. \(n(book.onBoard(now), 2)) E")
        }
        if let site = input.history.lastSiteChange {
            hours.append("- Siste pod-bytte: \(Int(now.timeIntervalSince(site) / 3600)) timer siden.")
        }
        sections.append(hours)

        if let comparison = mealNow(book) {
            let meal = comparison.meal
            var onBoard: [Double] = []
            for back in 1...28 {
                let day = book.day(back)
                onBoard.append((12..<48).map { book.onBoard(day.addingTimeInterval(.minutes(Double($0) * 30))) }.max() ?? 0)
            }
            sections.append([
                "DETTE MÅLTIDET MOT DET HAN PLEIER (\(comparison.window.name), siste 4 uker):",
                "- Karbo så langt: \(n(meal.carbs, 0)) g. Vanlig: \(n(meal.usualCarbs, 0)) g (mest \(n(comparison.mostCarbs, 0)) g). Største enkeltrett nå: \(n(comparison.biggestCarbs, 0)) g \(meal.name). Vanlig største rett: \(n(comparison.usualBiggest, 0)) g.",
                "- Bolus for hånd så langt: \(n(meal.units, 2)) E. Vanlig: \(n(meal.usualUnits, 2)) E (mest \(n(comparison.mostUnits, 2)) E).",
                "- Aktivt insulin nå: \(n(input.loop?.insulinOnBoardUnits ?? book.onBoard(now), 2)) E. Høyeste aktive insulin på dagtid de siste 4 ukene: vanlig \(n(GlucoseInsight.median(onBoard), 2)) E per dag, mest \(n(onBoard.max(), 2)) E.",
            ])
            sections.append(similarBefore(comparison, book))
        }

        // The nights behind. Today's meals come last, as the app shows them: one list, so two
        // ways of counting the same meals don't disagree.
        sections.append(nights(book, count: 7))

        if let highWatch {
            let midnight = calendar.startOfDay(for: now)
            let given = input.highWatchState.actions.filter { $0.state == .given && $0.date >= midnight.addingTimeInterval(-.hours(6)) }
            var line = "HØYVAKTEN NÅ: modus \(highWatch.mode), \(highWatch.allDay ? "hele døgnet" : "bare i tidsrommet") \(InsightBoardBuilder.windowText(highWatch.start, highWatch.end)), følger din vurdering: \(highWatch.followsAI ? "ja" : "nei")."
            if let open = highWatch.openUnits { line += " Åpent forslag: \(n(open, 2)) E\(highWatch.openFromAI == true ? " (fra din forrige vurdering)" : " (fra høyvaktens egne grenser; din vurdering nå erstatter det)")." }
            if highWatch.askedAIAt != nil, let latest = highWatch.latest {
                line += " HØYVAKTEN SPØR DEG NÅ: «\(latest)». Den venter på denne vurderingen før den foreslår noe. Si tydelig i correctionUnits om det skal gis korreksjon nå og hvor mye (0 = vent), og begrunn i action."
            } else if let latest = highWatch.latest {
                line += " Siste avgjørelse: «\(latest)»."
            }
            if !given.isEmpty { line += " Gitt siden i går kveld: " + given.map { "\(clock($0.date, calendar)) \(n($0.givenUnits ?? $0.units, 2)) E" }.joined(separator: ", ") + "." }
            sections.append([line])
        }
        sections.append(InsightBoardBuilder.settingsText(input, highWatch: false))
        sections.append(["LEGENS GJENNOMGANG AV INNSTILLINGENE (det som går igjen; vær enig med den):", InsightChat.reviewText(review)])
        if !input.profile.notes.isEmpty {
            sections.append(["DET FAMILIEN HAR FORTALT (fakta):"] + input.profile.notes.map { "- \($0.text)" })
        }
        let todays = board.meals.first?.meals ?? []
        if !todays.isEmpty {
            sections.append(["DAGENS MÅLTIDER SLIK APPEN VISER DEM (bruk disse klokkeslettene i meals):"] + todays.map { "- \(clock($0.date, calendar)) \($0.name): \($0.amounts). \($0.course)" })
        }
        return sections.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    // MARK: - The picture behind a finding

    /// The days a finding points at, as the AI names them.
    struct Evidence: Equatable {
        /// "nights", "days", "doses" or "none".
        var kind: String
        var fromHour: Int
        var toHour: Int
        /// "8.12".
        var dates: [String]
    }

    /// "08.12." and "8.12.2026" are both "8.12".
    static func normalized(_ date: String) -> String {
        let parts = date.split { !$0.isNumber }.prefix(2).compactMap { Int($0) }
        return parts.count == 2 ? "\(parts[0]).\(parts[1])" : date
    }

    /// The readings behind a finding: one line per night or day over the hours it is about, with
    /// the named days marked, or the high watch's doses. Drawn by the app, so the picture is
    /// what happened and not what the AI says happened.
    static func picture(_ evidence: Evidence, book: Book) -> InsightBoard.Picture? {
        let now = book.now
        if evidence.kind == "doses" {
            let since = now.addingTimeInterval(-.hours(24 * 14))
            let doses = book.input.highWatchState.actions
                .filter { $0.date >= since && $0.state != .open && $0.state != .delivering && $0.state != .failed }
                .sorted { $0.date < $1.date }
                .suffix(24)
                .map { action in
                    InsightBoard.Picture.Dose(
                        date: action.date,
                        suggested: action.units,
                        given: action.state == .given ? (action.givenUnits ?? action.units) : nil,
                        lowAfter: (book.values(action.date, min(now, action.date.addingTimeInterval(.hours(4)))).min() ?? 99) < 3.9
                    )
                }
            return doses.count >= 3 ? InsightBoard.Picture(kind: .doses, fromHour: 0, toHour: 24, lines: [], doses: Array(doses)) : nil
        }
        guard evidence.kind == "nights" || evidence.kind == "days" else { return nil }
        let from = max(0, min(23, evidence.fromHour))
        var to = max(1, min(30, evidence.toHour))
        if to <= from { to += 24 }
        to = min(to, from + 12)
        if to - from < 2 { to = from + 2 }
        // A night is named by the morning it ends on, a day by itself.
        let night = evidence.kind == "nights" && from >= 12
        let marked = Set(evidence.dates.map(normalized))
        var lines: [InsightBoard.Picture.Line] = []
        for back in stride(from: nightsShown - 1, through: 0, by: -1) {
            let named = book.day(back)
            let day = night ? (book.calendar.date(byAdding: .day, value: -1, to: named) ?? named) : named
            let start = day.addingTimeInterval(.hours(Double(from)))
            guard start < now else { continue }
            let values = (0...(to - from) * 2).map { step -> Double? in
                let date = start.addingTimeInterval(.minutes(Double(step) * 30))
                return date <= now ? book.at(date).map { ($0 * 10).rounded() / 10 } : nil
            }
            guard values.compactMap({ $0 }).count >= values.count / 2 else { continue }
            let label = dayLabel(named, book.calendar)
            lines.append(InsightBoard.Picture.Line(label: label, marked: marked.contains(label), values: values))
        }
        guard lines.count >= 3 else { return nil }
        return InsightBoard.Picture(kind: night || evidence.kind == "nights" ? .nights : .days, fromHour: from, toHour: to, lines: lines, doses: [])
    }
}
