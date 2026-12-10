//
//  CareAlerts.swift
//  Loop
//
//  The alerts that replace the Dexcom alerts and LoopFollow's alarms (Julia, 1 December 2026):
//  ordinary push notifications, the same on this phone and in every LoopFollow, that stop
//  repeating once someone has tapped one and come into the app, and stay quiet for a while
//  after that unless it gets worse.
//
//  Loop decides for everyone. Each kind of alert has one shared rule; an episode lasts from the
//  moment its condition holds until it has clearly passed; every phone says only which kinds it
//  wants and when it wants a sound. This file is the pure part: given the state, the readings and
//  the rules, what happens now. The manager posts and sends what it returns.
//
//  Defaults were set against 42 days of Walter's data (20 Oct – 1 Dec 2026) with someone confirming
//  within two minutes: urgent low 0.2, low 1.2, high 1.2 pushes a day; Loop not running for 20
//  minutes 0.3 a day. Falling fast (2 Dec 2026, 38 days): 3 mg/dL a minute under 10 mmol/L, 1.3 a day.
//
//  Each phone says per kind how it wants it by day and by night: a critical alert with the kind's
//  melody that gets through silent mode and Focus (as Dexcom's do), a notification with the melody,
//  one without sound, or nothing. Always ordinary notifications, never an alarm screen (Julia,
//  2 December 2026: «lav og kritisk lav må jo dominere», but no siren with a player).
//

import Foundation
import LoopKit

enum CareAlertKind: String, Codable, CaseIterable, Identifiable {
    case urgentLow
    case low
    case fallingFast
    case high
    case notLooping
    case pumpFailure

    var id: String { rawValue }

    var usesGlucose: Bool { self == .urgentLow || self == .low || self == .fallingFast || self == .high }
    var hasThreshold: Bool { usesGlucose }
    var hasDelay: Bool { self == .low || self == .high || self == .notLooping }
    var hasRate: Bool { self == .fallingFast }

    /// The melody, the same file in Loop and LoopFollow.
    var soundFile: String {
        switch self {
        case .urgentLow: return "loop-urgent-low.caf"
        case .low: return "loop-low.caf"
        case .fallingFast: return "loop-falling.caf"
        case .high: return "loop-high.caf"
        case .notLooping, .pumpFailure: return "loop-attention.caf"
        }
    }

    var isLow: Bool { self == .urgentLow || self == .low }
}

/// One rule per kind, the same for everyone. Glucose in mg/dL, times in minutes.
struct CareAlertRule: Codable, Equatable {
    var kind: CareAlertKind
    var isOn: Bool
    /// mg/dL. Falling fast: only under this (400 = at any level).
    var threshold: Double
    /// How long the condition must hold first (low and high: every reading in that time).
    var delay: Int
    /// Minutes between pushes while nobody has confirmed; 0 = once.
    var `repeat`: Int
    /// Minutes of quiet after someone confirmed.
    var quiet: Int
    /// Falling fast: mg/dL a minute over the last 15 minutes (Dexcom offers 2 and 3).
    var rate: Double?

    init(kind: CareAlertKind, isOn: Bool, threshold: Double, delay: Int, repeat: Int, quiet: Int, rate: Double? = nil) {
        self.kind = kind
        self.isOn = isOn
        self.threshold = threshold
        self.delay = delay
        self.repeat = `repeat`
        self.quiet = quiet
        self.rate = rate
    }

    /// Falling fast at any level.
    static let anyLevel: Double = 400

    static func standard(_ kind: CareAlertKind) -> CareAlertRule {
        switch kind {
        case .urgentLow: return CareAlertRule(kind: kind, isOn: true, threshold: 54, delay: 0, repeat: 5, quiet: 15)
        case .low: return CareAlertRule(kind: kind, isOn: true, threshold: 70, delay: 0, repeat: 15, quiet: 30)
        case .fallingFast: return CareAlertRule(kind: kind, isOn: true, threshold: 180, delay: 0, repeat: 0, quiet: 60, rate: 3)
        case .high: return CareAlertRule(kind: kind, isOn: true, threshold: 252, delay: 30, repeat: 30, quiet: 120)
        case .notLooping: return CareAlertRule(kind: kind, isOn: true, threshold: 0, delay: 20, repeat: 30, quiet: 60)
        case .pumpFailure: return CareAlertRule(kind: kind, isOn: true, threshold: 0, delay: 0, repeat: 30, quiet: 60)
        }
    }

