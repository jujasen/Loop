//
//  KompassJournal.swift
//  Loop and LoopFollow (the same file in both apps)
//
//  The journal the AI reads, the way a doctor reads a chart before seeing the child: who he is,
//  every setting, the weeks as numbers, every night and day with its meals, what he usually eats
//  and when, the last hours reading by reading, and what the family has said. The numbers are
//  counted here, in code; the judgement is the AI's.
//
//  Loop's own forecast is left out on purpose (Julia, 18 December 2026: "IKKE følge loop sin
//  spådom av noe, men at AI tar en helt individuell vurdering").
//

import Foundation

struct KompassJournal {
    var history: KompassHistory
    var memory: KompassMemory
    var previous: KompassDocument?
    var now: Date
    var calendar: Calendar = .current
    /// The range the family counts time in range in, mmol/L.
    var range: ClosedRange<Double> = 3.9...10

    /// Food entered within this long of the last entry is the same meal.
    static let mealGap: TimeInterval = 40 * 60

    struct Meal {
        var start: Date
        var last: Date
        var carbs: Double
        var foods: [String]
    }

    // MARK: Small tools

    private func n(_ value: Double?, _ digits: Int = 1) -> String { Kompass.n(value, digits) }
    private func clock(_ date: Date) -> String { Kompass.clock(date, calendar) }
    private func day(_ date: Date) -> String { Kompass.day(date, calendar) }

