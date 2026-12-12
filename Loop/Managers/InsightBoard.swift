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
    /// Every setting, the high watch and the last weeks in plain text, for the AI chat in either
    /// app, so both talk from the same picture (since 6 December 2026).
    var context: String?
    /// The AI's one assessment: what the screen, the suggestions and the high watch all go by
    /// (Julia, 6 December 2026: "Det må være EN kontekst og EN sannhet").
    var ai: AIAssessment?
    /// The high watch's main settings, so either app can show and change them.
    var highWatch: HighWatch?
    /// Time in range for each of the last 14 days, oldest first; nil without readings.
    var dayRange: [Int?]?
    /// The range it is counted in, as set in Loop (mmol/L); nil on older boards, which counted 3.9–10.
    var rangeLow: Double?
    var rangeHigh: Double?
    /// When Loop started asking the AI for a new assessment, while it waits for the answer, so
    /// both apps can say a new one is on its way (Julia, 7 December 2026: "Må stå i øverste
    /// seksjon når siste oppdatering var og om en ny holder på å bli hentet").
    var assessingSince: Date?
    /// The settings gone through once a day, the way a doctor would: patterns over days and
    /// nights, each with the picture behind it (Julia, 9 December 2026: "mer som en person/lege
    /// som ser og kjenner igjen mønstre … visuelt fremfor tekst").
    var review: Review?
    /// When Loop started on a new review, while it waits for the answer.
    var reviewingSince: Date?
    /// How the latest try at a review stands when there is more to say than the review itself:
    /// under way, failed, or refused because the day's reviews are used up. So neither app waits
    /// for an answer that is not coming (Julia, 10 December 2026: "det endeløst loader … men
    /// kommer aldri et svar").
    var reviewStatus: ReviewStatus?
    /// The meal he is in, against what he usually eats and gets at that time of day.
    var mealNow: MealNow?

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
        /// The hours behind now, not just the moment: high for hours and not coming down, or
        /// falling all afternoon (Julia, 6 December 2026: "vurdere som en helhet, ikke bare
        /// akkurat nå"). Nil when the last hours have been unremarkable.
        var span: Span?
    }

    /// The last hours as a whole: what happened, why it may be so, and what to do.
    struct Span: Codable, Equatable {
        /// "High for 3 h 20 min and not coming down".
        var headline: String
        var tone: Tone
        /// Whole sentences: the insulin given and how it worked, Loop's doses, the pod, the food.
        var lines: [String]
        /// What to do about it, in one or two sentences.
        var advice: String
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
        /// Held back or marked as not useful or wrong, from either app (since 6 December 2026).
        var decision: Decision?

        /// What the change is about, without the values: a held or rejected change stays so when
        /// the numbers behind it move a little ("carb_ratio|kindergarten|11-14").
        var topic: String { Self.topic(of: id) }

        static func topic(of id: String) -> String {
            let parts = id.split(separator: "|", omittingEmptySubsequences: false)
            if parts.first == "chat" { return parts.prefix(4).joined(separator: "|") }
            return parts.count >= 4 ? parts.prefix(3).joined(separator: "|") : String(parts.first ?? "")
        }
    }

    /// What the family has said about a change instead of turning it on.
    struct Decision: Codable, Equatable, Hashable {
        enum Kind: String, Codable {
            /// Not now: shown again after `until`.
            case held
            /// Not useful: hidden for two weeks.
            case notUseful
            /// The assessment is wrong: hidden for two weeks, and the AI is told why.
            case wrong
        }

        var kind: Kind
        var date: Date
        var until: Date?
        var comment: String?

        static let rejectedFor: TimeInterval = 14 * 24 * 3600

        /// Still in force at `now`.
        func isActive(at now: Date) -> Bool {
            switch kind {
            case .held: return (until ?? date.addingTimeInterval(3 * 24 * 3600)) > now
            case .notUseful, .wrong: return date.addingTimeInterval(Self.rejectedFor) > now
            }
        }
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

// MARK: - The AI's assessment

extension InsightBoard {
    /// Written by the AI (Opus) from everything Loop knows, checked by Loop, and shared as is.
    /// Every line is short: the screen shows it without folding (Julia, 6 December 2026:
    /// "Jeg skal IKKE ha en vegg av tekst").
    struct AIAssessment: Codable, Equatable {
        enum Status: String, Codable {
            case good
            case watch
            case act
        }

        enum Verdict: String, Codable {
            case good
            case tooLittle
            case tooMuch
            case both
            case ongoing
        }

        struct MealVerdict: Codable, Equatable {
            /// "HH:mm", matching a meal on the board.
            var time: String
            var verdict: Verdict
            var note: String
        }

        var id: String
        var createdAt: Date
        var model: String
        var status: Status
        /// "High after three meals, not coming down".
        var headline: String
        /// "10–12 for 4 hours after three meals."
        var trend: String
        /// Where he will be in two hours, by the AI.
        var outlookMmol: Double?
        /// "Give a 0.4 U correction now".
        var action: String
        var actionDetail: String
        /// What it would give now; 0 for nothing. The high watch goes by this.
        var correctionUnits: Double
        /// At most three short reasons, behind «Why?».
        var why: [String]
        /// Changes ready to turn on, checked by Loop against the settings now.
        var proposals: [InsightChatProposal]
        var meals: [MealVerdict]
        /// One line on the day.
        var day: String?
        /// What is special about now: "Twice the usual dinner, and pasta is slow".
        var special: String? = nil
        /// What probably comes, step by step in time, for a small timeline.
        var ahead: [Step]? = nil

        struct Step: Codable, Equatable, Hashable {
            enum Tone: String, Codable {
                case low
                case high
                case steady
            }

            /// "19–21", "next hour".
            var when: String
            /// "May go low".
            var what: String
            var tone: Tone
        }

        /// Glucose when it was made. A new one is asked for when glucose has moved far from it.
        var glucoseMmol: Double? = nil

        /// Glucose this far from where it was assessed calls for a new assessment.
        static let movedBy = 2.0

        /// Shown, and followed by the high watch, while younger than this: one limit for both,
        /// so the screen never shows an assessment the watch has stopped following. (10 December
        /// 2026: the screen showed "don't correct now" for 45 minutes, the watch followed it for
        /// 30 and then suggested a correction by its own rules.)
        static let freshFor: TimeInterval = 30 * 60

        func isFresh(at now: Date) -> Bool {
            now.timeIntervalSince(createdAt) < Self.freshFor
        }

        /// An answer with neither a headline nor an action says nothing. On 9 December 2026 one
        /// came back with every text empty and 0 units: the screen fell back to the app's own
        /// rules, and the high watch read the 0 as "wait".
        var hasText: Bool {
            !headline.trimmingCharacters(in: .whitespaces).isEmpty || !action.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    struct HighWatch: Codable, Equatable {
        /// "off", "suggest" or "automatic".
        var mode: String
        var allDay: Bool
        var followsAI: Bool
        /// Minutes after midnight.
        var start: Int
        var end: Int
        /// An open suggestion: its units and whether the AI asked for it.
        var openUnits: Double?
        var openFromAI: Bool?
        /// The watch would correct and waits for the AI's assessment since this.
        var askedAIAt: Date? = nil
        /// What the watch found at its latest look, in words: "Meal, waits until 17:28".
        var latest: String? = nil
        var latestAt: Date? = nil

        /// How long the watch waits for the AI before it goes by its own rules.
        static let aiPatience: TimeInterval = 6 * 60

        func isAskingAI(at now: Date) -> Bool {
            openUnits == nil && (askedAIAt.map { now.timeIntervalSince($0) < Self.aiPatience } ?? false)
        }
    }
}

// MARK: - The one advice

extension InsightBoard {
    /// What the Now card says to do. One answer for the AI's assessment, the high watch and the
    /// app's own reading of now, so they never show two things side by side. (Julia, 10 December
    /// 2026: the card said "don't correct now" with the high watch's suggestion right under it.)
    enum NowAdvice: Equatable {
        /// The high watch has an open suggestion from the AI's assessment. `aiUnits` is what the
        /// AI asked for when the watch's limits made it less.
        case correct(units: Double, aiUnits: Double?)
        /// An open suggestion from the watch's own limits: the AI did not answer, or the watch
        /// is set not to follow it.
        case correctByWatch(units: Double, followsAI: Bool)
        /// The AI's fresh assessment, with nothing open.
        case assessment
        /// The watch would correct and waits for the AI.
        case askingAI
        /// The AI is followed, but its last assessment is too old to go by.
        case noFreshAssessment(last: Date)
        /// The app's own reading of now.
        case own
    }

    /// The AI's assessment while it is young enough to show and follow.
    func freshAssessment(at now: Date) -> AIAssessment? {
        ai.flatMap { $0.isFresh(at: now) && $0.hasText ? $0 : nil }
    }

    func nowAdvice(at date: Date) -> NowAdvice {
        let fresh = freshAssessment(at: date)
        if let watch = highWatch, let units = watch.openUnits {
            guard watch.openFromAI == true else { return .correctByWatch(units: units, followsAI: watch.followsAI) }
            let aiUnits = fresh.flatMap { abs($0.correctionUnits - units) >= 0.05 ? $0.correctionUnits : nil }
            return .correct(units: units, aiUnits: aiUnits)
        }
        if fresh != nil { return .assessment }
        guard let watch = highWatch, watch.mode != "off", watch.followsAI else { return .own }
        if watch.isAskingAI(at: date) { return .askingAI }
        // A low is said at once, with or without the AI.
        if let last = ai, last.hasText, now?.actionTone != .bad { return .noFreshAssessment(last: last.createdAt) }
        return .own
    }
}

// MARK: - The settings review

extension InsightBoard {
    /// The settings gone through by the AI from the journal (every night, day, meal and high
    /// watch dose, and what the family has said), not from the app's threshold rules. Each
    /// finding carries the days it was seen on, which Loop draws from the readings.
    struct Review: Codable, Equatable {
        var id: String
        var createdAt: Date
        var model: String
        /// The one pattern that matters most, in a sentence.
        var summary: String
        var findings: [Finding]
        /// The app's own rule suggestions it looked at and disagreed with, and why.
        var rejected: [Rejected]
        /// Every main setting with the doctor's word on it: fine, keep an eye on, or change (Julia,
        /// 12 December 2026: "ingen action items eller instillinger å vurdere"). Nil on older reviews.
        var settings: [SettingVerdict]? = nil

        /// Shown while younger than this: one is made every morning.
        static let freshFor: TimeInterval = 36 * 3600

        func isFresh(at now: Date) -> Bool {
            now.timeIntervalSince(createdAt) < Self.freshFor
        }

        var proposals: [InsightChatProposal] { findings.compactMap(\.proposal) }
    }

    /// One setting as the review sees it.
    struct SettingVerdict: Codable, Equatable, Identifiable, Hashable {
        enum Verdict: String, Codable {
            /// Fits: leave it.
            case ok
            /// Not clear yet: keep an eye on it, don't change it now.
            case watch
            /// Should change; a finding carries the proposal when Loop can carry it out.
            case change
        }

        var id: String { name + value }
        /// "Carb ratio lunch 11–14".
        var name: String
        /// "20 g/U".
        var value: String
        var verdict: Verdict
        /// "Lunch ends high 5 of 7 days".
        var note: String
    }

    struct ReviewStatus: Codable, Equatable {
        /// Loop is at it since `date`.
        static let working = "working"
        /// The try at `date` failed; `detail` says why, in Loop's words.
        static let failed = "failed"
        /// Asked for by hand at `date`, and the day's reviews by hand are used up.
        static let limit = "limit"
        /// Only in LoopFollow, never from Loop: sent to Loop at `date`, not picked up yet.
        static let asked = "asked"
        /// Only in LoopFollow: Loop has not reacted to what was sent at `date`.
        static let noAnswer = "noAnswer"

        var state: String
        var date: Date
        var detail: String?
    }

    struct Finding: Codable, Equatable, Identifiable {
        enum Confidence: String, Codable {
            case sure
            case likely
            case unsure
        }

        var id: String
        /// "High before midnight after dinner".
        var title: String
        /// What happens, when, and on how many of how many days.
        var pattern: String
        /// The most likely cause.
        var cause: String
        var confidence: Confidence
        var picture: Picture?
        /// The change it leads to, checked by Loop; nil when it is only worth knowing.
        var proposal: InsightChatProposal?
        /// What should be seen afterwards, and what would show it was wrong.
        var expect: String?
        var watchFor: String?
        /// The one thing to do about it, in everyday words, with or without a change to the
        /// settings: "Give dinner's insulin 15 minutes before he eats" (since 12 December 2026).
        var todo: String? = nil
    }

    struct Rejected: Codable, Equatable, Identifiable {
        var id: String { rule }
        /// "Basal night 00–03: 0.15 → 0.1".
        var rule: String
        var why: String
        var picture: Picture?
    }

    /// The days behind a finding, drawn by the app: glucose over the hours it is about, with the
    /// days the pattern shows on drawn strong, or the high watch's doses.
    struct Picture: Codable, Equatable {
        enum Kind: String, Codable {
            /// One line per night; `toHour` is past 24 when it crosses midnight.
            case nights
            case days
            case doses
        }

        struct Line: Codable, Equatable {
            /// "8.12".
            var label: String
            var marked: Bool
            /// Glucose every half hour from `fromHour`; nil without a reading.
            var values: [Double?]
        }

        struct Dose: Codable, Equatable {
            var date: Date
            var suggested: Double
            /// Nil when it was declined or not answered.
            var given: Double?
            /// Under 3.9 within four hours.
            var lowAfter: Bool
        }

        var kind: Kind
        var fromHour: Int
        var toHour: Int
        var lines: [Line]
        var doses: [Dose]

        var marked: Int { lines.filter(\.marked).count }
    }

    /// The meal he is in against the usual at that time of day, in numbers the app has counted.
    struct MealNow: Codable, Equatable {
        /// When the meal's first food was entered.
        var date: Date
        /// The biggest thing in it: "🍝 30 penne pasta i tomatsaus".
        var name: String
        var carbs: Double
        var usualCarbs: Double
        /// Insulin given by hand for it.
        var units: Double
        var usualUnits: Double

        /// Half as much again as usual, and enough to matter.
        var isUnusual: Bool {
            (carbs >= usualCarbs * 1.5 && carbs - usualCarbs >= 10) || (units >= usualUnits * 1.5 && units - usualUnits >= 0.5)
        }

        /// Shown for this long after the meal began.
        static let shownFor: TimeInterval = 4 * 3600
    }
}

// MARK: - The AI chat

/// One message in the conversation with the AI about him, from the insight in either app (Julia,
/// 6 December 2026: "Må kunne snakke med den ai'en i innsikten … og da må den komme med
/// anbefalinger til innstillinger eller andre endringer"). Each app keeps its own conversation;
/// both talk from the board Loop shares, `InsightBoard.context`.
struct InsightChatMessage: Codable, Equatable, Identifiable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    var id = UUID().uuidString
    var role: Role
    var text: String
    var proposals: [InsightChatProposal] = []
    /// Lasting wishes or facts the AI heard, for the family to keep with one tap.
    var remember: [String] = []
    var date: Date
}

/// A change the AI proposes in the chat. Loop checks it against the setting as it is now and
/// against its own limits before anything is saved, from either app.
struct InsightChatProposal: Codable, Equatable, Hashable, Identifiable {
    enum Setting: String, Codable, CaseIterable {
        case carbRatio = "carb_ratio"
        case insulinSensitivity = "insulin_sensitivity"
        case basalRate = "basal_rate"
        case correctionRange = "correction_range"
        case suspendThreshold = "suspend_threshold"
        case highWatchHigh = "high_watch_high_from"
        case highWatchRising = "high_watch_rising_from"
        case highWatchDose = "high_watch_start_units"
        case highWatchMaximumIOB = "high_watch_maximum_iob"
        case highWatchMaximumPerEvening = "high_watch_maximum_per_evening"
        case highWatchAllDay = "high_watch_all_day"

        var isSchedule: Bool { self == .carbRatio || self == .insulinSensitivity || self == .basalRate }
    }

    var setting: Setting
    /// "kindergarten", "home" or "both".
    var set: String
    var startHour: Int
    var endHour: Int
    /// In mmol/L for glucose, mmol/L per unit for sensitivity, g/U, U/h or U; 0 or 1 for on/off.
    var from: Double
    var to: Double
    /// The top of a correction range; 0 otherwise.
    var fromHigh: Double
    var toHigh: Double
    var why: String
    /// Held back or rejected, as on the board (filled in by Loop for the AI's proposals).
    var decision: InsightBoard.Decision? = nil
    /// Why it is proposed, in a few everyday sentences, behind the ⓘ on the proposal (Julia,
    /// 7 December 2026: "mer utfyllende … praktisk, ikke veldig medisinsk eller tal-dominert").
    var explanation: String? = nil

    var id: String {
        "chat|\(setting.rawValue)|\(set)|\(startHour)-\(endHour)|\(Self.number(from))>\(Self.number(to))|\(Self.number(toHigh))"
    }

    /// What it is about, without the values, for holding it back.
    var topic: String { "chat|\(setting.rawValue)|\(set)|\(startHour)-\(endHour)" }

    /// With one set in Loop there is nothing to tell apart: a change for kindergarten days or
    /// home days is a change for every day (12 December 2026: the chat proposed a change "for
    /// kindergarten days only" while Loop had one set).
    func forSets(split: Bool) -> InsightChatProposal {
        guard !split, set != "both" else { return self }
        var proposal = self
        proposal.set = "both"
        return proposal
    }

    /// As a board change, so it can be held back or rejected the same way.
    var asChange: InsightBoard.Change {
        InsightBoard.Change(id: id, label: label, reason: why, state: .open, activatedAt: nil, canUndo: false, decision: decision)
    }

    static func number(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "InsightBoard")
    }

    private static func shown(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private static func glucose(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    /// "Carb ratio 11–14 · 🏫: 10 → 9".
    var label: String { describe(withSet: true) }

    /// "Carb ratio 11–14: 10 → 9": the screen shows the set as its own tag beside it.
    var labelWithoutSet: String { describe(withSet: false) }

    private func describe(withSet: Bool) -> String {
        let name: String
        switch setting {
        case .carbRatio: name = Self.text("Carb ratio")
        case .insulinSensitivity: name = Self.text("ISF")
        case .basalRate: name = Self.text("Basal rate")
        case .correctionRange: name = Self.text("Correction range")
        case .suspendThreshold: name = Self.text("Glucose safety limit")
        case .highWatchHigh: name = Self.text("📈 High watch – steps in over")
        case .highWatchRising: name = Self.text("📈 High watch – steps in when rising past")
        case .highWatchDose: name = to < from ? Self.text("📈 High watch – smaller corrections") : Self.text("📈 High watch – bigger corrections")
        case .highWatchMaximumIOB: name = Self.text("📈 High watch – most active insulin")
        case .highWatchMaximumPerEvening: name = Self.text("📈 High watch – most per evening")
        case .highWatchAllDay: name = Self.text("📈 High watch – around the clock")
        }
        var where_: [String] = []
        if setting.isSchedule || setting == .correctionRange, !(startHour == 0 && endHour == 24) {
            where_.append(String(format: "%02d–%02d", startHour, endHour % 24))
        }
        if withSet, set == "kindergarten" { where_.append("🏫") }
        if withSet, set == "home" { where_.append("🏠") }
        let place = where_.isEmpty ? "" : " " + where_.joined(separator: " · ")
        let values: String
        switch setting {
        case .correctionRange:
            values = "\(Self.glucose(from))–\(Self.glucose(fromHigh)) → \(Self.glucose(to))–\(Self.glucose(toHigh))"
        case .highWatchAllDay:
            values = to >= 0.5 ? Self.text("on") : Self.text("off")
        case .suspendThreshold, .highWatchHigh, .highWatchRising:
            values = "\(Self.glucose(from)) → \(Self.glucose(to))"
        case .highWatchDose, .highWatchMaximumIOB, .highWatchMaximumPerEvening:
            values = "\(Self.shown(from)) → \(Self.shown(to)) \(Self.text("U"))"
        default:
            values = "\(Self.shown(from)) → \(Self.shown(to))"
        }
        return "\(name)\(place): \(values)"
    }
}

enum InsightChat {
    /// The newest turns sent to the model; older ones are left out.
    static let turnsSent = 14

    /// What the model is told: who it talks to, the rules, and everything Loop shares.
    static func system(board: InsightBoard, now: Date) -> String {
        var decisions: [String] = []
        func note(_ label: String, _ decision: InsightBoard.Decision) {
            let kind: String
            switch decision.kind {
            case .held: kind = "holdt inne til \(decision.until.map { $0.formatted(.dateTime.day().month()) } ?? "senere")"
            case .notUseful: kind = "markert som ikke nyttig"
            case .wrong: kind = "markert som feil vurdering"
            }
            decisions.append("- \(label): \(kind)\(decision.comment.map { ", fordi: «\($0)»" } ?? "")")
        }
        for check in board.settings {
            guard let change = check.change, let decision = change.decision, decision.isActive(at: now) else { continue }
            note("\(check.title) \(change.label)", decision)
        }
        // The review's own proposals can be held back or rejected too, and those are the ones the
        // screen shows.
        for proposal in board.review?.proposals ?? [] {
            guard let decision = proposal.decision, decision.isActive(at: now) else { continue }
            note(proposal.label, decision)
        }
        let age = Int(now.timeIntervalSince(board.computedAt) / 60)
        let sets = setsRule(split: board.splitByDayKind)
        return """
            Du er AI-en i innsikten til Walter, under to år, med type 1-diabetes og Loop (automatisk insulin, Omnipod DASH, Dexcom G7). Foreldrene skriver til deg på telefonen om situasjonen nå, om mønstre eller med spørsmål. Svar som en erfaren barnediabeteslege som kjenner dataene hans godt: praktisk og menneskelig. Snakk om Walter, maten og insulinen, ikke om at Loop bommer. Appens nåværende vurdering står under; vær enig med den med mindre du har en god grunn, og si da hvorfor.

            Regler:
            - Svar konkret og kort: maks 60 ord, korte setninger, gjerne 2–4 linjer som starter med «• ». Aldri en vegg av tekst. Bruk tall fra dataene under. Nøytralt bokmål (for eksempel «listen», ikke «lista»). Ingen innledning, ingen forbehold, ingen generelle diabetesråd og ingen «snakk med diabetesteamet».
            - Se på helheten: de siste timene, dagene og ukene, ikke bare akkurat nå. Har han ligget høyt i flere timer uten å gå ned, si hvorfor det kan være (insulinen virker svakt, poden, maten, Loop gir lite) og hva som bør gjøres.
            - Når innstillinger vurderes, vurder ALLE: karbofaktor, ISF, basal natt og dag, korreksjonsområde, før måltid-mål, sikkerhetsgrense, maks basal, maks bolus, insulinmodell, settene (se SETT) og høyvaktens innstillinger (grenser, dose, tak og tidsrom). Si hvilke som er viktigst å endre, og hvorfor.
            - Når familien sier hva de ønsker (for eksempel «nærmere 6 enn 8–9»), finn hvilke innstillinger som får ham dit, og si hva det koster i flere lave. Et lite barn er svært følsomt for insulin; ta lave like alvorlig som høye.
            - SETT: \(sets)
            - Du og legens gjennomgang under er samme lege. Står det et forslag i gjennomgangen, er det forslaget du står bak: foreslå nøyaktig den samme endringen (samme innstilling, timer og verdier) når samtalen handler om det, og ikke en annen variant. Er du uenig med gjennomgangen, si hvorfor.
            - Når familien spør hva de bør gjøre, svar med konkrete ting å gjøre (tidspunkt, mengde, hva de ser etter), ikke bare en beskrivelse.
            - proposals: høyst 3 endringer, ett forsiktig steg om gangen: karbofaktor og ISF maks 20 %, basal maks 20 % eller 0,1 E/t, korreksjonsområdet og sikkerhetsgrensen maks 0,5, høyvaktens grenser maks 1, dose maks 0,2 E. from skal være nøyaktig verdien som gjelder nå for de timene og det settet (se INNSTILLINGER I LOOP NÅ). start_hour og end_hour (0–24) er timene for karbofaktor, ISF og basal; ellers 0 og 24. ISF i mmol/L per E. correction_range: from og to er nedre grense, from_high og to_high øvre; ellers er from_high og to_high 0. high_watch_all_day: 0 er av, 1 er på. why maks 10 ord. explain: \(InsightChat.explainRule) Foreslå bare endringer dataene støtter. Tom liste når svaret ikke handler om endringer.
            - Ikke foreslå noe som er holdt inne eller avvist (se BESLUTNINGER) med mindre familien spør om nettopp det.
            - Råd om akkurat nå (korreksjon eller karbo) bare når det spørres om. Gå ut fra appens vurdering og Loops anbefaling, og vær forsiktig med insulin.
            - remember: varige ønsker eller fakta familien forteller som bør huskes neste gang, skrevet som et faktum (for eksempel «Familien ønsker at han ligger nærmere 6 enn 8–9 på dagtid.»). Tom liste ellers.

            BESLUTNINGER OM APPENS FORSLAG:
            \(decisions.isEmpty ? "Ingen." : decisions.joined(separator: "\n"))

            LEGENS GJENNOMGANG AV INNSTILLINGENE (laget fra hver natt, dag og hvert måltid; gå ut fra den):
            \(InsightChat.reviewText(board.review))

            APPENS VURDERING NÅ: \(board.ai.map { "\($0.headline). \($0.trend) Tiltak: \($0.action) (korreksjon \($0.correctionUnits) E)." } ?? "ingen ennå")

            DATA (regnet ut av Loop for \(age) min siden):
            \(board.context ?? "Loop har ikke delt de samlede dataene ennå; bruk det som står i appens kontroll av innstillingene.")
            """
    }

    /// What every model is told about the sets: with one set, a change is for every day.
    static func setsRule(split: Bool) -> String {
        if split {
            return "Loop har TO sett: barnehage og hjemme. 06–17 kan være ulike, 17–06 er felles. set er \"kindergarten\", \"home\" eller \"both\" (\"both\" for 17–06)."
        }
        return "Loop har ETT sett: de samme innstillingene gjelder hver dag, også barnehagedager. Barnehage og hjemme i dataene er bare for å se forskjell. En endring gjelder alle dager: set er alltid \"both\", og si aldri at en endring gjelder bare barnehagedager eller bare hjemmedager. Vil familien ha ulike innstillinger for barnehage og hjemme, må de først slå på to sett i Loop."
    }

    /// The review as a few lines, for the chat.
    static func reviewText(_ review: InsightBoard.Review?) -> String {
        guard let review else { return "Ingen ennå." }
        var lines = [review.summary]
        lines += review.findings.map { finding in
            var line = "- \(finding.title): \(finding.pattern) Årsak: \(finding.cause)"
            if let todo = finding.todo { line += " Gjør: \(todo)" }
            if let proposal = finding.proposal {
                line += " Forslag: \(proposal.label) [setting \(proposal.setting.rawValue), set \(proposal.set), timer \(proposal.startHour)–\(proposal.endHour), fra \(number(proposal.from)) til \(number(proposal.to))]."
            }
            return line
        }
        if let settings = review.settings, !settings.isEmpty {
            lines.append("Innstillingene én for én:")
            lines += settings.map { "- \($0.name) \($0.value): \($0.verdict == .ok ? "passer" : $0.verdict == .watch ? "følg med" : "bør endres"). \($0.note)" }
        }
        lines += review.rejected.map { "- Forkastet «\($0.rule)»: \($0.why)" }
        return lines.joined(separator: "\n")
    }

    private static func number(_ value: Double) -> String {
        String(format: "%g", value)
    }

    /// The conversation as chat turns, oldest first: what the AI proposed goes with its answer,
    /// so it knows what it said.
    static func turns(_ messages: [InsightChatMessage]) -> [(role: String, content: String)] {
        messages.suffix(turnsSent).map { message in
            var content = message.text
            if !message.proposals.isEmpty {
                content += "\n[Foreslått: " + message.proposals.map(\.label).joined(separator: "; ") + "]"
            }
            return (message.role == .user ? "user" : "assistant", content)
        }
    }

    static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["answer", "proposals", "remember"],
        "properties": [
            "answer": ["type": "string"],
            "proposals": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["setting", "set", "start_hour", "end_hour", "from", "to", "from_high", "to_high", "why", "explain"],
                    "properties": [
                        "setting": ["type": "string", "enum": InsightChatProposal.Setting.allCases.map(\.rawValue)] as [String: Any],
                        "set": ["type": "string", "enum": ["kindergarten", "home", "both"]] as [String: Any],
                        "start_hour": ["type": "integer"],
                        "end_hour": ["type": "integer"],
                        "from": ["type": "number"],
                        "to": ["type": "number"],
                        "from_high": ["type": "number"],
                        "to_high": ["type": "number"],
                        "why": ["type": "string"],
                        "explain": ["type": "string"],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
            "remember": ["type": "array", "items": ["type": "string"]] as [String: Any],
        ] as [String: Any],
    ]

    /// What the model is told about `explain`, the same for the assessment and the chat.
    static let explainRule = "2–4 korte setninger på hverdagsspråk til foreldrene, uten fagord og med høyst to tall: hva dere har sett skje i hverdagen (for eksempel «etter lunsj i barnehagen blir han liggende høyt hele ettermiddagen»), hva endringen gjør i praksis (for eksempel «Loop gir litt mer insulin til lunsj»), og hva dere skal se etter de neste dagene."

    /// The JSON object in a model's answer that may have text around it.
    static func json(in text: String) -> Data? {
        var json = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = json.firstIndex(of: "{"), let end = json.lastIndex(of: "}") {
            json = String(json[start...end])
        }
        return json.data(using: .utf8)
    }

    /// The proposals in a model's JSON answer (the chat's or the assessment's), at most three.
    static func proposals(fromJSON text: String) -> [InsightChatProposal] {
        struct Answer: Decodable {
            var proposals: [RawProposal]?
        }
        guard let data = json(in: text), let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return [] }
        return (answer.proposals ?? []).prefix(3).compactMap(\.proposal)
    }

    /// A proposal as the model writes it, in the chat, the assessment or the review.
    struct RawProposal: Decodable {
        var setting: String
        var set: String
        var start_hour: Int
        var end_hour: Int
        var from: Double
        var to: Double
        var from_high: Double?
        var to_high: Double?
        var why: String
        var explain: String?

        /// Nil for a setting the app does not know, or a change that changes nothing.
        var proposal: InsightChatProposal? {
            guard let setting = InsightChatProposal.Setting(rawValue: setting), from != to || (from_high ?? 0) != (to_high ?? 0) else { return nil }
            return InsightChatProposal(
                setting: setting,
                set: ["kindergarten", "home"].contains(set) ? set : "both",
                startHour: max(0, min(23, start_hour)),
                endHour: max(1, min(24, end_hour)),
                from: from,
                to: to,
                fromHigh: from_high ?? 0,
                toHigh: to_high ?? 0,
                why: why.trimmingCharacters(in: .whitespacesAndNewlines),
                explanation: explain.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            )
        }
    }

    /// The model's JSON answer as a message; nil when it can't be read. With one set in Loop,
    /// every proposal is for every day.
    static func message(fromJSON text: String, now: Date, splitByDayKind: Bool = true) -> InsightChatMessage? {
        struct Answer: Decodable {
            var answer: String
            var remember: [String]?
        }
        guard let data = json(in: text), let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
        let remember = (answer.remember ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(2)
        return InsightChatMessage(role: .assistant, text: answer.answer.trimmingCharacters(in: .whitespacesAndNewlines), proposals: proposals(fromJSON: text).map { $0.forSets(split: splitByDayKind) }, remember: Array(remember), date: now)
    }
}