    static var standardRules: [CareAlertKind: CareAlertRule] {
        Dictionary(uniqueKeysWithValues: CareAlertKind.allCases.map { ($0, standard($0)) })
    }

    /// Within what is safe and sensible; an urgent low can't be switched off or silenced for long.
    func clamped() -> CareAlertRule {
        var rule = self
        func clamp<T: Comparable>(_ value: T, _ low: T, _ high: T) -> T { min(max(value, low), high) }
        switch kind {
        case .urgentLow:
            rule.isOn = true
            rule.threshold = clamp(threshold, 40, 70)
            rule.delay = 0
            rule.repeat = clamp(self.repeat, 5, 15)
            rule.quiet = clamp(quiet, 5, 15)
            return rule
        case .low:
            rule.threshold = clamp(threshold, 60, 100)
        case .fallingFast:
            rule.threshold = clamp(threshold, 100, Self.anyLevel)
            rule.rate = clamp(rate ?? 3, 1.5, 4)
            rule.delay = 0
        case .high:
            rule.threshold = clamp(threshold, 160, 400)
        case .notLooping:
            rule.threshold = 0
            rule.delay = clamp(delay, 10, 120)
        case .pumpFailure:
            rule.threshold = 0
            rule.delay = 0
        }
        if kind == .low || kind == .high {
            rule.delay = clamp(delay, 0, 120)
        }
        if !kind.hasRate { rule.rate = nil }
        rule.repeat = self.repeat <= 0 ? 0 : clamp(self.repeat, 5, 120)
        rule.quiet = clamp(quiet, 5, 240)
        return rule
    }

    /// Rules one by one: a kind this Loop doesn't know (from a newer LoopFollow) skips that rule only.
    static func decodeList(_ data: Data) -> [CareAlertRule] {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return raw.compactMap { item in
            guard let itemData = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? JSONDecoder().decode(CareAlertRule.self, from: itemData)
        }
    }
}

/// How one phone wants one kind at a time of day.
enum CareAlertLevel: String, Codable, CaseIterable, Identifiable {
    /// A critical alert with the melody: through silent mode and Focus once Apple has granted the app
    /// critical alerts, until then an ordinary notification with the melody.
    case critical
    /// A notification with the melody; quiet when the phone is on silent.
    case sound
    /// A notification without sound.
    case silent
    /// Nothing on this phone.
    case off

    var id: String { rawValue }
    var makesSound: Bool { self == .critical || self == .sound }

    /// "alarm" was this level's name for a day, in test builds only.
    init?(name: String) {
        self.init(rawValue: name == "alarm" ? "critical" : name)
    }
}

/// What alerts v1 said per phone, still written for an older Loop or LoopFollow.
enum CareAlertSound: String, Codable, CaseIterable, Identifiable {
    case always
    case day
    case never

    var id: String { rawValue }
}

/// One kind on one phone: by day and by night.
struct CareAlertChoice: Codable, Equatable {
    var day: CareAlertLevel
    var night: CareAlertLevel

    init(day: CareAlertLevel, night: CareAlertLevel) {
        self.day = day
        self.night = night
    }

    init(_ both: CareAlertLevel) {
        self.init(day: both, night: both)
    }

    /// From alerts v1. Lows that had a sound become critical: they must get through.
    init(receive: Bool, sound: CareAlertSound, kind: CareAlertKind) {
        if !receive {
            self.init(.off)
        } else {
            switch sound {
            case .always: self.init(.sound)
            case .day: self.init(day: .sound, night: .silent)
            case .never: self.init(.silent)
            }
            if kind.isLow {
                if day == .sound { day = .critical }
                if night == .sound { night = .critical }
            }
        }
    }

    var receive: Bool { day != .off || night != .off }

    var legacySound: CareAlertSound {
        if day.makesSound && night.makesSound { return .always }
        return day.makesSound ? .day : .never
    }

    func level(night isNight: Bool) -> CareAlertLevel { isNight ? night : day }

    /// What a parent's LoopFollow gets until its owner chooses.
    static func followerStandard(_ kind: CareAlertKind) -> CareAlertChoice {
        switch kind {
        case .urgentLow, .low: return CareAlertChoice(.critical)
        case .high: return CareAlertChoice(day: .sound, night: .silent)
        case .fallingFast, .notLooping, .pumpFailure: return CareAlertChoice(.sound)
        }
    }

