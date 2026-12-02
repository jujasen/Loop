//
//  CareAlertText.swift
//  Loop
//
//  What the alerts say, on this phone and in LoopFollow (Loop writes LoopFollow's push text too).
//

import Foundation
import HealthKit
import LoopKit

enum CareAlertText {
    static func name(_ kind: CareAlertKind) -> String {
        switch kind {
        case .urgentLow: return String(localized: "Critically Low", comment: "Care alert kind")
        case .low: return String(localized: "Low", comment: "Care alert kind")
        case .fallingFast: return String(localized: "Falling Fast", comment: "Care alert kind")
        case .high: return String(localized: "High", comment: "Care alert kind")
        case .notLooping: return String(localized: "Loop Not Running", comment: "Care alert kind")
        case .pumpFailure: return String(localized: "Pump May Not Be Delivering", comment: "Care alert kind")
        }
    }

    static func explanation(_ kind: CareAlertKind) -> String {
        switch kind {
        case .urgentLow: return String(localized: "Glucose under the limit. Always on; can be quiet for 15 minutes at most.", comment: "Care alert kind explanation")
        case .low: return String(localized: "Glucose under the limit. Quiet while an urgent low is open.", comment: "Care alert kind explanation")
        case .fallingFast: return String(localized: "Glucose falling at least this fast over the last 15 minutes, like Dexcom's fall rate alert. Quiet while a low is open, and once per fall unless you choose a repeat.", comment: "Care alert kind explanation")
        case .high: return String(localized: "Glucose over the limit for the whole time chosen.", comment: "Care alert kind explanation")
        case .notLooping: return String(localized: "Loop has not completed a loop for the time chosen. Checked when a reading comes in.", comment: "Care alert kind explanation")
        case .pumpFailure: return String(localized: "Glucose keeps rising although insulin should have lowered it.", comment: "Care alert kind explanation")
        }
    }

    static func level(_ level: CareAlertLevel) -> String {
        switch level {
        case .critical: return String(localized: "Critical", comment: "Care alert level: critical alert through silent mode")
        case .sound: return String(localized: "Sound", comment: "Care alert level: notification with the melody")
        case .silent: return String(localized: "Silent", comment: "Care alert level: notification without sound")
        case .off: return String(localized: "Off", comment: "Care alert level: nothing on this phone")
        }
    }

    static func levelDescription(_ level: CareAlertLevel) -> String {
        switch level {
        case .critical: return String(localized: "A notification with the melody that gets through silent mode and Focus, like Dexcom's. Needs Apple to have approved critical alerts for the app.", comment: "Care alert level description: critical")
        case .sound: return String(localized: "A notification with the melody. Quiet when the phone is on silent.", comment: "Care alert level description: sound")
        case .silent: return String(localized: "A notification without sound.", comment: "Care alert level description: silent")
        case .off: return String(localized: "No notification on this phone.", comment: "Care alert level description: off")
        }
    }

    /// "Alarm day and night", "Sound by day, silent at night", "Off on this phone".
    static func choiceSummary(_ choice: CareAlertChoice) -> String {
        if choice.day == .off && choice.night == .off {
            return String(localized: "Off on this phone", comment: "Care alert summary: this phone gets nothing")
        }
        if choice.day == choice.night {
            return String(format: String(localized: "%@ day and night", comment: "Care alert summary: the same level day and night (1: level)"), level(choice.day))
        }
        return String(format: String(localized: "%1$@ by day, %2$@ at night", comment: "Care alert summary: level by day and at night (1: level by day)(2: level at night)"),
                      level(choice.day), level(choice.night).localizedLowercase)
    }

    /// Falling fast, in the unit shown: "2 mg/dL/min" or "0.11 mmol/L/min".
    static func rate(_ mgdlPerMinute: Double, unit: HKUnit) -> String {
        if unit == .millimolesPerLiter {
            return String(format: "%.2f", mgdlPerMinute / 18.0182).replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".") + " mmol/L/min"
        }
        let whole = mgdlPerMinute.rounded() == mgdlPerMinute
        return (whole ? "\(Int(mgdlPerMinute))" : String(format: "%.1f", mgdlPerMinute).replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")) + " mg/dL/min"
    }

