//
//  InsulinNeed.swift
//  Loop and LoopFollow (the same file in both apps)
//
//  Insulin needs in percent, set fast from either phone (Julia, 28 December 2026: "jeg må kunne
//  kjapt gå inn og sette insulinbehovet til høyere % eller lavere og det må gjelde for all
//  insulin loop beregner. må kunne sette enten tidsintervall eller på til jeg skrur av").
//
//  In Loop it runs as an ordinary override: basal is multiplied by the percent, insulin
//  sensitivity and carb ratio are divided by it, so every dose Loop works out follows.
//  What may be asked for and how it is said is here; each app does its own part of the rest.
//

import Foundation

enum InsulinNeed {
    static let name = "Insulinbehov"
    /// First in the override's name in Loop and Nightscout, and how it is recognized.
    static let symbol = "🎚️"

    /// What Loop's own override screen allows.
    static let range = 10 ... 200
    static let step = 5
    static let picks = [70, 80, 90, 110, 120, 130, 140, 150]
    static let hourPicks = [1, 2, 3, 4, 6, 8]
    /// From here a change is large enough to be told so.
    static let muchLess = 60
    static let muchMore = 150
    /// The longest period, and the longest ahead one may start: the same as for a remote override.
    static let longest: TimeInterval = 24 * 60 * 60
    static let shortest: TimeInterval = 5 * 60

    struct Request: Equatable {
        /// 100 is the usual; 130 gives 30 % more insulin.
        var percent: Int
        /// Nil for now.
        var start: Date?
        /// Nil for until someone turns it off.
        var end: Date?
    }

    /// The override that runs or waits to start, whoever turned it on.
    struct Current: Equatable {
        var percent: Int
        /// "Insulinbehov", or the name of another override that changes insulin needs.
        var title: String
        var start: Date
        /// Nil until someone turns it off.
        var end: Date?

        var isInsulinNeed: Bool { title == InsulinNeed.name }

        func isActive(at now: Date = Date()) -> Bool {
            start <= now && !isOver(at: now)
        }

        func isOver(at now: Date = Date()) -> Bool {
            end.map { $0 <= now } ?? false
        }

        /// "til kl. 15:00", "til du skrur det av", "fra kl. 14:00 til kl. 16:00".
        func when(now: Date = Date(), calendar: Calendar = .current) -> String {
            let until = end.map { "til \(InsulinNeed.clock($0, now: now, calendar: calendar))" } ?? "til du skrur det av"
            guard start > now else { return until }
            return "fra \(InsulinNeed.clock(start, now: now, calendar: calendar)) \(until)"
        }
    }

    enum Problem: LocalizedError, Equatable {
        case percentOutOfRange
        case usual
        case tooShort
        case tooLong
        case tooFarAhead

        var errorDescription: String? {
            switch self {
            case .percentOutOfRange:
                return "Insulinbehovet må være mellom \(InsulinNeed.range.lowerBound) og \(InsulinNeed.range.upperBound) %."
            case .usual:
                return "100 % er vanlig insulin. Skru av i stedet."
            case .tooShort:
                return "Tidsrommet er over, eller kortere enn 5 minutter."
            case .tooLong:
                return "Tidsrommet kan ikke være lengre enn 24 timer. Velg «Til jeg skrur av» i stedet."
            case .tooFarAhead:
                return "Det kan starte høyst 24 timer fram i tid."
            }
        }
    }

    /// The request with its start filled in, or why it can't be done.
    static func checked(_ request: Request, now: Date = Date()) throws -> (percent: Int, start: Date, end: Date?) {
        guard range.contains(request.percent) else { throw Problem.percentOutOfRange }
        guard request.percent != 100 else { throw Problem.usual }
        // A start that has passed, as in a command that took a while, is now.
        let start = max(request.start ?? now, now)
        guard start.timeIntervalSince(now) <= longest else { throw Problem.tooFarAhead }
        if let end = request.end {
            let length = end.timeIntervalSince(start)
            guard length >= shortest else { throw Problem.tooShort }
            // A minute to spare: the end was worked out a moment before.
            guard length <= longest + 60 else { throw Problem.tooLong }
        }
        return (request.percent, start, request.end)
    }

    // MARK: Words

    static func text(_ percent: Int) -> String {
        "\(percent) %"
    }

    /// The override's name in Loop, Nightscout and LoopFollow: "Insulinbehov 130 %".
    static func overrideName(_ percent: Int) -> String {
        "\(name) \(text(percent))"
    }

    /// Whether an override name, with or without the symbol, is one of these.
    static func isOverrideName(_ text: String) -> Bool {
        text.contains(name + " ")
    }

    /// "30 % mer insulin enn vanlig".
    static func effect(_ percent: Int) -> String {
        if percent == 100 { return "vanlig insulin" }
        return percent > 100 ? "\(percent - 100) % mer insulin enn vanlig" : "\(100 - percent) % mindre insulin enn vanlig"
    }

    /// "Der Loop ellers ville gitt 1 E, gir den 1,3 E."
    static func example(_ percent: Int) -> String {
        let units = (Double(percent) / 100).formatted(.number.precision(.fractionLength(0 ... 2)).locale(Locale(identifier: "nb_NO")))
        return "Der Loop ellers ville gitt 1 E, gir den \(units) E."
    }

    /// "kl. 15:00", and "kl. 02:00 i morgen" when it is another day.
    static func clock(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let time = String(format: "kl. %02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return time
        case 1: return time + " i morgen"
        case -1: return time + " i går"
        default: return time + " " + date.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "nb_NO")))
        }
    }

    /// The first time the clock shows the hour and minute of `time`, from `earliest` on.
    static func next(_ time: Date, from earliest: Date, calendar: Calendar = .current) -> Date {
        let wanted = calendar.dateComponents([.hour, .minute], from: time)
        let minute = calendar.dateInterval(of: .minute, for: earliest)?.start ?? earliest
        if calendar.dateComponents([.hour, .minute], from: minute) == wanted { return minute }
        return calendar.nextDate(after: minute, matching: wanted, matchingPolicy: .nextTime) ?? earliest
    }
}