    /// What the phone by the child gets: a sound by day, silent at night, when a parent's phone wakes someone.
    static func loopPhoneStandard(_ kind: CareAlertKind) -> CareAlertChoice {
        switch kind {
        case .urgentLow, .low: return CareAlertChoice(day: .critical, night: .silent)
        case .notLooping: return CareAlertChoice(.off)
        default: return CareAlertChoice(day: .sound, night: .silent)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case day, night, receive, sound
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(day, forKey: .day)
        try container.encode(night, forKey: .night)
        try container.encode(receive, forKey: .receive)
        try container.encode(legacySound, forKey: .sound)
    }

    /// Without the kind no v1 choice can be read; `CareAlertDelivery` reads those.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let day = CareAlertLevel(name: try container.decode(String.self, forKey: .day)),
              let night = CareAlertLevel(name: try container.decode(String.self, forKey: .night))
        else { throw DecodingError.dataCorruptedError(forKey: .day, in: container, debugDescription: "unknown level") }
        self.day = day
        self.night = night
    }

    /// v2 when it has day and night, else v1.
    static func decode(_ raw: Any, kind: CareAlertKind) -> CareAlertChoice? {
        guard let dictionary = raw as? [String: Any] else { return nil }
        if let day = (dictionary["day"] as? String).flatMap(CareAlertLevel.init(name:)),
           let night = (dictionary["night"] as? String).flatMap(CareAlertLevel.init(name:)) {
            return CareAlertChoice(day: day, night: night)
        }
        let receive = dictionary["receive"] as? Bool ?? true
        let sound = (dictionary["sound"] as? String).flatMap(CareAlertSound.init(rawValue:)) ?? .always
        return CareAlertChoice(receive: receive, sound: sound, kind: kind)
    }
}

/// The night, in minutes after local midnight; may run over midnight.
struct CareAlertNight: Codable, Equatable {
    var start: Int
    var end: Int

    static let standard = CareAlertNight(start: 22 * 60, end: 7 * 60)

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if start == end { return false }
        return start < end ? (minute >= start && minute < end) : (minute >= start || minute < end)
    }
}

/// The Loop phone's own alerts switched off for a while, here or from LoopFollow: a parent at home
/// takes them while the phone is in kindergarten (Julia, 10 December 2026). Every LoopFollow still
/// gets them, and a low still reaches this phone when no LoopFollow can be reached with a sound.
struct CareAlertMute: Codable, Equatable {
    var since: Date
    /// nil: until someone turns them on again.
    var until: Date?
    var by: String?

    func isActive(at date: Date) -> Bool {
        until.map { date < $0 } ?? true
    }

    /// The Loop phone's level for a kind now. `followers`: the level of every LoopFollow Loop has a
    /// push address for. Muted, the phone gets nothing; but a low nobody else hears keeps its level.
    static func loopPhoneLevel(_ kind: CareAlertKind, chosen: CareAlertLevel, mute: CareAlertMute?, followers: [CareAlertLevel], at date: Date) -> CareAlertLevel {
        guard let mute, mute.isActive(at: date) else { return chosen }
        if kind.isLow, !followers.contains(where: \.makesSound) { return chosen }
        return .off
    }
}

/// What one phone wants: per kind, how by day and how by night.
struct CareAlertDelivery: Codable, Equatable {
    var person: String
    var night: CareAlertNight
    var choices: [CareAlertKind: CareAlertChoice]
    /// For kinds it doesn't mention (a phone from before falling fast, say).
    var isLoopPhone = false

    static var loopPhoneStandard: CareAlertDelivery {
        CareAlertDelivery(
            person: String(localized: "Loop Phone", comment: "Care alerts: default name of the phone running Loop, shown as who confirmed"),
            night: .standard,
            choices: Dictionary(uniqueKeysWithValues: CareAlertKind.allCases.map { ($0, CareAlertChoice.loopPhoneStandard($0)) }),
            isLoopPhone: true
        )
    }

    func choice(_ kind: CareAlertKind) -> CareAlertChoice {
        choices[kind] ?? (isLoopPhone ? .loopPhoneStandard(kind) : .followerStandard(kind))
    }

    func level(_ kind: CareAlertKind, at date: Date, calendar: Calendar = .current) -> CareAlertLevel {
        choice(kind).level(night: night.contains(date, calendar: calendar))
    }

    func receives(_ kind: CareAlertKind) -> Bool { choice(kind).receive }

    private enum CodingKeys: String, CodingKey {
        case person, night, delivery
    }

