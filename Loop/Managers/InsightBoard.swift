//
//  InsightBoard.swift
//  Loop and LoopFollow (the same file in both)
//
//  The insight as it is shown, worked out by Loop and shared through Nightscout, so the two apps
//  show the same thing (Julia, 3 December 2026: "ai innsikten skal være identisk på loop og loop
//  follow, med mulighet for handling på begge appene"). Loop fills in the words; the screen only
//  lays them out.
//
//  Five parts: now (why glucose is where it is and where it is heading), every setting checked
//  against the last weeks, whether Loop's forecast has missed day by day (when the same settings
//  suddenly stop working), the day's meals, and changes that can be turned on from either app.
//

import Foundation

struct InsightBoard: Codable, Equatable {
    static let currentVersion = 1

    var version = Self.currentVersion
    var computedAt: Date
    var now: Now?
    var settings: [Check]
    var days: Days?
    var meals: [MealDay]
    /// Loop keeps one set for kindergarten days and one for home days: rows say which set.
    var splitByDayKind: Bool
    /// Both sets side by side, next to what is suggested for each (since 4 December 2026).
    var sets: SetTable?

    enum Tone: String, Codable {
        case good
        case watch
        case bad
        /// Falls more than Loop expects: towards low.
        case low
        case neutral
    }

    struct Point: Codable, Equatable {
        /// Minutes from now: negative in the past, positive in the forecast.
        var minutes: Int
        var mmol: Double
    }

    // MARK: Now

    struct Now: Codable, Equatable {
        var date: Date
        var mmol: Double
        var change15: Double?
        /// "Rising, but on its way down".
        var headline: String
        var tone: Tone
        /// Readings over the last three hours, oldest first.
        var past: [Point]
        /// Loop's forecast for the next three hours.
        var forecast: [Point]
        /// Where the times most like now were two hours later.
        var similar: Band?
        /// Meals and doses on the graph, in minutes from now.
        var markers: [Marker]
        /// "9.9 → Loop expects 5.8 · similar mornings ended 7–10". Older boards only; since
        /// 4 December 2026 `outlook` and `explanation` say it in plain words.
        var expectation: String
        /// "In 2 hours: about 7.4", the one number to go by.
        var outlook: String?
        /// Whole sentences behind the outlook: what Loop expects, how it usually misses here,
        /// where the times most like now ended.
        var explanation: [String]?
        /// What drives it now: the food, the insulin, how Loop has missed at this time of day.
        var drivers: [Driver]
        /// Insulin on board against what the carbs on board need.
        var balance: Balance?
        /// What to do, in one line.
        var action: String
        var actionTone: Tone
    }

    struct Band: Codable, Equatable {
        var minutes: Int
        var low: Double
        var high: Double
        var median: Double
        var count: Int
    }

    struct Marker: Codable, Equatable {
        enum Kind: String, Codable {
            case carbs
            case bolus
        }

        var kind: Kind
        var minutes: Int
        var label: String
    }

    struct Driver: Codable, Equatable, Identifiable {
        var id: String { symbol + text }
        /// An emoji or an SF Symbol name (`symbolIsSystem`).
        var symbol: String
        var symbolIsSystem: Bool
        var text: String
        var tone: Tone
    }

    /// Units on both sides: what is on board, against what the carbs still need.
    struct Balance: Codable, Equatable {
        var insulinUnits: Double
        var carbsNeedUnits: Double
        /// A whole sentence: "There is 0.4 U more insulin working than the food left needs. It
        /// takes him about 2 lower."
        var text: String
        var tone: Tone
    }

    // MARK: Settings

    struct Check: Codable, Equatable, Identifiable {
        enum Status: String, Codable {
            case fits
            case tooWeak
            case tooStrong
            /// The same setting gives both highs and lows.
            case varies
            /// Changed too recently to judge.
            case new
            case tip
            case off
            case unknown
        }

