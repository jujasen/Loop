//
//  KompassData.swift
//  Loop and LoopFollow (the same file in both apps)
//
//  What Kompass knows about him, read straight from Nightscout in both apps: the readings, the
//  food and the insulin of the last four weeks, every setting Loop uses, what has been changed,
//  and what the high watch has done. Both apps read the same things the same way, so the
//  assessment is the same whichever phone asks for it.
//
//  Julia, 18 December 2026: "det er UFATTELIG viktig at AI'en har på en måte samme hjerne for
//  hele denne siden og alle seksjonene".
//

import Foundation

// MARK: - What happened

struct KompassReading: Codable, Equatable {
    var date: Date
    var mmol: Double
}

struct KompassEvent: Codable, Equatable {
    enum Kind: String, Codable {
        case carbs
        case bolus
        case tempBasal
        case podChange
        case sensorStart
    }

    var date: Date
    var kind: Kind
    var carbs: Double? = nil
    var insulin: Double? = nil
    var food: String? = nil
    /// Loop's own small boluses, given every loop without anyone choosing them.
    var automatic = false
    var absorptionMinutes: Double? = nil
    /// A temporary basal: U/h and how long.
    var rate: Double? = nil
    var minutes: Double? = nil
}

/// One thing the high watch did or suggested.
struct KompassWatchAction: Codable, Equatable {
    var id: String
    var date: Date
    var glucose: Double?
    var units: Double
    var givenUnits: Double?
    var state: String
    var kind: String?
    var givenFrom: String?
}

/// One change to the settings, as Loop keeps them in `loopSettingsHistory`.
struct KompassSettingsChange: Codable, Equatable {
    var date: Date
    var text: String
}

// MARK: - The settings in use

struct KompassSettings: Codable, Equatable {
    struct Item: Codable, Equatable {
        /// Seconds after midnight.
        var start: Double
        var value: Double
    }

    var basal: [Item] = []
    /// Grams per unit.
    var carbRatio: [Item] = []
    /// mmol/L per unit.
    var sensitivity: [Item] = []
    var targetLow: [Item] = []
    var targetHigh: [Item] = []
    var maximumBolus: Double?
    var maximumBasal: Double?
    /// The glucose safety limit, mmol/L.
    var suspendThreshold: Double?
    var preMealLow: Double?
    var preMealHigh: Double?
    var dosingStrategy: String?
    var closedLoop: Bool?
    var partialApplication: Double?
    var glucoseBasedApplication: Bool?
    var insulinName: String?
    var insulinModel: String?
    var insulinPeakMinutes: Double?
    var insulinHours: Double?
    var insulinDelayMinutes: Double?
    /// The high watch, as Loop shares it: numbers and switches by name.
    var highWatch: [String: Double] = [:]
    var highWatchMode: String?
    var lowWatchOn: Bool?
    var fatProteinOn: Bool?

    static func value(at seconds: Double, in items: [Item]) -> Double? {
        items.last { $0.start <= seconds }?.value ?? items.first?.value
    }