    init(person: String, night: CareAlertNight, choices: [CareAlertKind: CareAlertChoice], isLoopPhone: Bool = false) {
        self.person = person
        self.night = night
        self.choices = choices
        self.isLoopPhone = isLoopPhone
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        person = try container.decodeIfPresent(String.self, forKey: .person) ?? ""
        night = try container.decodeIfPresent(CareAlertNight.self, forKey: .night) ?? .standard
        let raw = try container.decodeIfPresent([String: AnyChoice].self, forKey: .delivery) ?? [:]
        choices = Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in
            CareAlertKind(rawValue: key).flatMap { kind in CareAlertChoice.decode(value.dictionary, kind: kind).map { (kind, $0) } }
        })
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(person, forKey: .person)
        try container.encode(night, forKey: .night)
        try container.encode(Dictionary(uniqueKeysWithValues: choices.map { ($0.key.rawValue, $0.value) }), forKey: .delivery)
    }

    /// A choice as it was written, v1 or v2.
    private struct AnyChoice: Decodable {
        var dictionary: [String: Any] = [:]

        private struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            for key in container.allKeys {
                if let bool = try? container.decode(Bool.self, forKey: key) {
                    dictionary[key.stringValue] = bool
                } else if let string = try? container.decode(String.self, forKey: key) {
                    dictionary[key.stringValue] = string
                }
            }
        }
    }
}

/// From the moment a condition holds until it has clearly passed.
struct CareAlertEpisode: Codable, Equatable, Identifiable {
    var id: String
    var kind: CareAlertKind
    var startedAt: Date
    var endedAt: Date?
    /// mg/dL when it started, and now.
    var glucose: Double?
    var latestGlucose: Double?
    var pushes: Int = 0
    var lastPushAt: Date?
    var ackAt: Date?
    var ackBy: String?
    var ackGlucose: Double?
    var quietUntil: Date?
    /// What to say besides glucose (the pump check's finding, when Loop last ran).
    var detail: String?
    /// The confirmation before a reminder or a worse push, to say who saw it and at what.
    var lastAckBy: String?
    var lastAckAt: Date?
    var lastAckGlucose: Double?

    var isOpen: Bool { endedAt == nil }
    var isAcknowledged: Bool { ackAt != nil }
}

struct CareAlertState: Codable, Equatable {
    var episodes: [CareAlertEpisode] = []

    func open(_ kind: CareAlertKind) -> CareAlertEpisode? {
        episodes.last { $0.kind == kind && $0.isOpen }
    }

    func episode(_ id: String) -> CareAlertEpisode? {
        episodes.first { $0.id == id }
    }
}

enum CareAlertEvent: Equatable {
    enum Reason: String, Equatable {
        /// The first push.
        case start
        /// Nobody has confirmed yet.
        case `repeat`
        /// The quiet after a confirmation is over and it still holds.
        case reminder
        /// Lower (or higher) than when it was confirmed.
        case worse
    }

    case fire(CareAlertEpisode, Reason)
    case acknowledged(CareAlertEpisode)
    case ended(CareAlertEpisode)
}

enum CareAlerts {
    struct Reading: Equatable {
        var date: Date
        var mgdl: Double
    }

    struct Input: Equatable {
        /// The last two hours, oldest first.
        var readings: [Reading]
        var lastLoop: Date?
        /// The pump delivery check's finding when it last raised; nil when it is clear.
        var pumpFailure: String?
        /// Whether the pump check has looked recently; without it the pump alert neither starts nor ends.
        var pumpChecked: Bool = true
    }

    /// No glucose alert starts on a reading older than this.
    static let freshReading: TimeInterval = .minutes(15)
    /// An open glucose episode without readings this long ends quietly.
    static let staleEpisode: TimeInterval = .hours(2)
    /// Ended episodes are kept this long, for LoopFollow's card and the log.
    static let keepEnded: TimeInterval = .hours(24)
    /// Loops come every five minutes, not on the minute.
    static let slack: TimeInterval = 45
    /// Over this far past the threshold before an episode ends (0.5 mmol/L).
    static let margin: Double = 9
    /// How much lower (low) or higher (high) than at the confirmation counts as worse.
    static let worseLow: Double = 9
    static let worseHigh: Double = 54

    // MARK: - Tick

