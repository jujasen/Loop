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
//  minutes 0.3 a day.
//

import Foundation
import LoopKit

enum CareAlertKind: String, Codable, CaseIterable, Identifiable {
    case urgentLow
    case low
    case high
    case notLooping
    case pumpFailure

    var id: String { rawValue }

    var usesGlucose: Bool { self == .urgentLow || self == .low || self == .high }
    var hasThreshold: Bool { usesGlucose }
    var hasDelay: Bool { self == .low || self == .high || self == .notLooping }
}

/// One rule per kind, the same for everyone. Glucose in mg/dL, times in minutes.
struct CareAlertRule: Codable, Equatable {
    var kind: CareAlertKind
    var isOn: Bool
    var threshold: Double
    /// How long the condition must hold first (low and high: every reading in that time).
    var delay: Int
    /// Minutes between pushes while nobody has confirmed; 0 = once.
    var `repeat`: Int
    /// Minutes of quiet after someone confirmed.
    var quiet: Int

    static func standard(_ kind: CareAlertKind) -> CareAlertRule {
        switch kind {
        case .urgentLow: return CareAlertRule(kind: kind, isOn: true, threshold: 54, delay: 0, repeat: 5, quiet: 15)
        case .low: return CareAlertRule(kind: kind, isOn: true, threshold: 70, delay: 0, repeat: 15, quiet: 30)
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
        rule.repeat = self.repeat <= 0 ? 0 : clamp(self.repeat, 5, 120)
        rule.quiet = clamp(quiet, 5, 240)
        return rule
    }
}

enum CareAlertSound: String, Codable, CaseIterable, Identifiable {
    /// A sound day and night.
    case always
    /// A sound outside the night; silent at night.
    case day
    /// Never a sound.
    case never

    var id: String { rawValue }
}

struct CareAlertChoice: Codable, Equatable {
    var receive: Bool
    var sound: CareAlertSound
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

/// What one phone wants: which kinds, and when with a sound.
struct CareAlertDelivery: Codable, Equatable {
    var person: String
    var night: CareAlertNight
    var choices: [CareAlertKind: CareAlertChoice]

    /// This phone is by the child: a sound by day, silent at night, when a parent's LoopFollow wakes someone.
    static var loopPhoneStandard: CareAlertDelivery {
        CareAlertDelivery(
            person: String(localized: "Loop Phone", comment: "Care alerts: default name of the phone running Loop, shown as who confirmed"),
            night: .standard,
            choices: Dictionary(uniqueKeysWithValues: CareAlertKind.allCases.map { ($0, CareAlertChoice(receive: true, sound: .day)) })
        )
    }

    func choice(_ kind: CareAlertKind) -> CareAlertChoice {
        choices[kind] ?? CareAlertChoice(receive: true, sound: .always)
    }

    func makesSound(_ kind: CareAlertKind, at date: Date, calendar: Calendar = .current) -> Bool {
        switch choice(kind).sound {
        case .always: return true
        case .never: return false
        case .day: return !night.contains(date, calendar: calendar)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case person, night, delivery
    }

    init(person: String, night: CareAlertNight, choices: [CareAlertKind: CareAlertChoice]) {
        self.person = person
        self.night = night
        self.choices = choices
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        person = try container.decodeIfPresent(String.self, forKey: .person) ?? ""
        night = try container.decodeIfPresent(CareAlertNight.self, forKey: .night) ?? .standard
        let raw = try container.decodeIfPresent([String: CareAlertChoice].self, forKey: .delivery) ?? [:]
        choices = Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in CareAlertKind(rawValue: key).map { ($0, value) } })
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(person, forKey: .person)
        try container.encode(night, forKey: .night)
        try container.encode(Dictionary(uniqueKeysWithValues: choices.map { ($0.key.rawValue, $0.value) }), forKey: .delivery)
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
            let condition = self.condition(kind, rule: rule, input: input, now: now)
            let suppressed = kind == .low && state.open(.urgentLow) != nil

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

    static func condition(_ kind: CareAlertKind, rule: CareAlertRule, input: Input, now: Date) -> Condition {
        switch kind {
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
        case .notLooping, .pumpFailure: return false
        }
    }

    private static func push(_ episode: inout CareAlertEpisode, now: Date) {
        episode.pushes += 1
        episode.lastPushAt = now
    }

    private static func clearAcknowledgement(_ episode: inout CareAlertEpisode) {
        episode.ackAt = nil
        episode.ackBy = nil
        episode.ackGlucose = nil
        episode.quietUntil = nil
    }
}
