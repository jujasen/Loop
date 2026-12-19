//
//  KompassModel.swift
//  Loop and LoopFollow (the same file in both apps)
//
//  The one assessment Kompass shows, and what the family has told it. One answer from one model
//  call holds every section of the page: now, the patterns, the settings and the summary. Nothing
//  on the page is made anywhere else, so the sections can't disagree.
//

import Foundation

struct KompassDocument: Codable, Equatable {
    static let type = "loopKompass"
    /// "loopkompass1" in hex: a fixed object id, so each upload replaces the one before.
    static let id = "6c6f6f706b6f6d7061737331"

    // MARK: Now

    struct Now: Codable, Equatable {
        enum Level: String, Codable {
            case calm
            case watch
            case act
            case low
        }

        struct Reason: Codable, Equatable, Identifiable {
            var kind: String
            var label: String
            var detail: String
            var id: String { kind + label }
        }

        /// Where the AI itself expects him to be: its own view, not Loop's forecast.
        struct Ahead: Codable, Equatable {
            var minutes: Int
            var low: Double
            var high: Double
        }

        var level: Level
        var headline: String
        var why: [Reason]
        var ahead: [Ahead]
        var aheadText: String
        var advice: String
        /// What the high watch may give when it follows the AI; 0 is "wait".
        var correctionUnits: Double
        var explanation: String
    }

    // MARK: Patterns

    struct Pattern: Codable, Equatable, Identifiable {
        enum Tone: String, Codable {
            case high
            case low
            case swing
            case good
        }

        /// A short name the AI keeps from one assessment to the next, so the family's word about
        /// a pattern stays with it.
        var id: String
        var title: String
        var tone: Tone
        /// "days" for something of the last days, "weeks" for something that has lasted.
        var horizon: String
        /// "new", "steady" or "fading".
        var state: String
        var when: String
        var count: String
        var cause: String
        var explanation: String
        /// The settings it hangs together with, by lane key.
        var settings: [String]
        var foods: [String]
        /// The days that show it ("2026-12-08"), and the hours of the day to look at.
        var dates: [String]
        var fromHour: Double
        var toHour: Double
    }

    // MARK: Settings

    struct Settings: Codable, Equatable {
        enum State: String, Codable {
            case stable
            /// Gives too little: he ends up high.
            case weak
            /// Gives too much: he ends up low.
            case strong
            case unsure
        }

        struct Segment: Codable, Equatable, Hashable {
            var fromHour: Int
            var toHour: Int
            var state: State
            var note: String
        }

        struct Lane: Codable, Equatable, Identifiable {
            /// "basal", "carb_ratio", "sensitivity", "target" or "high_watch".
            var key: String
            var segments: [Segment]
            var id: String { key }
        }

        struct Other: Codable, Equatable, Identifiable {
            var name: String
            var state: State
            var note: String
            var id: String { name }
        }

        /// Changes that belong together, proposed as one.
        struct Package: Codable, Equatable, Identifiable {
            var id: String
            var title: String
            var why: String
            var explanation: String
            var patternIDs: [String]
            var changes: [InsightChatProposal]
        }

        var verdict: String
        var interplay: String
        var lanes: [Lane]
        var others: [Other]
        var packages: [Package]
    }

    var type = Self.type
    var id: String
    var createdAt: Date
    /// The reading it was made for.
    var readingAt: Date
    var glucoseMmol: Double
    var model: String
    /// "Loop" or "LoopFollow".
    var by: String
    var now: Now
    var summary: String
    var patterns: [Pattern]
    var settings: Settings
    /// US dollars, from the token counts in the answer.
    var cost: Double?
    var seconds: Double?

    // MARK: When a new one is due

    /// Dexcom gives a reading every five minutes.
    static let step: TimeInterval = 300
    /// Without new readings it is still looked at again after this long.
    static let staleWithoutReadings: TimeInterval = 900