    static func tick(_ state: CareAlertState, input: Input, rules: [CareAlertKind: CareAlertRule], now: Date) -> (CareAlertState, [CareAlertEvent]) {
        var state = state
        var events: [CareAlertEvent] = []
        // Urgent low first: an open urgent low keeps the low quiet.
        for kind in CareAlertKind.allCases {
            let rule = (rules[kind] ?? .standard(kind)).clamped()
            let condition = self.condition(kind, rule: rule, input: input, now: now, rules: rules)
            let suppressed = (kind == .low && state.open(.urgentLow) != nil)
                || (kind == .fallingFast && (state.open(.urgentLow) != nil || state.open(.low) != nil))

            if var episode = state.open(kind), let index = state.episodes.lastIndex(where: { $0.id == episode.id }) {
                if !rule.isOn || condition.clears {
                    episode.endedAt = now
                    if let glucose = condition.glucose { episode.latestGlucose = glucose }
                    state.episodes[index] = episode
                    events.append(.ended(episode))
                    continue
                }
                if let glucose = condition.glucose { episode.latestGlucose = glucose }
                if let detail = condition.detail { episode.detail = detail }
                if condition.holds, !suppressed {
                    if episode.isAcknowledged {
                        if isWorse(episode, kind: kind, glucose: condition.glucose) {
                            clearAcknowledgement(&episode)
                            push(&episode, now: now)
                            events.append(.fire(episode, .worse))
                        } else if let quietUntil = episode.quietUntil, now >= quietUntil.addingTimeInterval(-slack) {
                            clearAcknowledgement(&episode)
                            push(&episode, now: now)
                            events.append(.fire(episode, .reminder))
                        }
                    } else if rule.repeat > 0, let last = episode.lastPushAt, now.timeIntervalSince(last) >= TimeInterval(rule.repeat * 60) - slack {
                        push(&episode, now: now)
                        events.append(.fire(episode, .repeat))
                    }
                }
                state.episodes[index] = episode
            } else if rule.isOn, condition.holds {
                var episode = CareAlertEpisode(
                    id: "\(kind.rawValue)-\(Int(now.timeIntervalSince1970))",
                    kind: kind,
                    startedAt: now,
                    glucose: condition.glucose,
                    latestGlucose: condition.glucose,
                    detail: condition.detail
                )
                if suppressed {
                    // The urgent low has said it; repeats count from now.
                    episode.lastPushAt = now
                    if let urgent = state.open(.urgentLow), urgent.isAcknowledged {
                        episode.ackAt = urgent.ackAt
                        episode.ackBy = urgent.ackBy
                        episode.ackGlucose = condition.glucose
                        episode.quietUntil = now.addingTimeInterval(TimeInterval(rule.quiet * 60))
                    }
                    state.episodes.append(episode)
                } else {
                    push(&episode, now: now)
                    state.episodes.append(episode)
                    events.append(.fire(episode, .start))
                }
            }
        }
        state.episodes.removeAll { episode in
            guard let ended = episode.endedAt else { return false }
            return now.timeIntervalSince(ended) > keepEnded
        }
        return (state, events)
    }

    /// Someone tapped the notification and came into the app. An urgent low confirms the low with it.
    static func acknowledge(_ state: CareAlertState, id: String, by person: String, glucose: Double?, rules: [CareAlertKind: CareAlertRule], now: Date) -> (CareAlertState, [CareAlertEvent]) {
        var state = state
        guard let index = state.episodes.firstIndex(where: { $0.id == id && $0.isOpen }) else { return (state, []) }
        var events: [CareAlertEvent] = []
        func confirm(_ index: Int) {
            var episode = state.episodes[index]
            guard !episode.isAcknowledged else { return }
            let rule = (rules[episode.kind] ?? .standard(episode.kind)).clamped()
            episode.ackAt = now
            episode.ackBy = person
            episode.ackGlucose = glucose ?? episode.latestGlucose
            episode.quietUntil = now.addingTimeInterval(TimeInterval(rule.quiet * 60))
            state.episodes[index] = episode
            events.append(.acknowledged(episode))
        }
        confirm(index)
        if state.episodes[index].kind == .urgentLow, let low = state.episodes.lastIndex(where: { $0.kind == .low && $0.isOpen }) {
            confirm(low)
        }
        return (state, events)
    }

    // MARK: - Conditions

    struct Condition: Equatable {
        /// Push now (start, repeat, reminder).
        var holds: Bool
        /// It has passed: the episode ends.
        var clears: Bool
        var glucose: Double?
        var detail: String?
    }