    /// The Nightscout profile Loop uploads, with its `loopSettings`.
    init(profile: [String: Any]) {
        let store = profile["store"] as? [String: Any] ?? [:]
        let name = profile["defaultProfile"] as? String ?? "Default"
        let values = store[name] as? [String: Any] ?? store.values.first as? [String: Any] ?? [:]
        let mgdl = ((values["units"] as? String) ?? (profile["units"] as? String) ?? "mmol").lowercased().contains("mg")
        let glucoseScale = mgdl ? 1 / Kompass.mgdlPerMmol : 1
        func items(_ key: String, scale: Double = 1) -> [Item] {
            (values[key] as? [[String: Any]] ?? []).compactMap { item in
                guard let value = Kompass.number(item["value"]), let start = Kompass.number(item["timeAsSeconds"]) else { return nil }
                return Item(start: start, value: value * scale)
            }.sorted { $0.start < $1.start }
        }
        basal = items("basal")
        carbRatio = items("carbratio")
        sensitivity = items("sens", scale: glucoseScale)
        targetLow = items("target_low", scale: glucoseScale)
        targetHigh = items("target_high", scale: glucoseScale)

        let loop = profile["loopSettings"] as? [String: Any] ?? [:]
        maximumBolus = Kompass.number(loop["maximumBolus"])
        maximumBasal = Kompass.number(loop["maximumBasalRatePerHour"])
        suspendThreshold = Kompass.number(loop["minimumBGGuard"]).map { $0 > 30 ? $0 / Kompass.mgdlPerMmol : $0 }
        if let range = loop["preMealTargetRange"] as? [Any], range.count == 2, let low = Kompass.number(range[0]), let high = Kompass.number(range[1]) {
            preMealLow = low > 30 ? low / Kompass.mgdlPerMmol : low
            preMealHigh = high > 30 ? high / Kompass.mgdlPerMmol : high
        }
        dosingStrategy = loop["dosingStrategy"] as? String
        closedLoop = loop["dosingEnabled"] as? Bool
        partialApplication = Kompass.number(loop["bolusPartialApplicationFactor"])
        glucoseBasedApplication = loop["glucoseBasedApplicationFactorEnabled"] as? Bool
        let insulin = loop["insulin"] as? [String: Any] ?? [:]
        insulinName = insulin["pumpInsulinTypeName"] as? String
        insulinModel = (insulin["effectiveModel"] as? String) ?? (loop["insulinModel"] as? String)
        insulinPeakMinutes = Kompass.number(insulin["peakMinutes"])
        insulinHours = Kompass.number(insulin["durationHours"])
        insulinDelayMinutes = Kompass.number(insulin["delayMinutes"])
        let watch = loop["eveningWatch"] as? [String: Any] ?? [:]
        for (key, value) in watch {
            if let flag = value as? Bool {
                highWatch[key] = flag ? 1 : 0
            } else if let number = Kompass.number(value) {
                highWatch[key] = number
            }
        }
        highWatchMode = watch["mode"] as? String
        lowWatchOn = (loop["lowWatch"] as? [String: Any])?["isOn"] as? Bool
        fatProteinOn = (loop["fatProteinBoost"] as? [String: Any])?["enabled"] as? Bool
    }

    init() {}
}

// MARK: - Everything, kept on the phone

struct KompassHistory: Codable, Equatable {
    /// Oldest first, one per five minutes.
    var readings: [KompassReading] = []
    /// Oldest first.
    var events: [KompassEvent] = []
    var watch: [KompassWatchAction] = []
    var settings = KompassSettings()
    var changes: [KompassSettingsChange] = []
    /// The schedules as they stood a week ago, for those changed since.
    var weekAgo: [String]?
    var readingsThrough: Date?
    var eventsThrough: Date?
    var fetchedAt: Date?

    static let days = 28

    var latest: KompassReading? { readings.last }

    func mmol(at date: Date, within: TimeInterval = 600) -> Double? {
        guard let index = index(atOrAfter: date) else {
            return readings.last.flatMap { abs($0.date.timeIntervalSince(date)) <= within ? $0.mmol : nil }
        }
        var best = readings[index]
        if index > 0, abs(readings[index - 1].date.timeIntervalSince(date)) < abs(best.date.timeIntervalSince(date)) {
            best = readings[index - 1]
        }
        return abs(best.date.timeIntervalSince(date)) <= within ? best.mmol : nil
    }

    func readings(_ start: Date, _ end: Date) -> ArraySlice<KompassReading> {
        let from = index(atOrAfter: start) ?? readings.count
        let to = index(atOrAfter: end) ?? readings.count
        return readings[from..<max(from, to)]
    }

    func values(_ start: Date, _ end: Date) -> [Double] {
        readings(start, end).map(\.mmol)
    }

