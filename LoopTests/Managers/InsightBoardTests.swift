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
        for part in ["Karbofaktor", "Insulinfølsomhet", "Korreksjonsområde", "Maks basal", "Maks bolus", "HØYVAKT", "SISTE 12 TIMER", "APPENS KONTROLL"] {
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

    func testTheAssessmentIsReadShortAndItsProposalsKept() throws {
        let content = """
        {"status":"act","headline":"Høy etter tre måltider, går ikke ned i det hele tatt i ettermiddag","trend":"10–12 i 4 timer etter tre måltider.","outlook_mmol":11.2,"action":"Gi 0,4 E korreksjon nå","action_detail":"Insulinen henger etter maten.","correction_units":0.43,"why":["Tre måltider på rad","Lite insulin siden 14"],"proposals":[{"setting":"carb_ratio","set":"kindergarten","start_hour":13,"end_hour":18,"from":25,"to":21,"from_high":0,"to_high":0,"why":"Høy etter mellommåltid 9 av 14 dager"}],"meals":[{"time":"11:30","verdict":"tooLittle","note":"Pizza trengte mer"},{"time":"14:10","verdict":"nonsense","note":""}],"day":"Høy hele ettermiddagen."}
        """
        let completion = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        let assessment = try InsightAIAssessor.parse(completion, model: "claude-opus-5-5", now: date(18, 16))
        XCTAssertEqual(assessment.status, .act)
        XCTAssertLessThanOrEqual(assessment.headline.split(separator: " ").count, 11)
        XCTAssertEqual(assessment.correctionUnits, 0.4, accuracy: 0.001)
        XCTAssertEqual(assessment.proposals.count, 1)
        XCTAssertEqual(assessment.proposals.first?.topic, "chat|carb_ratio|kindergarten|13-18")
        XCTAssertEqual(InsightBoard.Change.topic(of: assessment.proposals[0].id), assessment.proposals[0].topic)
        XCTAssertEqual(assessment.meals.count, 1)
        XCTAssertTrue(assessment.isFresh(at: date(18, 16, 30)))
        XCTAssertFalse(assessment.isFresh(at: date(18, 17)))
    }

    func testEveryChangeSaysWhichSettingAndWhichSet() throws {
        var board = InsightBoardBuilder.build(input(weakEvenings(days: 10...17), now: date(18, 12), therapy: therapy(isf: 14))).board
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
}