    /// mg/dL a minute from the reading about `minutes` before the newest to the newest; nil without one.
    static func fall(_ readings: [Reading], over minutes: Double) -> Double? {
        guard let last = readings.last else { return nil }
        let target = minutes * 60
        guard let before = readings.last(where: { abs(last.date.timeIntervalSince($0.date) - target) <= 90 }) else { return nil }
        return (last.mgdl - before.mgdl) / (last.date.timeIntervalSince(before.date) / 60)
    }

    static func condition(_ kind: CareAlertKind, rule: CareAlertRule, input: Input, now: Date, rules: [CareAlertKind: CareAlertRule] = [:]) -> Condition {
        switch kind {
        case .fallingFast:
            guard let latest = input.readings.last else {
                return Condition(holds: false, clears: false)
            }
            if now.timeIntervalSince(latest.date) > staleEpisode {
                return Condition(holds: false, clears: true, glucose: nil)
            }
            let rate = rule.rate ?? 3
            guard let perMinute = fall(input.readings, over: 15) else {
                return Condition(holds: false, clears: false, glucose: latest.mgdl)
            }
            let step = fall(input.readings, over: 5).map { $0 * 5 } ?? 0
            let fresh = now.timeIntervalSince(latest.date) <= freshReading
            let lowLimit = (rules[.low] ?? .standard(.low)).clamped().threshold
            let holds = fresh && perMinute <= -rate && step <= -2.5 * rate && latest.mgdl >= lowLimit && latest.mgdl < rule.threshold
            return Condition(holds: holds, clears: perMinute > -rate / 2, glucose: latest.mgdl, detail: String(format: "%.1f", perMinute))

        case .urgentLow, .low, .high:
            guard let latest = input.readings.last else {
                return Condition(holds: false, clears: false)
            }
            if now.timeIntervalSince(latest.date) > staleEpisode {
                return Condition(holds: false, clears: true, glucose: nil)
            }
            let fresh = now.timeIntervalSince(latest.date) <= freshReading
            let below = kind != .high
            let passesThreshold: (Double) -> Bool = below ? { $0 < rule.threshold } : { $0 > rule.threshold }
            let clears = below ? latest.mgdl >= rule.threshold + margin : latest.mgdl < rule.threshold - margin
            var holds = fresh && passesThreshold(latest.mgdl)
            if holds, rule.delay > 0 {
                let since = latest.date.addingTimeInterval(-TimeInterval(rule.delay * 60))
                let window = input.readings.filter { $0.date >= since.addingTimeInterval(-slack) }
                // The window must be covered: a reading at its start, and none of them on the other side.
                let covered = window.first.map { $0.date <= since.addingTimeInterval(5 * 60 + slack) } ?? false
                holds = covered && window.allSatisfy { passesThreshold($0.mgdl) }
            }
            return Condition(holds: holds, clears: clears, glucose: latest.mgdl)

        case .notLooping:
            let limit = TimeInterval(rule.delay * 60)
            guard let lastLoop = input.lastLoop else {
                return Condition(holds: false, clears: false)
            }
            let late = now.timeIntervalSince(lastLoop) >= limit - slack
            return Condition(holds: late, clears: !late, glucose: input.readings.last?.mgdl, detail: ISO8601DateFormatter().string(from: lastLoop))

        case .pumpFailure:
            guard input.pumpChecked else {
                return Condition(holds: false, clears: false)
            }
            return Condition(holds: input.pumpFailure != nil, clears: input.pumpFailure == nil, glucose: input.readings.last?.mgdl, detail: input.pumpFailure)
        }
    }

    private static func isWorse(_ episode: CareAlertEpisode, kind: CareAlertKind, glucose: Double?) -> Bool {
        guard let glucose, let then = episode.ackGlucose else { return false }
        switch kind {
        case .urgentLow, .low: return glucose <= then - worseLow
        case .high: return glucose >= then + worseHigh
        case .fallingFast, .notLooping, .pumpFailure: return false
        }
    }

    private static func push(_ episode: inout CareAlertEpisode, now: Date) {
        episode.pushes += 1
        episode.lastPushAt = now
    }

    private static func clearAcknowledgement(_ episode: inout CareAlertEpisode) {
        episode.lastAckBy = episode.ackBy
        episode.lastAckAt = episode.ackAt
        episode.lastAckGlucose = episode.ackGlucose
        episode.ackAt = nil
        episode.ackBy = nil
        episode.ackGlucose = nil
        episode.quietUntil = nil
    }
}