    /// The first reading at or after `date`, by binary search.
    private func index(atOrAfter date: Date) -> Int? {
        var low = 0
        var high = readings.count
        while low < high {
            let middle = (low + high) / 2
            if readings[middle].date < date {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low < readings.count ? low : nil
    }

    var carbs: [KompassEvent] { events.filter { $0.kind == .carbs && ($0.carbs ?? 0) >= 1 } }
    var boluses: [KompassEvent] { events.filter { $0.kind == .bolus && ($0.insulin ?? 0) > 0 } }

    /// The newest food or insulin given by hand: what changes the picture.
    var latestAction: Date? {
        events.filter { $0.kind == .carbs || ($0.kind == .bolus && !$0.automatic) }.map(\.date).max()
    }
}

// MARK: - Nightscout

/// How each app reaches Nightscout: Loop with its API secret, LoopFollow with its token.
struct KompassNightscout {
    enum Failure: LocalizedError {
        case notSetUp
        case http(Int)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .notSetUp: return "Nightscout er ikke satt opp."
            case .http(let status): return "Nightscout svarte \(status)."
            case .unreadable: return "Kunne ikke lese svaret fra Nightscout."
            }
        }
    }

    /// A request for a path like "/api/v1/entries.json" with these query items; nil when
    /// Nightscout is not set up.
    var request: (_ path: String, _ query: [URLQueryItem]) -> URLRequest?
    var session: URLSession = .shared

    func get(_ path: String, _ query: [(String, String)]) async throws -> Any {
        guard var request = request(path, query.map { URLQueryItem(name: $0.0, value: $0.1) }) else { throw Failure.notSetUp }
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw Failure.http(http.statusCode) }
        guard let object = try? JSONSerialization.jsonObject(with: data) else { throw Failure.unreadable }
        return object
    }

    func send(_ path: String, method: String, body: [String: Any]?) async throws {
        guard var request = request(path, []) else { throw Failure.notSetUp }
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (_, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw Failure.http(http.statusCode) }
    }

    // MARK: Documents in the food collection

    /// The document of this type, as stored; nil when there is none.
    func document(type: String) async throws -> [String: Any]? {
        let found = try await get("/api/v1/food.json", [("find[type]", type), ("count", "1")])
        return (found as? [[String: Any]])?.first
    }

    /// Replaces the document. Nightscout up to 15.0.6 finds it by `_id` and `created_at`, so it
    /// carries a fixed `created_at`, and one stored under another is deleted and put back once.
    func put(_ document: [String: Any], id: String) async throws {
        var body = document
        body["_id"] = id
        body["created_at"] = "2026-01-01T00:00:00.000Z"
        do {
            try await send("/api/v1/food/", method: "PUT", body: body)
        } catch Failure.http(let status) where status >= 500 {
            try await send("/api/v1/food/\(id)", method: "DELETE", body: nil)
            try await send("/api/v1/food/", method: "PUT", body: body)
        }
    }

    // MARK: History

    /// `history` brought up to date: only what is new since the last time is asked for, and the
    /// last day of food and insulin is read again, since it may be entered late or deleted.
    /// `readingsOnly` is for while the page stays open: just the newest glucose.
    func refreshed(_ history: KompassHistory, now: Date = Date(), readingsOnly: Bool = false) async throws -> KompassHistory {
        var history = history
        let oldest = now.addingTimeInterval(-Double(KompassHistory.days) * 86400)

        // Readings.
        var from = max(oldest, (history.readingsThrough ?? oldest).addingTimeInterval(-1800))
        var byBucket: [Int: KompassReading] = [:]
        for reading in history.readings where reading.date >= oldest && reading.date < from {
            byBucket[Int(reading.date.timeIntervalSince1970 / 300)] = reading
        }
        while from < now {
            let to = min(now.addingTimeInterval(60), from.addingTimeInterval(7 * 86400))
            let found = try await get("/api/v1/entries.json", [
                ("find[date][$gte]", String(Int(from.timeIntervalSince1970 * 1000))),
                ("find[date][$lt]", String(Int(to.timeIntervalSince1970 * 1000))),
                ("count", "5000"),
            ])
            for entry in found as? [[String: Any]] ?? [] {
                guard let sgv = Kompass.number(entry["sgv"]), sgv > 20, let millis = Kompass.number(entry["date"]) else { continue }
                let date = Date(timeIntervalSince1970: millis / 1000)
                byBucket[Int(date.timeIntervalSince1970 / 300)] = KompassReading(date: date, mmol: sgv / Kompass.mgdlPerMmol)
            }
            from = to
        }
        history.readings = byBucket.values.sorted { $0.date < $1.date }
        history.readingsThrough = history.readings.last?.date ?? history.readingsThrough
        if readingsOnly {
            // Food and insulin of the last hours too, so an assessment made before them ends.
            if let found = try? await get("/api/v1/treatments.json", [
                ("find[created_at][$gte]", Kompass.iso(now.addingTimeInterval(-6 * 3600))),
                ("count", "300"),
            ]) as? [[String: Any]] {
                let fresh = found.compactMap(KompassParsing.event).filter { $0.kind == .carbs || $0.kind == .bolus }
                history.events = KompassParsing.unique(history.events + fresh)
            }
            return history
        }

        // Food, insulin and the rest.
        var eventsFrom = max(oldest, (history.eventsThrough ?? oldest).addingTimeInterval(-86400))
        var events = history.events.filter { $0.date >= oldest && $0.date < eventsFrom }
        var watch: [String: KompassWatchAction] = [:]
        for action in history.watch where action.date >= oldest { watch[action.id] = action }
        while eventsFrom < now {
            let to = min(now.addingTimeInterval(3600), eventsFrom.addingTimeInterval(7 * 86400))
            let found = try await get("/api/v1/treatments.json", [
                ("find[created_at][$gte]", Kompass.iso(eventsFrom)),
                ("find[created_at][$lt]", Kompass.iso(to)),
                ("count", "20000"),
            ])
            for treatment in found as? [[String: Any]] ?? [] {
                if treatment["eventType"] as? String == "Evening Watch Log" {
                    for action in KompassParsing.watchActions(treatment) { watch[action.id] = action }
                } else if let event = KompassParsing.event(treatment) {
                    events.append(event)
                }
            }
            eventsFrom = to
        }
        history.events = KompassParsing.unique(events)
        history.watch = watch.values.sorted { $0.date < $1.date }
        history.eventsThrough = now

        if let profiles = try await get("/api/v1/profile.json", [("count", "1")]) as? [[String: Any]], let profile = profiles.first {
            history.settings = KompassSettings(profile: profile)
        }
        if let document = try? await document(type: "loopSettingsHistory") {
            history.changes = KompassParsing.changes(document, since: now.addingTimeInterval(-21 * 86400))
            history.weekAgo = KompassParsing.schedulesBefore(document, since: now.addingTimeInterval(-7 * 86400))
        }
        history.fetchedAt = now
        return history
    }
}