        var id: String
        /// "ISF 21–06", "Carb ratio lunch", "High watch".
        var title: String
        /// "14", "22 g/U", "6.0–6.4".
        var value: String
        /// "🏫" or "🏠" for a set, nil when it is the same for every day.
        var set: String?
        var status: Status
        var statusText: String
        /// One short line with the evidence.
        var detail: String?
        /// A value per day over the last two weeks, for a small strip; nil where nothing was seen.
        var evidence: [Double?]?
        var change: Change?
    }

    /// A change either app can turn on. LoopFollow sends `id` back with «Insight Feedback»
    /// (action `activate` or `undo`), and Loop carries it out.
    struct Change: Codable, Equatable, Identifiable {
        enum State: String, Codable {
            case open
            /// The setting has the proposed value.
            case done
            /// The setting has been changed to something else since.
            case changed
        }

        var id: String
        /// "14 → 11".
        var label: String
        /// "Insulin works about half as much as Loop expects in the evening."
        var reason: String
        var state: State
        var activatedAt: Date?
        var canUndo: Bool
    }

    // MARK: Days

    struct Days: Codable, Equatable {
        /// Midnight of each day, oldest first.
        var dates: [Date]
        var rows: [Row]
        var markers: [DayMarker]
        /// "Daytime hit from 28 Nov after the new carb ratio. The evening missed again yesterday."
        var headline: String
    }

    struct Row: Codable, Equatable, Identifiable {
        var id: String
        var title: String
        var cells: [Cell]
    }

    struct Cell: Codable, Equatable {
        /// What happened against what Loop forecast an hour before, in mmol/L; nil without data.
        var miss: Double?
        /// Time in range that part of the day, for the row of the whole day.
        var percent: Int?
        var tone: Tone
    }

    struct DayMarker: Codable, Equatable {
        var day: Int
        /// "⚙" for a setting, "◉" for a pod.
        var symbol: String
        var text: String
    }

    // MARK: The two sets

    /// The settings of both sets, stretch by stretch, with what is suggested for each.
    struct SetTable: Codable, Equatable {
        /// "🏫" or "🏠": the set for today, chosen first.
        var today: String?
        var rows: [SetRow]
    }

    struct SetRow: Codable, Equatable, Identifiable {
        var id: String { setting + hours }
        /// "Carb ratio".
        var setting: String
        /// "g/U".
        var unit: String
        /// "06–11".
        var hours: String
        /// From 17:00 to 06:00, the same in both sets.
        var shared: Bool
        var kindergarten: String
        var home: String
        /// "18", what a suggestion on the board would make it.
        var kindergartenProposed: String?
        var homeProposed: String?
    }

    // MARK: Meals

    struct MealDay: Codable, Equatable, Identifiable {
        var id: String { title }
        /// "Today", "Yesterday".
        var title: String
        var meals: [Meal]
        /// Shown folded.
        var folded: Bool
    }

    struct Meal: Codable, Equatable, Identifiable {
        enum Outcome: String, Codable {
            case ongoing
            case hit
            case tooLittle
            case tooMuch
            case both
        }

        var id: String { "\(date.timeIntervalSince1970)" }
        var date: Date
        /// "🥪 Skive ×3".
        var name: String
        /// "16 g · 0.8 U · 20 g/U".
        var amounts: String
        /// "Started 8.2, highest 9.9, ended 7.1".
        var course: String
        var outcome: Outcome
        var outcomeText: String
        var why: String?
        /// Glucose every 15 minutes from the meal to the next, for a small line.
        var curve: [Double]
    }
}

extension InsightBoard {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// All changes on the board, by id.
    var changes: [Change] {
        settings.compactMap(\.change)
    }

    /// The same board with one change's state replaced, for what an app has just sent.
    func replacing(_ change: Change) -> InsightBoard {
        var board = self
        board.settings = settings.map { check in
            guard check.change?.id == change.id else { return check }
            var check = check
            check.change = change
            return check
        }
        return board
    }
}
