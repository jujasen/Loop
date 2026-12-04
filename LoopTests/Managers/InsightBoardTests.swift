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
        let carbDay = try XCTUnwrap(table.rows.first { !$0.shared && $0.unit == "g/U" })
        XCTAssertEqual(carbDay.hours, "06–17")
        XCTAssertEqual(carbDay.kindergarten, "15")
        XCTAssertEqual(carbDay.home, "20")
        // The evening and night in order from 17:00, with the evening suggestion on 21–00.
        let isfShared = table.rows.filter { $0.shared && $0.unit == "mmol/L per U" }
        XCTAssertEqual(isfShared.map(\.hours), ["17–21", "21–00", "00–06"])
        XCTAssertEqual(isfShared[1].kindergarten, "14")
        XCTAssertEqual(isfShared[1].kindergartenProposed, "11")
        XCTAssertEqual(isfShared[1].homeProposed, "11")
        XCTAssertNil(isfShared[0].kindergartenProposed)
        // Basal is the same all day: one row 06–17 and one shared 17–06 over midnight.
        XCTAssertEqual(table.rows.filter { $0.unit == "U/h" }.map(\.hours), ["06–17", "17–06"])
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
}