// MARK: - Reading Nightscout's shapes

enum KompassParsing {
    static func date(_ treatment: [String: Any]) -> Date? {
        for key in ["timestamp", "created_at", "date"] {
            if let text = treatment[key] as? String, let date = Kompass.date(text) { return date }
        }
        return nil
    }

    static func event(_ treatment: [String: Any]) -> KompassEvent? {
        guard let date = date(treatment) else { return nil }
        switch treatment["eventType"] as? String {
        case "Temp Basal":
            guard let rate = Kompass.number(treatment["rate"]) ?? Kompass.number(treatment["absolute"]), let minutes = Kompass.number(treatment["duration"]) else { return nil }
            return KompassEvent(date: date, kind: .tempBasal, automatic: true, rate: rate, minutes: minutes)
        case "Site Change":
            return KompassEvent(date: date, kind: .podChange)
        case "Sensor Start":
            return KompassEvent(date: date, kind: .sensorStart)
        case "Note", "Remote Command", "AI Bolus Suggestion", "Insight Feedback", "Alert Settings":
            return nil
        default:
            if let carbs = Kompass.number(treatment["carbs"]), carbs > 0 {
                let food = (treatment["foodType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return KompassEvent(date: date, kind: .carbs, carbs: carbs, food: food?.isEmpty == false ? food : nil, absorptionMinutes: Kompass.number(treatment["absorptionTime"]))
            }
            if let insulin = Kompass.number(treatment["insulin"]), insulin > 0 {
                return KompassEvent(date: date, kind: .bolus, insulin: insulin, automatic: treatment["automatic"] as? Bool ?? false)
            }
            return nil
        }
    }

    static func watchActions(_ treatment: [String: Any]) -> [KompassWatchAction] {
        (treatment["actions"] as? [[String: Any]] ?? []).compactMap { action in
            guard let id = action["id"] as? String, let date = (action["date"] as? String).flatMap(Kompass.date), let units = Kompass.number(action["units"]) else { return nil }
            return KompassWatchAction(
                id: id, date: date, glucose: Kompass.number(action["glucose"]), units: units,
                givenUnits: Kompass.number(action["givenUnits"]), state: action["state"] as? String ?? "",
                kind: action["kind"] as? String, givenFrom: action["givenFrom"] as? String
            )
        }
    }

    /// Oldest first, with the same entry read twice kept once.
    static func unique(_ events: [KompassEvent]) -> [KompassEvent] {
        var seen = Set<String>()
        return events.sorted { $0.date < $1.date }.filter { event in
            let key = "\(event.kind.rawValue)|\(Int(event.date.timeIntervalSince1970))|\(event.carbs ?? 0)|\(event.insulin ?? 0)|\(event.rate ?? 0)"
            return seen.insert(key).inserted
        }
    }

    static let settingNames: [String: String] = [
        "carbRatio": "Karbofaktor", "insulinSensitivity": "Insulinfølsomhet (ISF)", "basalRate": "Basal",
        "correctionRange": "Korreksjonsområde", "preMealRange": "Før måltid-mål", "workoutRange": "Treningsmål",
        "suspendThreshold": "Sikkerhetsgrense", "maximumBasalRate": "Maks basal", "maximumBolus": "Maks bolus",
        "insulinModel": "Insulinmodell", "dosingStrategy": "Dosering", "closedLoop": "Lukket loop",
    ]

    /// The changes to the settings since `since`, oldest first, in words.
    static func changes(_ document: [String: Any], since: Date) -> [KompassSettingsChange] {
        var result: [KompassSettingsChange] = []
        for entry in document["entries"] as? [[String: Any]] ?? [] {
            guard let date = (entry["date"] as? String).flatMap(Kompass.date), date >= since else { continue }
            let before = entry["before"] as? [String: Any] ?? [:]
            let after = entry["after"] as? [String: Any] ?? [:]
            var parts: [String] = []
            for key in entry["changed"] as? [String] ?? [] {
                let name = settingNames[key] ?? key
                let scale = key == "insulinSensitivity" ? Kompass.mgdlPerMmol : 1
                let digits = key == "basalRate" ? 2 : 1
                if let old = before[key] as? [[String: Any]], let new = after[key] as? [[String: Any]] {
                    func items(_ list: [[String: Any]]) -> [KompassSettings.Item] {
                        list.compactMap { item in
                            guard let start = Kompass.number(item["start"]) else { return nil }
                            if let value = Kompass.number(item["value"]) { return KompassSettings.Item(start: start, value: value / scale) }
                            // A range: the lower end tells the direction.
                            if let low = Kompass.number(item["min"]) { return KompassSettings.Item(start: start, value: low / Kompass.mgdlPerMmol) }
                            return nil
                        }.sorted { $0.start < $1.start }
                    }
                    let oldItems = items(old)
                    let newItems = items(new)
                    let starts = Set(oldItems.map(\.start)).union(newItems.map(\.start)).sorted()
                    let changed = starts.compactMap { start -> String? in
                        guard let from = KompassSettings.value(at: start, in: oldItems), let to = KompassSettings.value(at: start, in: newItems), abs(from - to) > 0.0001 else { return nil }
                        return "fra kl. \(Kompass.clock(seconds: start)) \(Kompass.n(from, digits)) → \(Kompass.n(to, digits))"
                    }
                    // The same values in fewer or more stretches is no change to how he is dosed.
                    if !changed.isEmpty { parts.append("\(name) \(changed.joined(separator: ", "))") }
                } else if let old = Kompass.number(before[key]), let new = Kompass.number(after[key]) {
                    let glucose = key == "suspendThreshold"
                    parts.append("\(name) \(Kompass.n(glucose ? old / Kompass.mgdlPerMmol : old, 2)) → \(Kompass.n(glucose ? new / Kompass.mgdlPerMmol : new, 2))")
                } else {
                    parts.append(name)
                }
            }
            guard !parts.isEmpty else { continue }
            let set = (entry["daySet"] as? String).map { $0 == "kindergarten" ? " [sett barnehage]" : " [sett hjemme]" } ?? ""
            result.append(KompassSettingsChange(date: date, text: parts.joined(separator: "; ") + set))
        }
        return result.sorted { $0.date < $1.date }
    }

    /// The schedules as they stood `since`, for those that have changed after it: the model
    /// compares them with the ones in use now to see how much weaker or stronger he is dosed.
    static func schedulesBefore(_ document: [String: Any], since: Date) -> [String] {
        let entries = (document["entries"] as? [[String: Any]] ?? [])
            .compactMap { entry -> (Date, [String: Any])? in
                guard let date = (entry["date"] as? String).flatMap(Kompass.date), date >= since else { return nil }
                return (date, entry)
            }
            .sorted { $0.0 < $1.0 }
        var lines: [String] = []
        for key in ["basalRate", "carbRatio", "insulinSensitivity", "correctionRange"] {
            guard let first = entries.first(where: { ($0.1["changed"] as? [String] ?? []).contains(key) }),
                  let old = (first.1["before"] as? [String: Any])?[key] as? [[String: Any]] else { continue }
            let scale = key == "insulinSensitivity" || key == "correctionRange" ? Kompass.mgdlPerMmol : 1
            let digits = key == "basalRate" ? 2 : 1
            let items = old.compactMap { item -> (Double, String)? in
                guard let start = Kompass.number(item["start"]) else { return nil }
                if let value = Kompass.number(item["value"]) { return (start, Kompass.n(value / scale, digits)) }
                if let low = Kompass.number(item["min"]), let high = Kompass.number(item["max"]) { return (start, "\(Kompass.n(low / scale))–\(Kompass.n(high / scale))") }
                return nil
            }.sorted { $0.0 < $1.0 }
            guard !items.isEmpty else { continue }
            lines.append("\(settingNames[key] ?? key): " + items.map { "fra \(Kompass.clock(seconds: $0.0)) \($0.1)" }.joined(separator: ", "))
        }
        return lines
    }
}

// MARK: - Small helpers

enum Kompass {
    static let name = "Kompass"
    static let mgdlPerMmol = 18.0182

    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoPlain = ISO8601DateFormatter()

    static func date(_ text: String) -> Date? {
        isoFractional.date(from: text) ?? isoPlain.date(from: text)
    }

    static func iso(_ date: Date) -> String {
        isoFractional.string(from: date)
    }

    /// "8,4": a number the Norwegian way.
    static func n(_ value: Double?, _ digits: Int = 1) -> String {
        guard let value else { return "–" }
        return String(format: "%.\(digits)f", value).replacingOccurrences(of: ".", with: ",")
    }

    static func clock(seconds: Double) -> String {
        let minutes = Int(seconds / 60) % 1440
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    static let weekdays = ["søn", "man", "tir", "ons", "tor", "fre", "lør"]

    /// "tir 8.12".
    static func day(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.day, .month, .weekday], from: date)
        return "\(weekdays[((parts.weekday ?? 1) + 6) % 7]) \(parts.day ?? 0).\(parts.month ?? 0)"
    }

    /// "2026-12-08", the day's name in what the AI answers.
    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(dayKey: String, _ calendar: Calendar) -> Date? {
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
