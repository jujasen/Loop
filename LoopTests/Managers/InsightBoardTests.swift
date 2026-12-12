//
//  InsightBoardTests.swift
//  LoopTests
//

import XCTest
@testable import Loop

final class InsightBoardTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func therapy(isf mmol: Double) -> TherapySnapshot {
        var therapy = TherapySnapshot()
        therapy.carbRatio = [.init(start: 0, value: 20)]
        therapy.insulinSensitivity = [.init(start: 0, value: 21 * 18.0182), .init(start: 21 * 3600, value: mmol * 18.0182)]
        therapy.basalRate = [.init(start: 0, value: 0.1)]
        therapy.suspendThreshold = 4.3 * 18.0182
        therapy.correctionRange = [.init(start: 0, min: 6 * 18.0182, max: 6.4 * 18.0182)]
        return therapy
    }

    /// Evenings where Loop forecast a fall of 3 over two hours from 12, and he fell only 1.5.
    private func weakEvenings(days: ClosedRange<Int>) -> NightscoutHistory {
        var history = NightscoutHistory()
        for day in days {
            let start = date(day, 21, 30)
            for minutes in stride(from: -180, through: 240, by: 5) {
                let at = start.addingTimeInterval(TimeInterval(minutes * 60))
                // 12 until the forecast, then down 1.5 over two hours, then flat.
                let mmol = minutes <= 0 ? 12 : max(10.5, 12 - 1.5 * Double(minutes) / 120)
                history.glucose.append(NightscoutGlucoseReading(date: at, mgdl: mmol * 18.0182))
            }
            history.forecasts.append(LoopForecastCheck(date: start, startMgdl: 12 * 18.0182, in60Mgdl: 10.5 * 18.0182, in120Mgdl: 9 * 18.0182))
            history.treatments.append(NightscoutTreatment(date: start, carbs: nil, insulin: 0.3, foodType: nil, isAutomatic: false))
        }
        return history
    }

    private func input(_ history: NightscoutHistory, now: Date, therapy: TherapySnapshot) -> InsightBoardInput {
        InsightBoardInput(
            history: history,
            now: now,
            loop: nil,
            therapy: therapy,
            daySets: nil,
            profile: InsightProfile(),
            settingsHistory: [],
            highWatch: EveningWatchSettings(),
            highWatchState: EveningWatchState(),
            moments: [],
            calendar: calendar
        )
    }

    func testEveningSensitivityWeakerThanSetIsFoundAndSuggested() {
        let history = weakEvenings(days: 10...17)
        let result = InsightBoardBuilder.build(input(history, now: date(18, 12), therapy: therapy(isf: 14)))

        let evening = result.board.settings.first { $0.id == "isf-75600-all" }
        XCTAssertEqual(evening?.status, .tooWeak)
        XCTAssertNotNil(evening?.change)
        // Half of what Loop expected: works like 7, but one step is at most 20 %.
        let suggestion = result.suggestions.first { $0.setting == .insulinSensitivity }
        XCTAssertEqual(suggestion?.current ?? 0, 14, accuracy: 0.01)
        XCTAssertEqual(suggestion?.proposed ?? 0, 11, accuracy: 0.01)
        XCTAssertEqual(suggestion?.startHour, 21)
        XCTAssertEqual(suggestion?.endHour, 24)
        XCTAssertEqual(evening?.change?.id, suggestion?.remoteID)
    }

    func testSensitivityAsSetFits() {
        var history = weakEvenings(days: 10...17)
        // He fell the 3 Loop expected.
        history.glucose = history.glucose.map { reading in
            var reading = reading
            let hour = calendar.component(.hour, from: reading.date)
            let minute = calendar.component(.minute, from: reading.date)
            let minutesAfter = (hour * 60 + minute) - (21 * 60 + 30)
            if minutesAfter > 0 {
                reading.mgdl = max(9, 12 - 3 * Double(minutesAfter) / 120) * 18.0182
            }
            return reading
        }
        let result = InsightBoardBuilder.build(input(history, now: date(18, 12), therapy: therapy(isf: 14)))
        XCTAssertEqual(result.board.settings.first { $0.id == "isf-75600-all" }?.status, .fits)
        XCTAssertTrue(result.suggestions.isEmpty)
    }

    func testTooFewEveningsIsNotJudged() {
        let history = weakEvenings(days: 16...17)
        let result = InsightBoardBuilder.build(input(history, now: date(18, 12), therapy: therapy(isf: 14)))
        XCTAssertEqual(result.board.settings.first { $0.id == "isf-75600-all" }?.status, .unknown)
    }

    func testBothSetsSideBySideWithTheSuggestions() throws {
        var kindergarten = therapy(isf: 14)
        kindergarten.carbRatio = [.init(start: 0, value: 20), .init(start: 6 * 3600, value: 15), .init(start: 17 * 3600, value: 20)]
        let home = therapy(isf: 14)
        var input = input(weakEvenings(days: 10...17), now: date(18, 12), therapy: kindergarten)
        input.daySets = [.kindergarten: kindergarten, .home: home]
        let result = InsightBoardBuilder.build(input)
        let table = try XCTUnwrap(result.board.sets)
        // 18 November 2026 is a Wednesday: a kindergarten day.
        XCTAssertEqual(table.today, "🏫")
        let carbDay = try XCTUnwrap(table.rows.first { !$0.shared && $0.unit == String(localized: "g/U", table: "InsightBoard") })
        XCTAssertEqual(carbDay.hours, "06–17")
        XCTAssertEqual(carbDay.kindergarten, "15")
        XCTAssertEqual(carbDay.home, "20")
        // The evening and night in order from 17:00, with the evening suggestion on 21–00.
        let isfShared = table.rows.filter { $0.shared && $0.unit == String(localized: "mmol/L per U", table: "InsightBoard") }
        XCTAssertEqual(isfShared.map(\.hours), ["17–21", "21–00", "00–06"])
        XCTAssertEqual(isfShared[1].kindergarten, "14")
        XCTAssertEqual(isfShared[1].kindergartenProposed, "11")
        XCTAssertEqual(isfShared[1].homeProposed, "11")
        XCTAssertNil(isfShared[0].kindergartenProposed)
        // Basal is the same all day: one row 06–17 and one shared 17–06 over midnight.
        XCTAssertEqual(table.rows.filter { $0.unit == String(localized: "U/h", table: "InsightBoard") }.map(\.hours), ["06–17", "17–06"])
        XCTAssertTrue(result.board.splitByDayKind)
    }

    func testBoardRoundTripsAsShared() throws {
        let history = weakEvenings(days: 10...17)
        let board = InsightBoardBuilder.build(input(history, now: date(18, 12), therapy: therapy(isf: 14))).board
        let data = try InsightBoard.encoder().encode(board)
        XCTAssertEqual(try InsightBoard.decoder().decode(InsightBoard.self, from: data), board)
    }

    /// Walter's own Nightscout, exported to files in `INSIGHT_FIXTURE` (a folder): writes
    /// board-<label>.json beside them. Skipped without it.
    func testFixtureFromNightscout() throws {
        guard let folder = ProcessInfo.processInfo.environment["INSIGHT_FIXTURE"] else {
            throw XCTSkip("No INSIGHT_FIXTURE")
        }
        let base = URL(fileURLWithPath: folder)
        let history = try JSONDecoder().decode(NightscoutHistory.self, from: Data(contentsOf: base.appendingPathComponent("fixture-history.json")))
        let therapy = try JSONDecoder().decode(TherapySnapshot.self, from: Data(contentsOf: base.appendingPathComponent("fixture-therapy.json")))
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            guard let date = NightscoutHistory.parseDate(string) else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: string)) }
            return date
        }
        let entries = try iso.decode([SettingsHistoryEntry].self, from: Data(contentsOf: base.appendingPathComponent("fixture-settings-history.json")))
        let highWatch = try JSONDecoder().decode(EveningWatchSettings.self, from: Data(contentsOf: base.appendingPathComponent("fixture-highwatch.json")))
        var state = EveningWatchState()
        state.learnedUnits = 0.3025
        let moments = InsightMoments.moments(history: history, calendar: calendar)
        for label in ["evening", "morning"] {
            let loop = try JSONDecoder().decode(LoopNow.self, from: Data(contentsOf: base.appendingPathComponent("fixture-now-\(label).json")))
            let input = InsightBoardInput(
                history: history, now: loop.date, loop: loop, therapy: therapy, daySets: nil, profile: InsightProfile(),
                settingsHistory: entries.filter { $0.date <= loop.date }, highWatch: highWatch, highWatchState: state,
                moments: moments, calendar: calendar
            )
            let start = Date()
            let result = InsightBoardBuilder.build(input)
            print("Insight board \(label) built in \(Date().timeIntervalSince(start)) s")
            let encoder = InsightBoard.encoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(result.board).write(to: base.appendingPathComponent("board-\(label).json"))
            XCTAssertFalse(result.board.settings.isEmpty)
        }
    }

    // MARK: 6 December 2026: the hours behind now, every setting, held back and the chat

    /// High since 13:00, flat at 13–14, corrections by hand and a forecast that kept missing.
    private func longHigh(now: Date) -> (NightscoutHistory, LoopNow) {
        var history = NightscoutHistory()
        for minutes in stride(from: -600, through: 0, by: 5) {
            let at = now.addingTimeInterval(TimeInterval(minutes * 60))
            let mmol = minutes < -200 ? 7.0 : 13.5
            history.glucose.append(NightscoutGlucoseReading(date: at, mgdl: mmol * 18.0182))
        }
        for minutes in [-180, -150, -120, -90] {
            history.forecasts.append(LoopForecastCheck(date: now.addingTimeInterval(TimeInterval(minutes * 60)), startMgdl: 13.5 * 18.0182, in60Mgdl: 11 * 18.0182, in120Mgdl: 9 * 18.0182))
        }
        history.treatments.append(NightscoutTreatment(date: now.addingTimeInterval(-150 * 60), carbs: nil, insulin: 0.6, foodType: nil, isAutomatic: false))
        history.treatments.append(NightscoutTreatment(date: now.addingTimeInterval(-60 * 60), carbs: nil, insulin: 0.5, foodType: nil, isAutomatic: false))
        for minutes in stride(from: -190, through: 0, by: 10) {
            history.treatments.append(NightscoutTreatment(date: now.addingTimeInterval(TimeInterval(minutes * 60)), carbs: nil, insulin: 0.05, foodType: nil, isAutomatic: true))
        }
        let loop = LoopNow(
            date: now, glucoseMmol: 13.5, glucoseMinutesAgo: 2, change15MinMmol: 0,
            lastHour: stride(from: -60, through: 0, by: 15).map { LoopNow.Point(minutes: $0, mmol: 13.5) },
            insulinOnBoardUnits: 1.2, carbsOnBoardGrams: 0,
            forecast: [30, 60, 90, 120, 180].map { LoopNow.Point(minutes: $0, mmol: 12.5) },
            lowestForecastMmol: 12.5, loopRecommendedBolusUnits: 0.3, activeOverride: nil
        )
        return (history, loop)
    }

    func testALongHighThatInsulinDoesNotBringDownIsSeenAsAWhole() throws {
        let now = date(18, 16, 20)
        let (history, loop) = longHigh(now: now)
        var input = input(history, now: now, therapy: therapy(isf: 14))
        input.loop = loop
        let board = InsightBoardBuilder.build(input).board
        let span = try XCTUnwrap(board.now?.span)
        XCTAssertEqual(span.tone, .bad)
        XCTAssertTrue(span.headline.contains("3"), span.headline)
        // The insulin given would have brought him down by far, so the pod is the thing to check.
        XCTAssertEqual(board.now?.action, span.advice)
        XCTAssertTrue(span.lines.contains { $0.contains("1.1") || $0.contains("1,1") }, span.lines.joined(separator: " | "))
    }

    func testNoSpanWhenHighOnlyBriefly() {
        let now = date(18, 16, 20)
        var (history, loop) = longHigh(now: now)
        history.glucose = history.glucose.map { reading in
            var reading = reading
            if reading.date < now.addingTimeInterval(-60 * 60) { reading.mgdl = 7 * 18.0182 }
            return reading
        }
        loop.forecast = [30, 60, 90, 120, 180].map { LoopNow.Point(minutes: $0, mmol: 9) }
        var input = input(history, now: now, therapy: therapy(isf: 14))
        input.loop = loop
        XCTAssertNil(InsightBoardBuilder.build(input).board.now?.span)
    }

    func testEverySettingGetsALineAndTheContextHasThemAll() throws {
        var therapy = therapy(isf: 14)
        therapy.maximumBolus = 5
        therapy.maximumBasalRate = 0.2
        therapy.insulinModel = "rapidActingChild"
        therapy.preMealRange = .init(min: 5 * 18.0182, max: 5.5 * 18.0182)
        var input = input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy)
        input.highWatch.mode = .suggest
        let board = InsightBoardBuilder.build(input).board
        let ids = Set(board.settings.map(\.id))
        for id in ["correction-range", "safety-limit", "pre-meal", "basal-night", "basal-day", "maximum-bolus", "maximum-basal", "insulin-model", "high-watch", "high-watch-limit", "high-watch-caps", "high-watch-hours"] {
            XCTAssertTrue(ids.contains(id), "missing \(id)")
        }
        // 0.2 U/h is only twice the highest basal rate of 0.1.
        XCTAssertEqual(board.settings.first { $0.id == "maximum-basal" }?.status, .tooWeak)
        let context = try XCTUnwrap(board.context)
        for part in ["Karbofaktor", "Insulinfølsomhet", "Korreksjonsområde", "Maks basal", "Maks bolus", "HØYVAKT", "SISTE 12 TIMER", "NETTENE", "DAGENE", "APPENS GROVE REGLER"] {
            XCTAssertTrue(context.contains(part), "context lacks \(part)")
        }
    }

    func testHighCorrectionRangeWithFewLowsCanBeLower() throws {
        var history = NightscoutHistory()
        let now = date(18, 12)
        for minutes in stride(from: -14 * 1440, through: 0, by: 5) {
            let at = now.addingTimeInterval(TimeInterval(minutes * 60))
            history.glucose.append(NightscoutGlucoseReading(date: at, mgdl: (minutes / 5 % 3 == 0 ? 7 : 8.6) * 18.0182))
        }
        let result = InsightBoardBuilder.build(input(history, now: now, therapy: therapy(isf: 14)))
        let range = try XCTUnwrap(result.board.settings.first { $0.id == "correction-range" })
        XCTAssertEqual(range.status, .tooWeak)
        let change = try XCTUnwrap(range.change)
        XCTAssertEqual(change.topic, "correction-range")
        guard case let .correctionRange(_, to)? = result.actions[change.id] else { return XCTFail("no action") }
        XCTAssertEqual(to.first?.min ?? 0, 5.7 * 18.0182, accuracy: 0.5)
    }

    func testTopicsAndDecisions() {
        XCTAssertEqual(InsightBoard.Change.topic(of: "carb_ratio|kindergarten|11-14|10.000>9.000"), "carb_ratio|kindergarten|11-14")
        XCTAssertEqual(InsightBoard.Change.topic(of: "high-watch-iob|1.6>1.8"), "high-watch-iob")
        let now = Date()
        XCTAssertTrue(InsightBoard.Decision(kind: .held, date: now, until: now.addingTimeInterval(3600), comment: nil).isActive(at: now))
        XCTAssertFalse(InsightBoard.Decision(kind: .held, date: now, until: now.addingTimeInterval(-1), comment: nil).isActive(at: now))
        XCTAssertTrue(InsightBoard.Decision(kind: .wrong, date: now.addingTimeInterval(-13 * 86400), until: nil, comment: "nei").isActive(at: now))
        XCTAssertFalse(InsightBoard.Decision(kind: .notUseful, date: now.addingTimeInterval(-15 * 86400), until: nil, comment: nil).isActive(at: now))
    }

    func testAnOlderBoardWithoutTheNewFieldsStillReads() throws {
        let board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: InsightBoard.encoder().encode(board)) as? [String: Any])
        json["context"] = nil
        let decoded = try InsightBoard.decoder().decode(InsightBoard.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.context)
        XCTAssertEqual(decoded.settings.count, board.settings.count)
    }

    func testChatAnswerIsRead() throws {
        let json = """
        {"answer":"Senk korreksjonsområdet.","proposals":[{"setting":"correction_range","set":"both","start_hour":0,"end_hour":24,"from":6.0,"to":5.7,"from_high":6.4,"to_high":6.1,"why":"8–10 41 %"},{"setting":"nonsense","set":"both","start_hour":0,"end_hour":24,"from":1,"to":2,"from_high":0,"to_high":0,"why":""}],"remember":["Familien ønsker at han ligger nærmere 6."]}
        """
        let message = try XCTUnwrap(InsightChat.message(fromJSON: json, now: Date()))
        XCTAssertEqual(message.role, .assistant)
        XCTAssertEqual(message.proposals.count, 1)
        XCTAssertEqual(message.proposals.first?.setting, .correctionRange)
        XCTAssertEqual(message.remember.count, 1)
        // What LoopFollow sends and Loop reads back.
        let proposal = try XCTUnwrap(message.proposals.first)
        let decoded = try JSONDecoder().decode(InsightChatProposal.self, from: JSONEncoder().encode(proposal))
        XCTAssertEqual(decoded, proposal)
        let board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
        let system = InsightChat.system(board: board, now: date(18, 12))
        XCTAssertTrue(system.contains("ALLE"))
        XCTAssertTrue(system.contains("HØYVAKT"))
    }

    func testTheAssessmentIsReadShortWithWhatIsSpecialAndWhatComes() throws {
        let content = """
        {"status":"watch","headline":"Mye insulin mot pasta, kan bli lav nå i kveld og senere","special":"Dobbelt så mye karbo og insulin som en vanlig middag","trend":"10–13 siden 17.","ahead":[{"when":"19–21","what":"Kan bli lav","tone":"low"},{"when":"22–02","what":"Stiger igjen","tone":"high"},{"when":"","what":"","tone":"steady"}],"outlook_mmol":5.2,"action":"Ikke mer insulin; ha rask karbo klar","action_detail":"2,5 E aktivt mot pasta som tas sakte opp.","correction_units":0.43,"why":["Stor middag","Pasta er treg"],"meals":[{"time":"17:55","verdict":"ongoing","note":"For tidlig å si"},{"time":"14:10","verdict":"nonsense","note":""}],"day":"Høy hele dagen."}
        """
        let completion = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        let assessment = try InsightAIAssessor.parse(completion, model: "claude-opus-5-5", now: date(18, 16))
        XCTAssertEqual(assessment.status, .watch)
        XCTAssertLessThanOrEqual(assessment.headline.split(separator: " ").count, 11)
        XCTAssertEqual(assessment.correctionUnits, 0.4, accuracy: 0.001)
        XCTAssertEqual(assessment.special, "Dobbelt så mye karbo og insulin som en vanlig middag")
        XCTAssertEqual(assessment.ahead?.map(\.tone), [.low, .high])
        XCTAssertEqual(assessment.ahead?.first?.when, "19–21")
        // The changes come from the daily review, not from every look at now.
        XCTAssertTrue(assessment.proposals.isEmpty)
        XCTAssertEqual(assessment.meals.count, 1)
        // Shown as long as the high watch follows it: half an hour.
        XCTAssertTrue(assessment.isFresh(at: date(18, 16, 25)))
        XCTAssertFalse(assessment.isFresh(at: date(18, 16, 31)))
        // One stored before the new fields still reads.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: InsightBoard.encoder().encode(assessment)) as? [String: Any])
        json["special"] = nil
        json["ahead"] = nil
        let older = try InsightBoard.decoder().decode(InsightBoard.AIAssessment.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(older.ahead)
    }

    // MARK: The journal and the review

    /// Readings every five minutes from `from` to `to`, by `mmol(minutes from the start)`.
    private func readings(from: Date, to: Date, _ mmol: (Double) -> Double) -> [NightscoutGlucoseReading] {
        stride(from: 0.0, through: to.timeIntervalSince(from) / 60, by: 5).map {
            NightscoutGlucoseReading(date: from.addingTimeInterval($0 * 60), mgdl: mmol($0) * 18.0182)
        }
    }

    /// Dinners of 20 g with 1 U on the days before, and 55 g of pasta with 2.85 U today.
    private func bigPastaDinner() -> NightscoutHistory {
        var history = NightscoutHistory()
        history.glucose = readings(from: date(1, 0), to: date(18, 18, 35)) { _ in 7 }
        for day in 4...17 {
            history.treatments.append(NightscoutTreatment(date: date(day, 17, 45), carbs: 20, insulin: nil, foodType: day == 12 ? "🍝 Barneporsjon pasta" : "🍚 Ris og kylling", isAutomatic: false))
            history.treatments.append(NightscoutTreatment(date: date(day, 17, 46), carbs: nil, insulin: 1, foodType: nil, isAutomatic: false))
        }
        history.treatments.append(NightscoutTreatment(date: date(18, 16, 59), carbs: 10, insulin: nil, foodType: "🥛 Youghurt", isAutomatic: false))
        history.treatments.append(NightscoutTreatment(date: date(18, 17, 0), carbs: nil, insulin: 0.6, foodType: nil, isAutomatic: false))
        history.treatments.append(NightscoutTreatment(date: date(18, 17, 55), carbs: 45, insulin: nil, foodType: "🍝 30 penne pasta i tomatsaus", isAutomatic: false))
        history.treatments.append(NightscoutTreatment(date: date(18, 17, 57), carbs: nil, insulin: 2.25, foodType: nil, isAutomatic: false))
        return history
    }

    /// 8 December 2026: 45 g of pasta on top of a yoghurt, with 2.85 U, was the biggest dinner in
    /// four weeks, and nothing in «Nå» knew. The app counts it against the usual at that time.
    func testAnUnusuallyBigDinnerStandsOutAgainstTheUsual() throws {
        let board = input(bigPastaDinner(), now: date(18, 18, 35), therapy: therapy(isf: 14))
        let book = InsightJournal.Book(board)
        let comparison = try XCTUnwrap(InsightJournal.mealNow(book))
        XCTAssertEqual(comparison.window.name, "middag")
        XCTAssertEqual(comparison.meal.carbs, 55, accuracy: 0.01)
        XCTAssertEqual(comparison.meal.usualCarbs, 20, accuracy: 0.01)
        XCTAssertEqual(comparison.meal.units, 2.85, accuracy: 0.01)
        XCTAssertEqual(comparison.meal.usualUnits, 1, accuracy: 0.01)
        XCTAssertEqual(comparison.meal.name, "🍝 30 penne pasta i tomatsaus")
        XCTAssertTrue(comparison.meal.isUnusual)
        XCTAssertEqual(InsightBoardBuilder.build(board).board.mealNow, comparison.meal)

        // The same kind of food before is found by its picture and its words.
        let before = InsightJournal.similarBefore(comparison, book).joined(separator: "\n")
        XCTAssertTrue(before.contains("12.11 17:45 🍝 Barneporsjon pasta"), before)
        XCTAssertFalse(before.contains("Ris og kylling"))

        let journal = InsightJournal.now(board, board: InsightBoardBuilder.build(board).board, review: nil, highWatch: nil)
        for part in ["SISTE 6 TIMER", "DETTE MÅLTIDET MOT DET HAN PLEIER (middag", "Karbo så langt: 55 g. Vanlig: 20 g", "LIGNENDE MAT FØR", "NETTENE"] {
            XCTAssertTrue(journal.contains(part), "the journal lacks \(part)")
        }

        // An ordinary dinner does not stand out.
        var usual = bigPastaDinner()
        usual.treatments.removeLast(4)
        usual.treatments.append(NightscoutTreatment(date: date(18, 17, 55), carbs: 22, insulin: 1.1, foodType: "🍚 Ris og kylling", isAutomatic: false))
        let ordinary = try XCTUnwrap(InsightJournal.mealNow(InsightJournal.Book(input(usual, now: date(18, 18, 35), therapy: therapy(isf: 14)))))
        XCTAssertFalse(ordinary.meal.isUnusual)
    }

    func testFoodIsKnownByItsPictureAndItsWords() {
        XCTAssertEqual(InsightJournal.foodKeys("🍝 30 penne pasta i tomatsaus"), ["🍝", "penne", "pasta", "tomatsaus"])
        XCTAssertFalse(InsightJournal.foodKeys("🍅 Tomatsuppe med pasta").isDisjoint(with: InsightJournal.foodKeys("🍝 Barneporsjon pasta")))
        XCTAssertTrue(InsightJournal.foodKeys("🥪 Skive").isDisjoint(with: InsightJournal.foodKeys("🍏 Smoothie")))
        XCTAssertTrue(InsightJournal.foodKeys("mat").isEmpty)
    }

    func testFoodAddedAsHeEatsIsOneMeal() {
        var history = NightscoutHistory()
        for (hour, minute, grams, food) in [(17, 55, 45.0, "🍝 Pasta"), (18, 10, 5.0, "🥛 Youghurt"), (18, 20, 5.0, "🍝 Pasta"), (19, 15, 8.0, "🍏 Smoothie")] {
            history.treatments.append(NightscoutTreatment(date: date(18, hour, minute), carbs: grams, insulin: nil, foodType: food, isAutomatic: false))
        }
        let meals = InsightJournal.Book(input(history, now: date(18, 21), therapy: therapy(isf: 14))).meals(date(18, 5), date(18, 21))
        XCTAssertEqual(meals.count, 2)
        XCTAssertEqual(meals[0].carbs, 55, accuracy: 0.01)
        XCTAssertEqual(meals[0].foods, ["🍝 Pasta", "🥛 Youghurt"])
        XCTAssertEqual(meals[0].biggestName, "🍝 Pasta")
        XCTAssertEqual(meals[1].foods, ["🍏 Smoothie"])
    }

    /// 9 December 2026: «Basal natt 0,15 → 0,1» came from nights he went into at 13–16 with
    /// corrections on board. The journal shows each night as it was, so that can be seen.
    func testTheJournalShowsEachNightWithTheInsulinHeWentInWith() throws {
        var history = NightscoutHistory()
        // High all evening on the 17th, corrected at 22:30, down to 6 by five.
        history.glucose = readings(from: date(17, 18), to: date(18, 8)) { minutes in
            minutes < 270 ? 14 : max(6, 14 - (minutes - 270) / 420 * 8)
        }
        history.treatments.append(NightscoutTreatment(date: date(17, 18, 40), carbs: 45, insulin: nil, foodType: "🍝 Pasta", isAutomatic: false))
        history.treatments.append(NightscoutTreatment(date: date(17, 22, 30), carbs: nil, insulin: 1.5, foodType: nil, isAutomatic: false))
        history.treatments.append(NightscoutTreatment(date: date(17, 23, 30), carbs: nil, insulin: 0.4, foodType: nil, isAutomatic: true))
        let board = input(history, now: date(18, 8), therapy: therapy(isf: 14))
        let lines = InsightJournal.nights(InsightJournal.Book(board))
        XCTAssertEqual(lines.count, 2)
        let night = lines[1]
        XCTAssertTrue(night.hasPrefix("- natt til ons 18.11: 14,0 14,0 "), night)
        // 0.4 from Loop itself; the 1.5 at 22:30 came without food, so it was a parent's own.
        XCTAssertTrue(night.contains("bolus 21–01: Loop 0,40 + egne 1,50 + høyvakt 0,00 + måltid 0,00 E"), night)
        XCTAssertTrue(night.contains("mat: 18:40 45 g 🍝 Pasta"), night)
        XCTAssertTrue(night.contains("laveste 6,"), night)
        // Still over a unit working half an hour past midnight.
        let onBoard = try XCTUnwrap(night.range(of: "aktivt 00:30: "))
        let units = try XCTUnwrap(Double(night[onBoard.upperBound...].prefix(4).replacingOccurrences(of: ",", with: ".")))
        XCTAssertGreaterThan(units, InsightAnalysis.settledNightInsulinOnBoard)

        let review = InsightJournal.review(board, board: InsightBoardBuilder.build(board).board)
        for part in ["INNSTILLINGER I LOOP NÅ", "BLODSUKKER 14 DAGER", "HVEM SOM GA INSULINET", "NETTENE", "DAGENE", "DET FAMILIEN HAR SAGT", "APPENS GROVE REGLER"] {
            XCTAssertTrue(review.contains(part), "the journal lacks \(part)")
        }
        // The dinner's late rise is on its line.
        XCTAssertTrue(review.contains("høyest 3–7 t etter 14,0"), review)
    }

    func testWhatTheFamilySaidAndWhatWasChangedAreInTheJournal() {
        var board = input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))
        board.feedback = [InsightFeedbackNote(date: date(17, 9), about: "forslag: feil vurdering", shown: "Basal natt 0,2 → 0,1", helpful: false, comment: "Natten er eneste gangene han pleier å ha stabilt bs")]
        var before = TherapySnapshot()
        before.insulinSensitivity = [.init(start: 0, value: 21 * 18.0182), .init(start: 21 * 3600, value: 12 * 18.0182)]
        var after = TherapySnapshot()
        after.insulinSensitivity = [.init(start: 0, value: 21 * 18.0182), .init(start: 21 * 3600, value: 14 * 18.0182)]
        board.settingsHistory = [SettingsHistoryEntry(id: "1", date: date(16, 14, 5), source: .loop, by: nil, daySet: nil, changed: [.insulinSensitivity], before: before, after: after, revertOf: nil, revertable: true)]
        let book = InsightJournal.Book(board)
        let family = InsightJournal.family(book).joined(separator: "\n")
        XCTAssertTrue(family.contains("17.11 om «Basal natt 0,2 → 0,1»: feil vurdering: «Natten er eneste gangene han pleier å ha stabilt bs»"), family)
        let changes = InsightJournal.settingsChanges(book)
        XCTAssertEqual(changes.last, "- man 16.11 14:05: ISF fra kl. 21:00 12,0 → 14,0")
        XCTAssertEqual(InsightJournal.settingsChanges(InsightJournal.Book(input(NightscoutHistory(), now: date(18, 12), therapy: therapy(isf: 14)))), ["ENDRINGER I INNSTILLINGENE: ingen de siste 3 ukene."])
    }

    func testThePictureDrawsTheNightsAndMarksTheOnesTheFindingNames() throws {
        var history = NightscoutHistory()
        for day in 12...17 {
            // The nights to the 14th and the 17th are high before midnight.
            let high = day == 13 || day == 16
            history.glucose += readings(from: date(day, 20), to: date(day + 1, 7)) { minutes in high && minutes < 300 ? 14 : 7 }
        }
        let book = InsightJournal.Book(input(history, now: date(18, 8), therapy: therapy(isf: 14)))
        let picture = try XCTUnwrap(InsightJournal.picture(InsightJournal.Evidence(kind: "nights", fromHour: 21, toHour: 2, dates: ["14.11", "17.11.", "1.1"]), book: book))
        XCTAssertEqual(picture.kind, .nights)
        XCTAssertEqual(picture.fromHour, 21)
        XCTAssertEqual(picture.toHour, 26)
        XCTAssertEqual(picture.lines.map(\.label), ["13.11", "14.11", "15.11", "16.11", "17.11", "18.11"])
        XCTAssertEqual(picture.lines.filter(\.marked).map(\.label), ["14.11", "17.11"])
        XCTAssertEqual(picture.lines[1].values.count, 11)
        XCTAssertEqual(picture.lines[1].values.first ?? nil, 14)
        XCTAssertEqual(picture.lines[0].values.first ?? nil, 7)
        // It survives the trip to LoopFollow.
        XCTAssertEqual(try InsightBoard.decoder().decode(InsightBoard.Picture.self, from: InsightBoard.encoder().encode(picture)), picture)

        // Daytime hours are named by the day itself.
        let day = try XCTUnwrap(InsightJournal.picture(InsightJournal.Evidence(kind: "days", fromHour: 21, toHour: 23, dates: ["16.11"]), book: book))
        XCTAssertEqual(day.kind, .days)
        XCTAssertEqual(day.lines.filter(\.marked).first?.values.first ?? nil, 14)
        XCTAssertNil(InsightJournal.picture(InsightJournal.Evidence(kind: "none", fromHour: 0, toHour: 24, dates: []), book: book))
        XCTAssertNil(InsightJournal.picture(InsightJournal.Evidence(kind: "doses", fromHour: 0, toHour: 24, dates: []), book: book))
    }

    func testThePictureOfTheHighWatchShowsSuggestedAgainstGiven() throws {
        var board = input(NightscoutHistory(), now: date(18, 12), therapy: therapy(isf: 14))
        board.history.glucose = readings(from: date(17, 8), to: date(18, 12)) { minutes in minutes > 780 && minutes < 840 ? 3.5 : 9 }
        func action(_ hour: Int, _ state: EveningWatchAction.State, given: Double?) -> EveningWatchAction {
            EveningWatchAction(kind: .suggestion, trigger: .high, date: date(17, hour), glucose: 12, units: 0.25, scale: 1, state: state, givenUnits: given)
        }
        board.highWatchState.actions = [action(10, .given, given: 0.5), action(14, .declined, given: nil), action(19, .given, given: 1), action(23, .open, given: nil)]
        let picture = try XCTUnwrap(InsightJournal.picture(InsightJournal.Evidence(kind: "doses", fromHour: 0, toHour: 24, dates: []), book: InsightJournal.Book(board)))
        XCTAssertEqual(picture.doses.map(\.given), [0.5, nil, 1])
        XCTAssertEqual(picture.doses.map(\.suggested), [0.25, 0.25, 0.25])
        // Under 3.9 at 21–22, within four hours of the dose at 19.
        XCTAssertEqual(picture.doses.map(\.lowAfter), [false, false, true])
        let journal = InsightJournal.watchDoses(InsightJournal.Book(board))
        XCTAssertEqual(journal.count, 4)
        XCTAssertTrue(journal[1].contains("0,25 E → 0,50 E (forelder)"), journal[1])
        XCTAssertTrue(journal[2].contains("avslått"), journal[2])
    }

    func testTheReviewIsReadWithItsFindingsAndWhatItDropped() throws {
        let content = """
        {"summary":"Høyt før midnatt etter middag er det som går igjen.","findings":[{"title":"Høyt før midnatt etter middag","pattern":"Over 12 mellom kl. 22 og 02 på 6 av 14 netter, alltid etter en stor middag.","cause":"Middagen tas sakte opp, og korreksjonene er for små.","confidence":"likely","evidence":{"kind":"nights","from_hour":21,"to_hour":2,"dates":["9.12","6.12","3.12"]},"proposals":[{"setting":"high_watch_start_units","set":"both","start_hour":0,"end_hour":24,"from":0.34,"to":0.45,"from_high":0,"to_high":0,"why":"Dere ga mer enn foreslått 6 ganger","explain":"Om kvelden blir han liggende høyt."}],"expect":"Kortere tid over 12 før midnatt.","watch_for":"Under 4 etter en dose."},{"title":"","pattern":"","cause":"","confidence":"sure","evidence":{"kind":"none","from_hour":0,"to_hour":24,"dates":[]},"proposals":[],"expect":"","watch_for":""}],"rejected":[{"rule":"Basal natt 0,15 → 0,1","why":"Fallene kom etter høye kvelder med korreksjon om bord; rolige netter er flate.","evidence":{"kind":"nights","from_hour":0,"to_hour":6,"dates":["9.12"]}}]}
        """
        let completion = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        let answer = try InsightReviewer.parse(completion, model: "claude-opus-5-5")
        XCTAssertEqual(answer.findings.count, 1)
        let draft = try XCTUnwrap(answer.findings.first)
        XCTAssertEqual(draft.finding.confidence, .likely)
        XCTAssertEqual(draft.finding.proposal?.setting, .highWatchDose)
        XCTAssertEqual(draft.finding.proposal?.to, 0.45)
        XCTAssertEqual(draft.finding.expect, "Kortere tid over 12 før midnatt.")
        XCTAssertEqual(draft.evidence, InsightJournal.Evidence(kind: "nights", fromHour: 21, toHour: 2, dates: ["9.12", "6.12", "3.12"]))
        XCTAssertEqual(answer.rejected.first?.rule, "Basal natt 0,15 → 0,1")
        XCTAssertEqual(answer.rejected.first?.evidence.toHour, 6)

        // As it is shared: the proposals are the review's, and an older board reads without it.
        let review = InsightBoard.Review(id: "r", createdAt: date(18, 6, 10), model: answer.model, summary: answer.summary, findings: answer.findings.map(\.finding), rejected: answer.rejected.map { InsightBoard.Rejected(rule: $0.rule, why: $0.why, picture: nil) })
        XCTAssertEqual(review.proposals.map(\.setting), [.highWatchDose])
        XCTAssertTrue(review.isFresh(at: date(19, 8)))
        XCTAssertFalse(review.isFresh(at: date(20, 8)))
        var board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
        XCTAssertNil(try InsightBoard.decoder().decode(InsightBoard.self, from: InsightBoard.encoder().encode(board)).review)
        board.review = review
        XCTAssertEqual(try InsightBoard.decoder().decode(InsightBoard.self, from: InsightBoard.encoder().encode(board)).review, review)
        XCTAssertTrue(InsightChat.system(board: board, now: date(18, 12)).contains("Forkastet «Basal natt 0,15 → 0,1»"))

        // An answer that says nothing is not a review.
        let empty = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "{\"summary\":\"\",\"findings\":[],\"rejected\":[]}"]]]])
        XCTAssertThrowsError(try InsightReviewer.parse(empty, model: "claude-opus-5-5"))
    }

    func testTheSettingsAreGoneThroughFourTimesADay() {
        XCTAssertTrue(GlucoseInsightSchedule.reviewIsDue(latest: nil, now: date(18, 3), calendar: calendar))
        // Last evening's holds through the night, and the morning's is due from six.
        XCTAssertFalse(GlucoseInsightSchedule.reviewIsDue(latest: date(17, 19, 40), now: date(18, 5, 50), calendar: calendar))
        XCTAssertTrue(GlucoseInsightSchedule.reviewIsDue(latest: date(17, 19, 40), now: date(18, 6, 5), calendar: calendar))
        // Then before lunch, in the afternoon and in the evening.
        XCTAssertFalse(GlucoseInsightSchedule.reviewIsDue(latest: date(18, 6, 5), now: date(18, 10, 20), calendar: calendar))
        XCTAssertTrue(GlucoseInsightSchedule.reviewIsDue(latest: date(18, 6, 5), now: date(18, 10, 35), calendar: calendar))
        XCTAssertTrue(GlucoseInsightSchedule.reviewIsDue(latest: date(18, 10, 40), now: date(18, 15, 1), calendar: calendar))
        XCTAssertFalse(GlucoseInsightSchedule.reviewIsDue(latest: date(18, 15, 5), now: date(18, 19, 20), calendar: calendar))
        XCTAssertTrue(GlucoseInsightSchedule.reviewIsDue(latest: date(18, 15, 5), now: date(18, 19, 31), calendar: calendar))
        XCTAssertFalse(GlucoseInsightSchedule.reviewIsDue(latest: date(18, 19, 45), now: date(18, 23, 50), calendar: calendar))
        // One asked for by hand between two times stands in until the next time has come.
        XCTAssertFalse(GlucoseInsightSchedule.reviewIsDue(latest: date(18, 12), now: date(18, 14, 50), calendar: calendar))
        // A missed evening is not made up for in the night: the night is not over until six.
        XCTAssertTrue(GlucoseInsightSchedule.reviewIsDue(latest: date(17, 15, 5), now: date(18, 2), calendar: calendar))
    }

    /// Julia, 10 December 2026: the insight must tell her own corrections, those the high watch
    /// suggested and she accepted (or it gave itself), and Loop's own apart.
    func testTheJournalTellsWhoGaveEachDose() {
        var history = NightscoutHistory()
        for minutes in stride(from: 0, through: 24 * 60, by: 5) {
            history.glucose.append(NightscoutGlucoseReading(date: date(17, 6).addingTimeInterval(TimeInterval(minutes * 60)), mgdl: 9 * 18.0182))
        }
        history.treatments = [
            NightscoutTreatment(date: date(17, 8), carbs: 20, insulin: nil, foodType: "🥣 Grøt", isAutomatic: false),
            NightscoutTreatment(date: date(17, 8, 2), carbs: nil, insulin: 1.0, foodType: nil, isAutomatic: false),
            NightscoutTreatment(date: date(17, 10), carbs: nil, insulin: 0.5, foodType: nil, isAutomatic: false),
            NightscoutTreatment(date: date(17, 10, 30), carbs: nil, insulin: 0.05, foodType: nil, isAutomatic: true),
            // The pump started the watch's dose a minute after it was accepted.
            NightscoutTreatment(date: date(17, 13, 1), carbs: nil, insulin: 0.3, foodType: nil, isAutomatic: false),
            // The same size an hour later, with nothing from the watch: a parent's own.
            NightscoutTreatment(date: date(17, 14, 1), carbs: nil, insulin: 0.3, foodType: nil, isAutomatic: false),
        ]
        var board = input(history, now: date(17, 16), therapy: therapy(isf: 14))
        var accepted = EveningWatchAction(kind: .suggestion, trigger: .high, date: date(17, 12, 50), glucose: 12, units: 0.35, scale: 1, state: .given)
        accepted.givenUnits = 0.3
        accepted.closedAt = date(17, 13)
        accepted.givenFrom = "loopFollow"
        let declined = EveningWatchAction(kind: .suggestion, trigger: .high, date: date(17, 14), glucose: 12, units: 0.3, scale: 1, state: .declined)
        board.highWatchState.actions = [accepted, declined]

        let book = InsightJournal.Book(board)
        XCTAssertEqual(book.givers, [.meal, .parent, .loop, .watch, .parent])
        XCTAssertEqual(book.units(.parent, date(17, 6), date(17, 16)), 0.8, accuracy: 0.001)
        XCTAssertEqual(book.units(.watch, date(17, 6), date(17, 16)), 0.3, accuracy: 0.001)

        let days = InsightJournal.days(book, count: 1).joined(separator: "\n")
        XCTAssertTrue(days.contains("korreksjoner uten mat: egne 10:00 0,50 E, 14:01 0,30 E · høyvakt 13:01 0,30 E · Loop selv i alt 0,05 E"), days)
        let now = InsightJournal.now(board, board: InsightBoardBuilder.build(board).board, review: nil, highWatch: nil)
        XCTAssertTrue(now.contains("- Egne korreksjoner (forelder, uten mat, i Loop eller LoopFollow): 10:00 0,50 E, 14:01 0,30 E"), now)
        XCTAssertTrue(now.contains("- Høyvaktens korreksjoner (foreslått og godtatt, eller gitt av høyvakten selv): 13:01 0,30 E"), now)
        XCTAssertTrue(now.contains("- Måltidsbolus (forelder, med mat): ingen"), now)
        XCTAssertTrue(now.contains("- Loop selv (automatiske boluser) i alt: 0,05 E"), now)
    }

    func testTheReviewBeforeIsInTheJournalSoWhatHoldsStays() {
        let board = input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))
        let previous = InsightBoard.Review(id: "review1", createdAt: date(18, 6, 4), model: "claude-opus-5-5", summary: "Høy før midnatt etter middag.", findings: [], rejected: [])
        let built = InsightBoardBuilder.build(board).board
        XCTAssertFalse(InsightJournal.review(board, board: built).contains("FORRIGE GJENNOMGANG"))
        let journal = InsightJournal.review(board, board: built, previous: previous)
        XCTAssertTrue(journal.contains("FORRIGE GJENNOMGANG (ons 18.11 06:04)"), journal)
        XCTAssertTrue(journal.contains("Høy før midnatt etter middag."), journal)
    }

    func testTheReviewStatusTravelsWithTheBoardAndAnOlderBoardStillReads() throws {
        var board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
        board.reviewStatus = InsightBoard.ReviewStatus(state: InsightBoard.ReviewStatus.failed, date: date(18, 11), detail: "Nettverket ble borte")
        let data = try InsightBoard.encoder().encode(board)
        XCTAssertEqual(try InsightBoard.decoder().decode(InsightBoard.self, from: data).reviewStatus, board.reviewStatus)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["reviewStatus"] = nil
        XCTAssertNil(try InsightBoard.decoder().decode(InsightBoard.self, from: JSONSerialization.data(withJSONObject: object)).reviewStatus)
    }

    /// 9 December 2026: an answer came back with every text empty and 0 units. The screen fell
    /// back to the app's own rules, and the high watch read the 0 as "wait".
    func testAnAnswerWithNoTextIsNotAnAssessment() throws {
        let content = """
        {"status":"watch","headline":"","special":"","trend":"","ahead":[],"outlook_mmol":8.1,"action":"","action_detail":"","correction_units":0,"why":[],"meals":[],"day":""}
        """
        let completion = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        XCTAssertThrowsError(try InsightAIAssessor.parse(completion, model: "claude-opus-5-5", now: date(18, 16)))

        // One already stored on the phone is neither shown nor followed.
        let stored = InsightBoard.AIAssessment(id: "ai1", createdAt: date(18, 16), model: "claude-opus-5-5", status: .watch, headline: "", trend: "", outlookMmol: 8.1, action: "", actionDetail: "", correctionUnits: 0, why: [], proposals: [], meals: [], day: nil)
        XCTAssertFalse(stored.hasText)
    }

    /// 9 December 2026: 3 lows after 49 doses proposed smaller corrections, in a week the family
    /// gave four times what the watch suggested. Lows count as a pattern from one dose in five.
    func testAFewLowsAmongManyDosesDoNotMakeTheHighWatchTooStrong() {
        XCTAssertFalse(InsightBoardBuilder.WatchDoseRecord(judged: 49, lows: 3, raised: 0).lowsArePattern)
        XCTAssertTrue(InsightBoardBuilder.WatchDoseRecord(judged: 49, lows: 3, raised: 0).lowsAreRare)
        XCTAssertTrue(InsightBoardBuilder.WatchDoseRecord(judged: 10, lows: 3, raised: 0).lowsArePattern)
        XCTAssertFalse(InsightBoardBuilder.WatchDoseRecord(judged: 10, lows: 3, raised: 0).lowsAreRare)
        XCTAssertFalse(InsightBoardBuilder.WatchDoseRecord(judged: 6, lows: 2, raised: 0).lowsArePattern)
    }

    func testEveryChangeSaysWhichSettingAndWhichSet() throws {
        var board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
        // Tags are for a Loop with two sets; with one, no change is marked 🏫 or 🏠 (12 December 2026).
        board.splitByDayKind = true
        let proposal = InsightChatProposal(setting: .carbRatio, set: "kindergarten", startHour: 13, endHour: 18, from: 20, to: 17, fromHigh: 0, toHigh: 0, why: "")
        XCTAssertFalse(proposal.labelWithoutSet.contains("🏫"))
        XCTAssertTrue(proposal.labelWithoutSet.contains("13–18"))
        XCTAssertNotEqual(proposal.labelWithoutSet.prefix(2), "20")
        XCTAssertEqual(InsightBoardSetTag(proposal: proposal, board: board), .kindergarten)

        var both = proposal
        both.set = "both"
        board.sets = nil
        XCTAssertNil(InsightBoardSetTag(proposal: both, board: board), "no tag when Loop has only one set")
        board.sets = InsightBoard.SetTable(today: "🏫", rows: [])
        XCTAssertEqual(InsightBoardSetTag(proposal: both, board: board), .both)

        var range = proposal
        range.setting = .correctionRange
        XCTAssertEqual(InsightBoardSetTag(proposal: range, board: board), .both, "the correction range is the same in both sets")
        var watch = proposal
        watch.setting = .highWatchAllDay
        XCTAssertNil(InsightBoardSetTag(proposal: watch, board: board), "the high watch is in no set")

        XCTAssertEqual(InsightBoardSetTag(changeID: "carbRatio|home|11-14|20.000>17.000", board: board), .home)
        XCTAssertEqual(InsightBoardSetTag(changeID: "safety-limit|70>75", board: board), .both)
        XCTAssertNil(InsightBoardSetTag(changeID: "high-watch|0.3>0.4", board: board))
        for check in board.settings where check.change != nil {
            XCTAssertFalse(check.title.isEmpty)
        }
    }

    func testMealsGoBackAWeekAndTheDaysInRange() throws {
        let board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
        XCTAssertEqual(board.meals.count, 7)
        XCTAssertEqual(board.dayRange?.count, 14)
    }

    // MARK: - One advice on the Now card (10 December 2026)

    private func assessment(at created: Date, units: Double = 0, action: String = "Ikke korriger nå") -> InsightBoard.AIAssessment {
        InsightBoard.AIAssessment(id: "ai1", createdAt: created, model: "claude-opus-5-5", status: .watch, headline: "Brå stigning", trend: "", outlookMmol: 7.8, action: action, actionDetail: "", correctionUnits: units, why: [], proposals: [], meals: [], day: nil)
    }

    private func watch(open: Double? = nil, fromAI: Bool? = nil, followsAI: Bool = true, mode: String = "suggest", askedAt: Date? = nil) -> InsightBoard.HighWatch {
        InsightBoard.HighWatch(mode: mode, allDay: true, followsAI: followsAI, start: 1200, end: 120, openUnits: open, openFromAI: fromAI, askedAIAt: askedAt)
    }

    /// What Julia saw: "don't correct now" from an assessment 43 minutes old, and under it the
    /// high watch's own suggestion of 0.3 U.
    func testTheNowCardNeverShowsAnOldAssessmentNextToTheWatchsSuggestion() {
        let now = date(18, 17, 24)
        var board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: now, therapy: therapy(isf: 14))).board
        board.ai = assessment(at: now.addingTimeInterval(-43 * 60))
        board.highWatch = watch(open: 0.3, fromAI: false)
        XCTAssertNil(board.freshAssessment(at: now))
        XCTAssertEqual(board.nowAdvice(at: now), .correctByWatch(units: 0.3, followsAI: true))

        // The watch's open suggestion is the advice also while an assessment is fresh.
        board.ai = assessment(at: now.addingTimeInterval(-5 * 60))
        XCTAssertEqual(board.nowAdvice(at: now), .correctByWatch(units: 0.3, followsAI: true))
        board.ai = assessment(at: now.addingTimeInterval(-5 * 60), units: 0.5, action: "Gi 0,5 E")
        board.highWatch = watch(open: 0.3, fromAI: true)
        XCTAssertEqual(board.nowAdvice(at: now), .correct(units: 0.3, aiUnits: 0.5))
        board.ai = assessment(at: now.addingTimeInterval(-5 * 60), units: 0.3, action: "Gi 0,3 E")
        XCTAssertEqual(board.nowAdvice(at: now), .correct(units: 0.3, aiUnits: nil))
    }

    func testWithoutAFreshAssessmentTheCardSaysSoInsteadOfGivingItsOwnDose() {
        let now = date(18, 17, 24)
        var board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: now, therapy: therapy(isf: 14))).board
        board.ai = assessment(at: now.addingTimeInterval(-10 * 60))
        board.highWatch = watch()
        XCTAssertEqual(board.nowAdvice(at: now), .assessment)

        // Too old to go by: the card does not fall back to a dose of its own.
        let made = now.addingTimeInterval(-31 * 60)
        board.ai = assessment(at: made)
        if board.now?.actionTone != .bad {
            XCTAssertEqual(board.nowAdvice(at: now), .noFreshAssessment(last: made))
        }
        // The watch has asked the AI and waits.
        board.highWatch = watch(askedAt: now.addingTimeInterval(-60))
        XCTAssertEqual(board.nowAdvice(at: now), .askingAI)
        board.highWatch = watch(askedAt: now.addingTimeInterval(-7 * 60))
        XCTAssertNotEqual(board.nowAdvice(at: now), .askingAI)

        // With the watch off, not following the AI, or no AI at all: the app's own reading.
        board.highWatch = watch(followsAI: false)
        XCTAssertEqual(board.nowAdvice(at: now), .own)
        board.highWatch = watch(mode: "off")
        XCTAssertEqual(board.nowAdvice(at: now), .own)
        board.highWatch = watch()
        board.ai = nil
        XCTAssertEqual(board.nowAdvice(at: now), .own)
    }

    // MARK: - One set (12 December 2026)

    /// Julia had one set turned on, and the chat proposed a change for kindergarten days only.
    func testWithOneSetEveryProposalIsForEveryDay() throws {
        let oneSet = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
        XCTAssertFalse(oneSet.splitByDayKind)

        // Every model is told, in the data it gets and in the chat's rules.
        XCTAssertTrue(oneSet.context?.contains("Loop har ETT sett") ?? false)
        let system = InsightChat.system(board: oneSet, now: date(18, 12))
        XCTAssertTrue(system.contains("Loop har ETT sett"), system)
        XCTAssertFalse(system.contains("de to settene"))

        // What the model writes for kindergarten days becomes a change for every day.
        let answer = """
        {"answer":"• Lunsj går høyt.","proposals":[{"setting":"carb_ratio","set":"kindergarten","start_hour":11,"end_hour":14,"from":20,"to":17,"from_high":0,"to_high":0,"why":"Lunsj høyt 5 av 7","explain":"Mer til lunsj."}],"remember":[]}
        """
        let message = try XCTUnwrap(InsightChat.message(fromJSON: answer, now: date(18, 12), splitByDayKind: oneSet.splitByDayKind))
        XCTAssertEqual(message.proposals.map(\.set), ["both"])
        XCTAssertFalse(message.proposals[0].label.contains("🏫"))
        // And the screen names no set for it.
        XCTAssertNil(InsightBoardSetTag(proposal: message.proposals[0], board: oneSet))

        // With two sets it stays a kindergarten change, tagged so.
        var twoSetsInput = input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))
        twoSetsInput.daySets = [.kindergarten: therapy(isf: 14), .home: therapy(isf: 14)]
        let twoSets = InsightBoardBuilder.build(twoSetsInput).board
        XCTAssertTrue(InsightChat.system(board: twoSets, now: date(18, 12)).contains("Loop har TO sett"))
        let split = try XCTUnwrap(InsightChat.message(fromJSON: answer, now: date(18, 12), splitByDayKind: true))
        XCTAssertEqual(split.proposals.map(\.set), ["kindergarten"])
        XCTAssertEqual(InsightBoardSetTag(proposal: split.proposals[0], board: twoSets), .kindergarten)
    }

    /// The chat and the review are one doctor: the chat sees the review's proposal with its exact
    /// values, what to do about each pattern, and a review proposal that has been rejected.
    func testTheChatStandsBehindTheReview() throws {
        var board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
        var proposal = InsightChatProposal(setting: .highWatchDose, set: "both", startHour: 0, endHour: 24, from: 0.34, to: 0.45, fromHigh: 0, toHigh: 0, why: "Dere ga mer 6 ganger")
        let finding = InsightBoard.Finding(id: "f0", title: "Høyt før midnatt", pattern: "Over 12 kl. 22–02 seks av 14 netter.", cause: "Korreksjonene er for små.", confidence: .likely, picture: nil, proposal: proposal, expect: nil, watchFor: nil, todo: "Slå på endringen, og se om kveldene blir kortere høye.")
        board.review = InsightBoard.Review(id: "r", createdAt: date(18, 6), model: "m", summary: "Høye kvelder.", findings: [finding], rejected: [], settings: [
            InsightBoard.SettingVerdict(name: "Karbofaktor lunsj 11–14", value: "20 g/E", verdict: .watch, note: "Høyt etter lunsj 3 av 7 dager"),
        ])
        var system = InsightChat.system(board: board, now: date(18, 12))
        XCTAssertTrue(system.contains("Gjør: Slå på endringen"), system)
        XCTAssertTrue(system.contains("setting high_watch_start_units, set both, timer 0–24, fra 0.34 til 0.45"), system)
        XCTAssertTrue(system.contains("Karbofaktor lunsj 11–14 20 g/E: følg med"), system)
        XCTAssertTrue(system.contains("samme lege"))
        XCTAssertTrue(system.contains("BESLUTNINGER OM APPENS FORSLAG:\nIngen."))

        // Rejected on the screen: the chat is told, so it does not propose it again.
        proposal.decision = InsightBoard.Decision(kind: .wrong, date: date(18, 9), until: nil, comment: "Han trenger større korreksjoner")
        board.review?.findings[0].proposal = proposal
        system = InsightChat.system(board: board, now: date(18, 12))
        XCTAssertTrue(system.contains("markert som feil vurdering, fordi: «Han trenger større korreksjoner»"), system)

        // The new parts reach LoopFollow, and an older review without them still reads.
        XCTAssertEqual(try InsightBoard.decoder().decode(InsightBoard.self, from: InsightBoard.encoder().encode(board)).review, board.review)
        let old = Data(#"{"id":"f","title":"t","pattern":"p","cause":"c","confidence":"sure"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(InsightBoard.Finding.self, from: old).todo)
    }

    /// Every finding ends in something to do, and every setting gets a word.
    func testTheReviewGivesSomethingToDoAndGoesThroughEverySetting() throws {
        let content = """
        {"summary":"Høyt etter lunsj.","findings":[{"title":"Høyt etter lunsj","pattern":"Over 10 kl. 13–15 på 5 av 7 dager.","cause":"Lunsjen får for lite insulin.","confidence":"likely","evidence":{"kind":"days","from_hour":11,"to_hour":16,"dates":["17.11"]},"proposals":[],"expect":"","watch_for":"","todo":"Gi lunsjinsulinet 10 minutter før maten denne uka."}],"settings":[{"name":"Karbofaktor lunsj 11–14","value":"20 g/E","verdict":"watch","note":"Høyt etter lunsj 5 av 7"},{"name":"Basal natt 00–06","value":"0,15 E/t","verdict":"ok","note":"Rolige netter er flate"},{"name":"Ukjent","value":"","verdict":"maybe","note":""}],"rejected":[]}
        """
        let completion = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        let answer = try InsightReviewer.parse(completion, model: "claude-opus-5-5")
        XCTAssertEqual(answer.findings.first?.finding.todo, "Gi lunsjinsulinet 10 minutter før maten denne uka.")
        XCTAssertEqual(answer.settings.map(\.verdict), [.watch, .ok])
        XCTAssertEqual(answer.settings.first?.value, "20 g/E")

        // The schema asks for both, so a strict answer always has them.
        let schema = InsightReviewer.schema
        XCTAssertEqual(schema["required"] as? [String], ["summary", "findings", "settings", "rejected"])
        let findingItems = ((schema["properties"] as? [String: Any])?["findings"] as? [String: Any])?["items"] as? [String: Any]
        XCTAssertTrue((findingItems?["required"] as? [String])?.contains("todo") ?? false)
        XCTAssertTrue(InsightReviewer.prompt.contains("todo:"))
    }

    /// Time in range is counted in the range set in Loop, and the AI is told which it is.
    func testTimeInRangeFollowsTheRangeSetInLoop() {
        var input = input(NightscoutHistory(), now: date(18, 12), therapy: therapy(isf: 14))
        let mgdl = { (mmol: Double) in mmol * InsightBoardBuilder.mgdlPerMmol }
        XCTAssertTrue(InsightBoardBuilder.isInRange(mgdl(9.5), input), "standard 3.9–10")
        input.rangeMmol = 3.9...7.8
        XCTAssertFalse(InsightBoardBuilder.isInRange(mgdl(9.5), input), "tight 3.9–7.8")
        XCTAssertTrue(InsightBoardBuilder.isInRange(mgdl(7.8), input))
        XCTAssertTrue(InsightBoardBuilder.isInRange(70, input), "70 mg/dL is 3.9 mmol/L")

        // Kept within sensible limits, never narrower than 1.5.
        let clamped = TimeInRangeSetting.clamped(low: 6, high: 6.5)
        XCTAssertEqual(clamped.low, 6)
        XCTAssertEqual(clamped.high, 7.5)
        XCTAssertEqual(TimeInRangeSetting.clamped(low: 1, high: 30).low, 3)
        XCTAssertEqual(TimeInRangeSetting.clamped(low: 1, high: 30).high, 14)
    }
}