    /// Whether this assessment still stands. It stands for five minutes whatever happens, so
    /// opening the page again two minutes later shows the same one; after that a newer reading
    /// asks for a new one (Julia, 18 December 2026: "maks oppdatering hvert 5 min (følg dexcom
    /// målinger)").
    ///
    /// Food or insulin entered after it was asked for ends it at once, also within the five
    /// minutes: its advice no longer fits (Julia, 19 December 2026: it asked for fast carbs she
    /// had just given).
    func stands(latestReading: Date?, latestAction: Date? = nil, now: Date) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        if let latestAction, latestAction > asked { return false }
        if age < Self.step { return true }
        if let latestReading, latestReading > readingAt.addingTimeInterval(60) { return false }
        return age < Self.staleWithoutReadings
    }

    /// When it was asked for: what was entered after this, it did not see.
    var asked: Date {
        createdAt.addingTimeInterval(-(seconds ?? 0) - 30)
    }

    /// How old it is, in words: «4 min», «2 t 10 min».
    func age(now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(createdAt) / 60))
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 24 * 60 { return minutes % 60 == 0 ? "\(minutes / 60) t" : "\(minutes / 60) t \(minutes % 60) min" }
        return "\(minutes / (24 * 60)) d"
    }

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

    func json() throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: Self.encoder().encode(self)) as? [String: Any] else { throw KompassNightscout.Failure.unreadable }
        return object
    }

    init?(json: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: json), let document = try? Self.decoder().decode(KompassDocument.self, from: data) else { return nil }
        self = document
    }

    init(id: String, createdAt: Date, readingAt: Date, glucoseMmol: Double, model: String, by: String, now: Now, summary: String, patterns: [Pattern], settings: Settings, cost: Double? = nil, seconds: Double? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.readingAt = readingAt
        self.glucoseMmol = glucoseMmol
        self.model = model
        self.by = by
        self.now = now
        self.summary = summary
        self.patterns = patterns
        self.settings = settings
        self.cost = cost
        self.seconds = seconds
    }
}

// MARK: - What the family has told it

/// Kept in Nightscout so both phones and every assessment read the same: what the AI should know
/// about him, and what the family has said about the patterns it found.
struct KompassMemory: Codable, Equatable {
    static let type = "loopKompassMemory"
    /// "loopkompassm" in hex.
    static let id = "6c6f6f706b6f6d706173736d"

    struct Fact: Codable, Equatable, Identifiable {
        var id = UUID().uuidString
        var text: String
        var date: Date
    }

    struct PatternNote: Codable, Equatable, Identifiable {
        enum Kind: String, Codable {
            /// Taken away by the family: not relevant, and it stays away.
            case removed
            /// More to know about it, for looking at it again.
            case info
        }

        var id = UUID().uuidString
        var patternID: String
        var patternTitle: String
        /// What the pattern said when the family answered, so the AI knows what was meant.
        var patternCause: String
        var kind: Kind
        var text: String
        var date: Date
        var by: String
    }

    var type = Self.type
    var facts: [Fact] = []
    var patternNotes: [PatternNote] = []
    /// 1 is Sunday, as in `Calendar`.
    var kindergartenWeekdays: [Int] = [2, 3, 4, 5, 6]
    var updatedAt: Date = .distantPast
    /// Set once the notes from the old insight have been brought over.
    var migrated = false

    func removed(_ patternID: String) -> Bool {
        patternNotes.contains { $0.kind == .removed && $0.patternID == patternID }
    }

    func json() throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: KompassDocument.encoder().encode(self)) as? [String: Any] else { throw KompassNightscout.Failure.unreadable }
        return object
    }

    init?(json: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: json), let memory = try? KompassDocument.decoder().decode(KompassMemory.self, from: data) else { return nil }
        self = memory
    }

    init() {}

    /// The notes the family wrote in the old insight («Noe den bør vite»), from its document.
    static func factsFromOldInsight(_ document: [String: Any]) -> (facts: [Fact], weekdays: [Int]?) {
        let profile = (document["insight"] as? [String: Any])?["profile"] as? [String: Any] ?? [:]
        let facts = (profile["notes"] as? [[String: Any]] ?? []).compactMap { note -> Fact? in
            guard let text = note["text"] as? String, !text.isEmpty else { return nil }
            return Fact(id: note["id"] as? String ?? UUID().uuidString, text: text, date: (note["date"] as? String).flatMap(Kompass.date) ?? Date())
        }
        return (facts, profile["kindergartenWeekdays"] as? [Int])
    }
}