    func midnight(_ back: Int) -> Date {
        calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now)) ?? now
    }

    func isKindergarten(_ date: Date) -> Bool {
        memory.kindergartenWeekdays.contains(calendar.component(.weekday, from: date))
    }

    private var boluses: [KompassEvent] { history.boluses }

    private func units(_ start: Date, _ end: Date, _ test: (KompassEvent) -> Bool) -> Double {
        boluses.filter { $0.date >= start && $0.date < end && test($0) }.compactMap(\.insulin).reduce(0, +)
    }

    /// A bolus given by hand with food (within 20 minutes of it).
    func isMealBolus(_ bolus: KompassEvent, carbDates: [Date]) -> Bool {
        !bolus.automatic && carbDates.contains { abs($0.timeIntervalSince(bolus.date)) <= 20 * 60 }
    }

    func meals(_ start: Date, _ end: Date) -> [Meal] {
        var meals: [Meal] = []
        for entry in history.carbs where entry.date >= start && entry.date < end {
            let name = entry.food ?? "mat"
            if var meal = meals.last, entry.date.timeIntervalSince(meal.last) <= Self.mealGap {
                meal.last = entry.date
                meal.carbs += entry.carbs ?? 0
                if !meal.foods.contains(name) { meal.foods.append(name) }
                meals[meals.count - 1] = meal
            } else {
                meals.append(Meal(start: entry.date, last: entry.date, carbs: entry.carbs ?? 0, foods: [name]))
            }
        }
        return meals
    }

    // MARK: Insulin and carbs at work

    /// The share of a bolus still to act, from Loop's exponential model with his insulin's curve.
    func insulinLeft(after seconds: TimeInterval) -> Double {
        let duration = (history.settings.insulinHours ?? 6) * 3600
        let peak = (history.settings.insulinPeakMinutes ?? 65) * 60
        let delay = (history.settings.insulinDelayMinutes ?? 10) * 60
        let time = seconds - delay
        if time <= 0 { return 1 }
        if time >= duration { return 0 }
        let tau = peak * (1 - peak / duration) / (1 - 2 * peak / duration)
        let a = 2 * tau / duration
        let s = 1 / (1 - a + (1 + a) * exp(-duration / tau))
        return 1 - s * (1 - a) * ((pow(time, 2) / (tau * duration * (1 - a)) - time / tau - 1) * exp(-time / tau) + 1)
    }

    func insulinOnBoard(at date: Date) -> Double {
        boluses.reduce(0) { total, bolus in
            let age = date.timeIntervalSince(bolus.date)
            guard age >= 0, age < 7 * 3600 else { return total }
            return total + (bolus.insulin ?? 0) * insulinLeft(after: age)
        }
    }

    func carbsOnBoard(at date: Date) -> Double {
        history.carbs.reduce(0) { total, entry in
            let age = date.timeIntervalSince(entry.date)
            guard age >= 0 else { return total }
            return total + (entry.carbs ?? 0) * max(0, 1 - age / 60 / (entry.absorptionMinutes ?? 180))
        }
    }

    /// The minutes in a stretch where Loop had turned the basal all the way off.
    func basalOffMinutes(_ start: Date, _ end: Date) -> Double {
        history.events.reduce(0) { total, event in
            guard event.kind == .tempBasal, (event.rate ?? 1) < 0.01, let minutes = event.minutes else { return total }
            let from = max(start, event.date)
            let to = min(end, event.date.addingTimeInterval(minutes * 60))
            return total + max(0, to.timeIntervalSince(from) / 60)
        }
    }

    // MARK: Sections

    func timeLine() -> [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nb_NO")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE d. MMMM yyyy 'kl.' HH:mm"
        return ["TIDSPUNKT: \(formatter.string(from: now)). I dag er en \(isKindergarten(now) ? "barnehagedag" : "hjemmedag")."]
    }

    func about() -> [String] {
        var lines = ["OM WALTER (det familien har fortalt; veier tyngst av alt):"]
        lines += memory.facts.map { "- \($0.text)" }
        if memory.facts.isEmpty { lines.append("- (ingenting skrevet ennå)") }
        return lines
    }

    func settingsNow() -> [String] {
        let settings = history.settings
        func schedule(_ items: [KompassSettings.Item], _ digits: Int) -> String {
            items.isEmpty ? "ukjent" : items.map { "fra \(Kompass.clock(seconds: $0.start)) \(n($0.value, digits))" }.joined(separator: ", ")
        }
        func targets() -> String {
            guard !settings.targetLow.isEmpty else { return "ukjent" }
            return settings.targetLow.map { low in
                "fra \(Kompass.clock(seconds: low.start)) \(n(low.value))–\(n(KompassSettings.value(at: low.start, in: settings.targetHigh)))"
            }.joined(separator: ", ")
        }
        var lines = ["INNSTILLINGER I LOOP NÅ (ett sett, gjelder alle dager):"]
        lines.append("- Basal (E/t): \(schedule(settings.basal, 2))")
        lines.append("- Karbofaktor (g per E; lavere tall = mer insulin til maten): \(schedule(settings.carbRatio, 1))")
        lines.append("- Insulinfølsomhet, ISF (mmol/L per E; lavere tall = Loop regner med at insulinet virker svakere og gir mer): \(schedule(settings.sensitivity, 1))")
        lines.append("- Korreksjonsområde, målet Loop styrer mot (mmol/L): \(targets())")
        lines.append("- Før måltid-mål: \(settings.preMealLow.map { "\(n($0))–\(n(settings.preMealHigh))" } ?? "ikke satt")")
        lines.append("- Sikkerhetsgrense (Loop gir ikke insulin når det ser ut til å gå under): \(n(settings.suspendThreshold))")
        lines.append("- Maks bolus: \(n(settings.maximumBolus, 2)) E · Maks basal: \(n(settings.maximumBasal, 2)) E/t")
        let strategy = settings.dosingStrategy == "automaticBolus" ? "automatisk bolus" : settings.dosingStrategy == "tempBasalOnly" ? "bare midlertidig basal" : (settings.dosingStrategy ?? "ukjent")
        var dosing = "- Dosering: \(strategy), lukket loop \(settings.closedLoop == false ? "AV" : "på")"
        if settings.glucoseBasedApplication == true {
            dosing += ", andel av anbefalt bolus som gis per runde følger blodsukkeret"
        } else if let factor = settings.partialApplication {
            dosing += ", gir \(Int((factor * 100).rounded())) % av anbefalt bolus per runde"
        }
        lines.append(dosing)
        lines.append("- Insulin: \(settings.insulinName ?? "ukjent"), modell \(settings.insulinModel ?? "ukjent") (topp \(n(settings.insulinPeakMinutes, 0)) min, varighet \(n(settings.insulinHours, 0)) t)")
        let watch = settings.highWatch
        if watch.isEmpty {
            lines.append("- Høyvakt: ukjent")
        } else {
            let mode = settings.highWatchMode == "automatic" ? "gir selv" : settings.highWatchMode == "suggest" ? "foreslår" : "AV"
            func minutes(_ key: String) -> String { watch[key].map { Kompass.clock(seconds: $0 * 60) } ?? "–" }
            lines.append("- Høyvakt (appens egen vakt som foreslår eller gir små korreksjoner når han ligger høyt uten at Loop tar det): \(mode), \(watch["allDay"] == 1 ? "hele døgnet" : "kl. \(minutes("start"))–\(minutes("end"))"), griper inn over \(n(watch["highFromMmol"])) eller stigende over \(n(watch["risingFromMmol"])), startdose \(n(watch["startUnits"], 2)) E, maks \(n(watch["maximumUnits"], 2)) E per dose, maks \(n(watch["maximumPerEvening"], 2)) E per kveld, maks aktivt insulin \(n(watch["maximumIOB"], 2)) E, \(n(watch["minutesBetween"], 0)) min mellom doser")
        }
        lines.append("- Lavvakt: \(settings.lowWatchOn == true ? "på" : "av") · Fett- og proteinforsterkning: \(settings.fatProteinOn == true ? "på" : "av")")
        return lines
    }

    func changes() -> [String] {
        guard !history.changes.isEmpty else { return ["ENDRINGER I INNSTILLINGENE: ingen de siste 3 ukene."] }
        var lines = ["ENDRINGER I INNSTILLINGENE (siste 3 uker; et mønster fra før en endring gjelder kanskje ikke lenger):"]
        lines += history.changes.suffix(25).map { "- \(day($0.date)) \(clock($0.date)): \($0.text)" }
        if let before = history.weekAgo, !before.isEmpty {
            lines.append("SLIK STO DE FOR EN UKE SIDEN (bare det som er endret siden; sammenlign med INNSTILLINGER I LOOP NÅ for å se hvor mye svakere eller sterkere han doseres nå):")
            lines += before.map { "- \($0)" }
        }
        let recent = history.changes.filter { now.timeIntervalSince($0.date) < 3 * 86400 }.count
        if recent > 0 {
            lines.append("MERK: \(recent) endring\(recent == 1 ? "" : "er") er gjort de siste 3 døgnene. Dagene før det ble dosert med andre tall enn de som gjelder nå.")
        }
        return lines
    }

    private func share(_ values: [Double], _ test: (Double) -> Bool) -> String {
        values.isEmpty ? "–" : "\(Int((Double(values.filter(test).count) / Double(values.count) * 100).rounded())) %"
    }

    private func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        return sorted[min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))]
    }

    /// Week by week, oldest first: the long line.
    func weeks() -> [String] {
        var lines = ["UKENE (4 uker, eldste først): snitt · i mål \(n(range.lowerBound))–\(n(range.upperBound)) · over 13 · under 3,9 · insulin per døgn (bolus for hånd + Loops automatiske bolus) · karbo per døgn"]
        for week in stride(from: 3, through: 0, by: -1) {
            let end = week == 0 ? now : midnight(week * 7 - 1)
            let start = midnight(week * 7 + 6)
            let values = history.values(start, end)
            guard values.count > 200 else { continue }
            let days = max(1, end.timeIntervalSince(start) / 86400)
            let hand = units(start, end) { !$0.automatic } / days
            let auto = units(start, end) { $0.automatic } / days
            let carbs = history.carbs.filter { $0.date >= start && $0.date < end }.compactMap(\.carbs).reduce(0, +) / days
            lines.append("- \(day(start))–\(day(end.addingTimeInterval(-60))): \(n(mean(values))) · \(share(values) { range.contains($0) }) · \(share(values) { $0 > 13 }) · \(share(values) { $0 < 3.9 }) · \(n(hand, 1)) + \(n(auto, 1)) E · \(n(carbs, 0)) g")
        }
        return lines
    }

    /// Hour by hour over two weeks, the way a doctor reads the daily curve, split by kind of day.
    func hours() -> [String] {
        var lines = ["TIMEPROFIL (siste 14 dager; for hver time: median og 10.–90. persentil, mmol/L):"]
        for (label, kindergarten) in [("Barnehagedager", true), ("Hjemmedager", false)] {
            var byHour = [[Double]](repeating: [], count: 24)
            for reading in history.readings(now.addingTimeInterval(-14 * 86400), now) where isKindergarten(reading.date) == kindergarten {
                byHour[calendar.component(.hour, from: reading.date)].append(reading.mmol)
            }
            guard byHour.contains(where: { $0.count >= 12 }) else { continue }
            let cells = (0..<24).map { hour -> String in
                let sorted = byHour[hour].sorted()
                guard sorted.count >= 12 else { return "\(String(format: "%02d", hour)) –" }
                return "\(String(format: "%02d", hour)) \(n(percentile(sorted, 0.5))) (\(n(percentile(sorted, 0.1)))–\(n(percentile(sorted, 0.9))))"
            }
            lines.append("\(label): " + cells.joined(separator: " · "))
        }
        return lines
    }

    func nights(count: Int = 14) -> [String] {
        var lines = ["NETTENE (siste \(count)): blodsukker hver hele time kl. 21, 22, 23, 00, 01, 02, 03, 04, 05 og 06 · bolus kl. 21–01 og 01–06 (Loop selv + for hånd) · aktivt insulin kl. 00:30 · minutter med basal helt av kl. 00–06 · mat etter kl. 17 · laveste kl. 00–06. «Natt til tir 8.12» ender tirsdag morgen."]
        for back in 0..<count {
            let midnight = self.midnight(back)
            guard midnight.addingTimeInterval(6 * 3600) <= now else { continue }
            let hourly = (-3...6).map { history.mmol(at: midnight.addingTimeInterval(Double($0) * 3600), within: 900) }
            guard hourly.compactMap({ $0 }).count >= 3 else { continue }
            let evening = midnight.addingTimeInterval(-3 * 3600)
            let one = midnight.addingTimeInterval(3600)
            let six = midnight.addingTimeInterval(6 * 3600)
            func split(_ start: Date, _ end: Date) -> String {
                "Loop \(n(units(start, end) { $0.automatic }, 2)) + hånd \(n(units(start, end) { !$0.automatic }, 2)) E"
            }
            // Counted from the morning before, so a meal entered across 17:00 stays one meal.
            let food = meals(midnight.addingTimeInterval(-19 * 3600), six).filter { $0.last >= midnight.addingTimeInterval(-7 * 3600) }.map { "\(clock($0.start)) \(n($0.carbs, 0)) g \($0.foods.joined(separator: ", "))" }
            lines.append("- natt til \(day(midnight)): \(hourly.map { n($0) }.joined(separator: " ")) · bolus 21–01: \(split(evening, one)), 01–06: \(split(one, six)) · aktivt 00:30: \(n(insulinOnBoard(at: midnight.addingTimeInterval(1800)), 2)) E · basal av \(n(basalOffMinutes(midnight, six), 0)) min · mat: \(food.isEmpty ? "ingen" : food.joined(separator: "; ")) · laveste \(n(history.values(midnight, six).min()))")
        }
        return lines
    }

    private func mealLine(_ meal: Meal) -> String {
        let start = meal.start
        let byHand = boluses.filter { !$0.automatic && $0.date >= start.addingTimeInterval(-20 * 60) && $0.date <= meal.last.addingTimeInterval(20 * 60) }
        let hand = byHand.compactMap(\.insulin).reduce(0, +)
        // When the bolus came compared with the food: before, with it or after.
        var timing = ""
        if let first = byHand.first {
            let minutes = Int((first.date.timeIntervalSince(start) / 60).rounded())
            if abs(minutes) >= 5 { timing = " (\(minutes > 0 ? "+" : "−")\(abs(minutes)) min)" }
        }
        let early = units(start, start.addingTimeInterval(30 * 60)) { $0.automatic }
        let late = units(start.addingTimeInterval(30 * 60), start.addingTimeInterval(3 * 3600)) { $0.automatic }
        let three = history.values(start, min(now, start.addingTimeInterval(3 * 3600)))
        let four = history.values(start, min(now, start.addingTimeInterval(4 * 3600)))
        var line = "\(clock(start)) \(meal.foods.joined(separator: ", ")): \(n(meal.carbs, 0)) g · \(n(hand, 2)) E\(timing) + auto \(n(early, 2)) / \(n(late, 2)) E · \(n(history.mmol(at: start))) → \(n(three.max())) → \(n(history.mmol(at: start.addingTimeInterval(2 * 3600)))) → \(n(history.mmol(at: start.addingTimeInterval(3 * 3600)))) (laveste \(n(four.min())))"
        if calendar.component(.hour, from: start) >= 16 {
            let late = history.values(start.addingTimeInterval(3 * 3600), min(now, start.addingTimeInterval(7 * 3600)))
            if let highest = late.max() { line += " · høyest 3–7 t etter \(n(highest))" }
        }
        return line
    }

    func days(count: Int = 14) -> [String] {
        var lines = ["DAGENE (siste \(count), eldste først): hvert måltid med mat, karbo, bolus for hånd ved måltidet (±20 min; «(+12 min)» betyr at den kom 12 min etter at maten ble lagt inn, «(−10 min)» før) + Loops automatiske bolus de første 30 min / fra 30 min til 3 t etter, og blodsukker før → høyest innen 3 t → etter 2 t → etter 3 t (laveste innen 4 t). Mat lagt inn med under 40 min mellomrom er ett måltid. Under står dagens korreksjoner for hånd uten mat (foreldrenes eget valg eller høyvakten), og Loops automatiske bolus i alt."]
        let carbDates = history.carbs.map(\.date)
        for back in stride(from: count - 1, through: 0, by: -1) {
            let midnight = self.midnight(back)
            let end = min(now, midnight.addingTimeInterval(86400))
            let values = history.values(midnight.addingTimeInterval(6 * 3600), end)
            guard !values.isEmpty else { continue }
            lines.append("\(day(midnight)) (\(isKindergarten(midnight.addingTimeInterval(43200)) ? "barnehage" : "hjemme")\(back == 0 ? ", så langt" : "")): snitt \(n(mean(values))) · i mål \(share(values) { range.contains($0) }) · over 13 \(share(values) { $0 > 13 }) · under 3,9 \(share(values) { $0 < 3.9 })")
            for meal in meals(midnight.addingTimeInterval(5 * 3600), end) {
                lines.append("  " + mealLine(meal))
            }
            let morning = midnight.addingTimeInterval(6 * 3600)
            let corrections = boluses.filter { $0.date >= morning && $0.date < end && !$0.automatic && ($0.insulin ?? 0) >= 0.05 && !isMealBolus($0, carbDates: carbDates) }
            let list = corrections.isEmpty ? "ingen" : corrections.map { "\(clock($0.date)) \(n($0.insulin, 2)) E (BS \(n(history.mmol(at: $0.date))) → \(n(history.mmol(at: $0.date.addingTimeInterval(2 * 3600)))) etter 2 t)" }.joined(separator: ", ")
            lines.append("  korreksjoner for hånd uten mat: \(list) · Loop selv i alt \(n(units(morning, end) { $0.automatic }, 2)) E")
        }
        return lines
    }

    /// What he usually eats, and how it usually goes.
    func habits() -> [String] {
        let all = meals(now.addingTimeInterval(-Double(KompassHistory.days) * 86400), now)
        guard !all.isEmpty else { return [] }
        var lines = ["MATVANER (4 uker):"]

        // When he eats.
        var byHour = [Int](repeating: 0, count: 24)
        for meal in all { byHour[calendar.component(.hour, from: meal.start)] += 1 }
        lines.append("Når han spiser (antall måltider som starter i hver time): " + (5..<24).compactMap { byHour[$0] > 0 ? "\(String(format: "%02d", $0)): \(byHour[$0])" : nil }.joined(separator: " · "))

        // What he eats: each food on its own, with what followed the meals it was the biggest part of.
        struct Tally {
            var times: [Double] = []
            var carbs: [Double] = []
            var rises: [Double] = []
            var after3: [Double] = []
            var lows = 0
        }
        var byFood: [String: Tally] = [:]
        for meal in all where meal.start.addingTimeInterval(3 * 3600) <= now {
            guard let name = meal.foods.first, name != "mat", let before = history.mmol(at: meal.start) else { continue }
            let key = meal.foods.count > 1 ? meal.foods.prefix(2).joined(separator: " + ") : name
            var tally = byFood[key] ?? Tally()
            let parts = calendar.dateComponents([.hour, .minute], from: meal.start)
            tally.times.append(Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60)
            tally.carbs.append(meal.carbs)
            let three = history.values(meal.start, meal.start.addingTimeInterval(3 * 3600))
            if let peak = three.max() { tally.rises.append(peak - before) }
            if let after = history.mmol(at: meal.start.addingTimeInterval(3 * 3600)) { tally.after3.append(after - before) }
            if (history.values(meal.start, meal.start.addingTimeInterval(4 * 3600)).min() ?? 10) < 3.9 { tally.lows += 1 }
            byFood[key] = tally
        }
        let common = byFood.filter { $0.value.carbs.count >= 3 }.sorted { $0.value.carbs.count > $1.value.carbs.count }.prefix(18)
        if !common.isEmpty {
            lines.append("Mat han ofte får (måltid · antall · vanlig tid · karbo i snitt · stigning til topp innen 3 t i snitt · endring etter 3 t i snitt · antall ganger under 3,9 innen 4 t):")
            for (name, tally) in common {
                let time = mean(tally.times) ?? 0
                func signed(_ value: Double?) -> String { value.map { ($0 >= 0 ? "+" : "−") + n(abs($0)) } ?? "–" }
                lines.append("- \(name) · \(tally.carbs.count) · ca. kl. \(Kompass.clock(seconds: time * 3600)) · \(n(mean(tally.carbs), 0)) g · \(signed(mean(tally.rises))) · \(signed(mean(tally.after3))) · \(tally.lows)")
            }
        }
        return lines
    }

    func watch() -> [String] {
        let since = now.addingTimeInterval(-14 * 86400)
        let actions = history.watch.filter { $0.date >= since && $0.state != "open" && $0.state != "delivering" }
        guard !actions.isEmpty else { return [] }
        var lines = ["HØYVAKTENS DOSER OG FORSLAG (siste 14 dager): tid · BS · foreslått → hva som skjedde · BS 2 t etter · laveste innen 4 t"]
        for action in actions.suffix(40) {
            let outcome: String
            switch action.state {
            case "given":
                let who = action.givenFrom == "loopFollow" ? "forelder i LoopFollow" : action.givenFrom == "loop" ? "forelder i Loop" : "høyvakten selv"
                outcome = "\(n(action.givenUnits ?? action.units, 2)) E gitt (\(who))"
            case "declined": outcome = "avslått"
            case "failed": outcome = "pumpen tok den ikke"
            default: outcome = "ikke besvart"
            }
            lines.append("- \(day(action.date)) \(clock(action.date)) · \(n(action.glucose)) · \(n(action.units, 2)) E → \(outcome) · \(n(history.mmol(at: action.date.addingTimeInterval(2 * 3600)))) · \(n(history.values(action.date, min(now, action.date.addingTimeInterval(4 * 3600))).min()))")
        }
        return lines
    }

    func devices() -> [String] {
        let since = now.addingTimeInterval(-14 * 86400)
        let pods = history.events.filter { $0.kind == .podChange && $0.date >= since }
        let sensors = history.events.filter { $0.kind == .sensorStart && $0.date >= since }
        var lines: [String] = []
        if !pods.isEmpty { lines.append("POD-BYTTER (siste 14 dager): " + pods.map { "\(day($0.date)) \(clock($0.date))" }.joined(separator: ", ")) }
        if !sensors.isEmpty { lines.append("SENSORSTART (siste 14 dager; første døgn måler ofte ustabilt): " + sensors.map { "\(day($0.date)) \(clock($0.date))" }.joined(separator: ", ")) }
        return lines
    }

    /// The last six hours, close up.
    func lastHours() -> [String] {
        var lines = ["SISTE 6 TIMER (det som skjer nå):"]
        let start = now.addingTimeInterval(-6 * 3600)
        var cells: [String] = []
        var time = start
        while time <= now {
            // Every fifteen minutes at first, every reading the last ninety minutes.
            let step: TimeInterval = now.timeIntervalSince(time) > 90 * 60 ? 900 : 300
            if let value = history.mmol(at: time, within: step / 2 + 60) { cells.append("\(clock(time)) \(n(value))") }
            time = time.addingTimeInterval(step)
        }
        lines.append("Blodsukker: " + (cells.isEmpty ? "ingen målinger" : cells.joined(separator: " · ")))
        if let latest = history.latest {
            let age = Int(now.timeIntervalSince(latest.date) / 60)
            var line = "Siste måling: \(n(latest.mmol)) kl. \(clock(latest.date)) (\(age) min siden)"
            if let before = history.mmol(at: latest.date.addingTimeInterval(-900), within: 240) { line += " · endring siste 15 min \(latest.mmol >= before ? "+" : "−")\(n(abs(latest.mmol - before)))" }
            if let before = history.mmol(at: latest.date.addingTimeInterval(-3600), within: 240) { line += " · siste time \(latest.mmol >= before ? "+" : "−")\(n(abs(latest.mmol - before)))" }
            if age > 12 { line += " · MERK: sensoren har ikke gitt måling på \(age) min" }
            lines.append(line)
        }
        let carbDates = history.carbs.map(\.date)
        for meal in meals(start, now) {
            lines.append("Mat \(clock(meal.start)): \(meal.foods.joined(separator: ", ")), \(n(meal.carbs, 0)) g")
        }
        let hand = boluses.filter { $0.date >= start && !$0.automatic }
        if !hand.isEmpty {
            lines.append("Bolus for hånd: " + hand.map { "\(clock($0.date)) \(n($0.insulin, 2)) E (\(isMealBolus($0, carbDates: carbDates) ? "til mat" : "korreksjon"))" }.joined(separator: ", "))
        }
        let hourly = stride(from: 6, to: 0, by: -1).map { hour -> String in
            let from = now.addingTimeInterval(-Double(hour) * 3600)
            return n(units(from, from.addingTimeInterval(3600)) { $0.automatic }, 2)
        }
        lines.append("Loops automatiske bolus, time for time (eldste først): \(hourly.joined(separator: " · ")) E · basal helt av \(n(basalOffMinutes(now.addingTimeInterval(-2 * 3600), now), 0)) av siste 120 min")
        let latestAuto = boluses.filter { $0.automatic && $0.date >= now.addingTimeInterval(-90 * 60) && ($0.insulin ?? 0) > 0 }
        if !latestAuto.isEmpty {
            lines.append("Loops automatiske bolus siste 90 min, én for én: " + latestAuto.map { "\(clock($0.date)) \(n($0.insulin, 2))" }.joined(separator: " · ") + " E")
        }
        lines.append("Aktivt insulin fra bolus nå (for hånd og automatisk; basal er ikke med): \(n(insulinOnBoard(at: now), 2)) E · for 1 t siden \(n(insulinOnBoard(at: now.addingTimeInterval(-3600)), 2)) E · karbo som ikke er tatt opp ennå (grovt regnet): \(n(carbsOnBoard(at: now), 0)) g")
        if let pod = history.events.last(where: { $0.kind == .podChange }) {
            lines.append("Poden er \(n(now.timeIntervalSince(pod.date) / 3600, 0)) timer gammel.")
        }
        return lines
    }

    func patternMemory() -> [String] {
        guard !memory.patternNotes.isEmpty else { return [] }
        var lines = ["FAMILIENS ORD OM MØNSTRE DU HAR FUNNET FØR (gjelder til de sier noe annet):"]
        for note in memory.patternNotes.suffix(30) {
            switch note.kind {
            case .removed:
                lines.append("- FJERNET \(Kompass.day(note.date, calendar)): «\(note.patternTitle)» (id \(note.patternID); du mente: \(note.patternCause)). Grunn: «\(note.text)». Ikke ta det med igjen, og ikke bygg vurderinger eller forslag på det.")
            case .info:
                lines.append("- TILLEGGSINFO \(Kompass.day(note.date, calendar)) om «\(note.patternTitle)» (id \(note.patternID)): «\(note.text)». Vurder mønsteret på nytt med dette.")
            }
        }
        return lines
    }

    func previousText() -> [String] {
        guard let previous else { return [] }
        var lines = ["DIN FORRIGE VURDERING (\(day(previous.createdAt)) kl. \(clock(previous.createdAt)), BS \(n(previous.glucoseMmol))). Du er samme lege nå: behold mønstre (med samme id) og innstillingsdom som fortsatt stemmer, og endre bare når dataene eller familiens ord gir grunn til det. «Nå» skrives alltid på nytt."]
        lines.append("Nå den gang: \(previous.now.headline) Videre: \(previous.now.aheadText)")
        lines.append("Helhet: \(previous.summary)")
        for pattern in previous.patterns {
            lines.append("- mønster \(pattern.id): \(pattern.title) (\(pattern.when), \(pattern.count)). \(pattern.cause)")
        }
        lines.append("Innstillinger: \(previous.settings.verdict)")
        for package in previous.settings.packages {
            lines.append("- forslag \(package.id): \(package.title): " + package.changes.map { "\($0.setting.rawValue) \($0.startHour)–\($0.endHour) \(Kompass.n($0.from, 2)) → \(Kompass.n($0.to, 2))" }.joined(separator: "; "))
        }
        return lines
    }

    // MARK: The whole journal

    /// Everything, the lasting parts first and what changes with every reading last.
    func text() -> String {
        let sections: [[String]] = [
            about(),
            settingsNow(),
            changes(),
            weeks(),
            hours(),
            nights(),
            days(),
            habits(),
            watch(),
            devices(),
            patternMemory(),
            previousText(),
            timeLine(),
            lastHours(),
        ]
        return sections.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }
}