    // MARK: - Glucose

    static func glucose(_ mgdl: Double?, unit: HKUnit) -> String {
        guard let mgdl else { return "–" }
        let formatter = QuantityFormatter(for: unit)
        return formatter.string(from: HKQuantity(unit: .milligramsPerDeciliter, doubleValue: mgdl), includeUnit: false) ?? "\(Int(mgdl.rounded()))"
    }

    /// The direction over the last ten minutes.
    static func arrow(_ readings: [CareAlerts.Reading]) -> String {
        guard let last = readings.last,
              let before = readings.last(where: { last.date.timeIntervalSince($0.date) >= 8 * 60 && last.date.timeIntervalSince($0.date) <= 16 * 60 })
        else { return "" }
        let perFive = (last.mgdl - before.mgdl) / (last.date.timeIntervalSince(before.date) / 300)
        switch perFive {
        case 9...: return " ↑"
        case 4.5..<9: return " ↗"
        case ...(-9): return " ↓"
        case (-9)...(-4.5): return " ↘"
        default: return " →"
        }
    }

    static func clock(_ date: Date) -> String {
        DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
    }

    // MARK: - Notifications

    static func title(_ episode: CareAlertEpisode, reason: CareAlertEvent.Reason, unit: HKUnit, arrow: String) -> String {
        let value = glucose(episode.latestGlucose, unit: unit) + arrow
        switch (episode.kind, reason) {
        case (.urgentLow, .worse), (.low, .worse):
            return String(format: String(localized: "Lower: %@", comment: "Care alert title: lower than when it was confirmed (1: glucose)"), value)
        case (.high, .worse):
            return String(format: String(localized: "Higher: %@", comment: "Care alert title: higher than when it was confirmed (1: glucose)"), value)
        case (.urgentLow, _):
            return String(format: String(localized: "Critically Low: %@", comment: "Care alert title (1: glucose)"), value)
        case (.low, .reminder):
            return String(format: String(localized: "Still Low: %@", comment: "Care alert title after the quiet time (1: glucose)"), value)
        case (.low, _):
            return String(format: String(localized: "Low: %@", comment: "Care alert title (1: glucose)"), value)
        case (.high, .reminder):
            return String(format: String(localized: "Still High: %@", comment: "Care alert title after the quiet time (1: glucose)"), value)
        case (.high, _):
            return String(format: String(localized: "High: %@", comment: "Care alert title (1: glucose)"), value)
        case (.fallingFast, _):
            return String(format: String(localized: "Falling Fast: %@", comment: "Care alert title (1: glucose)"), value)
        case (.notLooping, _):
            return String(format: String(localized: "Loop Has Not Run for %d min", comment: "Care alert title (1: minutes)"), minutesSinceLastLoop(episode) ?? 0)
        case (.pumpFailure, _):
            return PumpDeliveryText.title
        }
    }

    static func body(_ episode: CareAlertEpisode, reason: CareAlertEvent.Reason, rule: CareAlertRule, unit: HKUnit) -> String {
        let limit = glucose(rule.threshold, unit: unit)
        var text: String
        switch episode.kind {
        case .urgentLow:
            text = String(format: String(localized: "Under %@. Give fast carbs now.", comment: "Care alert body (1: limit)"), limit)
        case .low:
            text = String(format: String(localized: "Under %@.", comment: "Care alert body (1: limit)"), limit)
        case .high:
            text = rule.delay > 0
                ? String(format: String(localized: "Over %1$@ for %2$d min.", comment: "Care alert body (1: limit)(2: minutes)"), limit, rule.delay)
                : String(format: String(localized: "Over %@.", comment: "Care alert body (1: limit)"), limit)
        case .fallingFast:
            let perMinute = episode.detail.flatMap(Double.init) ?? -(rule.rate ?? 3)
            text = String(format: String(localized: "Down %@ in 15 min.", comment: "Care alert body: falling fast (1: glucose fallen in 15 minutes)"), glucose(abs(perMinute) * 15, unit: unit))
        case .notLooping:
            let last = lastLoop(episode).map(clock) ?? "–"
            text = String(format: String(localized: "Last loop %@. Check the pod and the phone.", comment: "Care alert body (1: time of the last loop)"), last)
        case .pumpFailure:
            text = episode.detail ?? PumpDeliveryText.advice
        }
        if reason == .repeat {
            text += " " + String(localized: "Nobody has confirmed yet.", comment: "Care alert body: a repeat")
        }
        if reason == .worse || reason == .reminder, let by = episode.lastAckBy, let at = episode.lastAckAt {
            if episode.kind.usesGlucose, let then = episode.lastAckGlucose {
                text += " " + String(format: String(localized: "%1$@ confirmed at %2$@ (%3$@).", comment: "Care alert body: who confirmed before a reminder or worse push (1: who)(2: time)(3: glucose then)"), by, clock(at), glucose(then, unit: unit))
            } else {
                text += " " + String(format: String(localized: "%1$@ confirmed at %2$@.", comment: "Care alert body: who confirmed before a reminder (1: who)(2: time)"), by, clock(at))
            }
        }
        return text + " " + String(localized: "Tap to confirm.", comment: "Care alert body: how to confirm")
    }

    static func acknowledgedTitle(_ episode: CareAlertEpisode) -> String {
        String(format: String(localized: "✓ %@ Has Seen It", comment: "Care alert: someone confirmed (1: who)"), episode.ackBy ?? "?")
    }

    static func acknowledgedBody(_ episode: CareAlertEpisode, unit: HKUnit) -> String {
        let what = episode.kind.usesGlucose ? name(episode.kind) + " " + glucose(episode.latestGlucose, unit: unit) : name(episode.kind)
        return String(format: String(localized: "%1$@, confirmed %2$@.", comment: "Care alert: what was confirmed and when (1: kind and glucose)(2: time)"), what, episode.ackAt.map(clock) ?? "")
    }

    /// "✓ Confirmed: Low 3.6"
    static func confirmedHereTitle(_ episode: CareAlertEpisode, unit: HKUnit) -> String {
        let what = episode.kind.usesGlucose ? name(episode.kind) + " " + glucose(episode.latestGlucose, unit: unit) : name(episode.kind)
        return String(format: String(localized: "✓ Confirmed: %@", comment: "Care alert: confirmed on this phone (1: kind and glucose)"), what)
    }

    /// "You confirmed at 10:16. Julia has been told. Quiet until 10:31."
    static func confirmedHereBody(_ episode: CareAlertEpisode, notified: [String]) -> String {
        var parts = [String(format: String(localized: "You confirmed at %@.", comment: "Care alert: when it was confirmed on this phone (1: time)"), episode.ackAt.map(clock) ?? "")]
        if !notified.isEmpty {
            parts.append(String(format: String(localized: "%@ has been told.", comment: "Care alert: who was told about the confirmation (1: names)"), ListFormatter.localizedString(byJoining: notified)))
        }
        if let quiet = episode.quietUntil {
            parts.append(String(format: String(localized: "Quiet until %@ unless it gets worse.", comment: "Care alert: quiet after the confirmation (1: time)"), clock(quiet)))
        }
        return parts.joined(separator: " ")
    }

    static func endedTitle(_ episode: CareAlertEpisode) -> String {
        String(format: String(localized: "Over: %@", comment: "Care alert: the condition passed (1: kind)"), name(episode.kind))
    }

    static func endedBody(_ episode: CareAlertEpisode, unit: HKUnit) -> String {
        if episode.kind.usesGlucose, let latest = episode.latestGlucose {
            return String(format: String(localized: "Now %@. Nobody confirmed it.", comment: "Care alert ended without a confirmation (1: glucose)"), glucose(latest, unit: unit))
        }
        return String(localized: "Nobody confirmed it.", comment: "Care alert ended without a confirmation")
    }

    // MARK: - Helpers

    static func lastLoop(_ episode: CareAlertEpisode) -> Date? {
        episode.detail.flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    static func minutesSinceLastLoop(_ episode: CareAlertEpisode, now: Date = Date()) -> Int? {
        lastLoop(episode).map { Int(now.timeIntervalSince($0) / 60) }
    }
}
